#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/var/tmp}/workstation-helpers.XXXXXX")
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() { printf 'ASSERT: %s\n' "$*" >&2; exit 1; }

load_helpers() {
  local script=$1
  set --
  # Fedora's URL constants expand %fedora before preflight. Stub only that
  # read so these platform-independent helpers can also run on Ubuntu CI.
  rpm() {
    [[ ${1:-} == -E && ${2:-} == %fedora ]] || return 1
    printf '44\n'
  }
  # The preflight marker follows every helper definition in both scripts.
  # The selected repository script is intentionally dynamic.
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${REPO_ROOT}/${script}")
  # Preflight sources the shared Freon renderer (also run by
  # freon-sensors.service at boot).
  # shellcheck source=files/usr/local/libexec/freon-sensors
  source "${REPO_ROOT}/files/usr/local/libexec/freon-sensors"
}

test_put_file() (
  load_helpers "$1"
  local case_dir=${TEST_ROOT}/${1%.sh}
  install -d "${case_dir}"
  printf 'desired\n' >"${case_dir}/source"

  put_file "${case_dir}/source" "${case_dir}/target" 0640
  (( PUT_FILE_CHANGED == 1 ))
  [[ $(stat -c '%a' "${case_dir}/target") == 640 ]]
  put_file "${case_dir}/source" "${case_dir}/target" 0640
  (( PUT_FILE_CHANGED == 0 ))

  printf 'do-not-change\n' >"${case_dir}/link-target"
  ln -s "${case_dir}/link-target" "${case_dir}/symlink-dest"
  put_file "${case_dir}/source" "${case_dir}/symlink-dest" 0644
  [[ ! -L ${case_dir}/symlink-dest ]]
  cmp -s "${case_dir}/source" "${case_dir}/symlink-dest"
  grep -qx 'do-not-change' "${case_dir}/link-target"
)

test_put_file_failure() {
  local script=$1 case_dir=${TEST_ROOT}/failure-${1%.sh} rc=0
  install -d "${case_dir}"
  printf 'desired\n' >"${case_dir}/source"
  (
    load_helpers "${script}"
    install() { return 66; }
    if put_file "${case_dir}/source" "${case_dir}/target"; then
      exit 90
    fi
    exit 91
  ) >/dev/null 2>&1 || rc=$?
  [[ ${rc} == 1 ]]
  [[ ! -e ${case_dir}/target ]]
}

# A root file in a directory only root can read (/etc/firewalld,
# /etc/audit/rules.d) converges: the comparison runs through sudo, so an
# unchanged file is not reinstalled (and its reloads rerun) on every pass.
test_root_put_file_unreadable_dir() (
  load_helpers "$1"
  local case_dir=${TEST_ROOT}/root-unreadable-${1%.sh}
  local locked=${case_dir}/locked
  install -d "${locked}"
  printf 'desired\n' >"${case_dir}/source"
  # sudo opens the locked directory for the one command and reports root
  # ownership, as on a real system.
  sudo() {
    local rc=0
    chmod 0755 "${locked}"
    case $1 in
      restorecon) ;;
      install) shift; local args=(); while (( $# )); do
          case $1 in -o|-g) shift ;; *) args+=("$1") ;; esac; shift; done
        command install "${args[@]}" || rc=$? ;;
      stat) shift; command stat "$@" | sed -E 's/:[0-9]+:[0-9]+$/:0:0/' || rc=$? ;;
      *) "$@" || rc=$? ;;
    esac
    chmod 0000 "${locked}"
    return "${rc}"
  }
  chmod 0000 "${locked}"
  put_file -s "${case_dir}/source" "${locked}/target" >/dev/null
  (( PUT_FILE_CHANGED == 1 )) || { chmod 0755 "${locked}"; fail "$1: first root install not reported"; }
  put_file -s "${case_dir}/source" "${locked}/target" >/dev/null
  local changed=${PUT_FILE_CHANGED}
  chmod 0755 "${locked}"
  (( changed == 0 )) || fail "$1: an unchanged root file in an unreadable directory was reinstalled"
)

# --check reads a file in a root-only directory through cached sudo (and
# reports it unverified, not drifted, without it); a file the user can read,
# or one that is really missing, is compared directly. Status words only:
# each script words its labels its own way.
test_check_file_root_only() (
  load_helpers "$1"
  local root=${TEST_ROOT}/check-file-${1%.sh} out
  mkdir -p "${root}/open" "${root}/locked"
  printf 'want\n' >"${root}/src"
  cp -- "${root}/src" "${root}/open/same"
  printf 'other\n' >"${root}/open/differs"
  cp -- "${root}/src" "${root}/locked/same"
  printf 'other\n' >"${root}/locked/differs"
  chmod 0000 "${root}/locked"
  sudo() {
    local rc=0
    [[ ${1:-} == -n ]] && shift
    [[ ${SUDO_CACHED:-0} == 1 ]] || return 1
    chmod 0755 "${root}/locked"
    "$@" || rc=$?
    chmod 0000 "${root}/locked"
    return "${rc}"
  }
  statuses() { awk '{ printf "%s ", $1 }'; }
  SUDO_CACHED=0
  out=$({ check_file "${root}/src" "${root}/open/same"; check_file "${root}/src" "${root}/open/differs"
    check_file "${root}/src" "${root}/open/missing"; check_file "${root}/src" "${root}/gone/dir/missing"
    check_file "${root}/src" "${root}/locked/same"; } | statuses)
  [[ ${out} == 'CURRENT DRIFT DRIFT DRIFT NOTE ' ]] || { chmod 0755 "${root}/locked"; fail "$1: check_file without sudo: ${out}"; }
  SUDO_CACHED=1
  out=$({ check_file <(printf 'want\n') "${root}/locked/same"; check_file "${root}/src" "${root}/locked/differs"
    check_file "${root}/src" "${root}/locked/missing"; } | statuses)
  chmod 0755 "${root}/locked"
  [[ ${out} == 'CURRENT DRIFT DRIFT ' ]] || fail "$1: check_file with cached sudo: ${out}"
)

test_root_put_file_failure() {
  local script=$1 case_dir=${TEST_ROOT}/root-failure-${1%.sh} rc=0
  install -d "${case_dir}"
  printf 'desired\n' >"${case_dir}/source"
  (
    load_helpers "${script}"
    sudo() { return 66; }
    if put_file -s "${case_dir}/source" "${case_dir}/target"; then
      exit 90
    fi
    exit 91
  ) >/dev/null 2>&1 || rc=$?
  [[ ${rc} == 1 ]]
  [[ ! -e ${case_dir}/target ]]
}

test_pacman_statuses() (
  load_helpers setup-arch-workstation.sh
  pacman() {
    [[ $1 == -T ]]
    printf 'missing-one\nmissing-two\n'
    printf 'warning that must not become a package name\n' >&2
    return 127
  }
  find_missing_pkgs one two
  [[ ${MISSING_PKGS[*]} == 'missing-one missing-two' ]]
)

test_pacman_operational_failure() {
  local rc=0
  (
    load_helpers setup-arch-workstation.sh
    pacman() { printf 'database unavailable\n' >&2; return 42; }
    if find_missing_pkgs one; then exit 90; fi
    exit 91
  ) >/dev/null 2>&1 || rc=$?
  [[ ${rc} == 1 ]]
}

test_repo_matching() (
  load_helpers setup-fedora-workstation.sh
  dnf() {
    printf 'repo id repo name\n'
    printf 'sing-box Sing Box\n'
    printf 'sing-box-testing Similar Prefix\n'
  }
  dnf_repo_enabled sing-box
  ! dnf_repo_enabled sing
)

test_fedora_flatpak_inventory_failure() {
  local rc=0
  (
    load_helpers setup-fedora-workstation.sh
    flatpak() { return 42; }
    if flatpak_install org.example.App; then exit 90; fi
    exit 91
  ) >/dev/null 2>&1 || rc=$?
  [[ ${rc} == 1 ]]
}

test_freon_sensors() (
  load_helpers "$1"
  local dir=${TEST_ROOT}/freon-${1%.sh} out
  install -d "${dir}"
  freon() { render_freon_sensors "$1" "${dir}/$2.json" "${@:3}"; }
  hot() { freon "$@" | sed -n 's/^hot-sensors=//p'; }

  printf '%s' '{"coretemp-isa-0000":{"Core 0":{"temp2_input":39},"Package id 0":{"temp1_input":40}},
    "acpitz-acpi-0":{"temp1":{"temp1_input":30}},"nvme-pci-0100":{"Composite":{"temp1_input":33}}}' \
    >"${dir}/intel.json"
  [[ $(hot intel intel) == "['Package id 0']" ]]
  # NVIDIA's proprietary driver: the nvidia-smi name, and Freon must read it.
  out=$(freon intel intel "NVIDIA GeForce RTX 4070")
  grep -Fxq "hot-sensors=['Package id 0', 'NVIDIA GeForce RTX 4070']" <<<"${out}"
  grep -Fxq 'use-gpu-nvidia=true' <<<"${out}"
  [[ $(hot intel intel "O'Neil \\ GPU") == "['Package id 0', 'O\\'Neil \\\\ GPU']" ]]

  # AMD: Tctl, and the dGPU's edge even when the APU's amdgpu chip lists
  # first (Freon then names the second "edge" "edge-1").
  printf '%s' '{"amdgpu-pci-0500":{"edge":{"temp1_input":42}},
    "k10temp-pci-00c3":{"Tctl":{"temp1_input":45},"Tccd1":{"temp3_input":40}},
    "amdgpu-pci-0300":{"vddgfx":{"in0_input":0.8},"edge":{"temp1_input":50},"junction":{"temp2_input":55}}}' \
    >"${dir}/amd-dgpu.json"
  [[ $(hot amd amd-dgpu) == "['Tctl', 'edge-1']" ]]
  # An AMD APU alone: its iGPU has a dedicated sensor.
  printf '%s' '{"k10temp-pci-00c3":{"Tctl":{"temp1_input":45}},"amdgpu-pci-0500":{"edge":{"temp1_input":42}}}' \
    >"${dir}/amd-apu.json"
  [[ $(hot amd amd-apu) == "['Tctl', 'edge']" ]]
  # Intel Arc on xe.
  printf '%s' '{"coretemp-isa-0000":{"Package id 0":{"temp1_input":40}},"xe-pci-0300":{"pkg":{"temp2_input":48},"vram":{"temp3_input":50}}}' \
    >"${dir}/intel-arc.json"
  [[ $(hot intel intel-arc) == "['Package id 0', 'pkg']" ]]

  # Arm thermal zones: unlabeled temp1s, numbered in listing order.
  printf '%s' '{"gpuss0_thermal-virtual-0":{"temp1":{"temp1_input":30}},
    "cpu0_top_thermal-virtual-0":{"temp1":{"temp1_input":40}}}' >"${dir}/qcom.json"
  [[ $(hot qualcomm qcom) == "['temp1-1']" ]]
  [[ $(hot nvidia qcom) == "['temp1-1']" ]]
  printf '%s' '{"macsmc_hwmon-isa-0000":{"NAND Flash":{"temp1_input":35},"CPU P-core 1":{"temp2_input":44}}}' \
    >"${dir}/apple.json"
  [[ $(hot apple apple) == "['CPU P-core 1']" ]]

  # Nothing recognized: no keyfile, so Freon keeps average/maximum.
  [[ -z $(freon unknown qcom) ]]
  [[ -z $(freon intel apple) ]]
)

# The boot-time refresh: rewrites the keyfile and runs dconf update only when
# the render changed (a GPU swap), removes it when nothing is recognized, and
# never touches a converged system.
test_freon_refresh() (
  # shellcheck source=files/usr/local/libexec/freon-sensors
  source "${REPO_ROOT}/files/usr/local/libexec/freon-sensors"
  local dir=${TEST_ROOT}/freon-refresh updates=0 render
  install -d "${dir}/db/local.d"
  FREON_SENSORS_KEYFILE=${dir}/db/local.d/20-freon-sensors
  render_freon_sensors_live() { [[ -z ${render} ]] || printf '%s\n' "${render}"; }
  freon_dconf_update() { updates=$((updates + 1)); }
  # Arc card on i915 at setup time: its unlabeled sensor.
  render=$'[org/gnome/shell/extensions/freon]\nhot-sensors=[\'Tctl\', \'temp1-1\']'
  freon_sensors_refresh >/dev/null
  (( updates == 1 ))
  freon_sensors_refresh >/dev/null
  (( updates == 1 ))
  # Swapped for a Radeon: re-rendered, dconf updated once.
  render=$'[org/gnome/shell/extensions/freon]\nhot-sensors=[\'Tctl\', \'edge\']'
  freon_sensors_refresh >/dev/null
  (( updates == 2 ))
  grep -Fxq "hot-sensors=['Tctl', 'edge']" "${FREON_SENSORS_KEYFILE}"
  [[ $(stat -c %a "${FREON_SENSORS_KEYFILE}") == 644 ]]
  # Nothing staged is left where dconf update would read it.
  [[ $(find "${dir}" -type f | wc -l) == 1 ]]
  # Nothing recognized: the keyfile goes, once.
  render=
  freon_sensors_refresh >/dev/null
  (( updates == 3 ))
  [[ ! -e ${FREON_SENSORS_KEYFILE} ]]
  freon_sensors_refresh >/dev/null
  (( updates == 3 ))
  # A failed render changes nothing.
  render_freon_sensors_live() { return 1; }
  ! freon_sensors_refresh 2>/dev/null
  (( updates == 3 ))
  # Sourcing defines functions only; it never runs the refresh.
  [[ -z $(bash -c 'source "$1"' _ "${REPO_ROOT}/files/usr/local/libexec/freon-sensors") ]]
)

test_cpu_platform() (
  load_helpers "$1"
  local root=${TEST_ROOT}/cpu-${1%.sh}
  install -d "${root}"/{intel,amd,arm,qcom,apple,nv}/proc \
    "${root}/qcom/sys/firmware/devicetree/base" "${root}/apple/sys/firmware/devicetree/base" \
    "${root}/nv/sys/devices/soc0"
  printf 'vendor_id\t: GenuineIntel\n' >"${root}/intel/proc/cpuinfo"
  printf 'vendor_id\t: AuthenticAMD\n' >"${root}/amd/proc/cpuinfo"
  printf 'CPU implementer\t: 0x41\n' | tee "${root}"/{arm,qcom,apple,nv}/proc/cpuinfo >/dev/null
  printf 'qcom,x1e80100-crd\0qcom,x1e80100\0' >"${root}/qcom/sys/firmware/devicetree/base/compatible"
  printf 'apple,j414c\0apple,t6000\0' >"${root}/apple/sys/firmware/devicetree/base/compatible"
  printf 'jep106:036b:0241\n' >"${root}/nv/sys/devices/soc0/soc_id"
  [[ $(detect_cpu_platform "${root}/intel") == intel ]]
  [[ $(detect_cpu_platform "${root}/amd") == amd ]]
  [[ $(detect_cpu_platform "${root}/qcom") == qualcomm ]]
  [[ $(detect_cpu_platform "${root}/apple") == apple ]]
  [[ $(detect_cpu_platform "${root}/nv") == nvidia ]]
  [[ $(detect_cpu_platform "${root}/arm") == unknown ]]
)

test_dock_aliases() (
  load_helpers "$1"
  local root=${TEST_ROOT}/dock-${1%.sh}
  install -d "${root}/rpm/applications" "${root}/flatpak/applications"
  : >"${root}/rpm/applications/bugdom.desktop"
  : >"${root}/rpm/applications/chrome.desktop"
  : >"${root}/flatpak/applications/io.jor.mightymike.desktop"
  # shellcheck disable=SC2034  # read by the sourced desktop_id_present
  APP_DATA_DIRS=("${root}/rpm" "${root}/flatpak")
  # Flatpak -> package and package -> Flatpak, in place; unknown and
  # not-installed entries are left for the dock to skip.
  [[ $(swap_dock_aliases "['chrome.desktop', 'io.jor.bugdom.desktop', 'mightymike.desktop', 'gone.desktop']") \
     == "['chrome.desktop', 'bugdom.desktop', 'io.jor.mightymike.desktop', 'gone.desktop']" ]]
  # Both forms listed (the shipped default) collapse to the installed one.
  [[ $(swap_dock_aliases "['bugdom.desktop', 'io.jor.bugdom.desktop']") == "['bugdom.desktop']" ]]
  [[ $(swap_dock_aliases "['chrome.desktop']") == "['chrome.desktop']" ]]
)

test_games_folder() (
  load_helpers "$1"
  local root=${TEST_ROOT}/games-folder-${1%.sh}
  install -d "${root}"
  [[ $(games_folder_children "['Utilities', 'YaST']") == "['Games', 'Utilities', 'YaST']" ]]
  [[ $(games_folder_children "['Utilities', 'Games']") == "['Games', 'Utilities']" ]]
  [[ $(games_folder_children "@as []") == "['Games']" ]]

  # The keyfile keeps GNOME's own folders (vendor default) after Games and
  # gathers launchers by category; without gsettings, upstream's default.
  gsettings() { [[ $* == 'get org.gnome.desktop.app-folders folder-children' ]] && printf "['System', 'Utilities']\n"; }
  render_games_folder >"${root}/keyfile"
  grep -Fxq "folder-children=['Games', 'System', 'Utilities']" "${root}/keyfile"
  grep -Fxq '[org/gnome/desktop/app-folders/folders/Games]' "${root}/keyfile"
  grep -Fxq "categories=['Game']" "${root}/keyfile"
  grep -Fxq "apps=['steam.desktop', 'com.valvesoftware.Steam.desktop', 'wine-Programs-Battle.net-Battle.net.desktop']" "${root}/keyfile"
  grep -Fxq 'translate=false' "${root}/keyfile"
  gsettings() { return 1; }
  [[ $(render_games_folder | grep '^folder-children=') == "folder-children=['Games', 'Utilities', 'YaST', 'Pardus']" ]]

  # The user's saved lists: Games joins a saved folder list once; the
  # previously pinned game launchers leave a saved dock; nothing happens
  # before the folder is installed.
  local -A saved=()
  user_dconf_read() { printf '%s\n' "${saved[$1]:-}"; }
  dconf() { [[ $1 == write ]] || return 1; saved[$2]=$3; }
  note() { :; }
  # shellcheck disable=SC2034 # read by the sourced reconcile_user_games_folder
  GAMES_FOLDER_KEYFILE=${root}/missing
  saved[/org/gnome/desktop/app-folders/folder-children]="['Utilities']"
  saved[/org/gnome/shell/favorite-apps]="['chrome.desktop', 'bugdom.desktop', 'io.jor.mightymike.desktop', 'supertux2.desktop']"
  reconcile_user_games_folder
  [[ ${saved[/org/gnome/desktop/app-folders/folder-children]} == "['Utilities']" ]]
  # shellcheck disable=SC2034 # read by the sourced reconcile_user_games_folder
  GAMES_FOLDER_KEYFILE=${root}/keyfile
  reconcile_user_games_folder
  [[ ${saved[/org/gnome/desktop/app-folders/folder-children]} == "['Games', 'Utilities']" ]]
  [[ ${saved[/org/gnome/shell/favorite-apps]} == "['chrome.desktop', 'supertux2.desktop']" ]]
  reconcile_user_games_folder
  [[ ${saved[/org/gnome/desktop/app-folders/folder-children]} == "['Games', 'Utilities']" ]]
  # Unset keys stay unset (the system default applies).
  saved=()
  reconcile_user_games_folder
  [[ -z ${saved[/org/gnome/desktop/app-folders/folder-children]:-} ]]
  [[ -z ${saved[/org/gnome/shell/favorite-apps]:-} ]]
  # Neither shipped dock pins a game any more.
  ! grep -E "favorite-apps=.*(bugdom|mightymike|cromagrally)" \
    "${REPO_ROOT}"/files/etc/dconf/db/local.d/10-shell-{fedora,arch}
)

test_rtl_usb_firmware() (
  load_helpers "$1"
  local root=${TEST_ROOT}/rtl-usb-fw-${1%.sh} vendored=${REPO_ROOT}/files/usr/lib/firmware/rtl_nic
  local entry name other out
  install -d "${root}/fw" "${root}/files/usr/lib/firmware/rtl_nic"
  # Every vendored blob is the pinned v2.22.1 build, pinned identically in
  # every workstation script, build_archiso.sh and the provenance README.
  [[ ${RTL_USB_FW[*]%%|*} == 'rtl8157-1.fw rtl8159-1.fw rtl8159-2.fw' ]] || fail "firmware list: ${RTL_USB_FW[*]%%|*}"
  for entry in "${RTL_USB_FW[@]}"; do
    name=${entry%%|*}
    [[ $(sha256sum "${vendored}/${name}") == "${entry#*|} "* ]] || fail "${name}: SHA-256"
    grep -aFq "${name%.fw} v2.22.1 2026/06/03" "${vendored}/${name}" || fail "${name}: version string"
    for other in setup-fedora-workstation.sh setup-arch-workstation.sh setup-debian-workstation.sh build_archiso.sh; do
      grep -Fq "\"${entry}\"" "${REPO_ROOT}/${other}" || fail "${name} is not pinned the same in ${other}"
    done
    grep -Fq "${entry#*|}" "${vendored}/README.md" || fail "${name}: SHA-256 missing from the rtl_nic README"
  done
  # The kernel would accept each one; RTL8157 carries Realtek's ram16 patch
  # (0x0014), and rtl8159-2.fw the same ram17 patch as rtl8159-1.fw.
  out=$(python3 -I "${vendored}/pack.py" check "${vendored}"/*.fw) || fail 'kernel-style firmware check'
  grep -q 'rtl8157-1.fw: ok, PHY patch version 0x0014, 9888 bytes' <<<"${out}" || fail "rtl8157-1.fw check: ${out}"
  cmp -s <(tail -c +65 "${vendored}/rtl8159-1.fw") <(tail -c +65 "${vendored}/rtl8159-2.fw") \
    || fail 'rtl8159-2.fw does not carry the rtl8159-1.fw patch'

  # shellcheck disable=SC2034 # read by the sourced helpers
  RTL_USB_FW_DIR=${root}/fw
  FILES=${REPO_ROOT}/files
  local log=${root}/log
  : >"${log}"
  note() { :; }
  sudo() { printf '%s\n' "$*" >>"${log}"; "$@"; }
  put_file() {
    PUT_FILE_CHANGED=0
    cmp -s -- "${*: -2:1}" "${*: -1}" && return 0
    cp -- "${*: -2:1}" "${*: -1}"
    PUT_FILE_CHANGED=1
  }
  all_current() {
    local e
    for e in "${RTL_USB_FW[@]}"; do rtl_usb_fw_current "${e%%|*}" "${e#*|}" || return 1; done
  }

  # No distro copies: all three are installed and the initramfs flagged; a
  # re-run changes nothing.
  ! all_current || fail 'current before install'
  apply_rtl_usb_firmware
  (( RTL_USB_FW_CHANGED == 1 )) && all_current || fail 'first install'
  for entry in "${RTL_USB_FW[@]}"; do cmp -s "${vendored}/${entry%%|*}" "${root}/fw/${entry%%|*}" || fail "${entry%%|*} not installed"; done
  apply_rtl_usb_firmware
  (( RTL_USB_FW_CHANGED == 0 )) || fail 'unchanged re-run flagged the initramfs'
  # The distro starts shipping one of them: only that copy of ours goes.
  : >"${root}/fw/rtl8159-1.fw.zst"
  ! all_current || fail 'current with a superseded copy'
  apply_rtl_usb_firmware
  (( RTL_USB_FW_CHANGED == 1 )) || fail 'removal did not flag the initramfs'
  [[ ! -e ${root}/fw/rtl8159-1.fw && -f ${root}/fw/rtl8157-1.fw && -f ${root}/fw/rtl8159-2.fw ]] || fail 'wrong copy removed'
  all_current || fail 'not current after the hand-off'
  apply_rtl_usb_firmware
  (( RTL_USB_FW_CHANGED == 0 )) || fail 'hand-off re-run flagged the initramfs'
  # A plain file that is not ours is never removed.
  printf 'other\n' >"${root}/fw/rtl8159-1.fw"
  apply_rtl_usb_firmware
  [[ -f ${root}/fw/rtl8159-1.fw ]] && (( RTL_USB_FW_CHANGED == 0 )) || fail "removed a file that is not ours"
  # A vendored blob that does not match its pin is refused before install.
  cp "${vendored}"/*.fw "${root}/files/usr/lib/firmware/rtl_nic/"
  printf 'x' >>"${root}/files/usr/lib/firmware/rtl_nic/rtl8157-1.fw"
  rm -f "${root}/fw/rtl8157-1.fw"
  # shellcheck disable=SC2034 # read by the sourced apply_rtl_usb_firmware
  FILES=${root}/files
  ( apply_rtl_usb_firmware ) >/dev/null 2>&1 && fail 'installed a blob that does not match its pin'
  [[ ! -e ${root}/fw/rtl8157-1.fw ]] || fail 'the mismatched blob was installed'
)

# pack.py against a synthetic r8152.c: the file layout, the build, the
# source comparison, and the kernel checks that reject damaged files.
test_rtl_fw_packer() {
  local root=${TEST_ROOT}/rtl-packer pack=${REPO_ROOT}/files/usr/lib/firmware/rtl_nic/pack.py out
  mkdir -p "${root}"
  cat >"${root}/r8152.c" <<'SRC'
#define DRIVER_VERSION "v9.8.7"DRIVER_SUFFIX" (2030/01/02)"
	} else if (tp->version == RTL_VER_16) {
		static u8 ram16[] = {
			0x6c, 0xe8, 0x00, 0xa0, /* comment */
			0xff, 0xff, 0xff, 0xff};

		code_ver = 0x0014;
	} else if (tp->version == RTL_VER_17_QFN68 ||
		   tp->version == RTL_VER_17_QFN100) {
		static u8 ram17[] = {
			0x36, 0xb4, 0x23, 0x80,
			0x38, 0xb4, 0x00, 0x61,
			0xff, 0xff, 0xff, 0xff};

		code_ver = 0x0022;
SRC
  python3 -I "${pack}" build "${root}/r8152.c" "${root}/out" --driver-version 2.22.1 >/dev/null 2>&1 \
    && fail 'built from the wrong Realtek release'
  python3 -I "${pack}" build "${root}/r8152.c" "${root}/out" --driver-version 9.8.7 >/dev/null || fail 'packer build'
  out=$(python3 -I "${pack}" check "${root}"/out/*.fw --source "${root}/r8152.c") || fail "packer check: ${out}"
  [[ $(grep -c ': ok, ' <<<"${out}") == 3 ]] || fail "packer outputs: ${out}"
  grep -aFq 'rtl8157-1 v9.8.7 2030/01/02' "${root}/out/rtl8157-1.fw" && grep -aFq 'tgphy_ramcode_v14_usb_20300102' "${root}/out/rtl8157-1.fw" \
    || fail 'version and info strings'
  # Layout: 64-byte header, 16-byte block header + 32-byte info + patch padded
  # to 8, then the 8-byte END block.
  [[ $(stat -c %s "${root}/out/rtl8157-1.fw") == $((64 + 48 + 8 + 8)) ]] || fail 'rtl8157-1.fw size'
  [[ $(stat -c %s "${root}/out/rtl8159-1.fw") == $((64 + 48 + 16 + 8)) ]] || fail 'rtl8159-1.fw size (padding)'
  cmp -s "${root}/out/rtl8159-1.fw" "${root}/out/rtl8159-2.fw" && fail 'rtl8159-2.fw kept the -1 version string'
  # Damage the patch: the checksum no longer matches.
  cp "${root}/out/rtl8159-1.fw" "${root}/bad.fw"
  printf '\x00' | dd of="${root}/bad.fw" bs=1 seek=120 conv=notrunc status=none
  python3 -I "${pack}" check "${root}/bad.fw" >/dev/null 2>&1 && fail 'accepted a checksum mismatch'
  # A patch that differs from the source is caught by --source.
  sed -i 's/0x36, 0xb4, 0x23, 0x80/0x36, 0xb4, 0x23, 0x81/' "${root}/r8152.c"
  python3 -I "${pack}" check "${root}/out/rtl8159-1.fw" --source "${root}/r8152.c" >/dev/null 2>&1 \
    && fail 'accepted a patch that differs from r8152.c'
  return 0
}

# build_archiso.sh's firmware block, run on its own: every pinned file lands
# in the image and in the initramfs FILES list.
test_archiso_rtl_usb_firmware() {
  local root=${TEST_ROOT}/archiso-fw
  mkdir -p "${root}"
  sed -n '/^# --- Realtek USB Ethernet firmware/,/^# --- passwd/p' "${REPO_ROOT}/build_archiso.sh" >"${root}/block.sh"
  grep -q 'RTL_USB_FW_FILES' "${root}/block.sh" || fail 'build_archiso.sh firmware block not found'
  BASE_DIR=${REPO_ROOT} PROFILE_DIR=${root}/profile bash -e "${root}/block.sh" || fail 'build_archiso.sh firmware block failed'
  cmp -s "${REPO_ROOT}/files/usr/lib/firmware/rtl_nic/rtl8157-1.fw" "${root}/profile/airootfs/usr/lib/firmware/rtl_nic/rtl8157-1.fw" \
    && [[ -f ${root}/profile/airootfs/usr/lib/firmware/rtl_nic/rtl8159-2.fw ]] || fail 'archiso image firmware'
  grep -Fxq 'FILES=(/usr/lib/firmware/rtl_nic/rtl8157-1.fw /usr/lib/firmware/rtl_nic/rtl8159-1.fw /usr/lib/firmware/rtl_nic/rtl8159-2.fw)' \
    "${root}/profile/airootfs/etc/mkinitcpio.conf.d/archiso.conf" || fail "archiso initramfs FILES: $(grep FILES "${root}/profile/airootfs/etc/mkinitcpio.conf.d/archiso.conf")"
}

test_wazuh_journald() (
  load_helpers "$1"
  local root=${TEST_ROOT}/wazuh-${1%.sh} out
  install -d "${root}"
  cat >"${root}/stock.conf" <<'CONF'
<ossec_config>
  <client>
    <server>
      <address>0.0.0.0</address>
    </server>
  </client>
  <localfile>
    <log_format>syslog</log_format>
    <location>/var/log/messages</location>
  </localfile>
</ossec_config>
CONF
  out=$(render_wazuh_config "${root}/stock.conf" wazuh.lan)
  # One journald block, as Wazuh documents it: location journald, units by filter.
  grep -Fxq '    <location>journald</location>' <<<"${out}" || fail 'journald location missing'
  grep -Fxq '    <filter field="_SYSTEMD_UNIT">^(clamav-clamonacc|clamav-media-scan|rasdaemon)\.service$</filter>' <<<"${out}" \
    || fail "unit filter missing (got: ${out})"
  [[ $(grep -c '<log_format>journald</log_format>' <<<"${out}") == 1 ]] || fail 'more than one journald block'
  grep -Fxq '    <location>/var/log/messages</location>' <<<"${out}" || fail 'an unrelated block was dropped'
  [[ $(tail -n 1 <<<"${out}") == '</ossec_config>' ]] || fail 'stanzas not inserted before </ossec_config>'
  # A config from earlier runs: the unit-as-location blocks are replaced.
  render_wazuh_config "${root}/stock.conf" wazuh.lan >"${root}/current.conf"
  awk '$0 == "    <location>journald</location>" { print "    <location>clamav-clamonacc.service</location>"; next }
       /<filter field=/ { next } { print }' "${root}/current.conf" >"${root}/old.conf"
  sed -i 's|</ossec_config>|  <localfile>\n    <log_format>journald</log_format>\n    <location>clamav-media-scan.service</location>\n  </localfile>\n</ossec_config>|' "${root}/old.conf"
  grep -Fq 'clamav-media-scan.service</location>' "${root}/old.conf" || fail 'test setup: old media-scan block missing'
  out=$(render_wazuh_config "${root}/old.conf" wazuh.lan)
  ! grep -q '<location>clamav-' <<<"${out}" || fail "old unit-as-location blocks survive (got: ${out})"
  [[ ${out} == "$(<"${root}/current.conf")" ]] || fail 'migrating an old config does not give the current rendering'
  # Idempotent.
  [[ $(render_wazuh_config "${root}/current.conf" wazuh.lan) == "$(<"${root}/current.conf")" ]] \
    || fail 'render_wazuh_config is not idempotent'
)

test_strv_merge() (
  load_helpers "$1"
  [[ $(strv_merge "['a', 'old@x', 'b']" "old@x,gone@y" "['c']" a c d) == "['a', 'b', 'd']" ]]
  [[ $(strv_merge "@as []" "" "@as []" x y) == "['x', 'y']" ]]
  [[ $(strv_merge "['a']" "a" "@as []") == "@as []" ]]
  [[ $(strv_merge "['a', 'b']" "" "@as []" b a) == "['a', 'b']" ]]
)

# Default browser with a stubbed gio: Firefox or unset moves to Chrome, Chrome
# stays, another browser the user picked is kept, nothing before Chrome is in.
test_default_browser_stub() (
  load_helpers "$1"
  local root=${TEST_ROOT}/browser-stub-${1%.sh} type
  local -A mime=()
  install -d "${root}/share/applications"
  # shellcheck disable=SC2034  # read by the sourced desktop_id_present
  APP_DATA_DIRS=("${root}/share")
  note() { :; }
  gio() {
    [[ $1 == mime && ${XDG_CURRENT_DESKTOP:-} == GNOME ]] || return 1
    if (( $# == 3 )); then mime[$2]=$3; return 0; fi
    if [[ -n ${mime[$2]:-} ]]; then
      printf 'Default application for \xe2\x80\x9c%s\xe2\x80\x9d: %s\nRegistered applications:\n' "$2" "${mime[$2]}"
    else
      printf 'No default applications for \xe2\x80\x9c%s\xe2\x80\x9d\n' "$2"
      return 2
    fi
  }

  mime[x-scheme-handler/https]=firefox.desktop
  reconcile_default_browser
  [[ ${mime[x-scheme-handler/https]} == firefox.desktop ]] || fail 'changed the default before Chrome was installed'
  [[ -z $(default_browser_status) ]] || fail 'checked before Chrome was installed'

  : >"${root}/share/applications/google-chrome.desktop"
  mime[text/html]=org.mozilla.firefox.desktop
  [[ $(default_browser_status) == 'DRIFT default browser: x-scheme-handler/http=unset x-scheme-handler/https=firefox.desktop text/html=org.mozilla.firefox.desktop application/xhtml+xml=unset (not google-chrome.desktop)' ]] \
    || fail "status before: $(default_browser_status)"
  reconcile_default_browser
  for type in "${DEFAULT_BROWSER_TYPES[@]}"; do
    [[ ${mime[${type}]} == google-chrome.desktop ]] || fail "${type} is ${mime[${type}]:-unset}"
  done
  [[ $(default_browser_status) == 'CURRENT default browser google-chrome.desktop' ]] || fail "status after: $(default_browser_status)"

  mime[x-scheme-handler/https]=brave-browser.desktop
  reconcile_default_browser
  [[ ${mime[x-scheme-handler/https]} == brave-browser.desktop ]] || fail "replaced the user's own browser"
  [[ $(default_browser_status) == 'NOTE default browser: brave-browser.desktop '* ]] || fail "status kept: $(default_browser_status)"
)

# The same against the real gio and the shipped gnome-mimeapps.list, in a
# throwaway XDG tree: the distribution's Firefox default, the system file
# that overrides it, and a user's saved Firefox default moved to Chrome.
test_default_browser_gio() (
  load_helpers "$1"
  local root=${TEST_ROOT}/browser-gio-${1%.sh} id
  install -d "${root}/data/applications" "${root}/sysconf" "${root}/home/.config" "${root}/home/.local/share"
  for id in google-chrome firefox brave-browser; do
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=/bin/true %%U\nMimeType=%s\n' "${id}" \
      'text/html;application/xhtml+xml;x-scheme-handler/http;x-scheme-handler/https;' \
      >"${root}/data/applications/${id}.desktop"
  done
  printf '[Default Applications]\nx-scheme-handler/https=firefox.desktop\ntext/html=firefox.desktop\n' \
    >"${root}/data/applications/gnome-mimeapps.list"
  export HOME=${root}/home XDG_CONFIG_HOME=${root}/home/.config XDG_DATA_HOME=${root}/home/.local/share \
    XDG_CONFIG_DIRS=${root}/sysconf XDG_DATA_DIRS=${root}/data
  # shellcheck disable=SC2034  # read by the sourced desktop_id_present
  APP_DATA_DIRS=("${root}/data")
  note() { :; }
  [[ $(browser_default x-scheme-handler/https) == firefox.desktop ]] || fail 'fixture: distro default'
  install -m 0644 "${REPO_ROOT}/files/etc/xdg/gnome-mimeapps.list" "${root}/sysconf/gnome-mimeapps.list"
  [[ $(browser_default x-scheme-handler/https) == google-chrome.desktop ]] || fail 'the shipped list does not win over the distro list'
  [[ $(browser_default text/html) == google-chrome.desktop ]] || fail 'text/html'
  [[ $(default_browser_status) == CURRENT* ]] || fail "status: $(default_browser_status)"
  reconcile_default_browser
  [[ ! -e ${XDG_CONFIG_HOME}/mimeapps.list ]] || fail 'wrote a user list when the system default already applied'

  printf '[Default Applications]\nx-scheme-handler/https=firefox.desktop\n' >"${XDG_CONFIG_HOME}/mimeapps.list"
  [[ $(default_browser_status) == DRIFT* ]] || fail "status with a saved Firefox: $(default_browser_status)"
  reconcile_default_browser
  [[ $(browser_default x-scheme-handler/https) == google-chrome.desktop ]] || fail 'saved Firefox default not replaced'
  gio mime x-scheme-handler/https brave-browser.desktop >/dev/null
  reconcile_default_browser
  [[ $(browser_default x-scheme-handler/https) == brave-browser.desktop ]] || fail "replaced the user's own browser"
)

for script in setup-arch-workstation.sh setup-fedora-workstation.sh setup-debian-workstation.sh; do
  test_put_file "${script}"
  printf 'PASS %s put_file convergence and symlink repair\n' "${script}"
  test_put_file_failure "${script}"
  printf 'PASS %s user put_file failure propagation\n' "${script}"
  test_root_put_file_failure "${script}"
  printf 'PASS %s root put_file failure propagation\n' "${script}"
  test_root_put_file_unreadable_dir "${script}"
  printf 'PASS %s root put_file converges under a root-only directory\n' "${script}"
  test_check_file_root_only "${script}"
  printf 'PASS %s --check reads root-only files through cached sudo (NOTE without it)\n' "${script}"
  test_freon_sensors "${script}"
  printf 'PASS %s Freon panel sensors per CPU/GPU platform\n' "${script}"
  test_cpu_platform "${script}"
  printf 'PASS %s CPU platform detection\n' "${script}"
  test_dock_aliases "${script}"
  printf 'PASS %s dock launcher aliases\n' "${script}"
  test_strv_merge "${script}"
  printf 'PASS %s enabled-extensions merge\n' "${script}"
  test_games_folder "${script}"
  printf 'PASS %s GNOME app-grid Games folder\n' "${script}"
  test_rtl_usb_firmware "${script}"
  printf 'PASS %s Realtek USB firmware (RTL8157, RTL8159) install and per-file distro hand-off\n' "${script}"
  test_wazuh_journald "${script}"
  printf 'PASS %s Wazuh journald collection (ClamAV, rasdaemon) and migration\n' "${script}"
  test_default_browser_stub "${script}"
  printf 'PASS %s GNOME default browser (stubbed gio)\n' "${script}"
  if command -v gio >/dev/null 2>&1; then
    test_default_browser_gio "${script}"
    printf 'PASS %s GNOME default browser (gio, shipped gnome-mimeapps.list)\n' "${script}"
  else
    printf 'SKIP %s GNOME default browser against gio (not installed)\n' "${script}"
  fi
done
test_freon_refresh
printf 'PASS Freon boot-time refresh converges on hardware changes\n'
test_rtl_fw_packer
printf 'PASS Realtek USB firmware packer (layout, build, source check, damaged-file rejection)\n'
test_archiso_rtl_usb_firmware
printf 'PASS build_archiso.sh Realtek USB firmware in the image and initramfs\n'
test_pacman_statuses
printf 'PASS pacman missing-package status handling\n'
test_pacman_operational_failure
printf 'PASS pacman operational-error propagation\n'
test_repo_matching
printf 'PASS exact DNF repository matching\n'
test_fedora_flatpak_inventory_failure
printf 'PASS Flatpak inventory failure propagation\n'

# Suites the CI workflow does not list by name yet (this repository's workflow
# can't be edited from every session); they run from here so CI covers them.
bash "${REPO_ROOT}/tests/test-pxe-server.sh"
bash "${REPO_ROOT}/tests/test-mlnx-fw.sh"
