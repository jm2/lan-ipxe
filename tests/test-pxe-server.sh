#!/usr/bin/env bash
# PXE server pieces of update-pxe-images.sh: the chain script (autoexec.ipxe and
# the embedded iPXE build), the proxy-DHCP config, unit and firewalld files.
# When run as root with dnsmasq and ip(8) available, it also starts the proxy
# DHCP in a network namespace and checks what each client type is told to boot.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${REPO_ROOT}/update-pxe-images.sh
TEST_ROOT=$(mktemp -d "${TMPDIR:-/var/tmp}/pxe-server.XXXXXX")
NETNS=lan-ipxe-test-$$
cleanup() {
  [[ -z ${DNSMASQ_PID:-} ]] || kill "${DNSMASQ_PID}" 2>/dev/null || true
  ip netns del "${NETNS}" 2>/dev/null || true
  ip link del veth-pxe-srv 2>/dev/null || true
  rm -rf -- "${TEST_ROOT}"
}
trap cleanup EXIT

fail() { printf 'ASSERT: %s\n' "$*" >&2; exit 1; }

[[ $(grep -c '^#--- PXE server helpers ' "${SCRIPT}") == 1 && $(grep -c '^#--- End PXE server helpers ' "${SCRIPT}") == 1 ]] \
  || fail 'PXE server helper markers are missing or ambiguous'
# shellcheck disable=SC1090
source <(sed -n '/^#--- PXE server helpers /,/^#--- End PXE server helpers /p' "${SCRIPT}")
# shellcheck disable=SC2034 # read by the sourced helpers
PXE_TFTP_IP=192.168.1.11 PXE_HTTP_PORT=81 PXE_LAN_CIDR=192.168.0.0/23 PROXY_DHCP_INTERFACE='' \
  PROXY_DHCP_CONF=/etc/lan-ipxe/proxydhcp.conf

test_netmask() {
  local pair
  for pair in 0=0.0.0.0 8=255.0.0.0 16=255.255.0.0 23=255.255.254.0 24=255.255.255.0 25=255.255.255.128 32=255.255.255.255; do
    [[ $(cidr_netmask "${pair%%=*}") == "${pair#*=}" ]] || fail "cidr_netmask ${pair%%=*}"
  done
}

test_chain_script() {
  local out
  out=$(render_chain_script)
  [[ ${out} == '#!ipxe'* ]] || fail 'chain script lacks the #!ipxe header'
  grep -Fxq 'chain tftp://192.168.1.11/default.ipxe || shell' <<<"${out}" || fail 'chain script does not chain the menu'
  grep -Fxq 'dhcp || goto wait' <<<"${out}" || fail 'chain script does not retry DHCP'
  # The script runs inside iPXE: no unresolved shell expansion may remain.
  ! grep -q '\${' <<<"${out}" || fail 'chain script has an unexpanded variable'
  grep -q 'render_chain_script >"\$AUTOEXEC_TMP"' "${SCRIPT}" || fail 'autoexec.ipxe is not rendered from the chain script'
  grep -q 'render_chain_script >"${script}.new"' "${SCRIPT}" || fail 'the embedded build does not use the chain script'
}

test_proxy_dhcp_conf() {
  local out
  out=$(render_proxy_dhcp_conf)
  grep -Fxq 'port=0' <<<"${out}" || fail 'proxy DHCP must not serve DNS'
  grep -Fxq 'dhcp-range=192.168.0.0,proxy,255.255.254.0' <<<"${out}" || fail 'proxy range'
  ! grep -q '^enable-tftp' <<<"${out}" || fail 'proxy DHCP must not run TFTP'
  ! grep -q '^interface=' <<<"${out}" || fail 'no interface line without PROXY_DHCP_INTERFACE'
  grep -Fxq 'pxe-service=tag:!ipxe,X86-64_EFI,iPXE,ipxe.efi,192.168.1.11' <<<"${out}" || fail 'UEFI x86 service'
  grep -Fxq 'pxe-service=tag:!ipxe,11,iPXE,ipxe-arm64.efi,192.168.1.11' <<<"${out}" || fail 'ARM64 service'
  grep -Fxq 'pxe-service=tag:!ipxe,X86PC,iPXE,undionly.kpxe,192.168.1.11' <<<"${out}" || fail 'BIOS service'
  [[ $(tail -n 1 <<<"${out}") == 'dhcp-boot=tag:ipxe,default.ipxe,,192.168.1.11' ]] \
    || fail 'the iPXE menu line must come last (a later match overrides an earlier one)'
  grep -Fxq 'interface=eth1' <<<"$(PROXY_DHCP_INTERFACE=eth1 render_proxy_dhcp_conf)" || fail 'interface line'
  if command -v dnsmasq >/dev/null 2>&1; then
    render_proxy_dhcp_conf >"${TEST_ROOT}/proxy.conf"
    dnsmasq --test --conf-file="${TEST_ROOT}/proxy.conf" >/dev/null 2>&1 || fail 'dnsmasq rejects the proxy config'
  fi
  grep -Fq -- '--conf-file=/etc/lan-ipxe/proxydhcp.conf' <<<"$(render_proxy_dhcp_unit /usr/sbin/dnsmasq)" \
    || fail 'the unit must read only the proxy config'
}

test_firewalld_files() {
  local svc lan dhcp name
  svc=$(render_pxe_firewalld_service)
  grep -Fq '<include service="proxy-dhcp"/>' <<<"${svc}" && grep -Fq '<include service="tftp"/>' <<<"${svc}" \
    && grep -Fq '<port protocol="tcp" port="81"/>' <<<"${svc}" || fail 'firewalld service ports'
  lan=$(render_pxe_firewalld_policy lan workstation-lan)
  grep -Fq '<ingress-zone name="workstation-lan"/>' <<<"${lan}" && grep -Fq '<service name="lan-ipxe-pxe"/>' <<<"${lan}" \
    || fail 'LAN policy'
  dhcp=$(render_pxe_firewalld_policy discover workstation)
  grep -Fq '<source address="0.0.0.0/32"/>' <<<"${dhcp}" && grep -Fq '<port port="67" protocol="udp"/>' <<<"${dhcp}" \
    || fail 'DHCP discovery policy must accept only 0.0.0.0 to 67/udp'
  for name in $(grep -oE 'policies/lan-ipxe-[a-z-]+\.xml' "${SCRIPT}" | sed 's|policies/||; s|\.xml$||' | sort -u); do
    (( ${#name} <= 18 )) || fail "policy ${name} exceeds firewalld's 18 characters"
  done
}

test_install_if_changed() {
  printf 'a\n' >"${TEST_ROOT}/src"
  [[ $(install_if_changed "${TEST_ROOT}/src" "${TEST_ROOT}/d/dst" 644) == changed ]] || fail 'first install reports a change'
  [[ -z $(install_if_changed "${TEST_ROOT}/src" "${TEST_ROOT}/d/dst" 644) ]] || fail 'unchanged install reports nothing'
  [[ $(stat -c %a "${TEST_ROOT}/d/dst") == 644 ]] || fail 'install mode'
}

# Starts the proxy DHCP for real and asks it as each client type would.
test_proxy_dhcp_live() {
  if [[ ${EUID} -ne 0 ]] || ! command -v dnsmasq >/dev/null 2>&1 || ! command -v ip >/dev/null 2>&1 \
     || ! ip netns add "${NETNS}" 2>/dev/null; then
    printf 'SKIP live proxy DHCP (needs root, dnsmasq, ip and network namespaces)\n'
    return 0
  fi
  ip link add veth-pxe-srv type veth peer name veth-pxe-cli
  ip link set veth-pxe-cli netns "${NETNS}"
  ip addr add 192.168.1.11/23 dev veth-pxe-srv
  ip link set veth-pxe-srv up
  ip netns exec "${NETNS}" ip link set veth-pxe-cli up
  ip netns exec "${NETNS}" ip addr add 192.168.1.50/23 dev veth-pxe-cli
  PROXY_DHCP_INTERFACE=veth-pxe-srv render_proxy_dhcp_conf >"${TEST_ROOT}/live.conf"
  dnsmasq --keep-in-foreground --conf-file="${TEST_ROOT}/live.conf" --pid-file="${TEST_ROOT}/dnsmasq.pid" --user=root &
  DNSMASQ_PID=$!
  sleep 1
  local out
  out=$(ip netns exec "${NETNS}" python3 -I - <<'EOF'
import socket, struct, random
def packet(arch, ipxe, msgtype, ciaddr, bios_item=False):
    xid = random.getrandbits(32)
    hdr = struct.pack('!BBBBIHH4s4s4s4s16s64s128s', 1, 1, 6, 0, xid, 0, 0x8000, socket.inet_aton(ciaddr),
                      bytes(4), bytes(4), bytes(4), bytes([0xa8, 0xa1, 0x59, 0xb7, 0x79, 0x35]) + bytes(10), bytes(64), bytes(128))
    opts = [(53, bytes([msgtype])), (60, ('PXEClient:Arch:%05d:UNDI:003016' % arch).encode()),
            (93, struct.pack('!H', arch)), (94, b'\x01\x03\x10'), (97, bytes(17))]
    if ipxe:
        opts += [(77, b'iPXE'), (175, b'\x13\x01\x01')]
    if bios_item:
        opts += [(43, bytes([71, 4]) + struct.pack('!HH', 0x8000, 0) + b'\xff')]
    body = b''.join(bytes([k, len(v)]) + v for k, v in opts) + b'\xff'
    return xid, hdr + b'\x63\x82\x53\x63' + body
def ask(sock, dest, xid, data):
    sock.sendto(data, dest)
    while True:
        reply, _ = sock.recvfrom(2048)
        if struct.unpack('!I', reply[4:8])[0] == xid:
            return reply[108:236].split(b'\0')[0].decode()
b = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
b.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
b.setsockopt(socket.SOL_SOCKET, 25, b'veth-pxe-cli')
b.bind(('0.0.0.0', 68)); b.settimeout(3)
for name, arch in (('ipxe-uefi', 7), ('ipxe-bios', 0)):
    print(name, ask(b, ('255.255.255.255', 67), *packet(arch, True, 1, '0.0.0.0')))
b.close()
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
u.bind(('192.168.1.50', 68)); u.settimeout(3)
for name, arch in (('uefi7', 7), ('uefi9', 9), ('arm64', 11), ('bios', 0)):
    print(name, ask(u, ('192.168.1.11', 4011), *packet(arch, False, 3, '192.168.1.50', bios_item=(arch == 0))))
EOF
  )
  local want
  for want in 'ipxe-uefi default.ipxe' 'ipxe-bios default.ipxe' 'uefi7 ipxe.efi' 'uefi9 ipxe.efi' 'arm64 ipxe-arm64.efi' 'bios undionly.kpxe'; do
    grep -Fxq "${want}" <<<"${out}" || fail "proxy DHCP answer: expected '${want}' (got: ${out//$'\n'/; })"
  done
  printf 'PASS live proxy DHCP answers per client type\n'
}

test_netmask
test_chain_script
test_proxy_dhcp_conf
test_firewalld_files
test_install_if_changed
printf 'PASS PXE server helpers (chain script, proxy DHCP config/unit, firewalld files)\n'
test_proxy_dhcp_live
