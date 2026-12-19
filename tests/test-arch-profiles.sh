#!/usr/bin/env bash
# Mocked, CI-safe checks for setup-arch-workstation.sh profiles and modes.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${REPO_ROOT}/setup-arch-workstation.sh
TEST_ROOT=$(mktemp -d -t arch-profiles.XXXXXX)
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() {
  printf 'ASSERT: %s\n' "$*" >&2
  exit 1
}

load_helpers() {
  set --
  # Every helper is declared before the preflight marker.
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
}

array_contains() {
  local wanted=$1 item
  shift
  for item in "$@"; do
    [[ ${item} == "${wanted}" ]] && return 0
  done
  return 1
}

test_argument_parsing() {
  local args rc output
  "${SCRIPT}" --help | grep -Fq -- '--profile core|full' \
    || fail '--help does not document --profile'
  for args in '--profile' '--profile other' '--check --dry-run' '--dry-run --check' '--unknown'; do
    rc=0
    # shellcheck disable=SC2086 # deliberate word splitting of the case
    output=$("${SCRIPT}" ${args} 2>&1 >/dev/null) || rc=$?
    [[ ${rc} == 1 ]] || fail "'${args}' exited ${rc}, expected 1"
    [[ ${output} == *Usage:* ]] || fail "'${args}' did not print usage on stderr"
  done
}

test_profile_selection() (
  load_helpers
  local package
  local -a games=(steam lib32-vulkan-radeon ollama-cuda ollama-vulkan)
  local -a games_aur=(lgogdownloader airshipper maelstrom)
  local -a games_repo=(steamcmd bugdom nanosaur cro-mag-rally-net-bin ottomatic)
  local -a media=(brasero video-downloader)
  [[ ${PROFILE} == core ]] || fail 'default profile is not core'
  for package in "${games[@]}" "${media[@]}"; do
    ! array_contains "${package}" "${PKGS_OFFICIAL[@]}" \
      || fail "core official set includes ${package}"
  done
  for package in "${games_aur[@]}" makemkv; do
    ! array_contains "${package}" "${PKGS_AUR[@]}" \
      || fail "core AUR set includes ${package}"
  done
  for package in rustup chromium code gcc clang freerdp libsecret qemu-user-static qemu-user-static-binfmt uv go jdk-openjdk cockpit; do
    array_contains "${package}" "${PKGS_OFFICIAL[@]}" \
      || fail "core official set omits ${package}"
  done
  for package in google-chrome powershell-bin android-studio crush-bin; do
    array_contains "${package}" "${PKGS_AUR[@]}" \
      || fail "core AUR set omits ${package}"
  done
  # Packages game-packages publishes come from it (AUR only as the off-LAN
  # fallback), never from the plain AUR list.
  local entry repo_names=()
  for entry in "${GAME_REPO_PKGS[@]}"; do repo_names+=("${entry%%|*}"); done
  [[ ${repo_names[*]} == 'balun-bin carryout-bin crossdock-bin transom-bin tributary-bin' ]] \
    || fail "core game-packages set is ${repo_names[*]}"
  for entry in "${GAME_REPO_PKGS_CORE[@]}" "${GAME_REPO_PKGS_FULL[@]}"; do
    ! array_contains "${entry%%|*}" "${PKGS_AUR_CORE[@]}" "${PKGS_AUR_FULL[@]}" \
      && ! array_contains "${entry#*|}" "${PKGS_AUR_CORE[@]}" "${PKGS_AUR_FULL[@]}" \
      || fail "${entry} is still in a plain AUR list"
  done
  for package in "${games_repo[@]}"; do
    ! array_contains "${package}" "${repo_names[@]}" || fail "core installs game ${package}"
  done
  # rasdaemon is AUR-only on Arch: installed in the AUR phase and enabled
  # after it, never with the official set or the pre-AUR services.
  array_contains rasdaemon "${PKGS_AUR[@]}" && ! array_contains rasdaemon "${PKGS_OFFICIAL[@]}" \
    && ! array_contains rasdaemon.service "${SERVICES[@]}" || fail 'rasdaemon must come from the AUR on Arch'
  awk '/^  yay -S --needed "\$\{MISSING_PKGS\[@\]\}"$/ { aur = NR }
       /^  sudo systemctl enable rasdaemon\.service / { if (aur) enabled = NR }
       END { exit !enabled }' "${SCRIPT}" || fail 'rasdaemon.service is not enabled after the AUR phase'
  # mstflint is AUR-only on Arch (not in core/extra).
  array_contains mstflint "${PKGS_AUR[@]}" || fail 'core does not install mstflint (Mellanox firmware tools)'
  for package in "${OPENCODE_PKGS[@]}"; do
    ! array_contains "${package}" "${PKGS_OFFICIAL[@]}" "${PKGS_AUR[@]}" \
      || fail "core set still requests ${package}"
  done
  select_profile full
  for package in "${games[@]}" "${media[@]}" rustup chromium; do
    array_contains "${package}" "${PKGS_OFFICIAL[@]}" \
      || fail "full official set omits ${package}"
  done
  # Lutris and Node.js/npm are retired: in no profile's official or AUR set.
  for package in lutris nodejs npm; do
    ! array_contains "${package}" "${PKGS_OFFICIAL[@]}" "${PKGS_AUR[@]}" \
      || fail "full still installs the retired ${package}"
  done
  for package in "${games_aur[@]}" makemkv; do
    array_contains "${package}" "${PKGS_AUR[@]}" \
      || fail "full AUR set omits ${package}"
  done
  repo_names=()
  for entry in "${GAME_REPO_PKGS[@]}"; do repo_names+=("${entry%%|*}"); done
  for package in "${games_repo[@]}" balun-bin transom-bin tributary-bin crossdock-bin carryout-bin; do
    array_contains "${package}" "${repo_names[@]}" || fail "full game-packages set omits ${package}"
  done
  array_contains 'cro-mag-rally-net-bin|cro-mag-rally-net' "${GAME_REPO_PKGS[@]}" \
    || fail "Cro-Mag Rally is not jm2's fork with the AUR build as fallback"
  select_profile full
  [[ ${#PKGS_OFFICIAL[@]} == $(( ${#PKGS_OFFICIAL_CORE[@]} + ${#PKGS_OFFICIAL_FULL[@]} )) ]] \
    || fail 'select_profile is not idempotent'
  for package in rust rust-analyzer r8152-dkms; do
    ! array_contains "${package}" "${PKGS_OFFICIAL[@]}" "${PKGS_AUR[@]}" \
      || fail "a profile still requests ${package}"
  done
  # The in-kernel r8152 is used; the out-of-tree DKMS driver stays retired.
  ! grep -qi r8152-dkms "${SCRIPT}" || fail 'Arch setup still references r8152-dkms'
)

test_managed_files_are_applied() (
  load_helpers
  local entry owner src dst mode flag
  select_profile full
  for entry in "${MANAGED_FILES[@]}"; do
    IFS='|' read -r owner src dst mode <<<"${entry}"
    flag=''
    [[ ${owner} == root ]] && flag='-s '
    dst=${dst/#"${HOME}"/'"${HOME}'}
    [[ ${dst} == '"${HOME}'* ]] && dst+='"'
    [[ ${mode} == 0644 ]] && mode='' || mode=" ${mode}"
    awk -v want="put_file ${flag}\"\${FILES}/${src}\" ${dst}${mode}" \
      '{ line = $0; sub(/^ +/, "", line); gsub(/  +/, " ", line) } line == want { found = 1 } END { exit !found }' \
      "${SCRIPT}" || fail "managed file ${src} has no matching apply-time put_file"
  done
)

# Dry-run must not reach sudo, the network, pacman, yay or rustup, and must not
# write anything, even on a non-Arch host.
test_dry_run_is_offline() {
  local shims=${TEST_ROOT}/shims home=${TEST_ROOT}/home log=${TEST_ROOT}/calls profile
  local name output before after
  mkdir -p "${shims}" "${home}"
  : >"${log}"
  for name in sudo pacman pacman-conf curl wget git yay makepkg rustup systemctl \
              dracut grub-mkconfig locale-gen dconf install ln cp; do
    printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 97\n' "${name}" "${log}" >"${shims}/${name}"
    chmod +x "${shims}/${name}"
  done
  before=$(find "${home}" "${REPO_ROOT}" -newer "${log}" -print 2>/dev/null | sort)
  for profile in core full; do
    output=$(HOME=${home} PATH=${shims}:${PATH} "${SCRIPT}" --dry-run --profile "${profile}") \
      || fail "dry-run ${profile} failed"
    [[ ${output} == "Profile: ${profile}; mode: dry-run"* ]] \
      || fail "dry-run ${profile} did not announce its profile"
    if [[ ${profile} == core ]]; then
      ! grep -Eq '^  (steam|bugdom|makemkv)$' <<<"${output}" \
        || fail 'core dry-run plans game/media packages'
    else
      grep -Eq '^  steam$' <<<"${output}" || fail 'full dry-run omits steam'
      grep -Fq 'enable [multilib]' <<<"${output}" || fail 'full dry-run omits [multilib]'
    fi
    ! grep -Eq '^  (lutris|nodejs|npm)$' <<<"${output}" || fail "${profile} dry-run installs retired lutris/nodejs/npm"
    grep -Fq 'the lutris package (~/Games and its settings stay)' <<<"${output}" \
      || fail "${profile} dry-run does not announce the Lutris removal"
    grep -Fq 'Node.js/npm (with unused dependencies)' <<<"${output}" \
      || fail "${profile} dry-run does not announce the Node.js/npm removal"
    grep -Eq '^  rustup$' <<<"${output}" || fail "${profile} dry-run omits rustup"
  done
  output=$(HOME=${home} PATH=${shims}:${PATH} "${SCRIPT}" --dry-run --no-upgrade) \
    || fail 'dry-run --no-upgrade failed'
  [[ ${output} == *'--no-upgrade: skip pacman -Syu'* ]] || fail 'dry-run ignores --no-upgrade'
  [[ ! -s ${log} ]] || fail "dry-run invoked commands: $(<"${log}")"
  after=$(find "${home}" "${REPO_ROOT}" -newer "${log}" -print 2>/dev/null | sort)
  [[ ${before} == "${after}" ]] || fail 'dry-run wrote files'
}

test_check_exit_codes() (
  load_helpers
  local installed rc output
  pacman-conf() { [[ $1 == --repo-list ]] && printf 'core\nextra\nmultilib\n'; }
  vercmp() { printf '1\n'; }
  systemctl() { return 0; }
  check_managed_file() { report CURRENT "$3"; }
  check_system_state() { report CURRENT 'system state'; }
  # The security checks render files under ${FILES}, which resolves to a
  # /dev/fd path inside load_helpers; they are covered by their own tests.
  check_security_state() { report CURRENT 'security state'; }
  # The rendered Freon keyfile reads the host's sensors; covered by the
  # workstation helper tests.
  freon_sensors_current() { return 0; }
  rtl_usb_fw_current() { return 0; }
  rtl_usb_fw_distro() { return 1; }
  # The default-browser check reads the host's gio and launchers (CI runners
  # ship Chrome); covered by the workstation helper tests.
  default_browser_status() { printf 'CURRENT default browser %s\n' "${DEFAULT_BROWSER}"; }
  RUSTUP_HOME=${TEST_ROOT}/rustup
  mkdir -p "${RUSTUP_HOME}/toolchains/${RUST_TOOLCHAIN}/lib/rustlib"
  printf 'default_toolchain = "stable-x86_64-unknown-linux-gnu"\n' >"${RUSTUP_HOME}/settings.toml"
  printf 'rustc-x86_64\nrustfmt-preview-x86_64\nclippy-preview-x86_64\nrust-analyzer-preview-x86_64\n' \
    >"${RUSTUP_HOME}/toolchains/${RUST_TOOLCHAIN}/lib/rustlib/components"
  # Native self-updating AI tools live under a fixture home and install root.
  HOME=${TEST_ROOT}/check-home
  ANTIGRAVITY_INSTALL_DIR=${TEST_ROOT}/check-Antigravity
  mkdir -p "${HOME}/.local/bin" "${ANTIGRAVITY_INSTALL_DIR}"
  local tool
  for tool in "${ANTIGRAVITY_INSTALL_DIR}/Antigravity.AppImage" \
      "${HOME}/.local/bin/agy" "${HOME}/.local/bin/claude" "${HOME}/.local/bin/codex"; do
    printf '#!/bin/sh\n' >"${tool}"
    chmod 0755 "${tool}"
  done
  goose_desktop=0
  # shellcheck disable=SC2034 # read by goose_leftovers
  GOOSE_DESKTOP_MARKER=${TEST_ROOT}/check-state/goose-desktop.release
  flatpak() {
    [[ $1 == info && $2 == --system && $3 == "${GOOSE_DESKTOP_FLATPAK}" ]] \
      || fail "unexpected flatpak query: $*"
    (( goose_desktop ))
  }
  installed=' '
  switchworks=1
  # game-packages is configured (crossdock was unreachable at the last
  # network change) and its packages are installed from it.
  game_packages_key_trusted() { return 0; }
  pacman_conf_has_game_packages_include() { return 0; }
  GAME_PACKAGES_CONF=${TEST_ROOT}/check-game-packages.conf
  : >"${GAME_PACKAGES_CONF}"
  game_installed=' balun-bin carryout-bin crossdock-bin transom-bin tributary-bin '
  pacman() {
    case $1 in
      -Sg) return 0 ;;
      # Switchworks comes from its GitHub release, not the package lists.
      -Q) if [[ ${game_installed} == *" $2 "* ]]; then printf '%s 1.0-1\n' "$2"; return 0; fi
          if [[ $2 == switchworks ]]; then
            (( switchworks )) && printf 'switchworks 0.1.7-1\n' && return 0
            return 1
          fi
          [[ ${installed} == *" $2 "* ]] && printf '%s 2.1.0-1\n' "$2" && return 0; return 1 ;;
      -T) shift; local p; for p in "$@"; do [[ ${p} == steam ]] && printf '%s\n' "${p}"; done
          [[ ${missing:-0} == 1 ]] && printf 'zed\n'; return 0 ;;
    esac
    return 1
  }
  missing=0
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 0 ]] || fail "converged core check exited ${rc}: ${output}"
  switchworks=0
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'switchworks: not installed (GitHub release package)'* ]] \
    || fail "check did not flag a missing Switchworks (${rc})"
  switchworks=1
  missing=1
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'DRIFT    official package zed'* ]] \
    || fail "core check did not report missing zed with exit 2 (${rc})"
  missing=0
  installed=' rust mkinitcpio '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'distro Rust: rust installed'* && ${output} == *mkinitcpio* ]] \
    || fail 'check did not flag distro Rust / mkinitcpio'
  installed=' claude-code '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'claude-code: installed (replaced by a self-updating native install)'* ]] \
    || fail 'check did not flag the retired claude-code package'
  installed=' lutris '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'lutris: installed (Lutris is retired)'* ]] \
    || fail 'check did not flag the retired lutris package'
  installed=' npm nodejs '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'npm: installed (Node.js/npm is retired)'* \
     && ${output} == *'nodejs: installed (Node.js/npm is retired)'* ]] \
    || fail 'check did not flag retired npm/nodejs packages'
  rm -f -- "${HOME}/.local/bin/claude"
  installed=' '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'native claude: missing'* ]] \
    || fail 'check did not flag a missing native claude'
  printf '#!/bin/sh\n' >"${HOME}/.local/bin/claude"
  chmod 0755 "${HOME}/.local/bin/claude"
  # OpenCode (package or upstream-installer copy) is drift, and so is anything
  # left of the retired goose CLI or desktop app.
  installed=' opencode '
  mkdir -p "${HOME}/.opencode/bin"
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'opencode: installed (OpenCode is replaced by Crush)'* \
     && ${output} == *'.opencode/bin: native OpenCode install'* ]] \
    || fail 'check did not flag the retired OpenCode package and native copy'
  installed=' '
  rm -rf -- "${HOME}/.opencode"
  printf '#!/bin/sh\n' >"${HOME}/.local/bin/goose"
  chmod 0755 "${HOME}/.local/bin/goose"
  goose_desktop=1
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *"goose: ${HOME}/.local/bin/goose installed (goose is retired)"* \
     && ${output} == *'goose: io.github.block.Goose Flatpak installed (goose is retired)'* ]] \
    || fail "check did not flag the retired goose CLI and desktop app: ${output}"
  [[ ${output} != *'native goose'* ]] || fail 'check still expects a native goose'
  rm -f -- "${HOME}/.local/bin/goose"
  goose_desktop=0
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 0 ]] || fail "check without goose exited ${rc}: ${output}"
  # A package installed from neither the repository nor the AUR is drift.
  game_installed=' balun-bin carryout-bin crossdock-bin transom-bin '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'DRIFT    game-packages package tributary-bin: not installed'* ]] \
    || fail 'a missing game-packages package was not drift'
  game_installed=' balun-bin carryout-bin crossdock-bin transom-bin tributary-bin '
  PROFILE=full; select_profile full
  # The differently named AUR build of jm2's Cro-Mag Rally is a note: a run
  # that reaches the LAN replaces it with the repository package.
  game_installed+='bugdom bugdom2 dxvk-bin mightymike nanosaur nanosaur2 ottomatic steamcmd '
  installed=' cro-mag-rally-net '
  output=$(run_check) || true
  [[ ${output} == *'NOTE     cro-mag-rally-net: AUR fallback for game-packages cro-mag-rally-net-bin'* \
     && ${output} != *'DRIFT    game-packages package'* ]] \
    || fail "the AUR Cro-Mag Rally fallback was not a note: ${output}"
  installed=' '
  rc=0; output=$(run_check) || rc=$?
  [[ ${rc} == 2 && ${output} == *'official package steam: not installed'* ]] \
    || fail 'full check did not report missing steam'
  pacman-conf() { [[ $1 == --repo-list ]] && printf 'core\nextra\n'; }
  output=$(run_check) || true
  [[ ${output} == *'[multilib]: disabled'* ]] || fail 'full check ignores disabled [multilib]'
  PROFILE=core; select_profile core
  output=$(run_check) || true
  [[ ${output} == *'[multilib]: not required'* ]] || fail 'core check requires [multilib]'
)

test_rust_transition() (
  load_helpers
  local calls=${TEST_ROOT}/rust-calls installed=' rust rust-src '
  : >"${calls}"
  # pacman -Q also answers for a package that only provides the name, as
  # rustup provides rust, rust-src, rust-musl, rust-wasm, lib32-rust-libs and
  # rust-analyzer.
  pacman() {
    [[ $1 == -Q ]] || return 97
    if [[ ${installed} == *" $2 "* ]]; then
      printf '%s 1.0-1\n' "$2"
    elif [[ ${installed} == *' rustup '* && ' rust rust-src rust-musl rust-wasm lib32-rust-libs rust-analyzer ' == *" $2 "* ]]; then
      printf 'rustup 1.29.3-1\n'
    else
      return 1
    fi
  }
  sudo() {
    printf '%s\n' "$*" >>"${calls}"
    case $* in
      'pacman -Rdd --noconfirm rust rust-src') installed=' ' ;;
      'pacman -S --needed --noconfirm rustup') installed=' rustup ' ;;
      *) fail "unexpected sudo call: $*" ;;
    esac
  }
  transition_rust_to_rustup_arch >/dev/null
  [[ $(<"${calls}") == $'pacman -Rdd --noconfirm rust rust-src\npacman -S --needed --noconfirm rustup' ]] \
    || fail "unexpected Rust transition: $(<"${calls}")"
  : >"${calls}"
  transition_rust_to_rustup_arch >/dev/null
  [[ ! -s ${calls} ]] || fail "Rust transition is not idempotent (rustup's provides read as distro Rust): $(<"${calls}")"
)

# NO_UPGRADE and RUSTUP_HOME are read by the dynamically sourced helpers.
# shellcheck disable=SC2034
test_rustup_toolchain() (
  load_helpers
  local calls=${TEST_ROOT}/rustup-calls
  RUSTUP_HOME=${TEST_ROOT}/rustup-apply
  : >"${calls}"
  rustup() {
    printf '%s\n' "$*" >>"${calls}"
    local tc=${RUSTUP_HOME}/toolchains/${RUST_TOOLCHAIN}
    case $1 in
      toolchain) mkdir -p "${tc}/lib/rustlib"; touch "${tc}/lib/rustlib/components" ;;
      component) shift 3; printf '%s-preview\n' "$@" >>"${tc}/lib/rustlib/components" ;;
      default) printf 'default_toolchain = "%s"\n' "$2" >"${RUSTUP_HOME}/settings.toml" ;;
    esac
  }
  NO_UPGRADE=0
  configure_rustup_toolchain >/dev/null
  [[ $(<"${calls}") == $'toolchain install stable --profile minimal --no-self-update\ncomponent add --toolchain stable rustfmt clippy rust-analyzer\ndefault stable' ]] \
    || fail "unexpected rustup bootstrap: $(<"${calls}")"
  : >"${calls}"
  NO_UPGRADE=1
  configure_rustup_toolchain >/dev/null
  [[ ! -s ${calls} ]] || fail "--no-upgrade rerun still called rustup: $(<"${calls}")"
  NO_UPGRADE=0
  printf 'default_toolchain = "nightly-x86_64-unknown-linux-gnu"\n' >"${RUSTUP_HOME}/settings.toml"
  configure_rustup_toolchain >/dev/null
  [[ $(<"${calls}") == 'toolchain install stable --profile minimal --no-self-update' ]] \
    || fail "an existing non-stable default was changed: $(<"${calls}")"
)

test_no_upgrade_sync_dbs() (
  load_helpers
  local db=${TEST_ROOT}/pacman-db
  mkdir -p "${db}/sync"
  pacman-conf() {
    case $1 in
      DBPath) printf '%s/\n' "${db}" ;;
      --repo-list) printf 'core\nextra\nmultilib\n' ;;
    esac
  }
  printf 'x' >"${db}/sync/core.db"
  printf 'x' >"${db}/sync/extra.db"
  ! sync_dbs_present || fail 'missing multilib.db was accepted'
  printf 'x' >"${db}/sync/multilib.db"
  sync_dbs_present || fail 'complete sync databases were rejected'
)

# The rendered security configs must be deterministic: apply installs them and
# --check compares against the same rendering.
test_security_renders() (
  load_helpers
  local base=${REPO_ROOT}/files/etc/clamav/clamd.conf
  local out_core out_full
  local out1 out2
  out1=$(render_clamd_config "${base}" /home/alice/Downloads /home/bob/Downloads)
  out2=$(render_clamd_config "${base}" /home/alice/Downloads /home/bob/Downloads)
  [[ ${out1} == "${out2}" ]] || fail 'render_clamd_config is not deterministic'
  cmp -s <(cat -- "${base}") <(printf '%s\n' "${out1}" | head -n "$(wc -l <"${base}")") \
    || fail 'render_clamd_config does not start with the checked-in base'
  grep -Fxq 'OnAccessIncludePath /home/alice/Downloads' <<<"${out1}" \
    || fail 'render_clamd_config omits the first Downloads include'
  grep -Fxq 'OnAccessIncludePath /home/bob/Downloads' <<<"${out1}" \
    || fail 'render_clamd_config omits the second Downloads include'

  select_profile core
  out_core=$(render_lan_zone "${FIREWALL_LAN_SERVICES[@]}")
  # firewalld puts each packet in exactly one zone: without ssh here, LAN
  # peers would be rejected instead of falling through to the default zone.
  grep -Fq '<service name="ssh"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits ssh (LAN peers would be rejected)'
  # WAN-facing default zone: SSH and Plex's main port only, never Plex's
  # LAN discovery/DLNA ports.
  local wan_zone=${REPO_ROOT}/files/etc/firewalld/zones/workstation.xml
  grep -Fq '<service name="plex-remote"/>' "${wan_zone}" \
    || fail 'default zone omits Plex Remote Access'
  ! grep -Fq '<service name="plexmediaserver"/>' "${wan_zone}" \
    || fail 'default zone exposes Plex discovery ports to the WAN'
  # Hand-run servers on these hosts open in every profile.
  for item in lancache nfs mountd rpc-bind samba; do
    grep -Fq "<service name=\"${item}\"/>" <<<"${out_core}" \
      || fail "core LAN zone omits ${item}"
  done
  # Arch hosts run the media servers by hand, so every profile opens them.
  for item in plexmediaserver navidrome owntone transmission iperf3; do
    grep -Fq "<service name=\"${item}\"/>" <<<"${out_core}" \
      || fail "Arch core LAN zone omits ${item}"
  done
  grep -Fq '<service name="cockpit"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits cockpit'
  # Balun (core) discovers tuners by broadcast; their replies need this.
  grep -Fq '<service name="hdhomerun-discovery"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits HDHomeRun discovery replies (Balun)'
  grep -Fq '<service name="jellyfin-discovery"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits Jellyfin discovery replies (Tributary)'
  # LAN peers reaching a host over IPv6 must land in this zone too, or every
  # LAN service rejects them from the default zone.
  for item in fd58:f926:7f80:d778::/64 fe80::/10; do
    grep -Fq "<source address=\"${item}\"/>" <<<"${out_core}" \
      || fail "LAN zone omits the IPv6 source ${item}"
  done
  ! grep -Fq 'hdhomerun' "${wan_zone}" \
    || fail 'default zone admits HDHomeRun discovery replies from the WAN'
  grep -Fq '<service name="rdp"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits rdp (GNOME Remote Desktop)'
  grep -Fq '<service name="ipp-client"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits printer discovery'
  grep -Fq '<service name="mdns"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits mdns'
  ! grep -Fq '<service name="steam-streaming"/>' <<<"${out_core}" \
    || fail 'core LAN zone opens Steam streaming'
  grep -Fq '<source address="192.168.0.0/23"/>' <<<"${out_core}" \
    || fail 'LAN zone omits the LAN source'
  grep -Fq '<source address="192.168.2.0/23"/>' <<<"${out_core}" \
    || fail 'LAN zone omits the SD-WAN source'
  select_profile full
  out_full=$(render_lan_zone "${FIREWALL_LAN_SERVICES[@]}")
  grep -Fq '<service name="steam-streaming"/>' <<<"${out_full}" \
    || fail 'full LAN zone omits Steam streaming'
  # Cro-Mag Rally is the networked game full installs; core installs none.
  grep -Fq '<service name="game-cro-mag-rally"/>' <<<"${out_full}" \
    || fail 'full LAN zone omits Cro-Mag Rally'
  ! grep -Fq '<service name="game-' <<<"${out_core}" \
    || fail 'core LAN zone opens a game service'
  # The games profile's policy lists every game service definition.
  # shellcheck disable=SC2034 # read by the sourced game_firewall_services
  FILES=${REPO_ROOT}/files
  local -a services
  local policy service
  mapfile -t services < <(game_firewall_services)
  (( ${#services[@]} > 1 )) || fail 'no game firewalld service definitions found'
  array_contains game-cro-mag-rally "${services[@]}" \
    || fail 'game service list omits Cro-Mag Rally'
  for service in "${FIREWALL_LAN_SERVICES[@]}"; do
    [[ ${service} != game-* ]] || array_contains "${service}" "${services[@]}" \
      || fail "full LAN zone names ${service}, which has no definition"
  done
  policy=$(render_games_policy "${services[@]}")
  [[ ${policy} == "$(render_games_policy "${services[@]}")" ]] \
    || fail 'render_games_policy is not deterministic'
  grep -Fq '<ingress-zone name="workstation-lan"/>' <<<"${policy}" \
    || fail 'games policy is not bound to the workstation-lan sources'
  grep -Fq '<egress-zone name="HOST"/>' <<<"${policy}" \
    || fail 'games policy does not target this host'
  for service in "${services[@]}"; do
    grep -Fq "<service name=\"${service}\"/>" <<<"${policy}" \
      || fail "games policy omits ${service}"
  done
  # The games profiles' policy adds Steam streaming for the Steam client they
  # install.
  local -a games_services
  mapfile -t games_services < <(games_policy_services)
  [[ ${games_services[*]} == "$(printf '%s\n' "${services[@]}" steam-streaming | LC_ALL=C sort | paste -sd ' ')" ]] \
    || fail 'games policy services are the game services plus steam-streaming, sorted'
  grep -Fq '<service name="steam-streaming"/>' <<<"$(render_games_policy "${games_services[@]}")" \
    || fail 'rendered games policy omits steam-streaming'
)

test_clamav_db_bootstrap() (
  load_helpers
  local db=${TEST_ROOT}/clamav-db calls=${TEST_ROOT}/clamav-calls
  mkdir -p "${db}"
  : >"${calls}"
  systemctl() { return 1; }
  sudo() {
    printf 'sudo %s\n' "$*" >>"${calls}"
    [[ $1 == freshclam ]] && touch "${db}/main.cld" "${db}/daily.cld"
    return 0
  }
  bootstrap_clamav_db "${db}" >/dev/null
  [[ $(<"${calls}") == 'sudo freshclam' ]] \
    || fail "unexpected Arch bootstrap calls: $(<"${calls}")"
  : >"${calls}"
  bootstrap_clamav_db "${db}" >/dev/null
  [[ ! -s ${calls} ]] || fail 'bootstrap re-ran with the database present'
  # The freshclam daemon holds the update lock and must be stopped first.
  rm -f "${db}"/main.cld "${db}"/daily.cld
  : >"${calls}"
  systemctl() { [[ $1 == is-active && $3 == clamav-freshclam.service ]] && return 0; return 1; }
  bootstrap_clamav_db "${db}" >/dev/null
  grep -qx 'sudo systemctl stop clamav-freshclam.service' "${calls}" \
    || fail 'bootstrap did not stop the running freshclam daemon'
  grep -qx 'sudo freshclam' "${calls}" \
    || fail 'bootstrap did not run freshclam after stopping the daemon'
)

test_ensure_started_unit() (
  load_helpers
  local calls=${TEST_ROOT}/ensure-calls active=1
  : >"${calls}"
  systemctl() {
    case $1 in
      is-active) return "${active}" ;;
      start|restart) active=0; return 0 ;;
    esac
    return 0
  }
  sudo() {
    printf '%s\n' "$*" >>"${calls}"
    # Run the (mocked) privileged command so start/restart flips the state.
    systemctl $2
    return 0
  }
  ensure_started_unit clamav-daemon.service 0 >/dev/null
  [[ $(<"${calls}") == 'systemctl start clamav-daemon.service' ]] \
    || fail 'an inactive unit was not started'
  : >"${calls}"
  active=0
  ensure_started_unit clamav-daemon.service 0 >/dev/null
  [[ ! -s ${calls} ]] || fail 'an unchanged active unit was touched'
  ensure_started_unit clamav-daemon.service 1 >/dev/null
  [[ $(<"${calls}") == 'systemctl restart clamav-daemon.service' ]] \
    || fail 'a changed active unit was not restarted'
)

test_wazuh_manager_gating() (
  load_helpers
  local conf=${TEST_ROOT}/wazuh-ossec.conf calls=${TEST_ROOT}/wazuh-calls
  cat >"${conf}" <<'EOF'
<ossec_config>
  <client>
    <server>
      <address>0.0.0.0</address>
      <port>1514</port>
    </server>
  </client>
</ossec_config>
EOF
# shellcheck disable=SC2034  # read by the sourced helpers
  WAZUH_MANAGER=wazuh.lan
# shellcheck disable=SC2034  # read by the sourced helpers
  WORK_DIR=${TEST_ROOT}
  put_file() {
    [[ $1 == -s ]] && shift
    cp -- "$1" "$2"
    # shellcheck disable=SC2034
    PUT_FILE_CHANGED=1
  }
  configure_wazuh_agent "${conf}" >/dev/null
  grep -Fq '<address>wazuh.lan</address>' "${conf}" \
    || fail 'the manager address did not land in ossec.conf'
  grep -Fq '<location>/var/log/audit/audit.log</location>' "${conf}" \
    || fail 'audit log collection was not appended'
  grep -Fq '<log_format>journald</log_format>' "${conf}" \
    || fail 'journald collection was not appended'
  grep -Fq '<filter field="_SYSTEMD_UNIT">^(clamav-clamonacc|clamav-media-scan|rasdaemon)\.service$</filter>' "${conf}" \
    || fail 'the ClamAV and rasdaemon units are not collected'
  [[ $(tail -n 1 "${conf}") == '</ossec_config>' ]] \
    || fail 'the appended stanzas broke the ossec.conf structure'
  cp -- "${conf}" "${conf}.first"
  configure_wazuh_agent "${conf}" >/dev/null
  cmp -s "${conf}" "${conf}.first" \
    || fail 'configure_wazuh_agent is not idempotent'

  : >"${calls}"
  systemctl() { return 0; }
  sudo() { printf '%s\n' "$*" >>"${calls}"; }
  # configure_wazuh_agent rewrote ossec.conf (the put_file stub always
  # reports a change) and the agent was running, so it is restarted.
  wazuh_service_action >/dev/null
  [[ $(<"${calls}") == $'systemctl enable --now wazuh-agent\nsystemctl restart wazuh-agent' ]] \
    || fail "a changed config did not restart the running wazuh-agent (got: $(<"${calls}"))"
  : >"${calls}"
# shellcheck disable=SC2034  # read by the sourced wazuh_service_action
  WAZUH_CONF_CHANGED=0
  wazuh_service_action >/dev/null
  [[ $(<"${calls}") == 'systemctl enable --now wazuh-agent' ]] \
    || fail 'a configured manager did not enable+start wazuh-agent, or restarted it without a config change'
  : >"${calls}"
# shellcheck disable=SC2034  # read by the sourced helpers
  WAZUH_MANAGER=
  systemctl() {
    [[ $1 == is-active ]] && return 1
    [[ $1 == is-enabled ]] && return 0
    return 0
  }
  wazuh_service_action >/dev/null
  [[ $(<"${calls}") == 'systemctl disable --now wazuh-agent' ]] \
    || fail 'a missing manager did not disable an enabled wazuh-agent'
)

# The LAN game-packages repository is in every profile, pinned to crossdock's key,
# and listed in pacman only while crossdock answers.
test_game_packages_repo() (
  load_helpers
  local entry found=0 conf=${TEST_ROOT}/gp/game-packages.conf served=${TEST_ROOT}/gp/served
  local toggle=${REPO_ROOT}/files/usr/local/libexec/game-packages-repo port pid
  export GAME_PACKAGES_LOCK=${TEST_ROOT}/gp/lock
  for entry in "${MANAGED_FILES[@]}"; do
    [[ ${entry} == *game-packages-repo* ]] && found=1
  done
  (( found )) || fail 'core does not manage the game-packages toggle'
  # shellcheck disable=SC2034 # read by the sourced game_packages_key_fpr
  GAME_PACKAGES_KEY=${REPO_ROOT}/files/keys/game-packages.asc
  [[ $(game_packages_key_fpr) == "${GAME_PACKAGES_KEY_FPR}" ]] \
    || fail 'files/keys/game-packages.asc is not the pinned crossdock key'

  printf '[options]\n[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"${TEST_ROOT}/pacman.conf"
  ! pacman_conf_has_game_packages_include "${TEST_ROOT}/pacman.conf" || fail 'Include found where absent'
  printf '%s\n' "${GAME_PACKAGES_INCLUDE}" >>"${TEST_ROOT}/pacman.conf"
  pacman_conf_has_game_packages_include "${TEST_ROOT}/pacman.conf" || fail 'Include line not found'

  # Unreachable: an empty file, which pacman accepts as an Include.
  mkdir -p "${served}/arch"
  GAME_PACKAGES_CONF=${conf} GAME_PACKAGES_BASE=http://127.0.0.1:9/arch "${toggle}"
  [[ -f ${conf} && ! -s ${conf} ]] || fail 'unreachable crossdock did not leave an empty include file'
  # Reachable (a local server with the database and its signature).
  : >"${served}/arch/game-packages.db"
  : >"${served}/arch/game-packages.db.sig"
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  python3 -m http.server -b 127.0.0.1 -d "${served}" "${port}" >/dev/null 2>&1 &
  pid=$!
  for _ in $(seq 50); do curl -fsI "http://127.0.0.1:${port}/arch/game-packages.db" >/dev/null 2>&1 && break; sleep 0.1; done
  GAME_PACKAGES_CONF=${conf} GAME_PACKAGES_BASE=http://127.0.0.1:${port}/arch "${toggle}"
  grep -qx '\[game-packages\]' "${conf}" && grep -qx 'SigLevel = Required DatabaseRequired PackageOptional' "${conf}" \
    || { kill "${pid}"; fail 'reachable crossdock did not enable [game-packages]'; }
  # A database without its signature counts as unreachable.
  rm -f -- "${served}/arch/game-packages.db.sig"
  GAME_PACKAGES_CONF=${conf} GAME_PACKAGES_BASE=http://127.0.0.1:${port}/arch "${toggle}"
  kill "${pid}"
  [[ ! -s ${conf} ]] || fail 'an unsigned database enabled [game-packages]'
  [[ $("${toggle}" --section) == *'SigLevel = Required DatabaseRequired PackageOptional'* ]] \
    || fail '--section does not print the enabled section'
  # A second primary key in the vendored file is refused.
  install -d -m 0700 "${TEST_ROOT}/gp/gnupg"
  GAME_PACKAGES_KEY=${TEST_ROOT}/gp/two.asc
  { cat "${REPO_ROOT}/files/keys/game-packages.asc"; gpg --batch --quiet --homedir "${TEST_ROOT}/gp/gnupg" --passphrase '' \
      --quick-gen-key 'other <other@example.invalid>' ed25519 sign never >/dev/null 2>&1 \
    && gpg --batch --homedir "${TEST_ROOT}/gp/gnupg" --armor --export other@example.invalid; } >"${GAME_PACKAGES_KEY}"
  [[ $(game_packages_key_fpr) != "${GAME_PACKAGES_KEY_FPR}" ]] || fail 'a key file with two primary keys was accepted'
)

test_argument_parsing
printf 'PASS Arch argument parsing and usage errors\n'
test_game_packages_repo

# Packages game-packages publishes install from it while crossdock answers
# (replacing a differently named AUR build), and fall back to the AUR off it
# or while the repository does not publish them.
test_game_repo_install() (
  load_helpers
  select_profile full
  local calls=${TEST_ROOT}/game-repo-calls synced=1 entry
  local -A have=([balun-bin]=1 [cro-mag-rally-net]=1) published=()
  for entry in "${GAME_REPO_PKGS[@]}"; do published[${entry%%|*}]=1; done
  game_packages_repo_synced() { (( synced )); }
  pacman() {
    case $1 in
      -Q) if [[ -n ${have[$2]:-} ]]; then printf '%s 1.0-1\n' "$2"
          # The repository build provides the AUR name it replaces.
          elif [[ $2 == cro-mag-rally-net && -n ${have[cro-mag-rally-net-bin]:-} ]]; then printf 'cro-mag-rally-net-bin 1.0-1\n'
          else return 1; fi ;;
      -Si) [[ $2 == game-packages/* && -n ${published[${2#game-packages/}]:-} ]] ;;
      *) return 97 ;;
    esac
  }
  sudo() {
    printf '%s\n' "$*" >>"${calls}"
    [[ $1 == pacman ]] || fail "unexpected privileged command: $*"
    case $2 in
      -Rns) shift 3; local p; for p in "$@"; do unset "have[${p}]"; done ;;
      -S) shift 4; local p; for p in "$@"; do have[${p}]=1; done ;;
    esac
  }
  : >"${calls}"
  install_game_repo_pkgs >/dev/null
  [[ $(sed -n 1p "${calls}") == 'pacman -Rns --noconfirm cro-mag-rally-net' ]] \
    || fail "the AUR Cro-Mag Rally was not removed for its repository successor: $(cat "${calls}")"
  [[ $(sed -n 2p "${calls}") == 'pacman -S --needed --noconfirm balun-bin carryout-bin crossdock-bin transom-bin tributary-bin bugdom bugdom2 cro-mag-rally-net-bin dxvk-bin mightymike nanosaur nanosaur2 ottomatic steamcmd' ]] \
    || fail "game-packages packages were not installed from the repository: $(cat "${calls}")"
  (( ${#GAME_REPO_AUR_FALLBACK[@]} == 0 )) || fail 'a reachable repository left AUR fallbacks'
  # Converged: the repository build answers for the AUR name, which is not
  # installed and so is not removed again.
  : >"${calls}"
  install_game_repo_pkgs >/dev/null
  [[ $(cat "${calls}") != *-Rns* ]] \
    || fail "a repository build's provides read as its AUR predecessor: $(cat "${calls}")"

  # Off the LAN: nothing privileged; every package not yet installed from the
  # repository falls back to its AUR name.
  synced=0; have=([balun-bin]=1 [cro-mag-rally-net]=1); : >"${calls}"
  install_game_repo_pkgs >/dev/null
  [[ ! -s ${calls} ]] || fail "an unreachable repository ran: $(cat "${calls}")"
  [[ ${GAME_REPO_AUR_FALLBACK[*]} == 'carryout-bin crossdock-bin transom-bin tributary-bin bugdom bugdom2 cro-mag-rally-net dxvk-bin mightymike nanosaur nanosaur2 ottomatic steamcmd' ]] \
    || fail "unexpected AUR fallbacks: ${GAME_REPO_AUR_FALLBACK[*]}"

  # Reachable but not (yet) publishing a package: that one falls back to the
  # AUR unless installed; the rest still install from the repository.
  synced=1; have=([balun-bin]=1); unset 'published[transom-bin]'; : >"${calls}"
  install_game_repo_pkgs >/dev/null
  [[ ${GAME_REPO_AUR_FALLBACK[*]} == transom-bin ]] \
    || fail "an unpublished package did not fall back to the AUR: ${GAME_REPO_AUR_FALLBACK[*]}"
  [[ $(cat "${calls}") == *'pacman -S --needed --noconfirm balun-bin carryout-bin crossdock-bin tributary-bin bugdom'* ]] \
    || fail "an unpublished package was requested from game-packages: $(cat "${calls}")"
  have=([balun-bin]=1 [transom-bin]=1); : >"${calls}"
  install_game_repo_pkgs >/dev/null
  (( ${#GAME_REPO_AUR_FALLBACK[@]} == 0 )) || fail 'an installed unpublished package was queued for the AUR'
  published[transom-bin]=1

  # --no-upgrade installs only what neither source has installed.
  # shellcheck disable=SC2034 # read by the sourced install_game_repo_pkgs
  NO_UPGRADE=1
  synced=1; have=([balun-bin]=1 [cro-mag-rally-net]=1 [bugdom]=1); : >"${calls}"
  install_game_repo_pkgs >/dev/null
  [[ $(cat "${calls}") == 'pacman -S --needed --noconfirm carryout-bin crossdock-bin transom-bin tributary-bin bugdom2 dxvk-bin mightymike nanosaur nanosaur2 ottomatic steamcmd' ]] \
    || fail "--no-upgrade touched installed packages: $(cat "${calls}")"
)
# --check compares a root file in a root-only directory (/etc/firewalld,
# /etc/audit) through cached sudo, owner and mode included; without cached
# sudo it is unverified, not drift.
test_check_managed_file_root_only() (
  load_helpers
  local root=${TEST_ROOT}/check-managed out
  mkdir -p "${root}/locked"
  printf 'want\n' >"${root}/src"
  install -m 0644 "${root}/src" "${root}/locked/same"
  install -m 0600 "${root}/src" "${root}/locked/mode"
  chmod 0000 "${root}/locked"
  # sudo opens the locked directory for the one command and reports root
  # ownership, as on a real system.
  sudo() {
    local rc=0
    [[ ${1:-} == -n ]] && shift
    [[ ${SUDO_CACHED:-0} == 1 ]] || return 1
    chmod 0755 "${root}/locked"
    case $1 in
      stat) shift; command stat "$@" | sed -E 's/:[0-9]+:[0-9]+$/:0:0/' || rc=$? ;;
      *) "$@" || rc=$? ;;
    esac
    chmod 0000 "${root}/locked"
    return "${rc}"
  }
  SUDO_CACHED=0
  out=$(check_managed_file root "${root}/src" "${root}/locked/same" 0644 | awk '{ printf "%s ", $1 }')
  [[ ${out} == 'NOTE ' ]] || { chmod 0755 "${root}/locked"; fail "root-only file without sudo: ${out}"; }
  SUDO_CACHED=1
  out=$({ check_managed_file root "${root}/src" "${root}/locked/same" 0644
    check_managed_file root "${root}/src" "${root}/locked/mode" 0644
    check_managed_file root "${root}/src" "${root}/locked/missing" 0644; } | awk '{ printf "%s ", $1 }')
  chmod 0755 "${root}/locked"
  [[ ${out} == 'CURRENT DRIFT DRIFT ' ]] || fail "root-only files with cached sudo: ${out}"
)

# Lutris is retired: an installed package is removed once with pacman -Rns
# (only the package; nothing in the home directory), and a removal that leaves
# it behind fails closed.
test_lutris_retirement() (
  load_helpers
  local db=${TEST_ROOT}/installed-lutris log=${TEST_ROOT}/lutris-calls
  printf 'lutris\n' >"${db}"
  : >"${log}"
  pacman() { [[ $1 == -Q ]] && grep -Fxq -- "$2" "${db}" && printf '%s 0.5.19-1\n' "$2"; }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $1 == pacman && $2 == -Rns ]] && : >"${db}"
  }
  purge_lutris_arch >/dev/null
  [[ $(cat "${log}") == 'pacman -Rns --noconfirm lutris' ]] \
    || fail "unexpected Lutris removal: $(cat "${log}")"
  : >"${log}"
  purge_lutris_arch >/dev/null
  [[ ! -s ${log} ]] || fail 'Lutris removal ran again with Lutris absent'
  printf 'lutris\n' >"${db}"
  sudo() { :; }
  if (purge_lutris_arch) >/dev/null 2>&1; then
    fail 'a Lutris removal that left the package installed did not fail'
  fi
)

# Node.js and npm are retired: installed packages (including LTS streams) are
# removed once with pacman -Rns (taking unused dependencies with them).
test_nodejs_retirement() (
  load_helpers
  local db=${TEST_ROOT}/installed-nodejs log=${TEST_ROOT}/nodejs-calls
  printf 'npm\nnodejs-lts-jod\n' >"${db}"
  : >"${log}"
  pacman() { [[ $1 == -Q ]] && grep -Fxq -- "$2" "${db}" && printf '%s 1.0-1\n' "$2"; }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $1 == pacman && $2 == -Rns ]] && : >"${db}"
  }
  purge_nodejs_arch >/dev/null
  [[ $(cat "${log}") == 'pacman -Rns --noconfirm npm nodejs-lts-jod' ]] \
    || fail "unexpected Node.js/npm removal: $(cat "${log}")"
  : >"${log}"
  purge_nodejs_arch >/dev/null
  [[ ! -s ${log} ]] || fail 'Node.js/npm removal ran again with Node.js/npm absent'
  printf 'nodejs\n' >"${db}"
  sudo() { :; }
  if (purge_nodejs_arch) >/dev/null 2>&1; then
    fail 'a Node.js/npm removal that left nodejs installed did not fail'
  fi
)

test_game_repo_install
printf 'PASS Arch game-packages installs, AUR replacement and off-LAN AUR fallback\n'
printf 'PASS Arch game-packages repository: every profile, pinned key, LAN-only include\n'
test_lutris_retirement
printf 'PASS Arch removes the retired Lutris package once\n'
test_nodejs_retirement
printf 'PASS Arch removes retired Node.js/npm packages with unused deps once\n'
test_check_managed_file_root_only
printf 'PASS Arch --check inspects root-only files through cached sudo (NOTE without it)\n'
test_profile_selection
printf 'PASS Arch core/full package selection (games/media full-only, rustup, no r8152-dkms)\n'
test_managed_files_are_applied
printf 'PASS Arch managed-file list matches apply-time put_file calls\n'
test_dry_run_is_offline
printf 'PASS Arch dry-run is offline and read-only for both profiles\n'
test_check_exit_codes
printf 'PASS Arch check exit codes and drift reporting\n'
test_rust_transition
printf 'PASS Arch distro Rust -> rustup transition\n'
test_rustup_toolchain
printf 'PASS Arch rustup stable toolchain reconciliation\n'
test_no_upgrade_sync_dbs
printf 'PASS Arch --no-upgrade sync-database guard\n'
test_security_renders
printf 'PASS Arch deterministic clamd/LAN-zone rendering with profile gating\n'
test_clamav_db_bootstrap
printf 'PASS Arch ClamAV database bootstrap (lock handling, one-time)\n'
test_ensure_started_unit
printf 'PASS Arch start-now/restart-on-change unit reconciliation\n'
test_wazuh_manager_gating
printf 'PASS Arch manager-gated Wazuh configuration and enablement\n'
