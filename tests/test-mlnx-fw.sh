#!/usr/bin/env bash
# mlnx-fw-flash-update.sh against stub mstflint/mstconfig/lspci/curl: the pure
# helpers, then whole runs (standard update, cross-flash, downgrade, family
# mismatch, checksum, backup, --all-matching, UEFI) without any hardware.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${REPO_ROOT}/mlnx-fw-flash-update.sh
T=$(mktemp -d "${TMPDIR:-/var/tmp}/mlnx-fw.XXXXXX")
trap 'rm -rf -- "${T}"' EXIT

fail() { printf 'ASSERT: %s\n' "$*" >&2; exit 1; }

# --- stub environment ---------------------------------------------------------
# Two ConnectX-4 Lx cards (Dell OEM PSID by default) and one unqueryable card.
mkdir -p "${T}/bin" "${T}/sys/0000:03:00.0" "${T}/sys/0000:04:00.0" "${T}/sys/0000:05:00.0"
echo 0x1015 >"${T}/sys/0000:03:00.0/device"
echo 0x1015 >"${T}/sys/0000:04:00.0/device"
echo 0x1015 >"${T}/sys/0000:05:00.0/device"
cat >"${T}/kcores.md" <<'EOF'
| NVIDIA SKU         | Model (Legacy OPN)           | Adapter IC Part Number | ECCN    | PSID                   | Generation             | Max Network Speed | Interface Type | Supported Speeds | Host Interface [PCIe] | Frator | Comment |
|--------------------|------------------------------|------------------------|---------|------------------------|------------------------|-------------------|----------------|------------------|-----------------------|--------|---------|
| 900-9X4B0-0053-0T1 | MCX4121A-ACAT                |                        |         | MT_2420110034          | ConnectX-4 Lx EN       | 25 GbE            | 2 x SFP28      | 1/10/25          | Gen 3.0 x8            | PCIE   |         |
| 900-9X4B0-0010-0T1 | MCX4111A-XCAT                |                        |         | MT_2410110034          | ConnectX-4 Lx EN       | 10 GbE            | 1 x SFP28      | 1/10             | Gen 3.0 x8            | PCIE   |         |
|                    | MCX416A-CCAT                 |                        |         | MT_2150110033          | ConnectX-4 EN          | 100 GbE           | 2 x QSFP28     | 10/25/40/50/100  | Gen 3.0 x16           | PCIE   |         |
|                    | MCX623106AN-CDAT             |                        |         | MT_0000000359          | ConnetcX-6 DX EN       | 100 GbE           | 2 x QSFP56     | 10/25/40/50/100  | Gen 4.0 x16           | PCIE   |         |
|                    | MCX516A-CCAT                 |                        |         | MT_0000000012          | ConnextX-5 EN          | 100 GbE           | 2 x QSFP28     | 10/25/40/50/100  | Gen 3.0 x16           | PCIE   |         |
EOF
cat >"${T}/bin/lspci" <<'EOF'
#!/bin/bash
printf '0000:03:00.0 Ethernet controller: Mellanox Technologies MT27710 Family [ConnectX-4 Lx]\n'
printf '0000:03:00.1 Ethernet controller: Mellanox Technologies MT27710 Family [ConnectX-4 Lx]\n'
printf '0000:04:00.0 Ethernet controller: Mellanox Technologies MT27710 Family [ConnectX-4 Lx]\n'
printf '0000:05:00.0 Ethernet controller: Mellanox Technologies MT27710 Family [ConnectX-4 Lx]\n'
EOF
# mstflint: device queries come from $STUB/<dev>.query, image queries from
# <image>.query; burns and read-backs are logged to $STUB/calls.
cat >"${T}/bin/mstflint" <<'EOF'
#!/bin/bash
echo "mstflint $*" >>"$STUB/calls"
dev="" img=""
while [[ $# -gt 0 ]]; do
  case $1 in
    -d) dev=$2; shift ;;
    -i) img=$2; shift ;;
    query) [[ -n $img ]] && { cat "$img.query" 2>/dev/null || exit 1; exit 0; }
           cat "$STUB/$dev.query" 2>/dev/null || exit 1; exit 0 ;;
    ri) [[ -n ${STUB_RI_FAIL:-} ]] && exit 1; echo firmware >"$2"; exit 0 ;;
    burn) exit 0 ;;
  esac
  shift
done
EOF
cat >"${T}/bin/mstconfig" <<'EOF'
#!/bin/bash
echo "mstconfig $*" >>"$STUB/calls"
[[ " $* " == *" query "* ]] && printf 'Configurations:  Next Boot\n         EXP_ROM_UEFI_x86_ENABLE   True(1)\n'
exit 0
EOF
cat >"${T}/bin/mstfwreset" <<'EOF'
#!/bin/bash
echo "mstfwreset $*" >>"$STUB/calls"
EOF
cat >"${T}/bin/curl" <<'EOF'
#!/bin/bash
out="" url=""
while [[ $# -gt 0 ]]; do
  case $1 in -o) out=$2; shift ;; http*) url=$1 ;; esac
  shift
done
case $url in
  *kcores*|*KCORES*) cp "$STUB/kcores.md" "$out" ;;
  *) cp "$STUB/served/${url##*/}" "$out" 2>/dev/null || exit 22 ;;
esac
EOF
chmod +x "${T}/bin/"*
export STUB=${T} SYSFS_PCI=${T}/sys PATH=${T}/bin:${PATH}

dev_query() { # <dev> <psid> <fw> [pn]
  printf 'Image type:            FS3\nFW Version:            %s\nPart Number:           %s\nDescription:           x\nPSID:                  %s\n' \
    "$3" "${4:-0RN9H0}" "$2" >"${T}/$1.query"
}
image() { # <name> <psid> <fw> [pn]: a firmware "image" with its query fixture
  echo "image $1" >"${T}/$1"
  printf 'FW Version:            %s\nPart Number:           %s\nPSID:                  %s\n' "$3" "${4:-MCX4121A-ACA_Ax}" "$2" >"${T}/$1.query"
}
reset_cards() {
  dev_query 0000:03:00.0 DEL2420110034 14.20.1010
  dev_query 0000:04:00.0 DEL2420110034 14.20.1010
  rm -f "${T}/0000:05:00.0.query"
  : >"${T}/calls"
}
run() { # main in a subshell (no root needed); output to $T/out
  ( # shellcheck disable=SC1090
    source "${SCRIPT}"
    require_root() { :; }
    main "$@" ) >"${T}/out" 2>&1
}
burns() { grep ' burn$' "${T}/calls" || true; }

# --- pure helpers ----------------------------------------------------------------
test_helpers() (
  # shellcheck disable=SC1090
  source "${SCRIPT}"
  [[ $(get_mlx_family 1015) == "ConnectX-4 Lx" && $(get_gen_from_family "ConnectX-5 Ex") == CX5 ]] || fail 'family maps'
  [[ $(get_gen_from_fw_major 22) == CX6Dx ]] || fail 'fw major map'
  [[ $(get_fw_url MCX4121A-ACA "ConnectX-4 Lx" | wc -l) == 1 ]] || fail 'a part-number match returns one URL'
  [[ $(get_fw_url UNKNOWN "ConnectX-6 Dx") == https://network.nvidia.com/support/firmware/connectx6dx/ ]] || fail 'family fallback URL'
  fw_older 14.20.1010 14.32.1010 && ! fw_older 14.32.1010 14.20.1010 && ! fw_older 1.2.3 1.2.3 || fail 'fw_older'
  [[ $(checksum_tool "$(printf '%064d' 0)") == sha256sum && $(checksum_tool "$(printf '%032d' 0)") == md5sum && -z $(checksum_tool xyz) ]] \
    || fail 'checksum_tool'
  [[ $(kcores_family_gen "ConnetcX-6 DX EN") == CX6Dx && $(kcores_family_gen "ConnextX-5 VPI OCP") == CX5 \
     && $(kcores_family_gen "ConnectX-4 Lx EN") == CX4Lx && -z $(kcores_family_gen "BlueField-2 DPU") ]] || fail 'kcores_family_gen'
  local rows
  rows=$(kcores_rows "ConnectX-4" <"${T}/kcores.md")
  [[ $(wc -l <<<"${rows}") == 1 && ${rows} == *MCX416A-CCAT* ]] || fail "ConnectX-4 must not match ConnectX-4 Lx rows (got: ${rows})"
  [[ $(kcores_rows "ConnectX-4 Lx" <"${T}/kcores.md" | wc -l) == 2 ]] || fail 'ConnectX-4 Lx rows'
  [[ $(kcores_rows "ConnectX-6 Dx" <"${T}/kcores.md") == *MCX623106AN-CDAT* ]] || fail 'misspelled generation names are normalized'
  [[ $(kcores_row_for_psid MT_2410110034 <"${T}/kcores.md") == *"MCX4111A-XCAT|MT_2410110034|ConnectX-4 Lx EN|10 GbE|1 x SFP28"* ]] || fail 'row by PSID'
  # shellcheck disable=SC2034 # read by the sourced resolve_device
  DEV_ARRAY=([1]=0000:03:00.0 [2]=0000:04:00.0)
  [[ $(resolve_device 2) == 2 && $(resolve_device 03:00.0) == 1 && $(resolve_device 0000:04:00) == 2 && -z $(resolve_device 9) ]] \
    || fail 'resolve_device'
  [[ $(flash_command 1 img.bin 1 1 | paste -sd ' ') == 'mstflint -d 0000:03:00.0 -i img.bin -allow_psid_change -allow_rom_change -y burn' ]] \
    || fail 'cross-flash command (options before burn)'
  [[ $(flash_command 1 img.bin 0 0 | paste -sd ' ') == 'mstflint -d 0000:03:00.0 -i img.bin burn' ]] || fail 'standard command'
  parse_args --yes -i x 2>/dev/null >/dev/null && fail '--yes without --device is refused'
  parse_args --checksum abc >/dev/null 2>&1 && fail 'a malformed --checksum is refused'
  parse_args -d 1 --yes >/dev/null 2>&1 && fail '--yes needs an image, --online or --skip-flash'
  parse_args -d 1 -i x --yes --uefi --no-reset --all-matching >/dev/null || fail 'valid flags'
  [[ ${DO_UEFI} == yes && ${DO_RESET} == no && ${ALL_MATCHING} == 1 && ${ASSUME_YES} == 1 ]] || fail 'flag values'
  [[ ${DO_BACKUP} == ask ]] || fail 'the backup is asked for by default'
  parse_args -d 1 -i x --backup >/dev/null && [[ ${DO_BACKUP} == yes ]] || fail '--backup'
  parse_args -d 1 -i x --no-backup >/dev/null && [[ ${DO_BACKUP} == no ]] || fail '--no-backup'
)

# --- whole runs ---------------------------------------------------------------------
test_runs() {
  local backups=${T}/backups
  reset_cards
  run --list || fail "--list failed: $(cat "${T}/out")"
  grep -q '^\[1\] PCI Address: 0000:03:00.0' "${T}/out" && grep -q '^\[3\] PCI Address: 0000:05:00.0' "${T}/out" \
    && grep -q 'Could not query' "${T}/out" || fail "--list output: $(cat "${T}/out")"
  ! grep -q '03:00.1' "${T}/out" || fail 'multi-function cards are listed once'
  [[ -z $(burns) ]] || fail '--list burned something'

  # Standard update (same PSID, newer image), unattended.
  reset_cards
  image std.bin DEL2420110034 14.32.1010
  run -d 1 -i "${T}/std.bin" --yes --no-uefi --no-reset --backup-dir "${backups}" || fail "standard update failed: $(cat "${T}/out")"
  [[ $(burns) == "mstflint -d 0000:03:00.0 -i ${T}/std.bin -y burn" ]] || fail "standard burn command (got: $(burns))"
  ls "${backups}"/*-0000-03-00.0-DEL2420110034-14.20.1010/firmware.bin >/dev/null 2>&1 || fail 'no firmware backup before the burn'
  grep -q 'ri .*firmware.bin' "${T}/calls" || fail 'the backup did not read the firmware back'

  # Cross-flash needs --allow-crossflash with --yes, and shows the KCORES row.
  reset_cards
  image cross.bin MT_2420110034 14.32.1010
  run -d 1 -i "${T}/cross.bin" --yes --no-uefi --no-reset --backup-dir "${backups}" && fail 'unattended cross-flash without --allow-crossflash'
  grep -q 'add --allow-crossflash' "${T}/out" && [[ -z $(burns) ]] || fail "cross-flash refusal (got: $(cat "${T}/out"))"
  reset_cards
  run -d 1 -i "${T}/cross.bin" --yes --allow-crossflash --no-uefi --no-reset --backup-dir "${backups}" || fail "cross-flash failed: $(cat "${T}/out")"
  [[ $(burns) == *'-allow_psid_change -allow_rom_change -y burn' ]] || fail "cross-flash burn command (got: $(burns))"
  grep -q 'MCX4121A-ACAT (ConnectX-4 Lx EN, 2 x SFP28, 25 GbE)' "${T}/out" || fail 'cross-flash does not show the KCORES row'

  # A KCORES row of another family is refused even when the FW major matches.
  reset_cards
  image wrongkc.bin MT_2150110033 14.32.1010
  run -d 1 -i "${T}/wrongkc.bin" --yes --allow-crossflash --no-uefi --no-reset --backup-dir "${backups}" && fail 'KCORES family mismatch was burned'
  [[ -z $(burns) ]] || fail 'KCORES family mismatch burned'

  # Downgrade: refused unattended, allowed with --allow-downgrade.
  reset_cards
  image old.bin DEL2420110034 14.10.1000
  run -d 1 -i "${T}/old.bin" --yes --no-uefi --no-reset --backup-dir "${backups}" && fail 'unattended downgrade was burned'
  grep -q 'DOWNGRADE' "${T}/out" && [[ -z $(burns) ]] || fail 'downgrade refusal'
  reset_cards
  run -d 1 -i "${T}/old.bin" --yes --allow-downgrade --no-uefi --no-reset --backup-dir "${backups}" || fail 'allowed downgrade failed'
  [[ -n $(burns) ]] || fail '--allow-downgrade did not burn'

  # Wrong family (FW 16.x = ConnectX-5 on a ConnectX-4 Lx) is always refused.
  reset_cards
  image cx5.bin DEL2420110034 16.35.1012
  run -d 1 -i "${T}/cx5.bin" --yes --allow-downgrade --allow-crossflash --no-uefi --no-reset --backup-dir "${backups}" && fail 'wrong family burned'
  grep -q 'family mismatch' "${T}/out" && [[ -z $(burns) ]] || fail 'family mismatch refusal'

  # An unqueryable card is always refused.
  reset_cards
  run -d 3 -i "${T}/std.bin" --yes --allow-crossflash --no-uefi --no-reset --backup-dir "${backups}" && fail 'unqueryable card burned'
  grep -q 'empty PSID' "${T}/out" && [[ -z $(burns) ]] || fail 'empty-PSID refusal'

  # A failed read-back blocks the burn; --no-backup skips it.
  reset_cards
  STUB_RI_FAIL=1 run -d 1 -i "${T}/std.bin" --yes --no-uefi --no-reset --backup-dir "${backups}" && fail 'burned after a failed backup'
  [[ -z $(burns) ]] || fail 'a failed backup did not block the burn'
  reset_cards
  STUB_RI_FAIL=1 run -d 1 -i "${T}/std.bin" --yes --no-backup --no-uefi --no-reset || fail '--no-backup run failed'
  [[ -n $(burns) ]] && ! grep -q ' ri ' "${T}/calls" || fail '--no-backup still read the firmware back'

  # Interactive: the backup is a y/n prompt before the YES confirmation. n
  # skips it; Enter keeps it; anything else asks again; --backup skips the
  # question. (read -p shows no prompt on piped input, so the answers' effects
  # are checked.)
  reset_cards
  printf 'n\nYES\n' | run -d 1 -i "${T}/std.bin" --no-uefi --no-reset --backup-dir "${backups}" \
    || fail "interactive no-backup run failed: $(cat "${T}/out")"
  [[ -n $(burns) ]] && ! grep -q ' ri ' "${T}/calls" || fail 'answering n still read the firmware back'
  grep -q 'Burning without a backup' "${T}/out" || fail 'no warning when burning without a backup'
  reset_cards
  printf '\nYES\n' | run -d 1 -i "${T}/std.bin" --no-uefi --no-reset --backup-dir "${backups}" \
    || fail "interactive default-backup run failed: $(cat "${T}/out")"
  grep -q ' ri ' "${T}/calls" && [[ -n $(burns) ]] || fail 'Enter at the backup prompt did not back up'
  reset_cards
  printf 'maybe\ny\nYES\n' | run -d 1 -i "${T}/std.bin" --no-uefi --no-reset --backup-dir "${backups}" \
    || fail "interactive re-asked run failed: $(cat "${T}/out")"
  [[ $(grep -c 'Please answer y or n' "${T}/out") == 1 ]] || fail "an invalid answer was not asked again: $(cat "${T}/out")"
  grep -q ' ri ' "${T}/calls" && [[ -n $(burns) ]] || fail 'y at the backup prompt did not back up and burn'
  reset_cards
  printf 'YES\n' | run -d 1 -i "${T}/std.bin" --backup --no-uefi --no-reset --backup-dir "${backups}" \
    || fail "--backup run failed: $(cat "${T}/out")"
  # Had it asked, YES would be an invalid answer and nothing would be left
  # for the burn confirmation.
  ! grep -q 'Please answer' "${T}/out" && grep -q ' ri ' "${T}/calls" && [[ -n $(burns) ]] \
    || fail "--backup still asked or skipped the backup: $(cat "${T}/out")"

  # A zip from a URL, with a checksum: right one burns, wrong one refuses.
  reset_cards
  mkdir -p "${T}/served" "${T}/zipsrc"
  cp "${T}/std.bin" "${T}/zipsrc/fw-ConnectX4Lx.bin"
  cp "${T}/std.bin.query" "${T}/zipsrc/fw-ConnectX4Lx.bin.query"
  (cd "${T}/zipsrc" && python3 -c "import zipfile; z=zipfile.ZipFile('${T}/served/fw.bin.zip','w'); z.write('fw-ConnectX4Lx.bin')")
  local sum
  sum=$(sha256sum "${T}/served/fw.bin.zip" | cut -d' ' -f1)
  ( cd "${T}" && run -d 1 -i https://example.invalid/fw.bin.zip --checksum 0000000000000000000000000000000000000000000000000000000000000000 \
      --yes --no-uefi --no-reset --backup-dir "${backups}" ) && fail 'checksum mismatch burned'
  grep -q 'Checksum mismatch' "${T}/out" && [[ -z $(burns) ]] || fail 'checksum mismatch refusal'
  # an extracted image's stub query fixture is looked up by its file name
  sed -i 's|cat "$img.query" 2>/dev/null|cat "$img.query" 2>/dev/null \|\| cat "$STUB/zipsrc/$(basename "$img").query"|' "${T}/bin/mstflint"
  reset_cards
  run -d 1 -i https://example.invalid/fw.bin.zip --checksum "${sum}" --yes --no-uefi --no-reset --backup-dir "${backups}" \
    || fail "zip from URL with checksum failed: $(cat "${T}/out")"
  grep -q 'sha256 checksum matches' "${T}/out" && [[ $(burns) == *'/fw-ConnectX4Lx.bin -y burn' ]] || fail "zip burn (got: $(burns))"

  # --all-matching flashes both cards with the same PSID; --uefi configures both.
  reset_cards
  run -d 1 -i "${T}/std.bin" --yes --all-matching --uefi --no-reset --backup-dir "${backups}" || fail "--all-matching failed: $(cat "${T}/out")"
  [[ $(burns | wc -l) == 2 ]] && burns | grep -q '0000:04:00.0' || fail "--all-matching burns (got: $(burns))"
  [[ $(grep -c 'mstconfig -y -d .* set EXP_ROM_UEFI_x86_ENABLE=1' "${T}/calls") == 2 ]] || fail 'UEFI keys not applied to both cards'
  grep -q 'EXP_ROM_UEFI_x86_ENABLE   True(1)' "${T}/out" || fail 'applied UEFI settings are not reported'

  # --reset activates the firmware.
  reset_cards
  run -d 1 -i "${T}/std.bin" --yes --no-uefi --reset --backup-dir "${backups}" || fail '--reset run failed'
  grep -q '^mstfwreset -d 0000:03:00.0 -y reset' "${T}/calls" || fail '--reset did not reset the card'
}

test_helpers
printf 'PASS mlnx-fw helpers (families, URLs, versions, checksums, KCORES, commands, flags)\n'
test_runs
printf 'PASS mlnx-fw runs (backup, standard, cross-flash, downgrade, family, checksum, all-matching, UEFI, reset)\n'
