#!/usr/bin/env bash
# PXE server pieces of update-pxe-images.sh: the chain script (autoexec.ipxe and
# the embedded iPXE build), the proxy-DHCP config, unit and firewalld files, and
# the iPXE build plan. It also starts the proxy DHCP in a network namespace and
# checks what each client type is told to boot: as root, or unprivileged inside
# a user namespace (unshare --map-auto, which needs newuidmap and an /etc/subuid
# range). Where neither works, that part is skipped.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${REPO_ROOT}/update-pxe-images.sh
LIVE_ONLY=0
[[ ${1:-} == --live-only ]] && LIVE_ONLY=1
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
  PROXY_DHCP_CONF=/etc/lan-ipxe/proxydhcp.conf IPXE_ARM64_CROSS=aarch64-linux-gnu-

test_netmask() {
  local pair
  for pair in 0=0.0.0.0 8=255.0.0.0 16=255.255.0.0 23=255.255.254.0 24=255.255.255.0 25=255.255.255.128 32=255.255.255.255; do
    [[ $(cidr_netmask "${pair%%=*}") == "${pair#*=}" ]] || fail "cidr_netmask ${pair%%=*}"
  done
}

test_chain_script() {
  local out vars
  out=$(render_chain_script)
  [[ ${out} == '#!ipxe'* ]] || fail 'chain script lacks the #!ipxe header'
  grep -Fxq 'dhcp && chain tftp://192.168.1.11/default.ipxe && exit ||' <<<"${out}" \
    || fail 'chain script does not chain the menu (and exit after it)'
  # shellcheck disable=SC2016 # an iPXE variable, not a shell one
  grep -Fxq 'iseq ${attempt} 3 && goto give-up ||' <<<"${out}" || fail 'chain script must stop after three tries'
  [[ $(tail -n 1 <<<"${out}") == 'exit 1' ]] || fail 'chain script must end by returning to the firmware'
  ! grep -qx 'shell' <<<"${out}" || fail 'chain script must not stop at an iPXE shell (no local-disk fallback)'
  # The script runs inside iPXE: its only variable is iPXE's own retry counter.
  vars=$(grep -o '\${[^}]*}' <<<"${out}" | sort -u | paste -sd' ')
  # shellcheck disable=SC2016
  [[ ${vars} == '${attempt}' ]] || fail "chain script has unexpected variables: ${vars}"
  grep -q 'render_chain_script >"\$AUTOEXEC_TMP"' "${SCRIPT}" || fail 'autoexec.ipxe is not rendered from the chain script'
  grep -q 'render_chain_script >"${script}.new"' "${SCRIPT}" || fail 'the embedded build does not use the chain script'
}

test_proxy_dhcp_conf() {
  local out
  out=$(render_proxy_dhcp_conf)
  grep -Fxq 'port=0' <<<"${out}" || fail 'proxy DHCP must not serve DNS'
  grep -Fxq 'leasefile-ro' <<<"${out}" || fail 'proxy DHCP must not keep a lease file'
  grep -Fxq 'dhcp-range=192.168.0.0,proxy,255.255.254.0' <<<"${out}" || fail 'proxy range'
  ! grep -q '^enable-tftp' <<<"${out}" || fail 'proxy DHCP must not run TFTP'
  ! grep -q '^interface=\|^bind-' <<<"${out}" || fail 'no interface or bind line without PROXY_DHCP_INTERFACE'
  # dnsmasq sends its own discovery control; a second suboption 6 is ambiguous to BIOS PXE.
  ! grep -q '^dhcp-option=vendor:PXEClient,6,' <<<"${out}" || fail 'proxy DHCP must not add a PXE discovery control'
  grep -Fxq 'pxe-service=tag:!ipxe,X86-64_EFI,iPXE,ipxe.efi,192.168.1.11' <<<"${out}" || fail 'UEFI x86 service'
  grep -Fxq 'pxe-service=tag:!ipxe,11,iPXE,ipxe-arm64.efi,192.168.1.11' <<<"${out}" || fail 'ARM64 service'
  grep -Fxq 'pxe-service=tag:!ipxe,X86PC,iPXE,undionly.kpxe,192.168.1.11' <<<"${out}" || fail 'BIOS service'
  [[ $(tail -n 1 <<<"${out}") == 'dhcp-boot=tag:ipxe,default.ipxe,,192.168.1.11' ]] \
    || fail 'the iPXE menu line must come last (a later match overrides an earlier one)'
  out=$(PROXY_DHCP_INTERFACE=eth1 render_proxy_dhcp_conf)
  grep -Fxq 'interface=eth1' <<<"${out}" && grep -Fxq 'bind-dynamic' <<<"${out}" \
    || fail 'an interface must come with bind-dynamic (so port 67 stays free on other interfaces)'
  if command -v dnsmasq >/dev/null 2>&1; then
    printf '%s\n' "${out}" >"${TEST_ROOT}/proxy.conf"
    dnsmasq --test --conf-file="${TEST_ROOT}/proxy.conf" >/dev/null 2>&1 || fail 'dnsmasq rejects the proxy config'
  fi
  grep -Fq -- '--conf-file=/etc/lan-ipxe/proxydhcp.conf' <<<"$(render_proxy_dhcp_unit /usr/sbin/dnsmasq)" \
    || fail 'the unit must read only the proxy config'
}

test_ipxe_build_groups() {
  local bin=${TEST_ROOT}/bin target
  mkdir -p "${bin}"
  [[ $(PATH=${bin} ipxe_build_groups x86_64) == '- bin-x86_64-efi/snponly.efi bin/undionly.kpxe' ]] \
    || fail 'an x86_64 host without the cross compiler builds the x86 binaries only'
  printf '#!/bin/sh\n' >"${bin}/aarch64-linux-gnu-gcc"
  chmod +x "${bin}/aarch64-linux-gnu-gcc"
  [[ $(PATH=${bin} ipxe_build_groups x86_64) == $'- bin-x86_64-efi/snponly.efi bin/undionly.kpxe\naarch64-linux-gnu- bin-arm64-efi/snponly.efi' ]] \
    || fail 'an x86_64 host with the cross compiler also builds ARM64, as a separate make run'
  [[ $(PATH=${bin} ipxe_build_groups aarch64) == '- bin-arm64-efi/snponly.efi' ]] || fail 'an ARM64 host builds ARM64 natively'
  [[ -z $(ipxe_build_groups riscv64) ]] || fail 'an unsupported host builds nothing'
  for target in bin-x86_64-efi/snponly.efi bin-arm64-efi/snponly.efi bin/undionly.kpxe; do
    ipxe_target_dest "${target}" >/dev/null || fail "no TFTP name for ${target}"
  done
  [[ $(ipxe_target_dest bin-arm64-efi/snponly.efi) == 'ipxe-arm64.efi PE32+' ]] || fail 'ARM64 installs as ipxe-arm64.efi'
  [[ $(ipxe_target_dest bin/undionly.kpxe) == 'undionly.kpxe -' ]] || fail 'BIOS installs as undionly.kpxe'
  grep -Eq 'make -C "\$src" .*NO_WERROR=1' "${SCRIPT}" || fail 'iPXE must build with NO_WERROR=1 (newer GCC trips its -Werror)'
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

# skip_live <reason>: inside the user namespace, exit 77 so the outer run reports
# the skip; otherwise report it here.
skip_live() {
  [[ -z ${PXE_TEST_USERNS:-} ]] || exit 77
  printf 'SKIP live proxy DHCP (%s)\n' "$1"
}

# Starts the proxy DHCP for real and asks it as each client type would.
test_proxy_dhcp_live() {
  local rc=0 out want
  if [[ ${EUID} -ne 0 ]]; then
    if command -v unshare >/dev/null 2>&1 && unshare --map-root-user --map-auto --net --mount true 2>/dev/null; then
      PXE_TEST_USERNS=1 unshare --map-root-user --map-auto --net --mount bash "${BASH_SOURCE[0]}" --live-only || rc=$?
      case ${rc} in
        0) return 0 ;;
        77) ;;
        *) fail "live proxy DHCP test failed inside a user namespace (exit ${rc})" ;;
      esac
    fi
    skip_live 'needs root, or unshare --map-auto with newuidmap and an /etc/subuid range'
    return 0
  fi
  if ! command -v dnsmasq >/dev/null 2>&1 || ! command -v ip >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    skip_live 'needs dnsmasq, ip and python3'
    return 0
  fi
  # ip netns keeps its namespaces under /run/netns; give the user namespace its own /run.
  if [[ -n ${PXE_TEST_USERNS:-} ]] && ! mount -t tmpfs tmpfs /run 2>/dev/null; then
    skip_live 'cannot mount a private /run in the user namespace'
  fi
  if ! { ip netns add "${NETNS}" \
         && ip link add veth-pxe-srv type veth peer name veth-pxe-cli \
         && ip link set veth-pxe-cli netns "${NETNS}" \
         && ip addr add 192.168.1.11/23 dev veth-pxe-srv \
         && ip link set veth-pxe-srv up \
         && ip netns exec "${NETNS}" ip link set veth-pxe-cli up \
         && ip netns exec "${NETNS}" ip addr add 192.168.1.50/23 dev veth-pxe-cli; } 2>/dev/null; then
    skip_live 'cannot create a network namespace and veth pair'
    return 0
  fi
  PROXY_DHCP_INTERFACE=veth-pxe-srv render_proxy_dhcp_conf >"${TEST_ROOT}/live.conf"
  dnsmasq --keep-in-foreground --conf-file="${TEST_ROOT}/live.conf" --pid-file="${TEST_ROOT}/dnsmasq.pid" --user=root &
  DNSMASQ_PID=$!
  sleep 1
  kill -0 "${DNSMASQ_PID}" 2>/dev/null || fail 'the proxy DHCP did not start'
  if command -v ss >/dev/null 2>&1; then
    ss -Hlun 'sport = :67' | grep -q '%veth-pxe-srv:67' \
      || fail "bind-dynamic should bind port 67 to the interface alone (got: $(ss -Hlun 'sport = :67'))"
  fi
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
def suboption6_count(reply):
    count, i = 0, 240
    while i < len(reply) and reply[i] != 255:
        if reply[i] == 0:
            i += 1
            continue
        code, n = reply[i], reply[i + 1]
        if code == 43:
            blob, j = reply[i + 2:i + 2 + n], 0
            while j < len(blob) and blob[j] != 255:
                if blob[j] == 0:
                    j += 1
                    continue
                count += blob[j] == 6
                j += 2 + blob[j + 1]
        i += 2 + n
    return count
def ask(name, sock, dest, xid, data):
    sock.sendto(data, dest)
    try:
        while True:
            reply, _ = sock.recvfrom(2048)
            if struct.unpack('!I', reply[4:8])[0] == xid:
                break
    except socket.timeout:
        print(name, 'NO-REPLY')
        return
    # iPXE takes a ProxyDHCP offer as is when it names a server and a file.
    print(name, reply[108:236].split(b'\0')[0].decode(), socket.inet_ntoa(reply[20:24]))
    if suboption6_count(reply) > 1:
        print('DUP6', name)
b = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
b.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
b.setsockopt(socket.SOL_SOCKET, 25, b'veth-pxe-cli')
b.bind(('0.0.0.0', 68)); b.settimeout(3)
for name, arch in (('ipxe-bios', 0), ('ipxe-uefi7', 7), ('ipxe-uefi9', 9), ('ipxe-arm64', 11)):
    ask(name, b, ('255.255.255.255', 67), *packet(arch, True, 1, '0.0.0.0'))
for name, arch in (('fw-bios', 0), ('fw-uefi7', 7), ('fw-arm64', 11)):
    ask('offer-' + name, b, ('255.255.255.255', 67), *packet(arch, False, 1, '0.0.0.0'))
b.close()
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
u.bind(('192.168.1.50', 68)); u.settimeout(3)
for name, arch in (('uefi7', 7), ('uefi9', 9), ('arm64', 11), ('bios', 0)):
    ask(name, u, ('192.168.1.11', 4011), *packet(arch, False, 3, '192.168.1.50', bios_item=(arch == 0)))
EOF
  )
  for want in 'ipxe-bios default.ipxe 192.168.1.11' 'ipxe-uefi7 default.ipxe 192.168.1.11' \
              'ipxe-uefi9 default.ipxe 192.168.1.11' 'ipxe-arm64 default.ipxe 192.168.1.11' \
              'uefi7 ipxe.efi 192.168.1.11' 'uefi9 ipxe.efi 192.168.1.11' \
              'arm64 ipxe-arm64.efi 192.168.1.11' 'bios undionly.kpxe 192.168.1.11'; do
    grep -Fxq "${want}" <<<"${out}" || fail "proxy DHCP answer: expected '${want}' (got: ${out//$'\n'/; })"
  done
  ! grep -q '^DUP6 ' <<<"${out}" || fail "a reply repeats PXE suboption 6 (got: ${out//$'\n'/; })"
  ! grep -q 'NO-REPLY' <<<"${out}" || fail "a client got no reply (got: ${out//$'\n'/; })"
  printf 'PASS live proxy DHCP answers per client type (BIOS, UEFI 7/9, ARM64; firmware and iPXE)\n'
}

if (( LIVE_ONLY )); then
  test_proxy_dhcp_live
  exit 0
fi
test_netmask
test_chain_script
test_proxy_dhcp_conf
test_ipxe_build_groups
test_firewalld_files
test_install_if_changed
printf 'PASS PXE server helpers (chain script, proxy DHCP config/unit, iPXE build plan, firewalld files)\n'
test_proxy_dhcp_live
