#!/bin/bash
set -e
# Note: pipefail intentionally not enabled. Several scrape helpers use
# `curl | grep | head` and rely on grep's non-zero exit (no match) being
# absorbed by the trailing pipeline stage. Empty results are then handled
# explicitly by the SKIP_* flags below.

# ==========================================
# Configuration Variables
# ==========================================
PXE_SERVER="192.168.1.11:81"
PXE_HTTP_DIR="/srv/http/pxe"
TFTP_DIR="/srv/tftp"

# iSCSI identity for the Windows 11 sanboot entry. Single source of truth — these
# must match the LIO/targetcli target and ACL configuration on the server.
# The initiator IQN uses the selected NIC's MAC. Each client's ACL must map LUN 0
# to its OWN writable backstore; distinct initiator names alone do not isolate data.
ISCSI_TARGET_IQN="iqn.2026-02.lan.pxe:win11"
ISCSI_INITIATOR_PREFIX="iqn.2026-02.lan.pxe"

ENABLE_LOCAL_ARCH="false"        # Set to "true" to copy local Arch Kernel/Initrd
ENABLE_TFTP_BOOTSTRAP="false"    # Set to "true" to download iPXE binaries to TFTP_DIR
ENABLE_CUSTOM_ARCHISO="false"    # Set to "true" to enable Custom Archiso Menu
ENABLE_WIN11_PXE="false"         # Set to "true" to enable Windows 11 iSCSI Boot
ENABLE_PROXY_DHCP="true"         # Answer PXE from this server (proxy DHCP, below); "false" removes it
ENABLE_IPXE_BUILD="true"         # Build iPXE with an embedded menu chain (below)
ENABLE_SECURE_BOOT="true"        # UEFI clients get iPXE's signed binaries, so Secure Boot can stay on (below)

# The TFTP server's address (the host part of PXE_SERVER) and the HTTP port the
# menu's files are served on.
PXE_TFTP_IP="${PXE_SERVER%%:*}"
PXE_HTTP_PORT="${PXE_SERVER##*:}"
[ "$PXE_HTTP_PORT" = "$PXE_SERVER" ] && PXE_HTTP_PORT=80

# Proxy DHCP. A router whose DHCP can only hand every client one boot file (a
# UniFi gateway's "Network Boot") gives iPXE ipxe.efi again, so iPXE loads
# itself in a loop, and it cannot serve ARM64 or BIOS clients at all. With
# ENABLE_PROXY_DHCP the router keeps handing out addresses (turn its Network
# Boot and TFTP Server options off) and a dedicated dnsmasq here answers only
# the PXE part: the right iPXE binary per client type, then default.ipxe once
# iPXE itself asks. No DNS, no leases and no TFTP: the existing TFTP server
# keeps serving the files.
PXE_LAN_CIDR="192.168.0.0/23"    # the LAN the PXE clients are on
PROXY_DHCP_INTERFACE=""          # answer on this interface only; empty: the one holding PXE_TFTP_IP
PROXY_DHCP_CONF="/etc/lan-ipxe/proxydhcp.conf"
PROXY_DHCP_UNIT="/etc/systemd/system/lan-ipxe-proxydhcp.service"

# Embedded-script iPXE build. With ENABLE_IPXE_BUILD the pinned iPXE source is
# built with the same chain script as autoexec.ipxe embedded, so the binary
# goes straight to default.ipxe whatever the DHCP filename says. It replaces
# ipxe.efi and undionly.kpxe on an x86_64 host, and ipxe-arm64.efi on an ARM64
# host or, on x86_64, when the IPXE_ARM64_CROSS cross compiler is installed
# (Arch: aarch64-linux-gnu-gcc; Fedora: gcc-aarch64-linux-gnu). With
# ENABLE_SECURE_BOOT, UEFI clients get iPXE's signed binaries instead, and the
# UEFI builds only stand in while those are missing.
# Needs git, make, gcc, perl and the liblzma headers (xz-devel / xz).
IPXE_GIT_URL="https://github.com/ipxe/ipxe.git"
IPXE_GIT_TAG="v2.0.0"
IPXE_GIT_COMMIT="12798ec29aa8a64d8675c4378b99f5fe28447afb"
IPXE_BUILD_DIR="/var/cache/lan-ipxe/ipxe"
IPXE_ARM64_CROSS="aarch64-linux-gnu-"

# UEFI Secure Boot. With ENABLE_SECURE_BOOT, UEFI clients (x86_64 and ARM64) get
# iPXE's shim, which Microsoft signs, and the shim loads iPXE's own signed
# snponly.efi from the same directory. Secure Boot rules out custom builds, so
# these clients reach the menu through autoexec.ipxe rather than an embedded
# script; BIOS clients keep the embedded build, and UEFI clients fall back to it
# until the signed files are in place. Both files are pinned (sha256) downloads
# from iPXE's releases. The menu's Debian, Clonezilla, Ubuntu, Fedora and Rocky
# entries boot through their distribution's signed shim (iPXE's shim command
# skips it when Secure Boot is off). Arch Linux and netboot.xyz are not signed:
# turn Secure Boot off in a client's firmware to boot those.
IPXE_SB_BUNDLE_URL="https://github.com/ipxe/ipxe/releases/download/v2.0.0/ipxeboot.tar.gz"
IPXE_SB_BUNDLE_SHA256="01a526d4cc791fc30362259c609d6c506cc64a7bdff51b9a5eb788354e17eee1"
# iPXE's shim 16.1, signed with both the 2011 and the 2023 Microsoft UEFI CA.
IPXE_SB_SHIM_BASE="https://github.com/ipxe/shim/releases/download/ipxe-16.1"
IPXE_SB_SHIM_X64_SHA256="5eecca2780bd49c900565e124516a1bd666ec5e012825f34991b6ba1ef2fa6cf"
IPXE_SB_SHIM_AA64_SHA256="31c6d8ef9ed24dc810dd7b951cf86b2e9036a02dea8a32548c0e1c0ae4d6f1c9"
IPXE_SB_CACHE_DIR="/var/cache/lan-ipxe/secureboot"

PURDUE_MIRROR="https://plug-mirror.rcac.purdue.edu"
FEDORA_MIRROR_BASE="https://plug-mirror.rcac.purdue.edu/fedora/fedora/linux/releases"
NETBOOT_XYZ_URL="https://boot.netboot.xyz"
# Debian's signed shim (installer netboot copy). It also boots Clonezilla, whose
# kernel Debian signs.
DEBIAN_SHIM_BASE="${PURDUE_MIRROR}/debian/dists/stable/main"
# Live media. The Debian and Ubuntu entries boot the official live ISOs with the
# kernel and initrd from inside each ISO (Ubuntu's signed shim too), read with
# HTTP range requests and kept in PXE_HTTP_DIR/live/. Ubuntu's ARM64 desktop ISO
# is only on Canonical's cdimage server. Debian publishes no ARM64 live ISO, so
# the menu has no Debian ARM64 entry.
UBUNTU_CDIMAGE_BASE="https://cdimage.ubuntu.com/ubuntu/releases"

# Clonezilla is pinned (its debian-squash assets have been restructured before, so
# auto-detection is risky). Single source of truth — update by hand when needed.
CLONEZILLA_TAG="3.3.0-33-1a41a72c"

# ==========================================
# Setup & Permissions Check
# ==========================================

# Mode handling. Test mode must be EXPLICIT (--test/--dry-run or DRY_RUN=true) so a
# forgotten sudo under cron fails loudly instead of silently writing to ./pxe_test
# and reporting success while the live menu goes stale.
DRY_RUN="${DRY_RUN:-false}"
case "${1:-}" in
    --test|--dry-run) DRY_RUN="true" ;;
esac

# System files (proxy DHCP config, its unit, firewalld) are written under this
# root; test mode points it into ./pxe_test and never touches systemd/firewalld.
SYSTEM_ROOT=""
if [ "$DRY_RUN" = "true" ]; then
    PXE_HTTP_DIR="./pxe_test/http"
    TFTP_DIR="./pxe_test/tftp"
    SYSTEM_ROOT="./pxe_test/root"
    IPXE_BUILD_DIR="./pxe_test/ipxe-build"
    IPXE_SB_CACHE_DIR="./pxe_test/secureboot"
    mkdir -p "$PXE_HTTP_DIR" "$TFTP_DIR"
    echo "TEST MODE: generating into ./pxe_test (no production paths touched)."
elif [ ! -w "$PXE_HTTP_DIR" ] || [ ! -w "$TFTP_DIR" ]; then
    echo "ERROR: $PXE_HTTP_DIR and/or $TFTP_DIR is not writable."
    echo "       Run as root (server paths need write access), or pass --test"
    echo "       (or DRY_RUN=true) to generate into ./pxe_test instead." >&2
    exit 1
fi

# Ensure HTTP dir exists (for bg.png)
mkdir -p "$PXE_HTTP_DIR"

# Generate into a temp file and atomically move it into place at the very end, so
# clients never observe a half-written menu and a failed/degraded run leaves the
# previous default.ipxe intact (a .bak copy is also kept).
IPXE_FINAL="$TFTP_DIR/default.ipxe"
IPXE_FILE="$(mktemp "${TFTP_DIR}/.default.ipxe.XXXXXX")"
# Remove the temp menu if the script exits before the atomic publish (which renames
# it away, making this a harmless no-op on success).
trap 'rm -f "$IPXE_FILE" 2>/dev/null' EXIT

echo "========================================"
echo " PXE Update & Generator Script"
echo "========================================"
echo "PXE Server: $PXE_SERVER"
echo "HTTP Dir:   $PXE_HTTP_DIR"
echo "TFTP Dir:   $TFTP_DIR"
echo "Output:     $IPXE_FINAL"
echo "========================================"

# ==========================================
# Helper Functions
# ==========================================

check_url_exists() {
    local url=$1
    local code
    code=$(curl -sLI -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || echo "000")
    [[ "$code" =~ ^2[0-9][0-9]$ ]]
}

# Download to a temp file with hard failure on HTTP errors / timeouts, verify its
# type with file(1), then atomically move into place. Prevents a 404/captive-portal
# page from replacing a known-good boot binary (which would break every PXE client).
fetch_verified() {
    local url=$1 dest=$2 magic=$3 tmp
    tmp="$(mktemp "${dest}.XXXXXX")" || return 1
    if ! curl -fsSL --max-time 120 --connect-timeout 10 -o "$tmp" "$url"; then
        echo "  [ERROR] download failed: $url"
        rm -f "$tmp"; return 1
    fi
    if [ -n "$magic" ] && ! file "$tmp" | grep -q "$magic"; then
        echo "  [ERROR] $url did not look like '$magic' — not installing."
        rm -f "$tmp"; return 1
    fi
    mv -f "$tmp" "$dest"
}

#--- PXE server helpers (sourceable by tests) ---------------------------------
# cidr_netmask <prefix-length>: the dotted IPv4 netmask.
cidr_netmask() {
    local bits=$1 mask="" _ octet
    for _ in 1 2 3 4; do
        if [ "$bits" -ge 8 ]; then octet=255; bits=$((bits - 8))
        else octet=$(( (256 - (1 << (8 - bits))) % 256 )); bits=0
        fi
        mask="${mask:+$mask.}$octet"
    done
    printf '%s\n' "$mask"
}

# render_chain_script: the iPXE script for autoexec.ipxe and the embedded
# build: bring the network up and chain the menu from this server over TFTP,
# whatever filename the DHCP server handed out. After three failed tries it
# exits, so the firmware moves on to its next boot option (normally the local
# disk) instead of waiting forever or stopping at an iPXE shell.
render_chain_script() {
    cat <<EOF
#!ipxe
# Generated by update-pxe-images.sh: chain the menu from ${PXE_TFTP_IP}, whatever
# boot file the DHCP server named (a router without iPXE detection names
# ipxe.efi again, which would loop).
set attempt:int32 0
:retry
dhcp && chain tftp://${PXE_TFTP_IP}/default.ipxe && exit ||
inc attempt
iseq \${attempt} 3 && goto give-up ||
echo Could not load the boot menu from ${PXE_TFTP_IP}; retrying in 5 seconds...
sleep 5
goto retry
:give-up
echo No boot menu from ${PXE_TFTP_IP}; returning to the firmware's next boot option.
sleep 3
exit 1
EOF
}

# sb_boot_dir <x86_64|arm64>: the TFTP directory of iPXE's signed shim and
# snponly.efi for that UEFI architecture, and the shim's file name. The shim
# loads the file named like itself without "-shim<arch>" (snponly.efi).
sb_boot_dir() {
    case "$1" in
        x86_64) echo "x86_64-sb snponly-shimx64.efi" ;;
        arm64)  echo "arm64-sb snponly-shimaa64.efi" ;;
        *) return 1 ;;
    esac
}

# uefi_boot_file <x86_64|arm64>: what the proxy DHCP hands that UEFI client:
# iPXE's signed shim with ENABLE_SECURE_BOOT once it and snponly.efi are in
# TFTP_DIR, otherwise the unsigned iPXE (the embedded build, or the stock binary).
uefi_boot_file() {
    local layout dir shim
    layout=$(sb_boot_dir "$1") || return 1
    read -r dir shim <<<"$layout"
    if [ "$ENABLE_SECURE_BOOT" = true ] && [ -s "$TFTP_DIR/$dir/$shim" ] && [ -s "$TFTP_DIR/$dir/snponly.efi" ]; then
        echo "$dir/$shim"
    elif [ "$1" = arm64 ]; then
        echo "ipxe-arm64.efi"
    else
        echo "ipxe.efi"
    fi
}

# debian_shim_url: Debian's signed x86_64 shim on the mirror (the menu has no
# Debian-signed ARM64 kernel: Debian publishes no ARM64 live ISO).
debian_shim_url() {
    echo "${DEBIAN_SHIM_BASE}/installer-amd64/current/images/netboot/debian-installer/amd64/bootnetx64.efi"
}

# kernel_image_arch: x86_64 or arm64 for the Linux kernel image on stdin (its
# first 4 KiB suffice), or nothing: an x86 bzImage has "HdrS" at 0x202, an
# ARM64 EFI kernel is a PE image for machine 0xaa64.
kernel_image_arch() {
    local hex pe
    hex=$(head -c 4096 | od -A n -t x1 -v | tr -d ' \n')
    if [ "${hex:1028:8}" = 48647253 ]; then
        echo x86_64
    elif [ "${hex:0:4}" = 4d5a ] && [ "${#hex}" -ge 128 ]; then
        pe=$(( 16#${hex:126:2}${hex:124:2}${hex:122:2}${hex:120:2} ))
        if [ $(( pe * 2 + 12 )) -le "${#hex}" ] && [ "${hex:$((pe * 2)):8}" = 50450000 ] \
            && [ "${hex:$((pe * 2 + 10)):2}${hex:$((pe * 2 + 8)):2}" = aa64 ]; then
            echo arm64
        fi
    fi
    return 0
}

# iso_extract <iso-url> <directory> <path-in-iso>...: copies those files out of
# an ISO9660 image (https://, http:// or file://) into the directory, named as
# in the image, reading only the volume descriptor, the directories on each
# path and the files themselves through range requests: a live ISO's kernel and
# initrd cost about 160 MB of a 2-6 GB image. Prints "current" when the
# directory already holds them from the same image (volume id, creation time
# and size match), "extracted" after copying; fails with a message otherwise.
iso_extract() {
    python3 -I - "$@" <<'PY'
import os, struct, sys, urllib.request

url, dest, paths = sys.argv[1], sys.argv[2], sys.argv[3:]
S = 2048

def stream(off, n):
    if url.startswith('file://'):
        f = open(url[7:], 'rb')
        f.seek(off)
        return f
    req = urllib.request.Request(url, headers={'Range': 'bytes=%d-%d' % (off, off + n - 1)})
    r = urllib.request.urlopen(req, timeout=60)
    if r.status != 206:
        r.close()
        sys.exit('%s: the server does not support range requests' % url)
    return r

def read(off, n):
    with stream(off, n) as f:
        data = f.read(n)
    if len(data) != n:
        sys.exit('%s: short read' % url)
    return data

def entries(lba, size):
    data, i = read(lba * S, size), 0
    while i < len(data):
        n = data[i]
        if n == 0:
            i = (i // S + 1) * S
            continue
        rec, i = data[i:i + n], i + n
        raw = rec[33:33 + rec[32]]
        if raw in (b'\0', b'\1'):
            continue
        names = {raw.decode('latin-1').split(';')[0].rstrip('.').lower()}
        j = 33 + len(raw) + (1 - len(raw) % 2)
        while j + 4 <= len(rec) and rec[j + 2] >= 4:
            if rec[j:j + 2] == b'NM':
                names.add(rec[j + 5:j + rec[j + 2]].decode('utf-8', 'replace').lower())
            j += rec[j + 2]
        yield names, struct.unpack_from('<I', rec, 2)[0], struct.unpack_from('<I', rec, 10)[0], rec[25]

def locate(path):
    lba, size = struct.unpack_from('<I', pvd, 158)[0], struct.unpack_from('<I', pvd, 166)[0]
    parts = [x for x in path.split('/') if x]
    for k, part in enumerate(parts):
        last = k == len(parts) - 1
        for names, ext, ln, flags in entries(lba, size):
            if part.lower() in names and bool(flags & 2) != last:
                if flags & 0x80:
                    sys.exit('%s: %s spans several extents' % (url, path))
                lba, size = ext, ln
                break
        else:
            sys.exit('%s: %s is not in the image' % (url, path))
    return lba, size

try:
    pvd = read(16 * S, S)
    if pvd[:6] != b'\x01CD001':
        sys.exit('%s: not an ISO9660 image' % url)
    stamp = '%s|%s|%d' % (pvd[40:72].decode('latin-1').strip(), pvd[813:829].decode('latin-1'),
                          struct.unpack_from('<I', pvd, 80)[0])
    stamp_file = os.path.join(dest, '.iso-stamp')
    targets = [(x, os.path.join(dest, x.rstrip('/').rsplit('/', 1)[-1])) for x in paths]
    try:
        with open(stamp_file) as f:
            same = f.read().strip() == stamp
    except OSError:
        same = False
    if same and all(os.path.isfile(t) and os.path.getsize(t) > 0 for _, t in targets):
        print('current')
        sys.exit(0)
    os.makedirs(dest, exist_ok=True)
    if os.path.exists(stamp_file):
        os.remove(stamp_file)
    for path, target in targets:
        lba, size = locate(path)
        got = 0
        with stream(lba * S, size) as f, open(target + '.part', 'wb') as out:
            while got < size:
                chunk = f.read(min(1 << 20, size - got))
                if not chunk:
                    break
                out.write(chunk)
                got += len(chunk)
        if got != size:
            os.remove(target + '.part')
            sys.exit('%s: %s: short read' % (url, path))
        os.chmod(target + '.part', 0o644)
        os.replace(target + '.part', target)
    with open(stamp_file, 'w') as f:
        f.write(stamp + '\n')
    print('extracted')
except (OSError, ValueError, struct.error) as e:
    sys.exit('%s: %s' % (url, e))
PY
}

# live_files <iso-url> <cache-name> <arch> <path-in-iso>...: keeps those files
# of a live ISO (the kernel first) in PXE_HTTP_DIR/live/<cache-name>/ and sets
# LIVE_BASE to their URL on this server. Fails, so the entry is left out, when
# the ISO can't be read or its kernel isn't for <arch> (x86_64 or arm64).
live_files() {
    local url=$1 name=$2 arch=$3 dir status
    shift 3
    dir="$PXE_HTTP_DIR/live/$name"
    LIVE_BASE=""
    if ! status=$(iso_extract "$url" "$dir" "$@" 2>&1); then
        echo "  [WARNING] could not read ${url##*/}: ${status##*$'\n'}"
        return 1
    fi
    if [ "$(kernel_image_arch <"$dir/${1##*/}")" != "$arch" ]; then
        echo "  [WARNING] $1 in ${url##*/} is not an $arch kernel; leaving it out."
        return 1
    fi
    [ "$status" = extracted ] && echo "  $name: copied $(printf '%s ' "${@##*/}")out of ${url##*/}"
    LIVE_BASE="http://${PXE_SERVER}/pxe/live/$name"
}

# Kernel arguments for the live entries. Both live systems download the whole ISO
# into the initramfs root, which the kernel caps at half the RAM when it is a
# tmpfs; naming a root (root=/dev/ram0, as Ubuntu's netboot guide does) makes it
# an uncapped ramfs, so a client needs about the ISO's size in RAM plus room to
# run, not twice it. cloud-config-url=/dev/null stops Ubuntu's cloud-init from
# taking url= as its own seed and downloading the ISO a second time.
# The live system downloads the ISO itself with busybox wget, which checks no
# server certificate (Debian's busybox says so; Ubuntu's hands https to
# "openssl s_client", which carries on after a failed check), so live_iso_url
# gives it plain http, as Ubuntu's guide does, rather than a TLS connection that
# authenticates nothing and can fail on a cipher mismatch.
LIVE_ARGS_DEBIAN="boot=live root=/dev/ram0"
LIVE_ARGS_UBUNTU="boot=casper netboot=url root=/dev/ram0 ramdisk_size=1500000 cloud-config-url=/dev/null ip=dhcp"

# live_iso_url <url>: the address a live system downloads its ISO from (http).
live_iso_url() { echo "http://${1#*://}"; }

# emit_live_entry <label> <base-url> <kernel> <initrd> <kernel arguments> [<shim-url>]:
# the menu stanza that boots a kernel and initrd kept by live_files, through the
# distribution's shim when one is given (iPXE skips it with Secure Boot off).
emit_live_entry() {
    printf '\n:%s\nkernel %s/%s\ninitrd %s/%s\nimgargs %s initrd=%s %s\n' "$1" "$2" "$3" "$2" "$4" "$3" "$4" "$5"
    [ -z "${6:-}" ] || printf 'shim %s\n' "$6"
    printf 'boot || shell\n'
}

# prune_live_files <menu>: removes the live files the menu no longer names.
prune_live_files() {
    local d
    [ -n "$PXE_HTTP_DIR" ] && [ -d "$PXE_HTTP_DIR/live" ] || return 0
    for d in "$PXE_HTTP_DIR"/live/*/; do
        [ -d "$d" ] || continue
        d=${d%/}
        if ! grep -Fq "/pxe/live/${d##*/}/" "$1"; then
            rm -rf -- "$d"
            echo "  removed live/${d##*/} (no longer in the menu)"
        fi
    done
    return 0
}

# pxe_interface: the interface that holds PXE_TFTP_IP, if any.
pxe_interface() {
    ip -o -4 addr show 2>/dev/null | awk -v ip="$PXE_TFTP_IP" '{split($4, a, "/"); if (a[1] == ip) { print $2; exit }}'
}

# render_proxy_dhcp_conf: the dnsmasq proxy-DHCP configuration. Plain PXE
# firmware gets the iPXE binary for its type from pxe-service; iPXE (user
# class "iPXE" or option 175) gets default.ipxe from dhcp-boot, kept last
# because a later match overrides an earlier one (ipxe.org/appnote/proxydhcp).
# dnsmasq sets the PXE discovery control (option 43, suboption 6) itself.
render_proxy_dhcp_conf() {
    local network=${PXE_LAN_CIDR%/*} prefix=${PXE_LAN_CIDR#*/} x64 arm64
    x64=$(uefi_boot_file x86_64)
    arm64=$(uefi_boot_file arm64)
    cat <<EOF
# Generated by update-pxe-images.sh (ENABLE_PROXY_DHCP). Proxy DHCP only: the
# router hands out addresses; this answers the PXE part. No DNS, no TFTP and no
# lease file (dnsmasq opens one even in proxy mode unless told not to).
port=0
leasefile-ro
dhcp-range=${network},proxy,$(cidr_netmask "$prefix")
EOF
    if [ -n "$PROXY_DHCP_INTERFACE" ]; then
        # bind-dynamic binds the DHCP sockets to this interface alone, so another
        # DHCP server on this host (libvirt, podman) can still use port 67.
        printf 'interface=%s\nbind-dynamic\n' "$PROXY_DHCP_INTERFACE"
    fi
    cat <<EOF
dhcp-no-override
dhcp-userclass=set:ipxe,iPXE
dhcp-match=set:ipxe,175
pxe-service=tag:!ipxe,X86PC,iPXE,undionly.kpxe,${PXE_TFTP_IP}
pxe-service=tag:!ipxe,BC_EFI,iPXE,${x64},${PXE_TFTP_IP}
pxe-service=tag:!ipxe,X86-64_EFI,iPXE,${x64},${PXE_TFTP_IP}
# 11: ARM64 UEFI (numeric, so older dnsmasq without the ARM64_EFI name accepts it)
pxe-service=tag:!ipxe,11,iPXE,${arm64},${PXE_TFTP_IP}
dhcp-boot=tag:ipxe,default.ipxe,,${PXE_TFTP_IP}
EOF
}

# render_proxy_dhcp_unit <dnsmasq>: a dnsmasq instance of its own, reading only
# PROXY_DHCP_CONF, so a system dnsmasq (if any) is unaffected.
render_proxy_dhcp_unit() {
    cat <<EOF
[Unit]
Description=lan-ipxe proxy DHCP (PXE boot information only: no leases, DNS or TFTP)
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=$1 --keep-in-foreground --conf-file=${PROXY_DHCP_CONF} --pid-file=/run/lan-ipxe-proxydhcp.pid
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
}

# render_pxe_firewalld_service: the ports clients use once they have an
# address: proxy DHCP (4011), TFTP (with firewalld's TFTP helper) and the HTTP
# port the menu's files are served on.
render_pxe_firewalld_service() {
    cat <<EOF
<?xml version="1.0" encoding="utf-8"?>
<service>
  <short>lan-ipxe PXE server</short>
  <description>Proxy DHCP (4011/udp), TFTP and the HTTP port that update-pxe-images.sh serves the iPXE menu's files on.</description>
  <include service="proxy-dhcp"/>
  <include service="tftp"/>
  <port protocol="tcp" port="${PXE_HTTP_PORT}"/>
</service>
EOF
}

# render_pxe_firewalld_policy <name> <ingress-zone>: <name> is lan (the PXE
# service, from the zone LAN sources land in) or discover (DHCP discovery,
# which comes from 0.0.0.0 before the client has an address, so it lands in
# the receiving interface's zone; only that source and port are accepted).
render_pxe_firewalld_policy() {
    printf '<?xml version="1.0" encoding="utf-8"?>\n<policy target="CONTINUE">\n'
    if [ "$1" = lan ]; then
        printf '  <short>lan-ipxe PXE server</short>\n'
        printf '  <description>Opens the lan-ipxe-pxe service to LAN clients (written by update-pxe-images.sh).</description>\n'
        printf '  <ingress-zone name="%s"/>\n  <egress-zone name="HOST"/>\n' "$2"
        printf '  <service name="lan-ipxe-pxe"/>\n'
    else
        printf '  <short>lan-ipxe PXE discovery</short>\n'
        printf '  <description>Accepts DHCP discovery (from 0.0.0.0, to 67/udp) for the lan-ipxe proxy DHCP (written by update-pxe-images.sh).</description>\n'
        printf '  <ingress-zone name="%s"/>\n  <egress-zone name="HOST"/>\n' "$2"
        printf '  <rule family="ipv4">\n    <source address="0.0.0.0/32"/>\n    <port port="67" protocol="udp"/>\n    <accept/>\n  </rule>\n'
    fi
    printf '</policy>\n'
}

# install_if_changed <rendered-file> <destination> <mode>: installs only when
# the content differs; prints "changed" when it wrote the file.
install_if_changed() {
    if [ -f "$2" ] && cmp -s "$1" "$2"; then
        return 0
    fi
    mkdir -p "$(dirname "$2")"
    install -m "$3" "$1" "$2"
    echo changed
}

# ipxe_build_groups <machine>: the iPXE builds for a host of that architecture
# (uname -m), one make run per line: "<cross-prefix, or - for native> <target>...".
# The host's own architecture builds natively; an x86_64 host also builds ARM64
# when the IPXE_ARM64_CROSS compiler is installed.
ipxe_build_groups() {
    case "$1" in
        x86_64)
            echo "- bin-x86_64-efi/snponly.efi bin/undionly.kpxe"
            if command -v "${IPXE_ARM64_CROSS}gcc" >/dev/null 2>&1; then
                echo "${IPXE_ARM64_CROSS} bin-arm64-efi/snponly.efi"
            fi
            ;;
        aarch64|arm64)
            echo "- bin-arm64-efi/snponly.efi"
            ;;
    esac
    return 0
}

# ipxe_target_dest <target>: "<TFTP file name> <file(1) magic or ->" for a built target.
ipxe_target_dest() {
    case "$1" in
        bin-x86_64-efi/snponly.efi) echo "ipxe.efi PE32+" ;;
        bin-arm64-efi/snponly.efi)  echo "ipxe-arm64.efi PE32+" ;;
        bin/undionly.kpxe)          echo "undionly.kpxe -" ;;
        *) return 1 ;;
    esac
}
#--- End PXE server helpers ---------------------------------------------------

# apply_pxe_firewall: opens the PXE server through two firewalld policies.
# Policies live in files of their own, so the workstation setup scripts (which
# rewrite their zones whole) leave them alone.
apply_pxe_firewall() {
    local fw=${SYSTEM_ROOT}/etc/firewalld tmp iface zif zsrc changed=""
    tmp=$(mktemp -d)
    iface=$(pxe_interface)
    zif=""
    if [ -n "$iface" ]; then
        zif=$(firewall-cmd --get-zone-of-interface="$iface" 2>/dev/null) || zif=""
    fi
    [ -n "$zif" ] || zif=$(firewall-cmd --get-default-zone)
    zsrc=$(firewall-cmd --get-zone-of-source="$PXE_LAN_CIDR" 2>/dev/null) || zsrc=$zif
    render_pxe_firewalld_service >"$tmp/svc"
    render_pxe_firewalld_policy lan "$zsrc" >"$tmp/lan"
    render_pxe_firewalld_policy discover "$zif" >"$tmp/discover"
    changed+=$(install_if_changed "$tmp/svc" "$fw/services/lan-ipxe-pxe.xml" 644)
    changed+=$(install_if_changed "$tmp/lan" "$fw/policies/lan-ipxe-pxe.xml" 644)
    changed+=$(install_if_changed "$tmp/discover" "$fw/policies/lan-ipxe-pxe-dhcp.xml" 644)
    rm -rf "$tmp"
    if [ -n "$changed" ]; then
        if firewall-cmd --check-config >/dev/null && firewall-cmd --reload >/dev/null; then
            echo "  firewalld: PXE ports opened (LAN zone ${zsrc}; DHCP discovery on ${zif})"
        else
            echo "  [ERROR] firewalld rejected the lan-ipxe PXE policies; check firewall-cmd --check-config."
        fi
    else
        echo "  firewalld: PXE policies current (LAN zone ${zsrc}; DHCP discovery on ${zif})"
    fi
}

# setup_proxy_dhcp: installs the proxy-DHCP config and unit, validates the
# config with dnsmasq, (re)starts the service when either changed, and opens
# the firewall. In test mode it only writes the files under ./pxe_test.
setup_proxy_dhcp() {
    local dnsmasq tmp changed=""
    echo "Proxy DHCP (PXE answers from ${PXE_TFTP_IP}; the router keeps handing out addresses)..."
    dnsmasq=$(command -v dnsmasq || true)
    if [ -z "$dnsmasq" ]; then
        if [ "$DRY_RUN" != "true" ]; then
            echo "  [WARNING] dnsmasq is not installed; install it (dnf/pacman install dnsmasq) and re-run."
            return 0
        fi
        dnsmasq=/usr/sbin/dnsmasq
    fi
    if [ -z "$PROXY_DHCP_INTERFACE" ]; then
        PROXY_DHCP_INTERFACE=$(pxe_interface)
        if [ -n "$PROXY_DHCP_INTERFACE" ]; then
            echo "  Answering on ${PROXY_DHCP_INTERFACE} (holds ${PXE_TFTP_IP})."
        elif [ "$DRY_RUN" != "true" ]; then
            echo "  [WARNING] no interface here holds ${PXE_TFTP_IP}; answering on every interface in ${PXE_LAN_CIDR}."
        fi
    elif [ "$DRY_RUN" != "true" ] && ! ip link show "$PROXY_DHCP_INTERFACE" >/dev/null 2>&1; then
        echo "  [WARNING] PROXY_DHCP_INTERFACE ${PROXY_DHCP_INTERFACE} does not exist; nothing is answered until it does."
    fi
    tmp=$(mktemp -d)
    render_proxy_dhcp_conf >"$tmp/conf"
    if [ -x "$dnsmasq" ] && ! "$dnsmasq" --test --conf-file="$tmp/conf" >/dev/null 2>&1; then
        echo "  [ERROR] dnsmasq rejects the generated proxy-DHCP config; not installing it:"
        "$dnsmasq" --test --conf-file="$tmp/conf" 2>&1 | sed 's/^/    /'
        rm -rf "$tmp"
        return 0
    fi
    render_proxy_dhcp_unit "$dnsmasq" >"$tmp/unit"
    changed+=$(install_if_changed "$tmp/conf" "${SYSTEM_ROOT}${PROXY_DHCP_CONF}" 644)
    changed+=$(install_if_changed "$tmp/unit" "${SYSTEM_ROOT}${PROXY_DHCP_UNIT}" 644)
    rm -rf "$tmp"
    if [ "$DRY_RUN" = "true" ]; then
        echo "  TEST MODE: wrote ${SYSTEM_ROOT}${PROXY_DHCP_CONF} and its unit; systemd/firewalld untouched."
        return 0
    fi
    [ -n "$changed" ] && systemctl daemon-reload
    systemctl enable lan-ipxe-proxydhcp.service >/dev/null 2>&1 || true
    if [ -n "$changed" ] || ! systemctl is-active --quiet lan-ipxe-proxydhcp.service; then
        systemctl restart lan-ipxe-proxydhcp.service || true
    fi
    if systemctl is-active --quiet lan-ipxe-proxydhcp.service; then
        echo "  lan-ipxe-proxydhcp.service: running"
    else
        echo "  [ERROR] lan-ipxe-proxydhcp.service did not start; see journalctl -u lan-ipxe-proxydhcp"
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        apply_pxe_firewall
    fi
    echo "  Turn off Network Boot and the TFTP Server option (66) in the router's DHCP settings,"
    echo "  so only this server answers PXE (otherwise ARM64 and BIOS clients may take the router's x86 file)."
}

# remove_proxy_dhcp: undoes setup_proxy_dhcp after ENABLE_PROXY_DHCP is turned off.
remove_proxy_dhcp() {
    local fw=${SYSTEM_ROOT}/etc/firewalld f removed=""
    [ "$DRY_RUN" = "true" ] && return 0
    if [ -f "$PROXY_DHCP_UNIT" ]; then
        systemctl disable --now lan-ipxe-proxydhcp.service >/dev/null 2>&1 || true
        rm -f "$PROXY_DHCP_UNIT" "$PROXY_DHCP_CONF"
        systemctl daemon-reload
        removed=1
    fi
    for f in "$fw/policies/lan-ipxe-pxe.xml" "$fw/policies/lan-ipxe-pxe-dhcp.xml" "$fw/services/lan-ipxe-pxe.xml"; do
        [ -e "$f" ] && { rm -f "$f"; removed=1; }
    done
    if [ -n "$removed" ]; then
        command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1 && firewall-cmd --reload >/dev/null
        echo "Proxy DHCP: removed (ENABLE_PROXY_DHCP is off)."
    fi
}

# build_ipxe: builds the pinned iPXE with the chain script embedded and installs
# the binaries into TFTP_DIR. Each build (native, ARM64 cross) rebuilds only when
# the source commit, script or compiler prefix changes, and a failed build leaves
# that build's existing binaries in place without holding up the others.
# NO_WERROR=1: iPXE builds with -Werror, and newer GCC (16 here) warns about
# code that is fine (an ignored regparm attribute, unused driver variables).
build_ipxe() {
    local src=${IPXE_BUILD_DIR}/src script=${IPXE_BUILD_DIR}/embed.ipxe
    local tool missing=() groups=() group cross rest label stamp want log target dest magic
    local -a targets
    echo "Building iPXE ${IPXE_GIT_TAG} with the menu chain embedded..."
    for tool in git make gcc perl; do
        command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "  [WARNING] missing build tools (${missing[*]}); keeping the existing iPXE binaries."
        return 0
    fi
    mapfile -t groups < <(ipxe_build_groups "$(uname -m)")
    if [ "${#groups[@]}" -eq 0 ]; then
        echo "  [WARNING] no iPXE build for a $(uname -m) host; keeping the existing iPXE binaries."
        return 0
    fi
    if [ "$(uname -m)" = x86_64 ] && [ "${#groups[@]}" -eq 1 ]; then
        echo "  ARM64: ${IPXE_ARM64_CROSS}gcc is not installed; ipxe-arm64.efi stays as it is."
    fi
    mkdir -p "$IPXE_BUILD_DIR"
    render_chain_script >"${script}.new" && mv -f "${script}.new" "$script"
    # Fetch only when the pinned commit is not already checked out.
    if [ ! -d "${IPXE_BUILD_DIR}/.git" ]; then
        git init -q "$IPXE_BUILD_DIR" || return 0
    fi
    if [ "$(git -C "$IPXE_BUILD_DIR" rev-parse -q --verify HEAD 2>/dev/null)" != "$IPXE_GIT_COMMIT" ]; then
        if ! git -C "$IPXE_BUILD_DIR" fetch -q --depth 1 "$IPXE_GIT_URL" "refs/tags/${IPXE_GIT_TAG}" \
            || ! git -C "$IPXE_BUILD_DIR" -c advice.detachedHead=false checkout -q -f FETCH_HEAD; then
            echo "  [WARNING] could not fetch iPXE ${IPXE_GIT_TAG}; keeping the existing binaries."
            return 0
        fi
        if [ "$(git -C "$IPXE_BUILD_DIR" rev-parse HEAD)" != "$IPXE_GIT_COMMIT" ]; then
            echo "  [ERROR] iPXE ${IPXE_GIT_TAG} is not commit ${IPXE_GIT_COMMIT}; not building."
            return 0
        fi
    fi
    for group in "${groups[@]}"; do
        read -r cross rest <<<"$group"
        read -ra targets <<<"$rest"
        [ "$cross" = - ] && cross=""
        label=${cross%-}
        label=${label:-native}
        stamp="${IPXE_BUILD_DIR}/.lan-ipxe-stamp-${label}"
        log="${IPXE_BUILD_DIR}/build-${label}.log"
        want="${IPXE_GIT_COMMIT} $(sha256sum "$script" | cut -d' ' -f1) ${cross:--} ${targets[*]}"
        if [ ! -f "$stamp" ] || [ "$(cat "$stamp")" != "$want" ]; then
            rm -f "$stamp"
            if ! make -C "$src" -j"$(nproc)" "${targets[@]}" EMBED="$(realpath "$script")" NO_WERROR=1 \
                ${cross:+"CROSS=$cross"} >"$log" 2>&1; then
                echo "  [WARNING] iPXE ${label} build failed (see ${log}); keeping the binaries it would replace."
                continue
            fi
            printf '%s\n' "$want" >"$stamp"
        fi
        for target in "${targets[@]}"; do
            read -r dest magic <<<"$(ipxe_target_dest "$target")"
            install_ipxe_binary "$src/$target" "$TFTP_DIR/$dest" "${magic#-}"
        done
    done
}

# install_ipxe_binary <built> <destination> <file-magic>: atomic install of a
# built binary that exists, is non-empty and (with a magic) has the right type.
install_ipxe_binary() {
    local tmp
    [ -s "$1" ] || return 0
    if [ -n "$3" ] && ! file "$1" | grep -q "$3"; then
        echo "  [ERROR] $1 is not a $3 image; not installing."
        return 0
    fi
    if cmp -s "$1" "$2"; then
        echo "  $(basename "$2"): current"
        return 0
    fi
    tmp=$(mktemp "${2}.XXXXXX")
    install -m 644 "$1" "$tmp" && mv -f "$tmp" "$2"
    echo "  $(basename "$2"): installed (embedded chain to tftp://${PXE_TFTP_IP}/default.ipxe)"
}

# sha256_is <file> <sha256>: whether the file exists with that content.
sha256_is() {
    [ -f "$1" ] && [ "$(sha256sum "$1" | cut -d' ' -f1)" = "$2" ]
}

# fetch_pinned <url> <destination> <sha256>: downloads, checks the sha256 and
# moves the file into place; on any failure the existing file stays.
fetch_pinned() {
    local tmp
    tmp=$(mktemp "${2}.XXXXXX") || return 1
    if ! curl -fsSL --max-time 300 --connect-timeout 10 -o "$tmp" "$1"; then
        echo "  [ERROR] download failed: $1"
        rm -f "$tmp"; return 1
    fi
    if ! sha256_is "$tmp" "$3"; then
        echo "  [ERROR] $1 does not match its pinned sha256; not installing it."
        rm -f "$tmp"; return 1
    fi
    chmod 644 "$tmp" && mv -f "$tmp" "$2"
}

# install_secure_boot_ipxe: puts iPXE's signed shim and snponly.efi for x86_64
# and ARM64 UEFI clients in TFTP_DIR/<arch>-sb/. snponly.efi comes out of the
# pinned release tarball (kept in IPXE_SB_CACHE_DIR), the shim is pinned on its
# own; a failed download keeps whatever is installed.
install_secure_boot_ipxe() {
    local bundle=${IPXE_SB_CACHE_DIR}/ipxeboot.tar.gz arch dir shim sum tmp have_bundle=""
    echo "Secure Boot: iPXE's signed shim and snponly.efi for UEFI clients..."
    mkdir -p "$IPXE_SB_CACHE_DIR"
    if sha256_is "$bundle" "$IPXE_SB_BUNDLE_SHA256" \
        || fetch_pinned "$IPXE_SB_BUNDLE_URL" "$bundle" "$IPXE_SB_BUNDLE_SHA256"; then
        have_bundle=1
    fi
    for arch in x86_64 arm64; do
        read -r dir shim <<<"$(sb_boot_dir "$arch")"
        mkdir -p "$TFTP_DIR/$dir"
        if [ -n "$have_bundle" ]; then
            tmp=$(mktemp "$TFTP_DIR/$dir/.snponly.efi.XXXXXX")
            if tar -xzf "$bundle" -O "ipxeboot/$dir/snponly.efi" >"$tmp" 2>/dev/null && file "$tmp" | grep -q 'PE32+'; then
                if cmp -s "$tmp" "$TFTP_DIR/$dir/snponly.efi"; then
                    rm -f "$tmp"
                    echo "  $dir/snponly.efi: current"
                else
                    chmod 644 "$tmp" && mv -f "$tmp" "$TFTP_DIR/$dir/snponly.efi"
                    echo "  $dir/snponly.efi: installed (iPXE ${IPXE_GIT_TAG}, signed by the iPXE Secure Boot CA)"
                fi
            else
                rm -f "$tmp"
                echo "  [ERROR] $dir/snponly.efi is missing from ${IPXE_SB_BUNDLE_URL}."
            fi
        fi
        sum=$IPXE_SB_SHIM_X64_SHA256
        [ "$arch" = arm64 ] && sum=$IPXE_SB_SHIM_AA64_SHA256
        if sha256_is "$TFTP_DIR/$dir/$shim" "$sum"; then
            echo "  $dir/$shim: current"
        elif fetch_pinned "${IPXE_SB_SHIM_BASE}/ipxe-${shim#snponly-}" "$TFTP_DIR/$dir/$shim" "$sum"; then
            echo "  $dir/$shim: installed (iPXE shim, signed by Microsoft)"
        fi
        if [ "$(uefi_boot_file "$arch")" != "$dir/$shim" ]; then
            echo "  [WARNING] $arch UEFI clients keep the unsigned iPXE until the files above are in place;"
            echo "            with Secure Boot on, their firmware refuses it."
        fi
    done
}

# --- Debian ---
get_debian_version() {
    local arch=$1
    # Debian arch in URL: amd64, arm64
    curl -sL --max-time 20 --connect-timeout 5 "${PURDUE_MIRROR}/debian-cd/current-live/${arch}/iso-hybrid/" | \
        grep -oP 'debian-live-\K[\d\.]+(?=-'"${arch}"'-gnome\.iso)' | head -n 1
}

# --- Fedora ---
get_fedora_version() {
    local arch=$1 # x86_64, aarch64
    # Scrape the RCAC mirror's releases/ listing, newest first
    
    local versions
    versions=$(curl -sL --max-time 20 --connect-timeout 5 "${FEDORA_MIRROR_BASE}/" | grep -oP 'href="\K\d+(?=/")' | sort -rV)
    for ver in $versions; do
        # Check if directories exist
        if check_url_exists "${FEDORA_MIRROR_BASE}/${ver}/Workstation/${arch}/iso/"; then
             echo "$ver"
             return 0
        fi
    done
    echo ""
}
# Returns "<flavor_dir>|<iso_name>" so callers can emit the right directory in iPXE.
# Fedora 44 promoted KDE Plasma from a Spin to a top-level Edition: ISO moved from
# Spins/ to KDE/ and the filename changed from Fedora-KDE-Live-* to
# Fedora-KDE-Desktop-Live-*. We try the new location first and fall back to Spins.
get_fedora_iso() {
    local ver=$1
    local variant=$2 # gnome, kde, xfce
    local arch=$3    # x86_64, aarch64
    local url_base="${FEDORA_MIRROR_BASE}/${ver}"
    local iso=""

    case "$variant" in
        gnome)
            iso=$(curl -sL --max-time 20 --connect-timeout 5 "${url_base}/Workstation/${arch}/iso/" 2>/dev/null | \
                grep -oP "Fedora-Workstation-Live-[^\"]*${arch}\.iso" | head -n 1)
            [ -n "$iso" ] && echo "Workstation|${iso}"
            ;;
        kde)
            iso=$(curl -sL --max-time 20 --connect-timeout 5 "${url_base}/KDE/${arch}/iso/" 2>/dev/null | \
                grep -oP "Fedora-KDE-Desktop-Live-[^\"]*${arch}\.iso" | head -n 1)
            if [ -n "$iso" ]; then
                echo "KDE|${iso}"
            else
                iso=$(curl -sL --max-time 20 --connect-timeout 5 "${url_base}/Spins/${arch}/iso/" 2>/dev/null | \
                    grep -oP "Fedora-KDE-Live-[^\"]*${arch}\.iso" | head -n 1)
                [ -n "$iso" ] && echo "Spins|${iso}"
            fi
            ;;
        xfce)
            iso=$(curl -sL --max-time 20 --connect-timeout 5 "${url_base}/Spins/${arch}/iso/" 2>/dev/null | \
                grep -oP "Fedora-Xfce-Live-[^\"]*${arch}\.iso" | head -n 1)
            [ -n "$iso" ] && echo "Spins|${iso}"
            ;;
    esac
    # Always succeed: callers use `_g=$(get_fedora_iso ...)`, and under `set -e`
    # a non-zero return from the trailing `[ -n "$iso" ] && echo` (when a variant
    # is missing) would abort the ENTIRE script, defeating the SKIP_FEDORA logic.
    return 0
}

# --- Rocky ---
# Some Rocky mirrors use 'live' (lowercase), others 'Live'. Detect once and reuse.
get_rocky_live_dir() {
    local ver=$1
    local arch=$2
    for dir in "live" "Live"; do
        if check_url_exists "${PURDUE_MIRROR}/rocky/${ver}/${dir}/${arch}/"; then
            echo "$dir"
            return 0
        fi
    done
    echo ""
}
get_rocky_version() {
    local arch=$1 # x86_64, aarch64
    local versions
    versions=$(curl -sL --max-time 20 --connect-timeout 5 "${PURDUE_MIRROR}/rocky/" | grep -oP 'href="\K[\d\.]+(?=/")' | sort -rV)
    for ver in $versions; do
        if [ -n "$(get_rocky_live_dir "$ver" "$arch")" ]; then
            echo "$ver"
            return 0
        fi
    done
    echo ""
}
get_rocky_iso() {
    local ver=$1
    local variant=$2 # gnome (Workstation), kde, xfce
    local arch=$3    # x86_64, aarch64
    local live_dir=$4

    local iso_pattern=""
    case "$variant" in
        gnome) iso_pattern="href=\"\KRocky-[\d\.\-]+-Workstation(-Live)?-${arch}[^\"]*\.iso" ;;
        kde)   iso_pattern="href=\"\KRocky-[\d\.\-]+-KDE(-Live)?-${arch}[^\"]*\.iso" ;;
        xfce)  iso_pattern="href=\"\KRocky-[\d\.\-]+-XFCE(-Live)?-${arch}[^\"]*\.iso" ;;
    esac

    curl -sL --max-time 20 --connect-timeout 5 "${PURDUE_MIRROR}/rocky/${ver}/${live_dir}/${arch}/" | grep -oP "$iso_pattern" | head -n 1
}

# --- Arch Linux (official live ISO, x86_64) ---
# The mirror keeps each monthly release in iso/YYYY.MM.DD/ (iso/latest links to
# the newest). The menu pins the exact release found here, so the kernel,
# initramfs and airootfs always come from one release even if latest moves
# while a client boots.
ARCH_MIRROR_BASE="${PURDUE_MIRROR}/archlinux/iso"
get_arch_release() {
    local rel base
    for rel in $(curl -sL --max-time 20 --connect-timeout 5 "${ARCH_MIRROR_BASE}/" \
            | grep -oP 'href="\K\d{4}\.\d{2}\.\d{2}(?=/")' | sort -rV); do
        base="${ARCH_MIRROR_BASE}/${rel}/arch"
        if check_url_exists "${base}/boot/x86_64/vmlinuz-linux" \
           && check_url_exists "${base}/boot/x86_64/initramfs-linux.img" \
           && check_url_exists "${base}/x86_64/airootfs.sfs" \
           && check_url_exists "${base}/x86_64/airootfs.sha512"; then
            echo "$rel"
            return 0
        fi
    done
    echo ""
}

# --- Ubuntu LTS (desktop ISO, GNOME; ARM64 from cdimage.ubuntu.com) ---
# LTS = even-numbered year, .04 release. We pick the highest YY.04 with an even YY.
get_ubuntu_lts_version() {
    local versions
    versions=$(curl -sL --max-time 20 --connect-timeout 5 "${PURDUE_MIRROR}/ubuntu-releases/" | grep -oP 'href="\K\d+\.\d+(?=/")' | sort -rV | uniq)
    for ver in $versions; do
        local year="${ver%%.*}"
        local point="${ver##*.}"
        if (( year % 2 == 0 )) && [ "$point" = "04" ]; then
            if check_url_exists "${PURDUE_MIRROR}/ubuntu-releases/${ver}/"; then
                echo "$ver"
                return 0
            fi
        fi
    done
    echo ""
}
# get_ubuntu_iso <version> <amd64|arm64> <listing-url>: the newest point
# release's desktop ISO name in that directory (ubuntu-26.04.1-desktop-amd64.iso).
get_ubuntu_iso() {
    local ver=$1 arch=$2 rel
    rel=$(curl -sL --max-time 20 --connect-timeout 5 "$3/" | \
        grep -oP "ubuntu-\K${ver//./\\.}(\.\d+)?(?=-desktop-${arch}\.iso)" | sort -uV | tail -n 1)
    [ -n "$rel" ] && echo "ubuntu-${rel}-desktop-${arch}.iso"
    return 0
}

# ==========================================
# 1. TFTP Bootstrapping
# ==========================================
if [ "$ENABLE_TFTP_BOOTSTRAP" = "true" ]; then
    echo "Downloading iPXE binaries to $TFTP_DIR..."
    # x86_64
    echo "  [x86_64] ipxe.efi (Using snponly.efi for better UEFI keyboard compatibility)"
    # We save snponly.efi as ipxe.efi so we don't have to change DHCP server config.
    # All fetches use https + verification; a failed download leaves the existing
    # known-good binary untouched.
    fetch_verified "https://boot.ipxe.org/x86_64-efi/snponly.efi" "$TFTP_DIR/ipxe.efi" "PE32+" \
        || echo "  [WARNING] kept existing ipxe.efi (download/verify failed)."
    echo "  [Legacy] undionly.kpxe"
    fetch_verified "https://boot.ipxe.org/undionly.kpxe" "$TFTP_DIR/undionly.kpxe" "" \
        || echo "  [WARNING] kept existing undionly.kpxe (download failed)."
    # AArch64 (ARM64) - using ipxe.org stock snponly.efi
    if check_url_exists "https://boot.ipxe.org/arm64-efi/snponly.efi"; then
        echo "  [ARM64]  ipxe-arm64.efi (snponly.efi)"
        fetch_verified "https://boot.ipxe.org/arm64-efi/snponly.efi" "$TFTP_DIR/ipxe-arm64.efi" "PE32+" \
            || echo "  [WARNING] kept existing ipxe-arm64.efi (download/verify failed)."
    else
        echo "  [WARNING] Could not find stock arm64 snponly.efi. Skipping."
    fi
else
    echo "Skipping TFTP bootstrap download (Not enabled)."
fi

# ==========================================
# 1b. Embedded-script iPXE build (Optional)
# ==========================================
if [ "$ENABLE_IPXE_BUILD" = "true" ]; then
    build_ipxe
fi

# ==========================================
# 1c. Secure Boot iPXE for UEFI clients
# ==========================================
if [ "$ENABLE_SECURE_BOOT" = "true" ]; then
    install_secure_boot_ipxe
fi

# ==========================================
# 1d. autoexec.ipxe
# ==========================================
# iPXE looks for autoexec.ipxe next to itself before trusting DHCP; a build or
# firmware that finds it here goes straight to the menu instead of looping.
AUTOEXEC_TMP="$(mktemp "${TFTP_DIR}/.autoexec.ipxe.XXXXXX")"
render_chain_script >"$AUTOEXEC_TMP"
chmod 644 "$AUTOEXEC_TMP"
if cmp -s "$AUTOEXEC_TMP" "$TFTP_DIR/autoexec.ipxe"; then
    rm -f "$AUTOEXEC_TMP"
    echo "autoexec.ipxe: current"
else
    mv -f "$AUTOEXEC_TMP" "$TFTP_DIR/autoexec.ipxe"
    echo "autoexec.ipxe: published (chains tftp://${PXE_TFTP_IP}/default.ipxe)"
fi

# ==========================================
# 1e. Proxy DHCP (Optional)
# ==========================================
if [ "$ENABLE_PROXY_DHCP" = "true" ]; then
    setup_proxy_dhcp
else
    remove_proxy_dhcp
fi

# Check for Background Image (Required for Console)
if [ ! -f "$PXE_HTTP_DIR/bg.png" ]; then
    echo "Downloading background image to $PXE_HTTP_DIR/bg.png..."
    fetch_verified "https://boot.ipxe.org/ipxe.png" "$PXE_HTTP_DIR/bg.png" "PNG image data" \
        || echo "  [WARNING] Could not fetch a valid bg.png."
fi

# ==========================================
# 2. Local Arch Kernel (Optional)
# ==========================================
if [ "$ENABLE_LOCAL_ARCH" = "true" ]; then
    echo "Updating Local Arch Linux files from /srv/arch..."
    
    # Mount if not already mounted
    if ! mountpoint -q /srv/arch; then
        mount /srv/arch || { echo "  [ERROR] Failed to mount /srv/arch"; exit 1; }
        MOUNTED_ARCH="true"
    else
        MOUNTED_ARCH="false"
    fi

    # Check for vmlinuz in /srv/arch/boot or /srv/arch depending on partition layout
    if [ -f /srv/arch/boot/vmlinuz-linux ]; then
        cp -f /srv/arch/boot/vmlinuz-linux "$PXE_HTTP_DIR/vmlinuz-linux"
        cp -f /srv/arch/boot/initramfs-linux.img "$PXE_HTTP_DIR/initramfs-linux.img"
        chmod 644 "$PXE_HTTP_DIR/vmlinuz-linux" "$PXE_HTTP_DIR/initramfs-linux.img"
        echo "  Copied from /srv/arch/boot."
    else
        echo "  [WARNING] vmlinuz-linux not found in /srv/arch/boot."
    fi

    # Unmount if we mounted it
    if [ "$MOUNTED_ARCH" = "true" ]; then
        umount /srv/arch || echo "  [WARNING] Failed to unmount /srv/arch"
    fi
else
    echo "Skipping Local Arch Copy (Not enabled)."
fi

# ==========================================
# 3. Clonezilla (Netboot.xyz)
# ==========================================
echo "Processing Clonezilla..."
echo "  Using Netboot.xyz assets (${CLONEZILLA_TAG})"

# ==========================================
# 4. Version Scrape (x86_64)
# ==========================================
echo "Detecting x86_64 Versions..."

# Track which sections to skip rather than emit broken menu entries.
SKIP_DEBIAN_X86="false"
SKIP_FEDORA_X86="false"
SKIP_ROCKY_X86="false"
SKIP_UBUNTU_X86="false"
SKIP_ARCH_X86="false"

DEBIAN_VER_X86=$(get_debian_version "amd64")
DEBIAN_FLAVORS_X86=()
declare -A DEBIAN_LIVE_X86=()
if [ -n "$DEBIAN_VER_X86" ]; then
    for flavor in gnome kde xfce; do
        if live_files "${PURDUE_MIRROR}/debian-cd/current-live/amd64/iso-hybrid/debian-live-${DEBIAN_VER_X86}-amd64-${flavor}.iso" \
            "debian-live-${DEBIAN_VER_X86}-amd64-${flavor}" x86_64 live/vmlinuz live/initrd.img; then
            DEBIAN_FLAVORS_X86+=("$flavor")
            DEBIAN_LIVE_X86[$flavor]=$LIVE_BASE
        fi
    done
    if [ "${#DEBIAN_FLAVORS_X86[@]}" -eq 0 ]; then
        echo "  [WARNING] No Debian ${DEBIAN_VER_X86} live ISO could be read; skipping Debian x86_64."
        SKIP_DEBIAN_X86="true"
    fi
else
    echo "  [WARNING] Debian version scrape failed; skipping Debian x86_64."
    SKIP_DEBIAN_X86="true"
fi
echo "  Debian (x86_64):  ${DEBIAN_VER_X86:-?} (${DEBIAN_FLAVORS_X86[*]:-none})"

FEDORA_VER_X86=$(get_fedora_version "x86_64")
if [ -n "$FEDORA_VER_X86" ]; then
    _g=$(get_fedora_iso "$FEDORA_VER_X86" "gnome" "x86_64")
    _k=$(get_fedora_iso "$FEDORA_VER_X86" "kde"   "x86_64")
    _x=$(get_fedora_iso "$FEDORA_VER_X86" "xfce"  "x86_64")
    FEDORA_DIR_GNOME_X86="${_g%%|*}"; FEDORA_ISO_GNOME_X86="${_g#*|}"; [ "$_g" = "" ] && FEDORA_ISO_GNOME_X86=""
    FEDORA_DIR_KDE_X86="${_k%%|*}";   FEDORA_ISO_KDE_X86="${_k#*|}";   [ "$_k" = "" ] && FEDORA_ISO_KDE_X86=""
    FEDORA_DIR_XFCE_X86="${_x%%|*}";  FEDORA_ISO_XFCE_X86="${_x#*|}";  [ "$_x" = "" ] && FEDORA_ISO_XFCE_X86=""
    if [ -z "$FEDORA_ISO_GNOME_X86" ] && [ -z "$FEDORA_ISO_KDE_X86" ] && [ -z "$FEDORA_ISO_XFCE_X86" ]; then
        echo "  [WARNING] Fedora ${FEDORA_VER_X86} found but no ISOs matched; skipping Fedora x86_64."
        SKIP_FEDORA_X86="true"
    fi
else
    echo "  [WARNING] Fedora version scrape failed; skipping Fedora x86_64."
    SKIP_FEDORA_X86="true"
fi
echo "  Fedora (x86_64):  ${FEDORA_VER_X86:-?} (G: ${FEDORA_ISO_GNOME_X86:-none} | K: ${FEDORA_ISO_KDE_X86:-none}@${FEDORA_DIR_KDE_X86:-?})"

ROCKY_VER_X86=$(get_rocky_version "x86_64")
if [ -n "$ROCKY_VER_X86" ]; then
    ROCKY_LIVE_DIR_X86=$(get_rocky_live_dir "$ROCKY_VER_X86" "x86_64")
    ROCKY_ISO_GNOME_X86=$(get_rocky_iso "$ROCKY_VER_X86" "gnome" "x86_64" "$ROCKY_LIVE_DIR_X86")
    ROCKY_ISO_KDE_X86=$(get_rocky_iso "$ROCKY_VER_X86" "kde" "x86_64" "$ROCKY_LIVE_DIR_X86")
    ROCKY_ISO_XFCE_X86=$(get_rocky_iso "$ROCKY_VER_X86" "xfce" "x86_64" "$ROCKY_LIVE_DIR_X86")
    if [ -z "$ROCKY_ISO_GNOME_X86" ] && [ -z "$ROCKY_ISO_KDE_X86" ] && [ -z "$ROCKY_ISO_XFCE_X86" ]; then
        echo "  [WARNING] Rocky ${ROCKY_VER_X86} found but no ISOs matched; skipping Rocky x86_64."
        SKIP_ROCKY_X86="true"
    fi
else
    echo "  [WARNING] Rocky version scrape failed; skipping Rocky x86_64."
    SKIP_ROCKY_X86="true"
fi
echo "  Rocky (x86_64):   ${ROCKY_VER_X86:-?} (dir: ${ROCKY_LIVE_DIR_X86:-?}, G: ${ROCKY_ISO_GNOME_X86:-none})"

ARCH_RELEASE=$(get_arch_release)
if [ -z "$ARCH_RELEASE" ]; then
    echo "  [WARNING] No complete Arch Linux release found on the mirror; skipping Arch Linux."
    SKIP_ARCH_X86="true"
fi
echo "  Arch Linux:       ${ARCH_RELEASE:-?} (${ARCH_MIRROR_BASE}/${ARCH_RELEASE:-?}/)"

UBUNTU_VER_X86=$(get_ubuntu_lts_version)
if [ -n "$UBUNTU_VER_X86" ]; then
    UBUNTU_ISO_X86=$(get_ubuntu_iso "$UBUNTU_VER_X86" amd64 "${PURDUE_MIRROR}/ubuntu-releases/${UBUNTU_VER_X86}")
    if [ -z "$UBUNTU_ISO_X86" ] || ! live_files "${PURDUE_MIRROR}/ubuntu-releases/${UBUNTU_VER_X86}/${UBUNTU_ISO_X86}" \
            "${UBUNTU_ISO_X86%.iso}" x86_64 casper/vmlinuz casper/initrd EFI/boot/bootx64.efi; then
        echo "  [WARNING] No readable Ubuntu ${UBUNTU_VER_X86} desktop ISO (${UBUNTU_ISO_X86:-none}); skipping Ubuntu x86_64."
        SKIP_UBUNTU_X86="true"
    fi
    UBUNTU_LIVE_X86=$LIVE_BASE
else
    echo "  [WARNING] No Ubuntu LTS found on mirror; skipping Ubuntu."
    SKIP_UBUNTU_X86="true"
fi
UBUNTU_REL_X86=${UBUNTU_ISO_X86#ubuntu-}
UBUNTU_REL_X86=${UBUNTU_REL_X86%%-*}
echo "  Ubuntu LTS:       ${UBUNTU_REL_X86:-?} (ISO: ${UBUNTU_ISO_X86:-none})"

# ==========================================
# 5. Version Scrape (ARM64)
# ==========================================
echo "Detecting ARM64 Versions..."

UBUNTU_ISO_ARM=""
UBUNTU_LIVE_ARM=""
if [ -n "$UBUNTU_VER_X86" ]; then
    UBUNTU_ISO_ARM=$(get_ubuntu_iso "$UBUNTU_VER_X86" arm64 "${UBUNTU_CDIMAGE_BASE}/${UBUNTU_VER_X86}/release")
    if [ -n "$UBUNTU_ISO_ARM" ] && live_files "${UBUNTU_CDIMAGE_BASE}/${UBUNTU_VER_X86}/release/${UBUNTU_ISO_ARM}" \
            "${UBUNTU_ISO_ARM%.iso}" arm64 casper/vmlinuz casper/initrd EFI/boot/bootaa64.efi; then
        UBUNTU_LIVE_ARM=$LIVE_BASE
    fi
fi
UBUNTU_REL_ARM=${UBUNTU_ISO_ARM#ubuntu-}
UBUNTU_REL_ARM=${UBUNTU_REL_ARM%%-*}
echo "  Ubuntu (ARM64):  $([ -n "$UBUNTU_LIVE_ARM" ] && echo "$UBUNTU_REL_ARM" || echo Skipped)"

FEDORA_VER_ARM=$(get_fedora_version "aarch64")
if [ -n "$FEDORA_VER_ARM" ]; then
    _g=$(get_fedora_iso "$FEDORA_VER_ARM" "gnome" "aarch64")
    _k=$(get_fedora_iso "$FEDORA_VER_ARM" "kde"   "aarch64")
    _x=$(get_fedora_iso "$FEDORA_VER_ARM" "xfce"  "aarch64")
    FEDORA_DIR_GNOME_ARM="${_g%%|*}"; FEDORA_ISO_GNOME_ARM="${_g#*|}"; [ "$_g" = "" ] && FEDORA_ISO_GNOME_ARM=""
    FEDORA_DIR_KDE_ARM="${_k%%|*}";   FEDORA_ISO_KDE_ARM="${_k#*|}";   [ "$_k" = "" ] && FEDORA_ISO_KDE_ARM=""
    FEDORA_DIR_XFCE_ARM="${_x%%|*}";  FEDORA_ISO_XFCE_ARM="${_x#*|}";  [ "$_x" = "" ] && FEDORA_ISO_XFCE_ARM=""
    if [ -z "$FEDORA_ISO_GNOME_ARM" ] && [ -z "$FEDORA_ISO_KDE_ARM" ] && [ -z "$FEDORA_ISO_XFCE_ARM" ]; then
         FEDORA_VER_ARM=""
    fi
fi
echo "  Fedora (ARM64):  ${FEDORA_VER_ARM:-Skipped}"

ROCKY_VER_ARM=$(get_rocky_version "aarch64")
if [ -n "$ROCKY_VER_ARM" ]; then
    ROCKY_LIVE_DIR_ARM=$(get_rocky_live_dir "$ROCKY_VER_ARM" "aarch64")
    ROCKY_ISO_GNOME_ARM=$(get_rocky_iso "$ROCKY_VER_ARM" "gnome" "aarch64" "$ROCKY_LIVE_DIR_ARM")
    ROCKY_ISO_KDE_ARM=$(get_rocky_iso "$ROCKY_VER_ARM" "kde" "aarch64" "$ROCKY_LIVE_DIR_ARM")
    ROCKY_ISO_XFCE_ARM=$(get_rocky_iso "$ROCKY_VER_ARM" "xfce" "aarch64" "$ROCKY_LIVE_DIR_ARM")
    if [ -z "$ROCKY_ISO_GNOME_ARM" ] && [ -z "$ROCKY_ISO_KDE_ARM" ] && [ -z "$ROCKY_ISO_XFCE_ARM" ]; then
         ROCKY_VER_ARM=""
    fi
fi
echo "  Rocky (ARM64):   ${ROCKY_VER_ARM:-Skipped} (dir: ${ROCKY_LIVE_DIR_ARM:-?})"

# ==========================================
# 6. Generate iPXE
# ==========================================
echo "Generating $IPXE_FILE..."

cat > "$IPXE_FILE" <<EOF
#!ipxe

# Generated by update-pxe-images.sh
# Date: $(date)
# Server: ${PXE_SERVER}

# Linux entries name their distribution's signed shim: with UEFI Secure Boot on,
# iPXE boots the kernel through it; otherwise the shim line does nothing.

# --- Console Config ---
# Force resolution and background to ensure GOP/keyboard works in UEFI
console --picture http://${PXE_SERVER}/pxe/bg.png --x 1920 --y 1080 ||

# --- Architecture Check ---
iseq \${buildarch} arm64 && goto arm64_menu || goto x86_64_menu

# ============================================================================
#                               ARM64 MENU
# ============================================================================
:arm64_menu
menu iPXE Boot Menu (ARM64)
item netbootxyz           Netboot.xyz (ARM64)
item shell                iPXE Shell
item --gap --             ------------------------- ARM64 Live -------------------------
EOF

# Add Ubuntu ARM if found
if [ -n "$UBUNTU_LIVE_ARM" ]; then
    echo "item ubuntu-gnome-arm      Ubuntu ${UBUNTU_REL_ARM} LTS (GNOME)" >> "$IPXE_FILE"
fi

# Add Fedora ARM if found
if [ -n "$FEDORA_VER_ARM" ]; then
    [ -n "$FEDORA_ISO_GNOME_ARM" ] && echo "item fedora-gnome-arm      Fedora ${FEDORA_VER_ARM} (GNOME)" >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_KDE_ARM" ]   && echo "item fedora-kde-arm        Fedora ${FEDORA_VER_ARM} (KDE)" >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_XFCE_ARM" ]  && echo "item fedora-xfce-arm       Fedora ${FEDORA_VER_ARM} (XFCE)" >> "$IPXE_FILE"
fi

# Add Rocky ARM if found
if [ -n "$ROCKY_VER_ARM" ]; then
    [ -n "$ROCKY_ISO_GNOME_ARM" ] && echo "item rocky-gnome-arm       Rocky ${ROCKY_VER_ARM} (GNOME)" >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_KDE_ARM" ]   && echo "item rocky-kde-arm         Rocky ${ROCKY_VER_ARM} (KDE)" >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_XFCE_ARM" ]  && echo "item rocky-xfce-arm        Rocky ${ROCKY_VER_ARM} (XFCE)" >> "$IPXE_FILE"
fi

cat >> "$IPXE_FILE" <<EOF

choose --default netbootxyz --timeout 10000 bootoption && goto \${bootoption} || goto arm64_menu

# ============================================================================
#                               x86_64 MENU
# ============================================================================
:x86_64_menu
menu iPXE Boot Menu (x86_64)
item --gap --             ------------------------- Local Tools ------------------------
item local                Local Disk
item clonezilla           Clonezilla Live (Netboot)
EOF

if [ "$ENABLE_LOCAL_ARCH" = "true" ]; then
    echo "item lan-image            Arch Linux LAN Gaming Image (Local)" >> "$IPXE_FILE"
fi

if [ "$ENABLE_WIN11_PXE" = "true" ]; then
    echo "item win11-pxe            Windows 11 (iSCSI Boot)" >> "$IPXE_FILE"
fi

if [ "$SKIP_DEBIAN_X86" = "false" ]; then
    echo "item --gap --             ------------------------- Debian Live ------------------------" >> "$IPXE_FILE"
    for flavor in "${DEBIAN_FLAVORS_X86[@]}"; do
        printf 'item %-20s Debian %s (%s)\n' "debian-${flavor}" "$DEBIAN_VER_X86" "${flavor^^}" >> "$IPXE_FILE"
    done
fi

if [ "$SKIP_UBUNTU_X86" = "false" ]; then
    cat >> "$IPXE_FILE" <<EOF
item --gap --             ------------------------- Ubuntu LTS -------------------------
item ubuntu-gnome         Ubuntu ${UBUNTU_REL_X86} LTS (GNOME)
EOF
fi

if [ "$SKIP_FEDORA_X86" = "false" ]; then
    cat >> "$IPXE_FILE" <<EOF
item --gap --             ------------------------- Fedora Live ------------------------
EOF
    [ -n "$FEDORA_ISO_GNOME_X86" ] && echo "item fedora-gnome         Fedora ${FEDORA_VER_X86} (GNOME)" >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_KDE_X86" ]   && echo "item fedora-kde           Fedora ${FEDORA_VER_X86} (KDE)"   >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_XFCE_X86" ]  && echo "item fedora-xfce          Fedora ${FEDORA_VER_X86} (XFCE)"  >> "$IPXE_FILE"
fi

if [ "$SKIP_ROCKY_X86" = "false" ]; then
    cat >> "$IPXE_FILE" <<EOF
item --gap --             ------------------------- Rocky Linux ------------------------
EOF
    [ -n "$ROCKY_ISO_GNOME_X86" ] && echo "item rocky-gnome          Rocky ${ROCKY_VER_X86} (GNOME)" >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_KDE_X86" ]   && echo "item rocky-kde            Rocky ${ROCKY_VER_X86} (KDE)"   >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_XFCE_X86" ]  && echo "item rocky-xfce           Rocky ${ROCKY_VER_X86} (XFCE)"  >> "$IPXE_FILE"
fi

if [ "$SKIP_ARCH_X86" = "false" ]; then
    cat >> "$IPXE_FILE" <<EOF
item --gap --             ------------------------- Arch Linux -------------------------
item arch-official        Arch Linux ${ARCH_RELEASE} (official live ISO)
EOF
fi

if [ "$ENABLE_CUSTOM_ARCHISO" = "true" ]; then
    cat >> "$IPXE_FILE" <<EOF
item --gap --             ------------------------- Arch Linux (archiso) ----------------
item arch-gnome           Arch Linux (GNOME)
item arch-kde             Arch Linux (KDE Plasma)
item arch-xfce            Arch Linux (XFCE)
item arch-sway            Arch Linux (Sway)
item arch-enlightenment   Arch Linux (Enlightenment)
EOF
fi

cat >> "$IPXE_FILE" <<EOF
item --gap --             ------------------------- Network Tools ----------------------
item netbootxyz           Netboot.xyz
item shell                iPXE Shell

choose --default local --timeout 60000 bootoption && goto \${bootoption} || goto x86_64_menu

:local
# On BIOS, exiting iPXE can hang some firmware; sanboot the first local disk is the
# documented workaround. On UEFI, exit returns to the boot manager (next entry).
iseq \${platform} pcbios && sanboot --no-describe --drive 0x80 || exit

:shell
shell
iseq \${buildarch} arm64 && goto arm64_menu || goto x86_64_menu

:netbootxyz
chain --autofree ${NETBOOT_XYZ_URL}

:clonezilla
set cz_version ${CLONEZILLA_TAG}
set gh_base https://github.com/netbootxyz/debian-squash/releases/download/\${cz_version}
kernel \${gh_base}/vmlinuz boot=live config noswap edd=on nomodeset ocs_live_run="ocs-live-general" ocs_live_extra_param="" keyboard-layouts="" ocs_live_batch="no" locales="" vga=788 nosplash noprompt fetch=\${gh_base}/filesystem.squashfs
initrd \${gh_base}/initrd
shim $(debian_shim_url)
boot || shell
EOF

if [ "$ENABLE_LOCAL_ARCH" = "true" ]; then
    cat >> "$IPXE_FILE" <<EOF
:lan-image
initrd http://${PXE_SERVER}/pxe/initramfs-linux.img
kernel http://${PXE_SERVER}/pxe/vmlinuz-linux ro initrd=initramfs-linux.img rd.neednet=1 ip=dhcp BOOTIF=01-\${mac:hexhyp} root=nbd:${PXE_SERVER%%:*}:arch
boot || shell
EOF
fi

if [ "$ENABLE_WIN11_PXE" = "true" ]; then
    cat >> "$IPXE_FILE" <<EOF
:win11-pxe
echo Booting Windows 11 from Network...
set keep-san 1
sanunhook --drive 0x80 ||
# Isolate each candidate so a successful login identifies the actual boot NIC.
# Preserve existing IPv4 configuration; DHCP only interfaces without an address.
ifclose
set win11-index:int32 0
:win11-interface
iseq \${win11-index} 64 && goto win11-unreachable ||
isset \${net\${win11-index}/mac} || goto win11-next
ifopen net\${win11-index} || goto win11-next
isset \${net\${win11-index}/ip} || goto win11-dhcp
iseq \${net\${win11-index}/ip} 0.0.0.0 && goto win11-dhcp ||
goto win11-configured
:win11-dhcp
dhcp --timeout 10000 net\${win11-index} || goto win11-next
:win11-configured
set initiator-iqn ${ISCSI_INITIATOR_PREFIX}:\${net\${win11-index}/mac:hexhyp}
set win11-gateway 0.0.0.0
isset \${net\${win11-index}/gateway} && set win11-gateway \${net\${win11-index}/gateway} ||
# DHCP option 121 routes can reach remote subnets even with no default gateway.
# Preserve routing in that case; a no-gateway probe would not prove on-link access.
isset \${net\${win11-index}/121:hex} && goto win11-routed ||
set net\${win11-index}/gateway 0.0.0.0 || goto win11-next
# With one interface and no static/default routes, success proves on-link access.
# This avoids the Windows iBFT gateway hairpin issue (ipxe.org/howto/wds_iscsi).
sanhook --drive 0x80 iscsi:${PXE_SERVER%%:*}:::0:${ISCSI_TARGET_IQN} && goto win11-boot ||
set net\${win11-index}/gateway \${win11-gateway} || goto shell
iseq \${win11-gateway} 0.0.0.0 && goto win11-next ||
:win11-routed
sanhook --drive 0x80 iscsi:${PXE_SERVER%%:*}:::0:${ISCSI_TARGET_IQN} && goto win11-boot ||
:win11-next
ifclose net\${win11-index} ||
inc win11-index
goto win11-interface
:win11-unreachable
echo No interface could attach the Windows iSCSI target. Check link, IP, routing and target ACLs.
goto shell
:win11-boot
echo Windows iSCSI boot via net\${win11-index}, initiator \${initiator-iqn}
sanboot --drive 0x80 || goto shell
EOF
fi

if [ "$SKIP_DEBIAN_X86" = "false" ]; then
    printf '\n# ==================== DEBIAN (x86_64) ====================\n' >> "$IPXE_FILE"
    for flavor in "${DEBIAN_FLAVORS_X86[@]}"; do
        emit_live_entry "debian-${flavor}" "${DEBIAN_LIVE_X86[$flavor]}" vmlinuz initrd.img \
            "${LIVE_ARGS_DEBIAN} fetch=$(live_iso_url "${PURDUE_MIRROR}/debian-cd/current-live/amd64/iso-hybrid/debian-live-${DEBIAN_VER_X86}-amd64-${flavor}.iso")" \
            "$(debian_shim_url)" >> "$IPXE_FILE"
    done
fi

if [ "$SKIP_UBUNTU_X86" = "false" ]; then
    printf '\n# ==================== UBUNTU LTS (x86_64) ====================\n' >> "$IPXE_FILE"
    emit_live_entry ubuntu-gnome "$UBUNTU_LIVE_X86" vmlinuz initrd \
        "${LIVE_ARGS_UBUNTU} url=$(live_iso_url "${PURDUE_MIRROR}/ubuntu-releases/${UBUNTU_VER_X86}/${UBUNTU_ISO_X86}") ---" \
        "${UBUNTU_LIVE_X86}/bootx64.efi" >> "$IPXE_FILE"
fi

if [ "$SKIP_FEDORA_X86" = "false" ]; then
    echo "" >> "$IPXE_FILE"
    echo "# ==================== FEDORA (x86_64) ====================" >> "$IPXE_FILE"
    if [ -n "$FEDORA_ISO_GNOME_X86" ]; then
        printf ':fedora-gnome\nset iso_name %s\nset flavor_dir %s\ngoto fedora-boot-x86\n\n' "$FEDORA_ISO_GNOME_X86" "$FEDORA_DIR_GNOME_X86" >> "$IPXE_FILE"
    fi
    if [ -n "$FEDORA_ISO_KDE_X86" ]; then
        printf ':fedora-kde\nset iso_name %s\nset flavor_dir %s\ngoto fedora-boot-x86\n\n' "$FEDORA_ISO_KDE_X86" "$FEDORA_DIR_KDE_X86" >> "$IPXE_FILE"
    fi
    if [ -n "$FEDORA_ISO_XFCE_X86" ]; then
        printf ':fedora-xfce\nset iso_name %s\nset flavor_dir %s\ngoto fedora-boot-x86\n\n' "$FEDORA_ISO_XFCE_X86" "$FEDORA_DIR_XFCE_X86" >> "$IPXE_FILE"
    fi
    cat >> "$IPXE_FILE" <<EOF
:fedora-boot-x86
set mirror ${FEDORA_MIRROR_BASE}/${FEDORA_VER_X86}/Server/x86_64/os
set live_url ${FEDORA_MIRROR_BASE}/${FEDORA_VER_X86}/\${flavor_dir}/x86_64/iso/\${iso_name}
kernel \${mirror}/images/pxeboot/vmlinuz
initrd \${mirror}/images/pxeboot/initrd.img
imgargs vmlinuz initrd=initrd.img root=live:\${live_url} rd.live.image rd.live.overlay.overlayfs=1 ip=dhcp
shim ${FEDORA_MIRROR_BASE}/${FEDORA_VER_X86}/Server/x86_64/os/EFI/BOOT/BOOTX64.EFI
boot || shell
EOF
fi

if [ "$SKIP_ROCKY_X86" = "false" ]; then
    echo "" >> "$IPXE_FILE"
    echo "# ==================== ROCKY (x86_64) ====================" >> "$IPXE_FILE"
    if [ -n "$ROCKY_ISO_GNOME_X86" ]; then
        printf ':rocky-gnome\nset iso_name %s\ngoto rocky-boot-x86\n\n' "$ROCKY_ISO_GNOME_X86" >> "$IPXE_FILE"
    fi
    if [ -n "$ROCKY_ISO_KDE_X86" ]; then
        printf ':rocky-kde\nset iso_name %s\ngoto rocky-boot-x86\n\n' "$ROCKY_ISO_KDE_X86" >> "$IPXE_FILE"
    fi
    if [ -n "$ROCKY_ISO_XFCE_X86" ]; then
        printf ':rocky-xfce\nset iso_name %s\ngoto rocky-boot-x86\n\n' "$ROCKY_ISO_XFCE_X86" >> "$IPXE_FILE"
    fi
    cat >> "$IPXE_FILE" <<EOF
:rocky-boot-x86
set mirror ${PURDUE_MIRROR}/rocky/${ROCKY_VER_X86}/BaseOS/x86_64/os
set live_url ${PURDUE_MIRROR}/rocky/${ROCKY_VER_X86}/${ROCKY_LIVE_DIR_X86}/x86_64/\${iso_name}
kernel \${mirror}/images/pxeboot/vmlinuz
initrd \${mirror}/images/pxeboot/initrd.img
imgargs vmlinuz initrd=initrd.img root=live:\${live_url} rd.live.image rd.live.overlay.overlayfs=1 ip=dhcp
shim ${PURDUE_MIRROR}/rocky/${ROCKY_VER_X86}/BaseOS/x86_64/os/EFI/BOOT/BOOTX64.EFI
boot || shell
EOF
fi

# ==================== ARCH LINUX (OFFICIAL, x86_64) ====================
# Streams the official live ISO's netboot files from the mirror (nothing is
# downloaded to this server). checksum=y makes archiso verify airootfs.sfs
# against the release's airootfs.sha512 before using it.
if [ "$SKIP_ARCH_X86" = "false" ]; then
    cat >> "$IPXE_FILE" <<EOF

:arch-official
set arch_rel ${ARCH_MIRROR_BASE}/${ARCH_RELEASE}
kernel \${arch_rel}/arch/boot/x86_64/vmlinuz-linux
initrd \${arch_rel}/arch/boot/x86_64/initramfs-linux.img
imgargs vmlinuz-linux initrd=initramfs-linux.img archisobasedir=arch archiso_http_srv=\${arch_rel}/ checksum=y ip=dhcp BOOTIF=01-\${mac:hexhyp}
boot || shell
EOF
fi

# ==================== ARCH LINUX (ARCHISO) ====================
if [ "$ENABLE_CUSTOM_ARCHISO" = "true" ]; then
    # Read the real ISO label that build_archiso.sh recorded at build time, rather
    # than recomputing $(date) here — the two can disagree across a month boundary,
    # which would make archisolabel= not match the squashfs and break the boot.
    ARCH_ISO_LABEL=""
    if [ -f "$PXE_HTTP_DIR/archiso/iso_label.txt" ]; then
        ARCH_ISO_LABEL="$(tr -d '[:space:]' < "$PXE_HTTP_DIR/archiso/iso_label.txt")"
    fi
    [ -z "$ARCH_ISO_LABEL" ] && ARCH_ISO_LABEL="ARCH_$(date +%Y%m)"
    cat >> "$IPXE_FILE" <<EOF
:arch-common
# Artifacts are in http://<server>/pxe/archiso/
# We extracted vmlinuz-linux and initramfs-linux.img to the root of archiso/ during build
set arch_http http://${PXE_SERVER}/pxe/archiso
set arch_iso_label ${ARCH_ISO_LABEL}

kernel \${arch_http}/vmlinuz-linux
initrd \${arch_http}/initramfs-linux.img
# archisobasedir matches the directory inside the ISO (default: arch)
# archisolabel must match the one in profiledef.sh (ARCH_YYYYMM)
# We use archiso_http_srv to point to the directory containing the ISO or extracted files
# If booting from valid copy-to-ram ISO, we might need imgargs adjustment.
# For now, pointing to the folder.
imgargs vmlinuz-linux initrd=initramfs-linux.img archisobasedir=arch archisolabel=\${arch_iso_label} archiso_http_srv=\${arch_http}/ desktop=\${desktop_env} ip=dhcp BOOTIF=01-\${mac:hexhyp} cow_spacesize=4G copytoram=n
boot || shell

:arch-gnome
set desktop_env gnome
goto arch-common

:arch-kde
set desktop_env kde
goto arch-common

:arch-xfce
set desktop_env xfce
goto arch-common

:arch-sway
set desktop_env sway
goto arch-common

:arch-enlightenment
set desktop_env enlightenment
goto arch-common
EOF
fi

# ============================================================================
#                               ARM64 LABELS
# ============================================================================
# Only add labels if versions were found, to avoid clutter and broken links.
# UBUNTU ARM
if [ -n "$UBUNTU_LIVE_ARM" ]; then
    emit_live_entry ubuntu-gnome-arm "$UBUNTU_LIVE_ARM" vmlinuz initrd \
        "${LIVE_ARGS_UBUNTU} url=$(live_iso_url "${UBUNTU_CDIMAGE_BASE}/${UBUNTU_VER_X86}/release/${UBUNTU_ISO_ARM}") ---" \
        "${UBUNTU_LIVE_ARM}/bootaa64.efi" >> "$IPXE_FILE"
fi

# FEDORA ARM — emit boot stanzas for the menu items added above (previously the
# items existed with no matching labels, so selecting them aborted the script).
if [ -n "$FEDORA_VER_ARM" ]; then
    echo "" >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_GNOME_ARM" ] && printf ':fedora-gnome-arm\nset iso_name %s\nset flavor_dir %s\ngoto fedora-boot-arm\n\n' "$FEDORA_ISO_GNOME_ARM" "$FEDORA_DIR_GNOME_ARM" >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_KDE_ARM" ]   && printf ':fedora-kde-arm\nset iso_name %s\nset flavor_dir %s\ngoto fedora-boot-arm\n\n' "$FEDORA_ISO_KDE_ARM" "$FEDORA_DIR_KDE_ARM" >> "$IPXE_FILE"
    [ -n "$FEDORA_ISO_XFCE_ARM" ]  && printf ':fedora-xfce-arm\nset iso_name %s\nset flavor_dir %s\ngoto fedora-boot-arm\n\n' "$FEDORA_ISO_XFCE_ARM" "$FEDORA_DIR_XFCE_ARM" >> "$IPXE_FILE"
    cat >> "$IPXE_FILE" <<EOF
:fedora-boot-arm
set mirror ${FEDORA_MIRROR_BASE}/${FEDORA_VER_ARM}/Server/aarch64/os
set live_url ${FEDORA_MIRROR_BASE}/${FEDORA_VER_ARM}/\${flavor_dir}/aarch64/iso/\${iso_name}
kernel \${mirror}/images/pxeboot/vmlinuz
initrd \${mirror}/images/pxeboot/initrd.img
imgargs vmlinuz initrd=initrd.img root=live:\${live_url} rd.live.image rd.live.overlay.overlayfs=1 ip=dhcp
shim ${FEDORA_MIRROR_BASE}/${FEDORA_VER_ARM}/Server/aarch64/os/EFI/BOOT/BOOTAA64.EFI
boot || shell
EOF
fi

# ROCKY ARM
if [ -n "$ROCKY_VER_ARM" ]; then
    echo "" >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_GNOME_ARM" ] && printf ':rocky-gnome-arm\nset iso_name %s\ngoto rocky-boot-arm\n\n' "$ROCKY_ISO_GNOME_ARM" >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_KDE_ARM" ]   && printf ':rocky-kde-arm\nset iso_name %s\ngoto rocky-boot-arm\n\n' "$ROCKY_ISO_KDE_ARM" >> "$IPXE_FILE"
    [ -n "$ROCKY_ISO_XFCE_ARM" ]  && printf ':rocky-xfce-arm\nset iso_name %s\ngoto rocky-boot-arm\n\n' "$ROCKY_ISO_XFCE_ARM" >> "$IPXE_FILE"
    cat >> "$IPXE_FILE" <<EOF
:rocky-boot-arm
set mirror ${PURDUE_MIRROR}/rocky/${ROCKY_VER_ARM}/BaseOS/aarch64/os
set live_url ${PURDUE_MIRROR}/rocky/${ROCKY_VER_ARM}/${ROCKY_LIVE_DIR_ARM}/aarch64/\${iso_name}
kernel \${mirror}/images/pxeboot/vmlinuz
initrd \${mirror}/images/pxeboot/initrd.img
imgargs vmlinuz initrd=initrd.img root=live:\${live_url} rd.live.image rd.live.overlay.overlayfs=1 ip=dhcp
shim ${PURDUE_MIRROR}/rocky/${ROCKY_VER_ARM}/BaseOS/aarch64/os/EFI/BOOT/BOOTAA64.EFI
boot || shell
EOF
fi

echo "Done! Generated menu (pending validation + publish)."

# ==========================================
# 7. Post-generation URL Validation
# ==========================================
# HEAD-check every absolute URL referenced from the generated iPXE file.
# Reports broken links but does not exit non-zero — the script must remain
# usable when one upstream is temporarily down.
echo "Validating embedded URLs..."
# Capture URL tokens, skipping comment lines (which may carry placeholder pseudo-
# URLs like http://<server>/...) and any URL containing an unresolved iPXE-time
# ${var} (those can only be checked at boot time, not at generation time).
mapfile -t URLS < <(grep -v '^[[:space:]]*#' "$IPXE_FILE" \
    | grep -oE 'https?://[^[:space:]"]+' \
    | grep -v "boot.netboot.xyz" \
    | grep -v -F '${' \
    | { if [ "$DRY_RUN" = "true" ]; then grep -v -F "http://${PXE_SERVER}/"; else cat; fi; } \
    | sort -u)

BROKEN=0
for url in "${URLS[@]}"; do
    if check_url_exists "$url"; then
        :
    else
        echo "  [BROKEN] $url"
        BROKEN=$((BROKEN + 1))
    fi
done
if [ "$BROKEN" -eq 0 ]; then
    echo "  All ${#URLS[@]} URLs reachable."
else
    echo "  [WARNING] ${BROKEN} of ${#URLS[@]} URLs failed validation. The iPXE menu may have boot failures for those entries."
fi

# ==========================================
# 8. Atomic publish
# ==========================================
# Keep one backup of the previous menu, then move the freshly generated temp file
# into place in a single rename so clients never read a partial file.
if [ -f "$IPXE_FINAL" ]; then
    cp -f "$IPXE_FINAL" "${IPXE_FINAL}.bak"
fi
mv -f "$IPXE_FILE" "$IPXE_FINAL"
chmod 644 "$IPXE_FINAL"
echo "Published $IPXE_FINAL (previous menu saved as ${IPXE_FINAL}.bak)."
prune_live_files "$IPXE_FINAL"
