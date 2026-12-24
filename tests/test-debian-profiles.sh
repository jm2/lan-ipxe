#!/usr/bin/env bash
# Mocked, CI-safe checks for setup-debian-workstation.sh profiles, guest
# environments and modes. Every external command the script could mutate
# through is shimmed to log and fail, so a passing run proves --dry-run stayed
# offline and read-only.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${REPO_ROOT}/setup-debian-workstation.sh
TEST_ROOT=$(mktemp -d -p "${TMPDIR:-/var/tmp}" debian-profiles.XXXXXX)
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() { printf 'ASSERT: %s\n' "$*" >&2; exit 1; }

SHIMS=${TEST_ROOT}/bin
CALLS=${TEST_ROOT}/calls
FAKE_HOME=${TEST_ROOT}/home
mkdir -p "${SHIMS}"
for command_name in sudo curl wget apt apt-get apt-cache apt-mark dpkg dpkg-query dpkg-divert \
    debconf-set-selections flatpak git systemctl rustup locale-gen gpg; do
  printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 1\n' "${command_name}" "${CALLS}" \
    >"${SHIMS}/${command_name}"
  chmod +x "${SHIMS}/${command_name}"
done
printf '#!/bin/sh\nprintf "%%s\\n" "${FAKE_ARCH:?}"\n' >"${SHIMS}/uname"
chmod +x "${SHIMS}/uname"

run_script() {
  local arch=$1
  shift
  HOME=${FAKE_HOME} FAKE_ARCH=${arch} PATH="${SHIMS}:${PATH}" \
    bash "${SCRIPT}" "$@"
}

# Print the indented entries of one PLAN section from dry-run output.
plan_section() {
  awk -v header="$1" '
    index($0, "PLAN: ") == 1 { on = (index($0, header) > 0); next }
    on && /^  / { sub(/^  /, ""); print }
  ' <<<"$2"
}

has_line() { grep -Fxq -- "$1" <<<"$2"; }

# load_helpers: everything before the preflight marker, with no arguments.
load_helpers() {
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  # Sourced through /dev/fd, the script would look for its payloads there.
# shellcheck disable=SC2034  # read by the sourced helpers
  FILES=${REPO_ROOT}/files SCRIPT_DIR=${REPO_ROOT}
}

test_argument_parsing() {
  local rc out args
  for args in '--profile' '--profile other' '--check --dry-run' '--dry-run --check' \
      '--bogus' '--wazuh-manager' '--guest' '--guest chromebook'; do
    rc=0
    # shellcheck disable=SC2086
    out=$(run_script x86_64 ${args} 2>&1 >/dev/null) || rc=$?
    [[ ${rc} == 1 ]] || fail "'${args}' exited ${rc}, expected 1"
    [[ ${out} == *Usage:* ]] || fail "'${args}' did not print usage on stderr"
  done
  # The Fedora/Arch games profiles are refused with the reason.
  for args in games big-games games-repo; do
    rc=0
    out=$(run_script x86_64 --dry-run --profile "${args}" 2>&1 >/dev/null) || rc=$?
    [[ ${rc} == 1 && ${out} == *'publishes no apt repository'* ]] \
      || fail "--profile ${args} was not refused (rc ${rc}: ${out})"
  done
  # full is bare metal only.
  for args in crostini android; do
    rc=0
    out=$(run_script x86_64 --dry-run --profile full --guest "${args}" 2>&1 >/dev/null) || rc=$?
    [[ ${rc} == 1 && ${out} == *'--profile full is for bare metal'* ]] \
      || fail "--profile full was not refused in a ${args} guest (rc ${rc})"
  done
  out=$(run_script x86_64 --help) || fail '--help failed'
  [[ ${out} == *'--profile core|full'* && ${out} == *--no-upgrade* \
     && ${out} == *--wazuh-manager* && ${out} == *'--guest auto'* ]] \
    || fail '--help does not document the profile, guest, upgrade and wazuh flags'
  out=$(run_script x86_64 --dry-run --guest none)
  [[ ${out} == 'Profile: core; mode: dry-run'* ]] || fail 'default profile is not core'
  [[ ${out} == *'Environment: metal (--guest)'* ]] || fail '--guest none is not bare metal'
  out=$(run_script x86_64 --dry-run --profile full --no-upgrade --guest none)
  [[ ${out} == 'Profile: full; mode: dry-run'* && ${out} == *'skipped (--no-upgrade)'* ]] \
    || fail 'full/--no-upgrade flags were not honored in any order'
  out=$(run_script x86_64 --dry-run --wazuh-manager wazuh.lan --guest crostini)
  [[ ${out} == *'configured for wazuh.lan and enabled'* ]] \
    || fail '--wazuh-manager did not change the Wazuh plan'
  if run_script x86_64 --dry-run --wazuh-manager 'not a host' >/dev/null 2>&1; then
    fail 'an invalid --wazuh-manager value was accepted'
  fi
  # Apply and check refuse a system that is not Debian 13+ (CI and this
  # repository's own hosts are not Debian), before any sudo or network.
  if [[ $(. /etc/os-release 2>/dev/null; printf '%s' "${ID:-}") != debian ]]; then
    : >"${CALLS}"
    rc=0
    out=$(run_script x86_64 --check 2>&1 >/dev/null) || rc=$?
    [[ ${rc} == 1 && ${out} == *'This script is for Debian'* ]] \
      || fail "--check on a non-Debian host was not refused (rc ${rc}: ${out})"
    [[ ! -s ${CALLS} ]] || fail "the refused run invoked: $(tr '\n' ';' <"${CALLS}")"
  fi
}

test_profile_selection() {
  local arch profile guest out pkgs flatpaks services repos tools files jm2 item
  for arch in x86_64 aarch64; do
    for guest in none crostini android; do
      for profile in core full; do
        [[ ${guest} == none || ${profile} == core ]] || continue
        out=$(run_script "${arch}" --profile "${profile}" --guest "${guest}" --dry-run)
        pkgs=$(plan_section 'apt-get install' "${out}")
        flatpaks=$(plan_section 'flatpaks' "${out}")
        services=$(plan_section 'services:' "${out}")
        repos=$(plan_section 'vendor apt repositories' "${out}")
        tools=$(plan_section 'native vendor tools' "${out}")
        files=$(plan_section 'managed files' "${out}")
        jm2=$(plan_section 'jm2 release packages' "${out}")
        local id="${arch}/${guest}/${profile}"
        [[ -n ${pkgs} && -n ${flatpaks} && -n ${repos} && -n ${tools} && -n ${files} ]] \
          || fail "${id}: dry-run plan sections are empty"

        # Rust comes from rustup only; Lutris and Node.js/npm are retired everywhere.
        for item in rustc cargo rust-clippy rustfmt rust-analyzer lutris nodejs npm; do
          ! has_line "${item}" "${pkgs}" || fail "${id}: requests ${item}"
        done
        has_line rustup "${pkgs}" || fail "${id}: omits the rustup package"
        [[ ${out} == *'purge Lutris'* ]] || fail "${id}: plan does not announce the Lutris purge"
        [[ ${out} == *'Node.js/npm (with unused dependencies)'* ]] \
          || fail "${id}: plan does not announce the Node.js/npm purge"

        # The developer surface, in every environment.
        for item in code crush gh powershell sing-box clang \
            libclang-dev freerdp3-dev libwinpr3-dev libsecret-1-dev ffmpeg libavcodec-dev \
            golang-go flatpak libfuse2t64 build-essential \
            transmission-cli locales; do
          has_line "${item}" "${pkgs}" || fail "${id}: omits core package ${item}"
        done
        for item in vscode charm sing-box github-cli microsoft-prod wazuh; do
          grep -q "^${item} (" <<<"${repos}" || fail "${id}: omits repository ${item}"
        done
        for item in agy claude codex zed uv speedtest tributary balun \
            switchworks crossdock carryout transom; do
          has_line "${item}" "${tools}" || fail "${id}: omits tool ${item}"
        done
        for item in tributary balun switchworks crossdock carryout; do
          grep -q "^${item}-$( [[ ${arch} == x86_64 ]] && echo amd64 || echo arm64)\.deb " <<<"${jm2}" \
            || fail "${id}: omits the ${item} release package"
        done
        grep -q "^transom-linux-${arch}\.flatpak " <<<"${jm2}" \
          || fail "${id}: omits the Transom Flatpak bundle"
        ! has_line transom "${pkgs}" || fail "${id}: installs Transom's .deb (needs newer FreeRDP/FFmpeg)"
        ! grep -Fq wazuh-agent <<<"${pkgs}" \
          || fail "${id}: wazuh-agent must install (and be held) in its own step"
        for item in bashrc vimrc etc/bash.bashrc etc/locale.conf etc/sysctl.d/99-inotify.conf \
            etc/apt/sources.list.d/workstation-vscode.sources; do
          grep -Fq "files/${item} -> " <<<"${files}" || fail "${id}: managed files omit ${item}"
        done
        if [[ ${guest} == android ]]; then
          for item in google-chrome-stable chromium adb fastboot arp-scan ndisc6 qdl \
              fonts-noto-cjk g++-mingw-w64-x86-64 libboost-all-dev libz-mingw-w64-dev \
              maven vlc mpv meld unattended-upgrades; do
            ! has_line "${item}" "${pkgs}" || fail "${id}: android guest installs ${item}"
          done
          ! grep -q '^google-chrome (' <<<"${repos}" || fail "${id}: android guest adds google-chrome repo"
          ! has_line antigravity "${tools}" || fail "${id}: android guest installs Antigravity Desktop"
          ! grep -Fq 'files/etc/default/google-chrome -> ' <<<"${files}" \
            || fail "${id}: android guest manages /etc/default/google-chrome"
          ! grep -Fq '52-workstation-unattended-upgrades' <<<"${files}" \
            || fail "${id}: android guest manages unattended-upgrades"
          grep -Fq 'files/etc/profile.d/90-android-guest-caches.sh -> /etc/profile.d/90-android-guest-caches.sh' <<<"${files}" \
            || fail "${id}: android guest omits local-ext4 cache profile"
          grep -Fq 'files/etc/profile.d/91-android-guest-display.sh -> /etc/profile.d/91-android-guest-display.sh' <<<"${files}" \
            || fail "${id}: android guest omits display profile"
          grep -Fq 'files/etc/systemd/user-environment-generators/90-android-guest-display -> /etc/systemd/user-environment-generators/90-android-guest-display' <<<"${files}" \
            || fail "${id}: android guest omits systemd user display generator"
          [[ ${out} == *'Android linux_vm_manager network guard'* ]] \
            || fail "${id}: android guest omits linux_vm_manager network guard"
          [[ ${out} == *'Weston panel launchers ->'* ]] \
            || fail "${id}: android guest omits Weston panel launchers"
          [[ ${out} == *'unattended-upgrades: skipped in an android guest'* ]] \
            || fail "${id}: android guest does not skip unattended-upgrades"
        else
          for item in chromium google-chrome-stable unattended-upgrades qdl vlc \
              fonts-noto-cjk libboost-all-dev maven; do
            has_line "${item}" "${pkgs}" || fail "${id}: omits non-android package ${item}"
          done
          grep -q '^google-chrome (' <<<"${repos}" || fail "${id}: omits google-chrome repo"
          has_line antigravity "${tools}" || fail "${id}: omits Antigravity Desktop"
          for item in etc/default/google-chrome etc/apt/apt.conf.d/52-workstation-unattended-upgrades; do
            grep -Fq "files/${item} -> " <<<"${files}" || fail "${id}: managed files omit ${item}"
          done
          for item in 90-android-guest-caches.sh 91-android-guest-display.sh 90-android-guest-display; do
            ! grep -Fq "${item}" <<<"${files}" \
              || fail "${id}: non-android environment installs ${item}"
          done
        fi
        if [[ ${arch} == x86_64 ]]; then
          has_line com.google.AndroidStudio "${flatpaks}" || fail "${id}: omits Android Studio"
          has_line platform-tools "${tools}" || fail "${id}: omits official Android platform-tools"
          ! has_line adb "${pkgs}" || fail "${id}: x86_64 installs distro adb package"
          ! has_line fastboot "${pkgs}" || fail "${id}: x86_64 installs distro fastboot package"
          [[ ${out} == *'purge distro Android platform-tools (adb fastboot)'* ]] \
            || fail "${id}: plan does not announce distro adb/fastboot purge"
        else
          ! has_line com.google.AndroidStudio "${flatpaks}" || fail "${id}: Android Studio on arm64"
          ! has_line platform-tools "${tools}" || fail "${id}: arm64 selects x86_64-only platform-tools"
          if [[ ${guest} != android ]]; then
            has_line adb "${pkgs}" || fail "${id}: arm64 non-android omits distro adb"
            has_line fastboot "${pkgs}" || fail "${id}: arm64 non-android omits distro fastboot"
          fi
        fi

        if [[ ${guest} == none ]]; then
          [[ ${out} != *GUEST:* ]] || fail "${id}: bare metal planned as a guest"
          for item in gnome-core gdm3 clamav-daemon firewalld auditd aide rasdaemon \
              android-udev-rules cockpit cockpit-files/trixie-backports gnome-shell-extension-freon \
              gnome-shell-extension-desktop-icons-ng ptyxis lm-sensors network-manager \
              systemd-zram-generator firmware-sof-signed; do
            [[ ${item} == gdm3 ]] && continue
            has_line "${item}" "${pkgs}" || fail "${id}: omits metal package ${item}"
          done
          for item in ssh.service cron.service chrony.service gdm.service rasdaemon.service; do
            has_line "${item}" "${services}" || fail "${id}: does not enable ${item}"
          done
          for item in etc/aide.conf etc/audit/rules.d/50-workstation.rules \
              etc/firewalld/zones/workstation.xml etc/dconf/db/local.d/10-shell-debian \
              etc/apparmor.d/local/usr.sbin.clamd etc/apt/apt.conf.d/53-workstation-auto-reboot \
              etc/systemd/system/clamav-media-scan.service.d/50-debian-workstation.conf; do
            grep -Fq "files/${item} -> " <<<"${files}" || fail "${id}: managed files omit ${item}"
          done
          grep -Fq 'files/etc/aide.conf -> /etc/aide/aide.conf' <<<"${files}" \
            || fail "${id}: AIDE config is not Debian's /etc/aide/aide.conf"
          grep -Fq 'files/etc/dconf/db/local.d/10-shell-debian -> /etc/dconf/db/local.d/10-shell' <<<"${files}" \
            || fail "${id}: the Debian dock keyfile is not installed as 10-shell"
          [[ ${out} == *'debian.sources rendered for trixie'* ]] || fail "${id}: omits debian.sources"
          grep -A1 'workstation-lan source zone' <<<"${out}" \
            | grep -Fq 'ssh cockpit rdp ipp-client mdns iperf3' \
            || fail "${id}: core LAN services are wrong"
          [[ ${out} == *'rebooting when one needs it'* ]] || fail "${id}: metal without automatic reboots"
        else
          [[ ${out} == *'GUEST: the host owns'* ]] || fail "${id}: guest not announced"
          [[ -z ${services} ]] || fail "${id}: a guest enables services: ${services}"
          for item in gnome-core clamav-daemon firewalld auditd aide rasdaemon cockpit \
              network-manager systemd-zram-generator firmware-sof-signed qemu-user-binfmt \
              plexmediaserver steam-installer; do
            ! has_line "${item}" "${pkgs}" || fail "${id}: a guest installs ${item}"
          done
          for item in /etc/firewalld/ /etc/dconf/ /etc/aide/ /etc/audit/ zram-generator \
              53-workstation-auto-reboot clamav; do
            ! grep -Fq -- "${item}" <<<"${files}" || fail "${id}: a guest manages ${item}"
          done
          [[ ${out} == *'debian.sources rendered for trixie'* ]] || fail "${id}: omits debian.sources"
          [[ ${out} == *"ChromeOS's cros.list is never touched"* ]] || fail "${id}: guest omits cros.list safeguard"
          [[ ${out} != *workstation-lan* ]] || fail "${id}: a guest plans firewalld"
          if [[ ${guest} == crostini ]]; then
            [[ ${out} == *'no automatic reboot in a guest'* ]] || fail "${id}: crostini reboots itself"
          else
            [[ ${out} != *'rebooting when one needs it'* ]] || fail "${id}: android reboots itself"
          fi
        fi

        if [[ ${profile} == full ]]; then
          for item in plexmediaserver rhythmbox brasero transmission-daemon; do
            has_line "${item}" "${pkgs}" || fail "${id}: omits full package ${item}"
          done
          grep -q '^plex (' <<<"${repos}" || fail "${id}: omits the Plex repository"
          for item in navidrome owntone; do
            has_line "${item}" "${tools}" || fail "${id}: omits ${item}"
          done
          for item in io.jor.bugdom io.jor.mightymike io.jor.ottomatic; do
            has_line "${item}" "${flatpaks}" || fail "${id}: omits ${item}"
          done
          has_line plexmediaserver.service "${services}" || fail "${id}: does not enable Plex"
          if [[ ${arch} == x86_64 ]]; then
            for item in steam-installer mesa-vulkan-drivers:i386 libvulkan1:i386 wine; do
              has_line "${item}" "${pkgs}" || fail "${id}: omits ${item}"
            done
            [[ ${out} == *'dpkg --add-architecture i386'* ]] || fail "${id}: no i386 architecture"
          else
            ! grep -Eq ':i386$|^steam-installer$' <<<"${pkgs}" || fail "${id}: Steam/i386 on arm64"
            [[ ${out} != *'add-architecture i386'* ]] || fail "${id}: i386 on arm64"
          fi
        else
          for item in plexmediaserver steam-installer rhythmbox; do
            ! has_line "${item}" "${pkgs}" || fail "${id}: core installs ${item}"
          done
          ! grep -q '^plex (' <<<"${repos}" || fail "${id}: core adds the Plex repository"
          ! has_line navidrome "${tools}" || fail "${id}: core installs Navidrome"
        fi
      done
    done
  done
}

# Every managed file has an apply-time put_file; the vendor sources files and
# firewalld services are installed in loops over the same lists.
test_managed_files_are_applied() (
  load_helpers
  local seen='' entry src dst flag profile arch guest
  for arch in x86_64 aarch64; do
    for guest in metal crostini android; do
      for profile in core full; do
        [[ ${guest} == metal || ${profile} == core ]] || continue
# shellcheck disable=SC2034  # consumed by the sourced select_profile
        PROFILE=${profile} ARCH=${arch} ENVIRONMENT=${guest}
# shellcheck disable=SC2034  # consumed by the sourced select_profile
        [[ ${arch} == x86_64 ]] && IS_AMD64=1 || IS_AMD64=0
# shellcheck disable=SC2034  # consumed by the sourced select_profile
        [[ ${guest} == metal ]] && IS_GUEST=0 || IS_GUEST=1
# shellcheck disable=SC2034  # consumed by the sourced select_profile
        [[ ${guest} == android ]] && IS_ANDROID=1 || IS_ANDROID=0
        select_profile
        for entry in "${MANAGED_FILES[@]}"; do
          grep -Fxq -- "${entry}" <<<"${seen}" && continue
          seen+="${entry}"$'\n'
          src=${entry%%|*}
          dst=${entry#*|}
          [[ -f ${REPO_ROOT}/files/${src} ]] || fail "managed file files/${src} does not exist"
          case ${src} in
            etc/apt/sources.list.d/workstation-*.sources|etc/firewalld/services/*.xml) continue ;;
          esac
          flag='-s '
          [[ ${dst} == "${HOME}"/* ]] && flag=''
          dst=${dst/#"${HOME}"/'"${HOME}'}
          [[ ${dst} == '"${HOME}'* ]] && dst+='"'
          awk -v want="put_file ${flag}\"\${FILES}/${src}\" ${dst}" '
            {
              if (sub(/\\$/, "")) { joined = joined $0; next }
              line = joined $0; joined = ""
              sub(/^ +/, "", line)
              gsub(/  +/, " ", line)
              gsub(/"\$\{AIDE_CONF\}"/, "/etc/aide/aide.conf", line)
              if (line == want || line == (want " 0755")) found = 1
            }
            END { exit !found }
          ' "${SCRIPT}" || fail "managed file ${src} has no matching apply-time put_file"
        done
      done
    done
  done
  grep -Fq 'put_file -s "${FILES}/etc/apt/sources.list.d/workstation-${repo}.sources" \' "${SCRIPT}" \
    && grep -Fq 'for repo in "${SELECTED_REPOS[@]}"; do' "${SCRIPT}" \
    || fail 'the vendor sources files are not installed per selected repository'
  grep -Fq 'put_file -s "${FILES}/etc/firewalld/services/${service}.xml" "/etc/firewalld/services/${service}.xml"' "${SCRIPT}" \
    && grep -Fq 'for service in "${FIREWALLD_SERVICE_FILES[@]}"; do' "${SCRIPT}" \
    || fail 'the firewalld service files are not installed in a loop'
)

test_dry_run_is_offline() {
  : >"${CALLS}"
  run_script aarch64 --profile full --guest none --dry-run >/dev/null
  run_script x86_64 --profile full --guest none --dry-run --no-upgrade >/dev/null
  run_script x86_64 --guest crostini --dry-run >/dev/null
  run_script aarch64 --guest android --dry-run >/dev/null
  run_script x86_64 --dry-run >/dev/null
  [[ ! -s ${CALLS} ]] || fail "dry-run invoked external commands: $(tr '\n' ';' <"${CALLS}")"
  [[ ! -e ${FAKE_HOME} ]] || fail 'dry-run wrote under HOME'
}

# The guest markers: ChromeOS (penguin or Baguette) and the Android Terminal
# (AVF, also Googlebook OS), against fake roots.
test_environment_detection() (
  load_helpers
  local root=${TEST_ROOT}/env
  mk() { rm -rf -- "${root}"; mkdir -p "${root}/etc/apt/sources.list.d" "${root}/var/lib/dpkg/info" "${root}/etc/systemd/system"; }
  mk; [[ $(detect_environment "${root}") == metal ]] || fail 'an empty root is not metal'
  mk; mkdir -p "${root}/opt/google/cros-containers"
  [[ $(detect_environment "${root}") == crostini ]] || fail 'cros-containers is not crostini'
  mk; : >"${root}/etc/apt/sources.list.d/cros.list"
  [[ $(detect_environment "${root}") == crostini ]] || fail 'cros.list is not crostini'
  mk; : >"${root}/var/lib/dpkg/info/cros-garcon.list"
  [[ $(detect_environment "${root}") == crostini ]] || fail 'cros-garcon is not crostini'
  mk; printf 'root:x:0:0::/root:/bin/bash\ndroid:x:1000:1000::/home/droid:/bin/bash\n' >"${root}/etc/passwd"
  [[ $(detect_environment "${root}") == metal ]] || fail 'a droid user alone is a guest'
  : >"${root}/var/lib/dpkg/info/forwarder-guest.list"
  [[ $(detect_environment "${root}") == android ]] || fail 'droid + forwarder-guest is not android'
  rm -f "${root}/var/lib/dpkg/info/forwarder-guest.list"
  : >"${root}/var/lib/dpkg/info/storage-balloon-agent:arm64.list"
  [[ $(detect_environment "${root}") == android ]] || fail 'an arch-qualified AVF package is not android'
  rm -f "${root}"/var/lib/dpkg/info/*
  : >"${root}/etc/systemd/system/ttyd.service"
  [[ $(detect_environment "${root}") == metal ]] || fail 'ttyd alone is android'
  : >"${root}/etc/systemd/system/virtiofs.service"
  [[ $(detect_environment "${root}") == android ]] || fail 'droid + ttyd + virtiofs is not android'
  rm -f "${root}/etc/systemd/system/ttyd.service" "${root}/etc/systemd/system/virtiofs.service"
  # Googlebook / newer Android Terminal VM markers.
  : >"${root}/etc/systemd/system/linux_vm_manager.service"
  [[ $(detect_environment "${root}") == android ]] || fail 'droid + linux_vm_manager.service is not android'
  rm -f "${root}/etc/systemd/system/linux_vm_manager.service"
  : >"${root}/etc/systemd/system/ttyd_uds.service"
  [[ $(detect_environment "${root}") == metal ]] || fail 'ttyd_uds alone is android'
  : >"${root}/etc/systemd/system/ttyd_vsock_bridge.service"
  [[ $(detect_environment "${root}") == android ]] || fail 'droid + ttyd_uds + ttyd_vsock_bridge is not android'
  rm -f "${root}/etc/systemd/system/ttyd_vsock_bridge.service"
  : >"${root}/etc/systemd/system/mnt-shared.automount"
  [[ $(detect_environment "${root}") == android ]] || fail 'droid + ttyd_uds + mnt-shared.automount is not android'
  rm -f "${root}/etc/systemd/system/ttyd_uds.service" "${root}/etc/systemd/system/mnt-shared.automount"
  printf '[Mount]\nWhat=other\nType=virtiofs\n' >"${root}/etc/systemd/system/mnt-shared.mount"
  [[ $(detect_environment "${root}") == metal ]] || fail 'non-android virtiofs mount is android'
  printf '[Mount]\nWhat=android\nType=virtiofs\n' >"${root}/etc/systemd/system/mnt-shared.mount"
  [[ $(detect_environment "${root}") == android ]] || fail 'droid + android virtiofs mnt-shared.mount is not android'
  # The --guest override wins over detection.
# shellcheck disable=SC2034  # read by the sourced resolve_environment
  GUEST=none
  resolve_environment
  [[ ${ENVIRONMENT} == metal && ${IS_GUEST} == 0 && ${IS_ANDROID} == 0 ]] || fail '--guest none is not metal'
# shellcheck disable=SC2034  # read by the sourced resolve_environment
  GUEST=crostini
  resolve_environment
  [[ ${ENVIRONMENT} == crostini && ${IS_GUEST} == 1 && ${IS_ANDROID} == 0 ]] || fail '--guest crostini flags wrong'
# shellcheck disable=SC2034  # read by the sourced resolve_environment
  GUEST=android
  resolve_environment
  [[ ${ENVIRONMENT} == android && ${IS_GUEST} == 1 && ${IS_ANDROID} == 1 ]] || fail '--guest android is not an android guest'
)

# Debian 13+ only: bookworm (Debian 12, which older ChromeOS containers and
# Android Terminal images run), testing/unstable and other distributions are
# refused with the reason.
test_release_gate() (
  load_helpers
  local f=${TEST_ROOT}/os-release
  printf 'PRETTY_NAME="Debian GNU/Linux 13 (trixie)"\nID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' >"${f}"
  read_os_release "${f}"
  [[ ${OS_ID} == debian && ${OS_VERSION_ID} == 13 && ${OS_CODENAME} == trixie ]] || fail 'os-release parse'
  [[ -z $(debian_release_problem) ]] || fail "trixie refused: $(debian_release_problem)"
  printf "ID='debian'\nVERSION_ID='14'\nVERSION_CODENAME=forky\n" >"${f}"
  read_os_release "${f}"
  [[ -z $(debian_release_problem) ]] || fail 'Debian 14 refused'
  printf 'ID=debian\nVERSION_ID="12"\nVERSION_CODENAME=bookworm\n' >"${f}"
  read_os_release "${f}"
  [[ $(debian_release_problem) == *'Debian 12 (bookworm) is too old'*'ChromeOS 147'* ]] \
    || fail "bookworm message: $(debian_release_problem)"
  printf 'ID=debian\nVERSION_CODENAME=forky\n' >"${f}"
  read_os_release "${f}"
  [[ $(debian_release_problem) == *'testing or unstable'* ]] || fail 'testing accepted'
  printf 'ID=ubuntu\nVERSION_ID="24.04"\nID_LIKE=debian\n' >"${f}"
  read_os_release "${f}"
  [[ $(debian_release_problem) == *'This script is for Debian'*ubuntu* ]] || fail 'Ubuntu accepted'
  # The file is parsed, never sourced.
  printf 'ID=debian\nVERSION_ID=13\n$(touch %s)\n' "${TEST_ROOT}/sourced" >"${f}"
  read_os_release "${f}"
  [[ ! -e ${TEST_ROOT}/sourced ]] || fail 'os-release was executed'
)

# A fake dpkg database for the apt helpers: one "<package> <status-want>"
# line per installed package.
fake_dpkg() {
  DPKG_DB=$1
  dpkg-query() {
    local format='' pkg
    while (( $# )); do
      case $1 in
        -W) ;;
        -f=*) format=${1#-f=} ;;
        -f) format=$2; shift ;;
        --) ;;
        *) pkg=$1 ;;
      esac
      shift
    done
    grep -q "^${pkg} " "${DPKG_DB}" || return 1
    case ${format} in
      *Status-Abbrev*)
        awk -v p="${pkg}" '$1 == p { print ($2 == "hold" ? "hi " : "ii ") }' "${DPKG_DB}" ;;
      *Status-Want*) awk -v p="${pkg}" '$1 == p { printf "%s", $2 }' "${DPKG_DB}" ;;
      *Version*) printf '1.0-1' ;;
    esac
  }
}

# Lutris is retired: an installed package is purged once (only the package;
# nothing in the home directory) and reported as drift by --check.
test_lutris_retirement() (
  load_helpers
  local db=${TEST_ROOT}/dpkg-lutris log=${TEST_ROOT}/lutris-calls
  printf 'lutris install\n' >"${db}"
  : >"${log}"
  fake_dpkg "${db}"
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ " $* " == *' purge lutris '* ]] && : >"${db}"
    return 0
  }
  purge_lutris_debian >/dev/null
  grep -Eq '^env DEBIAN_FRONTEND=noninteractive .*apt-get -y .*--force-confold purge lutris$' "${log}" \
    || fail "unexpected Lutris purge: $(cat "${log}")"
  : >"${log}"
  purge_lutris_debian >/dev/null
  [[ ! -s ${log} ]] || fail 'Lutris purge ran again with Lutris absent'
  printf 'lutris install\n' >"${db}"
  sudo() { :; }
  if (purge_lutris_debian) >/dev/null 2>&1; then
    fail 'a purge that left Lutris installed did not fail'
  fi
  grep -Fq 'package lutris: installed (Lutris is retired)' <<<"$(declare -f check_state)" \
    || fail '--check does not report an installed Lutris'
)

# Node.js and npm are retired: installed packages are purged with --auto-remove
# once (removing pulled-in dependencies too) and reported as drift by --check.
test_nodejs_retirement() (
  load_helpers
  local db=${TEST_ROOT}/dpkg-nodejs log=${TEST_ROOT}/nodejs-calls
  printf 'npm install\nnodejs install\n' >"${db}"
  : >"${log}"
  fake_dpkg "${db}"
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ " $* " == *' purge --auto-remove npm nodejs '* ]] && : >"${db}"
    return 0
  }
  purge_nodejs_debian >/dev/null
  grep -Eq '^env DEBIAN_FRONTEND=noninteractive .*apt-get -y .*--force-confold purge --auto-remove npm nodejs$' "${log}" \
    || fail "unexpected Node.js/npm purge: $(cat "${log}")"
  : >"${log}"
  purge_nodejs_debian >/dev/null
  [[ ! -s ${log} ]] || fail 'Node.js/npm purge ran again with Node.js/npm absent'
  printf 'nodejs install\n' >"${db}"
  sudo() { :; }
  if (purge_nodejs_debian) >/dev/null 2>&1; then
    fail 'a purge that left nodejs installed did not fail'
  fi
  grep -Fq "package \${pkg}: installed (Node.js/npm is retired)" <<<"$(declare -f check_state)" \
    || fail '--check does not report installed Node.js/npm packages'
)

# Debian's rustup Conflicts with the distro toolchain: one transaction swaps
# whichever toolchain packages are installed for rustup, and only once.
test_distro_rust_replacement() (
  load_helpers
  local db=${TEST_ROOT}/dpkg-rust log=${TEST_ROOT}/rust-calls
  printf 'rustc install\ncargo install\nrust-src install\n' >"${db}"
  : >"${log}"
  fake_dpkg "${db}"
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    printf 'rustup install\n' >"${db}"
  }
  replace_distro_rust >/dev/null
  grep -Eq 'apt-get -y .* install --purge rustup rustc- cargo- rust-src-$' "${log}" \
    || fail "unexpected Rust transaction: $(cat "${log}")"
  : >"${log}"
  replace_distro_rust >/dev/null
  [[ ! -s ${log} ]] || fail 'the Rust swap ran again with no distro Rust installed'
)

# Vendor sources: other files naming a managed repository are found (one-line
# and deb822, any trailing slash or option block), removed when that is all
# they configure, and refused when mixed; ChromeOS's cros.list, disabled
# stanzas and this script's own files are left alone.
test_apt_sources() (
  load_helpers
  local root=${TEST_ROOT}/apt d out
  d=${root}/etc/apt/sources.list.d
  mkdir -p "${d}"
  printf '# comment\ndeb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main\n' \
    >"${d}/google-chrome.list"
  printf 'Types: deb\nURIs: https://packages.microsoft.com/repos/code/\nSuites: stable\nComponents: main\nSigned-By: /usr/share/keyrings/microsoft.gpg\n' \
    >"${d}/vscode.sources"
  printf 'deb https://repo.charm.sh/apt/ * *\ndeb https://download.docker.com/linux/debian trixie stable\n' \
    >"${d}/mixed.list"
  printf 'Types: deb\nURIs: https://deb.sagernet.org/\nSuites: *\nComponents: *\nEnabled: no\n' \
    >"${d}/disabled.sources"
  printf 'deb https://storage.googleapis.com/cros-packages/147 trixie main\ndeb https://packages.wazuh.com/4.x/apt/ stable main\n' \
    >"${d}/cros.list"
  cp -- "${REPO_ROOT}/files/etc/apt/sources.list.d/workstation-vscode.sources" "${d}/"
  printf 'deb http://deb.debian.org/debian trixie main\ndeb https://cli.github.com/packages stable main\n' \
    >"${root}/etc/apt/sources.list"
  [[ $(apt_source_uris "${d}/google-chrome.list") == 'https://dl.google.com/linux/chrome/deb/' ]] \
    || fail "one-line URI: $(apt_source_uris "${d}/google-chrome.list")"
  [[ -z $(apt_source_uris "${d}/disabled.sources") ]] || fail 'a disabled stanza is active'
  out=$(apt_source_duplicates "${root}" | LC_ALL=C sort)
  [[ ${out} == "$(printf 'mixed %s\nmixed %s\nremove %s\nremove %s' \
      "${root}/etc/apt/sources.list" "${d}/mixed.list" "${d}/google-chrome.list" "${d}/vscode.sources" | LC_ALL=C sort)" ]] \
    || fail "duplicates: ${out}"
  # Every shipped sources file matches its APT_REPOS entry and the pattern.
  for entry in "${APT_REPOS[@]}"; do
    local name=${entry%%|*} file
    file=${REPO_ROOT}/files/etc/apt/sources.list.d/workstation-${name}.sources
    [[ -f ${file} ]] || fail "no sources file for ${name}"
    grep -Fxq "Signed-By: ${APT_KEYRING_DIR}/$(apt_repo_field "${name}" 2)" "${file}" \
      || fail "${file##*/}: Signed-By is not $(apt_repo_field "${name}" 2)"
    [[ $(apt_source_uris "${file}") =~ ${MANAGED_APT_URI_RE} ]] \
      || fail "${file##*/}: URI is not covered by MANAGED_APT_URI_RE"
    grep -Fxq 'Architectures: amd64 arm64' "${file}" \
      || fail "${file##*/}: must name amd64 arm64 (no i386 index once Steam adds i386)"
  done
  # Shared Debian sources (bare metal, VMs, and guests).
  out=$(render_debian_sources trixie)
  grep -Fxq 'URIs: https://plug-mirror.rcac.purdue.edu/debian/' <<<"${out}" || fail 'debian.sources PLUG URI'
  grep -Fxq 'Suites: trixie trixie-updates trixie-backports' <<<"${out}" || fail 'debian.sources suites'
  grep -Fxq 'Suites: trixie-security' <<<"${out}" || fail 'debian.sources security suite'
  grep -Fxq 'Components: main contrib non-free non-free-firmware' <<<"${out}" || fail 'debian.sources components'
  cat >"${root}/sources.list" <<'LIST'
#deb cdrom:[Debian GNU/Linux 13.2.0 _Trixie_ - Official amd64 NETINST]/ trixie main
deb cdrom:[Debian GNU/Linux 13.2.0 _Trixie_ - Official amd64 NETINST]/ trixie main
deb http://deb.debian.org/debian/ trixie main non-free-firmware
deb-src http://deb.debian.org/debian/ trixie main
deb [arch=amd64] http://security.debian.org/debian-security trixie-security main
deb mirror+file:///etc/apt/mirrors/debian.list trixie main
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] mirror+file:///etc/apt/mirrors/debian-security.list trixie-security main
deb https://storage.googleapis.com/cros-packages/147 trixie main
deb https://download.docker.com/linux/debian trixie stable
LIST
  debian_list_active "${root}/sources.list" || fail 'active Debian entries not found'
  render_debian_list "${root}/sources.list" >"${root}/sources.list.new"
  ! debian_list_active "${root}/sources.list.new" || fail 'Debian entries left active'
  [[ $(grep -c '^# disabled by setup-debian-workstation.sh' "${root}/sources.list.new") == 6 ]] \
    || fail "wrong entries disabled: $(cat "${root}/sources.list.new")"
  grep -Fxq 'deb https://storage.googleapis.com/cros-packages/147 trixie main' "${root}/sources.list.new" \
    || fail 'ChromeOS cros-packages entry was disabled'
  grep -Fxq 'deb https://download.docker.com/linux/debian trixie stable' "${root}/sources.list.new" \
    || fail 'a third-party entry was disabled'
)

# Repository keys: a key file must hold exactly the pinned primary keys.
test_apt_key_pins() (
  load_helpers
  command -v gpg >/dev/null || { printf 'SKIP apt key pins (gpg not installed)\n'; exit 0; }
  local home=${TEST_ROOT}/gnupg a b
  install -d -m 0700 "${home}"
  for name in a b; do
    GNUPGHOME=${home} gpg --batch --quiet --passphrase '' --pinentry-mode loopback \
      --quick-gen-key "test-${name}@example.invalid" ed25519 sign never 2>/dev/null
  done
  a=$(GNUPGHOME=${home} gpg --batch --with-colons --list-keys test-a@example.invalid 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
  b=$(GNUPGHOME=${home} gpg --batch --with-colons --list-keys test-b@example.invalid 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
  GNUPGHOME=${home} gpg --batch --armor --export test-a@example.invalid >"${TEST_ROOT}/a.asc"
  GNUPGHOME=${home} gpg --batch --export test-a@example.invalid test-b@example.invalid >"${TEST_ROOT}/ab.gpg"
  apt_key_matches "${TEST_ROOT}/a.asc" "${a}" || fail 'the pinned key was rejected'
  ! apt_key_matches "${TEST_ROOT}/a.asc" "${b}" || fail 'another key was accepted'
  ! apt_key_matches "${TEST_ROOT}/ab.gpg" "${a}" || fail 'an extra primary key was accepted'
  apt_key_matches "${TEST_ROOT}/ab.gpg" "${b} ${a}" || fail 'two pinned keys (any order) were rejected'
  ! apt_key_matches "${TEST_ROOT}/missing.asc" "${a}" || fail 'a missing key file was accepted'
)

# install_release_deb: the release digest gates the install; a current or
# newer install, or --no-upgrade with one installed, downloads nothing.
test_install_release_deb() (
  load_helpers
  local db=${TEST_ROOT}/dpkg-jm2 log=${TEST_ROOT}/jm2-calls payload=${TEST_ROOT}/payload.deb
  printf 'not really a deb\n' >"${payload}"
  : >"${db}"
  : >"${log}"
  fake_dpkg "${db}"
# shellcheck disable=SC2034  # read by the sourced install_release_deb
  WORK_DIR=${TEST_ROOT}/work DEB_ARCH=arm64 NO_UPGRADE=0
  mkdir -p "${WORK_DIR}"
  resolve_github_release_asset() {
    printf 'resolve %s %s\n' "$1" "$3" >>"${log}"
# shellcheck disable=SC2034  # read by the sourced install_release_deb
    RESOLVED_VERSION=0.7.6 RESOLVED_URL=https://github.com/$1/releases/download/v0.7.6/$3
# shellcheck disable=SC2034  # read by the sourced install_release_deb
    RESOLVED_SHA256=${EXPECTED_SHA}
  }
  curl() {
    local out=''
    printf 'curl %s\n' "${*: -1}" >>"${log}"
    while (( $# )); do [[ $1 == -o ]] && out=$2; shift; done
    cp -- "${payload}" "${out}"
  }
  sudo() { printf 'sudo %s\n' "$*" >>"${log}"; printf 'tributary install\n' >"${db}"; }
  EXPECTED_SHA=0000000000000000000000000000000000000000000000000000000000000000
  if (install_release_deb jm2/tributary tributary) >/dev/null 2>&1; then
    fail 'a checksum mismatch was installed'
  fi
  ! grep -q '^sudo ' "${log}" || fail 'apt ran after a checksum mismatch'
  grep -Fxq 'resolve jm2/tributary tributary-arm64.deb' "${log}" || fail "asset name: $(cat "${log}")"
  : >"${log}"
  EXPECTED_SHA=$(sha256sum -- "${payload}" | cut -d' ' -f1)
  install_release_deb jm2/tributary tributary >/dev/null
  grep -Eq '^sudo env .*apt-get .*-o APT::Sandbox::User=root install .*/tributary-arm64\.deb$' "${log}" \
    || fail "verified package not installed through apt: $(cat "${log}")"
  # Installed at 1.0 (newer than 0.7.6): nothing downloaded.
  : >"${log}"
  install_release_deb jm2/tributary tributary >/dev/null
  ! grep -q '^curl ' "${log}" || fail 'a newer installed version was replaced'
  : >"${log}"
# shellcheck disable=SC2034  # read by the sourced install_release_deb
  NO_UPGRADE=1
  install_release_deb jm2/tributary tributary >/dev/null
  [[ ! -s ${log} ]] || fail "--no-upgrade resolved or downloaded: $(cat "${log}")"
)

# Debian ships firmware uncompressed: a dpkg-owned plain file is the
# distro's, never removed or replaced, and current for --check.
test_rtl_firmware_dpkg_owned() (
  load_helpers
  local root=${TEST_ROOT}/rtl-debian log=${TEST_ROOT}/rtl-calls entry
  mkdir -p "${root}/fw"
# shellcheck disable=SC2034  # read by the sourced firmware helpers
  RTL_USB_FW_DIR=${root}/fw
  : >"${log}"
  sudo() { printf '%s\n' "$*" >>"${log}"; "$@"; }
# shellcheck disable=SC2034  # read by the sourced apply_rtl_usb_firmware
  put_file() { printf 'put_file %s\n' "$*" >>"${log}"; PUT_FILE_CHANGED=1; }
  note() { :; }
  for entry in "${RTL_USB_FW[@]}"; do
    cp -- "${FILES}/usr/lib/firmware/rtl_nic/${entry%%|*}" "${root}/fw/"
  done
  dpkg-query() { [[ $1 == -S ]]; }
  apply_rtl_usb_firmware
  (( RTL_USB_FW_CHANGED == 0 )) && [[ ! -s ${log} ]] || fail "a packaged copy was touched: $(cat "${log}")"
  for entry in "${RTL_USB_FW[@]}"; do
    [[ -f ${root}/fw/${entry%%|*} ]] || fail "${entry%%|*}: a packaged copy was removed"
    rtl_usb_fw_current "${entry%%|*}" "${entry#*|}" || fail "${entry%%|*}: a packaged copy is drift"
  done
  # Not owned by a package: ours, kept current by put_file.
  dpkg-query() { return 1; }
  rtl_usb_fw_current rtl8157-1.fw "${RTL_USB_FW[0]#*|}" || fail 'our own copy is drift'
)

# check_state in a guest reports only what a guest manages.
test_check_guest_scope() (
  load_helpers
  # shellcheck source=files/usr/local/libexec/freon-sensors
  source "${REPO_ROOT}/files/usr/local/libexec/freon-sensors"
  local out
  for command_name in sudo systemctl flatpak dpkg dpkg-query dpkg-divert gio gsettings sensors locale getent; do
    eval "${command_name}() { return 1; }"
  done
  # Isolate from any real /etc leftovers and live host routes.
  check_guest_repair_state() { :; }
  android_linux_vm_manager_present() { return 0; }
  android_vm_static_network() { return 0; }
  unset XDG_CONFIG_HOME
# shellcheck disable=SC2034  # read by the sourced check_state
  HOME=${TEST_ROOT}/check-home ENVIRONMENT=crostini IS_GUEST=1 IS_ANDROID=0 IS_AMD64=1 PROFILE=core
  select_profile
  out=$(check_state) && fail 'a bare system reported converged'
  for item in clamav firewalld workstation-lan audit AIDE gdm.service dconf 'Realtek USB' weston.ini \
      90-android-guest-caches.sh 91-android-guest-display.sh 90-android-guest-display \
      05-unmanaged-en.network 99-disable-network-config.cfg 99-no-watchdog.conf 99-fallback-dns.conf; do
    ! grep -Fq -- "${item}" <<<"${out}" || fail "a crostini check reports ${item}"
  done
  for item in 'file /etc/apt/sources.list.d/debian.sources' 'package google-chrome-stable' 'tool antigravity' 'tool zed' 'key /etc/apt/keyrings/microsoft.asc' \
      'unit apt-daily-upgrade.timer' 'package wazuh-agent' 'diversion /etc/bash.bashrc'; do
    grep -Fq -- "${item}" <<<"${out}" || fail "a crostini check omits ${item}"
  done
# shellcheck disable=SC2034  # read by the sourced check_state
  ENVIRONMENT=android IS_GUEST=1 IS_ANDROID=1 IS_AMD64=1
  select_profile
  out=$(check_state) && fail 'a bare android guest reported converged'
  for item in clamav firewalld workstation-lan audit AIDE gdm.service dconf 'Realtek USB' \
      'package google-chrome-stable' 'package chromium' 'tool antigravity' 'unit apt-daily-upgrade.timer' \
      '52-workstation-unattended-upgrades' '/etc/default/google-chrome'; do
    ! grep -Fq -- "${item}" <<<"${out}" || fail "an android check reports ${item}"
  done
  for item in 'file /etc/apt/sources.list.d/debian.sources' 'tool agy' 'tool zed' 'tool platform-tools' \
      'key /etc/apt/keyrings/microsoft.asc' \
      'file /etc/profile.d/90-android-guest-caches.sh' \
      'file /etc/profile.d/91-android-guest-display.sh' \
      'file /etc/systemd/user-environment-generators/90-android-guest-display' \
      'file /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg' \
      'file /etc/systemd/network/05-unmanaged-en.network' \
      'file /etc/systemd/system/systemd-networkd.service.d/99-no-watchdog.conf' \
      'file /etc/systemd/system/systemd-resolved.service.d/99-no-watchdog.conf' \
      'file /etc/systemd/resolved.conf.d/99-fallback-dns.conf' \
      "file ${HOME}/.config/weston.ini (managed launcher block)" \
      'package wazuh-agent' 'diversion /etc/bash.bashrc'; do
    grep -Fq -- "${item}" <<<"${out}" || fail "an android check omits ${item}"
  done
  # DHCP-based linux_vm_manager Android guests keep netplan/DHCP and check only
  # the watchdog and FallbackDNS drop-ins.
  android_vm_static_network() { return 1; }
  out=$(check_state) && fail 'a bare DHCP android guest reported converged'
  for item in '05-unmanaged-en.network' '99-disable-network-config.cfg'; do
    ! grep -Fq -- "${item}" <<<"${out}" || fail "a DHCP android check reports ${item}"
  done
  for item in 'file /etc/systemd/system/systemd-networkd.service.d/99-no-watchdog.conf' \
      'file /etc/systemd/system/systemd-resolved.service.d/99-no-watchdog.conf' \
      'file /etc/systemd/resolved.conf.d/99-fallback-dns.conf'; do
    grep -Fq -- "${item}" <<<"${out}" || fail "a DHCP android check omits ${item}"
  done
# shellcheck disable=SC2034  # read by the sourced check_state
  ENVIRONMENT=metal IS_GUEST=0 IS_ANDROID=0
  select_profile
  out=$(check_state) && fail 'a bare system reported converged'
  for item in 'file /etc/clamav/clamd.conf' 'workstation-lan.xml' 'unit gdm.service' \
      'file /etc/apt/sources.list.d/debian.sources' 'Realtek USB firmware' 'file /etc/aide/aide.conf'; do
    grep -Fq -- "${item}" <<<"${out}" || fail "a metal check omits ${item}"
  done
)

# Android/Googlebook Weston panel launchers: rendered from present binaries +
# PNG icons, merged into a fenced block preserving Googlebook's stock
# [libinput]/[core]/[shell] sections, and idempotent on re-run.
test_weston_ini() (
  load_helpers
  local root=${TEST_ROOT}/weston home=${TEST_ROOT}/weston-home out
  mkdir -p "${root}/usr/bin" "${root}/usr/share/weston" "${root}/usr/share/pixmaps" \
    "${home}/.config" "${home}/.local/bin" "${home}/.local/zed.app/share/icons/hicolor/512x512/apps"
  printf '#!/bin/sh\n' >"${root}/usr/bin/weston-terminal"
  printf '#!/bin/sh\n' >"${root}/usr/bin/code"
  printf '#!/bin/sh\n' >"${home}/.local/bin/zed"
  chmod +x "${root}/usr/bin/weston-terminal" "${root}/usr/bin/code" "${home}/.local/bin/zed"
  : >"${root}/usr/share/weston/terminal.png"
  : >"${root}/usr/share/pixmaps/vscode.png"
  : >"${home}/.local/zed.app/share/icons/hicolor/512x512/apps/zed.png"
  HOME=${home}
  unset XDG_CONFIG_HOME XDG_DATA_HOME
  cat >"${home}/.config/weston.ini" <<'STOCK'
[libinput]
enable-tap=true
accel-speed=0.5

[core]
idle-time=0

[shell]
locking=false
STOCK
  out=$(render_weston_ini_merged "${home}/.config/weston.ini" "${root}")
  grep -Fxq 'enable-tap=true' <<<"${out}" || fail 'weston.ini dropped stock [libinput]'
  grep -Fxq 'locking=false' <<<"${out}" || fail 'weston.ini dropped stock [shell]'
  grep -Fxq "${WESTON_INI_BEGIN}" <<<"${out}" || fail 'weston.ini missing begin fence'
  grep -Fxq "${WESTON_INI_END}" <<<"${out}" || fail 'weston.ini missing end fence'
  grep -Fxq 'path=/usr/bin/weston-terminal' <<<"${out}" || fail 'weston.ini missing weston-terminal'
  grep -Fxq 'path=/usr/bin/code' <<<"${out}" || fail 'weston.ini missing VS Code'
  grep -Fxq "path=${home}/.local/bin/zed" <<<"${out}" || fail 'weston.ini missing Zed'
  grep -Fxq 'icon=/usr/share/pixmaps/vscode.png' <<<"${out}" || fail 'weston.ini fallback icon for VS Code missing'
  ! grep -Fq '/usr/bin/balun' <<<"${out}" || fail 'weston.ini included absent balun'
  # Once a 24x24 scaled icon exists, render_weston_ini_merged prefers it.
  mkdir -p "${home}/.local/share/lan-ipxe/weston-icons"
  : >"${home}/.local/share/lan-ipxe/weston-icons/vscode.png"
  out=$(render_weston_ini_merged "${home}/.config/weston.ini" "${root}")
  grep -Fxq "icon=${home}/.local/share/lan-ipxe/weston-icons/vscode.png" <<<"${out}" \
    || fail 'weston.ini did not prefer scaled 24x24 VS Code icon'
  # Re-merging an already-merged file is byte-for-byte idempotent.
  printf '%s\n' "${out}" >"${home}/.config/weston.ini"
  [[ $(render_weston_ini_merged "${home}/.config/weston.ini" "${root}") == "${out}" ]] \
    || fail 'weston.ini fenced block merge is not idempotent'
  # Live apply + status check (stub systemctl so test never restarts live weston).
  systemctl() { return 1; }
# shellcheck disable=SC2034  # read by apply_weston_ini
  WORK_DIR=${TEST_ROOT}/weston-work
  mkdir -p "${WORK_DIR}"
  rm -f "${home}/.config/weston.ini"
  [[ $(weston_ini_status) == DRIFT* ]] || fail "missing weston.ini not DRIFT: $(weston_ini_status)"
  apply_weston_ini >/dev/null
  [[ $(weston_ini_status) == CURRENT* ]] || fail "applied weston.ini not CURRENT: $(weston_ini_status)"
  # A symlinked weston.ini is left untouched.
  ln -sfn "${TEST_ROOT}/custom-weston.ini" "${home}/.config/weston.ini"
  [[ $(weston_ini_status) == NOTE*symlink* ]] || fail "symlinked weston.ini not NOTE: $(weston_ini_status)"
)

# Guest repair: detects leftovers from a prior mis-detected bare-metal run
# (metal debian.sources, clamav/aide/zram/rtl firmware, graphical.target,
# pipewire-pulse displacing stock pulseaudio, and retired android-guest extras)
# without touching ssh.service or stock VM packages.
test_guest_metal_repair() (
  load_helpers
  local root=${TEST_ROOT}/repair out item
  mkdir -p "${root}/etc/apt/sources.list.d" "${root}/etc/apt/apt.conf.d" \
    "${root}/etc/systemd/system/clamav-clamonacc.service.d" \
    "${root}/etc/systemd/user/default.target.wants" \
    "${root}/etc/clamav" "${root}/usr/lib/firmware/rtl_nic" \
    "${root}/opt/Antigravity"
  # Clean root: no markers.
  [[ -z $(guest_metal_markers "${root}") ]] || fail 'clean guest root reported metal markers'
  # Populate representative metal leftovers (including legacy bare-metal debian.sources).
  printf '# Installed by setup-debian-workstation.sh (bare metal and ordinary VMs; a\n' \
    >"${root}/etc/apt/sources.list.d/debian.sources"
  : >"${root}/etc/apt/apt.conf.d/53-workstation-auto-reboot"
  : >"${root}/etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf"
  cp -- "${FILES}/etc/systemd/zram-generator.conf" "${root}/etc/systemd/zram-generator.conf"
  printf '# Generated at apply time by setup-debian-workstation.sh:\n' >"${root}/etc/clamav/clamd.conf"
  cp -- "${FILES}/usr/lib/firmware/rtl_nic/rtl8157-1.fw" "${root}/usr/lib/firmware/rtl_nic/rtl8157-1.fw"
  out=$(guest_metal_markers "${root}")
  for item in "${root}/etc/apt/sources.list.d/debian.sources" \
      "${root}/etc/apt/apt.conf.d/53-workstation-auto-reboot" \
      "${root}/etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf" \
      "${root}/etc/systemd/zram-generator.conf" \
      "${root}/etc/clamav/clamd.conf" \
      "${root}/usr/lib/firmware/rtl_nic/rtl8157-1.fw"; do
    grep -Fxq -- "${item}" <<<"${out}" || fail "guest_metal_markers missed ${item}"
  done
  # Shared PLUG debian.sources is used on guests too and is not a metal marker.
  render_debian_sources trixie >"${root}/etc/apt/sources.list.d/debian.sources"
  grep -Fxq 'URIs: https://plug-mirror.rcac.purdue.edu/debian/' "${root}/etc/apt/sources.list.d/debian.sources" \
    || fail 'shared debian.sources URI wrong'
  ! grep -Fq 'debian.sources' <<<"$(guest_metal_markers "${root}")" \
    || fail 'shared PLUG debian.sources flagged as metal marker'
  # Stock VM packages and ssh.service must never appear in repair purge/disable lists.
  for item in apparmor initramfs-tools openssh-server systemd-zram-generator unattended-upgrades; do
    [[ " ${METAL_REPAIR_PURGE_PKGS[*]} " != *" ${item} "* ]] \
      || fail "METAL_REPAIR_PURGE_PKGS must not purge stock package ${item}"
    [[ " ${ANDROID_REPAIR_PURGE_PKGS[*]} " != *" ${item} "* ]] \
      || fail "ANDROID_REPAIR_PURGE_PKGS must not purge stock package ${item}"
  done
  [[ " ${METAL_REPAIR_SERVICES[*]} " != *" ssh.service "* && " ${METAL_REPAIR_SERVICES[*]} " != *" sshd.service "* ]] \
    || fail 'METAL_REPAIR_SERVICES must never disable ssh.service'
  # Pulseaudio restore check when pulseaudio is in rc state or wanted by user unit.
  dpkg-query() { [[ ${*: -1} == pulseaudio ]] && printf 'rc \n'; }
  pulseaudio_needs_restore "${root}" || fail 'rc pulseaudio not flagged for restore'
  dpkg-query() { return 1; }
  ! pulseaudio_needs_restore "${root}" || fail 'absent pulseaudio without user unit flagged'
  ln -s /usr/lib/systemd/user/pulseaudio.service "${root}/etc/systemd/user/default.target.wants/pulseaudio.service"
  pulseaudio_needs_restore "${root}" || fail 'image-wanted pulseaudio not flagged for restore'
  # pipewire-audio and xdg-terminal-exec must be purged so pipewire-pulse is
  # released cleanly and removing ptyxis never pulls in gnome-terminal.
  for item in pipewire-audio xdg-terminal-exec gdm3 gnome-core gnome-shell; do
    [[ " ${METAL_REPAIR_PURGE_PKGS[*]} " == *" ${item} "* ]] \
      || fail "METAL_REPAIR_PURGE_PKGS omits ${item}"
  done
  # Resumable repair: detects leftover metal packages after an older repair
  # wrote a '# Restored by setup-debian-workstation.sh' debian.sources (or
  # when 2+ sentinel metal packages are co-installed).
  printf '# Restored by setup-debian-workstation.sh (guest repair)\n' \
    >"${root}/etc/apt/sources.list.d/debian.sources"
  dpkg-query() { [[ ${*: -1} == gdm3 ]] && printf 'ii \n'; }
  guest_metal_packages_present "${root}" || fail 'leftover gdm3 after restored debian.sources not detected'
  rm -f "${root}/etc/apt/sources.list.d/debian.sources"
  ! guest_metal_packages_present "${root}" || fail 'single sentinel without restored debian.sources flagged'
  dpkg-query() {
    case ${*: -1} in
      gdm3|gnome-core) printf 'ii \n' ;;
      *) return 1 ;;
    esac
  }
  guest_metal_packages_present "${root}" || fail 'co-installed gdm3+gnome-core not detected'
  # Managed Antigravity desktop detection.
  ! android_managed_antigravity_present "${root}" || fail 'absent Antigravity marker detected'
  printf '%s\n' "${MANAGED_BY}" >"${root}/opt/Antigravity/.lan-ipxe-release"
  android_managed_antigravity_present "${root}" || fail 'managed Antigravity desktop not detected'
)

# Android guest display env script + systemd user-environment generator:
# discovers Weston/Sommelier sockets, exports software Vulkan/OpenGL fallback
# when hardware GPU flags are absent, and stays out of the way when venus or
# gfxstream is enabled.
test_android_display_env() (
  local root=${TEST_ROOT}/disp runtime x11 cmdline icd out
  runtime=${root}/run x11=${root}/x11 cmdline=${root}/cmdline icd=${root}/lvp_icd.json
  mkdir -p "${runtime}" "${x11}"
  printf 'panic=-1 root=/dev/vda1\n' >"${cmdline}"
  : >"${icd}"
  python3 -c 'import socket, sys
for p in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX)
    s.bind(p)
' "${runtime}/wayland-0" "${x11}/X0"
  out=$(env -i PATH=/usr/bin:/bin HOME="${root}" XDG_RUNTIME_DIR="${runtime}" \
    ANDROID_GUEST_CMDLINE="${cmdline}" ANDROID_GUEST_X11_DIR="${x11}" ANDROID_GUEST_LVP_ICD="${icd}" \
    bash --noprofile --norc -c '
      . "'"${REPO_ROOT}/files/etc/profile.d/91-android-guest-display.sh"'"
      printf "W=%s\nD=%s\nO=%s\nSW=%s\nVK=%s\n" \
        "${WAYLAND_DISPLAY:-}" "${DISPLAY:-}" "${ELECTRON_OZONE_PLATFORM_HINT:-}" \
        "${LIBGL_ALWAYS_SOFTWARE:-}" "${VK_ICD_FILENAMES:-}"
    ')
  grep -Fxq 'W=wayland-0' <<<"${out}" || fail "display script WAYLAND_DISPLAY: ${out}"
  grep -Fxq 'D=:0' <<<"${out}" || fail "display script DISPLAY: ${out}"
  grep -Fxq 'O=auto' <<<"${out}" || fail "display script OZONE: ${out}"
  grep -Fxq 'SW=1' <<<"${out}" || fail "display script LIBGL_ALWAYS_SOFTWARE: ${out}"
  grep -Fxq "VK=${icd}" <<<"${out}" || fail "display script VK_ICD_FILENAMES: ${out}"
  # Sommelier wayland-proxy-0 wins over Weston wayland-0 when present, and
  # venus_enabled suppresses software rendering overrides.
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "${runtime}/wayland-proxy-0"
  printf 'panic=-1 wayland_bridge venus_enabled\n' >"${cmdline}"
  out=$(env -i PATH=/usr/bin:/bin HOME="${root}" XDG_RUNTIME_DIR="${runtime}" \
    ANDROID_GUEST_CMDLINE="${cmdline}" ANDROID_GUEST_X11_DIR="${x11}" ANDROID_GUEST_LVP_ICD="${icd}" \
    bash --noprofile --norc -c '
      . "'"${REPO_ROOT}/files/etc/profile.d/91-android-guest-display.sh"'"
      printf "W=%s\nSW=%s\nVK=%s\n" "${WAYLAND_DISPLAY:-}" "${LIBGL_ALWAYS_SOFTWARE:-}" "${VK_ICD_FILENAMES:-}"
    ')
  grep -Fxq 'W=wayland-proxy-0' <<<"${out}" || fail "wayland-proxy-0 not preferred: ${out}"
  grep -Fxq 'SW=' <<<"${out}" || fail "venus_enabled got LIBGL_ALWAYS_SOFTWARE: ${out}"
  grep -Fxq 'VK=' <<<"${out}" || fail "venus_enabled got lvp VK_ICD_FILENAMES: ${out}"
  # systemd user-environment generator matches both modes.
  printf 'panic=-1 root=/dev/vda1\n' >"${cmdline}"
  out=$(env -i PATH=/usr/bin:/bin HOME="${root}" \
    ANDROID_GUEST_CMDLINE="${cmdline}" ANDROID_GUEST_LVP_ICD="${icd}" \
    bash "${REPO_ROOT}/files/etc/systemd/user-environment-generators/90-android-guest-display")
  grep -Fxq "PATH=${root}/.local/bin:/usr/bin:/bin" <<<"${out}" || fail "generator PATH: ${out}"
  grep -Fxq 'ELECTRON_OZONE_PLATFORM_HINT=auto' <<<"${out}" || fail "generator OZONE: ${out}"
  grep -Fxq 'LIBGL_ALWAYS_SOFTWARE=1' <<<"${out}" || fail "generator software GL: ${out}"
  grep -Fxq "VK_ICD_FILENAMES=${icd}" <<<"${out}" || fail "generator VK_ICD: ${out}"
  printf 'panic=-1 gfxstream_enabled\n' >"${cmdline}"
  out=$(env -i PATH=/usr/bin:/bin HOME="${root}" \
    ANDROID_GUEST_CMDLINE="${cmdline}" ANDROID_GUEST_LVP_ICD="${icd}" \
    bash "${REPO_ROOT}/files/etc/systemd/user-environment-generators/90-android-guest-display")
  ! grep -Fq 'LIBGL_ALWAYS_SOFTWARE' <<<"${out}" || fail "generator set software GL under gfxstream: ${out}"
)

# Shared bashrc respects explicit overrides, caps MAKEFLAGS, avoids ssh -Y
# without DISPLAY, and exposes the Android guest ext4 cache defaults.
test_bashrc_env() (
  local home=${TEST_ROOT}/bashrc-home out
  mkdir -p "${home}"
  out=$(env -i PATH=/usr/bin:/bin HOME="${home}" bash --noprofile --norc -c '
    . "'"${REPO_ROOT}/files/bashrc"'"
    printf "MAKEFLAGS=%s\n" "${MAKEFLAGS:-}"
    printf "EDITOR=%s\n" "${EDITOR:-}"
    printf "USE_CCACHE=%s\n" "${USE_CCACHE:-}"
    alias ssh 2>/dev/null || printf "SSH_ALIAS=none\n"
  ')
  grep -Eq '^MAKEFLAGS=--jobs=[1-9][0-9]*$' <<<"${out}" || fail "bashrc MAKEFLAGS: ${out}"
  grep -Fxq 'EDITOR=vi' <<<"${out}" || fail "bashrc EDITOR: ${out}"
  grep -Fxq 'USE_CCACHE=1' <<<"${out}" || fail "bashrc USE_CCACHE: ${out}"
  grep -Fxq 'SSH_ALIAS=none' <<<"${out}" || fail "bashrc aliased ssh -Y without DISPLAY: ${out}"
  out=$(env -i PATH=/usr/bin:/bin HOME="${home}" DISPLAY=:0 MAKEFLAGS='-j2' JAVA_HOME=/custom/jdk bash --noprofile --norc -c '
    . "'"${REPO_ROOT}/files/bashrc"'"
    printf "MAKEFLAGS=%s\nJAVA_HOME=%s\n" "${MAKEFLAGS}" "${JAVA_HOME}"
    alias ssh
  ')
  grep -Fxq 'MAKEFLAGS=-j2' <<<"${out}" || fail "bashrc clobbered MAKEFLAGS: ${out}"
  grep -Fxq 'JAVA_HOME=/custom/jdk' <<<"${out}" || fail "bashrc clobbered JAVA_HOME: ${out}"
  grep -Fq "ssh -Y" <<<"${out}" || fail "bashrc omitted ssh -Y with DISPLAY: ${out}"
  out=$(env -i PATH=/usr/bin:/bin HOME="${home}" bash --noprofile --norc -c '
    . "'"${REPO_ROOT}/files/etc/profile.d/90-android-guest-caches.sh"'"
    printf "PY=%s\nCC=%s\nNPM=%s\n" "${PYTHONPYCACHEPREFIX}" "${CCACHE_DIR}" "${NPM_CONFIG_CACHE:-}"
  ')
  grep -Fxq "PY=${home}/.cache/pycache" <<<"${out}" || fail "android cache profile PY: ${out}"
  grep -Fxq "CC=${home}/.cache/ccache" <<<"${out}" || fail "android cache profile CC: ${out}"
  grep -Fxq "NPM=" <<<"${out}" || fail "android cache profile still exports NPM_CONFIG_CACHE: ${out}"
)

# The Wazuh agent is held: --check reports an unheld agent as drift.
test_wazuh_hold() (
  load_helpers
  local db=${TEST_ROOT}/dpkg-wazuh out
  fake_dpkg "${db}"
  systemctl() { return 1; }
# shellcheck disable=SC2034  # read by the sourced check_wazuh_state
  WAZUH_MANAGER=
  printf 'wazuh-agent hold\n' >"${db}"
  deb_installed wazuh-agent || fail 'a held package is not installed'
  [[ $(deb_version wazuh-agent) == 1.0-1 ]] || fail 'a held package has no version'
  out=$(check_wazuh_state)
  grep -Fq 'CURRENT  package wazuh-agent (held)' <<<"${out}" || fail "held agent: ${out}"
  printf 'wazuh-agent install\n' >"${db}"
  out=$(check_wazuh_state)
  grep -Fq 'DRIFT    package wazuh-agent: not held' <<<"${out}" || fail "unheld agent: ${out}"
  grep -Fq 'sudo apt-mark hold wazuh-agent' "${SCRIPT}" || fail 'apply never holds the agent'
)

# Debian's firewalld polkit policy (the server one) refuses even read-only
# queries to a non-root caller: an unprivileged query reads as empty, which
# would skip the stock-zone migration or fail the policy check.
test_firewall_queries_use_sudo() {
  local unprivileged
  unprivileged=$(grep -nE 'firewall-cmd' "${SCRIPT}" | grep -vE '^[0-9]+:[[:space:]]*#' \
    | grep -vE 'sudo firewall-cmd' || true)
  [[ -z ${unprivileged} ]] || fail "firewall-cmd without sudo: ${unprivileged}"
}

# The installers and renderers copied from the Fedora script must stay
# identical to it (apart from the distribution's name), so the Fedora and
# Antigravity suites' coverage of them carries over, and an edit to one copy
# alone fails here.
SHARED_WITH_FEDORA=(
  is_supported_antigravity_desktop_version fetch_release_document
  resolve_github_release_asset resolve_native_tool_releases
  resolve_antigravity_desktop_release resolve_antigravity_cli_release
  parse_antigravity_desktop_manifest antigravity_appimage_extract antigravity_appimage_version
  ensure_antigravity_owner install_antigravity_desktop install_antigravity_icon
  finish_antigravity_desktop install_antigravity_cli install_codex_cli install_claude_cli
  install_zed reconcile_zed_entrypoints native_opencode_leftovers opencode_path_block
  strip_opencode_path_lines remove_native_opencode
  put_file ensure_symlink enable_unit flatpak_install rewrite_config_file
  render_clamd_config clamav_db_missing bootstrap_clamav_db ensure_started_unit
  check_report file_matches check_file
  render_lan_zone render_wazuh_config configure_wazuh_agent wazuh_service_action
  disable_audit_task_never audit_rules_effective
  render_owntone_config render_navidrome_config configure_media_servers
  ensure_media_music_dir ensure_media_access check_media_state
  strv_items strv_merge strv_print user_dconf_read swap_dock_aliases desktop_id_present
  session_bus_reachable reconcile_user_gnome apply_freon_sensors freon_sensors_current
  render_games_folder games_folder_children games_folder_current apply_games_folder
  reconcile_user_games_folder rtl_usb_fw_is_ours
  browser_default replaceable_browser default_browser_status browser_check_ready
  reconcile_default_browser
)

dump_shared_functions() (
  local script=$1
  set --
  # Fedora's URL constants expand %fedora before preflight.
  rpm() { [[ ${1:-} == -E && ${2:-} == %fedora ]] && printf '44\n'; }
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${script}") >/dev/null 2>&1
  declare -f "${SHARED_WITH_FEDORA[@]}" \
    | sed -E 's/[Ff]edora|[Dd]ebian/DISTRO/g'
)

test_shared_with_fedora() {
  local fedora debian fn
  fedora=$(dump_shared_functions "${REPO_ROOT}/setup-fedora-workstation.sh") \
    || fail 'a shared function is missing from the Fedora script'
  debian=$(dump_shared_functions "${SCRIPT}") \
    || fail 'a shared function is missing from the Debian script'
  [[ ${fedora} == "${debian}" ]] && return 0
  for fn in "${SHARED_WITH_FEDORA[@]}"; do
    cmp -s <(awk -v f="${fn}" '$1 == f && $2 == "()" { on = 1 } on { print } on && $0 == "}" { exit }' <<<"${fedora}") \
      <(awk -v f="${fn}" '$1 == f && $2 == "()" { on = 1 } on { print } on && $0 == "}" { exit }' <<<"${debian}") \
      || fail "${fn} differs between the Fedora and Debian scripts"
  done
  fail 'the shared functions differ between the Fedora and Debian scripts'
}

# A helper copied from the Fedora or Arch script must come with everything it
# calls: no command position in the Debian script names a function only those
# scripts define.
test_no_foreign_helpers() {
  local defs_debian foreign fn
  defs_debian=$(grep -oE '^[a-z_][a-z0-9_]*\(\)' "${SCRIPT}" | tr -d '()' | sort -u)
  foreign=$(cat "${REPO_ROOT}/setup-fedora-workstation.sh" "${REPO_ROOT}/setup-arch-workstation.sh" \
    | grep -oE '^[a-z_][a-z0-9_]*\(\)' | tr -d '()' | sort -u | comm -23 - <(printf '%s\n' "${defs_debian}"))
  for fn in ${foreign}; do
    ! grep -Eq "(^|[;&|(!{\`]|(^|[[:space:]])(then|do|else|if|elif|while|until))[[:space:]]*${fn}([[:space:]]|[;)]|$)" "${SCRIPT}" \
      || fail "the Debian script calls ${fn}, which only the Fedora/Arch scripts define"
  done
}

# --check compares root-only files (/etc/firewalld, /etc/audit) through
# cached sudo; without it they are unverified, not drift. A file whose
# directory the user can search is plainly current, drifted or missing.
test_check_file_root_only() (
  load_helpers
  local root=${TEST_ROOT}/check-file out
  mkdir -p "${root}/open" "${root}/locked"
  printf 'want\n' >"${root}/src"
  cp -- "${root}/src" "${root}/open/same"
  printf 'other\n' >"${root}/open/differs"
  cp -- "${root}/src" "${root}/locked/same"
  printf 'other\n' >"${root}/locked/differs"
  chmod 0000 "${root}/locked"
  restore() { chmod 0755 "${root}/locked"; }
  trap restore EXIT
  sudo() {
    local rc=0
    [[ ${1:-} == -n ]] && shift
    [[ ${SUDO_CACHED:-0} == 1 ]] || return 1
    chmod 0755 "${root}/locked"
    "$@" || rc=$?
    chmod 0000 "${root}/locked"
    return "${rc}"
  }
  SUDO_CACHED=0
  out=$(check_file "${root}/src" "${root}/open/same"; check_file "${root}/src" "${root}/open/differs"
    check_file "${root}/src" "${root}/open/missing"; check_file "${root}/src" "${root}/gone/dir/missing"
    check_file "${root}/src" "${root}/locked/same")
  [[ ${out} == "$(printf '%-8s %s\n' CURRENT "file ${root}/open/same" DRIFT "file ${root}/open/differs" \
      DRIFT "file ${root}/open/missing" DRIFT "file ${root}/gone/dir/missing" \
      NOTE "file ${root}/locked/same: unverified (root-only; run sudo -v first)")" ]] \
    || fail "check_file without sudo: ${out}"
  SUDO_CACHED=1
  out=$(check_file <(printf 'want\n') "${root}/locked/same" rendered; check_file "${root}/src" "${root}/locked/differs"
    check_file "${root}/src" "${root}/locked/missing")
  [[ ${out} == "$(printf '%-8s %s\n' CURRENT rendered DRIFT "file ${root}/locked/differs" \
      DRIFT "file ${root}/locked/missing")" ]] \
    || fail "check_file with cached sudo: ${out}"
)

# Debian 13 relinks /etc/default/locale to ../locale.conf at every boot, so
# the managed locale file is /etc/locale.conf and the link is checked.
test_default_locale_link() (
  load_helpers
  local root=${TEST_ROOT}/locale
  mkdir -p "${root}/etc/default"
  printf 'LANG=C.UTF-8\n' >"${root}/etc/locale.conf"
  DEFAULT_LOCALE_LINK=${root}/etc/default/locale
  printf 'LANG=en_US.UTF-8\n' >"${DEFAULT_LOCALE_LINK}"
  ! default_locale_linked || fail 'a regular /etc/default/locale counts as linked'
  rm -f -- "${DEFAULT_LOCALE_LINK}"
  ln -s ../locale.conf "${DEFAULT_LOCALE_LINK}"
  default_locale_linked || fail "the tmpfiles link ../locale.conf is not recognized"
  ln -sfn "${root}/etc/locale.conf" "${DEFAULT_LOCALE_LINK}"
  default_locale_linked || fail 'an absolute link to locale.conf is not recognized'
  ln -sfn ../elsewhere "${DEFAULT_LOCALE_LINK}"
  ! default_locale_linked || fail 'a link elsewhere counts as linked'
  grep -Fxq '    "etc/locale.conf|/etc/locale.conf"' "${SCRIPT}" \
    || fail 'the managed locale file is not /etc/locale.conf'
  ! grep -Eq 'put_file[^#]*/etc/default/locale' "${SCRIPT}" \
    || fail 'a file is still written to /etc/default/locale (replaced by a link at boot)'
)

# Pre-installed backports packages (such as Mesa 26.x in Android's Debian 13
# Terminal image): uninstalled sibling binaries from the same source package
# (libgbm-dev, mesa-va-drivers) are aligned to <codename>-backports through an
# ephemeral PreferencesParts directory while unrelated packages stay on stable.
test_backports_sibling_pins() (
  load_helpers
  local root=${TEST_ROOT}/bpo sys_pref out pref_file
  mkdir -p "${root}/work" "${root}/sys-pref"
# shellcheck disable=SC2034  # read by sourced backports helpers
  WORK_DIR=${root}/work CODENAME=trixie OS_VERSION_ID=13
  sys_pref=${root}/sys-pref
  printf 'Package: foo\nPin: release a=trixie\nPin-Priority: 600\n' >"${sys_pref}/10-custom.pref"

  # Filter: only installed (ii/hi) packages matching ~bpo13+, deduplicated.
  dpkg-query() {
    printf 'ii \tmesa\t26.1.6-1~bpo13+1\n'
    printf 'hi \tmesa\t26.1.6-1~bpo13+1\n'
    printf 'ii \twayland\t1.26.0-1~bpo13+1+b1\n'
    printf 'rc \tremoved-bpo\t1.0-1~bpo13+1\n'
    printf 'un \tuninstalled-bpo\t1.0-1~bpo13+1\n'
    printf 'ii \told-bpo\t1.0-1~bpo12+1\n'
    printf 'ii \tother-rel\t1.0-1~bpo130+1\n'
    printf 'ii \tstable-pkg\t25.0.7-2+deb13u1\n'
  }
  out=$(installed_backports_sources 13)
  [[ ${out} == "$(printf 'mesa\nwayland')" ]] || fail "installed_backports_sources: ${out}"

  # Default-Release unset and normal 500 stable policy -> priority 500;
  # existing preferences.d symlinked.
  apt-config() { return 0; }
  apt-cache() {
    printf 'Package files:\n 500 http://deb.debian.org/debian trixie/main amd64 Packages\n'
    printf '     release v=13.8,o=Debian,a=stable,n=trixie,l=Debian,c=main,b=amd64\n'
    printf ' 100 http://deb.debian.org/debian trixie-backports/main amd64 Packages\n'
    printf '     release o=Debian Backports,a=stable-backports,n=trixie-backports,l=Debian Backports,c=main,b=amd64\n'
  }
  prepare_backports_preferences "${sys_pref}" >/dev/null
  [[ ${#APT_BACKPORTS_OPTS[@]} == 2 && ${APT_BACKPORTS_OPTS[0]} == -o \
     && ${APT_BACKPORTS_OPTS[1]} == "Dir::Etc::PreferencesParts=${WORK_DIR}/apt-preferences.d" ]] \
    || fail "unexpected APT_BACKPORTS_OPTS: ${APT_BACKPORTS_OPTS[*]}"
  [[ -L ${WORK_DIR}/apt-preferences.d/10-custom.pref ]] \
    || fail 'existing preferences.d file was not linked'
  pref_file=${WORK_DIR}/apt-preferences.d/${BACKPORTS_PREF_FILE}
  grep -Fxq 'Package: src:mesa:any' "${pref_file}" || fail 'missing src:mesa:any pin'
  grep -Fxq 'Package: src:wayland:any' "${pref_file}" || fail 'missing src:wayland:any pin'
  grep -Fxq 'Pin: release n=trixie-backports' "${pref_file}" || fail 'wrong backports release pin'
  grep -Fxq 'Pin-Priority: 500' "${pref_file}" || fail 'expected priority 500 without Default-Release'

  # Higher configured stable priority (e.g. Package: * pin) -> matched.
  apt-cache() {
    printf 'Package files:\n 700 http://deb.debian.org/debian trixie/main amd64 Packages\n'
    printf '     release v=13.8,o=Debian,a=stable,n=trixie,l=Debian,c=main,b=amd64\n'
  }
  prepare_backports_preferences "${sys_pref}" >/dev/null
  grep -Fxq 'Pin-Priority: 700' "${pref_file}" || fail 'expected priority 700 for 700 stable policy'

  # Policy >= 1000 is clamped to 990 so backports pins never force downgrades.
  apt-cache() {
    printf 'Package files:\n 1001 http://deb.debian.org/debian trixie/main amd64 Packages\n'
    printf '     release v=13.8,o=Debian,a=stable,n=trixie,l=Debian,c=main,b=amd64\n'
  }
  prepare_backports_preferences "${sys_pref}" >/dev/null
  grep -Fxq 'Pin-Priority: 990' "${pref_file}" || fail 'expected priority clamped to 990'

  # Default-Release configured -> priority 990 (ties target release, < 1000).
  apt-cache() { return 0; }
  apt-config() { printf 'trixie\n'; }
  prepare_backports_preferences "${sys_pref}" >/dev/null
  grep -Fxq 'Pin-Priority: 990' "${pref_file}" || fail 'expected priority 990 with Default-Release'

  # No installed backports packages -> no-op.
  dpkg-query() { printf 'ii \tbash\t5.2-1\n'; }
  prepare_backports_preferences "${sys_pref}" >/dev/null
  (( ${#APT_BACKPORTS_OPTS[@]} == 0 )) || fail "non-empty opts with no backports: ${APT_BACKPORTS_OPTS[*]}"

  # End-to-end verification with the host apt-get solver when available.
  if command -v apt-get >/dev/null; then
    local sim=${root}/sim suite origin label archive extra size sha
    mkdir -p "${sim}/repo/dists/trixie/main/binary-amd64" \
      "${sim}/repo/dists/trixie-backports/main/binary-amd64" \
      "${sim}/etc/apt/sources.list.d" "${sim}/etc/apt/preferences.d" \
      "${sim}/var/lib/dpkg" "${sim}/var/lib/apt/lists/partial" \
      "${sim}/var/cache/apt/archives/partial"
    cat >"${sim}/var/lib/dpkg/status" <<'STATUS'
Package: mesa-libgallium
Status: install ok installed
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Provides: mesa-va-drivers
Breaks: mesa-va-drivers (<< 25.2.8-3)
Replaces: mesa-va-drivers (<< 25.2.8-3)
Description: mesa-libgallium

Package: libgbm1
Status: install ok installed
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Depends: mesa-libgallium (= 26.1.6-1~bpo13+1)
Description: libgbm1

Package: mesa-vulkan-drivers
Status: install ok installed
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Depends: mesa-libgallium (= 26.1.6-1~bpo13+1)
Description: mesa-vulkan-drivers

STATUS
    cat >"${sim}/repo/dists/trixie/main/binary-amd64/Packages" <<'PKGS_STABLE'
Package: mesa-libgallium
Architecture: amd64
Source: mesa
Version: 25.0.7-2+deb13u1
Filename: pool/mesa-libgallium_25.0.7.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: mesa-libgallium

Package: libgbm1
Architecture: amd64
Source: mesa
Version: 25.0.7-2+deb13u1
Depends: mesa-libgallium (= 25.0.7-2+deb13u1)
Filename: pool/libgbm1_25.0.7.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: libgbm1

Package: libgbm-dev
Architecture: amd64
Source: mesa
Version: 25.0.7-2+deb13u1
Depends: libgbm1 (= 25.0.7-2+deb13u1)
Filename: pool/libgbm-dev_25.0.7.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: libgbm-dev

Package: mesa-va-drivers
Architecture: amd64
Source: mesa
Version: 25.0.7-2+deb13u1
Depends: mesa-libgallium (= 25.0.7-2+deb13u1)
Filename: pool/mesa-va-drivers_25.0.7.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: mesa-va-drivers

Package: mesa-vulkan-drivers
Architecture: amd64
Source: mesa
Version: 25.0.7-2+deb13u1
Depends: mesa-libgallium (= 25.0.7-2+deb13u1)
Filename: pool/mesa-vulkan-drivers_25.0.7.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: mesa-vulkan-drivers

Package: libsdl3-dev
Architecture: amd64
Source: libsdl3
Version: 3.2.10+ds-1
Depends: libgbm-dev
Filename: pool/libsdl3-dev_3.2.10.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: libsdl3-dev

Package: unrelated-pkg
Architecture: amd64
Source: unrelated
Version: 1.0-1
Filename: pool/unrelated_1.0.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: unrelated

PKGS_STABLE
    cat >"${sim}/repo/dists/trixie-backports/main/binary-amd64/Packages" <<'PKGS_BPO'
Package: mesa-libgallium
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Provides: mesa-va-drivers
Breaks: mesa-va-drivers (<< 25.2.8-3)
Replaces: mesa-va-drivers (<< 25.2.8-3)
Filename: pool/mesa-libgallium_26.1.6.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: mesa-libgallium

Package: libgbm1
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Depends: mesa-libgallium (= 26.1.6-1~bpo13+1)
Filename: pool/libgbm1_26.1.6.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: libgbm1

Package: libgbm-dev
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Depends: libgbm1 (= 26.1.6-1~bpo13+1)
Filename: pool/libgbm-dev_26.1.6.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: libgbm-dev

Package: mesa-va-drivers
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Depends: mesa-libgallium (>= 26.1.6-1~bpo13+1)
Filename: pool/mesa-va-drivers_26.1.6.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: mesa-va-drivers

Package: mesa-vulkan-drivers
Architecture: amd64
Source: mesa
Version: 26.1.6-1~bpo13+1
Depends: mesa-libgallium (= 26.1.6-1~bpo13+1)
Filename: pool/mesa-vulkan-drivers_26.1.6.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: mesa-vulkan-drivers

Package: unrelated-pkg
Architecture: amd64
Source: unrelated
Version: 2.0-1~bpo13+1
Filename: pool/unrelated_2.0.deb
Size: 100
SHA256: 0000000000000000000000000000000000000000000000000000000000000000
Description: unrelated backport

PKGS_BPO
    # Match real Debian archive metadata: Suite is stable / stable-backports
    # while Codename is trixie / trixie-backports. A buggy a=trixie-backports
    # pin will fail to match this Release file.
    for suite in trixie trixie-backports; do
      origin='Debian'
      label='Debian'
      archive='stable'
      extra=''
      if [[ ${suite} == trixie-backports ]]; then
        origin='Debian Backports'
        label='Debian Backports'
        archive='stable-backports'
        extra=$'NotAutomatic: yes\nButAutomaticUpgrades: yes\n'
      fi
      size=$(stat -c %s "${sim}/repo/dists/${suite}/main/binary-amd64/Packages")
      sha=$(sha256sum "${sim}/repo/dists/${suite}/main/binary-amd64/Packages" | awk '{print $1}')
      printf 'Origin: %s\nLabel: %s\nSuite: %s\nCodename: %s\nDate: Fri, 18 Dec 2026 00:00:00 UTC\nArchitectures: amd64\nComponents: main\n%sSHA256:\n %s %s main/binary-amd64/Packages\n' \
        "${origin}" "${label}" "${archive}" "${suite}" "${extra}" "${sha}" "${size}" \
        >"${sim}/repo/dists/${suite}/Release"
    done
    printf 'deb [trusted=yes] file://%s/repo trixie main\ndeb [trusted=yes] file://%s/repo trixie-backports main\n' \
      "${sim}" "${sim}" >"${sim}/etc/apt/sources.list"
    local apt_opts=(
      -o "Dir::Etc=${sim}/etc/apt"
      -o "Dir::Etc::sourcelist=${sim}/etc/apt/sources.list"
      -o "Dir::Etc::sourceparts=${sim}/etc/apt/sources.list.d"
      -o "Dir::Etc::preferences=${sim}/etc/apt/preferences"
      -o "Dir::Etc::preferencesparts=${sim}/etc/apt/preferences.d"
      -o "Dir::State=${sim}/var/lib/apt"
      -o "Dir::State::status=${sim}/var/lib/dpkg/status"
      -o "Dir::Cache=${sim}/var/cache/apt"
      -o "APT::Architecture=amd64"
    )
    apt-get "${apt_opts[@]}" update -qq >/dev/null 2>&1 || fail 'synthetic apt-get update failed'
    if apt-get "${apt_opts[@]}" -s install libsdl3-dev mesa-va-drivers mesa-vulkan-drivers unrelated-pkg >/dev/null 2>&1; then
      fail 'unpinned synthetic Mesa backports install unexpectedly succeeded'
    fi
    dpkg-query() { command dpkg-query --admindir="${sim}/var/lib/dpkg" "$@"; }
    apt-config() { return 0; }
    apt-cache() { command apt-cache "${apt_opts[@]}" "$@"; }
    prepare_backports_preferences "${sim}/etc/apt/preferences.d" >/dev/null
    out=$(apt-get "${apt_opts[@]}" "${APT_BACKPORTS_OPTS[@]}" -s install \
      libsdl3-dev mesa-va-drivers mesa-vulkan-drivers unrelated-pkg 2>&1) \
      || fail "pinned synthetic Mesa backports install failed: ${out}"
    grep -Fq 'Inst libgbm-dev (26.1.6-1~bpo13+1 Debian Backports:stable-backports' <<<"${out}" \
      || fail "libgbm-dev did not resolve from backports: ${out}"
    grep -Fq 'Inst mesa-va-drivers (26.1.6-1~bpo13+1 Debian Backports:stable-backports' <<<"${out}" \
      || fail "mesa-va-drivers did not resolve from backports: ${out}"
    grep -Fq 'Inst unrelated-pkg (1.0-1 Debian:stable' <<<"${out}" \
      || fail "unrelated-pkg did not stay on stable: ${out}"

    # Also resolves cleanly when an existing preferences.d file pins stable > 500.
    printf 'Package: *\nPin: release n=trixie\nPin-Priority: 700\n' \
      >"${sim}/etc/apt/preferences.d/10-pin-stable.pref"
    prepare_backports_preferences "${sim}/etc/apt/preferences.d" >/dev/null
    grep -Fxq 'Pin-Priority: 700' "${WORK_DIR}/apt-preferences.d/${BACKPORTS_PREF_FILE}" \
      || fail 'synthetic 700 stable pin was not matched'
    out=$(apt-get "${apt_opts[@]}" "${APT_BACKPORTS_OPTS[@]}" -s install \
      libsdl3-dev mesa-va-drivers mesa-vulkan-drivers unrelated-pkg 2>&1) \
      || fail "pinned synthetic Mesa backports install under 700 stable pin failed: ${out}"
    grep -Fq 'Inst libgbm-dev (26.1.6-1~bpo13+1 Debian Backports:stable-backports' <<<"${out}" \
      || fail "libgbm-dev did not resolve from backports under 700 pin: ${out}"
    grep -Fq 'Inst unrelated-pkg (1.0-1 Debian:stable' <<<"${out}" \
      || fail "unrelated-pkg did not stay on stable under 700 pin: ${out}"
  fi
)

# import_apt_key: fresh downloads require the exact pinned key; an
# already-installed pinned regular keyring is reused offline under --no-upgrade
# and kept with a warning on transient download failures (symlinks, tampered
# files and downloaded pin mismatches still fail closed).
test_import_apt_key_resilience() (
  load_helpers
  local root=${TEST_ROOT}/key-resilience log=${TEST_ROOT}/key-calls out
  mkdir -p "${root}/work" "${root}/keyrings"
# shellcheck disable=SC2034  # read by sourced import_apt_key
  WORK_DIR=${root}/work APT_KEYRING_DIR=${root}/keyrings NO_UPGRADE=0
  : >"${log}"
  apt_key_matches() { [[ -s $1 ]] && grep -Fxq 'PINNED-KEY' "$1"; }
  put_file() {
    shift # -s
    printf 'put_file %s -> %s (%s)\n' "$1" "$2" "$3" >>"${log}"
    cp -- "$1" "$2"
  }
  # 1. Fresh download succeeds and verifies pin.
  curl() {
    local out_f=''
    printf 'curl %s\n' "$*" >>"${log}"
    while (( $# )); do [[ $1 == -o ]] && out_f=$2; shift; done
    printf 'PINNED-KEY\n' >"${out_f}"
  }
  import_apt_key vscode >/dev/null
  grep -q '^curl ' "${log}" || fail 'fresh import_apt_key did not run curl'
  grep -Fxq 'PINNED-KEY' "${root}/keyrings/microsoft.asc" || fail 'fresh key was not installed'

  # 2. --no-upgrade reuses an already-installed pinned regular keyring offline.
  : >"${log}"
# shellcheck disable=SC2034  # read by sourced import_apt_key
  NO_UPGRADE=1
  import_apt_key vscode >/dev/null
  ! grep -q '^curl ' "${log}" || fail '--no-upgrade ran curl with a pinned keyring present'
  grep -q '^put_file ' "${log}" || fail '--no-upgrade did not verify/ensure keyring permissions'

  # 3. Normal run with transient curl failure warns and keeps the installed pinned key.
  : >"${log}"
# shellcheck disable=SC2034  # read by sourced import_apt_key
  NO_UPGRADE=0
  curl() { printf 'curl-fail\n' >>"${log}"; return 6; }
  out=$(import_apt_key vscode 2>&1)
  grep -Fq 'keeping the installed pinned key' <<<"${out}" \
    || fail "transient curl failure did not warn and keep installed key: ${out}"
  grep -q '^put_file ' "${log}" || fail 'fallback did not ensure keyring permissions'

  # 4. Downloaded key with wrong fingerprint STILL fails closed even with a valid installed key.
  curl() {
    local out_f=''
    while (( $# )); do [[ $1 == -o ]] && out_f=$2; shift; done
    printf 'WRONG-KEY\n' >"${out_f}"
  }
  if (import_apt_key vscode) >/dev/null 2>&1; then
    fail 'a downloaded fingerprint mismatch fell back instead of failing'
  fi

  # 5. Symlinked or tampered installed keyring is never reused on curl failure or --no-upgrade.
  curl() { return 6; }
  printf 'TAMPERED\n' >"${root}/keyrings/microsoft.asc"
  if (import_apt_key vscode) >/dev/null 2>&1; then
    fail 'a tampered keyring was kept on curl failure'
  fi
  printf 'PINNED-KEY\n' >"${root}/real.asc"
  ln -sfn "${root}/real.asc" "${root}/keyrings/microsoft.asc"
  if (import_apt_key vscode) >/dev/null 2>&1; then
    fail 'a symlinked keyring was kept on curl failure'
  fi
# shellcheck disable=SC2034  # read by sourced import_apt_key
  NO_UPGRADE=1
  if (import_apt_key vscode) >/dev/null 2>&1; then
    fail '--no-upgrade accepted a symlinked keyring'
  fi
  rm -f "${root}/keyrings/microsoft.asc"
# shellcheck disable=SC2034  # read by sourced import_apt_key
  NO_UPGRADE=0
  if (import_apt_key vscode) >/dev/null 2>&1; then
    fail 'curl failure with no installed keyring succeeded'
  fi
)

# VM/guest apt optimizations: bare metal keeps per-file fsync() and man-db
# triggers; ordinary VMs (systemd-detect-virt) and Google guests (IS_GUEST)
# enable ephemeral dpkg --force-unsafe-io, clear /var/lib/man-db/auto-update
# and preseed man-db/auto-update=false.
test_vm_apt_optimizations() (
  load_helpers
  local root=${TEST_ROOT}/vm-apt flag debconf_out apt_log
  mkdir -p "${root}"
  flag=${root}/man-db-auto-update
  debconf_out=${root}/debconf.txt
  apt_log=${root}/apt.log
  sudo() {
    if [[ $1 == debconf-set-selections ]]; then
      cat >"${debconf_out}"
      return 0
    fi
    "$@"
  }
  apt-get() { printf '%s\n' "$*" >"${apt_log}"; }

  # Bare metal (not a guest, systemd-detect-virt returns 1): no-op.
  : >"${flag}"
# shellcheck disable=SC2034  # read by sourced helpers
  IS_GUEST=0 IS_ANDROID=0
  systemd-detect-virt() { return 1; }
  prepare_vm_apt_opts "${flag}" >/dev/null
  (( ${#APT_VM_OPTS[@]} == 0 )) || fail "bare metal enabled APT_VM_OPTS: ${APT_VM_OPTS[*]}"
  [[ -e ${flag} ]] || fail 'bare metal cleared man-db auto-update flag'
  preseed_debconf >/dev/null
  ! grep -Fq 'man-db/auto-update' "${debconf_out}" \
    || fail 'bare metal disabled man-db/auto-update in debconf'

  # Ordinary VM (IS_GUEST=0, systemd-detect-virt returns 0): enabled.
  systemd-detect-virt() { return 0; }
  prepare_vm_apt_opts "${flag}" >/dev/null
  [[ ${APT_VM_OPTS[*]} == '-o Dpkg::Options::=--force-unsafe-io' ]] \
    || fail "VM did not enable --force-unsafe-io: ${APT_VM_OPTS[*]}"
  [[ ! -e ${flag} ]] || fail 'VM did not clear man-db auto-update flag'
  preseed_debconf >/dev/null
  grep -Fxq 'man-db man-db/auto-update boolean false' "${debconf_out}" \
    || fail 'VM did not preseed man-db/auto-update=false'
# shellcheck disable=SC2034  # read by sourced apt_get
  APT_GET=(apt-get)
  APT_BACKPORTS_OPTS=()
  apt_get install tree
  grep -Fq -- '-o Dpkg::Options::=--force-unsafe-io' "${apt_log}" \
    || fail "apt_get did not pass APT_VM_OPTS: $(cat "${apt_log}")"

  # Google guest (IS_GUEST=1, even if systemd-detect-virt returns 1): enabled.
  : >"${flag}"
# shellcheck disable=SC2034  # read by sourced helpers
  IS_GUEST=1 IS_ANDROID=1
  systemd-detect-virt() { return 1; }
  prepare_vm_apt_opts "${flag}" >/dev/null
  [[ ${APT_VM_OPTS[*]} == '-o Dpkg::Options::=--force-unsafe-io' ]] \
    || fail "guest did not enable --force-unsafe-io: ${APT_VM_OPTS[*]}"
  [[ ! -e ${flag} ]] || fail 'guest did not clear man-db auto-update flag'
  preseed_debconf >/dev/null
  grep -Fxq 'man-db man-db/auto-update boolean false' "${debconf_out}" \
    || fail 'guest did not preseed man-db/auto-update=false'
)

# Android/Googlebook linux_vm_manager network/watchdog/fallback-DNS guard:
# skipped when linux_vm_manager.service is absent; on DHCP-based builds (e.g.
# arm64 enp0s13) installs only the watchdog/FallbackDNS drop-ins while keeping
# netplan/DHCP intact; on static rtnetlink builds (e.g. enp0s14) also removes
# netplan's DHCP files, marks en* unmanaged, and preserves live static
# IPv4/route/DNS across service restarts.
test_android_vm_network_guard() (
  load_helpers
  local root=${TEST_ROOT}/android-vm-net log=${TEST_ROOT}/android-vm-net.log
  local dhcp_root=${TEST_ROOT}/android-vm-net-dhcp
  local entry src out netd_wiped=0
  for entry in "${ANDROID_VM_NET_FILES[@]}"; do
    src=${entry%%|*}
    [[ -f ${REPO_ROOT}/files/${src} ]] || fail "missing Android VM network payload files/${src}"
  done

  # 0. Static vs DHCP en* detection matrix (android_vm_static_network).
  ip() {
    case "$*" in
      '-4 route show default')
        printf 'default via 10.115.11.107 dev enp0s13 proto dhcp src 10.115.11.58 metric 100 \n' ;;
      '-o -4 addr show dev enp0s13 scope global')
        printf '5: enp0s13    inet 10.115.11.58/24 metric 100 brd 10.115.11.255 scope global dynamic enp0s13\\       valid_lft 2204sec preferred_lft 2204sec\n' ;;
    esac
  }
  ! android_vm_static_network || fail 'proto dhcp enp0s13 misclassified as static'

  ip() {
    case "$*" in
      '-4 route show default')
        printf 'default via 10.115.11.107 dev enp0s13\n' ;;
      '-o -4 addr show dev enp0s13 scope global')
        printf '5: enp0s13    inet 10.115.11.58/24 brd 10.115.11.255 scope global dynamic enp0s13\n' ;;
    esac
  }
  ! android_vm_static_network || fail 'dynamic IPv4 enp0s13 misclassified as static'

  ip() {
    case "$*" in
      '-4 route show default')
        printf 'default via 10.0.0.1 dev tun0\n' ;;
      '-o -4 addr show scope global')
        printf '5: enp0s13    inet 10.115.11.58/24 brd 10.115.11.255 scope global dynamic enp0s13\n' ;;
    esac
  }
  ! android_vm_static_network || fail 'VPN-masked dynamic enp0s13 misclassified as static'

  ip() {
    case "$*" in
      '-4 route show default')
        printf 'default via 10.0.0.1 dev tun0\n' ;;
      '-o -4 addr show scope global')
        printf '5: enp0s14    inet 192.168.128.2/24 brd 192.168.128.255 scope global enp0s14\n' ;;
    esac
  }
  android_vm_static_network || fail 'VPN-masked static enp0s14 not detected as static'

  ip() { return 0; }
  ! android_vm_static_network || fail 'missing en* IPv4 did not fail safe to non-static'

  ip() {
    case "$*" in
      '-4 route show default')
        printf 'default via 192.168.128.1 dev enp0s14\n' ;;
      '-o -4 addr show dev enp0s14 scope global')
        printf '5: enp0s14    inet 192.168.128.2/24 brd 192.168.128.255 scope global enp0s14\n' ;;
    esac
  }
  android_vm_static_network || fail 'static enp0s14 (implicit proto boot) not detected as static'

  # 1. Absent linux_vm_manager.service: complete no-op.
  mkdir -p "${root}/etc/netplan" "${root}/run/systemd/network"
  printf 'network:\n  version: 2\n' >"${root}/etc/netplan/50-cloud-init.yaml"
  printf '[Match]\nName=en*\n' >"${root}/run/systemd/network/10-netplan-all-en.network"
  ! android_linux_vm_manager_present "${root}" || fail 'linux_vm_manager detected when absent'
  CHECK_DRIFT=0
  out=$(check_android_vm_network_state "${root}")
  [[ -z ${out} && ${CHECK_DRIFT} == 0 ]] \
    || fail "check_android_vm_network_state ran without linux_vm_manager: ${out}"
  : >"${log}"
  systemctl() { printf 'systemctl %s\n' "$*" >>"${log}"; return 0; }
  configure_android_vm_network "${root}" >/dev/null
  [[ -f ${root}/etc/netplan/50-cloud-init.yaml && ! -s ${log} ]] \
    || fail 'configure_android_vm_network modified host without linux_vm_manager'

  sudo() {
    case $1 in
      install)
        shift
        local args=()
        while (( $# )); do
          case $1 in
            -o|-g) shift 2 ;;
            *) args+=("$1"); shift ;;
          esac
        done
        command install "${args[@]}"
        ;;
      stat)
        shift
        if [[ $1 == -c && $2 == '%a:%u:%g' ]]; then
          printf '%s:0:0\n' "$(command stat -c '%a' -- "${@: -1}")"
        else
          command stat "$@"
        fi
        ;;
      *)
        "$@"
        ;;
    esac
  }

  # 2. Present linux_vm_manager.service on a DHCP guest (e.g. arm64 enp0s13):
  # preserves netplan/DHCP and installs only watchdog + FallbackDNS drop-ins.
  mkdir -p "${dhcp_root}/etc/systemd/system" "${dhcp_root}/etc/netplan" "${dhcp_root}/run/systemd/network"
  : >"${dhcp_root}/etc/systemd/system/linux_vm_manager.service"
  printf 'network:\n  version: 2\n' >"${dhcp_root}/etc/netplan/50-cloud-init.yaml"
  printf '[Match]\nName=en*\n' >"${dhcp_root}/run/systemd/network/10-netplan-all-en.network"
  ip() {
    printf 'ip %s\n' "$*" >>"${log}"
    case "$*" in
      '-4 route show default'|'-4 route show default dev enp0s13')
        printf 'default via 10.115.11.107 dev enp0s13 proto dhcp src 10.115.11.58 metric 100 \n'
        return 0 ;;
      '-o -4 addr show dev enp0s13'*)
        printf '5: enp0s13    inet 10.115.11.58/24 metric 100 brd 10.115.11.255 scope global dynamic enp0s13\n'
        return 0 ;;
    esac
  }
  systemctl() {
    printf 'systemctl %s\n' "$*" >>"${log}"
    return 0
  }
  resolvectl() {
    printf 'resolvectl %s\n' "$*" >>"${log}"
    case "$*" in
      'dns enp0s13') printf 'Link 5 (enp0s13): 10.115.11.107\n' ;;
      'default-route enp0s13') printf 'Link 5 (enp0s13): yes\n' ;;
      *) return 0 ;;
    esac
  }
  CHECK_DRIFT=0
  out=$(check_android_vm_network_state "${dhcp_root}")
  for entry in /etc/netplan/50-cloud-init.yaml /run/systemd/network/10-netplan-all-en.network \
      /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg \
      /etc/systemd/network/05-unmanaged-en.network; do
    ! grep -Fq "${entry}" <<<"${out}" \
      || fail "DHCP android VM check unexpectedly flagged ${entry}: ${out}"
  done
  for entry in /etc/systemd/system/systemd-networkd.service.d/99-no-watchdog.conf \
      /etc/systemd/system/systemd-resolved.service.d/99-no-watchdog.conf \
      /etc/systemd/resolved.conf.d/99-fallback-dns.conf; do
    grep -Fq "DRIFT    file ${entry}" <<<"${out}" \
      || fail "DHCP android VM check missed drift for ${entry}: ${out}"
  done

  : >"${log}"
  configure_android_vm_network "${dhcp_root}" >/dev/null
  [[ -f ${dhcp_root}/etc/netplan/50-cloud-init.yaml && -f ${dhcp_root}/run/systemd/network/10-netplan-all-en.network ]] \
    || fail 'DHCP guest netplan files were removed'
  [[ ! -e ${dhcp_root}/etc/cloud/cloud.cfg.d/99-disable-network-config.cfg \
     && ! -e ${dhcp_root}/etc/systemd/network/05-unmanaged-en.network ]] \
    || fail 'DHCP guest received static unmanaged-en/cloud-init-disable files'
  for entry in "${ANDROID_VM_WATCHDOG_FILES[@]}"; do
    cmp -s "${REPO_ROOT}/files/${entry%%|*}" "${dhcp_root}${entry#*|}" \
      || fail "DHCP guest installed ${entry#*|} differs from payload"
  done
  grep -Fxq 'systemctl daemon-reload' "${log}" || fail 'DHCP guest did not run daemon-reload'
  grep -Fxq 'systemctl restart systemd-networkd.service' "${log}" || fail 'DHCP guest did not restart networkd'
  grep -Fxq 'systemctl restart systemd-resolved.service' "${log}" || fail 'DHCP guest did not restart resolved'
  ! grep -Fq 'ip addr replace' "${log}" || fail 'DHCP guest injected static ip addr replace'
  ! grep -Fq 'ip route replace' "${log}" || fail 'DHCP guest injected static ip route replace'
  ! grep -Fq 'resolvectl dns enp0s13 10.115.11.107' "${log}" \
    || fail 'DHCP guest overrode already-populated networkd DNS'

  out=$(check_android_vm_network_state "${dhcp_root}")
  ! grep -Fq 'DRIFT' <<<"${out}" || fail "DHCP android VM check still reports drift: ${out}"
  for entry in "${ANDROID_VM_WATCHDOG_FILES[@]}"; do
    grep -Fq "CURRENT  file ${entry#*|}" <<<"${out}" \
      || fail "DHCP converged check missed CURRENT for ${entry#*|}: ${out}"
  done
  : >"${log}"
  configure_android_vm_network "${dhcp_root}" >/dev/null
  ! grep -Fq 'systemctl ' "${log}" || fail "DHCP converged re-run touched services: $(cat "${log}")"

  # 3. Present linux_vm_manager.service on a static rtnetlink guest (enp0s14):
  # drift reported for all 5 files + netplan removals, then cleanly remediated.
  mkdir -p "${root}/etc/systemd/system"
  : >"${root}/etc/systemd/system/linux_vm_manager.service"
  android_linux_vm_manager_present "${root}" || fail 'linux_vm_manager not detected when present'

  local ipv4_present=1 route_present=1
  systemctl() {
    printf 'systemctl %s\n' "$*" >>"${log}"
    case "$*" in
      'is-active --quiet systemd-networkd.service'|'is-active --quiet systemd-resolved.service')
        return 0 ;;
      'restart systemd-networkd.service')
        # Simulate networkd wiping static IPv4/route when leaving old netplan state.
        netd_wiped=1
        ipv4_present=0
        route_present=0
        return 0 ;;
      *) return 0 ;;
    esac
  }
  ip() {
    printf 'ip %s\n' "$*" >>"${log}"
    case "$*" in
      '-4 route show default'|'-4 route show default dev enp0s14')
        (( route_present )) && printf 'default via 192.168.128.1 dev enp0s14 proto static\n'
        return 0 ;;
      '-o -4 addr show dev enp0s14'*)
        (( ipv4_present )) && printf '5: enp0s14    inet 192.168.128.2/24 brd 192.168.128.255 scope global enp0s14\n'
        return 0 ;;
      'addr replace 192.168.128.2/24 dev enp0s14')
        ipv4_present=1
        return 0 ;;
      'route replace default via 192.168.128.1 dev enp0s14')
        route_present=1
        return 0 ;;
    esac
  }
  resolvectl() {
    printf 'resolvectl %s\n' "$*" >>"${log}"
    case "$*" in
      'dns enp0s14') printf 'Link 5 (enp0s14): 172.17.219.246\n' ;;
      'default-route enp0s14') printf 'Link 5 (enp0s14): yes\n' ;;
      *) return 0 ;;
    esac
  }

  CHECK_DRIFT=0
  out=$(check_android_vm_network_state "${root}")
  for entry in /etc/netplan/50-cloud-init.yaml /run/systemd/network/10-netplan-all-en.network \
      /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg \
      /etc/systemd/network/05-unmanaged-en.network \
      /etc/systemd/system/systemd-networkd.service.d/99-no-watchdog.conf \
      /etc/systemd/system/systemd-resolved.service.d/99-no-watchdog.conf \
      /etc/systemd/resolved.conf.d/99-fallback-dns.conf; do
    grep -Fq "DRIFT    file ${entry}" <<<"${out}" \
      || fail "static android VM network check missed drift for ${entry}: ${out}"
  done

  : >"${log}"
  configure_android_vm_network "${root}" >/dev/null
  [[ ! -e ${root}/etc/netplan/50-cloud-init.yaml && ! -e ${root}/run/systemd/network/10-netplan-all-en.network ]] \
    || fail 'netplan files were not removed'
  for entry in "${ANDROID_VM_NET_FILES[@]}"; do
    cmp -s "${REPO_ROOT}/files/${entry%%|*}" "${root}${entry#*|}" \
      || fail "installed ${entry#*|} differs from payload"
  done
  (( netd_wiped && ipv4_present && route_present )) \
    || fail 'enp0s14 IPv4/default route were not restored after networkd restart'
  grep -Fxq 'systemctl daemon-reload' "${log}" || fail 'daemon-reload not run'
  grep -Fxq 'systemctl restart systemd-networkd.service' "${log}" || fail 'networkd not restarted'
  grep -Fxq 'systemctl restart systemd-resolved.service' "${log}" || fail 'resolved not restarted'
  grep -Fxq 'resolvectl dns enp0s14 172.17.219.246' "${log}" || fail 'runtime DNS not restored'
  grep -Fxq 'resolvectl default-route enp0s14 yes' "${log}" || fail 'default-route DNS not restored'

  out=$(check_android_vm_network_state "${root}")
  ! grep -Fq 'DRIFT' <<<"${out}" || fail "check_android_vm_network_state still reports drift: ${out}"
  for entry in "${ANDROID_VM_NET_FILES[@]}"; do
    grep -Fq "CURRENT  file ${entry#*|}" <<<"${out}" \
      || fail "converged check missed CURRENT for ${entry#*|}: ${out}"
  done

  # 4. Idempotent re-run: no daemon-reload or service restarts.
  : >"${log}"
  configure_android_vm_network "${root}" >/dev/null
  ! grep -Fq 'systemctl ' "${log}" || fail "converged re-run touched services: $(cat "${log}")"
)

# Official Google Android SDK Platform-Tools: resolves stable channel (not dev)
# from repository2-3.xml, verifies checksums, extracts safely, swaps atomically,
# skips re-download when current, purges distro adb/fastboot, and fails closed.
test_android_platform_tools() (
  load_helpers
  local dir=${TEST_ROOT}/platform-tools
  local install_dir=${dir}/share/android-platform-tools
  local bin_dir=${dir}/bin
  local zip_v1=${dir}/platform-tools_r37.0.3-linux.zip
  local zip_v2=${dir}/platform-tools_r37.0.4-linux.zip
  local zip_bad=${dir}/platform-tools_bad.zip
  local curl_log=${dir}/curl.log kill_log=${dir}/kill.log apt_log=${dir}/apt.log
  local sha_v1 sha_v2 xml_doc
  mkdir -p "${dir}" "${bin_dir}"
# shellcheck disable=SC2034  # consumed by sourced install_android_platform_tools
  WORK_DIR=${dir}/work
  mkdir -p "${WORK_DIR}"

  make_pt_zip() {
    local out_zip=$1 ver=$2 evil=${3:-0}
    python3 - "${out_zip}" "${ver}" "${evil}" "${kill_log}" <<'PYEOF'
import sys, zipfile
out_zip, ver, evil, kill_log = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
adb_script = (
    "#!/usr/bin/env bash\n"
    "if [[ ${1:-} == --version ]]; then\n"
    f"  printf 'Android Debug Bridge version 1.0.41\\nVersion {ver}-16887417\\n'\n"
    "elif [[ ${1:-} == kill-server ]]; then\n"
    f"  printf 'kill-server {ver}\\n' >>'{kill_log}'\n"
    "fi\n"
)
fb_script = (
    "#!/usr/bin/env bash\n"
    "if [[ ${1:-} == --version ]]; then\n"
    f"  printf 'fastboot version {ver}-16887417\\n'\n"
    "fi\n"
)
with zipfile.ZipFile(out_zip, "w") as zf:
    for rel, content, mode in [
        ("platform-tools/adb", adb_script, 0o100755),
        ("platform-tools/fastboot", fb_script, 0o100755),
        ("platform-tools/lib64/libc++.so", "fake-libcxx\n", 0o100644),
        ("platform-tools/source.properties", f"Pkg.Revision={ver}\n", 0o100644),
    ]:
        zi = zipfile.ZipInfo(rel)
        zi.external_attr = mode << 16
        zf.writestr(zi, content)
    if evil:
        zi = zipfile.ZipInfo("../escaped.txt")
        zi.external_attr = 0o100644 << 16
        zf.writestr(zi, "pwned\n")
PYEOF
  }

  make_pt_zip "${zip_v1}" 37.0.3
  make_pt_zip "${zip_v2}" 37.0.4
  make_pt_zip "${zip_bad}" 37.0.3 1
  sha_v1=$(sha1sum -- "${zip_v1}" | awk '{print $1}')
  sha_v2=$(sha1sum -- "${zip_v2}" | awk '{print $1}')

  xml_doc=$(cat <<XML
<?xml version="1.0" encoding="UTF-8"?>
<sdk:sdk-repository xmlns:sdk="http://schemas.android.com/sdk/android/repo/repository2/03">
  <channel id="channel-0">stable</channel>
  <channel id="channel-2">dev</channel>
  <remotePackage path="platform-tools">
    <revision><major>37</major><minor>0</minor><micro>4</micro></revision>
    <channelRef ref="channel-2"/>
    <archives>
      <archive>
        <complete><checksum type="sha1">${sha_v2}</checksum><url>platform-tools_r37.0.4-linux.zip</url></complete>
        <host-os>linux</host-os>
      </archive>
    </archives>
  </remotePackage>
  <remotePackage path="platform-tools">
    <revision><major>37</major><minor>0</minor><micro>3</micro></revision>
    <channelRef ref="channel-0"/>
    <archives>
      <archive>
        <complete><checksum type="sha1">0000000000000000000000000000000000000000</checksum><url>platform-tools_r37.0.3-darwin.zip</url></complete>
        <host-os>macosx</host-os>
      </archive>
      <archive>
        <complete><checksum type="sha1">${sha_v1}</checksum><url>platform-tools_r37.0.3-linux.zip</url></complete>
        <host-os>linux</host-os>
      </archive>
    </archives>
  </remotePackage>
</sdk:sdk-repository>
XML
)

  fetch_release_document() { printf '%s\n' "${xml_doc}"; }
  resolve_android_platform_tools_release
  [[ ${ANDROID_PLATFORM_TOOLS_VERSION} == 37.0.3 ]] \
    || fail "selected non-stable version: ${ANDROID_PLATFORM_TOOLS_VERSION}"
  [[ ${ANDROID_PLATFORM_TOOLS_URL} == "${ANDROID_PLATFORM_TOOLS_BASE_URL}/platform-tools_r37.0.3-linux.zip" ]] \
    || fail "wrong platform-tools URL: ${ANDROID_PLATFORM_TOOLS_URL}"
  [[ ${ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE} == sha1 && ${ANDROID_PLATFORM_TOOLS_CHECKSUM} == "${sha_v1}" ]] \
    || fail "wrong platform-tools checksum: ${ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE}:${ANDROID_PLATFORM_TOOLS_CHECKSUM}"

  local serve_zip=${zip_v1}
  : >"${curl_log}"
  : >"${kill_log}"
  curl() {
    local out_file=''
    while (( $# )); do
      if [[ $1 == -o ]]; then out_file=$2; shift 2; continue; fi
      shift
    done
    printf 'curl %s\n' "${serve_zip}" >>"${curl_log}"
    cp -- "${serve_zip}" "${out_file}"
  }

  # Fresh install of stable 37.0.3.
  ! android_platform_tools_installed "${install_dir}" "${bin_dir}" \
    || fail 'uninstalled platform-tools reported present'
  install_android_platform_tools "${install_dir}" "${bin_dir}" >/dev/null
  android_platform_tools_installed "${install_dir}" "${bin_dir}" \
    || fail 'installed platform-tools not recognized'
  [[ -f ${install_dir}/lib64/libc++.so ]] || fail 'bundled lib64/libc++.so missing'
  [[ $(wc -l <"${curl_log}") == 1 ]] || fail 'initial install did not download once'

  # Converged re-run: marker fast path skips download.
  install_android_platform_tools "${install_dir}" "${bin_dir}" >/dev/null
  [[ $(wc -l <"${curl_log}") == 1 ]] || fail 'converged platform-tools re-downloaded archive'

  # Upgrade to 37.0.4: kills old adb server and swaps atomically.
  xml_doc=${xml_doc//<channelRef ref=\"channel-2\"\/>/<channelRef ref=\"channel-0\"\/>}
  serve_zip=${zip_v2}
  install_android_platform_tools "${install_dir}" "${bin_dir}" >/dev/null
  grep -Fxq 'kill-server 37.0.3' "${kill_log}" || fail 'upgrade did not stop old adb server'
  grep -Fxq 'version=37.0.4' "${install_dir}/.lan-ipxe-release" || fail 'marker not updated to 37.0.4'

  # Checksum mismatch fails closed and preserves existing 37.0.4 install.
  xml_doc=${xml_doc//<micro>4<\/micro>/<micro>5<\/micro>}
  serve_zip=${zip_v1}
  ( install_android_platform_tools "${install_dir}" "${bin_dir}" ) >/dev/null 2>&1 \
    && fail 'checksum mismatch succeeded'
  grep -Fxq 'version=37.0.4' "${install_dir}/.lan-ipxe-release" \
    || fail 'failed checksum corrupted existing install'

  # ZipSlip archive is rejected before touching destination.
  local sha_bad
  sha_bad=$(sha1sum -- "${zip_bad}" | awk '{print $1}')
  xml_doc=$(cat <<XML
<sdk-repository>
  <channel id="channel-0">stable</channel>
  <remotePackage path="platform-tools">
    <revision><major>37</major><minor>0</minor><micro>5</micro></revision>
    <channelRef ref="channel-0"/>
    <archives><archive>
      <complete><checksum type="sha1">${sha_bad}</checksum><url>platform-tools_r37.0.5-linux.zip</url></complete>
      <host-os>linux</host-os>
    </archive></archives>
  </remotePackage>
</sdk-repository>
XML
)
  serve_zip=${zip_bad}
  ( install_android_platform_tools "${install_dir}" "${bin_dir}" ) >/dev/null 2>&1 \
    && fail 'path-traversal zip succeeded'
  [[ ! -e ${WORK_DIR}/escaped.txt ]] || fail 'path-traversal zip wrote outside extract_dir'

  # Refuses to replace an unmanaged regular file at bin_dir/adb.
  rm -f -- "${bin_dir}/adb"
  printf '#!/bin/sh\n' >"${bin_dir}/adb"
  ( install_android_platform_tools "${install_dir}" "${bin_dir}" ) >/dev/null 2>&1 \
    && fail 'replaced unmanaged regular file at bin_dir/adb'

  # Distro adb/fastboot purge helper.
  local db=${dir}/dpkg-adb
  fake_dpkg "${db}"
  apt_get() {
    printf '%s\n' "$*" >>"${apt_log}"
    if [[ $1 == purge ]]; then
      shift
      [[ ${1:-} == --auto-remove ]] && shift
      local p
      for p in "$@"; do
        sed -i "/^${p} /d" "${db}"
      done
    fi
  }
  printf 'adb install\nfastboot install\n' >"${db}"
  : >"${apt_log}"
  purge_distro_android_tools_debian >/dev/null
  grep -Fxq 'purge --auto-remove adb fastboot' "${apt_log}" \
    || fail "purge_distro_android_tools_debian did not purge adb fastboot: $(cat "${apt_log}")"
  ! deb_installed adb && ! deb_installed fastboot || fail 'distro adb/fastboot still installed'
  : >"${apt_log}"
  purge_distro_android_tools_debian >/dev/null
  [[ ! -s ${apt_log} ]] || fail 'purge_distro_android_tools_debian ran apt when absent'
)

test_argument_parsing
printf 'PASS argument parsing, refusals (games profiles, full in a guest, non-Debian)\n'
test_profile_selection
printf 'PASS profile x architecture x environment plans\n'
test_managed_files_are_applied
printf 'PASS every managed file has an apply-time put_file\n'
test_dry_run_is_offline
printf 'PASS dry-run is offline and writes nothing\n'
test_environment_detection
printf 'PASS ChromeOS and Android Terminal guest detection\n'
test_release_gate
printf 'PASS Debian 13+ release gate (bookworm, testing, other distributions refused)\n'
test_lutris_retirement
printf 'PASS Lutris purge\n'
test_nodejs_retirement
printf 'PASS Node.js/npm purge with unused dependencies\n'
test_distro_rust_replacement
printf 'PASS distro Rust swapped for rustup in one transaction\n'
test_apt_sources
printf 'PASS vendor sources: duplicates, shipped files, debian.sources, sources.list entries\n'
test_apt_key_pins
printf 'PASS repository key fingerprint pins\n'
test_import_apt_key_resilience
printf 'PASS repository key import: --no-upgrade reuse, transient download fallback, fail-closed pin check\n'
test_vm_apt_optimizations
printf 'PASS VM/guest apt optimizations (dpkg --force-unsafe-io and man-db trigger deferral)\n'
test_backports_sibling_pins
printf 'PASS backports sibling pinning aligns uninstalled Mesa siblings without pulling unrelated packages\n'
test_install_release_deb
printf 'PASS jm2 release packages: digest gate, current and --no-upgrade skips\n'
test_rtl_firmware_dpkg_owned
printf 'PASS packaged Realtek firmware is left to dpkg\n'
test_check_guest_scope
printf 'PASS --check scope in crostini, android and bare metal\n'
test_weston_ini
printf 'PASS Android/Googlebook Weston panel launchers (~/.config/weston.ini fenced merge)\n'
test_guest_metal_repair
printf 'PASS guest repair from prior mis-detected bare-metal run (keeping ssh/stock pkgs)\n'
test_android_display_env
printf 'PASS Android guest display env script and systemd user-environment generator\n'
test_bashrc_env
printf 'PASS shared bashrc env guards and Android guest ext4 cache profile\n'
test_wazuh_hold
printf 'PASS Wazuh agent hold\n'
test_shared_with_fedora
printf 'PASS %s functions shared with the Fedora script are identical\n' "${#SHARED_WITH_FEDORA[@]}"
test_no_foreign_helpers
printf 'PASS no helper is called that only the Fedora/Arch scripts define\n'
test_firewall_queries_use_sudo
printf 'PASS every firewall-cmd call runs through sudo (server polkit policy)\n'
test_check_file_root_only
printf 'PASS --check reads root-only files through cached sudo (NOTE without it)\n'
test_default_locale_link
printf 'PASS /etc/locale.conf managed; /etc/default/locale kept as its link\n'
test_android_vm_network_guard
printf 'PASS Android linux_vm_manager network/watchdog/fallback-DNS guard\n'
test_android_platform_tools
printf 'PASS Google official stable Android platform-tools install and distro adb/fastboot purge\n'
