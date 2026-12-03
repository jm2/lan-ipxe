#!/bin/bash

# ==============================================================================
# Mellanox Smart NIC Detector, Cross-Flasher & UEFI Config Tool
# ==============================================================================
#
# Interactive by default; every prompt also has a flag, so a repeat run (or a
# batch of identical cards) is one command:
#
#   mlnx-fw-flash-update.sh --list
#   mlnx-fw-flash-update.sh -d 1 -i ~/Downloads/fw-ConnectX4Lx-rel-14_32_1010-MCX4121A-ACA_Ax.bin.zip
#   mlnx-fw-flash-update.sh -d 0000:03:00.0 -i https://.../fw.bin.zip --checksum <sha256> \
#       --all-matching --uefi --reset --yes
#
# Safety: before any burn it offers to read the card's current firmware back
# into a dated backup folder (y/n, Enter = yes; --backup/--no-backup answer
# it, and --yes backs up); an unqueryable card, a wrong-family
# image and a checksum mismatch are always refused; a downgrade needs
# --allow-downgrade (or typing DOWNGRADE); and with --yes a cross-flash (PSID
# change) also needs --allow-crossflash.

KCORES_LIST_URL='https://raw.githubusercontent.com/KCORES/100g.kcores.com/main/DOCUMENTS/Mellanox(NVIDIA)-nic-list-en.md'
KCORES_LIST_PAGE='https://github.com/KCORES/100g.kcores.com/blob/main/DOCUMENTS/Mellanox(NVIDIA)-nic-list-en.md'
DEFAULT_BACKUP_DIR=/var/lib/lan-ipxe/mlnx-fw-backups
SYSFS_PCI=${SYSFS_PCI:-/sys/bus/pci/devices}

usage() {
    cat <<EOF
Usage: ${0##*/} [options]

Detects Mellanox/NVIDIA NICs, flashes (or cross-flashes) firmware and sets up
UEFI PXE. Without options it asks for everything.

  -l, --list               detect and print the cards, then exit
  -d, --device DEV         the card: its list number or PCI address
  -i, --image FILE|URL     firmware: a downloaded .zip or .bin, or a URL to one
      --checksum HEX       expected SHA-256 (64 hex) or MD5 (32 hex) of FILE/URL
      --online             standard (MT_) cards: let NVIDIA's mlxfwmanager fetch
                           and burn the latest image (MFT must be installed)
      --all-matching       also flash every other card with the same PSID and family
      --skip-flash         go straight to the UEFI step
      --uefi | --no-uefi   configure UEFI PXE boot afterwards (default: ask)
      --reset | --no-reset activate new firmware with mstfwreset (default: ask)
      --allow-downgrade    allow an image older than the card's firmware
      --allow-crossflash   allow a PSID change without asking (needed with --yes)
      --backup-dir DIR     where firmware backups go (default: ${DEFAULT_BACKUP_DIR})
      --backup | --no-backup
                           read the current firmware back before burning
                           (default: ask, Enter = yes; with --yes, back up)
  -y, --yes                answer yes to confirmations (the safety checks above stay)
  -h, --help               this help
EOF
}

# --- Helper Functions ---------------------------------------------------------

get_mlx_family() {
    # Mellanox PCI Device IDs
    case "${1,,}" in
        "1003") echo "ConnectX-3" ;;
        "1007") echo "ConnectX-3 Pro" ;;
        "1013") echo "ConnectX-4" ;;
        "1015") echo "ConnectX-4 Lx" ;;
        "1017") echo "ConnectX-5" ;;
        "1019") echo "ConnectX-5 Ex" ;;
        "101b") echo "ConnectX-6" ;;
        "101d") echo "ConnectX-6 Dx" ;;
        "101f") echo "ConnectX-6 Lx" ;;
        "1021") echo "ConnectX-7" ;;
        "1023") echo "BlueField-3" ;;
        "a2d2"|"a2d6") echo "BlueField-2" ;;
        *) echo "Unknown Mellanox Silicon (ID: $1)" ;;
    esac
}

get_oem_from_psid() {
    local psid="$1"
    if [[ "$psid" == MT_* ]]; then echo "Mellanox / NVIDIA (Standard)"
    elif [[ "$psid" == DEL* ]]; then echo "Dell OEM"
    elif [[ "$psid" == HP_* || "$psid" == HPE* ]]; then echo "HPE OEM"
    elif [[ "$psid" == LEN* || "$psid" == LNV* ]]; then echo "Lenovo OEM"
    elif [[ "$psid" == SM_* || "$psid" == SMC* ]]; then echo "Supermicro OEM"
    elif [[ "$psid" == IBM* ]]; then echo "IBM OEM"
    elif [[ "$psid" == CYS* || "$psid" == CIS* ]]; then echo "Cisco OEM"
    elif [[ "$psid" == FS_* ]]; then echo "FS.com OEM"
    elif [[ "$psid" == VMD* || "$psid" == GIG* ]]; then echo "Gigabyte OEM"
    else echo "Unknown OEM (Requires KCORES manual lookup)"
    fi
}

# Map a hardware family name to a coarse silicon generation key. Variants that
# share a firmware branch (e.g. CX5 / CX5 Ex, CX3 / CX3 Pro) collapse together.
get_gen_from_family() {
    case "$1" in
        "ConnectX-3"|"ConnectX-3 Pro") echo "CX3" ;;
        "ConnectX-4")                  echo "CX4" ;;
        "ConnectX-4 Lx")               echo "CX4Lx" ;;
        "ConnectX-5"|"ConnectX-5 Ex")  echo "CX5" ;;
        "ConnectX-6")                  echo "CX6" ;;
        "ConnectX-6 Dx")               echo "CX6Dx" ;;
        "ConnectX-6 Lx")               echo "CX6Lx" ;;
        "ConnectX-7")                  echo "CX7" ;;
        *)                             echo "" ;;
    esac
}

# Map a firmware MAJOR version to the same coarse silicon generation key.
# (ConnectX-3=2.x, CX4=12.x, CX4 Lx=14.x, CX5=16.x, CX6=20.x, CX6 Dx=22.x,
#  CX6 Lx=26.x, CX7=28.x)
get_gen_from_fw_major() {
    case "$1" in
        2)  echo "CX3" ;;
        12) echo "CX4" ;;
        14) echo "CX4Lx" ;;
        16) echo "CX5" ;;
        20) echo "CX6" ;;
        22) echo "CX6Dx" ;;
        26) echo "CX6Lx" ;;
        28) echo "CX7" ;;
        *)  echo "" ;;
    esac
}

get_fw_url() {
    local pn="$1"
    local family="$2"

    # 1. Precise Match by Part Number (OPN)
    case "$pn" in
        "MCX75343AAS-NEA" | "MCX75510AAS-NEA" | "MCX753436MS-HEA" | "MCX755106AS-HEA" | "MCX75310AAS-NEA" | "MCX75510AAS-HEA" | "MCX713106AS-VEA" | "MCX713106AC-VEA" | "MCX713106AC-CEA" | "MCX713106AS-CEA" | "MCX75310AAS-HEA" | "MCX713104AS-ADA" | "MCX75210AAS-HEA" | "MCX75210AAS-NEA" | "MCX713104AC-ADA" | "MCX750500B-0D0K" | "MCX750500C-0D0K" | "MCX750500B-0D00" | "MCX750500C-0D00" | "MCX755206AS-NEA-N" | "MCX753436MC-HEA" | "MCX755106AC-HEA" | "MCX75310AAC-NEA" | "MCX713114TC-GEA" | "MCX75343AMS-NEAC" | "MCX75343AMC-NEAC" | "692-9X760-00SE-S00" | "692-9X760-00SE-S0C" | "MCX753436MS-HEB" | "MCX715105AS-WEAT" | "MCX753106AS-HEA-N" | "MCX75310AAS-HEA-N" | "P3740-B0-QSFP" | "900-24768-0002")
            echo "https://network.nvidia.com/support/firmware/connectx7/"; return
            ;;
        "MCX683105AN-HDA")
            echo "https://network.nvidia.com/support/firmware/connectx6de/"; return
            ;;
        "MCX631102AS-ADA" | "MCX631105AE-GDA" | "MCX631102AN-ADA" | "MCX631432AN-ADA" | "MCX631432AC-ADA" | "MCX631435AN-GDA" | "MCX631435AC-GDA" | "MCX631432AS-ADA" | "MCX631105AC-GDA" | "MCX631102AE-ADA" | "MCX631432AE-ADA" | "MCX631435AE-GDA" | "MCX631105AN-GDA" | "MCX631102AC-ADA")
            echo "https://network.nvidia.com/support/firmware/connectx6lx/"; return
            ;;
        "MCX623102AC-GDA" | "MCX623106PN-CDA" | "MCX623102AC-ADA" | "MCX623432AN-GDA" | "MCX623436AN-CDA" | "MCX623106AN-CDA" | "MCX623102AE-GDA" | "MCX623106TC-CDA" | "MCX623436MN-CDA" | "MCX623430MS-CDA" | "MCX623432MN-ADA" | "MCX621202AC-ADA" | "MCX623435AC-CDA" | "MCX623106AC-CDA" | "MCX623106AS-CDA" | "MCX623436AE-CDA" | "MCX623435AC-VDA" | "MCX621102AN-ADA" | "MCX623432AN-ADA" | "MCX623106PC-CDA" | "MCX623435AN-VDA" | "MCX621102AE-ADA" | "MCX623106PE-CDA" | "MCX623435AE-CDA" | "MCX623102AS-GDA" | "MCX623105AN-CDA" | "MCX623105AS-VDA" | "MCX623436AS-CDA" | "MCX623432AS-ADA" | "MCX623102AS-ADA" | "MCX623435AN-CDA" | "MCX623432AE-ADA" | "MCX623102AN-GDA" | "MCX623435MN-VDA" | "MCX623439MC-CDA" | "MCX623105AE-CDA" | "MCX623106GN-CDA" | "MCX623432AC-GDA" | "MCX623405AN-CDA" | "MCX621102AC-ADA" | "MCX623105AN-VDA" | "MCX623106TS-CDA" | "MCX623436AC-CDA" | "MCX623105AC-VDA" | "MCX623435AS-VDA" | "MCX623432AS-GDA" | "MCX623106TN-CDA" | "MCX623106GC-CDA" | "MCX623436MS-CDA" | "MCX623432AC-ADA" | "MCX623405AC-CDA" | "MCX623435MN-CDA" | "MCX623106AE-CDA" | "MCX623105AE-VDA" | "MCX623105AC-CDA" | "MCX621202AS-ADA" | "MCX623102AN-ADA" | "MCX623405AN-VDA")
            echo "https://network.nvidia.com/support/firmware/connectx6dx/"; return
            ;;
        "MCX613105A-VDA" | "MCX614106A-VCA" | "MCX613106A-VDA" | "MCX614106A-CCA" | "MCX613106A-CCA" | "MCX614105A-VCA" | "MCX613436A-VDA")
            echo "https://network.nvidia.com/support/firmware/connectx6en/"; return
            ;;
        "MCX654106A-HCA" | "MCX653435A-HDA" | "MCX653435M-HDA" | "MCX653106A-HDA" | "MCX654105A-HCA" | "MCX653106A-ECA" | "MCX653436A-HDA" | "MCX653105A-ECA" | "MCX653105A-HDA" | "MCX653105A-EFA" | "MCX653435A-EDA" | "MCX654106A-ECA" | "MCX653106A-EFA" | "MCX651105A-EDA")
            echo "https://network.nvidia.com/support/firmware/connectx6ib/"; return
            ;;
        "MCX565M-CDA" | "MCX512A-ACA" | "MCX545A-CCU" | "MCX545B-CCU" | "MCX542A-ACA" | "MCX545B-GCU" | "MCX516A-CCA" | "MCX546A-CDAN" | "MCX542B-ACA" | "MCX516A-CCH" | "MCX512A-ADA" | "MCX562A-ACA" | "MCX511F-ACA" | "MCX546A-BCAN" | "MCX566A-CCA" | "MCX512F-ACA" | "MCX512F-ACH" | "MCX566A-CDA" | "MCX566M-GDA" | "MCX516A-BDA" | "MCX512A-ACU" | "MCX513A-GCH" | "MCX515A-CCU" | "MCX542B-ACU" | "MCX565A-CCA" | "MCX514A-GCH" | "MCX516A-GCA" | "MCX545A-CCA" | "MCX516A-CDA" | "MCX515A-CCA" | "MCX515A-GCA")
            echo "https://network.nvidia.com/support/firmware/connectx5en/"; return
            ;;
        "MCX556A-EDA" | "MCX545B-ECA" | "MCX555A-ECA" | "MCX556A-ECU" | "MCX553Q-ECA" | "MCX556A-ECA" | "MCX545M-ECA" | "MCX546A-EDAN" | "MCX556M-ECA" | "MCX545A-ECA")
            echo "https://network.nvidia.com/support/firmware/connectx5ib/"; return
            ;;
        "MCX4121A-XCA" | "MCX4121A-ACA" | "MCX4131A-GCA" | "MCX4411A-ACA" | "MCX4421A-ACQ" | "MCX4431A-GCU" | "MCX4411A-ACUN" | "MCX4421A-ACU" | "MCX4111A-ACA" | "MCX4131A-BCA" | "MCX4411A-ACQ" | "MCX4421A-ACA" | "MCX4121A-XCH" | "MCX4621A-XCA" | "MCX4621A-ACA" | "MCX4411A-ACH" | "MCX4121A-ACU" | "MCX4111A-ACUT" | "MCX4111A-XCA" | "MCX4421A-XCQ" | "MCX4421A-XCH" | "MCX4431A-GCA" | "MCX4431M-GCA" | "MCX4121A-ACH")
            echo "https://network.nvidia.com/support/firmware/connectx4lxen/"; return
            ;;
        "MCX414A-BCA" | "MCX416A-CCA" | "MCX413A-GCA" | "MCX414A-GCA" | "MCX413A-BCA")
            echo "https://network.nvidia.com/support/firmware/connectx4en/"; return
            ;;
        "MCX455A-FCA" | "MCX456A-ECA" | "MCX454A-FCA" | "MCX456A-FCA" | "MCX453A-FCA")
            echo "https://network.nvidia.com/support/firmware/connectx4ib/"; return
            ;;
        "MCX311A-XCCT" | "MCX312B-XCCT" | "MCX312C-XCCT" | "MCX313A-BCCT" | "MCX314A-BCCT" | "MCX341A-XCQN" | "MCX341A-XCPN" | "MCX342A-XCQN" | "MCX342A-XCPN" | "MCX345A-BCPN" | "MCX345A-BCQN" | "MCX346A-BCPN" | "MCX346A-BCQN")
            echo "https://network.nvidia.com/support/firmware/connectx3proen/"; return
            ;;
        "MCX353A-FCCT" | "MCX354A-FCCT")
            echo "https://network.nvidia.com/support/firmware/connectx3proib/"; return
            ;;
        "MCX311A-XCAT" | "MCX312A-XCBT" | "MCX312B-XCBT" | "MCX313A-BCBT" | "MCX314A-BCBT" | "MCX341A-XCGN" | "MCX342A-XCCN" | "MCX342A-XCGN" | "MCX341A-XCCN")
            echo "https://network.nvidia.com/support/firmware/connectx3en/"; return
            ;;
        "MCX353A-FCBT" | "MCX353A-QCBT" | "MCX353A-TCBT" | "MCX354A-FCBT" | "MCX354A-QCBT" | "MCX354A-TCBT")
            echo "https://network.nvidia.com/support/firmware/connectx3ib/"; return
            ;;
    esac

    # 2. Fallback Match by Family
    case "$family" in
        "ConnectX-3") echo "https://network.nvidia.com/support/firmware/connectx3ib/" ;;
        "ConnectX-3 Pro") echo "https://network.nvidia.com/support/firmware/connectx3proib/" ;;
        "ConnectX-4") echo "https://network.nvidia.com/support/firmware/connectx4ib/" ;;
        "ConnectX-4 Lx") echo "https://network.nvidia.com/support/firmware/connectx4lxen/" ;;
        "ConnectX-5") echo "https://network.nvidia.com/support/firmware/connectx5ib/" ;;
        "ConnectX-5 Ex") echo "https://network.nvidia.com/support/firmware/connectx5ib/" ;;
        "ConnectX-6") echo "https://network.nvidia.com/support/firmware/connectx6ib/" ;;
        "ConnectX-6 Dx") echo "https://network.nvidia.com/support/firmware/connectx6dx/" ;;
        "ConnectX-6 Lx") echo "https://network.nvidia.com/support/firmware/connectx6lx/" ;;
        "ConnectX-7") echo "https://network.nvidia.com/support/firmware/connectx7/" ;;
        *) echo "https://network.nvidia.com/support/firmware/firmware-downloads/" ;;
    esac
}

# query_field <mstflint-query-output> <label>: the value after "<label>:".
query_field() {
    printf '%s\n' "$1" | grep -iE "^[[:space:]]*$2:" | head -n 1 | sed -E "s/^[[:space:]]*$2:[[:space:]]*//I; s/[[:space:]]+$//"
}

# fw_older <a> <b>: true when firmware version a is older than b.
fw_older() {
    [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" == "$1" ]]
}

# checksum_tool <hex>: sha256sum or md5sum by length, empty when neither fits.
checksum_tool() {
    case "${#1}" in
        64) [[ "$1" =~ ^[0-9a-fA-F]+$ ]] && echo sha256sum ;;
        32) [[ "$1" =~ ^[0-9a-fA-F]+$ ]] && echo md5sum ;;
    esac
}

# verify_checksum <file> <hex>: compares the file's SHA-256/MD5 with hex.
verify_checksum() {
    local tool actual
    tool=$(checksum_tool "$2")
    if [[ -z "$tool" ]]; then
        echo "[-] '$2' is neither a SHA-256 (64 hex) nor an MD5 (32 hex) checksum."
        return 1
    fi
    actual=$("$tool" "$1" | cut -d' ' -f1)
    if [[ "${actual,,}" != "${2,,}" ]]; then
        echo "[-] Checksum mismatch for $(basename "$1"): expected ${2,,}, got $actual."
        return 1
    fi
    echo "[+] ${tool%sum} checksum matches."
}

# kcores_normalize <generation>: lowercase, fixes the list's spelling variants.
kcores_normalize() {
    local g=${1,,}
    g=${g//connetcx/connectx}
    g=${g//connextx/connectx}
    printf '%s\n' "$g"
}

# kcores_family_gen <KCORES generation>: the generation key (as
# get_gen_from_family) of a KCORES "Generation" cell, empty when unknown.
kcores_family_gen() {
    local g
    g=$(kcores_normalize "$1")
    g=$(sed -E 's/( +(en|\(en\)|vpi|ib|ocp|sd|adapter))+$//' <<<"$g")
    case "$g" in
        "connectx-3"|"connectx-3 pro") echo "CX3" ;;
        "connectx-4")                  echo "CX4" ;;
        "connectx-4 lx")               echo "CX4Lx" ;;
        "connectx-5"|"connectx-5 ex")  echo "CX5" ;;
        "connectx-6")                  echo "CX6" ;;
        "connectx-6 dx")               echo "CX6Dx" ;;
        "connectx-6 lx")               echo "CX6Lx" ;;
        "connectx-7")                  echo "CX7" ;;
    esac
}

# kcores_rows <family> < list.md: the NVIDIA models of exactly this family from
# the KCORES table, as "SKU|OPN|PSID|Generation|Speed|Interface|Host|Form".
kcores_rows() {
    local family
    family=$(kcores_normalize "$1")
    awk -F'|' -v fam="$family" '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        NF > 12 && $3 !~ /^[ -]*$/ && $3 !~ /Model/ {
            g = tolower(trim($7)); gsub(/connetcx/, "connectx", g); gsub(/connextx/, "connectx", g)
            if (index(g, fam) != 1) next
            rest = substr(g, length(fam) + 1)
            # only adapter-type words may follow, so ConnectX-4 never matches ConnectX-4 Lx
            if (rest !~ /^( +(en|\(en\)|vpi|ib|ocp|sd|adapter))*$/) next
            print trim($2) "|" trim($3) "|" trim($6) "|" trim($7) "|" trim($8) "|" trim($9) "|" trim($11) "|" trim($12)
        }'
}

# kcores_row_for_psid <psid> < list.md: the KCORES row whose PSID matches.
kcores_row_for_psid() {
    awk -F'|' -v psid="$1" '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        NF > 12 && trim($6) == psid {
            print trim($2) "|" trim($3) "|" trim($6) "|" trim($7) "|" trim($8) "|" trim($9) "|" trim($11) "|" trim($12); exit
        }'
}

# fetch_kcores: the KCORES list into $KCORES_FILE (once per run); false offline.
fetch_kcores() {
    [[ -n "${KCORES_FILE:-}" && -s "$KCORES_FILE" ]] && return 0
    KCORES_FILE=$(mktemp -t kcores_XXXXXX.md)
    curl -fsSL --max-time 20 -o "$KCORES_FILE" "$KCORES_LIST_URL" 2>/dev/null && [[ -s "$KCORES_FILE" ]]
}

print_kcores_candidates() {
    local family=$1 rows
    if ! fetch_kcores; then
        echo "    (KCORES list unreachable; see $KCORES_LIST_PAGE)"
        return 0
    fi
    rows=$(kcores_rows "$family" <"$KCORES_FILE")
    if [[ -z "$rows" ]]; then
        echo "    (no $family models in the KCORES list; see $KCORES_LIST_PAGE)"
        return 0
    fi
    echo "    NVIDIA $family models from the KCORES list (pick the one matching this card's ports and speed):"
    printf '%s\n' "$rows" | awk -F'|' '{ printf "      %-24s %-16s %-28s %s\n", $2, ($3 == "" ? "-" : $3), $6, $5 }'
}

# --- Device discovery -----------------------------------------------------------

declare -a DEV_ARRAY=() DEV_PN=() DEV_PSID=() DEV_FW=() DEV_FAMILY=()

detect_devices() {
    local devices dev i=1 query sysfs_id
    devices=$(lspci -D | grep -i "mellanox" | awk '{print $1}' | awk -F'.' '!seen[$1]++')
    [[ -n "$devices" ]] || return 1
    for dev in $devices; do
        DEV_ARRAY[i]=$dev
        if [[ -f "$SYSFS_PCI/$dev/device" ]]; then
            sysfs_id=$(sed 's/0x//' "$SYSFS_PCI/$dev/device")
            DEV_FAMILY[i]=$(get_mlx_family "$sysfs_id")
        else
            DEV_FAMILY[i]="Unknown (Sysfs error)"
        fi
        if query=$(mstflint -d "$dev" query full 2>/dev/null); then
            DEV_PN[i]=$(query_field "$query" "Part Number")
            DEV_PSID[i]=$(query_field "$query" "PSID")
            DEV_FW[i]=$(query_field "$query" "FW Version")
        else
            DEV_PN[i]="" DEV_PSID[i]="" DEV_FW[i]=""
        fi
        ((i++))
    done
}

print_devices() {
    local i
    for i in "${!DEV_ARRAY[@]}"; do
        echo "------------------------------------------------------------"
        echo "[$i] PCI Address: ${DEV_ARRAY[i]}"
        echo "    Hardware:      ${DEV_FAMILY[i]}"
        if [[ -z "${DEV_PSID[i]}" ]]; then
            echo "    [-] Could not query device firmware with mstflint."
            continue
        fi
        echo "    OEM Vendor:    $(get_oem_from_psid "${DEV_PSID[i]}")"
        echo "    Part Number:   ${DEV_PN[i]}"
        echo "    PSID:          ${DEV_PSID[i]}"
        echo "    FW Version:    ${DEV_FW[i]}"
        if [[ "${DEV_PSID[i]}" == MT_* ]]; then
            echo "    Action:        Ready for standard FW updates."
        else
            echo "    Action:        Cross-flash candidate (-allow_psid_change required)."
        fi
    done
    echo "------------------------------------------------------------"
}

# resolve_device <list-number|PCI address>: the list index, or empty.
resolve_device() {
    local want=$1 i
    if [[ "$want" =~ ^[0-9]+$ && -n "${DEV_ARRAY[want]:-}" ]]; then
        echo "$want"; return
    fi
    for i in "${!DEV_ARRAY[@]}"; do
        if [[ "${DEV_ARRAY[i]}" == "$want" || "${DEV_ARRAY[i]}" == "0000:$want" || "${DEV_ARRAY[i]%.*}" == "$want" ]]; then
            echo "$i"; return
        fi
    done
}

# --- Image handling --------------------------------------------------------------

# fetch_image <file|url> <workdir>: sets IMAGE_FILE to the local copy (a URL is
# downloaded; -f makes an HTTP error page fail instead of being saved).
fetch_image() {
    local src=$1 dir=$2
    if [[ "$src" =~ ^https?:// ]]; then
        echo "[*] Downloading $src ..."
        if ! curl -fL -# -o "$dir/download" "$src"; then
            echo "[-] Download failed. Make sure the URL points at the .zip or .bin itself, not a web page."
            return 1
        fi
        IMAGE_FILE="$dir/download"
    else
        src="${src/#\~/$HOME}"
        if [[ ! -f "$src" ]]; then
            echo "[-] $src does not exist."
            return 1
        fi
        IMAGE_FILE=$src
    fi
    if [[ ! -s "$IMAGE_FILE" ]]; then
        echo "[-] The firmware file is empty."
        return 1
    fi
}

# extract_bin <file> <workdir>: sets BIN_PATH. A zip is tested and unpacked
# (choosing among several .bin files); anything else must itself be an image.
extract_bin() {
    local file=$1 dir=$2 choice idx
    local -a bins
    if unzip -tq "$file" &>/dev/null; then
        mkdir -p "$dir/unzipped"
        unzip -q "$file" -d "$dir/unzipped" || { echo "[-] Failed to extract $(basename "$file")."; return 1; }
        mapfile -t bins < <(find "$dir/unzipped" -type f -name "*.bin" | sort)
        if [[ ${#bins[@]} -eq 0 ]]; then
            echo "[-] No .bin file found inside the archive."
            return 1
        elif [[ ${#bins[@]} -eq 1 ]]; then
            BIN_PATH=${bins[0]}
        else
            echo "[!] Multiple .bin files were found in the archive:"
            for idx in "${!bins[@]}"; do echo "    [$((idx + 1))] $(basename "${bins[idx]}")"; done
            if [[ $ASSUME_YES -eq 1 ]]; then
                echo "[-] --yes cannot pick among several images; pass the .bin itself with --image."
                return 1
            fi
            read -r -p "Select which .bin to flash (1-${#bins[@]}): " choice
            if ! [[ "$choice" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#bins[@]} )); then
                echo "[-] Invalid selection."
                return 1
            fi
            BIN_PATH=${bins[choice - 1]}
        fi
    elif head -c 2 "$file" | grep -q '^PK'; then
        echo "[-] $(basename "$file") is a damaged or truncated zip."
        return 1
    else
        BIN_PATH=$file
    fi
}

# --- Flashing ----------------------------------------------------------------------

# backup_firmware <index>: reads the card's current firmware and configuration
# into a dated folder. Fails (and so blocks the burn) if the read-back fails.
backup_firmware() {
    local i=$1 dev=${DEV_ARRAY[$1]} dir
    dir="$BACKUP_DIR/$(date +%Y%m%d-%H%M%S)-${dev//:/-}-${DEV_PSID[i]:-unknown}-${DEV_FW[i]:-unknown}"
    mkdir -p "$dir" || { echo "[-] Could not create $dir."; return 1; }
    echo "[*] Backing up the current firmware of $dev to $dir ..."
    mstflint -d "$dev" query full >"$dir/query.txt" 2>&1 || true
    mstconfig -d "$dev" query >"$dir/mstconfig.txt" 2>&1 || true
    if ! mstflint -d "$dev" ri "$dir/firmware.bin" || [[ ! -s "$dir/firmware.bin" ]]; then
        echo "[-] Reading the current firmware back failed; not burning without a backup."
        echo "    (answer n at the backup prompt, or pass --no-backup, to burn without one)"
        return 1
    fi
    echo "[+] Backup saved: $dir/firmware.bin"
    echo "    Restore with: mstflint -d $dev -i $dir/firmware.bin -allow_psid_change burn"
}

# want_backup <index>: whether to back the card's firmware up before burning.
# --backup/--no-backup decide; --yes backs up; otherwise a y/n prompt where
# Enter (or end of input) keeps the backup.
want_backup() {
    local answer
    case "$DO_BACKUP" in
        yes) return 0 ;;
        no) return 1 ;;
    esac
    [[ $ASSUME_YES -eq 1 ]] && return 0
    while true; do
        read -r -p "Back up the current firmware of ${DEV_ARRAY[$1]} to $BACKUP_DIR first? [Y/n]: " answer || return 0
        case "$answer" in
            "" | [yY] | [yY][eE][sS]) return 0 ;;
            [nN] | [nN][oO]) return 1 ;;
        esac
        echo "    Please answer y or n."
    done
}

# flash_command <index> <bin> <crossflash 0|1> <assume-yes 0|1>: the mstflint
# burn command, one argument per line (no eval). Options precede the command.
flash_command() {
    printf '%s\n' mstflint -d "${DEV_ARRAY[$1]}" -i "$2"
    [[ "$3" -eq 1 ]] && printf '%s\n' -allow_psid_change -allow_rom_change
    [[ "${4:-0}" -eq 1 ]] && printf '%s\n' -y
    printf '%s\n' burn
}

confirm() { # <prompt> <word>: true when the user types word (or --yes)
    local answer
    [[ $ASSUME_YES -eq 1 ]] && return 0
    read -r -p "$1" answer
    [[ "$answer" == "$2" ]]
}

ask_yes_no() { # <prompt> <flag value: yes|no|ask>
    local answer
    case "$2" in
        yes) return 0 ;;
        no) return 1 ;;
    esac
    [[ $ASSUME_YES -eq 1 ]] && return 1
    read -r -p "$1 (y/n): " answer
    [[ "$answer" == [yY] ]]
}

reset_firmware() { # <index>
    local i=$1
    if [[ "${DEV_FAMILY[i]}" == "ConnectX-3" || "${DEV_FAMILY[i]}" == "ConnectX-3 Pro" ]]; then
        echo "[!] ${DEV_FAMILY[i]} does not support mstfwreset."
        echo "    Reboot the system (or unload/reload the mlx4_core driver) to activate the new firmware."
        return 0
    fi
    if ask_yes_no "Reset the NIC firmware on ${DEV_ARRAY[i]} now (avoids a reboot)?" "$DO_RESET"; then
        echo "[*] Resetting firmware on ${DEV_ARRAY[i]}..."
        if mstfwreset -d "${DEV_ARRAY[i]}" -y reset; then
            echo "[+] Firmware reset complete."
        else
            echo "[-] Firmware reset FAILED. The new firmware is flashed but NOT yet active."
            echo "    A full system reboot (or driver unload/reload) is REQUIRED to load it."
        fi
    fi
}

# flash_device <index> <bin>: validate the image against this card, back up,
# confirm and burn. Returns 1 when it refused or the burn failed.
flash_device() {
    local i=$1 bin=$2 query image_psid image_fw image_pn image_gen target_gen crossflash=0 row ans
    local k_opn k_gen k_speed k_if kcores_gen
    local dev=${DEV_ARRAY[$1]} family=${DEV_FAMILY[$1]} psid=${DEV_PSID[$1]} fw=${DEV_FW[$1]}
    local -a cmd

    # Never flash a device whose initial query failed: an empty PSID would be
    # classified as a cross-flash and burned with -allow_psid_change against an
    # unknown device (normal for a card stuck in livefish/recovery mode).
    if [[ -z "$psid" ]]; then
        echo "[-] Device $dev is not queryable (empty PSID) -- refusing to flash."
        echo "    If it is genuinely in recovery mode, flash it by hand after confirming the image:"
        echo "        mstflint -d $dev -i <image>.bin -allow_psid_change burn"
        return 1
    fi

    if ! query=$(mstflint -i "$bin" query full 2>/dev/null); then
        echo "[-] $(basename "$bin") is not a valid Mellanox firmware image, or cannot be read."
        return 1
    fi
    image_psid=$(query_field "$query" "PSID")
    image_fw=$(query_field "$query" "FW Version")
    image_pn=$(query_field "$query" "Part Number")
    if [[ -z "$image_psid" ]]; then
        echo "[-] Could not extract the PSID from the image. Aborting."
        return 1
    fi

    echo ""
    echo "============================================================"
    echo "                    FIRMWARE VALIDATION                     "
    echo "============================================================"
    echo "Target Device:      $dev ($family)"
    echo "Current OEM:        $(get_oem_from_psid "$psid")"
    echo "Current Part No:    ${DEV_PN[i]}"
    echo "Image Part No:      ${image_pn:-<not present in image>}"
    echo "Current PSID:       $psid"
    echo "Image PSID:         $image_psid"
    echo "Current FW Version: $fw"
    echo "Image FW Version:   $image_fw"
    echo "============================================================"

    # mstflint's own chip check blocks cross-GENERATION images, but
    # -allow_psid_change disables the wrong-board guard within one, so the image
    # family is derived independently from its FW major version.
    image_gen=$(get_gen_from_fw_major "${image_fw%%.*}")
    target_gen=$(get_gen_from_family "$family")
    if [[ -n "$image_gen" && -n "$target_gen" && "$image_gen" != "$target_gen" ]]; then
        echo "[-] FATAL: Firmware family mismatch -- refusing to flash."
        echo "    Device family: $family (generation $target_gen); image FW $image_fw implies $image_gen."
        echo "    Burning a wrong-family image (especially with -allow_psid_change) WILL brick the card."
        return 1
    elif [[ -z "$image_gen" || -z "$target_gen" ]]; then
        echo "[!] Warning: could not cross-check the image family"
        echo "    (image generation '${image_gen:-unknown}', device generation '${target_gen:-unknown}')."
        echo "    Verify manually that this image matches the hardware before continuing."
    fi

    if [[ "$fw" == "$image_fw" && "$psid" == "$image_psid" ]]; then
        echo "[+] The card already runs this firmware ($fw); nothing to burn."
        return 0
    fi

    if [[ "$psid" == "$image_psid" ]] && fw_older "$image_fw" "$fw"; then
        echo "[!] DOWNGRADE: the image ($image_fw) is older than the card's firmware ($fw)."
        if [[ $ALLOW_DOWNGRADE -ne 1 ]]; then
            if [[ $ASSUME_YES -eq 1 ]] || ! { read -r -p "Type 'DOWNGRADE' to continue anyway: " ans && [[ "$ans" == DOWNGRADE ]]; }; then
                echo "[-] Not downgrading (pass --allow-downgrade to allow it)."
                return 1
            fi
        fi
    fi

    if [[ "$psid" != "$image_psid" ]]; then
        crossflash=1
        echo "[!] CROSS-FLASH DETECTED (PSID $psid -> $image_psid)."
        echo "    The burn uses -allow_psid_change and -allow_rom_change."
        if fetch_kcores; then
            row=$(kcores_row_for_psid "$image_psid" <"$KCORES_FILE")
            if [[ -n "$row" ]]; then
                IFS='|' read -r _ k_opn _ k_gen k_speed k_if _ _ <<<"$row"
                echo "    The image is for: $k_opn ($k_gen, $k_if, $k_speed) per the KCORES list."
                echo "    Make sure this card has the same ports and speed."
                kcores_gen=$(kcores_family_gen "$k_gen")
                if [[ -n "$target_gen" && -n "$kcores_gen" && "$kcores_gen" != "$target_gen" ]]; then
                    echo "[-] FATAL: KCORES lists $image_psid as $k_gen, not $family -- refusing to flash."
                    return 1
                fi
            else
                echo "    (the image PSID $image_psid is not in the KCORES list; verify the board match yourself)"
            fi
        fi
        if [[ $ASSUME_YES -eq 1 && $ALLOW_CROSSFLASH -ne 1 ]]; then
            echo "[-] Refusing an unattended cross-flash; add --allow-crossflash to confirm the PSID change."
            return 1
        fi
    else
        echo "[+] Standard update (PSIDs match)."
    fi

    if want_backup "$i"; then
        backup_firmware "$i" || return 1
    else
        echo "[!] Burning without a backup of the current firmware."
    fi

    mapfile -t cmd < <(flash_command "$i" "$bin" "$crossflash" "$ASSUME_YES")
    echo "[*] Command: ${cmd[*]}"
    if ! confirm "Are you ABSOLUTELY sure you want to proceed? Type 'YES' in all caps to burn: " YES; then
        echo "Flash operation aborted by user."
        return 1
    fi
    echo "[*] Initiating firmware burn..."
    "${cmd[@]}" || { echo "[-] Flash failed. Check the error output above."; return 1; }
    echo "[+] Flash successful!"
    reset_firmware "$i"
}

# online_update <index>: standard cards, via NVIDIA's own MFT tool.
online_update() {
    local i=$1 dev=${DEV_ARRAY[$1]} out latest
    if ! command -v mlxfwmanager &>/dev/null; then
        echo "[-] --online needs NVIDIA's MFT (mlxfwmanager); mstflint alone cannot fetch images."
        return 1
    fi
    if [[ "${DEV_PSID[i]}" != MT_* ]]; then
        echo "[-] --online only updates standard (MT_) cards; ${DEV_PSID[i]:-this card} needs a cross-flash image."
        return 1
    fi
    echo "[*] Asking NVIDIA for the latest firmware for ${DEV_PSID[i]}..."
    out=$(mlxfwmanager --online-query-psid "${DEV_PSID[i]}" 2>&1) || true
    printf '%s\n' "$out" | sed 's/^/    /'
    latest=$(printf '%s\n' "$out" | grep -oE '\b[0-9]{1,2}\.[0-9]{2,4}\.[0-9]{4}\b' | sort -V | tail -n 1)
    if [[ -n "$latest" && -n "${DEV_FW[i]}" ]] && ! fw_older "${DEV_FW[i]}" "$latest"; then
        echo "[+] ${DEV_FW[i]} is already the latest NVIDIA lists ($latest)."
        return 0
    fi
    [[ -n "$latest" ]] && echo "[*] Latest available: $latest (card runs ${DEV_FW[i]})"
    if want_backup "$i"; then
        backup_firmware "$i" || return 1
    else
        echo "[!] Updating without a backup of the current firmware."
    fi
    if ! confirm "Let mlxfwmanager download and burn it on $dev? Type 'YES': " YES; then
        echo "Online update aborted by user."
        return 1
    fi
    mlxfwmanager -d "$dev" --online -u -y || { echo "[-] mlxfwmanager failed."; return 1; }
    reset_firmware "$i"
}

configure_uefi() { # <index>
    local i=$1 dev=${DEV_ARRAY[$1]} kv applied=0
    local -a keys=(EXP_ROM_UEFI_x86_ENABLE=1 EXP_ROM_UEFI_ARM_ENABLE=0 UEFI_HII_EN=1 EXP_ROM_PXE_ENABLE=0 LEGACY_BOOT_PROTOCOL=0)
    if [[ "${DEV_FAMILY[i]}" == "ConnectX-3" || "${DEV_FAMILY[i]}" == "ConnectX-3 Pro" ]]; then
        # ConnectX-3 lacks the 5th-gen+ UEFI TLVs, so its boot keys are applied
        # one at a time; one unsupported key must not void the rest.
        keys=(LEGACY_BOOT_PROTOCOL_P1=1 LEGACY_BOOT_PROTOCOL_P2=1 BOOT_OPTION_ROM_EN_P1=1 BOOT_OPTION_ROM_EN_P2=1)
        echo "[*] ${DEV_FAMILY[i]} uses legacy firmware-config keys; applying them one at a time..."
        for kv in "${keys[@]}"; do
            if mstconfig -y -d "$dev" set "$kv" &>/dev/null; then
                echo "    [+] $kv"
                applied=1
            else
                echo "    [!] $kv skipped (unsupported on this firmware)"
            fi
        done
        [[ $applied -eq 1 ]] || echo "[-] No ConnectX-3 boot keys were accepted; see: mstconfig -d $dev query"
    else
        echo "[*] Applying mstconfig UEFI settings to $dev..."
        if mstconfig -y -d "$dev" set "${keys[@]}"; then
            echo "[+] UEFI configuration applied."
        else
            echo "[-] Failed to apply the UEFI configuration."
        fi
    fi
    # Report what the card will actually use from the next boot on.
    echo "[*] Boot settings now stored on $dev (next boot):"
    mstconfig -d "$dev" query "${keys[@]%%=*}" 2>/dev/null | grep -E "^[[:space:]]+[A-Za-z_0-9]+[[:space:]]" | sed 's/^/   /' \
        || echo "    (mstconfig could not report them)"
}

# --- Main ------------------------------------------------------------------------

require_root() {
    if [[ $EUID -ne 0 ]]; then
        echo "[-] Error: This script must be run as root."
        exit 1
    fi
}

require_tools() {
    local dep
    for dep in mstflint mstconfig lspci curl unzip mstfwreset; do
        if ! command -v "$dep" &>/dev/null; then
            echo "[-] Error: required utility '$dep' not found."
            case "$dep" in
                mstflint|mstconfig|mstfwreset) echo "    Install mstflint (Fedora: dnf install mstflint; Arch: it is in the AUR, yay -S mstflint). The workstation setup scripts' core profile installs it." ;;
                lspci) echo "    Install pciutils." ;;
                *) echo "    Install $dep." ;;
            esac
            exit 1
        fi
    done
}

parse_args() {
    LIST_ONLY=0 DEVICE_ARG="" IMAGE_ARG="" CHECKSUM="" ONLINE=0 ALL_MATCHING=0 SKIP_FLASH=0
    DO_UEFI=ask DO_RESET=ask ALLOW_DOWNGRADE=0 ALLOW_CROSSFLASH=0 DO_BACKUP=ask ASSUME_YES=0
    BACKUP_DIR=$DEFAULT_BACKUP_DIR
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -l|--list) LIST_ONLY=1 ;;
            -d|--device) DEVICE_ARG=${2:?--device needs a value}; shift ;;
            -i|--image) IMAGE_ARG=${2:?--image needs a value}; shift ;;
            --checksum) CHECKSUM=${2:?--checksum needs a value}; shift ;;
            --online) ONLINE=1 ;;
            --all-matching) ALL_MATCHING=1 ;;
            --skip-flash) SKIP_FLASH=1 ;;
            --uefi) DO_UEFI=yes ;;
            --no-uefi) DO_UEFI=no ;;
            --reset) DO_RESET=yes ;;
            --no-reset) DO_RESET=no ;;
            --allow-downgrade) ALLOW_DOWNGRADE=1 ;;
            --allow-crossflash) ALLOW_CROSSFLASH=1 ;;
            --backup-dir) BACKUP_DIR=${2:?--backup-dir needs a value}; shift ;;
            --backup) DO_BACKUP=yes ;;
            --no-backup) DO_BACKUP=no ;;
            -y|--yes) ASSUME_YES=1 ;;
            -h|--help) usage; exit 0 ;;
            *) echo "[-] Unknown option: $1"; usage; return 1 ;;
        esac
        shift
    done
    if [[ -n "$CHECKSUM" && -z "$(checksum_tool "$CHECKSUM")" ]]; then
        echo "[-] --checksum must be a SHA-256 (64 hex) or MD5 (32 hex) value."
        return 1
    fi
    if [[ $ASSUME_YES -eq 1 && -z "$DEVICE_ARG" && $LIST_ONLY -eq 0 ]]; then
        echo "[-] --yes needs --device."
        return 1
    fi
    if [[ $ASSUME_YES -eq 1 && -z "$IMAGE_ARG" && $ONLINE -eq 0 && $SKIP_FLASH -eq 0 && $LIST_ONLY -eq 0 ]]; then
        echo "[-] --yes needs --image, --online or --skip-flash."
        return 1
    fi
}

main() {
    local choice target nvidia_url tmp_dir j status=0
    local -a targets
    parse_args "$@" || exit 1
    require_root
    require_tools

    echo "============================================================"
    echo "    Mellanox Smart Detector & Cross-Flasher (mstflint)      "
    echo "============================================================"
    echo "[*] Scanning for Mellanox PCIe devices..."
    if ! detect_devices; then
        echo "[-] No Mellanox NICs found on this system."
        exit 0
    fi
    print_devices
    [[ $LIST_ONLY -eq 1 ]] && exit 0

    choice=$DEVICE_ARG
    if [[ -z "$choice" ]]; then
        read -r -p "Select a device to process (1-${#DEV_ARRAY[@]}) or 'q' to quit: " choice
        [[ "$choice" == "q" ]] && { echo "Exiting..."; exit 0; }
    fi
    target=$(resolve_device "$choice")
    if [[ -z "$target" ]]; then
        echo "[-] Invalid selection: $choice"
        exit 1
    fi

    # The selected card, then (with --all-matching) every other card that has
    # the same PSID and family and so takes the same image.
    targets=("$target")
    if [[ $ALL_MATCHING -eq 1 && -n "${DEV_PSID[target]}" ]]; then
        for j in "${!DEV_ARRAY[@]}"; do
            [[ $j -ne $target && "${DEV_PSID[j]}" == "${DEV_PSID[target]}" && "${DEV_FAMILY[j]}" == "${DEV_FAMILY[target]}" ]] && targets+=("$j")
        done
        echo "[*] Cards to process: ${#targets[@]} (${DEV_PSID[target]}, ${DEV_FAMILY[target]})"
    fi

    if [[ $SKIP_FLASH -eq 0 && $ONLINE -eq 0 && -z "$IMAGE_ARG" ]]; then
        nvidia_url=$(get_fw_url "${DEV_PN[target]}" "${DEV_FAMILY[target]}")
        echo ""
        echo "============================================================"
        echo "                   FIRMWARE DOWNLOAD GUIDE                  "
        echo "============================================================"
        echo "Card: $(get_oem_from_psid "${DEV_PSID[target]}") ${DEV_FAMILY[target]} (${DEV_PN[target]:-unknown PN})"
        echo "The image MUST match the ${DEV_FAMILY[target]} hardware architecture."
        echo "1. NVIDIA firmware for ${DEV_FAMILY[target]}: $nvidia_url"
        if [[ "${DEV_PSID[target]}" != MT_* ]]; then
            echo "2. Find the NVIDIA part number this OEM card corresponds to:"
            print_kcores_candidates "${DEV_FAMILY[target]}"
        fi
        if [[ "${DEV_PSID[target]}" == MT_* ]] && command -v mlxfwmanager &>/dev/null; then
            echo "   Or type 'online' to let NVIDIA's mlxfwmanager fetch and burn the latest image."
        fi
        echo "Then give the downloaded .zip/.bin (path), or its direct URL."
        echo "============================================================"
        read -r -p "Firmware file or URL ('skip' to go to UEFI): " IMAGE_ARG
        case "$IMAGE_ARG" in
            skip|s|"") SKIP_FLASH=1 ;;
            online) ONLINE=1 ;;
        esac
        if [[ $SKIP_FLASH -eq 0 && $ONLINE -eq 0 && -z "$CHECKSUM" ]]; then
            read -r -p "SHA-256 or MD5 from NVIDIA's download page (Enter to skip): " CHECKSUM
            if [[ -n "$CHECKSUM" && -z "$(checksum_tool "$CHECKSUM")" ]]; then
                echo "[-] That is neither a SHA-256 nor an MD5 value."
                exit 1
            fi
        fi
    fi

    if [[ $SKIP_FLASH -eq 1 ]]; then
        echo "[*] Skipping firmware flash..."
    elif [[ $ONLINE -eq 1 ]]; then
        for j in "${targets[@]}"; do online_update "$j" || status=1; done
    else
        tmp_dir=$(mktemp -d -t mlnx_fw_XXXXXX)
        if ! fetch_image "$IMAGE_ARG" "$tmp_dir" \
            || { [[ -n "$CHECKSUM" ]] && ! verify_checksum "$IMAGE_FILE" "$CHECKSUM"; } \
            || ! extract_bin "$IMAGE_FILE" "$tmp_dir"; then
            rm -rf "$tmp_dir"
            exit 1
        fi
        echo "[+] Firmware image: $(basename "$BIN_PATH")"
        for j in "${targets[@]}"; do
            flash_device "$j" "$BIN_PATH" || status=1
        done
        rm -rf "$tmp_dir"
    fi
    [[ -n "${KCORES_FILE:-}" ]] && rm -f "$KCORES_FILE"

    echo ""
    echo "============================================================"
    echo "                  UEFI PXE CONFIGURATION                    "
    echo "============================================================"
    if ask_yes_no "Configure ${#targets[@]} card(s) for UEFI PXE boot now?" "$DO_UEFI"; then
        for j in "${targets[@]}"; do configure_uefi "$j"; done
    fi

    echo ""
    if [[ "${DEV_FAMILY[target]}" == "ConnectX-3" || "${DEV_FAMILY[target]}" == "ConnectX-3 Pro" ]]; then
        echo "[!] A complete system reboot (or unload/reload of the mlx4_core driver) is required for changes to take effect."
    else
        echo "[!] A complete system reboot (or 'mstfwreset -d <device> -y reset') is required for changes to take effect."
    fi
    exit "$status"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
