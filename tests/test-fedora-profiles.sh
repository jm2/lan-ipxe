#!/usr/bin/env bash
# Mocked, CI-safe checks for setup-fedora-workstation.sh profiles and modes.
# Every external command the script could mutate through is shimmed to log and
# fail, so a passing run proves --dry-run stayed offline and read-only.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${REPO_ROOT}/setup-fedora-workstation.sh
TEST_ROOT=$(mktemp -d -p "${TMPDIR:-/var/tmp}" fedora-profiles.XXXXXX)
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() { printf 'ASSERT: %s\n' "$*" >&2; exit 1; }

SHIMS=${TEST_ROOT}/bin
CALLS=${TEST_ROOT}/calls
FAKE_HOME=${TEST_ROOT}/home
mkdir -p "${SHIMS}"
for command_name in sudo curl wget dnf flatpak rpm git systemctl rustup-init; do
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

test_argument_parsing() {
  local rc out
  for args in '--profile' '--profile other' '--check --dry-run' \
      '--dry-run --check' '--bogus' '--wazuh-manager'; do
    rc=0
    # shellcheck disable=SC2086
    out=$(run_script x86_64 ${args} 2>&1 >/dev/null) || rc=$?
    [[ ${rc} == 1 ]] || fail "'${args}' exited ${rc}, expected 1"
    [[ ${out} == *Usage:* ]] || fail "'${args}' did not print usage on stderr"
  done
  out=$(run_script x86_64 --help) || fail '--help failed'
  [[ ${out} == *'--profile core|full'* && ${out} == *--no-upgrade* \
     && ${out} == *--wazuh-manager* ]] \
    || fail '--help does not document the profile, upgrade and wazuh flags'
  out=$(run_script x86_64 --dry-run)
  [[ ${out} == 'Profile: core; mode: dry-run'* ]] || fail 'default profile is not core'
  out=$(run_script x86_64 --dry-run --profile full --no-upgrade)
  [[ ${out} == 'Profile: full; mode: dry-run'* && ${out} == *'skipped (--no-upgrade)'* ]] \
    || fail 'full/--no-upgrade flags were not honored in any order'
  out=$(run_script x86_64 --dry-run --wazuh-manager wazuh.lan)
  [[ ${out} == *'configured for wazuh.lan and enabled'* ]] \
    || fail '--wazuh-manager did not change the Wazuh plan'
  if run_script x86_64 --dry-run --wazuh-manager 'not a host' >/dev/null 2>&1; then
    fail 'an invalid --wazuh-manager value was accepted'
  fi
}

test_profile_selection() {
  local arch profile out pkgs flatpaks services repos tools item games
  for arch in x86_64 aarch64; do
    for profile in core full; do
      out=$(run_script "${arch}" --profile "${profile}" --dry-run)
      pkgs=$(plan_section 'dnf install' "${out}")
      flatpaks=$(plan_section 'flatpaks' "${out}")
      services=$(plan_section 'enable' "${out}" | grep -E '\.(service|socket|timer)$' || true)
      repos=$(plan_section 'repositories' "${out}")
      tools=$(plan_section 'native vendor tools' "${out}")
      [[ -n ${pkgs} && -n ${flatpaks} && -n ${services} ]] \
        || fail "${arch}/${profile}: dry-run plan sections are empty"

      # Rust comes from rustup only, in every profile.
      for item in rust cargo clippy rustfmt rust-analyzer; do
        ! has_line "${item}" "${pkgs}" || fail "${arch}/${profile}: requests distro ${item}"
      done
      has_line rustup "${pkgs}" || fail "${arch}/${profile}: omits the rustup package"
      # r8152 support is gone; dkms/mokutil existed only for it.
      for item in dkms mokutil; do
        ! has_line "${item}" "${pkgs}" || fail "${arch}/${profile}: still requests ${item}"
      done
      [[ ${out} != *r8152* ]] || fail "${arch}/${profile}: plan still mentions r8152"

      # Core developer surface, present in both profiles.
      for item in balun transom tributary switchworks chromium google-chrome-stable code \
          clang clang-devel freerdp freerdp-devel libsecret-devel libwinpr-devel uv \
          ffmpeg ffmpeg-devel gstreamer1-plugin-libav gstreamer1-plugins-bad-freeworld \
          gstreamer1-plugins-ugly mesa-va-drivers-freeworld \
          golang cockpit-machines cockpit-podman transmission-cli \
          aide audit clamav clamav-update clamd firewalld; do
        has_line "${item}" "${pkgs}" || fail "${arch}/${profile}: omits core package ${item}"
      done
      # Security layer: rendered configs and static payloads in every profile.
      for item in etc/audit/rules.d/50-workstation.rules etc/aide.conf \
          etc/firewalld/zones/workstation.xml \
          etc/systemd/system/clamav-media-scan.service \
          etc/systemd/system/aide-check.timer; do
        grep -Fq "files/${item} -> /${item}" <<<"${out}" \
          || fail "${arch}/${profile}: managed-file plan omits ${item}"
      done
      [[ ${out} == *'workstation-lan source zone'* ]] \
        || fail "${arch}/${profile}: plan omits the LAN zone"
      grep -A1 'workstation-lan source zone' <<<"${out}" \
        | grep -Fq 'cockpit rdp ipp-client mdns iperf3' \
        || fail "${arch}/${profile}: core LAN services are wrong"
      ! grep -Fq 'wazuh-agent' <<<"${pkgs}" \
        || fail "${arch}/${profile}: wazuh-agent must install from its own (pinned) repo step"
      ! has_line opencode "${tools}" || fail "${arch}/${profile}: still installs OpenCode"
      has_line crush "${pkgs}" || fail "${arch}/${profile}: omits the Crush package"
      grep -Fq 'files/etc/yum.repos.d/charm.repo -> /etc/yum.repos.d/charm.repo' <<<"${out}" \
        || fail "${arch}/${profile}: plan omits Charm's repository file"
      for item in carryout crossdock; do
        has_line "${item}" "${pkgs}" || fail "${arch}/${profile}: omits the jm2 ${item} package"
      done
      for item in copr:copr.fedorainfracloud.org:jmsqrd:balun \
          copr:copr.fedorainfracloud.org:jmsqrd:transom \
          copr:copr.fedorainfracloud.org:jmsqrd:tributary \
          copr:copr.fedorainfracloud.org:jmsqrd:switchworks \
          copr:copr.fedorainfracloud.org:jmsqrd:crossdock \
          copr:copr.fedorainfracloud.org:jmsqrd:carryout charm; do
        has_line "${item}" "${repos}" || fail "${arch}/${profile}: omits core repo ${item}"
      done
      for item in antigravity agy claude codex zed speedtest; do
        has_line "${item}" "${tools}" || fail "${arch}/${profile}: omits tool ${item}"
      done
      for item in goose goose-desktop; do
        ! has_line "${item}" "${tools}" || fail "${arch}/${profile}: still installs retired ${item}"
      done
      # Lutris and Node.js/npm are retired: never installed, and the plan announces removal.
      for item in lutris nodejs npm; do
        ! has_line "${item}" "${pkgs}" || fail "${arch}/${profile}: still installs retired ${item}"
      done
      [[ ${out} == *'the Lutris package (~/Games and its settings stay)'* ]] \
        || fail "${arch}/${profile}: plan does not announce the Lutris removal"
      [[ ${out} == *'Node.js/npm (with unused dependencies)'* ]] \
        || fail "${arch}/${profile}: plan does not announce the Node.js/npm removal"
      # Claude Code self-updates natively; its RPM repo and the unused NVIDIA repo are retired.
      for item in claude-code rpmfusion-nonfree-nvidia-driver; do
        ! has_line "${item}" "${pkgs}" || fail "${arch}/${profile}: still requests package ${item}"
        ! has_line "${item}" "${repos}" || fail "${arch}/${profile}: still enables repo ${item}"
      done
      has_line net.nokyan.Resources "${flatpaks}" \
        || fail "${arch}/${profile}: omits the core Resources Flatpak"

      if [[ ${profile} == core ]]; then
        for item in steam rhythmbox brasero transmission transmission-gtk \
            transmission-daemon transmission-remote-gtk plexmediaserver glibc-devel.i686; do
          ! has_line "${item}" "${pkgs}" || fail "${arch}/core: requests ${item}"
        done
        ! grep -q '^io\.jor\.' <<<"${flatpaks}" || fail "${arch}/core: requests game Flatpaks"
        for item in navidrome owntone; do
          ! has_line "${item}" "${tools}" || fail "${arch}/core: installs ${item}"
          ! has_line "${item}.service" "${services}" || fail "${arch}/core: enables ${item}"
        done
        ! has_line rpmfusion-nonfree-steam "${repos}" || fail "${arch}/core: enables the Steam repo"
      else
        for item in rhythmbox brasero transmission-gtk transmission-daemon; do
          has_line "${item}" "${pkgs}" || fail "${arch}/full: omits ${item}"
        done
        # The Pangea games come from game-packages (Flatpaks only as the
        # off-LAN fallback); Cro-Mag Rally is jm2's fork, never upstream's.
        ! grep -q '^io\.jor\.' <<<"${flatpaks}" || fail "${arch}/full: installs game Flatpaks directly"
        games=$(plan_section 'game-packages RPMs' "${out}")
        for item in 'bugdom (fallback io.jor.bugdom)' 'ottomatic (fallback io.jor.ottomatic)' \
            'cro-mag-rally-net-bin (fallback none: jm2 fork, LAN only)'; do
          has_line "${item}" "${games}" || fail "${arch}/full: game-packages plan omits ${item}"
        done
        ! grep -q 'cromagrally' <<<"${games}${flatpaks}" || fail "${arch}/full: still installs upstream Cro-Mag Rally"
        for item in navidrome owntone; do
          has_line "${item}" "${tools}" || fail "${arch}/full: omits ${item}"
          has_line "${item}.service" "${services}" || fail "${arch}/full: omits ${item}.service"
        done
      fi

      if [[ ${arch} == x86_64 ]]; then
        has_line powershell "${pkgs}" || fail "x86_64/${profile}: omits the PowerShell RPM"
        has_line qemu-user-static-aarch64 "${pkgs}" \
          || fail "x86_64/${profile}: omits aarch64 user-mode emulation"
        has_line intel-media-driver "${pkgs}" \
          || fail "x86_64/${profile}: omits RPM Fusion's full Intel VA-API driver"
        ! has_line qemu-user-static-x86 "${pkgs}" \
          || fail "x86_64/${profile}: requests x86 user-mode emulation"
        if [[ ${profile} == full ]]; then
          for item in steam plexmediaserver glibc-devel.i686; do
            has_line "${item}" "${pkgs}" || fail "x86_64/full: omits ${item}"
          done
          has_line rpmfusion-nonfree-steam "${repos}" || fail 'x86_64/full: omits the Steam repo'
          # Full-only LAN services are gated on the services their profile
          # actually installs.
          lan_services=$(grep -A1 'workstation-lan source zone' <<<"${out}" | tail -1)
          for item in navidrome owntone transmission plexmediaserver steam-streaming; do
            grep -Fqw "${item}" <<<"${lan_services}" \
              || fail "x86_64/full: LAN zone omits ${item}"
          done
        fi
      else
        for item in steam plexmediaserver powershell glibc-devel.i686 qemu-user-static-aarch64 intel-media-driver; do
          ! has_line "${item}" "${pkgs}" || fail "aarch64/${profile}: requests x86_64-only ${item}"
        done
        has_line qemu-user-static-x86 "${pkgs}" \
          || fail "aarch64/${profile}: omits x86 user-mode emulation"
        has_line pwsh "${tools}" || fail "aarch64/${profile}: omits release-tarball PowerShell"
        if [[ ${profile} == full ]]; then
          lan_services=$(grep -A1 'workstation-lan source zone' <<<"${out}" | tail -1)
          for item in navidrome owntone transmission; do
            grep -Fqw "${item}" <<<"${lan_services}" \
              || fail "aarch64/full: LAN zone omits ${item}"
          done
          for item in plexmediaserver steam-streaming; do
            ! grep -Fqw "${item}" <<<"${lan_services}" \
              || fail "aarch64/full: LAN zone opens x86_64-only ${item}"
          done
        fi
      fi
    done
  done
}

# Every MANAGED_FILES entry (across both profiles and architectures) must
# have a matching apply-time put_file call. Fedora's entries carry no mode
# field, so the libexec helper's explicit 0755 is accepted alongside the
# default; line continuations are joined and runs of spaces collapsed first.
test_managed_files_are_applied() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  local seen='' entry src dst flag profile arch
  for arch in x86_64 aarch64; do
    for profile in core full; do
# shellcheck disable=SC2034  # consumed by the sourced select_profile
      PROFILE=${profile} ARCH=${arch}
# shellcheck disable=SC2034  # consumed by the sourced select_profile
      [[ ${arch} == x86_64 ]] && IS_X86_64=1 || IS_X86_64=0
      select_profile
      [[ " ${SELECTED_PKGS[*]} " == *' rasdaemon '* && " ${SELECTED_SERVICES[*]} " == *' rasdaemon.service '* ]] \
        || fail "${profile}/${arch} does not install and enable rasdaemon"
      [[ " ${SELECTED_PKGS[*]} " == *' mstflint '* ]] \
        || fail "${profile}/${arch} does not install mstflint (Mellanox firmware tools)"
      for entry in "${MANAGED_FILES[@]}"; do
        grep -Fxq -- "${entry}" <<<"${seen}" && continue
        seen+="${entry}"$'\n'
        src=${entry%%|*}
        dst=${entry#*|}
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
            if (line == want || line == (want " 0755")) found = 1
          }
          END { exit !found }
        ' "${SCRIPT}" || fail "managed file ${src} has no matching apply-time put_file"
      done
    done
  done
)

test_dry_run_is_offline() {
  : >"${CALLS}"
  run_script aarch64 --profile full --dry-run >/dev/null
  run_script x86_64 --dry-run --no-upgrade >/dev/null
  [[ ! -s ${CALLS} ]] || fail "dry-run invoked external commands: $(tr '\n' ';' <"${CALLS}")"
  [[ ! -e ${FAKE_HOME} ]] || fail 'dry-run wrote under HOME'
}

test_distro_rust_purge() (
  local rust_db=${TEST_ROOT}/installed-rust log=${TEST_ROOT}/rust-calls
  printf '%s\n' rust cargo rust-std-static >"${rust_db}"
  : >"${log}"
  # Only the helper definitions: everything before the preflight marker.
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  rpm() { [[ $1 == -q && $2 == --quiet ]] && grep -Fxq -- "$4" "${rust_db}"; }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $1 == dnf && $3 == remove ]] && : >"${rust_db}"
  }
  purge_distro_rust >/dev/null
  [[ $(cat "${log}") == 'dnf -y remove rust cargo rust-std-static' ]] \
    || fail "unexpected purge transaction: $(cat "${log}")"
  : >"${log}"
  purge_distro_rust >/dev/null
  [[ ! -s ${log} ]] || fail 'purge ran again with no distro Rust installed'
)

# Lutris is retired: an installed package is removed once (only the package;
# nothing in the home directory) and reported as drift by --check.
test_lutris_retirement() (
  local db=${TEST_ROOT}/installed-lutris log=${TEST_ROOT}/lutris-calls
  printf 'lutris\n' >"${db}"
  : >"${log}"
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  rpm() { [[ $1 == -q && $2 == --quiet ]] && grep -Fxq -- "$3" "${db}"; }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $1 == dnf && $3 == remove ]] && : >"${db}"
  }
  remove_lutris_fedora >/dev/null
  [[ $(cat "${log}") == 'dnf -y remove lutris' ]] \
    || fail "unexpected Lutris removal: $(cat "${log}")"
  : >"${log}"
  remove_lutris_fedora >/dev/null
  [[ ! -s ${log} ]] || fail 'Lutris removal ran again with Lutris absent'
  # A removal that leaves the package behind fails closed.
  printf 'lutris\n' >"${db}"
  sudo() { :; }
  if (remove_lutris_fedora) >/dev/null 2>&1; then
    fail 'a Lutris removal that left the package installed did not fail'
  fi
  grep -Fq 'package lutris: installed (Lutris is retired)' <<<"$(declare -f check_state)" \
    || fail '--check does not report an installed Lutris'
)

# Node.js and npm are retired: installed packages (plain or versioned streams)
# are removed once with clean_requirements_on_remove=True, and reported as drift.
test_nodejs_retirement() (
  local db=${TEST_ROOT}/installed-nodejs log=${TEST_ROOT}/nodejs-calls
  printf '%s\n' nodejs22 nodejs22-npm npm bash >"${db}"
  : >"${log}"
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  rpm() {
    [[ $* == "-qa --qf %{NAME}\\n" ]] || fail "unexpected rpm call: $*"
    cat "${db}"
  }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $1 == dnf && $* == *' remove '* ]] && printf 'bash\n' >"${db}"
  }
  remove_nodejs_fedora >/dev/null
  [[ $(cat "${log}") == 'dnf -y --setopt=clean_requirements_on_remove=True remove nodejs22 nodejs22-npm npm' ]] \
    || fail "unexpected Node.js/npm removal: $(cat "${log}")"
  : >"${log}"
  remove_nodejs_fedora >/dev/null
  [[ ! -s ${log} ]] || fail 'Node.js/npm removal ran again with Node.js/npm absent'
  # A removal that leaves a package behind fails closed.
  printf '%s\n' nodejs bash >"${db}"
  sudo() { :; }
  if (remove_nodejs_fedora) >/dev/null 2>&1; then
    fail 'a Node.js/npm removal that left nodejs installed did not fail'
  fi
  grep -Fq "package \${id}: installed (Node.js/npm is retired)" <<<"$(declare -f check_state)" \
    || fail '--check does not report installed Node.js/npm packages'
)

# Fedora 45: protobuf3-c obsoletes protobuf-c; the repair must bypass both the
# obsolete and the persistent exclude, and do nothing once converged.
test_protobuf_c_restore() (
  local db=${TEST_ROOT}/installed-protobuf log=${TEST_ROOT}/protobuf-calls
  printf '%s\n' protobuf3-c >"${db}"
  : >"${log}"
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  rpm() { [[ $1 == -q && $2 == --quiet ]] && grep -Fxq -- "$3" "${db}"; }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $* == *' swap protobuf3-c protobuf-c' ]] && printf 'protobuf-c\n' >"${db}"
  }
  restore_protobuf_c >/dev/null
  [[ $(cat "${log}") == "dnf -y --setopt=obsoletes=0 --setopt=disable_excludes=* swap protobuf3-c protobuf-c" ]] \
    || fail "unexpected protobuf-c repair: $(cat "${log}")"
  : >"${log}"
  restore_protobuf_c >/dev/null
  [[ ! -s ${log} ]] || fail 'protobuf-c repair ran again with protobuf3-c absent'
  grep -Fxq 'excludepkgs=protobuf3-c*' \
    "${REPO_ROOT}/files/etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf" \
    || fail 'libdnf5 drop-in does not exclude protobuf3-c*'
)

# RPM Fusion's full FFmpeg replaces ffmpeg-free and every -free library once,
# including a host that has only the libraries, and does nothing afterwards.
test_ffmpeg_swap() (
  local db=${TEST_ROOT}/installed-ffmpeg log=${TEST_ROOT}/ffmpeg-calls out
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  rpm() {
    [[ $* == "-qa --qf %{NAME}\\n" ]] || fail "unexpected rpm call: $*"
    cat "${db}"
  }
  sudo() {
    printf '%s\n' "$*" >>"${log}"
    [[ $* == 'dnf -y swap --allowerasing ffmpeg-free ffmpeg' ]] \
      && printf '%s\n' ffmpeg ffmpeg-libs fdk-aac-free gstreamer1-plugins-bad-free >"${db}"
  }
  for start in 'ffmpeg-free ffmpeg-free-devel libavcodec-free libavcodec-free-devel libswscale-free' \
      'libavcodec-free libavformat-free libavutil-free fdk-aac-free'; do
    printf '%s\n' ${start} >"${db}"
    : >"${log}"
    use_rpmfusion_ffmpeg >/dev/null
    [[ $(cat "${log}") == 'dnf -y swap --allowerasing ffmpeg-free ffmpeg' ]] \
      || fail "unexpected ffmpeg swap for '${start}': $(cat "${log}")"
    [[ -z $(installed_ffmpeg_free) ]] || fail "ffmpeg-free packages remain after '${start}'"
  done
  # Unrelated -free packages (fdk-aac-free, GStreamer's) never trigger it.
  : >"${log}"
  use_rpmfusion_ffmpeg >/dev/null
  [[ ! -s ${log} ]] || fail 'ffmpeg swap ran again once converged'
  # A swap that leaves a -free library behind is an error.
  sudo() { :; }
  printf '%s\n' libavcodec-free >"${db}"
  out=$( (use_rpmfusion_ffmpeg) 2>&1 ) && fail 'an incomplete ffmpeg swap passed'
  [[ ${out} == *'still installed after the ffmpeg swap: libavcodec-free'* ]] \
    || fail "incomplete ffmpeg swap gave the wrong error: ${out}"
)

# The rendered security configs must be deterministic: apply installs them and
# --check compares against the same rendering.
test_security_renders() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  local base=${REPO_ROOT}/files/etc/clamd.d/scan.conf
  local out1 out2 out_core out_full
  out1=$(render_clamd_config "${base}" /home/alice/Downloads)
  out2=$(render_clamd_config "${base}" /home/alice/Downloads)
  [[ ${out1} == "${out2}" ]] || fail 'render_clamd_config is not deterministic'
  cmp -s <(cat -- "${base}") <(printf '%s\n' "${out1}" | head -n "$(wc -l <"${base}")") \
    || fail 'render_clamd_config does not start with the checked-in base'
  grep -Fxq 'OnAccessIncludePath /home/alice/Downloads' <<<"${out1}" \
    || fail 'render_clamd_config omits the Downloads include'
  # The base itself must not pre-watch /home (Downloads-only design).
  ! grep -q '^OnAccessIncludePath' "${base}" \
    || fail 'the checked-in clamd base config carries its own include paths'

# shellcheck disable=SC2034  # read by the sourced helpers
  PROFILE=core
  select_profile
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
  grep -Fq '<service name="iperf3"/>' <<<"${out_core}" \
    || fail 'core LAN zone omits iperf3 (shipped in the core package set)'
  ! grep -Fq '<service name="transmission"/>' <<<"${out_core}" \
    || fail 'core LAN zone opens transmission (full-profile only)'
  grep -Fq '<source address="192.168.2.0/23"/>' <<<"${out_core}" \
    || fail 'LAN zone omits the SD-WAN source'
# shellcheck disable=SC2034  # read by the sourced helpers
  PROFILE=full
  select_profile
  out_full=$(render_lan_zone "${FIREWALL_LAN_SERVICES[@]}")
  for item in navidrome owntone transmission; do
    grep -Fq "<service name=\"${item}\"/>" <<<"${out_full}" \
      || fail "full LAN zone omits ${item}"
  done
  # Cro-Mag Rally is the networked game full installs; core installs none.
  grep -Fq '<service name="game-cro-mag-rally"/>' <<<"${out_full}" \
    || fail 'full LAN zone omits Cro-Mag Rally'
  ! grep -Fq '<service name="game-' <<<"${out_core}" \
    || fail 'core LAN zone opens a game service'
  # Every game service definition: game- prefix, valid ports, no clash with
  # a stock firewalld service, and listed in the games profile's policy.
  local -a services
  local policy service file port stock=/usr/lib/firewalld/services
  # The sourced script resolved FILES against /dev/fd; point it at the repo.
  # shellcheck disable=SC2034 # read by the sourced game_firewall_services
  FILES=${REPO_ROOT}/files
  mapfile -t services < <(game_firewall_services)
  (( ${#services[@]} > 1 )) || fail 'no game firewalld service definitions found'
  for service in "${FIREWALL_LAN_SERVICES[@]}"; do
    [[ ${service} != game-* || " ${services[*]} " == *" ${service} "* ]] \
      || fail "full LAN zone names ${service}, which has no definition"
  done
  policy=$(render_games_policy "${services[@]}")
  [[ ${policy} == "$(render_games_policy "${services[@]}")" ]] \
    || fail 'render_games_policy is not deterministic'
  grep -Fq '<ingress-zone name="workstation-lan"/>' <<<"${policy}" \
    || fail 'games policy is not bound to the workstation-lan sources'
  grep -Fq '<egress-zone name="HOST"/>' <<<"${policy}" \
    || fail 'games policy does not target this host'
  # The games profiles' policy adds Steam streaming for the Steam client they
  # install, on x86_64 only (like the client and full's zone).
  local -a games_services
  IS_X86_64=1
  mapfile -t games_services < <(games_policy_services)
  [[ " ${games_services[*]} " == *' steam-streaming '* ]] || fail 'x86_64 games policy omits steam-streaming'
  [[ ${games_services[*]} == "$(printf '%s\n' "${services[@]}" steam-streaming | LC_ALL=C sort | paste -sd ' ')" ]] \
    || fail 'games policy services are the game services plus steam-streaming, sorted'
  grep -Fq '<service name="steam-streaming"/>' <<<"$(render_games_policy "${games_services[@]}")" \
    || fail 'rendered games policy omits steam-streaming'
  IS_X86_64=0
  mapfile -t games_services < <(games_policy_services)
  [[ " ${games_services[*]} " != *' steam-streaming '* ]] || fail 'aarch64 games policy opens steam-streaming'
  IS_X86_64=1
  for service in "${services[@]}"; do
    file=${REPO_ROOT}/files/etc/firewalld/services/${service}.xml
    grep -Fq "<service name=\"${service}\"/>" <<<"${policy}" \
      || fail "games policy omits ${service}"
    [[ ! -e ${stock}/${service}.xml ]] || fail "${service} shadows a stock firewalld service"
    grep -q '<port protocol=' "${file}" || fail "${service} opens no ports"
    while read -r port; do
      [[ ${port} =~ ^([0-9]+)(-([0-9]+))?$ ]] || fail "${service}: bad port ${port}"
      (( BASH_REMATCH[1] >= 1 && BASH_REMATCH[1] <= 65535 )) \
        && { [[ -z ${BASH_REMATCH[3]} ]] \
             || (( BASH_REMATCH[3] > BASH_REMATCH[1] && BASH_REMATCH[3] <= 65535 )); } \
        || fail "${service}: port out of range ${port}"
    done < <(sed -n 's/.*<port protocol="\(tcp\|udp\)" port="\([^"]*\)".*/\2/p' "${file}")
    ! grep '<port ' "${file}" | grep -qvE 'protocol="(tcp|udp)"' \
      || fail "${service}: a port is neither tcp nor udp"
  done
  if [[ $(uname -m) == x86_64 ]]; then
    for item in plexmediaserver steam-streaming; do
      grep -Fq "<service name=\"${item}\"/>" <<<"${out_full}" \
        || fail "x86_64 full LAN zone omits ${item}"
    done
  else
    for item in plexmediaserver steam-streaming; do
      ! grep -Fq "<service name=\"${item}\"/>" <<<"${out_full}" \
        || fail "aarch64 full LAN zone opens x86_64-only ${item}"
    done
  fi
)

test_clamav_db_bootstrap() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  local db=${TEST_ROOT}/clamav-db calls=${TEST_ROOT}/clamav-calls
  mkdir -p "${db}"
  : >"${calls}"
  systemctl() { return 1; }
  sudo() {
    printf 'sudo %s\n' "$*" >>"${calls}"
    case $1 in
      freshclam) touch "${db}/main.cvd" "${db}/daily.cvd" ;;
      restorecon) : ;;
    esac
    return 0
  }
  command() { [[ $1 == -v && $2 == restorecon ]] && return 0; return 1; }
  bootstrap_clamav_db "${db}" >/dev/null
  grep -qx 'sudo freshclam' "${calls}" || fail 'bootstrap did not run freshclam'
  grep -qx 'sudo restorecon -R '"${db}" "${calls}" \
    || fail 'Fedora bootstrap did not restorecon the database directory'
  : >"${calls}"
  bootstrap_clamav_db "${db}" >/dev/null
  [[ ! -s ${calls} ]] || fail 'bootstrap re-ran with the database present'
  # The running freshclam daemon holds the update lock and must be stopped.
  rm -f "${db}"/main.cvd "${db}"/daily.cvd
  : >"${calls}"
  systemctl() { [[ $1 == is-active && $3 == clamav-freshclam.service ]] && return 0; return 1; }
  bootstrap_clamav_db "${db}" >/dev/null
  grep -qx 'sudo systemctl stop clamav-freshclam.service' "${calls}" \
    || fail 'bootstrap did not stop the running freshclam daemon'
)

test_ensure_started_unit() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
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
    systemctl $2
    return 0
  }
  ensure_started_unit 'clamd@scan.service' 0 >/dev/null
  [[ $(<"${calls}") == 'systemctl start clamd@scan.service' ]] \
    || fail 'an inactive unit was not started'
  : >"${calls}"
  active=0
  ensure_started_unit 'clamd@scan.service' 0 >/dev/null
  [[ ! -s ${calls} ]] || fail 'an unchanged active unit was touched'
  ensure_started_unit 'clamd@scan.service' 1 >/dev/null
  [[ $(<"${calls}") == 'systemctl restart clamd@scan.service' ]] \
    || fail 'a changed active unit was not restarted'
)

test_media_renders() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  local dir=${TEST_ROOT}/media out music=/home/user/music
  mkdir -p "${dir}"
  # Stock layout: active name and directories, a commented password between.
  printf '%s\n' 'general {' '	uid = "owntone"' '}' '' 'library {' \
    '	# Name of the library (%h: hostname).' '	name = "My Music on %h"' \
    '	port = 3689' '#	password = ""' '	directories = { "/srv/music" }' \
    '#	follow_symlinks = true' '}' '' 'audio {' '	nickname = "Computer"' '}' \
    >"${dir}/stock.conf"
  out=$(render_owntone_config "${dir}/stock.conf" "${music}") \
    || fail 'render_owntone_config rejected the stock layout'
  [[ ${out} == "$(sed -e 's|"My Music on %h"|"%h"|' \
      -e "s|{ \"/srv/music\" }|{ \"${music}\" }|" "${dir}/stock.conf")" ]] \
    || fail "OwnTone render changed more than the library name and directories:"$'\n'"${out}"
  printf '%s\n' "${out}" >"${dir}/rendered.conf"
  [[ $(render_owntone_config "${dir}/rendered.conf" "${music}") == "${out}" ]] \
    || fail 'OwnTone render is not idempotent'
  # Commented-out settings get active lines at the end of the library block;
  # the audio block's nickname and a multi-line list are handled.
  printf '%s\n' 'library {' '#	name = "x"' '	directories = { "/a",' \
    '			"/b" }' '	port = 3689' '}' 'audio {' '	name = "keep"' '}' \
    >"${dir}/variant.conf"
  out=$(render_owntone_config "${dir}/variant.conf" "${music}")
  [[ ${out} == "$(printf '%s\n' 'library {' '#	name = "x"' \
      "	directories = { \"${music}\" }" '	port = 3689' '	name = "%h"' '}' \
      'audio {' '	name = "keep"' '}')" ]] \
    || fail "OwnTone render mishandled commented, multi-line or out-of-block keys:"$'\n'"${out}"
  printf 'general {\n}\n' >"${dir}/nolib.conf"
  ! render_owntone_config "${dir}/nolib.conf" "${music}" >/dev/null \
    || fail 'OwnTone render accepted a file without a library block'
  ! render_owntone_config "${dir}/stock.conf" '/home/a"b' >/dev/null \
    || fail 'OwnTone render accepted an unquotable path'
  ! render_owntone_config "${dir}/stock.conf" 'music' >/dev/null \
    || fail 'OwnTone render accepted a relative path'

  printf '%s\n' 'DataFolder = "/var/lib/navidrome"' 'MusicFolder = "/opt/navidrome/music"' \
    >"${dir}/nd.toml"
  out=$(render_navidrome_config "${dir}/nd.toml" "${music}")
  [[ ${out} == "$(printf '%s\n' 'DataFolder = "/var/lib/navidrome"' "MusicFolder = \"${music}\"")" ]] \
    || fail "Navidrome render did not replace MusicFolder:"$'\n'"${out}"
  printf '%s\n' "${out}" >"${dir}/nd-rendered.toml"
  [[ $(render_navidrome_config "${dir}/nd-rendered.toml" "${music}") == "${out}" ]] \
    || fail 'Navidrome render is not idempotent'
  printf '%s\n' 'musicfolder = "/old"' '[Scanner]' 'MusicFolder = "/table"' >"${dir}/nd-case.toml"
  [[ $(render_navidrome_config "${dir}/nd-case.toml" "${music}") \
      == "$(printf '%s\n' "MusicFolder = \"${music}\"" '[Scanner]' 'MusicFolder = "/table"')" ]] \
    || fail 'Navidrome render mishandled a lower-case key or touched a table key'
  printf '%s\n' 'DataFolder = "/d"' '[Scanner]' 'Schedule = "@every 1h"' >"${dir}/nd-missing.toml"
  [[ $(render_navidrome_config "${dir}/nd-missing.toml" "${music}") \
      == "$(printf '%s\n' 'DataFolder = "/d"' "MusicFolder = \"${music}\"" '[Scanner]' 'Schedule = "@every 1h"')" ]] \
    || fail 'Navidrome render did not add a missing MusicFolder before the first table'
)

test_media_access() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  local calls=${TEST_ROOT}/media-calls home_traversable=1
  HOME=${TEST_ROOT}/media-home
  MEDIA_MUSIC_DIR=${HOME}/music
  mkdir -p "${HOME}"
  : >"${calls}"
  getent() { [[ $2 == owntone ]]; }
  xdg-user-dir() { printf '%s\n' "${HOME}/Music"; }
  sudo() {
    printf '%s\n' "$*" >>"${calls}"
    case "$*" in
      "-u owntone test -x ${HOME}") return "${home_traversable}" ;;
      setfacl*) home_traversable=0; return 0 ;;
    esac
    return 0
  }
  ensure_media_music_dir >/dev/null
  [[ -L ${MEDIA_MUSIC_DIR} && $(readlink -- "${MEDIA_MUSIC_DIR}") == "${HOME}/Music" \
     && -d ${HOME}/Music ]] || fail 'a missing music directory was not linked to the XDG one'
  ensure_media_music_dir >/dev/null
  ensure_media_access >/dev/null
  grep -Fxq "setfacl -m u:owntone:x -- ${HOME}" "${calls}" \
    || fail 'a service user that cannot pass through HOME got no ACL'
  ! grep -q navidrome "${calls}" || fail 'an absent service user was touched'
  : >"${calls}"
  ensure_media_access >/dev/null
  ! grep -q setfacl "${calls}" || fail 'the HOME ACL was granted again'
)

test_wazuh_manager_gating() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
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

test_game_packages_repo() {
  local repo=${REPO_ROOT}/files/etc/yum.repos.d/game-packages.repo out
  grep -qx 'skip_if_unavailable=True' "${repo}" || fail 'game-packages.repo does not skip an unreachable LAN'
  grep -qx 'repo_gpgcheck=1' "${repo}" || fail 'game-packages.repo does not verify repomd.xml'
  grep -qx 'metadata_expire=1h' "${repo}" || fail 'game-packages.repo keeps stale metadata past a rebuild'
  grep -qx 'gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-game-packages' "${repo}" \
    || fail 'game-packages.repo does not use the vendored key'
  [[ $(gpg --batch --show-keys --with-colons "${REPO_ROOT}/files/keys/game-packages.asc" | awk -F: '$1 == "fpr" { print $10; exit }') \
     == 38C92DEA894BB3E48C50D6F0B48EFCBE62AAFAB2 ]] || fail 'files/keys/game-packages.asc is not the pinned crossdock key'
  local arch
  for arch in x86_64 aarch64; do
    out=$(run_script "${arch}" --profile full --dry-run)
    plan_section 'repositories' "${out}" | grep -qx 'game-packages' || fail "full ${arch} does not enable game-packages"
    out=$(run_script "${arch}" --profile core --dry-run)
    ! plan_section 'repositories' "${out}" | grep -qx 'game-packages' || fail "core ${arch} enables game-packages"
  done
}

# Fedora 45 ships Chrome and RPM Fusion's Steam repo disabled under
# /usr/share/dnf5/repos.d; a copy in /etc/yum.repos.d is a duplicate ID dnf5
# rejects, so the script enables them through repos.override.d instead.
test_vendor_repo_overrides() (
  set --
  # shellcheck disable=SC1090
  source <(sed '/^#--- Preflight/,$d' "${SCRIPT}")
  local vendor=${TEST_ROOT}/vendor-repos etc=${TEST_ROOT}/etc-repos entry
  mkdir -p "${vendor}" "${etc}"
  printf '[google-chrome]\nenabled=0\n' >"${vendor}/google-chrome.repo"
  printf '[rpmfusion-nonfree-steam]\nenabled=0\n[rpmfusion-nonfree-steam-debuginfo]\nenabled=0\n' \
    >"${vendor}/rpmfusion-nonfree-steam.repo"
  printf '[google-chrome]\nenabled=1\n' >"${etc}/google-chrome.repo"
  printf '[rpmfusion-nonfree-steam]\nenabled=1\n[rpmfusion-nonfree-steam-debuginfo]\nenabled=0\n' \
    >"${etc}/rpmfusion-nonfree-steam.repo"
  printf '[google-chrome]\nenabled=1\n[my-mirror]\nenabled=1\n' >"${etc}/mixed.repo"
  vendor_repo_duplicate "${etc}/google-chrome.repo" "${vendor}" \
    || fail 'a copy of the vendor google-chrome repo is not detected as a duplicate'
  vendor_repo_duplicate "${etc}/rpmfusion-nonfree-steam.repo" "${vendor}" \
    || fail 'a copy of the vendor Steam repos is not detected as a duplicate'
  ! vendor_repo_duplicate "${etc}/mixed.repo" "${vendor}" \
    || fail 'a file defining a repository Fedora does not ship would be removed'
  ! vendor_repo_duplicate "${etc}/missing.repo" "${vendor}" \
    || fail 'a missing file is reported as a duplicate'
  # The managed files enable Fedora's definitions; none redefines them.
  local override=${REPO_ROOT}/files/etc/dnf/repos.override.d
  grep -qx '\[google-chrome\]' "${override}/80-google-chrome.repo" \
    && grep -qx 'enabled=1' "${override}/80-google-chrome.repo" \
    && grep -qxF 'baseurl=https://dl.google.com/linux/chrome/rpm/stable/$basearch' "${override}/80-google-chrome.repo" \
    || fail '80-google-chrome.repo does not enable Chrome for every architecture'
  grep -qx '\[rpmfusion-nonfree-steam\]' "${override}/80-rpmfusion-nonfree-steam.repo" \
    && grep -qx 'enabled=1' "${override}/80-rpmfusion-nonfree-steam.repo" \
    || fail '80-rpmfusion-nonfree-steam.repo does not enable the Steam repository'
  [[ ! -e ${REPO_ROOT}/files/etc/yum.repos.d/google-chrome.repo \
     && ! -e ${REPO_ROOT}/files/etc/yum.repos.d/rpmfusion-nonfree-steam.repo ]] \
    || fail 'files/ still ships a duplicate Chrome or Steam repository definition'
# shellcheck disable=SC2034  # consumed by the sourced select_profile
  PROFILE=full ARCH=x86_64 IS_X86_64=1
  select_profile
  for entry in "${MANAGED_FILES[@]}"; do
    [[ ${entry#*|} != /etc/yum.repos.d/google-chrome.repo \
       && ${entry#*|} != /etc/yum.repos.d/rpmfusion-nonfree-steam.repo ]] \
      || fail "managed file ${entry#*|} duplicates a Fedora repository"
  done
  [[ " ${MANAGED_FILES[*]} " == *'/etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo '* ]] \
    || fail 'x86_64 full does not manage the Steam repository override'
)

test_argument_parsing
printf 'PASS Fedora profile/mode argument parsing and core default\n'
test_profile_selection
test_game_packages_repo
printf 'PASS Fedora game-packages repository: full (x86_64 + aarch64), pinned key, skipped off the LAN\n'
test_vendor_repo_overrides
printf "PASS Fedora enables Fedora's Chrome/Steam repositories by override, retiring duplicates\n"
printf 'PASS Fedora core/full package, Flatpak, service and repo selection (x86_64 + aarch64)\n'
test_managed_files_are_applied
printf 'PASS Fedora managed-file list matches apply-time put_file calls\n'
test_dry_run_is_offline
printf 'PASS Fedora dry-run makes no sudo, package-manager, network, or HOME writes\n'
test_distro_rust_purge
printf 'PASS Fedora purges installed distro Rust packages before rustup\n'
test_lutris_retirement
printf 'PASS Fedora removes the retired Lutris package once; --check reports it\n'
test_nodejs_retirement
printf 'PASS Fedora removes retired Node.js/npm packages with unused deps once; --check reports them\n'
test_protobuf_c_restore
test_ffmpeg_swap
printf 'PASS Fedora swaps ffmpeg-free for RPM Fusion ffmpeg once\n'
printf 'PASS Fedora swaps an obsoleting protobuf3-c back to protobuf-c once\n'
test_security_renders
printf 'PASS Fedora deterministic clamd/LAN-zone rendering with profile gating\n'
test_clamav_db_bootstrap
printf 'PASS Fedora ClamAV database bootstrap (lock handling, restorecon, one-time)\n'
test_ensure_started_unit
printf 'PASS Fedora start-now/restart-on-change unit reconciliation\n'
test_media_renders
printf 'PASS Fedora OwnTone/Navidrome config renders (managed keys only, idempotent)\n'
test_media_access
printf 'PASS Fedora media library link and service-user HOME ACL (only when missing)\n'
test_wazuh_manager_gating
printf 'PASS Fedora manager-gated Wazuh configuration and enablement\n'