#!/usr/bin/env bash
#
# Idempotent Arch Linux workstation setup. Replaces the former comtrya
# manifest arch_workstation.yaml (comtrya is unmaintained upstream).
#
# Run as your normal user - NOT root - from any directory: the config payloads
# are resolved relative to this script (files/). Privileged steps go through
# sudo. AUR review/install remains interactive and deliberately does not inherit
# a script-managed sudo keepalive.
# AUR builds (makepkg/yay) refuse to run as root, which is why the script
# itself must not.
#
# Profiles: core (the default) is the full developer workstation - every
# toolchain, editor, agent, browser and admin tool. full adds games (Steam,
# the lib32 graphics stack and [multilib], game AUR packages) and
# desktop media extras (Brasero, Video Downloader, MakeMKV). games stands
# alone - it is not added on top of core or full and touches nothing else:
# it enables [multilib] and the LAN game-packages repository, then installs
# every game that repository publishes (see lib/select-games.awk: GOG builds
# before Steam before other sources, and the largest are left out when the
# set would leave less than 20% of the /opt filesystem free), and opens every
# game's hosting/discovery ports to the LAN through the firewalld policy
# workstation-games once core/full has set up firewalld. games-repo also
# stands alone and does only the games profile's repository setup ([multilib],
# the game-packages repository and its key, then pacman -Syu so both sync):
# no games, no firewall policy, nothing from core or full.
#
# Modes: --dry-run prints the selected plan offline (no sudo, network, pacman
# or writes; works on any host). --check reports CURRENT/DRIFT read-only, no
# sudo or network (exit 0 converged, 2 drift, 1 error). Without either, the
# plan is applied.
#
# Safe to re-run: every step checks state first, config files are rewritten
# only when their content, type, mode, or ownership differs, and the follow-ups that only a
# real change needs (grub-mkconfig, sysctl reload, dconf update) run only
# then. Package steps install only what is missing, so a converged system is
# a fast no-op - with one deliberate exception: the official-repo step is a
# full `pacman -Syu` (partial upgrades are unsupported on Arch), so a re-run
# also applies pending updates. --no-upgrade skips that sync/upgrade and the
# AUR/rustup updates; it requires existing sync databases and risks a partial
# upgrade, so use it only for short offline-ish reruns.
#
# What it does, in order:
#   1. full only: enables [multilib] in /etc/pacman.conf (core leaves it as is);
#      every profile adds the LAN's game-packages repository (crossdock on enthoo): its
#      signing key, pinned by fingerprint and locally signed in pacman's
#      keyring, and an `Include = /etc/pacman.d/game-packages.conf` line. That
#      file holds the [game-packages] section only while crossdock answers;
#      /usr/local/libexec/game-packages-repo rewrites it from a NetworkManager
#      dispatcher hook and the daily pacman-update job, so pacman -Syu keeps
#      working off the LAN (pacman fails a sync when any repository is down)
#   2. pacman -Syu, replaces jre-openjdk and distro rust with jdk-openjdk and
#      rustup, then installs the official-repo package set, the packages
#      game-packages publishes (balun, tributary, transom, crossdock, carryout; full adds
#      the Pangea games including jm2's Cro-Mag Rally fork, and steamcmd) from
#      that repository while crossdock answers (their AUR builds otherwise),
#      and the per-user rustup stable toolchain (rustfmt, clippy, rust-analyzer)
#   3. installs dotfiles (~/.bashrc, ~/.vimrc) and system config from files/:
#      /etc/default/grub (+ grub-mkconfig), /etc/bash.bashrc, /etc/locale.conf,
#      locale generation, the inotify sysctl limit, zram, the daily
#      pacman-update cron job, vi -> vim
#   4. generates and validates dracut images before removing mkinitcpio
#   5. enables the service set (bluetooth, chrony, cronie, cups, gdm, ...)
#   6. GNOME desktop defaults as system dconf keyfiles (plus the
#      /etc/dconf/profile/user that Arch lacks): Cantarell UI fonts,
#      minimize/maximize/close, weekday clock, battery percentage, dark style,
#      the classic GNOME icon theme (AUR gnome-icon-theme), Files' detailed
#      dates and mixed folder/file sorting, dock layout and favorites, the enabled extensions, Freon's per-platform
#      CPU/GPU panel sensors; retires Dash to Panel and Vitals; merges the
#      required extensions into an existing user list; then publishes
#      ~/.config/monitors.xml to GDM and applies the GDM font setting
#   7. installs the self-updating native AI tools: the Antigravity 2.0+
#      AppImage (user-owned under /opt/Antigravity so it can update itself,
#      run through FUSE 2) and its CLI from checksummed vendor manifests, plus
#      Claude Code and Codex CLI from their official native installers under
#      ~/.local. Reruns keep a copy that updated itself rather than downgrade
#      it, and the AUR/pacman antigravity, antigravity-cli, claude-code and
#      openai-codex packages they replace are removed. OpenCode (CLI and
#      desktop) and goose (CLI and Desktop) are purged before the package
#      steps, as are the retired Lutris package (its game installs and
#      settings in the home directory stay) and Node.js/npm (with unused
#      dependencies); Crush comes from Charm's crush-bin AUR package (step 12)
#   8. ClamAV: freshclam daemon + one-time DB bootstrap, clamav-daemon (socket
#      path /run/clamav/clamd.ctl), notify-only on-access scanning of the
#      invoking user's ~/Downloads, and a mount-table watcher that
#      read-only-scans each newly mounted USB/removable drive under /run/media
#      (never whole-/home on-access: the DDD watch cannot follow later mounts)
#   9. firewalld: a custom workstation default zone (SSH and Plex Remote
#      Access on 32400/tcp broadly reachable because WAN port forwarding is in
#      use; everything else rejected) plus a
#      source-bound workstation-lan zone for the LAN 192.168.0.0/23 (plus its
#      IPv6 ULA prefix and link-local) and the SD-WAN 192.168.2.0/23 with the profile's LAN services (full adds
#      Cro-Mag Rally's; the games profile opens every game's through its
#      own workstation-games policy once core/full has set up firewalld)
#  10. auditd (Arch's kernel builds CONFIG_AUDIT=y, so no audit=1 kernel
#      parameter is needed and /etc/default/grub stays untouched) with curated
#      high-signal rules (identity/auth, sudoers, sshd, unit/cron/shell-rc
#      persistence, module loads, time changes, mounts, auditd itself; no
#      per-execve logging)
#  11. AIDE config-scoped to /etc, /usr/local and /root (pacman -Qkk already
#      verifies package-owned files), daily check via systemd timer; the
#      database is initialized after the AUR phase, when the AUR-built aide
#      binary exists
#  12. bootstraps yay (yay-bin from the AUR), interactively reviews/updates
#      installed AUR packages (including VCS/devel packages), and installs the
#      requested AUR set (including aide and wazuh-agent)
#  13. after the AUR phase: initializes the AIDE database once, enables the
#      AIDE timer, and configures/starts the Wazuh agent for
#      --wazuh-manager/WAZUH_MANAGER (installed but left disabled without it:
#      no manager exists yet and an agent newer than its manager cannot
#      connect)

set -euo pipefail

#--- Config -----------------------------------------------------------------
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FILES=${SCRIPT_DIR}/files
# crossdock's signing key for the LAN game-packages repository (full profile).
GAME_PACKAGES_KEY=${FILES}/keys/game-packages.asc
GAME_PACKAGES_KEY_FPR=38C92DEA894BB3E48C50D6F0B48EFCBE62AAFAB2
GAME_PACKAGES_CONF=/etc/pacman.d/game-packages.conf
GAME_PACKAGES_INCLUDE="Include = ${GAME_PACKAGES_CONF}"
GAME_PACKAGES_TOGGLE=/usr/local/libexec/game-packages-repo
# The games profile: lib/select-games.awk picks from everything game-packages
# publishes except these whole names (jm2 tools, servers, libraries and
# runtimes: the games depend on what they need), keeping
# GAMES_RESERVE_PERCENT of the filesystem holding GAMES_TARGET free.
SELECT_GAMES_AWK=${SCRIPT_DIR}/lib/select-games.awk
GAMES_EXCLUDE='(balun|carryout|crossdock|switchworks|transom|tributary)(-bin)?|netatalk-appletalk|owntone-server|geysermc-bin|knockoutcity-server|agelanserver(-companion)?-bin|dxvk-bin|gamelaunch|gbe-fork-bin|xlln-bin|wine-ipv6only|umu-launcher|steamcmd|gconf|gtk2|openssl-1[.]0|xf86miscproto|lib[a-z0-9_.+-]*'
# Games whose build wins over the usual GOG-first order (whole names), because
# it is the one that plays over the LAN with the other PCs: broforce-steam has
# Goldberg and a fix for its join race (GOG's Broforce has no offline LAN
# play); Serious Sam 2 and Trine 1-3 take their Windows builds, which Windows
# PCs run too (the native Linux ports are other versions); wreckfest-wine-steam
# gets its LAN player ID from Goldberg, while GOG's Wreckfest derives it from
# the Windows user name, which umu/Proton reports as "steamuser" on every PC,
# so two Linux PCs on umu kick each other ("Already Logged In"). An installed
# copy from another source is kept, except for the GAMES_SWAP games.
GAMES_PREFER='broforce-steam|serioussam2-wine-steam|trine-wine-gog|trine2-wine-gog|trine3-wine-gog|wreckfest-wine-steam'
# GAMES_PREFER games that replace an installed alternative of theirs (removed
# right before the preferred one installs): all of them, so every PC ends up on
# the build that plays with the others. Saves from a replaced native Serious
# Sam 2 or Trine stay in the home directory but aren't moved to the Wine build.
# A replaced game's installed DLC (GOG Wreckfest's season passes) goes with it.
GAMES_SWAP='broforce-steam|serioussam2-wine-steam|trine-wine-gog|trine2-wine-gog|trine3-wine-gog|wreckfest-wine-steam'
# The games profile takes the games under GAMES_SPLIT_BYTES of installed size,
# big-games the ones at or over it (with their other sources, DLC and
# engines; see lib/select-games.awk).
GAMES_SPLIT_BYTES=$(( 50 * 1024 * 1024 * 1024 ))
GAMES_TARGET=/opt
GAMES_RESERVE_PERCENT=20
# Consecutive games share one transaction up to this many bytes.
GAMES_BATCH_BYTES=$((16 * 1024 * 1024 * 1024))
YAY_AUR_URL=https://aur.archlinux.org/yay-bin.git
YAY_VCS_DB=${XDG_CACHE_HOME:-${HOME}/.cache}/yay/vcs.json
WAZUH_MANAGER=${WAZUH_MANAGER:-}
RUST_COMPONENTS=(rustfmt clippy rust-analyzer)
# Native, self-updating AI tools (x86_64 only, like the rest of this package set).
ANTIGRAVITY_INSTALL_DIR=/opt/Antigravity
ANTIGRAVITY_COMMAND_LINK=/usr/local/bin/antigravity
ANTIGRAVITY_DESKTOP_FILE=/usr/share/applications/antigravity.desktop
ANTIGRAVITY_ICON_FILE=/usr/share/icons/hicolor/512x512/apps/antigravity.png
ANTIGRAVITY_DESKTOP_MANIFEST_URL=https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/manifest/latest-x64-linux.yml
ANTIGRAVITY_DESKTOP_URL_SUFFIX=/linux-x64/Antigravity.AppImage
ANTIGRAVITY_CLI_MANIFEST_URL=https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json
ANTIGRAVITY_CLI_URL_SUFFIX=/linux-x64/cli_linux_x64.tar.gz
ANTIGRAVITY_VERSION=
ANTIGRAVITY_DESKTOP_URL=
ANTIGRAVITY_DESKTOP_SHA512=
ANTIGRAVITY_DESKTOP_SIZE=
ANTIGRAVITY_CLI_VERSION=
ANTIGRAVITY_CLI_URL=
ANTIGRAVITY_CLI_ARCHIVE_SHA512=
ARCH=x86_64
CODEX_INSTALLER_URL=https://chatgpt.com/codex/install.sh
CLAUDE_INSTALLER_URL=https://claude.ai/install.sh
# Packages the native installs replace; none of them can update in place.
RETIRED_AI_PKGS=(antigravity antigravity-cli claude-code openai-codex)
# OpenCode (CLI and desktop) is retired in favor of Crush.
OPENCODE_PKGS=(opencode opencode-bin opencode-desktop opencode-desktop-bin)
# Replaced by Dash to Dock and Freon (+ System Monitor).
RETIRED_GNOME_EXTENSION_PKGS=(gnome-shell-extension-dash-to-panel gnome-shell-extension-vitals)
RETIRED_GNOME_EXTENSION_UUIDS=dash-to-panel@jderose9.github.com,Vitals@CoreCoding.com
# goose (CLI and Desktop) is retired: what earlier runs installed is removed.
# Its config and sessions under ~/.config/goose and ~/.local/share/goose stay.
GOOSE_DESKTOP_FLATPAK=io.github.block.Goose
GOOSE_DESKTOP_MARKER=${XDG_STATE_HOME:-${HOME}/.local/state}/lan-ipxe/goose-desktop.release
# Node.js and npm are retired on every workstation (removed with unused deps).
NODEJS_RETIRED_PKGS=(npm nodejs nodejs-lts-krypton nodejs-lts-jod nodejs-lts-iron)
# Switchworks (coding-agent control plane) is not in the AUR; its GitHub
# releases ship an Arch package, verified against the release's SHA-256.
SWITCHWORKS_RELEASE_API=https://api.github.com/repos/jm2/switchworks/releases/latest
SWITCHWORKS_ASSET=switchworks-x86_64.pkg.tar.zst
RUST_TOOLCHAIN=stable-x86_64-unknown-linux-gnu
# Arch's rust split packages all pin the rust package version, which rustup's
# unversioned provides cannot satisfy, so they leave together; the standalone
# rust-analyzer package goes too because rustup ships that component.
RUST_DISTRO_PKGS=(rust rust-src rust-musl rust-wasm rust-aarch64-gnu
                  rust-aarch64-musl lib32-rust-libs rust-analyzer)

# Official repositories, core profile (groups are fine: gnome, gnome-circle,
# gnome-extra, vulkan-devel are expanded before the installed-check)
PKGS_OFFICIAL_CORE=(
  android-tools
  archlinux-appstream-data
  arp-scan
  audit
  base-devel
  bash-completion
  bash-preexec
  bison
  bluez
  bluez-utils
  boost
  cantarell-fonts
  ccache
  cdrtools
  chrony
  clang
  chromium
  code
  cmake
  cockpit
  cockpit-files
  cockpit-packagekit
  cockpit-podman
  cockpit-storaged
  colordiff
  copr-cli
  cronie
  cups
  cups-pk-helper
  curl
  dos2unix
  dracut
  efibootmgr
  erofs-utils
  firewalld
  flatpak
  flex
  freerdp
  fuse2
  gcc
  gdb
  git
  github-cli
  glslang
  gmp
  gnome
  gnome-circle
  gnome-extra
  gnome-firmware
  gnome-shell-extension-appindicator
  gnome-shell-extension-desktop-icons-ng
  # Arch bundles System Monitor here; Fedora splits it into its own RPM.
  gnome-shell-extensions
  go
  gparted
  gradle
  grub
  gst-plugin-pipewire
  gst-plugins-ugly
  hivex
  htop
  icoutils
  jdk-openjdk
  jq
  less
  libgtop # Optional upstream, required by the System Monitor shell extension.
  libmpc
  libpulse
  libsecret
  libva-intel-driver
  libva-nvidia-driver
  libva-utils
  libxcursor
  libxfixes
  libxi
  libxrandr
  libxss
  libxtst
  linux
  linux-firmware
  linux-headers
  linux-lts
  linux-lts-headers
  lldb
  lm_sensors # Freon's sensor source; also read when rendering its panel defaults.
  llvm
  lvm2
  maven
  mesa
  mesa-utils
  mingw-w64-gcc
  mpfr
  mpv
  nano
  ndisc6
  net-snmp
  net-tools
  networkmanager
  nmap
  noto-fonts
  noto-fonts-cjk
  noto-fonts-extra
  nvidia-open
  nvidia-open-lts
  nvidia-utils
  opencl-mesa
  openssh
  pacman-contrib
  perf
  perl
  pipewire
  pipewire-alsa
  pipewire-jack
  pipewire-pulse
  power-profiles-daemon
  ptyxis
  python
  qemu-user-static
  qemu-user-static-binfmt
  rpm-tools
  rsync
  ruby
  # Rust comes only from rustup; the toolchain is installed per user below.
  rustup
  screen
  sdl3
  seahorse
  smbclient
  sof-firmware
  sudo
  swig
  system-config-printer
  testssl.sh
  texinfo
  tmux
  tree
  unarchiver
  uv
  vim
  vlc
  vulkan-devel
  vulkan-intel
  vulkan-mesa-layers
  vulkan-radeon
  wayland-protocols
  wget
  which
  wireplumber
  wpa_supplicant
  xdotool
  xorg-server-xvfb
  yt-dlp
  zed
  zlib-static
  zram-generator
)

# Official repositories added by the full profile: games, the 32-bit graphics
# stack that exists for Steam/Wine (needs [multilib]), and desktop media apps
PKGS_OFFICIAL_FULL=(
  brasero
  lib32-libva-intel-driver
  lib32-vulkan-asahi
  lib32-vulkan-broadcom
  lib32-vulkan-dzn
  lib32-vulkan-freedreno
  lib32-vulkan-gfxstream
  lib32-vulkan-intel
  lib32-vulkan-nouveau
  lib32-vulkan-panfrost
  lib32-vulkan-powervr
  lib32-vulkan-radeon
  lib32-vulkan-swrast
  lib32-vulkan-virtio
  # Local LLM runtime, not a toolchain: ollama-cuda pulls in CUDA (~6.4 GB with
  # it). The split backends are co-installable and depend on the base ollama.
  ollama-cuda
  ollama-vulkan
  steam
  video-downloader
  wine
)

# AUR (via yay), core profile. aide, rasdaemon and wazuh-agent live here
# because none is in the official repositories; the AIDE database, rasdaemon
# and the Wazuh enablement therefore run after the AUR phase (step 13).
PKGS_AUR_CORE=(
  aide
  android-ndk
  android-sdk-build-tools
  android-sdk-cmdline-tools-latest
  android-sdk-platform-tools
  android-studio
  # Charm's own AUR package (published by its release pipeline).
  crush-bin
  downgrade
  gnome-icon-theme
  gnome-icon-theme-symbolic
  gnome-shell-extension-dash-to-dock
  gnome-shell-extension-freon
  google-chrome
  hfsutils
  lineageos-devel
  mingw-w64-zlib
  mstflint
  ookla-speedtest-bin
  payload-dumper-go-bin
  powershell-bin
  qdl
  rasdaemon
  sit-git
  ventoy-bin
  wazuh-agent
)

# AUR packages added by the full profile: games, game launchers/compat tools,
# and desktop media
PKGS_AUR_FULL=(
  airshipper
  lgogdownloader
  luxtorpeda-bin
  maelstrom
  makemkv
  maniadrive
  openarena
  tremulous-grangerhub-bin
  tuxracer
  unigine-heaven
)

# Packages the LAN's game-packages repository (crossdock on enthoo) publishes,
# as "repository package|AUR fallback". They install from the repository
# whenever crossdock answers, which also replaces an AUR build installed
# earlier: a same-named one is upgraded from the repository by the next sync,
# a differently named one is removed for its repository successor. Off the
# LAN, or while the repository does not publish a package yet, the AUR
# fallback installs in the AUR phase instead.
GAME_REPO_PKGS_CORE=(
  "balun-bin|balun-bin"
  "carryout-bin|carryout-bin"
  "crossdock-bin|crossdock-bin"
  "transom-bin|transom-bin"
  "tributary-bin|tributary-bin"
)
GAME_REPO_PKGS_FULL=(
  "bugdom|bugdom"
  "bugdom2|bugdom2"
  # jm2's LAN-multiplayer fork; replaces the source-built AUR package.
  "cro-mag-rally-net-bin|cro-mag-rally-net"
  # Upstream's DXVK, which gamelaunch links into Wine prefixes (game-packages
  # backports the AUR package of the same name).
  "dxvk-bin|dxvk-bin"
  "mightymike|mightymike"
  "nanosaur|nanosaur"
  "nanosaur2|nanosaur2"
  "ottomatic|ottomatic"
  "steamcmd|steamcmd"
)

SERVICES=(
  bluetooth.service
  chronyd.service
  cronie.service
  cups.service
  gdm.service
  gnome-remote-desktop.service
  NetworkManager-dispatcher.service
  NetworkManager-wait-online.service
  NetworkManager.service
  sshd.service
)

# Config payloads as owner|source under files/|destination|mode. --check and
# --dry-run read this list; the apply steps below install each entry with
# put_file next to the follow-up its change requires. The two *rendered*
# security configs (/etc/clamav/clamd.conf and
# /etc/firewalld/zones/workstation-lan.xml, both generated from the invoking
# user's HOME and the selected profile) are deliberately not listed here; they
# have dedicated apply and check logic around render_clamd_config and
# render_lan_zone instead.
MANAGED_FILES=(
  "user|bashrc|${HOME}/.bashrc|0644"
  "user|vimrc|${HOME}/.vimrc|0644"
  "root|grub|/etc/default/grub|0644"
  "root|etc/bash.bashrc|/etc/bash.bashrc|0644"
  "root|etc/locale.conf|/etc/locale.conf|0644"
  "root|etc/pacman.d/mirrorlist|/etc/pacman.d/mirrorlist|0644"
  "root|etc/sysctl.d/99-inotify.conf|/etc/sysctl.d/99-inotify.conf|0644"
  "root|etc/systemd/zram-generator.conf|/etc/systemd/zram-generator.conf|0644"
  "root|etc/cron.daily/pacman-update|/etc/cron.daily/pacman-update|0755"
  "root|etc/dconf/db/gdm.d/10-font-settings|/etc/dconf/db/gdm.d/10-font-settings|0644"
  "root|etc/dconf/profile/user|/etc/dconf/profile/user|0644"
  "root|etc/dconf/db/local.d/00-workstation|/etc/dconf/db/local.d/00-workstation|0644"
  "root|etc/xdg/gnome-mimeapps.list|/etc/xdg/gnome-mimeapps.list|0644"
  "root|etc/dconf/db/local.d/10-shell-arch|/etc/dconf/db/local.d/10-shell|0644"
  "root|usr/local/share/icons/gnome-adwaita/index.theme|/usr/local/share/icons/gnome-adwaita/index.theme|0644"
  "root|etc/audit/rules.d/50-workstation.rules|/etc/audit/rules.d/50-workstation.rules|0644"
  "root|etc/aide.conf|/etc/aide.conf|0644"
  "root|etc/firewalld/zones/workstation.xml|/etc/firewalld/zones/workstation.xml|0644"
  "root|etc/firewalld/services/navidrome.xml|/etc/firewalld/services/navidrome.xml|0644"
  "root|etc/firewalld/services/owntone.xml|/etc/firewalld/services/owntone.xml|0644"
  "root|etc/firewalld/services/plexmediaserver.xml|/etc/firewalld/services/plexmediaserver.xml|0644"
  "root|etc/firewalld/services/steam-streaming.xml|/etc/firewalld/services/steam-streaming.xml|0644"
  "root|etc/firewalld/services/transmission.xml|/etc/firewalld/services/transmission.xml|0644"
  "root|etc/firewalld/services/iperf3.xml|/etc/firewalld/services/iperf3.xml|0644"
  "root|etc/firewalld/services/lancache.xml|/etc/firewalld/services/lancache.xml|0644"
  "root|etc/firewalld/services/plex-remote.xml|/etc/firewalld/services/plex-remote.xml|0644"
  "root|etc/firewalld/services/hdhomerun-discovery.xml|/etc/firewalld/services/hdhomerun-discovery.xml|0644"
  "root|etc/firewalld/services/jellyfin-discovery.xml|/etc/firewalld/services/jellyfin-discovery.xml|0644"
  "root|etc/systemd/system/clamav-clamonacc.service.d/50-arch-workstation.conf|/etc/systemd/system/clamav-clamonacc.service.d/50-arch-workstation.conf|0644"
  "root|etc/systemd/system/clamav-media-scan.service|/etc/systemd/system/clamav-media-scan.service|0644"
  "root|usr/local/libexec/clamav-media-scan|/usr/local/libexec/clamav-media-scan|0755"
  "root|etc/systemd/system/aide-check.service|/etc/systemd/system/aide-check.service|0644"
  "root|etc/systemd/system/aide-check.timer|/etc/systemd/system/aide-check.timer|0644"
  "root|etc/systemd/system/freon-sensors.service|/etc/systemd/system/freon-sensors.service|0644"
  "root|usr/local/libexec/freon-sensors|/usr/local/libexec/freon-sensors|0755"
  "root|usr/local/libexec/game-packages-repo|/usr/local/libexec/game-packages-repo|0755"
  "root|etc/NetworkManager/dispatcher.d/50-game-packages|/etc/NetworkManager/dispatcher.d/50-game-packages|0755"
)

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m==> WARNING:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m==> ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# pkg_installed NAME: the package named NAME itself is installed. pacman -Q
# NAME also succeeds for an installed package that only provides NAME, and
# prints that package instead (rustup provides rust, rust-src, rust-analyzer
# and more), so anything that removes or reports a package by name asks this.
pkg_installed() {
  local line
  line=$(pacman -Q "$1" 2>/dev/null) || return 1
  [[ ${line%% *} == "$1" ]]
}

usage() {
  cat <<USAGE
Usage: ${0##*/} [--profile core|full|games|big-games|games-repo] [--check | --dry-run] [--no-upgrade]
       [--wazuh-manager HOST] [--keep-free PERCENT]
       ${0##*/} -h|--help

Idempotent Arch Linux workstation setup: official + AUR package sets, the
rustup toolchain, dotfiles and system config from files/, services, GDM
settings. Run as your normal user (sudo is used for the privileged steps);
safe to re-run at any time.

  --profile core   developer workstation: every toolchain, editor, agent,
                   browser and admin tool (default)
  --profile full   core plus games, [multilib]/lib32 and desktop media extras
  --profile games  on its own (not on top of core/full): [multilib], the LAN
                   game-packages repository and every game it publishes
                   (GOG before Steam before other sources), leaving at
                   least ${GAMES_RESERVE_PERCENT}% of the ${GAMES_TARGET} filesystem free;
                   only games under $(( GAMES_SPLIT_BYTES / 1024 / 1024 / 1024 )) GiB installed
  --profile big-games
                   the games profile for the games of $(( GAMES_SPLIT_BYTES / 1024 / 1024 / 1024 )) GiB installed or more
  --keep-free PERCENT
                   games and big-games: keep PERCENT (0-99) of the ${GAMES_TARGET}
                   filesystem free instead of ${GAMES_RESERVE_PERCENT}%. 0 or 1 lets the games
                   fill nearly all of it; pacman still refuses a game that does
                   not fit, and a smaller reserve means smaller transactions
  --profile games-repo
                   on its own: only the repository setup of the games profile
                   ([multilib], game-packages, pacman -Syu); installs no games
                   and nothing from core/full
  --dry-run        print the selected plan offline and exit 0; no sudo,
                   network, pacman or writes
  --check          report CURRENT/DRIFT read-only without sudo or network;
                   exit 0 converged, 2 drift, 1 error
  --no-upgrade     skip pacman -Syu and AUR/rustup updates; install missing
                   packages from the existing sync databases (refused when a
                   repository database is missing; risks a partial upgrade)
  --wazuh-manager HOST
                   after the AUR phase, write HOST into the Wazuh agent
                   configuration and enable plus start wazuh-agent (also via
                   \$WAZUH_MANAGER). Without it the agent stays installed but
                   disabled: no manager exists yet, and an agent newer than
                   its manager cannot connect.
USAGE
}

PROFILE=core
MODE=apply
NO_UPGRADE=0
GAMES_KEEP_FREE=
while (( $# )); do
  case $1 in
    -h|--help) usage; exit 0 ;;
    --profile)
      (( $# >= 2 )) || { usage >&2; die "--profile requires core, full, games, big-games or games-repo"; }
      case $2 in
        core|full|games|big-games|games-repo) PROFILE=$2 ;;
        *) usage >&2; die "Invalid profile: $2 (expected core, full, games, big-games or games-repo)" ;;
      esac
      shift
      ;;
    --check|--dry-run)
      [[ ${MODE} == apply ]] || { usage >&2; die "--check and --dry-run are mutually exclusive"; }
      MODE=${1#--}
      ;;
    --no-upgrade) NO_UPGRADE=1 ;;
    --wazuh-manager)
      (( $# >= 2 )) || { usage >&2; die "--wazuh-manager requires a host name or address"; }
      WAZUH_MANAGER=$2
      shift
      ;;
    --keep-free)
      (( $# >= 2 )) || { usage >&2; die "--keep-free requires a percentage from 0 to 99"; }
      [[ $2 =~ ^[0-9]{1,2}$ ]] || { usage >&2; die "--keep-free takes a whole percentage from 0 to 99: $2"; }
      GAMES_KEEP_FREE=$(( 10#$2 ))
      shift
      ;;
    *) usage >&2; die "Unknown option: $1" ;;
  esac
  shift
done
if [[ -n ${GAMES_KEEP_FREE} ]]; then
  [[ ${PROFILE} == games || ${PROFILE} == big-games ]] \
    || { usage >&2; die "--keep-free applies to the games and big-games profiles"; }
  GAMES_RESERVE_PERCENT=${GAMES_KEEP_FREE}
fi
if [[ -n ${WAZUH_MANAGER} && ! ${WAZUH_MANAGER} =~ ^[A-Za-z0-9._:-]+$ ]]; then
  die "--wazuh-manager must be a host name or address: ${WAZUH_MANAGER}"
fi

# select_profile <core|full>: rebuild PKGS_OFFICIAL, PKGS_AUR and GAME_REPO_PKGS from the core
# lists plus, for full, the game/media extras. Safe to call repeatedly.
PKGS_OFFICIAL=()
PKGS_AUR=()
GAME_REPO_PKGS=()
FIREWALL_LAN_SERVICES=()
select_profile() {
  case $1 in
    core|full) ;;
    *) die "Invalid profile: $1" ;;
  esac
  PKGS_OFFICIAL=("${PKGS_OFFICIAL_CORE[@]}")
  PKGS_AUR=("${PKGS_AUR_CORE[@]}")
  GAME_REPO_PKGS=("${GAME_REPO_PKGS_CORE[@]}")
  # LAN-reachable services for the source-bound workstation-lan zone. SSH is
  # listed too: firewalld puts each packet in exactly one zone, so LAN peers
  # never fall through to the default workstation zone (where SSH stays
  # broadly reachable for WAN port forwarding) and would otherwise be
  # rejected. GNOME Remote Desktop (rdp), Cockpit and printing discovery
  # (ipp-client, mdns) are core. The media servers, Transmission, iperf3,
  # LanCache, NFS (v4 plus the v3 mountd/rpcbind surface) and Samba are not
  # installed by this script but run by hand on some Arch hosts, so their
  # ports open in every profile. hdhomerun-discovery and jellyfin-discovery
  # admit the replies to Balun's and Tributary's (core) broadcast discovery,
  # which connection tracking does not match.
  FIREWALL_LAN_SERVICES=(ssh cockpit rdp ipp-client mdns iperf3
    hdhomerun-discovery jellyfin-discovery
    plexmediaserver navidrome owntone transmission
    lancache nfs mountd rpc-bind samba)
  if [[ $1 == full ]]; then
    PKGS_OFFICIAL+=("${PKGS_OFFICIAL_FULL[@]}")
    PKGS_AUR+=("${PKGS_AUR_FULL[@]}")
    GAME_REPO_PKGS+=("${GAME_REPO_PKGS_FULL[@]}")
    # Steam joins the LAN zone with the full profile that installs it, as
    # does Cro-Mag Rally (GAME_REPO_PKGS_FULL), the one networked game full
    # installs; the games profile opens the rest through its own policy.
    FIREWALL_LAN_SERVICES+=(steam-streaming game-cro-mag-rally)
  fi
}
# The games profile has no package lists of its own: select_games decides.
# games-repo installs no packages at all.
[[ ${PROFILE} == games || ${PROFILE} == big-games || ${PROFILE} == games-repo ]] || select_profile "${PROFILE}"

#--- Helpers ----------------------------------------------------------------
# game_packages_key_fpr: the primary-key fingerprints in the vendored crossdock
# key file, one per line (signing subkeys are not listed). Exactly one, the
# pinned one, is accepted.
game_packages_key_fpr() {
  gpg --batch --show-keys --with-colons -- "${GAME_PACKAGES_KEY}" 2>/dev/null \
    | awk -F: '$1 == "pub" { want = 1; next } $1 == "sub" { want = 0 } $1 == "fpr" && want { print toupper($10); want = 0 }'
}

# game_packages_key_trusted: true when pacman's keyring holds the crossdock key
# with full validity, which a local signature (pacman-key --lsign-key) gives.
# Read-only, so --check can run it without sudo.
game_packages_key_trusted() {
  gpg --homedir /etc/pacman.d/gnupg --no-permission-warning --no-auto-check-trustdb \
      --batch --with-colons --list-keys -- "${GAME_PACKAGES_KEY_FPR}" 2>/dev/null \
    | awk -F: '$1 == "pub" { found = 1; ok = ($2 == "f" || $2 == "u") } END { exit !(found && ok) }'
}

# game_packages_repo_synced: true when pacman has [game-packages] (crossdock
# answered at the last network change) and its sync database is present.
game_packages_repo_synced() {
  pacman-conf --repo-list 2>/dev/null | grep -qx game-packages \
    && pacman -Sl game-packages &>/dev/null
}

# install_game_repo_pkgs: installs GAME_REPO_PKGS from game-packages when it is
# reachable (replacing differently named AUR builds) and otherwise leaves each
# missing one's AUR fallback in GAME_REPO_AUR_FALLBACK for the AUR phase. A
# package the reachable repository does not publish (yet) falls back the same
# way, so adding one here never waits on crossdock.
GAME_REPO_AUR_FALLBACK=()
install_game_repo_pkgs() {
  local entry repo aur want=() replace=() unpublished=()
  GAME_REPO_AUR_FALLBACK=()
  if ! game_packages_repo_synced; then
    for entry in "${GAME_REPO_PKGS[@]}"; do
      repo=${entry%%|*} aur=${entry#*|}
      pkg_installed "${repo}" || GAME_REPO_AUR_FALLBACK+=("${aur}")
    done
    note "game-packages unreachable: ${GAME_REPO_AUR_FALLBACK[*]:-nothing} from the AUR instead this run"
    return 0
  fi
  for entry in "${GAME_REPO_PKGS[@]}"; do
    repo=${entry%%|*} aur=${entry#*|}
    if ! pacman -Si "game-packages/${repo}" &>/dev/null; then
      unpublished+=("${repo}")
      pkg_installed "${repo}" || GAME_REPO_AUR_FALLBACK+=("${aur}")
      continue
    fi
    pkg_installed "${repo}" && (( NO_UPGRADE )) && continue
    if [[ ${aur} != "${repo}" ]] && pkg_installed "${aur}"; then
      (( NO_UPGRADE )) && continue
      replace+=("${aur}")
    elif (( NO_UPGRADE )) && pkg_installed "${aur}"; then
      continue
    fi
    want+=("${repo}")
  done
  if (( ${#replace[@]} )); then
    sudo pacman -Rns --noconfirm "${replace[@]}" \
      || die "could not remove AUR builds replaced by game-packages: ${replace[*]}"
    note "removed AUR builds replaced by game-packages: ${replace[*]}"
  fi
  if (( ${#want[@]} )); then
    sudo pacman -S --needed --noconfirm "${want[@]}" \
      || die "could not install from game-packages: ${want[*]}"
    for repo in "${want[@]}"; do
      pkg_installed "${repo}" || die "${repo} is not installed after installing it from game-packages"
    done
  fi
  (( ${#unpublished[@]} )) \
    && note "game-packages does not publish ${unpublished[*]}: ${GAME_REPO_AUR_FALLBACK[*]:-nothing} from the AUR instead this run"
  note "game-packages: $(( ${#GAME_REPO_PKGS[@]} - ${#unpublished[@]} )) package(s) from the LAN repository"
}

# ensure_multilib <required>: enables [multilib] (needed before any lib32-* or
# steam package can be installed) when <required> is 1 (full, games and big-games); with
# 0 (core) an already-enabled repository is left alone.
ensure_multilib() {
  local required=$1 repo_list
  log "[multilib] repository"
  repo_list=$(pacman-conf --repo-list 2>/dev/null) || die "could not read /etc/pacman.conf"
  if grep -qx multilib <<<"${repo_list}"; then
    note "enabled"
  elif (( ! required )); then
    note "not required by the core profile; left disabled"
  else
    cp -- /etc/pacman.conf "${WORK_DIR}/pacman.conf"
    sed -Ei \
      -e 's/^[[:space:]]*#[[:space:]]*\[multilib\][[:space:]]*$/[multilib]/' \
      -e '/^\[multilib\][[:space:]]*$/,/^\[/{s/^[[:space:]]*#[[:space:]]*(Include[[:space:]]*=)/\1/}' \
      "${WORK_DIR}/pacman.conf"
    repo_list=$(pacman-conf --config "${WORK_DIR}/pacman.conf" --repo-list 2>/dev/null) \
      || die "the generated pacman.conf is invalid"
    grep -qx multilib <<<"${repo_list}" \
      || die "could not enable [multilib] in a validated temporary pacman.conf"
    if [[ ! -e /etc/pacman.conf.pre-workstation ]]; then
      sudo cp -a -- /etc/pacman.conf /etc/pacman.conf.pre-workstation
      note "saved /etc/pacman.conf.pre-workstation"
    fi
    put_file -s "${WORK_DIR}/pacman.conf" /etc/pacman.conf
    repo_list=$(pacman-conf --repo-list 2>/dev/null) || die "could not re-read /etc/pacman.conf"
    grep -qx multilib <<<"${repo_list}" || die "[multilib] is still disabled after installation"
    note "enabled in /etc/pacman.conf"
  fi
}

# ensure_game_packages_repo: trusts crossdock's pinned key, installs the
# reachability toggle and its NetworkManager hook, writes the include target
# and adds the Include line to /etc/pacman.conf. Every profile uses it.
ensure_game_packages_repo() {
  log "game-packages repository (LAN)"
  [[ $(game_packages_key_fpr) == "${GAME_PACKAGES_KEY_FPR}" ]] \
    || die "files/keys/game-packages.asc is not the pinned key ${GAME_PACKAGES_KEY_FPR}"
  if game_packages_key_trusted; then
    note "signing key: trusted"
  else
    sudo pacman-key --add "${GAME_PACKAGES_KEY}"
    sudo pacman-key --lsign-key "${GAME_PACKAGES_KEY_FPR}"
    game_packages_key_trusted || die "the game-packages key is still not trusted after pacman-key --lsign-key"
    note "signing key: added and locally signed"
  fi
  put_file -s "${FILES}/usr/local/libexec/game-packages-repo" /usr/local/libexec/game-packages-repo 0755
  put_file -s "${FILES}/etc/NetworkManager/dispatcher.d/50-game-packages" /etc/NetworkManager/dispatcher.d/50-game-packages 0755
  # Write the include target first: pacman refuses a missing Include file.
  sudo "${GAME_PACKAGES_TOGGLE}"
  if grep -q '^\[game-packages\]' "${GAME_PACKAGES_CONF}"; then
    note "crossdock reachable: [game-packages] enabled"
  else
    note "crossdock unreachable: [game-packages] stays off until the LAN answers"
  fi
  if pacman_conf_has_game_packages_include; then
    note "/etc/pacman.conf: includes ${GAME_PACKAGES_CONF}"
  else
    cp -- /etc/pacman.conf "${WORK_DIR}/pacman.conf"
    printf '\n# LAN game-packages repository: the included file is empty off the LAN\n# (rewritten by %s).\n%s\n' \
      "${GAME_PACKAGES_TOGGLE}" "${GAME_PACKAGES_INCLUDE}" >>"${WORK_DIR}/pacman.conf"
    pacman-conf --config "${WORK_DIR}/pacman.conf" --repo-list >/dev/null 2>&1 \
      || die "the generated pacman.conf with the game-packages Include is invalid"
    if [[ ! -e /etc/pacman.conf.pre-workstation ]]; then
      sudo cp -a -- /etc/pacman.conf /etc/pacman.conf.pre-workstation
      note "saved /etc/pacman.conf.pre-workstation"
    fi
    put_file -s "${WORK_DIR}/pacman.conf" /etc/pacman.conf
    pacman_conf_has_game_packages_include || die "/etc/pacman.conf still lacks the game-packages Include"
  fi
}

#--- GNOME desktop helpers ---------------------------------------------------
# Desktop defaults ship as system dconf keyfiles under /etc/dconf/db/local.d:
# they apply to every account and every new account, but any value a user has
# saved still wins. Two things therefore also touch the invoking user's own
# database (only when a session bus is reachable): enabled-extensions gains any
# missing required UUID (one the user switched off stays off: GNOME records
# that in disabled-extensions), and a saved wallpaper equal to the distro
# default is reset so the shipped GNOME default shows through.
DCONF_LOCAL_DIR=/etc/dconf/db/local.d
FREON_SENSORS_KEYFILE=${DCONF_LOCAL_DIR}/20-freon-sensors

# detect_cpu_platform, render_freon_sensors (the per-platform CPU/GPU sensor
# choice) and render_freon_sensors_live live in the boot-time helper that
# freon-sensors.service runs (files/usr/local/libexec/freon-sensors), so setup,
# --check and every later boot render identically; Preflight sources it.

# strv_merge <current-strv> <remove-csv> <disabled-strv> <uuid>...: prints the
# GVariant string array of current, minus remove-csv entries, plus each uuid
# not already present or listed in disabled. Extension UUIDs never contain
# quotes or commas, so the plain text form is safe to split.
strv_items() {
  local s=${1#@as }
  s=${s#[}; s=${s%]}
  tr ',' '\n' <<<"${s}" | sed -e "s/^[[:space:]]*'//" -e "s/'[[:space:]]*$//" | sed '/^$/d'
}
strv_merge() {
  local current=$1 remove=$2 disabled=$3 uuid out=() item
  shift 3
  while IFS= read -r item; do
    [[ ,${remove}, == *",${item},"* ]] || out+=("${item}")
  done < <(strv_items "${current}")
  for uuid in "$@"; do
    printf '%s\n' "${out[@]}" | grep -Fxq -- "${uuid}" && continue
    strv_items "${disabled}" | grep -Fxq -- "${uuid}" && continue
    out+=("${uuid}")
  done
  if (( ${#out[@]} == 0 )); then
    printf '@as []\n'
  else
    printf "'%s', " "${out[@]}" | sed -e 's/, $//' -e 's/^/[/' -e 's/$/]/'
    printf '\n'
  fi
}

# user_dconf_read <key>: the invoking user's own saved value (empty when
# unset), ignoring every system database.
user_dconf_read() {
  local profile
  profile=$(mktemp) || die "could not create a temporary file"
  printf 'user-db:user\n' >"${profile}"
  DCONF_PROFILE=${profile} dconf read "$1" 2>/dev/null || true
  rm -f -- "${profile}"
}

# Games install as game-packages packages on the LAN and as Flathub Flatpaks
# off it, under different desktop IDs, and the setup moves a machine between
# the two. Each pair is "flatpak-id|package-id": a saved dock entry whose
# launcher is gone is swapped for its installed counterpart in place.
DOCK_ALIASES=(
  "io.jor.bugdom.desktop|bugdom.desktop"
  "io.jor.bugdom2.desktop|bugdom2.desktop"
  "io.jor.mightymike.desktop|mightymike.desktop"
)

# desktop_id_present <id>: a launcher with this ID exists in a data dir GNOME
# Shell reads.
APP_DATA_DIRS=("${HOME}/.local/share" "${HOME}/.local/share/flatpak/exports/share"
               /var/lib/flatpak/exports/share /usr/local/share /usr/share)
desktop_id_present() {
  local dir
  for dir in "${APP_DATA_DIRS[@]}"; do
    [[ -f ${dir}/applications/$1 ]] && return 0
  done
  return 1
}

# swap_dock_aliases <strv>: prints the favorites list with each missing
# aliased launcher replaced by its installed counterpart.
swap_dock_aliases() {
  local item pair a b out=() swapped
  while IFS= read -r item; do
    swapped=${item}
    if ! desktop_id_present "${item}"; then
      for pair in "${DOCK_ALIASES[@]}"; do
        a=${pair%%|*} b=${pair#*|}
        if [[ ${item} == "${a}" ]] && desktop_id_present "${b}"; then swapped=${b}; break; fi
        if [[ ${item} == "${b}" ]] && desktop_id_present "${a}"; then swapped=${a}; break; fi
      done
    fi
    printf '%s\n' "${out[@]}" | grep -Fxq -- "${swapped}" || out+=("${swapped}")
  done < <(strv_items "$1")
  if (( ${#out[@]} == 0 )); then
    printf '@as []\n'
  else
    printf "'%s', " "${out[@]}" | sed -e 's/, $//' -e 's/^/[/' -e 's/$/]/'
    printf '\n'
  fi
}

# Realtek USB Ethernet PHY patches that r8152 requests and linux-firmware does
# not ship yet: rtl8157-1.fw (RTL8157 5GbE, 0bda:8157) and rtl8159-1.fw
# (RTL8159 10GbE, 0bda:815a; without it the link flaps at 10G and settles at
# 1G), plus rtl8159-2.fw, which Realtek's pending QFN68/QFN100 split requests
# for the QFN100 RTL8159 (Realtek's own driver loads the same patch on both).
# files/usr/lib/firmware/rtl_nic/pack.py builds them from Realtek's GPL r8152.c
# v2.22.1 (provenance in the README there). They load into PHY RAM on each
# probe; nothing is flashed. Once the distro ships its own compressed copy of
# a file, ours (the plain name, which the kernel tries first) is removed.
RTL_USB_FW_DIR=/usr/lib/firmware/rtl_nic
RTL_USB_FW=(
  "rtl8157-1.fw|9aa2b3faf0d1f34c54e7c6fdb0400df74728b3bb3cff0a09182a7c9eb1ae509e"
  "rtl8159-1.fw|b72e6aeaea41549e29e3ecf0e13195dce9df65271058163583164a2de5ae6856"
  "rtl8159-2.fw|3526d9571ffb1b4e9ce9d0c4296ed473ba21ecc56956d56c03af83056634a691"
)
RTL_USB_FW_CHANGED=0

# rtl_usb_fw_distro <name>: prints the distro's own <name>.{xz,zst}.
rtl_usb_fw_distro() {
  local ext
  for ext in xz zst; do
    if [[ -e ${RTL_USB_FW_DIR}/$1.${ext} ]]; then
      printf '%s\n' "${RTL_USB_FW_DIR}/$1.${ext}"
      return 0
    fi
  done
  return 1
}

# rtl_usb_fw_is_ours <file> <sha256>: the file is the vendored firmware.
rtl_usb_fw_is_ours() {
  [[ -f $1 && ! -L $1 && $(sha256sum -- "$1" 2>/dev/null) == "$2 "* ]]
}

# apply_rtl_usb_firmware: installs (or retires) each file; sets
# RTL_USB_FW_CHANGED when the initramfs needs rebuilding.
apply_rtl_usb_firmware() {
  local entry name sha dst distro
  RTL_USB_FW_CHANGED=0
  for entry in "${RTL_USB_FW[@]}"; do
    name=${entry%%|*} sha=${entry#*|} dst=${RTL_USB_FW_DIR}/${entry%%|*}
    if distro=$(rtl_usb_fw_distro "${name}"); then
      if rtl_usb_fw_is_ours "${dst}" "${sha}"; then
        sudo rm -f -- "${dst}" || die "could not remove ${dst}"
        RTL_USB_FW_CHANGED=1
        note "${dst}: removed (the distro now ships ${distro})"
      else
        note "${name}: provided by the distro (${distro})"
      fi
      continue
    fi
    rtl_usb_fw_is_ours "${FILES}/usr/lib/firmware/rtl_nic/${name}" "${sha}" \
      || die "files/usr/lib/firmware/rtl_nic/${name} does not match its pinned SHA-256"
    put_file -s "${FILES}/usr/lib/firmware/rtl_nic/${name}" "${dst}"
    (( PUT_FILE_CHANGED == 0 )) || RTL_USB_FW_CHANGED=1
  done
}

# rtl_usb_fw_current <name> <sha256>: read-only mirror of
# apply_rtl_usb_firmware for one file.
rtl_usb_fw_current() {
  if rtl_usb_fw_distro "$1" >/dev/null; then
    ! rtl_usb_fw_is_ours "${RTL_USB_FW_DIR}/$1" "$2"
  else
    rtl_usb_fw_is_ours "${RTL_USB_FW_DIR}/$1" "$2"
  fi
}

# GNOME's default web browser: Google Chrome. files/etc/xdg/gnome-mimeapps.list
# sets it for everyone; reconcile_default_browser also moves the invoking
# user's own saved default to Chrome when it is still the distribution's
# Firefox (or unset), and keeps any other browser the user picked.
DEFAULT_BROWSER=google-chrome.desktop
DEFAULT_BROWSER_TYPES=(x-scheme-handler/http x-scheme-handler/https text/html application/xhtml+xml)
DISTRO_BROWSERS=(firefox.desktop org.mozilla.firefox.desktop)

# browser_default <mime-type>: the invoking user's effective default as GNOME
# resolves it (gnome-mimeapps.list is read only for a GNOME desktop; C locale
# so the message parses whatever the user's language).
browser_default() {
  LC_ALL=C XDG_CURRENT_DESKTOP=GNOME gio mime "$1" 2>/dev/null | sed -n 's/^Default application for .*: //p' || true
}

# replaceable_browser <desktop-id>: unset or the distribution's Firefox, which
# Chrome replaces; any other browser is the user's own choice.
replaceable_browser() {
  [[ -z $1 || " ${DISTRO_BROWSERS[*]} " == *" $1 "* ]]
}

# browser_check_ready: gio is there to read defaults and Chrome is installed.
browser_check_ready() {
  command -v gio >/dev/null && desktop_id_present "${DEFAULT_BROWSER}"
}

reconcile_default_browser() {
  local type current changed=0 kept=""
  if ! browser_check_ready; then
    note "default browser: needs gio and ${DEFAULT_BROWSER}; system default only (re-run once both are installed)"
    return 0
  fi
  for type in "${DEFAULT_BROWSER_TYPES[@]}"; do
    current=$(browser_default "${type}")
    [[ ${current} == "${DEFAULT_BROWSER}" ]] && continue
    if replaceable_browser "${current}"; then
      XDG_CURRENT_DESKTOP=GNOME gio mime "${type}" "${DEFAULT_BROWSER}" >/dev/null 2>&1 \
        || warn "could not make ${DEFAULT_BROWSER} the default for ${type}"
      changed=1
    else
      kept=${current}
    fi
  done
  if [[ -n ${kept} ]]; then
    note "default browser: kept your choice (${kept}) for some web types"
  elif (( changed )); then
    note "default browser: ${DEFAULT_BROWSER} (set now)"
  else
    note "default browser: ${DEFAULT_BROWSER}"
  fi
}

# default_browser_status: the --check verdict as "STATUS message" (nothing
# when there is nothing to check yet: no gio, or Chrome not installed, which
# the package check reports).
default_browser_status() {
  local type current drift="" kept=""
  browser_check_ready || return 0
  for type in "${DEFAULT_BROWSER_TYPES[@]}"; do
    current=$(browser_default "${type}")
    [[ ${current} == "${DEFAULT_BROWSER}" ]] && continue
    if replaceable_browser "${current}"; then
      drift+=" ${type}=${current:-unset}"
    else
      kept=${current}
    fi
  done
  if [[ -n ${drift} ]]; then
    printf 'DRIFT default browser:%s (not %s)\n' "${drift}" "${DEFAULT_BROWSER}"
  elif [[ -n ${kept} ]]; then
    printf 'NOTE default browser: %s for some web types (your choice; kept)\n' "${kept}"
  else
    printf 'CURRENT default browser %s\n' "${DEFAULT_BROWSER}"
  fi
}

# The app-grid Games folder (full, games, big-games and games-repo profiles) gathers
# every launcher in the freedesktop Game category, whatever installed it:
# game-packages, Flathub, or a package installed by hand. Dash to Dock cannot
# pin a folder, so, as with the macOS Dock's Games folder, the games stay out
# of the dock and its Show Applications button leads to the folder.
GAMES_FOLDER_KEYFILE=${DCONF_LOCAL_DIR}/30-games-folder
# Game launchers earlier releases pinned to the dock, dropped from a saved
# favorites list once the folder is in place.
RETIRED_DOCK_GAMES=bugdom.desktop,io.jor.bugdom.desktop,io.jor.cromagrally.desktop,mightymike.desktop,io.jor.mightymike.desktop
# Launchers listed by ID as well: Steam (package and Flathub) is in the Game
# category already, and Battle.net installed under Wine gets a launcher with
# no category. GNOME skips IDs that are not installed.
GAMES_FOLDER_APPS="['steam.desktop', 'com.valvesoftware.Steam.desktop', 'wine-Programs-Battle.net-Battle.net.desktop']"
GAMES_FOLDER_VENDOR_FALLBACK="['Utilities', 'YaST', 'Pardus']"

# strv_print <item>...: a GVariant string array.
strv_print() {
  if (( $# == 0 )); then
    printf '@as []\n'
  else
    printf "'%s', " "$@" | sed -e 's/, $//' -e 's/^/[/' -e 's/$/]/'
    printf '\n'
  fi
}

# games_folder_children <strv>: the folder list with Games first.
games_folder_children() {
  local items=(Games) item
  while IFS= read -r item; do
    [[ ${item} == Games ]] || items+=("${item}")
  done < <(strv_items "$1")
  strv_print "${items[@]}"
}

# render_games_folder: the keyfile: GNOME's own folders (the schema default,
# vendor overrides included) after Games.
render_games_folder() {
  local vendor
  vendor=$(GSETTINGS_BACKEND=memory gsettings get org.gnome.desktop.app-folders folder-children 2>/dev/null) \
    || vendor=${GAMES_FOLDER_VENDOR_FALLBACK}
  [[ -n ${vendor} ]] || vendor=${GAMES_FOLDER_VENDOR_FALLBACK}
  cat <<KEYFILE
# Managed by the workstation setup (full, games, big-games and games-repo profiles):
# an app-grid Games folder holding every launcher in the Game category.
[org/gnome/desktop/app-folders]
folder-children=$(games_folder_children "${vendor}")

[org/gnome/desktop/app-folders/folders/Games]
name='Games'
categories=['Game']
apps=${GAMES_FOLDER_APPS}
translate=false
KEYFILE
}

# apply_games_folder: installs the rendered keyfile; sets PUT_FILE_CHANGED
# like put_file.
apply_games_folder() {
  local rendered=${WORK_DIR}/30-games-folder
  render_games_folder >"${rendered}"
  put_file -s "${rendered}" "${GAMES_FOLDER_KEYFILE}"
}

# games_folder_current: read-only mirror of apply_games_folder for --check.
games_folder_current() {
  [[ -f ${GAMES_FOLDER_KEYFILE} && ! -L ${GAMES_FOLDER_KEYFILE} ]] \
    && cmp -s <(render_games_folder) "${GAMES_FOLDER_KEYFILE}"
}

# reconcile_user_games_folder: once the folder is installed, a folder list
# the user saved (GNOME writes one when folders are edited) gains Games, and
# the game launchers earlier releases pinned leave a saved dock. Needs the
# session bus.
reconcile_user_games_folder() {
  local current merged
  [[ -f ${GAMES_FOLDER_KEYFILE} ]] || return 0
  current=$(user_dconf_read /org/gnome/desktop/app-folders/folder-children)
  if [[ -n ${current} ]]; then
    if strv_items "${current}" | grep -Fxq Games; then
      note "app folders: Games folder listed"
    else
      merged=$(games_folder_children "${current}")
      dconf write /org/gnome/desktop/app-folders/folder-children "${merged}" \
        || die "could not add the Games folder to the user's app folders"
      note "app folders: Games folder added to ${merged}"
    fi
  fi
  current=$(user_dconf_read /org/gnome/shell/favorite-apps)
  if [[ -n ${current} ]]; then
    merged=$(strv_merge "${current}" "${RETIRED_DOCK_GAMES}" "@as []")
    if [[ ${merged} != "${current}" ]]; then
      dconf write /org/gnome/shell/favorite-apps "${merged}" \
        || die "could not update the user's dock favorites"
      note "favorite-apps: game launchers moved to the Games folder"
    fi
  fi
}

session_bus_reachable() {
  [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} || -S ${XDG_RUNTIME_DIR:-/run/user/${UID}}/bus ]]
}

# reconcile_user_gnome <remove-csv> <uuid>...: the per-user follow-ups above.
reconcile_user_gnome() {
  local remove=$1 current disabled merged key saved vendor schema
  shift
  if ! session_bus_reachable; then
    note "GNOME user settings: no session bus - system defaults only (log in to GNOME and re-run to merge)"
    return 0
  fi
  export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR:-/run/user/${UID}}/bus}
  current=$(user_dconf_read /org/gnome/shell/enabled-extensions)
  if [[ -z ${current} ]]; then
    note "enabled-extensions: system default (no saved user list)"
  else
    disabled=$(user_dconf_read /org/gnome/shell/disabled-extensions)
    merged=$(strv_merge "${current}" "${remove}" "${disabled:-@as []}" "$@")
    if [[ ${merged} == "${current}" ]]; then
      note "enabled-extensions: up to date"
    else
      dconf write /org/gnome/shell/enabled-extensions "${merged}" \
        || die "could not update the user's enabled-extensions"
      note "enabled-extensions: merged ${merged}"
    fi
  fi
  current=$(user_dconf_read /org/gnome/shell/favorite-apps)
  if [[ -n ${current} ]]; then
    merged=$(swap_dock_aliases "${current}")
    if [[ ${merged} != "${current}" ]]; then
      dconf write /org/gnome/shell/favorite-apps "${merged}" \
        || die "could not update the user's dock favorites"
      note "favorite-apps: game launchers swapped to the installed packaging"
    else
      note "favorite-apps: up to date"
    fi
  fi
  reconcile_user_games_folder
  for key in org.gnome.desktop.background:picture-uri org.gnome.desktop.background:picture-uri-dark; do
    schema=${key%%:*}
    saved=$(user_dconf_read "/${schema//.//}/${key#*:}")
    [[ -n ${saved} ]] || continue
    vendor=$(GSETTINGS_BACKEND=memory gsettings get "${schema}" "${key#*:}" 2>/dev/null) || continue
    if [[ ${saved} == "${vendor}" ]]; then
      dconf reset "/${schema//.//}/${key#*:}" \
        || die "could not reset ${schema} ${key#*:}"
      note "${schema} ${key#*:}: distro default reset to the GNOME default"
    fi
  done
}

# apply_freon_sensors: installs (or removes) the rendered Freon keyfile;
# sets PUT_FILE_CHANGED like put_file.
apply_freon_sensors() {
  local rendered=${WORK_DIR}/20-freon-sensors
  render_freon_sensors_live >"${rendered}" || die "could not render the Freon sensor defaults"
  if [[ -s ${rendered} ]]; then
    put_file -s "${rendered}" "${FREON_SENSORS_KEYFILE}"
  elif [[ -e ${FREON_SENSORS_KEYFILE} ]]; then
    sudo rm -f -- "${FREON_SENSORS_KEYFILE}" || die "could not remove ${FREON_SENSORS_KEYFILE}"
    PUT_FILE_CHANGED=1
    note "${FREON_SENSORS_KEYFILE}: removed (no known CPU/GPU sensor; Freon default)"
  else
    PUT_FILE_CHANGED=0
    note "Freon sensors: none recognized (Freon default average/maximum)"
  fi
}

# freon_sensors_current: read-only mirror of apply_freon_sensors for --check.
freon_sensors_current() {
  local rendered
  rendered=$(render_freon_sensors_live) || return 1
  if [[ -z ${rendered} ]]; then
    [[ ! -e ${FREON_SENSORS_KEYFILE} ]]
  else
    [[ -f ${FREON_SENSORS_KEYFILE} ]] && cmp -s <(printf '%s\n' "${rendered}") "${FREON_SENSORS_KEYFILE}"
  fi
}

# purge_retired_gnome_extensions: Dash to Panel and Vitals are replaced by
# Dash to Dock and Freon (+ System Monitor).
purge_retired_gnome_extensions() {
  local package installed=()
  for package in "${RETIRED_GNOME_EXTENSION_PKGS[@]}"; do
    pkg_installed "${package}" && installed+=("${package}")
  done
  (( ${#installed[@]} )) || return 0
  sudo pacman -Rns --noconfirm "${installed[@]}" \
    || die "could not remove retired GNOME extension package(s): ${installed[*]}"
  note "removed ${installed[*]} (replaced by Dash to Dock and Freon)"
}

#--- games profile -----------------------------------------------------------
# game_records_arch <sync-db> [local-db-dir]: lib/select-games.awk input from
# pacman's game-packages sync database (R records) and the local database (I
# records). Both are world-readable, so --check needs no sudo or network.
game_records_arch() {
  local sync_db=$1 local_db=${2:-/var/lib/pacman/local}
  local -a local_descs=("${local_db}"/*/desc)
  # shellcheck disable=SC2016 # awk program, not shell expansions
  local desc_awk='
    function flush() {
      if (name == "") return
      if (kind == "R") printf "R\t%s\t%s\t%s\t%s\t%s\n", name, size, prov, conf, deps
      else printf "I\t%s\t%s\t%s\n", name, prov, conf
      name = ""; size = 0; prov = ""; conf = ""; deps = ""
    }
    /^%[A-Z0-9]+%$/ { field = $0; if (field == "%NAME%") flush(); next }
    /^$/ { field = ""; next }
    {
      v = $0; sub(/[<>=:].*/, "", v)
      if (field == "%NAME%") name = v
      else if (field == "%ISIZE%") size = $0 + 0
      else if (field == "%PROVIDES%") prov = prov (prov == "" ? "" : " ") v
      else if (field == "%CONFLICTS%") conf = conf (conf == "" ? "" : " ") v
      else if (field == "%DEPENDS%") deps = deps (deps == "" ? "" : " ") v
    }
    END { flush() }'
  bsdtar -xOf "${sync_db}" --include='*/desc' | awk -v kind=R "${desc_awk}" || return 1
  [[ -e ${local_descs[0]} ]] || return 0
  awk -v kind=I "${desc_awk}" "${local_descs[@]}"
}

# games_target_dir: GAMES_TARGET, or its nearest existing parent before the
# first game creates it.
games_target_dir() {
  local dir=${GAMES_TARGET}
  while [[ ! -d ${dir} ]]; do dir=$(dirname -- "${dir}"); done
  printf '%s\n' "${dir}"
}

# games_side: which side of the size split the profile installs.
games_side() {
  if [[ ${PROFILE:-games} == big-games ]]; then printf 'big\n'; else printf 'small\n'; fi
}

# games_side_plan: the size split in words, for the plans.
games_side_plan() {
  local gib=$(( GAMES_SPLIT_BYTES / 1024 / 1024 / 1024 ))
  if [[ $(games_side) == big ]]; then
    printf 'only games of %s GiB installed or more (--profile games has the rest)' "${gib}"
  else
    printf 'only games under %s GiB installed (--profile big-games has the larger ones)' "${gib}"
  fi
}

# select_games <records-command...>: runs lib/select-games.awk on the
# command's output against the free space of GAMES_TARGET's filesystem and
# fills GAMES_KEEP, GAMES_INSTALL (dependency order), GAMES_NEEDS (per game,
# the games in GAMES_INSTALL it depends on), GAMES_SKIP ("name reason") and
# GAMES_SPACE ("need avail total kept-free" in bytes), GAMES_REPLACED ("old new":
# installed games that a GAMES_SWAP game replaces) and GAMES_REPLACES (per new
# game, the installed games it replaces).
GAMES_KEEP=()
GAMES_REPLACED=()
GAMES_INSTALL=()
GAMES_SKIP=()
GAMES_SPACE=
declare -A GAMES_NEEDS=() GAMES_SIZE=() GAMES_REPLACES=()
select_games() {
  local df_line total avail records output kind name rest
  df_line=$(df -B1 --output=size,avail -- "$(games_target_dir)" | tail -n 1) \
    || die "could not read the free space of ${GAMES_TARGET}"
  read -r total avail <<<"${df_line}"
  records=$("$@") || die "could not read the game-packages metadata"
  grep -q '^R' <<<"${records}" || die "the game-packages metadata lists no packages"
  output=$(awk -v exclude="${GAMES_EXCLUDE}" -v prefer="${GAMES_PREFER}" -v swap="${GAMES_SWAP}" -v avail="${avail}" -v total="${total}" \
    -v split_at="${GAMES_SPLIT_BYTES}" -v side="$(games_side)" \
    -v reserve="${GAMES_RESERVE_PERCENT}" -f "${SELECT_GAMES_AWK}" <<<"${records}") \
    || die "could not select the games from the game-packages repository"
  GAMES_KEEP=() GAMES_INSTALL=() GAMES_SKIP=() GAMES_SPACE='' GAMES_NEEDS=() GAMES_SIZE=()
  GAMES_REPLACED=() GAMES_REPLACES=()
  while read -r kind name rest; do
    case ${kind} in
      keep) GAMES_KEEP+=("${name}") ;;
      replace)
        GAMES_REPLACED+=("${name} ${rest}")
        GAMES_REPLACES["${rest}"]+="${GAMES_REPLACES[${rest}]:+ }${name}"
        ;;
      install)
        GAMES_INSTALL+=("${name}")
        read -r GAMES_SIZE["${name}"] GAMES_NEEDS["${name}"] <<<"${rest}"
        ;;
      skip) GAMES_SKIP+=("${name} ${rest}") ;;
      space) GAMES_SPACE="${name} ${rest}" ;;
    esac
  done <<<"${output}"
}

# games_space_summary: one line from GAMES_SPACE.
games_space_summary() {
  local need avail total keep
  read -r need avail total keep <<<"${GAMES_SPACE}"
  printf '%s to install, %s free of %s on %s; %s (%s%%) stays free\n' \
    "$(numfmt --to=iec "${need}")" "$(numfmt --to=iec "${avail}")" "$(numfmt --to=iec "${total}")" \
    "${GAMES_TARGET}" "$(numfmt --to=iec "${keep}")" "${GAMES_RESERVE_PERCENT}"
}

# print_games_plan: the offline --dry-run plan of the games profile. The game
# list depends on the repository and the disk, so it is decided at apply time.
print_games_repo_plan_lines() {
  printf 'PLAN: standalone; nothing from the core or full profiles is installed or configured\n'
  printf 'PLAN: pacman mirror: the RCAC mirror -> %s\n' "${RCAC_MIRRORLIST}"
  printf 'PLAN: enable [multilib] in /etc/pacman.conf if disabled (backup /etc/pacman.conf.pre-workstation)\n'
  printf 'PLAN: game-packages repository: trust key %s (pacman-key --add/--lsign-key), install %s and its NetworkManager dispatcher hook, append "%s" to /etc/pacman.conf\n' \
    "${GAME_PACKAGES_KEY_FPR}" "${GAME_PACKAGES_TOGGLE}" "${GAME_PACKAGES_INCLUDE}"
  printf 'PLAN: GNOME app-grid Games folder (every launcher in the Game category) -> %s;\n' "${GAMES_FOLDER_KEYFILE}"
  printf '      dconf profile + update; add it to a saved user folder list and drop retired game launchers from a saved dock\n'
}

# print_games_repo_plan: the offline --dry-run plan of the games-repo profile.
print_games_repo_plan() {
  printf 'Profile: games-repo; mode: dry-run (offline, nothing is changed)\n'
  print_games_repo_plan_lines
  printf 'PLAN: %s\n' "$( (( NO_UPGRADE )) && echo 'no pacman -Syu (--no-upgrade): the new repositories sync on the next pacman -Syu' || echo 'pacman -Syu (syncs the new repositories; Arch does not support -Sy alone)')"
  printf 'PLAN: no games and no firewalld policy (the games profile installs and opens those)\n'
}

print_games_plan() {
  printf 'Profile: %s; mode: dry-run (offline, nothing is changed)\n' "${PROFILE}"
  print_games_repo_plan_lines
  printf 'PLAN: stop unless http://192.168.1.11:8080 answers (the games come only from the LAN repository)\n'
  printf 'PLAN: %s\n' "$( (( NO_UPGRADE )) && echo 'no pacman -Syu (--no-upgrade): install against the existing sync databases' || echo 'pacman -Syu')"
  printf 'PLAN: Steam client from [multilib], if missing: %s\n' "$(games_steam_pkgs | paste -sd ' ')"
  printf 'PLAN: every game game-packages publishes except tools, servers, libraries and runtimes (%s)\n' "${GAMES_EXCLUDE}"
  printf '      %s,\n' "$(games_side_plan)"
  printf '      one alternative per game (installed first, then %s, GOG, Steam, other sources;\n' "${GAMES_PREFER}"
  printf '      %s replaces an installed alternative), dropping the largest\n' "${GAMES_SWAP}"
  printf '      until at least %s%% of the %s filesystem stays free; installed in transactions of up to\n' "${GAMES_RESERVE_PERCENT}" "${GAMES_TARGET}"
  printf '      %s GiB (a larger game alone) through a download cache on that filesystem, emptied after each\n' "$(( GAMES_BATCH_BYTES / 1024 / 1024 / 1024 ))"
  printf 'PLAN: firewalld policy %s opening the game services and Steam streaming to the workstation-lan sources\n' "${GAMES_FIREWALL_POLICY}"
  printf '      (skipped until core/full has set up that zone):\n'
  printf '  %s\n' "$(games_policy_services | paste -sd ' ')"
}

# run_games_check: read-only state of the games profile against the existing
# sync database (no sudo or network). Exit 0 converged, 2 drift.
# Purdue's RCAC mirror, the one the Fedora workstation uses. Every profile
# installs it before its first sync, so no run starts on a slow mirror.
RCAC_MIRRORLIST=/etc/pacman.d/mirrorlist
apply_rcac_mirror() {
  put_file -s "${FILES}/etc/pacman.d/mirrorlist" /etc/pacman.d/mirrorlist
}

# check_games_repo: --check of the repository setup shared by games and
# games-repo.
check_games_repo() {
  local repo_list
  if cmp -s -- "${FILES}/etc/pacman.d/mirrorlist" "${RCAC_MIRRORLIST}"; then
    report CURRENT "${RCAC_MIRRORLIST}"
  else
    report DRIFT "${RCAC_MIRRORLIST}: missing or differs from files/"
  fi
  repo_list=$(pacman-conf --repo-list 2>/dev/null) || die "could not read /etc/pacman.conf"
  if grep -qx multilib <<<"${repo_list}"; then
    report CURRENT "[multilib]: enabled"
  else
    report DRIFT "[multilib]: disabled (required by the ${PROFILE} profile)"
  fi
  if game_packages_key_trusted; then
    report CURRENT "game-packages signing key: trusted in pacman's keyring"
  else
    report DRIFT "game-packages signing key ${GAME_PACKAGES_KEY_FPR}: not locally signed in pacman's keyring"
  fi
  if pacman_conf_has_game_packages_include; then
    report CURRENT "/etc/pacman.conf: includes ${GAME_PACKAGES_CONF}"
  else
    report DRIFT "/etc/pacman.conf: missing '${GAME_PACKAGES_INCLUDE}'"
  fi
  if ! command -v gnome-shell >/dev/null; then
    report NOTE "Games folder: GNOME Shell is not installed"
  elif games_folder_current; then
    report CURRENT "${GAMES_FOLDER_KEYFILE} (rendered)"
  else
    report DRIFT "${GAMES_FOLDER_KEYFILE} (rendered)"
  fi
}

# game_packages_sync_db: path of pacman's game-packages sync database.
game_packages_sync_db() {
  local db
  db=$(pacman-conf DBPath 2>/dev/null) || db=/var/lib/pacman/
  printf '%s\n' "${db%/}/sync/game-packages.db"
}

# run_games_repo_check: read-only state of the games-repo profile. Exit 0
# converged, 2 drift.
run_games_repo_check() {
  CHECK_DRIFT=0
  CHECK_CURRENT=0
  printf 'Profile: games-repo; mode: check (read-only)\n'
  check_games_repo
  if [[ -s $(game_packages_sync_db) ]]; then
    report CURRENT "game-packages sync database: present"
  else
    report NOTE "game-packages sync database: not synced yet (pacman -Syu on the LAN)"
  fi
  printf '\nSummary: %d current, %d drift\n' "${CHECK_CURRENT}" "${CHECK_DRIFT}"
  (( CHECK_DRIFT == 0 )) || return 2
}

run_games_check() {
  local sync_db name
  CHECK_DRIFT=0
  CHECK_CURRENT=0
  printf 'Profile: %s; mode: check (read-only)\n' "${PROFILE}"
  check_games_repo
  sync_db=$(game_packages_sync_db)
  if [[ ! -s ${sync_db} ]]; then
    report DRIFT "game-packages sync database: missing (apply syncs it on the LAN)"
  else
    select_games game_records_arch "${sync_db}"
    for name in "${GAMES_KEEP[@]}"; do report CURRENT "game ${name}"; done
    for name in "${GAMES_REPLACED[@]}"; do report DRIFT "game ${name%% *}: installed; ${name#* } replaces it"; done
    for name in "${GAMES_INSTALL[@]}"; do report DRIFT "game ${name}: not installed"; done
    for name in "${GAMES_SKIP[@]}"; do report NOTE "game ${name%% *}: skipped, ${name#* }"; done
    report NOTE "space: $(games_space_summary)"
  fi
  local -a steam_pkgs
  mapfile -t steam_pkgs < <(games_steam_pkgs)
  if pacman -Q "${steam_pkgs[@]}" &>/dev/null; then
    report CURRENT "Steam client (steam and the lib32 graphics drivers)"
  else
    report DRIFT "Steam client: steam or a lib32 graphics driver is not installed"
  fi
  check_games_firewall
  printf '\nSummary: %d current, %d drift\n' "${CHECK_CURRENT}" "${CHECK_DRIFT}"
  (( CHECK_DRIFT == 0 )) || return 2
}

# games_sudo_keepalive: keep the sudo timestamp fresh for the whole games run;
# a large game can take longer to install than sudo's timeout. Detached from
# stdout/stderr so it never holds a pipe open after the script ends.
GAMES_SUDO_KEEPALIVE=
games_sudo_keepalive() {
  ( while kill -0 "$$" 2>/dev/null; do sudo -n true || true; sleep 50; done ) >/dev/null 2>&1 &
  GAMES_SUDO_KEEPALIVE=$!
}

# install_games: installs GAMES_INSTALL in its dependency order, as batches of
# consecutive games of up to GAMES_BATCH_BYTES or half the space kept free,
# whichever is smaller (a larger game goes alone), so
# the per-transaction overhead is paid once per batch while the download
# cache never holds more than one batch. A failed batch is retried one game
# at a time, so one broken game costs only itself and the games needing it
# (skipped rather than let the package manager pick another alternative).
# Stops when crossdock stops answering. Fills GAMES_FAILED.
GAMES_FAILED=()
install_games() {
  local -a batch=()
  local name bytes=0 limit keep
  GAMES_FAILED=()
  # A transaction downloads its whole batch before installing it, and the
  # reserve is the only room for that, so a batch takes at most half of it.
  read -r _ _ _ keep <<<"${GAMES_SPACE}"
  limit=$(( ${keep:-0} / 2 < GAMES_BATCH_BYTES ? ${keep:-0} / 2 : GAMES_BATCH_BYTES ))
  for name in "${GAMES_INSTALL[@]}"; do
    if (( ${#batch[@]} )) && (( bytes + ${GAMES_SIZE[${name}]:-0} > limit )); then
      install_games_batch "${batch[@]}"
      batch=() bytes=0
    fi
    batch+=("${name}")
    bytes=$(( bytes + ${GAMES_SIZE[${name}]:-0} ))
  done
  (( ! ${#batch[@]} )) || install_games_batch "${batch[@]}"
}

# games_needs_failed <name>: prints a game it depends on that failed.
games_needs_failed() {
  local dep
  for dep in ${GAMES_NEEDS[$1]:-}; do
    [[ " ${GAMES_FAILED[*]} " == *" ${dep} "* ]] && { printf '%s\n' "${dep}"; return 0; }
  done
  return 1
}

# games_remove_replaced <name>...: removes the installed games that the named
# games replace (GAMES_REPLACES) and leaves in GAMES_READY the names that can
# install now; a game whose old copy can't be removed would conflict, so it
# fails.
GAMES_READY=()
games_remove_replaced() {
  local name
  local -a gone
  GAMES_READY=()
  for name in "$@"; do
    read -r -a gone <<<"${GAMES_REPLACES[${name}]:-}"
    if (( ${#gone[@]} )); then
      note "replacing ${gone[*]} with ${name}"
      if ! games_remove_cmd "${gone[@]}"; then
        warn "${name}: could not remove ${gone[*]}, which it replaces; not installed"
        GAMES_FAILED+=("${name}")
        continue
      fi
      unset 'GAMES_REPLACES[${name}]'
    fi
    GAMES_READY+=("${name}")
  done
}

install_games_batch() {
  local -a ready=()
  local name need
  for name in "$@"; do
    if need=$(games_needs_failed "${name}"); then
      warn "${name}: skipped, it needs ${need}, which failed"
      GAMES_FAILED+=("${name}")
    else
      ready+=("${name}")
    fi
  done
  (( ${#ready[@]} )) || return 0
  games_remove_replaced "${ready[@]}"
  ready=("${GAMES_READY[@]}")
  (( ${#ready[@]} )) || return 0
  note "transaction: ${ready[*]}"
  if games_install_cmd "${ready[@]}"; then
    games_clear_cache
    return 0
  fi
  games_clear_cache
  games_repo_reachable \
    || die "crossdock stopped answering; not installed: ${ready[*]} and the rest of the selection"
  if (( ${#ready[@]} == 1 )); then
    warn "${ready[0]}: install failed; continuing with the next game"
    GAMES_FAILED+=("${ready[0]}")
    return 0
  fi
  warn "the batch failed; installing its games one at a time"
  for name in "${ready[@]}"; do
    if need=$(games_needs_failed "${name}"); then
      warn "${name}: skipped, it needs ${need}, which failed"
      GAMES_FAILED+=("${name}")
      continue
    fi
    note "transaction: ${name}"
    if ! games_install_cmd "${name}"; then
      GAMES_FAILED+=("${name}")
      games_clear_cache
      games_repo_reachable \
        || die "crossdock stopped answering; not installed: ${GAMES_FAILED[*]} and the rest of the selection"
      warn "${name}: install failed; continuing with the next game"
      continue
    fi
    games_clear_cache
  done
}

# games_remove_cmd <name>...: removes installed games that a GAMES_SWAP game
# replaces (their dependencies stay for the replacement).
games_remove_cmd() {
  sudo pacman -R --noconfirm -- "$@"
}

# games_install_cmd <name>...: one pacman transaction, repository-qualified
# (an earlier repository with the same name would otherwise win, and
# selection measured the game-packages package), through GAMES_CACHE.
GAMES_CACHE=
games_install_cmd() {
  sudo pacman -S --needed --noconfirm --cachedir "${GAMES_CACHE}" -- "${@/#/game-packages/}"
}
games_clear_cache() {
  sudo find "${GAMES_CACHE}" -mindepth 1 -delete
}

# games_repo_reachable: crossdock still answers with the game-packages database.
games_repo_reachable() {
  curl -fsI --max-time 5 -o /dev/null http://192.168.1.11:8080/arch/game-packages/x86_64/game-packages.db
}

# run_games_apply: the games profile. Every download, the -Syu that updates
# installed games included, goes through a cache on the games' filesystem that
# is emptied after each transaction, so neither / nor the space check has to
# hold the downloads. The games install from game-packages in batches
# (install_games); the run stops if crossdock drops off the network.
# setup_games_folder: the app-grid Games folder for the games, big-games and games-repo
# profiles (the full profile installs it with the GNOME defaults).
setup_games_folder() {
  log "GNOME Games folder"
  if ! command -v gnome-shell >/dev/null || ! command -v dconf >/dev/null; then
    note "GNOME Shell is not installed - no Games folder"
    return 0
  fi
  local changed=0
  # Arch ships no dconf profile; without it the system database is not read.
  put_file -s "${FILES}/etc/dconf/profile/user" /etc/dconf/profile/user
  (( PUT_FILE_CHANGED )) && changed=1
  apply_games_folder
  (( PUT_FILE_CHANGED )) && changed=1
  if (( changed )) || [[ ! -f /etc/dconf/db/local ]]; then
    sudo dconf update || die "dconf update failed"
    note "dconf databases updated"
  fi
  if session_bus_reachable; then
    export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR:-/run/user/${UID}}/bus}
    reconcile_user_games_folder
  else
    note "GNOME user settings: no session bus - system defaults only (log in to GNOME and re-run to merge)"
  fi
}

# run_games_repo_apply: the games-repo profile: [multilib] and game-packages,
# then pacman -Syu (unless --no-upgrade) so pacman can install from both. Off
# the LAN it still succeeds; the NetworkManager hook enables game-packages
# once crossdock answers.
run_games_repo_apply() {
  log "Profile: games-repo$( (( NO_UPGRADE )) && printf ' (--no-upgrade)' )"
  log "Authenticating sudo"
  sudo -v || die "sudo authentication failed"
  apply_rcac_mirror
  ensure_multilib 1
  ensure_game_packages_repo
  if (( NO_UPGRADE )); then
    note "--no-upgrade: not syncing; the new repositories sync on the next pacman -Syu"
  else
    log "Syncing databases and applying updates (pacman -Syu)"
    sudo pacman -Syu --noconfirm
  fi
  setup_games_folder
  log "Done: game-packages is configured; install from it with: sudo pacman -S <package>"
}

# install_games_steam: the Steam client for the games and big-games profiles
# (full installs it with its package set): steam from [multilib] with the
# 32-bit graphics drivers full adds, so pacman never has to pick a
# lib32-vulkan-driver provider itself. Installed if missing; Steam updates
# itself. Returns 1 on failure.
games_steam_pkgs() {
  printf '%s\n' steam
  printf '%s\n' "${PKGS_OFFICIAL_FULL[@]}" | grep '^lib32-'
}
install_games_steam() {
  local -a pkgs missing=()
  local pkg
  log "Steam client ([multilib])"
  mapfile -t pkgs < <(games_steam_pkgs)
  for pkg in "${pkgs[@]}"; do
    pacman -Q "${pkg}" &>/dev/null || missing+=("${pkg}")
  done
  if (( ${#missing[@]} == 0 )); then
    note "Steam client: installed"
    return 0
  fi
  sudo pacman -S --needed --noconfirm --cachedir "${GAMES_CACHE}" -- "${missing[@]}" || return 1
  sudo find "${GAMES_CACHE}" -mindepth 1 -delete
  note "Steam client: installed now"
}

run_games_apply() {
  local sync_db name
  log "Profile: ${PROFILE}$( (( NO_UPGRADE )) && printf ' (--no-upgrade)' )"
  log "Authenticating sudo"
  sudo -v || die "sudo authentication failed"
  games_sudo_keepalive
  apply_rcac_mirror
  ensure_multilib 1
  ensure_game_packages_repo
  grep -q '^\[game-packages\]' "${GAME_PACKAGES_CONF}" \
    || die "crossdock (http://192.168.1.11:8080) is unreachable; the games profile installs only from the LAN game-packages repository"

  sudo install -d -m 0755 -- "${GAMES_TARGET}"
  GAMES_CACHE=$(sudo mktemp -d -- "${GAMES_TARGET}/.game-packages-cache.XXXXXX") \
    || die "could not create a download cache under ${GAMES_TARGET}"
  # pacman downloads as its unprivileged DownloadUser, which must reach it.
  sudo chmod 0755 -- "${GAMES_CACHE}"
  # shellcheck disable=SC2064 # expand ${GAMES_CACHE} now, while it is set
  trap "sudo rm -rf -- '${GAMES_CACHE}'; cleanup" EXIT

  if (( NO_UPGRADE )); then
    sync_dbs_present \
      || die "--no-upgrade needs an existing sync database for every enabled repository; rerun without --no-upgrade"
    warn "--no-upgrade: skipping pacman -Syu (a partial upgrade if the sync databases are stale)"
  else
    log "Syncing databases and applying updates (pacman -Syu, downloads through ${GAMES_CACHE})"
    sudo pacman -Syu --noconfirm --cachedir "${GAMES_CACHE}"
    sudo find "${GAMES_CACHE}" -mindepth 1 -delete
  fi
  sync_db=$(game_packages_sync_db)
  [[ -s ${sync_db} ]] || die "the game-packages sync database is missing after syncing"

  GAMES_STEAM_FAILED=0
  install_games_steam || { GAMES_STEAM_FAILED=1; warn "the Steam client was not installed"; }

  log "Selecting games"
  select_games game_records_arch "${sync_db}"
  note "${#GAMES_KEEP[@]} installed, ${#GAMES_INSTALL[@]} to install, ${#GAMES_SKIP[@]} skipped"
  for name in "${GAMES_REPLACED[@]}"; do note "replacing ${name%% *} with ${name#* }"; done
  note "$(games_space_summary)"
  for name in "${GAMES_SKIP[@]}"; do note "skipped ${name%% *}: ${name#* }"; done

  if (( ${#GAMES_INSTALL[@]} )); then
    log "Installing ${#GAMES_INSTALL[@]} game(s)"
    install_games
  fi
  sudo rm -rf -- "${GAMES_CACHE}"
  trap cleanup EXIT
  setup_games_folder

  log "Done: $(( ${#GAMES_INSTALL[@]} - ${#GAMES_FAILED[@]} )) installed now, ${#GAMES_KEEP[@]} already installed, ${#GAMES_SKIP[@]} skipped, ${#GAMES_FAILED[@]} failed"
  # Report failed installs before the firewall step, which can die on its own.
  (( ! ${#GAMES_FAILED[@]} )) || warn "not installed: ${GAMES_FAILED[*]}"
  apply_games_firewall
  (( ! ${#GAMES_FAILED[@]} )) || die "not installed: ${GAMES_FAILED[*]}"
  (( ! GAMES_STEAM_FAILED )) || die "the Steam client was not installed"
}

# pacman_conf_has_game_packages_include [file]: true when the pacman config
# ends its repositories with the game-packages Include line. The tests pass a
# file; the script itself checks /etc/pacman.conf.
# shellcheck disable=SC2120
pacman_conf_has_game_packages_include() {
  grep -qxF -- "${GAME_PACKAGES_INCLUDE}" "${1:-/etc/pacman.conf}"
}

# put_file [-s] <src> <dst> [mode]
# Installs <src> at <dst> (default mode 0644, parent dirs created) only when
# content, file type, mode, or ownership differs; -s installs root:root through
# sudo. PUT_FILE_CHANGED is set to 1 when a write occurred. The helper itself
# always succeeds or exits fatally, so Bash conditional contexts cannot mask an
# install failure by disabling errexit inside the function.
PUT_FILE_CHANGED=0
put_file() {
  local as_root=()
  local expected_uid=${EUID} expected_gid
  expected_gid=$(id -g) || die "could not determine the current user's primary group"
  PUT_FILE_CHANGED=0
  if [[ $1 == -s ]]; then
    as_root=(sudo)
    expected_uid=0
    expected_gid=0
    shift
  fi
  local src=$1 dst=$2 mode=${3:-0644} expected_mode
  expected_mode=$(printf '%o' "$((8#${mode}))")
  # A root file is compared as root: /etc/firewalld and /etc/audit are 0750,
  # and an unreadable copy would be reinstalled (and its follow-ups rerun)
  # on every pass.
  if "${as_root[@]}" test -f "${dst}" && ! "${as_root[@]}" test -L "${dst}" \
     && "${as_root[@]}" cmp -s -- "${src}" "${dst}" \
     && [[ $("${as_root[@]}" stat -c '%a:%u:%g' -- "${dst}") == "${expected_mode}:${expected_uid}:${expected_gid}" ]]; then
    note "${dst}: up to date"
    return 0
  fi
  if (( ${#as_root[@]} )); then
    sudo install -D -o root -g root -m "${mode}" -- "${src}" "${dst}" \
      || die "failed to install ${dst}"
  else
    install -D -m "${mode}" -- "${src}" "${dst}" \
      || die "failed to install ${dst}"
  fi
  PUT_FILE_CHANGED=1
  note "${dst}: installed"
}

# ensure_symlink [-s] <target> <link>
ensure_symlink() {
  local as_root=()
  if [[ $1 == -s ]]; then as_root=(sudo); shift; fi
  local target=$1 link=$2
  # Compare resolved paths: a relative link to the same file is already correct
  if [[ -L ${link} && $(readlink -f -- "${link}") == $(readlink -f -- "${target}") ]]; then
    note "${link} -> ${target}: up to date"
    return 0
  fi
  "${as_root[@]}" ln -sfn -- "${target}" "${link}"
  note "${link} -> ${target}: linked"
}

# enable_unit <unit>: enable (not start) a systemd unit unless it already is
enable_unit() {
  if systemctl is-enabled --quiet "$1" 2>/dev/null; then
    note "$1: enabled"
    return 0
  fi
  sudo systemctl --quiet enable "$1"
  note "$1: enabled now"
}

# expand_groups <name>...: populate WANTED_PKGS, expanding pacman groups and
# de-duplicating their members. Operational pacman errors are fatal.
declare -gA IS_GROUP=()
WANTED_PKGS=()
expand_groups() {
  local p member output
  declare -A seen=()
  WANTED_PKGS=()
  for p in "$@"; do
    if [[ -n ${IS_GROUP[${p}]:-} ]]; then
      output=$(pacman -Sgq "${p}") || die "could not expand pacman group: ${p}"
      while IFS= read -r member; do
        [[ -z ${member} || -n ${seen[${member}]:-} ]] && continue
        seen[${member}]=1
        WANTED_PKGS+=("${member}")
      done <<<"${output}"
    else
      [[ -n ${seen[${p}]:-} ]] && continue
      seen[${p}]=1
      WANTED_PKGS+=("${p}")
    fi
  done
}

# find_missing_pkgs <name>...: populate MISSING_PKGS. pacman -T returns 127
# when dependencies are merely unsatisfied; every other nonzero status is an
# operational error and must stop the run.
MISSING_PKGS=()
find_missing_pkgs() {
  local output error_output error_file rc=0
  MISSING_PKGS=()
  (( $# )) || return 0
  error_file=$(mktemp "${WORK_DIR:-/tmp}/pacman-T.XXXXXX") \
    || die "could not create temporary pacman error file"
  output=$(pacman -T "$@" 2>"${error_file}") || rc=$?
  error_output=$(<"${error_file}")
  rm -f -- "${error_file}" || die "could not remove temporary pacman error file"
  if (( rc != 0 && rc != 127 )); then
    die "pacman dependency check failed (exit ${rc}): ${error_output:-${output}}"
  fi
  if [[ -n ${error_output} ]]; then
    warn "pacman dependency check reported: ${error_output}"
  fi
  if [[ -n ${output} ]]; then
    mapfile -t MISSING_PKGS <<<"${output}"
  fi
}

# Remove products that have explicit successors in this package set. The old
# Antigravity IDE can coexist with Antigravity 2.x, so installing the new app
# alone would not retire it. Code OSS replaces the less-native VSCodium AUR
# package on Arch.
purge_legacy_antigravity_arch() {
  local package_line version comparison
  local legacy_packages=()
  if pkg_installed antigravity-ide; then
    legacy_packages+=(antigravity-ide)
  fi
  if package_line=$(pacman -Q antigravity 2>/dev/null) \
       && [[ ${package_line%% *} == antigravity ]]; then
    version=${package_line#* }
    comparison=$(vercmp "${version}" 2.0.0) \
      || die "could not compare the installed Antigravity version"
    (( comparison >= 0 )) || legacy_packages+=(antigravity)
  fi
  if (( ${#legacy_packages[@]} )); then
    sudo pacman -Rns --noconfirm "${legacy_packages[@]}" \
      || die "could not remove legacy Antigravity package(s): ${legacy_packages[*]}"
    for package_name in "${legacy_packages[@]}"; do
      pkg_installed "${package_name}" \
        && die "legacy Antigravity package is still installed: ${package_name}"
    done
    note "legacy Antigravity package(s) removed: ${legacy_packages[*]}"
  else
    note "legacy Antigravity 1.x / IDE packages: absent"
  fi
}

# OpenCode's official installer (opencode.ai/install) puts the CLI in
# ~/.opencode/bin and appends a blank line, "# opencode" and a PATH line to the
# user's shell startup files; the desktop AppImage usually lives in
# ~/Applications (or ~/.local/bin) with a launcher in ~/.local/share/applications.
# native_opencode_leftovers <home> prints "<action> <path>" for each one still
# present: "strip" for a startup file to edit, "remove" for anything else.
# OpenCode's config and session data are never listed.
native_opencode_leftovers() {
  local home=$1 rc dir path name
  local opencode_bin=${home}/.opencode/bin
  local rc_files=("${home}/.bashrc" "${home}/.bash_profile" "${home}/.profile"
    "${home}/.zshrc" "${home}/.zshenv" "${home}/.config/fish/config.fish"
    "${XDG_CONFIG_HOME:-${home}/.config}/bash/.bashrc"
    "${XDG_CONFIG_HOME:-${home}/.config}/bash/.bash_profile"
    "${XDG_CONFIG_HOME:-${home}/.config}/zsh/.zshrc"
    "${XDG_CONFIG_HOME:-${home}/.config}/zsh/.zshenv")
  if [[ -n ${ZDOTDIR:-} ]]; then
    rc_files+=("${ZDOTDIR}/.zshrc" "${ZDOTDIR}/.zshenv")
  fi
  [[ ! -e ${opencode_bin} && ! -L ${opencode_bin} ]] || printf 'remove %s\n' "${opencode_bin}"
  path=${home}/.local/bin/opencode
  if [[ -L ${path} && $(readlink -- "${path}") == "${home}/.opencode/"* ]]; then
    printf 'remove %s\n' "${path}"
  fi
  for rc in "${rc_files[@]}"; do
    [[ -f ${rc} ]] || continue
    opencode_path_block "${home}" check "${rc}" && printf 'strip %s\n' "${rc}"
  done
  for dir in "${home}/Applications" "${home}/.local/bin" "${home}/.local/share/applications"; do
    for path in "${dir}"/*; do
      [[ -f ${path} || -L ${path} ]] || continue
      name=${path##*/}
      name=${name,,}
      case ${dir##*/}:${name} in
        applications:*opencode*.desktop|Applications:*opencode*.appimage|bin:*opencode*.appimage)
          printf 'remove %s\n' "${path}" ;;
      esac
    done
  done
}

# opencode_path_block <home> check|strip <file>: the installer's block is its
# PATH line with "# opencode" right above it (and the blank line it writes
# above that). "check" succeeds when <file> holds one; "strip" prints <file>
# without it. A PATH line without the marker is the user's own and stays.
opencode_path_block() {
  awk -v export_line="export PATH=$1/.opencode/bin:\$PATH" \
      -v fish_line="fish_add_path $1/.opencode/bin" -v mode="$2" '
    { line[NR] = $0 }
    END {
      for (i = 2; i <= NR; i++) {
        if ((line[i] != export_line && line[i] != fish_line) || line[i - 1] != "# opencode") continue
        drop[i] = drop[i - 1] = 1
        if (i > 2 && line[i - 2] == "") drop[i - 2] = 1
      }
      if (mode == "check") exit !length(drop)
      for (i = 1; i <= NR; i++) if (!(i in drop)) print line[i]
    }' "$3"
}

# strip_opencode_path_lines <home> <file>: rewrites <file> in place without
# the installer's block; every other line, and the file's mode, is kept.
strip_opencode_path_lines() {
  local home=$1 file=$2 stripped
  stripped=$(mktemp "${WORK_DIR:-/tmp}/opencode-rc.XXXXXX") \
    || die "could not create a temporary file for ${file}"
  opencode_path_block "${home}" strip "${file}" >"${stripped}" \
    || die "could not strip the OpenCode PATH entry from ${file}"
  # Writing through the existing file keeps its mode, owner and any symlink.
  cat -- "${stripped}" >"${file}" || die "could not rewrite ${file}"
  rm -f -- "${stripped}"
}

# remove_native_opencode <home>: removes everything native_opencode_leftovers
# lists, then ~/.opencode itself once nothing else is left in it. Sets
# NATIVE_OPENCODE_REMOVED to what was removed or rewritten.
NATIVE_OPENCODE_REMOVED=()
remove_native_opencode() {
  local home=$1 action path
  NATIVE_OPENCODE_REMOVED=()
  while read -r action path; do
    case ${action} in
      strip) strip_opencode_path_lines "${home}" "${path}" ;;
      remove) rm -rf -- "${path}" || die "could not remove ${path}" ;;
      *) continue ;;
    esac
    NATIVE_OPENCODE_REMOVED+=("${path}")
  done < <(native_opencode_leftovers "${home}")
  if [[ -d ${home}/.opencode ]] && rmdir -- "${home}/.opencode" 2>/dev/null; then
    NATIVE_OPENCODE_REMOVED+=("${home}/.opencode")
  fi
}

# OpenCode is retired in favor of Crush: remove the official/AUR
# CLI and desktop packages and every native install (see
# remove_native_opencode). OpenCode's own config and session data are left in
# place. The optional home is a test seam.
# shellcheck disable=SC2120
purge_opencode_arch() {
  local home=${1:-${HOME}} package installed=()
  for package in "${OPENCODE_PKGS[@]}"; do
    if pkg_installed "${package}"; then
      installed+=("${package}")
    fi
  done
  if (( ${#installed[@]} )); then
    sudo pacman -Rns --noconfirm "${installed[@]}" \
      || die "could not remove OpenCode package(s): ${installed[*]}"
    for package in "${installed[@]}"; do
      ! pkg_installed "${package}" \
        || die "${package} is still installed"
    done
  fi
  remove_native_opencode "${home}"
  installed+=("${NATIVE_OPENCODE_REMOVED[@]}")
  if (( ${#installed[@]} )); then
    note "OpenCode: removed ${installed[*]} (replaced by Crush)"
  else
    note "OpenCode: absent"
  fi
}

# goose is retired: removes the CLI its official installer put in
# ~/.local/bin, the Desktop Flatpak bundle and the bundle's release marker. Its
# config and sessions stay. The optional home is a test seam.
# shellcheck disable=SC2120
remove_goose_arch() {
  local home=${1:-${HOME}} path removed=()
  for path in "${home}/.local/bin/goose" "${home}/.local/bin/goose.old"; do
    if [[ -e ${path} || -L ${path} ]]; then
      rm -f -- "${path}" || die "could not remove ${path}"
      removed+=("${path}")
    fi
  done
  if flatpak info --system "${GOOSE_DESKTOP_FLATPAK}" >/dev/null 2>&1; then
    sudo flatpak uninstall -y --system --noninteractive "${GOOSE_DESKTOP_FLATPAK}" \
      || die "could not remove the goose Desktop Flatpak"
    removed+=("${GOOSE_DESKTOP_FLATPAK} Flatpak")
  fi
  if [[ -e ${GOOSE_DESKTOP_MARKER} ]]; then
    rm -f -- "${GOOSE_DESKTOP_MARKER}" || die "could not remove ${GOOSE_DESKTOP_MARKER}"
    removed+=("${GOOSE_DESKTOP_MARKER}")
  fi
  if (( ${#removed[@]} )); then
    note "goose: removed ${removed[*]}"
  else
    note "goose: absent"
  fi
}

# goose_leftovers [home]: what remove_goose_arch would remove, one per line.
goose_leftovers() {
  local home=${1:-${HOME}} path
  for path in "${home}/.local/bin/goose" "${home}/.local/bin/goose.old"; do
    [[ ! -e ${path} && ! -L ${path} ]] || printf '%s\n' "${path}"
  done
  ! flatpak info --system "${GOOSE_DESKTOP_FLATPAK}" >/dev/null 2>&1 \
    || printf '%s Flatpak\n' "${GOOSE_DESKTOP_FLATPAK}"
  [[ ! -e ${GOOSE_DESKTOP_MARKER} ]] || printf '%s\n' "${GOOSE_DESKTOP_MARKER}"
}

purge_replaced_editor_arch() {
  if pkg_installed vscodium-bin; then
    sudo pacman -Rns --noconfirm vscodium-bin \
      || die "could not remove VSCodium before switching to Code OSS"
    pkg_installed vscodium-bin \
      && die "VSCodium is still installed"
    note "VSCodium: removed (replaced by the official Arch code package)"
  else
    note "VSCodium: absent"
  fi
}

# Lutris is retired on every workstation (full used to install it). Only the
# package goes: ~/Games, ~/.config/lutris and ~/.local/share/lutris hold the
# user's game installs and settings, and stay.
purge_lutris_arch() {
  if pkg_installed lutris; then
    sudo pacman -Rns --noconfirm lutris || die "could not remove Lutris"
    pkg_installed lutris && die "Lutris is still installed"
    note "Lutris: removed (retired; ~/Games and its settings stay)"
  else
    note "Lutris: absent"
  fi
}

# Node.js and npm are retired on every workstation (removed with any pulled-in
# dependencies via pacman -Rns).
purge_nodejs_arch() {
  local pkg installed=()
  for pkg in "${NODEJS_RETIRED_PKGS[@]}"; do
    if pkg_installed "${pkg}"; then
      installed+=("${pkg}")
    fi
  done
  if (( ! ${#installed[@]} )); then
    note "Node.js/npm: absent"
    return 0
  fi
  sudo pacman -Rns --noconfirm "${installed[@]}" \
    || die "could not remove Node.js/npm package(s): ${installed[*]}"
  for pkg in "${installed[@]}"; do
    pkg_installed "${pkg}" && die "${pkg} is still installed"
  done
  note "Node.js/npm: removed ${installed[*]} (retired, with unused dependencies)"
}

# The retired comtrya manifest explicitly removed the standalone runtime before
# requesting the full JDK. Preserve that one-time migration: jre-openjdk and
# jdk-openjdk conflict, so leaving the old package installed makes the
# non-interactive official-package transaction abort instead of converging.
transition_openjdk_runtime_arch() {
  if ! pkg_installed jre-openjdk; then
    note "standalone OpenJDK JRE: absent"
    return 0
  fi

  sudo pacman -Rdd --noconfirm jre-openjdk \
    || die "could not remove jre-openjdk before installing jdk-openjdk"
  ! pkg_installed jre-openjdk \
    || die "jre-openjdk is still installed"

  # Install the replacement immediately so the migration does not leave Java
  # absent until the much larger workstation package transaction completes.
  sudo pacman -S --needed --noconfirm jdk-openjdk \
    || die "could not install jdk-openjdk after removing jre-openjdk"
  pacman -Q jdk-openjdk &>/dev/null \
    || die "jdk-openjdk was not installed after the JRE transition"
  note "standalone OpenJDK JRE replaced by jdk-openjdk"
}

is_supported_antigravity_desktop_version() {
  local version=$1
  [[ ${version} =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] \
    || return 1
  printf '%s\n%s\n' 2.0.0 "${version}" | LC_ALL=C sort -V -C
}

# Fetch release metadata without following a redirect to plaintext. GitHub's
# API token is optional; when supplied it raises the rate limit without
# changing which public release metadata is trusted.
fetch_release_document() {
  local url=$1
  local curl_args=(--proto '=https' --tlsv1.2 -fsSL --retry 3
                   --connect-timeout 30 --max-time 120)
  case ${url} in
    https://api.github.com/*)
      curl_args+=(-H 'Accept: application/vnd.github+json'
                  -H 'X-GitHub-Api-Version: 2022-11-28')
      if [[ -n ${GITHUB_TOKEN:-} ]]; then
        curl_args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
      fi
      ;;
  esac
  curl "${curl_args[@]}" "${url}"
}

# Sets RESOLVED_VERSION/URL/SHA256 from one stable GitHub release asset. The
# digest comes from GitHub's release metadata and is bound to the exact
# browser_download_url selected here. An optional fourth argument replaces the
# default vX.Y.Z tag pattern; its first capture group is the version. Release immutability is reported but is
# advisory because GitHub does not apply it retroactively to existing releases.
RESOLVED_VERSION=
RESOLVED_URL=
RESOLVED_SHA256=
resolve_github_release_asset() {
  local repo=$1 api=$2 asset=$3 tag_pattern=${4:-'^v([0-9]+\.[0-9]+\.[0-9]+)$'}
  local metadata line tag digest expected_prefix release_immutable
  metadata=$(fetch_release_document "${api}") \
    || die "could not query the latest ${repo} release"
  line=$(jq -er --arg asset "${asset}" '
      select(.draft == false and .prerelease == false)
      | . as $release
      | ($asset | split("{version}") | join($release.tag_name | ltrimstr("v"))) as $asset
      | [.assets[] | select(.name == $asset)] as $matches
      | select(($matches | length) == 1)
      | [$release.tag_name, $matches[0].browser_download_url,
         $matches[0].digest, ($release.immutable == true)] | @tsv
    ' <<<"${metadata}") \
    || die "latest ${repo} metadata is not one stable release with asset ${asset}"
  IFS=$'\t' read -r tag RESOLVED_URL digest release_immutable <<<"${line}"
  [[ ${tag} =~ ${tag_pattern} ]] \
    || die "latest ${repo} release has an unsupported tag '${tag}'"
  RESOLVED_VERSION=${BASH_REMATCH[1]}
  asset=${asset//\{version\}/${RESOLVED_VERSION}}
  expected_prefix="https://github.com/${repo}/releases/download/${tag}/"
  [[ ${RESOLVED_URL} == "${expected_prefix}${asset}" ]] \
    || die "latest ${repo} asset URL is outside the expected GitHub release path"
  [[ ${digest} =~ ^sha256:([[:xdigit:]]{64})$ ]] \
    || die "latest ${repo} asset has no valid published SHA-256 digest"
  RESOLVED_SHA256=${BASH_REMATCH[1],,}
  if [[ ${release_immutable} != true ]]; then
    warn "latest ${repo} release is not GitHub-immutable; continuing with its published asset digest"
  fi
}

parse_antigravity_desktop_manifest() {
  local manifest=$1
  awk '
    BEGIN { rollout = 100 }
    $1 == "version:" { version = $2 }
    $1 == "-" && $2 == "url:" {
      in_appimage = ($3 ~ /\/Antigravity[.]AppImage$/)
      if (in_appimage) { count += 1; url = $3 }
      next
    }
    in_appimage && $1 == "sha512:" { checksum = $2; next }
    in_appimage && $1 == "size:" { size = $2; in_appimage = 0; next }
    $1 == "stagingPercentage:" { rollout = $2 }
    END {
      if (count != 1 || version == "" || url == "" || checksum == "" ||
          size == "") exit 1
      printf "%s\t%s\t%s\t%s\t%s\n", version, url, checksum, size, rollout
    }
  ' <<<"${manifest}"
}

resolve_antigravity_desktop_release() {
  local manifest line checksum_base64 decoded_hex
  manifest=$(fetch_release_document "${ANTIGRAVITY_DESKTOP_MANIFEST_URL}") \
    || die "could not query the latest Antigravity desktop release"
  line=$(parse_antigravity_desktop_manifest "${manifest}") \
    || die "latest Antigravity desktop manifest has an unexpected layout"
  IFS=$'\t' read -r ANTIGRAVITY_VERSION ANTIGRAVITY_DESKTOP_URL \
    checksum_base64 ANTIGRAVITY_DESKTOP_SIZE ANTIGRAVITY_DESKTOP_ROLLOUT <<<"${line}"
  is_supported_antigravity_desktop_version "${ANTIGRAVITY_VERSION}" \
    || die "latest Antigravity desktop manifest is not a stable release at or above 2.0.0"
  [[ ${ANTIGRAVITY_DESKTOP_URL} == \
      "https://storage.googleapis.com/antigravity-public/"*"/${ANTIGRAVITY_VERSION}-"*"${ANTIGRAVITY_DESKTOP_URL_SUFFIX}" ]] \
    || die "latest Antigravity desktop manifest selected an unexpected ${ARCH} URL"
  [[ ${ANTIGRAVITY_DESKTOP_SIZE} =~ ^[0-9]+$ ]] \
    && (( ANTIGRAVITY_DESKTOP_SIZE > 0 )) \
    || die "latest Antigravity desktop manifest has an invalid artifact size"
  [[ ${ANTIGRAVITY_DESKTOP_ROLLOUT} =~ ^[0-9]+$ ]] \
    && (( ANTIGRAVITY_DESKTOP_ROLLOUT >= 1 && ANTIGRAVITY_DESKTOP_ROLLOUT <= 100 )) \
    || die "latest Antigravity desktop manifest has an invalid rollout percentage"
  decoded_hex=$(printf '%s' "${checksum_base64}" | base64 --decode 2>/dev/null \
    | od -An -v -tx1 | tr -d ' \n') \
    || die "latest Antigravity desktop manifest has invalid Base64 checksum data"
  [[ ${decoded_hex} =~ ^[[:xdigit:]]{128}$ ]] \
    || die "latest Antigravity desktop manifest checksum is not SHA-512"
  ANTIGRAVITY_DESKTOP_SHA512=${decoded_hex,,}
}

resolve_antigravity_cli_release() {
  local metadata line
  metadata=$(fetch_release_document "${ANTIGRAVITY_CLI_MANIFEST_URL}") \
    || die "could not query the latest Antigravity CLI release"
  line=$(jq -er '
      select(type == "object"
        and (.version | type) == "string"
        and (.url | type) == "string"
        and (.sha512 | type) == "string")
      | [.version, .url, .sha512] | @tsv
    ' <<<"${metadata}") \
    || die "latest Antigravity CLI manifest has an unexpected layout"
  IFS=$'\t' read -r ANTIGRAVITY_CLI_VERSION ANTIGRAVITY_CLI_URL \
    ANTIGRAVITY_CLI_ARCHIVE_SHA512 <<<"${line}"
  [[ ${ANTIGRAVITY_CLI_VERSION} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "latest Antigravity CLI manifest has an invalid version"
  [[ ${ANTIGRAVITY_CLI_URL} == \
      "https://storage.googleapis.com/antigravity-public/antigravity-cli/${ANTIGRAVITY_CLI_VERSION}-"*"${ANTIGRAVITY_CLI_URL_SUFFIX}" ]] \
    || die "latest Antigravity CLI manifest selected an unexpected ${ARCH} URL"
  [[ ${ANTIGRAVITY_CLI_ARCHIVE_SHA512} =~ ^[[:xdigit:]]{128}$ ]] \
    || die "latest Antigravity CLI manifest has no valid SHA-512 digest"
  ANTIGRAVITY_CLI_ARCHIVE_SHA512=${ANTIGRAVITY_CLI_ARCHIVE_SHA512,,}
}

# antigravity_appimage_extract <image> <member> <dir>: extracts one AppImage
# member to <dir>/squashfs-root/<member> without FUSE; fails if it is absent.
antigravity_appimage_extract() {
  local image=$1 member=$2 dir=$3
  rm -rf -- "${dir}"
  install -d -- "${dir}"
  ( cd -- "${dir}" && "${image}" --appimage-extract "${member}" ) >/dev/null 2>&1 \
    && [[ -f ${dir}/squashfs-root/${member} && ! -L ${dir}/squashfs-root/${member} ]]
}

# Prints the X-AppImage-Version embedded in an Antigravity AppImage. Unlike the
# release marker, it stays accurate after the app updates itself in place.
antigravity_appimage_version() {
  local dir=${WORK_DIR}/antigravity-version version
  antigravity_appimage_extract "$1" antigravity.desktop "${dir}" || return 1
  version=$(sed -n 's/^X-AppImage-Version=//p' \
    "${dir}/squashfs-root/antigravity.desktop" | tail -1)
  rm -rf -- "${dir}"
  [[ -n ${version} ]] || return 1
  printf '%s\n' "${version}"
}

# electron-updater replaces the AppImage by unlinking it and moving the new
# image into the same directory, so the desktop user must own the install.
ensure_antigravity_owner() {
  local install_dir=$1 uid gid
  uid=$(id -u) || die "could not determine the current user"
  gid=$(id -g) || die "could not determine the current user's primary group"
  if [[ -n $(find "${install_dir}" \( ! -uid "${uid}" -o ! -gid "${gid}" \) \
               -print -quit) ]]; then
    sudo chown -R -- "${uid}:${gid}" "${install_dir}" \
      || die "could not hand ${install_dir} to UID ${uid} for in-app updates"
    note "${install_dir}: owned by UID ${uid} so Antigravity can update itself"
  fi
}

# Installs the icon bundled in the AppImage under the name the launcher uses.
install_antigravity_icon() {
  local image=$1 dir=${WORK_DIR}/antigravity-icon
  local member=usr/share/icons/hicolor/512x512/apps/antigravity.png
  local theme_dir=${ANTIGRAVITY_ICON_FILE%/*/*/*}
  if ! antigravity_appimage_extract "${image}" "${member}" "${dir}"; then
    warn "could not extract the Antigravity icon from ${image}; the launcher icon may be generic"
    return 0
  fi
  put_file -s "${dir}/squashfs-root/${member}" "${ANTIGRAVITY_ICON_FILE}"
  rm -rf -- "${dir}"
  if (( PUT_FILE_CHANGED )) && [[ -f ${theme_dir}/index.theme ]] \
     && command -v gtk-update-icon-cache >/dev/null; then
    sudo gtk-update-icon-cache -q -t -f -- "${theme_dir}" \
      || warn "could not refresh the icon cache in ${theme_dir}"
  fi
}

# Shared tail of every successful desktop install or reconcile.
finish_antigravity_desktop() {
  local install_dir=$1
  ensure_antigravity_owner "${install_dir}"
  ensure_symlink -s "${install_dir}/Antigravity.AppImage" "${ANTIGRAVITY_COMMAND_LINK}"
  put_file -s "${FILES}/usr/share/applications/antigravity.desktop" \
    "${ANTIGRAVITY_DESKTOP_FILE}"
  install_antigravity_icon "${install_dir}/Antigravity.AppImage"
}

# Optional install root keeps artifact/convergence tests unprivileged.
# shellcheck disable=SC2120
install_antigravity_desktop() {
  local install_dir=${1:-${ANTIGRAVITY_INSTALL_DIR}}
  local marker=${install_dir}/.lan-ipxe-release
  local installed_image=${install_dir}/Antigravity.AppImage
  local image=${WORK_DIR}/Antigravity-${ANTIGRAVITY_VERSION}.AppImage
  local marker_source=${WORK_DIR}/antigravity-release-marker
  local stage=${install_dir}.lan-ipxe-stage.$$
  local backup=${install_dir}.lan-ipxe-backup.$$
  local current_sha='' current_size='' current_version='' expected_current_sha=''
  local image_sha='' image_size='' self_updated=0 owner='' group=''

  [[ ! -e ${ANTIGRAVITY_COMMAND_LINK} || -L ${ANTIGRAVITY_COMMAND_LINK} ]] \
    || die "refusing to replace unmanaged path: ${ANTIGRAVITY_COMMAND_LINK}"
  if [[ -x ${installed_image} && -f ${marker} ]] \
     && grep -Fxq 'managed-by=lan-ipxe/setup-arch-workstation.sh' "${marker}"; then
    current_sha=$(sha512sum -- "${installed_image}") \
      || die "could not hash ${installed_image}"
    current_sha=${current_sha%% *}
    current_size=$(stat -c '%s' -- "${installed_image}") \
      || die "could not read the size of ${installed_image}"
    expected_current_sha=$(sed -n 's/^image-sha512=//p' "${marker}" | tail -1)
    if [[ ${current_sha} == "${expected_current_sha}" ]]; then
      current_version=$(sed -n 's/^version=//p' "${marker}" | tail -1)
    elif current_version=$(antigravity_appimage_version "${installed_image}"); then
      # The app replaced the image this script installed with its own update.
      self_updated=1
    else
      current_version=''
    fi
    if [[ ${current_version} == "${ANTIGRAVITY_VERSION}" \
          && ${current_sha} == "${ANTIGRAVITY_DESKTOP_SHA512}" \
          && ${current_size} == "${ANTIGRAVITY_DESKTOP_SIZE}" ]]; then
      note "Antigravity ${ANTIGRAVITY_VERSION}: present and verified"
      finish_antigravity_desktop "${install_dir}"
      return 0
    fi
    if [[ -n ${current_version} && ${current_version} != "${ANTIGRAVITY_VERSION}" ]] \
       && is_supported_antigravity_desktop_version "${current_version}" \
       && printf '%s\n%s\n' "${ANTIGRAVITY_VERSION}" "${current_version}" \
          | LC_ALL=C sort -V -C; then
      if (( self_updated )); then
        note "Antigravity ${current_version}: updated in place by the app (manifest ${ANTIGRAVITY_VERSION}); preserving it"
      else
        warn "Antigravity ${current_version} is newer than the current manifest ${ANTIGRAVITY_VERSION}; preserving it to avoid a downgrade"
      fi
      finish_antigravity_desktop "${install_dir}"
      return 0
    fi
  fi

  if [[ -e ${install_dir} || -L ${install_dir} ]]; then
    [[ -f ${marker} ]] \
      && grep -Fxq 'managed-by=lan-ipxe/setup-arch-workstation.sh' "${marker}" \
      || die "refusing to replace unmanaged Antigravity path: ${install_dir}"
  fi
  curl --proto '=https' --tlsv1.2 -fL --retry 3 \
    -o "${image}" "${ANTIGRAVITY_DESKTOP_URL}" \
    || die "could not download Antigravity ${ANTIGRAVITY_VERSION}"
  image_sha=$(sha512sum -- "${image}") || die "could not hash ${image}"
  image_sha=${image_sha%% *}
  [[ ${image_sha} == "${ANTIGRAVITY_DESKTOP_SHA512}" ]] \
    || die "Antigravity AppImage checksum mismatch for ${ARCH}"
  image_size=$(stat -c '%s' -- "${image}") \
    || die "could not read the Antigravity AppImage size"
  [[ ${image_size} == "${ANTIGRAVITY_DESKTOP_SIZE}" ]] \
    || die "Antigravity AppImage size mismatch for ${ARCH}"
  chmod 0755 "${image}"
  "${image}" --appimage-version >/dev/null 2>&1 \
    || die "the verified Antigravity artifact is not a runnable AppImage"

  [[ ! -e ${stage} && ! -L ${stage} && ! -e ${backup} && ! -L ${backup} ]] \
    || die "stale Antigravity staging path exists beside ${install_dir}"
  # User-owned so the app's own updater can replace the AppImage in place.
  owner=$(id -un) || die "could not determine the current user"
  group=$(id -gn) || die "could not determine the current user's primary group"
  sudo install -d -o "${owner}" -g "${group}" -m 0755 -- "${stage}"
  sudo install -o "${owner}" -g "${group}" -m 0755 -- "${image}" \
    "${stage}/Antigravity.AppImage"
  printf '%s\n' \
    'managed-by=lan-ipxe/setup-arch-workstation.sh' \
    "version=${ANTIGRAVITY_VERSION}" \
    "source-url=${ANTIGRAVITY_DESKTOP_URL}" \
    "image-size=${ANTIGRAVITY_DESKTOP_SIZE}" \
    "image-sha512=${ANTIGRAVITY_DESKTOP_SHA512}" \
    >"${marker_source}"
  sudo install -o "${owner}" -g "${group}" -m 0644 -- "${marker_source}" \
    "${stage}/.lan-ipxe-release"
  if [[ -e ${install_dir} || -L ${install_dir} ]]; then
    sudo mv -- "${install_dir}" "${backup}"
    if ! sudo mv -- "${stage}" "${install_dir}"; then
      sudo mv -- "${backup}" "${install_dir}" || true
      die "could not activate Antigravity ${ANTIGRAVITY_VERSION}"
    fi
    sudo rm -rf -- "${backup}"
  else
    sudo mv -- "${stage}" "${install_dir}"
  fi
  if command -v restorecon >/dev/null; then
    sudo restorecon -R "${install_dir}" \
      || die "failed to restore SELinux labels under ${install_dir}"
  fi
  "${installed_image}" --appimage-version >/dev/null 2>&1 \
    || die "installed Antigravity AppImage is not runnable"
  finish_antigravity_desktop "${install_dir}"
  note "Antigravity ${ANTIGRAVITY_VERSION}: installed from the verified latest AppImage"
}

# Optional bin directory keeps artifact/convergence tests isolated.
# shellcheck disable=SC2120
install_antigravity_cli() {
  local bin_dir=${1:-${HOME}/.local/bin}
  local dest=${bin_dir}/agy archive=${WORK_DIR}/antigravity-cli.tar.gz
  local marker=${dest}.lan-ipxe-release marker_source=${WORK_DIR}/antigravity-cli-release-marker
  local extract_dir=${WORK_DIR}/antigravity-cli archive_sha='' binary_sha='' version=''
  local expected_binary_sha=''
  if [[ -x ${dest} && -f ${marker} ]] \
     && grep -Fxq 'managed-by=lan-ipxe/setup-arch-workstation.sh' "${marker}" \
     && grep -Fxq "version=${ANTIGRAVITY_CLI_VERSION}" "${marker}" \
     && grep -Fxq "archive-sha512=${ANTIGRAVITY_CLI_ARCHIVE_SHA512}" "${marker}"; then
    binary_sha=$(sha256sum -- "${dest}") || die "could not hash ${dest}"
    binary_sha=${binary_sha%% *}
    expected_binary_sha=$(sed -n 's/^binary-sha256=//p' "${marker}" | tail -1)
    if [[ ${binary_sha} == "${expected_binary_sha}" ]]; then
      version=$("${dest}" --version 2>/dev/null) \
        || die "the installed Antigravity CLI is not runnable"
      [[ ${version} == "${ANTIGRAVITY_CLI_VERSION}" ]] \
        || die "the verified Antigravity CLI reported unexpected version ${version}"
      note "Antigravity CLI ${version}: present and verified"
      return 0
    fi
  fi
  # agy replaces itself in place when it self-updates, so a managed binary
  # that no longer matches its marker but is at least the manifest version
  # is the app's own update, not drift.
  if [[ -x ${dest} && -f ${marker} ]] \
     && grep -Fxq 'managed-by=lan-ipxe/setup-arch-workstation.sh' "${marker}" \
     && version=$("${dest}" --version 2>/dev/null) \
     && [[ ${version} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
     && printf '%s\n%s\n' "${ANTIGRAVITY_CLI_VERSION}" "${version}" \
        | LC_ALL=C sort -V -C; then
    note "Antigravity CLI ${version}: updated in place by agy (manifest ${ANTIGRAVITY_CLI_VERSION}); preserving it"
    return 0
  fi
  curl --proto '=https' --tlsv1.2 -fL --retry 3 \
    -o "${archive}" "${ANTIGRAVITY_CLI_URL}" \
    || die "could not download Antigravity CLI ${ANTIGRAVITY_CLI_VERSION}"
  archive_sha=$(sha512sum -- "${archive}") || die "could not hash ${archive}"
  archive_sha=${archive_sha%% *}
  [[ ${archive_sha} == "${ANTIGRAVITY_CLI_ARCHIVE_SHA512}" ]] \
    || die "Antigravity CLI archive checksum mismatch for ${ARCH}"
  mkdir -p "${extract_dir}"
  tar -xzf "${archive}" -C "${extract_dir}" antigravity \
    || die "Antigravity CLI archive has an unexpected layout"
  binary_sha=$(sha256sum -- "${extract_dir}/antigravity") \
    || die "could not hash the extracted Antigravity CLI"
  binary_sha=${binary_sha%% *}
  version=$("${extract_dir}/antigravity" --version 2>/dev/null) \
    || die "the verified Antigravity CLI is not runnable"
  [[ ${version} == "${ANTIGRAVITY_CLI_VERSION}" ]] \
    || die "Antigravity CLI reported unexpected version ${version}"
  printf '%s\n' \
    'managed-by=lan-ipxe/setup-arch-workstation.sh' \
    "version=${ANTIGRAVITY_CLI_VERSION}" \
    "source-url=${ANTIGRAVITY_CLI_URL}" \
    "archive-sha512=${ANTIGRAVITY_CLI_ARCHIVE_SHA512}" \
    "binary-sha256=${binary_sha}" \
    >"${marker_source}"
  put_file "${extract_dir}/antigravity" "${dest}" 0755
  put_file "${marker_source}" "${marker}" 0644
  "${dest}" --version >/dev/null 2>&1 \
    || die "the installed Antigravity CLI is not runnable"
  note "Antigravity CLI ${version}: installed as ~/.local/bin/agy"
}

install_codex_cli() {
  local installer=${WORK_DIR}/codex-install.sh
  curl --proto '=https' --tlsv1.2 -fsSL "${CODEX_INSTALLER_URL}" -o "${installer}" \
    || die "could not download the official Codex CLI installer"
  sh -n "${installer}" || die "the downloaded Codex CLI installer is not valid POSIX shell"
  PATH="${HOME}/.local/bin:${PATH}" \
    CODEX_INSTALL_DIR="${HOME}/.local/bin" \
    CODEX_NON_INTERACTIVE=true \
    CODEX_INSTALLER_USE_RELEASES_OPENAI_COM=true \
    sh "${installer}" \
    || die "the official Codex CLI installer failed"
  [[ -x ${HOME}/.local/bin/codex ]] \
    || die "the Codex CLI installer did not create ~/.local/bin/codex"
  "${HOME}/.local/bin/codex" --version >/dev/null \
    || die "the installed Codex CLI is not runnable"
  note "Codex CLI: current official standalone release installed"
}

install_claude_cli() {
  local installer=${WORK_DIR}/claude-install.sh
  curl --proto '=https' --tlsv1.2 -fsSL "${CLAUDE_INSTALLER_URL}" -o "${installer}" \
    || die "could not download the official Claude Code installer"
  bash -n "${installer}" || die "the downloaded Claude Code installer is not valid Bash"
  PATH="${HOME}/.local/bin:${PATH}" bash "${installer}" \
    || die "the official Claude Code installer failed"
  [[ -x ${HOME}/.local/bin/claude ]] \
    || die "the Claude Code installer did not create ~/.local/bin/claude"
  "${HOME}/.local/bin/claude" --version >/dev/null \
    || die "the installed Claude Code CLI is not runnable"
  note "Claude Code: current official native release installed (self-updating)"
}

# install_switchworks_arch: the latest Switchworks release package, verified
# against the SHA-256 GitHub publishes for that exact asset and installed with
# pacman -U (so pacman owns its files, units and sysusers). An installed
# version that is the latest or newer is left alone.
install_switchworks_arch() {
  local installed package=${WORK_DIR}/${SWITCHWORKS_ASSET}
  resolve_github_release_asset jm2/switchworks "${SWITCHWORKS_RELEASE_API}" "${SWITCHWORKS_ASSET}"
  installed=$(pacman -Q switchworks 2>/dev/null) || installed=
  installed=${installed#switchworks }
  if [[ -n ${installed} ]] && (( $(vercmp "${installed%-*}" "${RESOLVED_VERSION}") >= 0 )); then
    note "switchworks ${installed}: installed (latest release ${RESOLVED_VERSION})"
    return 0
  fi
  curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "${package}" "${RESOLVED_URL}" \
    || die "could not download Switchworks ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${package}" | sha256sum -c - >/dev/null \
    || die "Switchworks checksum mismatch for ${SWITCHWORKS_ASSET}"
  sudo pacman -U --noconfirm --needed -- "${package}" \
    || die "could not install the Switchworks package"
  pacman -Q switchworks &>/dev/null || die "switchworks is not installed after pacman -U"
  note "switchworks ${RESOLVED_VERSION}: installed from the verified GitHub release package"
}

# Removes the pacman/AUR builds the native installs replace. The AUR
# antigravity package owns /opt/Antigravity, so it must go before the AppImage
# install claims that path; the CLI packages go after their native successors
# are in place so the commands are never missing.
remove_retired_ai_pkgs_arch() {
  local package installed=()
  for package in "$@"; do
    if pkg_installed "${package}"; then
      installed+=("${package}")
    fi
  done
  if (( ! ${#installed[@]} )); then
    note "pacman/AUR builds replaced by native installs: absent ($*)"
    return 0
  fi
  sudo pacman -Rns --noconfirm "${installed[@]}" \
    || die "could not remove packages replaced by native installs: ${installed[*]}"
  for package in "${installed[@]}"; do
    ! pkg_installed "${package}" \
      || die "${package} is still installed"
  done
  note "removed in favor of self-updating native installs: ${installed[*]}"
}

verify_native_ai_tools_arch() {
  local package
  for package in "${RETIRED_AI_PKGS[@]}" antigravity-ide; do
    ! pkg_installed "${package}" \
      || die "${package} is still installed"
  done
  [[ -x ${ANTIGRAVITY_INSTALL_DIR}/Antigravity.AppImage ]] \
    || die "the Antigravity AppImage is not installed"
  command -v antigravity >/dev/null \
    || die "the antigravity command is unavailable"
  for package in agy claude codex; do
    [[ -x ${HOME}/.local/bin/${package} ]] \
      || die "the native ${package} command is missing from ~/.local/bin"
  done
  "${HOME}/.local/bin/agy" --version >/dev/null 2>&1 \
    || die "the installed Antigravity CLI is not runnable"
  note "Antigravity AppImage, agy, claude, codex: native"
}

# Rust comes only from rustup. rustup conflicts with Arch's rust package, so
# a non-interactive transaction cannot swap them; remove the distro toolchain
# (and its version-pinned split packages) and install rustup immediately so
# cargo/rustc are absent only for the length of this step.
installed_rust_distro_pkgs() {
  local package
  INSTALLED_RUST_DISTRO_PKGS=()
  for package in "${RUST_DISTRO_PKGS[@]}"; do
    if pkg_installed "${package}"; then
      INSTALLED_RUST_DISTRO_PKGS+=("${package}")
    fi
  done
}

transition_rust_to_rustup_arch() {
  installed_rust_distro_pkgs
  if (( ! ${#INSTALLED_RUST_DISTRO_PKGS[@]} )); then
    note "distro Rust packages: absent"
    return 0
  fi
  sudo pacman -Rdd --noconfirm "${INSTALLED_RUST_DISTRO_PKGS[@]}" \
    || die "could not remove distro Rust before installing rustup: ${INSTALLED_RUST_DISTRO_PKGS[*]}"
  ! pkg_installed rust || die "rust is still installed"
  sudo pacman -S --needed --noconfirm rustup \
    || die "could not install rustup after removing distro Rust"
  pacman -Q rustup &>/dev/null || die "rustup was not installed after the Rust transition"
  note "distro Rust replaced by rustup: ${INSTALLED_RUST_DISTRO_PKGS[*]}"
}

# rustup_state: read the per-user rustup state from disk without running
# rustup (which may auto-install toolchains). Sets RUSTUP_DEFAULT_SET,
# RUSTUP_TOOLCHAIN_PRESENT and RUSTUP_MISSING_COMPONENTS.
rustup_state() {
  local home=${RUSTUP_HOME:-${HOME}/.rustup} component components=''
  local toolchain=${home}/toolchains/${RUST_TOOLCHAIN}
  RUSTUP_DEFAULT_SET=0
  RUSTUP_TOOLCHAIN_PRESENT=0
  RUSTUP_MISSING_COMPONENTS=()
  if [[ -f ${home}/settings.toml ]] \
     && grep -Eq '^[[:space:]]*default_toolchain[[:space:]]*=' "${home}/settings.toml"; then
    RUSTUP_DEFAULT_SET=1
  fi
  [[ -d ${toolchain} ]] && RUSTUP_TOOLCHAIN_PRESENT=1
  if [[ -f ${toolchain}/lib/rustlib/components ]]; then
    components=$(<"${toolchain}/lib/rustlib/components")
  fi
  for component in "${RUST_COMPONENTS[@]}"; do
    grep -Eq "^${component}(-|$)" <<<"${components}" \
      || RUSTUP_MISSING_COMPONENTS+=("${component}")
  done
}

# Per-user stable toolchain. Existing project overrides and a non-stable
# default are preserved; only an unset default becomes stable.
configure_rustup_toolchain() {
  command -v rustup >/dev/null || die "rustup is not installed"
  rustup_state
  if (( ! RUSTUP_TOOLCHAIN_PRESENT || ! NO_UPGRADE )); then
    rustup toolchain install stable --profile minimal --no-self-update \
      || die "could not install/update the rustup stable toolchain"
  fi
  rustup_state
  if (( ${#RUSTUP_MISSING_COMPONENTS[@]} )); then
    rustup component add --toolchain stable "${RUSTUP_MISSING_COMPONENTS[@]}" \
      || die "could not add Rust components: ${RUSTUP_MISSING_COMPONENTS[*]}"
  fi
  if (( ! RUSTUP_DEFAULT_SET )); then
    rustup default stable || die "could not set the rustup default toolchain"
  fi
  rustup_state
  (( RUSTUP_TOOLCHAIN_PRESENT && RUSTUP_DEFAULT_SET && ! ${#RUSTUP_MISSING_COMPONENTS[@]} )) \
    || die "rustup stable toolchain is incomplete"
  note "rustup stable + ${RUST_COMPONENTS[*]}: present"
}

# microcode_package: print the microcode package for this CPU, if any.
microcode_package() {
  local vendor
  vendor=$(awk -F ': ' '/^vendor_id/{print $2; exit}' /proc/cpuinfo 2>/dev/null) || vendor=
  case ${vendor} in
    AuthenticAMD) printf 'amd-ucode\n' ;;
    GenuineIntel) printf 'intel-ucode\n' ;;
  esac
}

# sync_dbs_present: succeed only when every configured repository already has
# a sync database, which --no-upgrade needs to install without syncing.
sync_dbs_present() {
  local db_path repo repos
  db_path=$(pacman-conf DBPath 2>/dev/null) || db_path=/var/lib/pacman/
  repos=$(pacman-conf --repo-list 2>/dev/null) || die "could not read /etc/pacman.conf"
  while IFS= read -r repo; do
    [[ -z ${repo} || -s ${db_path%/}/sync/${repo}.db ]] || return 1
  done <<<"${repos}"
}

#--- Security helpers (ClamAV, firewalld, auditd, AIDE, Wazuh) --------------

# render_clamd_config <base-config> <downloads-dir>...: print the managed
# clamd config. clamd.conf has no glob support for OnAccessIncludePath, so the
# watched directories are generated at apply time from the invoking user's
# $HOME; apply installs this exact rendering and --check compares against it,
# keeping drift well-defined.
render_clamd_config() {
  local base=$1 path
  shift
  cat -- "${base}"
  printf '# Generated at apply time by setup-arch-workstation.sh: watched\n'
  printf '# Downloads directories (realtime coverage is Downloads-only).\n'
  for path in "$@"; do
    printf 'OnAccessIncludePath %s\n' "${path}"
  done
}

# clamav_db_missing <db-dir>: true while the main or daily definition database
# is absent (each ships as .cvd or the freshclam-optimized .cld form). Arch's
# clamav-daemon units gate on exactly these files (ConditionPathExistsGlob),
# so the database must exist before the daemon is started.
clamav_db_missing() {
  local db_dir=$1
  [[ -f ${db_dir}/main.cvd || -f ${db_dir}/main.cld ]] || return 0
  [[ -f ${db_dir}/daily.cvd || -f ${db_dir}/daily.cld ]] || return 0
  return 1
}

# bootstrap_clamav_db <db-dir>: one-time `sudo freshclam`. The running
# freshclam daemon holds the update lock, so it is stopped first (and
# restarted afterwards by the caller's enable+start). Optional dir keeps the
# mocked test unprivileged. No SELinux relabelling exists on Arch.
# shellcheck disable=SC2120
bootstrap_clamav_db() {
  local db_dir=${1:-/var/lib/clamav}
  if ! clamav_db_missing "${db_dir}"; then
    note "ClamAV definition database: present"
    return 0
  fi
  log "Bootstrapping the ClamAV definition database (one-time freshclam)"
  if systemctl is-active --quiet clamav-freshclam.service 2>/dev/null; then
    sudo systemctl stop clamav-freshclam.service \
      || die "could not stop clamav-freshclam.service, which holds the freshclam lock"
  fi
  sudo freshclam || die "freshclam could not download the initial database"
  clamav_db_missing "${db_dir}" \
    && die "freshclam completed but ${db_dir} still lacks the main/daily database"
  note "ClamAV definition database: bootstrapped"
}

# ensure_started_unit <unit> <changed>: start the unit now (the user wants
# protection immediately, unlike the enable-only SERVICES set), restart it
# only when its configuration actually changed, and fail closed.
ensure_started_unit() {
  local unit=$1 changed=$2
  if systemctl is-active --quiet "${unit}" 2>/dev/null; then
    if (( changed )); then
      sudo systemctl restart "${unit}" || die "could not restart ${unit}"
      note "${unit}: restarted (configuration changed)"
    else
      note "${unit}: active"
    fi
  else
    sudo systemctl start "${unit}" || die "could not start ${unit}"
    note "${unit}: started"
  fi
  systemctl is-active --quiet "${unit}" || die "${unit} did not become active"
}

# Sources the workstation-lan zone trusts: the LAN and SD-WAN IPv4 ranges,
# the LAN's on-link IPv6 ULA prefix (the router's RA, which mDNS advertises
# hosts under) and IPv6 link-local (HDHomeRun's IPv6 discovery replies come
# from it). Without the IPv6 sources, a LAN peer connecting over IPv6 falls
# into the default workstation zone and every LAN service rejects it. ULA
# prefixes routed through other routers on the segment are not trusted.
LAN_SOURCES=(192.168.0.0/23 192.168.2.0/23 fd58:f926:7f80:d778::/64 fe80::/10)

# render_lan_zone <service>...: print the source-bound workstation-lan zone.
# The service list is decided by select_profile, so profile-gated ports never
# open for profiles that do not install the service behind them. Apply
# installs this exact rendering; --check compares against it.
render_lan_zone() {
  local service source
  printf '<?xml version="1.0" encoding="utf-8"?>\n'
  printf '<zone>\n'
  printf '  <short>Workstation LAN</short>\n'
  printf '  <description>Trusted LAN (192.168.0.0/23, IPv6 fd58:f926:7f80:d778::/64 and link-local) and SD-WAN (192.168.2.0/23) sources: services that must never be reachable from the Internet. firewalld classifies each packet into exactly one zone, so SSH is listed here too: LAN peers never fall through to the default workstation zone, which keeps SSH reachable for WAN port forwarding.</description>\n'
  for source in "${LAN_SOURCES[@]}"; do
    printf '  <source address="%s"/>\n' "${source}"
  done
  for service in "$@"; do
    printf '  <service name="%s"/>\n' "${service}"
  done
  printf '</zone>\n'
}

# Networked games get one firewalld service each under
# files/etc/firewalld/services/game-*.xml (the file name is the service name).
# full adds the one it installs (Cro-Mag Rally) to the zone above; the
# standalone games profile opens all of them through render_games_policy.
# firewalld limits policy names to 18 characters. The policy was first named
# workstation-lan-games (21), which firewalld refuses: the games profile could
# not open its ports, and once that file exists firewalld drops the whole user
# configuration (zones included) on its next start and runs on stock settings.
# Every firewall step removes the old file (retire_invalid_games_policy).
GAMES_FIREWALL_POLICY=workstation-games
RETIRED_GAMES_FIREWALL_POLICY=workstation-lan-games
RETIRED_GAMES_POLICY_FILE=/etc/firewalld/policies/${RETIRED_GAMES_FIREWALL_POLICY}.xml

# retire_invalid_games_policy: remove the invalid policy file earlier runs
# wrote; sets FIREWALL_CHANGED so the caller reloads firewalld.
retire_invalid_games_policy() {
  local old=${RETIRED_GAMES_POLICY_FILE}
  [[ -e ${old} || -L ${old} ]] || return 0
  sudo rm -f -- "${old}" || die "could not remove ${old}"
  FIREWALL_CHANGED=1
  note "${old}: removed (an invalid policy name that made firewalld ignore its configuration)"
}

# game_firewall_services: the game service names, sorted in the C locale so
# every rendering that lists them is deterministic.
game_firewall_services() {
  local file
  for file in "${FILES}"/etc/firewalld/services/game-*.xml; do
    [[ -e ${file} ]] || continue
    file=${file##*/}
    printf '%s\n' "${file%.xml}"
  done | LC_ALL=C sort
}

# render_games_policy <service>...: the games profile's firewalld policy,
# opening the game services to LAN peers (traffic the workstation-lan zone
# classifies, addressed to this host). A policy rather than more services in
# that zone: core/full render the zone file whole and would drop anything the
# games profile added, while a separate file leaves each profile owning, and
# --check comparing, only its own.
render_games_policy() {
  local service
  printf '<?xml version="1.0" encoding="utf-8"?>\n'
  printf '<policy target="CONTINUE">\n'
  printf '  <short>Workstation LAN games</short>\n'
  printf '  <description>Game hosting and LAN discovery ports, opened to the workstation-lan sources only. Installed by the games profile beside the zone that core/full render.</description>\n'
  printf '  <ingress-zone name="workstation-lan"/>\n'
  printf '  <egress-zone name="HOST"/>\n'
  for service in "$@"; do
    printf '  <service name="%s"/>\n' "${service}"
  done
  printf '</policy>\n'
}

# games_policy_services: what the games profiles' policy opens: every game
# service plus Steam's in-home streaming and LAN transfers for the Steam client
# they install, sorted like game_firewall_services.
games_policy_services() {
  { game_firewall_services; printf 'steam-streaming\n'; } | LC_ALL=C sort
}

# install_game_firewall_services: put every game service definition in
# /etc/firewalld/services; sets FIREWALL_CHANGED when one was written.
install_game_firewall_services() {
  local service
  while read -r service; do
    put_file -s "${FILES}/etc/firewalld/services/${service}.xml" \
      "/etc/firewalld/services/${service}.xml"
    if (( PUT_FILE_CHANGED )); then FIREWALL_CHANGED=1; fi
  done < <(game_firewall_services)
}

# check_game_firewall_services: --check mirror of install_game_firewall_services.
check_game_firewall_services() {
  local service
  while read -r service; do
    check_file "${FILES}/etc/firewalld/services/${service}.xml" \
      "/etc/firewalld/services/${service}.xml"
  done < <(game_firewall_services)
}

# games_firewall_ready: firewalld runs and core/full has created the
# workstation-lan zone the games policy attaches to (a policy naming a
# missing zone would stop firewalld from loading its configuration).
games_firewall_ready() {
  command -v firewall-cmd >/dev/null \
    && systemctl is-active --quiet firewalld.service \
    && firewall-cmd --get-zones 2>/dev/null | grep -qw workstation-lan
}

# check_games_firewall: --check mirror of apply_games_firewall.
check_games_firewall() {
  local -a services
  if [[ -e ${RETIRED_GAMES_POLICY_FILE} ]]; then
    report DRIFT "${RETIRED_GAMES_POLICY_FILE}: invalid policy name (firewalld ignores its whole configuration); removed on apply"
  fi
  if ! games_firewall_ready; then
    report NOTE "firewall: no running firewalld with a workstation-lan zone (core/full sets it up); game ports not managed"
    return 0
  fi
  check_game_firewall_services
  mapfile -t services < <(games_policy_services)
  if printf '%s\n' "${services[@]}" | grep -qx steam-streaming; then
    check_file "${FILES}/etc/firewalld/services/steam-streaming.xml" \
      /etc/firewalld/services/steam-streaming.xml
  fi
  check_file <(render_games_policy "${services[@]}") \
    "/etc/firewalld/policies/${GAMES_FIREWALL_POLICY}.xml" 'differs from the rendered policy'
}

# apply_games_firewall: install the game service definitions and the policy
# opening them to LAN peers, reload firewalld when either changed, then verify
# the running policy. Skipped (with a warning) before core/full has set up
# firewalld, so a games-only host never gets a policy for a missing zone.
apply_games_firewall() {
  local -a services
  local running
  log "Firewall (policy ${GAMES_FIREWALL_POLICY}: game ports for the workstation-lan sources)"
  # Before the readiness check: the invalid file can be why the workstation-lan
  # zone is missing (firewalld fell back to its stock configuration).
  FIREWALL_CHANGED=0
  retire_invalid_games_policy
  if (( FIREWALL_CHANGED )) && systemctl is-active --quiet firewalld.service; then
    sudo firewall-cmd --reload >/dev/null || die "firewalld could not reload after removing the invalid games policy"
  fi
  if ! games_firewall_ready; then
    warn "firewalld is not running with a workstation-lan zone; game ports not opened (run the core or full profile first)"
    return 0
  fi
  mapfile -t services < <(games_policy_services)
  FIREWALL_CHANGED=0
  install_game_firewall_services
  if printf '%s\n' "${services[@]}" | grep -qx steam-streaming; then
    put_file -s "${FILES}/etc/firewalld/services/steam-streaming.xml" /etc/firewalld/services/steam-streaming.xml
    if (( PUT_FILE_CHANGED )); then FIREWALL_CHANGED=1; fi
  fi
  render_games_policy "${services[@]}" >"${WORK_DIR}/${GAMES_FIREWALL_POLICY}.xml"
  put_file -s "${WORK_DIR}/${GAMES_FIREWALL_POLICY}.xml" \
    "/etc/firewalld/policies/${GAMES_FIREWALL_POLICY}.xml"
  if (( PUT_FILE_CHANGED )); then FIREWALL_CHANGED=1; fi
  if (( FIREWALL_CHANGED )); then
    sudo firewall-cmd --check-config \
      || die "firewalld rejects the game service/policy files; not reloading"
    sudo firewall-cmd --reload || die "firewalld could not load the game policy"
    note "firewalld reloaded"
  fi
  running=$(firewall-cmd --policy="${GAMES_FIREWALL_POLICY}" --list-services 2>/dev/null \
    | tr ' ' '\n' | LC_ALL=C sort | paste -sd ' ')
  [[ ${running} == "${services[*]}" ]] \
    || die "policy ${GAMES_FIREWALL_POLICY} is not in effect (running: ${running:-none})"
  note "${GAMES_FIREWALL_POLICY}: ${services[*]}"
}

# render_wazuh_config <stock-ossec.conf> <manager>: the agent configuration
# with the manager address applied and local log collection appended: the
# audit log (Wazuh's audit log format understands the audit rules) and one
# journald block (Wazuh 4.8+) filtered to the ClamAV units and rasdaemon,
# whose ECC, machine-check and PCIe error records go to the journal. Pure
# stdout so --check-style comparisons and tests can render it offline.
render_wazuh_config() {
  local conf=$1 manager=$2
  sed -e "s|<address>[^<]*</address>|<address>${manager}</address>|" -- "${conf}" \
    | awk '
        # earlier runs wrote one journald block per ClamAV unit with the unit
        # name as <location>, which Wazuh rejects; those exact blocks are
        # dropped and replaced by the filtered block below.
        function keep(line) {
          lines[++nl] = line
          if (index(line, "/var/log/audit/audit.log")) have_audit = 1
          if (line == filter) have_units = 1
        }
        BEGIN {
          filter = "    <filter field=\"_SYSTEMD_UNIT\">^(clamav-clamonacc|clamav-media-scan|rasdaemon)\\.service$</filter>"
        }
        $0 == "  <localfile>" { held = $0; hold = 1; next }
        hold {
          held = held "\n" $0
          if ($0 != "  </localfile>") next
          hold = 0
          if (held ~ /<log_format>journald<\/log_format>/ && held ~ /<location>clamav-(clamonacc|media-scan)\.service<\/location>/) next
          n = split(held, parts, "\n")
          for (k = 1; k <= n; k++) keep(parts[k])
          next
        }
        { keep($0) }
        END {
          if (hold) { n = split(held, parts, "\n"); for (k = 1; k <= n; k++) keep(parts[k]) }
          stanza_audit = \
            "  <localfile>\n" \
            "    <log_format>audit</log_format>\n" \
            "    <location>/var/log/audit/audit.log</location>\n" \
            "  </localfile>"
          stanza_units = \
            "  <localfile>\n" \
            "    <location>journald</location>\n" \
            "    <log_format>journald</log_format>\n" \
            filter "\n" \
            "  </localfile>"
          for (i = nl; i >= 1; i--)
            if (lines[i] == "</ossec_config>") break
          for (j = 1; j <= nl; j++) {
            if (j == i) {
              if (!have_audit) print stanza_audit
              if (!have_units) print stanza_units
            }
            print lines[j]
          }
        }'
}

# Install the rendered ossec.conf. Split from render_wazuh_config so the
# manager-gated enable logic stays testable without /var/ossec.
# shellcheck disable=SC2120
configure_wazuh_agent() {
  local conf=${1:-/var/ossec/etc/ossec.conf}
  local rendered=${WORK_DIR}/ossec.conf
  local count
  [[ -f ${conf} ]] || die "the Wazuh agent configuration ${conf} is missing"
  count=$(grep -c '<address>' -- "${conf}" || true)
  # The stock agent ossec.conf has exactly one <address> (the manager entry
  # under <client><server>); a different layout means someone customized it
  # and blind editing could corrupt it.
  (( count == 1 )) \
    || die "unexpected Wazuh agent configuration (${count} <address> elements in ${conf}); configure it manually"
  render_wazuh_config "${conf}" "${WAZUH_MANAGER}" >"${rendered}"
  put_file -s "${rendered}" "${conf}"
  WAZUH_CONF_CHANGED=${PUT_FILE_CHANGED}
  grep -Fq "<address>${WAZUH_MANAGER}</address>" -- "${conf}" \
    || die "the manager address did not land in ${conf}"
  # The awk append silently no-ops when </ossec_config> is missing, so verify
  # the audit-log stanza landed too instead of trusting the rendering.
  grep -Fq '<location>/var/log/audit/audit.log</location>' -- "${conf}" \
    || die "the audit log collection stanza did not land in ${conf}"
  grep -Fq '<filter field="_SYSTEMD_UNIT">^(clamav-clamonacc|clamav-media-scan|rasdaemon)' -- "${conf}" \
    || die "the journald collection stanza did not land in ${conf}"
}

# /etc/audit is root-only, so every audit helper reads through sudo; the
# check mode only calls them after `sudo -n true` succeeds.
AUDIT_TASK_NEVER_RE='^-a[[:space:]]+(task,never|never,task)'

# disable_audit_task_never: comment out "-a task,never" in rules.d. Fedora's
# stock audit.rules ships it to avoid per-syscall overhead, but it turns off
# syscall auditing for every task, so none of the workstation rules (file
# watches included) would ever record an event. Returns 0 when it edited a
# file, 1 when there was nothing to do.
disable_audit_task_never() {
  local file edited=1
  while IFS= read -r file; do
    [[ -n ${file} ]] || continue
    sudo sed -i -E "s/${AUDIT_TASK_NEVER_RE}/# disabled by ${0##*/} (turns off all syscall auditing): &/" -- "${file}" \
      || die "could not disable the task,never audit rule in ${file}"
    note "${file}: task,never audit rule disabled"
    edited=0
  done < <(sudo grep -rlE --include='*.rules' "${AUDIT_TASK_NEVER_RE}" /etc/audit/rules.d 2>/dev/null || true)
  return "${edited}"
}

# audit_rules_effective: the workstation rules are in the kernel and no
# task,never rule is suppressing them. auditctl -l prints file watches either
# as "-w ... -k identity" or as "-F key=identity" depending on how they were
# written, so accept both. auditctl -R stops at the first rule it cannot load,
# so the file's first (identity) and last (auditd_config) keys must both be
# present.
audit_rules_effective() {
  local rules
  rules=$(sudo auditctl -l 2>/dev/null) || return 1
  grep -Eq '(key=|-k )identity' <<<"${rules}" || return 1
  grep -Eq '(key=|-k )auditd_config' <<<"${rules}" || return 1
  ! grep -Eq '(task,never|never,task)' <<<"${rules}"
}

# Set by configure_wazuh_agent when it rewrote ossec.conf.
WAZUH_CONF_CHANGED=0

# wazuh_service_action: enable+start the agent for a configured manager, or
# disable+stop it when none is (a running agent would only log connection
# failures, and an enrolled-but-orphaned agent is worse than a disabled one).
# Split out so the manager gating is testable with a mocked systemctl.
wazuh_service_action() {
  if [[ -n ${WAZUH_MANAGER} ]]; then
    local was_active=0
    systemctl is-active --quiet wazuh-agent 2>/dev/null && was_active=1
    sudo systemctl enable --now wazuh-agent \
      || die "could not enable wazuh-agent for manager ${WAZUH_MANAGER}"
    # enable --now leaves a running agent on its old ossec.conf.
    if (( was_active && ${WAZUH_CONF_CHANGED:-0} )); then
      sudo systemctl restart wazuh-agent \
        || die "could not restart wazuh-agent to load its new configuration"
      note "wazuh-agent: restarted to load its new configuration"
    fi
    systemctl is-active --quiet wazuh-agent \
      || die "wazuh-agent did not become active for manager ${WAZUH_MANAGER}"
    note "wazuh-agent: configured for ${WAZUH_MANAGER} and started"
  else
    if systemctl is-enabled --quiet wazuh-agent 2>/dev/null \
       || systemctl is-active --quiet wazuh-agent 2>/dev/null; then
      sudo systemctl disable --now wazuh-agent \
        || die "could not disable wazuh-agent (no manager configured)"
    fi
    ! systemctl is-active --quiet wazuh-agent 2>/dev/null \
      || die "wazuh-agent is still active without a configured manager"
    note "wazuh-agent: left disabled (no --wazuh-manager supplied)"
  fi
}

#--- Check / dry-run --------------------------------------------------------
CHECK_DRIFT=0
CHECK_CURRENT=0
report() {
  local status=$1
  shift
  printf '%-8s %s\n' "${status}" "$*"
  case ${status} in
    DRIFT)   CHECK_DRIFT=$((CHECK_DRIFT + 1)) ;;
    CURRENT) CHECK_CURRENT=$((CHECK_CURRENT + 1)) ;;
  esac
}

# file_matches <src> <dst>: 0 when <dst> holds <src>'s content, 1 when it
# differs or is missing, 2 when it cannot be read: a root-only directory
# (/etc/firewalld, /etc/audit) without cached sudo. <dst> is read through
# `sudo -n cat` rather than handing <src> to sudo, which closes the /dev/fd
# descriptors a rendered (process-substitution) <src> lives on.
file_matches() {
  local src=$1 dst=$2 dir=${2%/*}
  # The nearest directory that visibly exists: when the user can search it,
  # a <dst> that is not there is really missing.
  while [[ -n ${dir} && ! -e ${dir} ]]; do dir=${dir%/*}; done
  if [[ -r ${dst} ]] || { [[ ! -e ${dst} ]] && [[ -x ${dir:-/} ]]; }; then
    cmp -s -- "${src}" "${dst}" && return 0
    return 1
  fi
  if sudo -n true 2>/dev/null; then
    sudo -n cat -- "${dst}" 2>/dev/null | cmp -s -- "${src}" - && return 0
    return 1
  fi
  return 2
}

# check_file <src> <dst> [drift detail]: CURRENT/DRIFT for one file, or a
# NOTE when only root can read it and sudo is not cached.
check_file() {
  local detail=${3:-missing or differs from files/} rc=0
  file_matches "$1" "$2" || rc=$?
  case ${rc} in
    0) report CURRENT "$2" ;;
    1) report DRIFT "$2: ${detail}" ;;
    *) report NOTE "$2: unverified (root-only; run sudo -v first)" ;;
  esac
}

# check_managed_file <user|root> <src> <dst> <mode>: the read-only mirror of
# put_file's convergence test. A file only root can read (/etc/firewalld and
# /etc/audit are 0750) is inspected through cached sudo, and reported
# unverified rather than drifted without it.
check_managed_file() {
  local owner=$1 src=$2 dst=$3 mode=$4 uid=${EUID} gid expected_mode rc=0
  local -a as_root=()
  gid=$(id -g) || die "could not determine the current user's primary group"
  if [[ ${owner} == root ]]; then uid=0; gid=0; fi
  expected_mode=$(printf '%o' "$((8#${mode}))")
  file_matches "${src}" "${dst}" || rc=$?
  if (( rc == 2 )); then
    report NOTE "${dst}: unverified (root-only; run sudo -v first)"
    return 0
  fi
  # A match through sudo means the user cannot read the file; stat it as root.
  [[ -r ${dst} ]] || as_root=(sudo -n)
  if (( rc == 0 )) && "${as_root[@]}" test -f "${dst}" && ! "${as_root[@]}" test -L "${dst}" \
     && [[ $("${as_root[@]}" stat -c '%a:%u:%g' -- "${dst}") == "${expected_mode}:${uid}:${gid}" ]]; then
    report CURRENT "${dst}"
  else
    report DRIFT "${dst}: differs from files/${src#"${FILES}"/} (content, type, mode or owner)"
  fi
}

# check_packages <label> <name>...: report every missing package (pacman -T
# against the local database; groups expanded from the existing sync DBs).
check_packages() {
  local label=$1 package
  shift
  expand_groups "$@"
  find_missing_pkgs "${WANTED_PKGS[@]}"
  for package in "${MISSING_PKGS[@]}"; do
    report DRIFT "${label} package ${package}: not installed"
  done
  (( ${#MISSING_PKGS[@]} )) \
    || report CURRENT "${label} packages (${#WANTED_PKGS[@]})"
}

# check_system_state: locale, vi link and GRUB config (split out for tests).
check_system_state() {
  if grep -Eq '^[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)' /etc/locale.gen 2>/dev/null \
     && locale -a 2>/dev/null | grep -Fxi 'en_US.utf8' >/dev/null; then
    report CURRENT "en_US.UTF-8 locale"
  else
    report DRIFT "en_US.UTF-8 locale: not enabled/generated"
  fi
  if [[ -L /usr/bin/vi && $(readlink -f -- /usr/bin/vi) == $(readlink -f -- /usr/bin/vim) ]]; then
    report CURRENT "/usr/bin/vi -> vim"
  else
    report DRIFT "/usr/bin/vi: not a link to vim"
  fi
  if [[ -s /boot/grub/grub.cfg ]]; then
    report CURRENT "/boot/grub/grub.cfg: present"
  else
    report DRIFT "/boot/grub/grub.cfg: missing"
  fi
}

# check_security_state: read-only mirror of the security steps (split out for
# tests, like check_system_state). The two *rendered* files are compared
# against the same deterministic rendering the apply steps install.
check_security_state() {
  local unit
  if cmp -s \
      <(render_clamd_config "${FILES}/etc/clamav/clamd.conf" "${HOME}/Downloads") \
      /etc/clamav/clamd.conf; then
    report CURRENT "/etc/clamav/clamd.conf (rendered)"
  else
    report DRIFT "/etc/clamav/clamd.conf: differs from the rendered configuration"
  fi
  check_file <(render_lan_zone "${FIREWALL_LAN_SERVICES[@]}") \
    /etc/firewalld/zones/workstation-lan.xml 'differs from the rendered zone'
  if [[ -e ${RETIRED_GAMES_POLICY_FILE} ]]; then
    report DRIFT "${RETIRED_GAMES_POLICY_FILE}: invalid policy name (firewalld ignores its whole configuration); removed on apply"
  fi
  check_game_firewall_services
  for unit in clamav-freshclam.service clamav-daemon.service \
              clamav-clamonacc.service clamav-media-scan.service \
              firewalld.service auditd.service aide-check.timer freon-sensors.service; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null; then
      report CURRENT "${unit}: enabled"
    else
      report DRIFT "${unit}: not enabled"
    fi
  done
  # Audit rules: /etc/audit is root-only, so this needs cached sudo.
  if sudo -n true 2>/dev/null; then
    if sudo grep -rqE --include='*.rules' "${AUDIT_TASK_NEVER_RE}" /etc/audit/rules.d 2>/dev/null; then
      report DRIFT "audit rules.d: a task,never rule disables all syscall auditing"
    fi
    if audit_rules_effective; then
      report CURRENT "audit rules: loaded"
    else
      report DRIFT "audit rules: not in effect (identity rules missing or task,never loaded)"
    fi
  else
    report NOTE "audit rules: unverified (root-only /etc/audit; run sudo -v first)"
  fi
  # /var/lib/aide is root-only (0700), so an unprivileged test always fails;
  # ask sudo non-interactively and say so when it cannot answer.
  if sudo -n test -f /var/lib/aide/aide.db.gz 2>/dev/null; then
    report CURRENT "AIDE database"
  elif sudo -n true 2>/dev/null; then
    report NOTE "AIDE database: initialized after the AUR phase on apply"
  else
    report NOTE "AIDE database: unverified (root-only /var/lib/aide; run sudo -v first)"
  fi
  if pacman -Q wazuh-agent &>/dev/null; then
    if [[ -n ${WAZUH_MANAGER} ]]; then
      systemctl is-enabled --quiet wazuh-agent 2>/dev/null \
        && report CURRENT "wazuh-agent: enabled" \
        || report DRIFT "wazuh-agent: not enabled for ${WAZUH_MANAGER}"
    else
      ! systemctl is-active --quiet wazuh-agent 2>/dev/null \
        && report CURRENT "wazuh-agent: installed and disabled (no manager configured)" \
        || report DRIFT "wazuh-agent: active without a configured manager"
    fi
  else
    report NOTE "wazuh-agent: installed by the AUR phase on apply"
  fi
}

run_check() {
  local repo_list group_output group package_line version comparison entry
  local owner src dst mode unit package status name
  CHECK_DRIFT=0
  CHECK_CURRENT=0
  printf 'Profile: %s; mode: check (read-only)\n' "${PROFILE}"

  repo_list=$(pacman-conf --repo-list 2>/dev/null) || die "could not read /etc/pacman.conf"
  if grep -qx multilib <<<"${repo_list}"; then
    report CURRENT "[multilib]: enabled"
  elif [[ ${PROFILE} == full ]]; then
    report DRIFT "[multilib]: disabled (required by the full profile)"
  else
    report CURRENT "[multilib]: not required by the core profile"
  fi
  if game_packages_key_trusted; then
    report CURRENT "game-packages signing key: trusted in pacman's keyring"
  else
    report DRIFT "game-packages signing key ${GAME_PACKAGES_KEY_FPR}: not locally signed in pacman's keyring"
  fi
  if pacman_conf_has_game_packages_include; then
    report CURRENT "/etc/pacman.conf: includes ${GAME_PACKAGES_CONF}"
  else
    report DRIFT "/etc/pacman.conf: missing '${GAME_PACKAGES_INCLUDE}'"
  fi
  if [[ ! -f ${GAME_PACKAGES_CONF} || -L ${GAME_PACKAGES_CONF} ]]; then
    report DRIFT "${GAME_PACKAGES_CONF}: missing"
  elif [[ ! -s ${GAME_PACKAGES_CONF} ]]; then
    report CURRENT "${GAME_PACKAGES_CONF}: empty (crossdock was unreachable at the last network change)"
  elif [[ $(cat -- "${GAME_PACKAGES_CONF}"; printf x) == "$("${FILES}/usr/local/libexec/game-packages-repo" --section; printf x)" ]]; then
    report CURRENT "${GAME_PACKAGES_CONF}: [game-packages] enabled (crossdock reachable)"
  else
    report DRIFT "${GAME_PACKAGES_CONF}: neither empty nor the expected [game-packages] section"
  fi

  pkg_installed antigravity-ide \
    && report DRIFT "legacy antigravity-ide: installed (will be removed)"
  if package_line=$(pacman -Q antigravity 2>/dev/null) \
       && [[ ${package_line%% *} == antigravity ]]; then
    version=${package_line#* }
    comparison=$(vercmp "${version}" 2.0.0) \
      || die "could not compare the installed Antigravity version"
    (( comparison >= 0 )) \
      || report DRIFT "legacy Antigravity ${version}: installed (2.0+ required)"
  fi
  pkg_installed vscodium-bin \
    && report DRIFT "vscodium-bin: installed (replaced by code)"
  for package in "${RETIRED_AI_PKGS[@]}"; do
    pkg_installed "${package}" \
      && report DRIFT "${package}: installed (replaced by a self-updating native install)"
  done
  if [[ -x ${ANTIGRAVITY_INSTALL_DIR}/Antigravity.AppImage ]]; then
    report CURRENT "Antigravity AppImage: ${ANTIGRAVITY_INSTALL_DIR}"
  else
    report DRIFT "Antigravity AppImage: not installed under ${ANTIGRAVITY_INSTALL_DIR}"
  fi
  for package in "${OPENCODE_PKGS[@]}"; do
    pkg_installed "${package}" \
      && report DRIFT "${package}: installed (OpenCode is replaced by Crush)"
  done
  while read -r _ entry; do
    report DRIFT "${entry}: native OpenCode install (replaced by Crush)"
  done < <(native_opencode_leftovers "${HOME}")
  while read -r entry; do
    report DRIFT "goose: ${entry} installed (goose is retired)"
  done < <(goose_leftovers "${HOME}")
  pkg_installed lutris && report DRIFT "lutris: installed (Lutris is retired)"
  for package in "${NODEJS_RETIRED_PKGS[@]}"; do
    pkg_installed "${package}" \
      && report DRIFT "${package}: installed (Node.js/npm is retired)"
  done
  if pacman -Q switchworks &>/dev/null; then
    report CURRENT "switchworks: $(pacman -Q switchworks)"
  else
    report DRIFT "switchworks: not installed (GitHub release package)"
  fi
  for package in agy claude codex; do
    if [[ -x ${HOME}/.local/bin/${package} ]]; then
      report CURRENT "native ${package}: ~/.local/bin/${package}"
    else
      report DRIFT "native ${package}: missing from ~/.local/bin"
    fi
  done
  pkg_installed jre-openjdk \
    && report DRIFT "jre-openjdk: installed (replaced by jdk-openjdk)"
  installed_rust_distro_pkgs
  (( ${#INSTALLED_RUST_DISTRO_PKGS[@]} )) \
    && report DRIFT "distro Rust: ${INSTALLED_RUST_DISTRO_PKGS[*]} installed (replaced by rustup)"
  pkg_installed mkinitcpio \
    && report DRIFT "mkinitcpio: installed (replaced by dracut)"

  # pacman -Sg reads only the existing sync databases; it never downloads.
  IS_GROUP=()
  group_output=$(pacman -Sg) || die "could not enumerate pacman groups"
  while read -r group _; do
    [[ -n ${group} ]] && IS_GROUP[${group}]=1
  done <<<"${group_output}"
  check_packages official "${PKGS_OFFICIAL[@]}"
  check_packages AUR "${PKGS_AUR[@]}"
  for entry in "${GAME_REPO_PKGS[@]}"; do
    if pkg_installed "${entry%%|*}"; then
      report CURRENT "game-packages package ${entry%%|*}"
    elif pkg_installed "${entry#*|}"; then
      report NOTE "${entry#*|}: AUR fallback for game-packages ${entry%%|*} (replaced on a run that reaches the LAN)"
    else
      report DRIFT "game-packages package ${entry%%|*}: not installed (nor its AUR fallback ${entry#*|})"
    fi
  done

  rustup_state
  if (( RUSTUP_TOOLCHAIN_PRESENT && RUSTUP_DEFAULT_SET && ! ${#RUSTUP_MISSING_COMPONENTS[@]} )); then
    report CURRENT "rustup stable + ${RUST_COMPONENTS[*]}"
  else
    (( RUSTUP_TOOLCHAIN_PRESENT )) || report DRIFT "rustup: stable toolchain not installed"
    (( RUSTUP_DEFAULT_SET )) || report DRIFT "rustup: no default toolchain"
    (( ! ${#RUSTUP_MISSING_COMPONENTS[@]} )) \
      || report DRIFT "rustup: missing components ${RUSTUP_MISSING_COMPONENTS[*]}"
  fi

  for entry in "${MANAGED_FILES[@]}"; do
    IFS='|' read -r owner src dst mode <<<"${entry}"
    check_managed_file "${owner}" "${FILES}/${src}" "${dst}" "${mode}"
  done
  if [[ -f ${HOME}/.config/monitors.xml ]]; then
    check_managed_file root "${HOME}/.config/monitors.xml" /etc/xdg/monitors.xml 0644
  fi
  for entry in "${RTL_USB_FW[@]}"; do
    name=${entry%%|*}
    if rtl_usb_fw_current "${name}" "${entry#*|}"; then
      report CURRENT "Realtek USB firmware $(rtl_usb_fw_distro "${name}" || printf '%s' "${RTL_USB_FW_DIR}/${name}")"
    else
      report DRIFT "Realtek USB firmware ${RTL_USB_FW_DIR}/${name}: missing, different, or superseded by the distro's copy"
    fi
  done
  status=$(default_browser_status)
  [[ -z ${status} ]] || report "${status%% *}" "${status#* }"
  if freon_sensors_current; then
    report CURRENT "${FREON_SENSORS_KEYFILE} (rendered)"
  else
    report DRIFT "${FREON_SENSORS_KEYFILE} (rendered)"
  fi
  if [[ ${PROFILE} == full ]]; then
    if games_folder_current; then
      report CURRENT "${GAMES_FOLDER_KEYFILE} (rendered)"
    else
      report DRIFT "${GAMES_FOLDER_KEYFILE} (rendered)"
    fi
  fi
  for package in "${RETIRED_GNOME_EXTENSION_PKGS[@]}"; do
    pkg_installed "${package}" \
      && report DRIFT "${package}: installed (replaced by Dash to Dock and Freon)"
  done
  check_system_state
  check_security_state

  for unit in "${SERVICES[@]}" rasdaemon.service cockpit.socket; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null; then
      report CURRENT "${unit}: enabled"
    else
      report DRIFT "${unit}: not enabled"
    fi
  done
  report NOTE "initramfs images are validated only on apply (inspection needs sudo)"

  printf '\nResult: %s current, %s drift\n' "${CHECK_CURRENT}" "${CHECK_DRIFT}"
  (( CHECK_DRIFT == 0 )) || return 2
}

# print_plan: the offline --dry-run plan. Reads only this script's lists and
# /proc/cpuinfo, so it also runs on non-Arch hosts.
print_plan() {
  local entry owner src dst mode microcode package count
  printf 'Profile: %s; mode: dry-run (offline, nothing is changed)\n' "${PROFILE}"
  if [[ ${PROFILE} == full ]]; then
    printf 'PLAN: enable [multilib] in /etc/pacman.conf if disabled (backup /etc/pacman.conf.pre-workstation)\n'
  else
    printf 'PLAN: [multilib] not required by core; left as configured\n'
  fi
  if [[ ${PROFILE} == full ]]; then
    printf 'PLAN: game-packages repository: trust key %s (pacman-key --add/--lsign-key), install %s and its NetworkManager dispatcher hook, append "%s" to /etc/pacman.conf; the section is present only while http://192.168.1.11:8080 answers\n' \
      "${GAME_PACKAGES_KEY_FPR}" "${GAME_PACKAGES_TOGGLE}" "${GAME_PACKAGES_INCLUDE}"
  else
    printf 'PLAN: game-packages repository not used by core; left as configured\n'
  fi
  printf 'PLAN: remove legacy antigravity-ide / Antigravity < 2.0, vscodium-bin, OpenCode (%s; native ~/.opencode/bin, its shell PATH lines, desktop AppImage/launcher), goose (~/.local/bin/goose, Flatpak %s; its config stays), the lutris package (~/Games and its settings stay) and Node.js/npm (with unused dependencies) if installed\n' \
    "${OPENCODE_PKGS[*]}" "${GOOSE_DESKTOP_FLATPAK}"
  if (( NO_UPGRADE )); then
    printf 'PLAN: --no-upgrade: skip pacman -Syu; refuse unless every repository sync DB exists\n'
  else
    printf 'PLAN: sudo pacman -Syu --noconfirm\n'
  fi
  printf 'PLAN: replace jre-openjdk with jdk-openjdk if installed\n'
  printf 'PLAN: replace distro Rust (%s) with rustup if installed\n' "${RUST_DISTRO_PKGS[*]}"
  microcode=$(microcode_package)
  count=${#PKGS_OFFICIAL[@]}
  if [[ -n ${microcode} ]]; then count=$((count + 1)); fi
  printf 'PLAN: install missing official packages (%s entries; groups expanded on the host):\n' \
    "${count}"
  for package in "${PKGS_OFFICIAL[@]}" ${microcode:+"${microcode}"}; do
    printf '  %s\n' "${package}"
  done
  printf 'PLAN: rustup stable toolchain + %s; default stable if unset%s\n' \
    "${RUST_COMPONENTS[*]}" "$( (( NO_UPGRADE )) && printf '; no update' )"
  printf 'PLAN: managed files (installed when content, mode or owner differs):\n'
  for entry in "${MANAGED_FILES[@]}"; do
    IFS='|' read -r owner src dst mode <<<"${entry}"
    printf '  files/%s -> %s (%s, %s)\n' "${src}" "${dst}" "${mode}" "${owner}"
  done
  printf '  ~/.config/monitors.xml -> /etc/xdg/monitors.xml (if present)\n'
  printf 'PLAN: en_US.UTF-8 in /etc/locale.gen + locale-gen; /usr/bin/vi -> vim\n'
  printf 'PLAN: Realtek USB Ethernet firmware -> %s: %s\n' "${RTL_USB_FW_DIR}" "${RTL_USB_FW[*]%%|*}"
  printf '      (SHA-256 checked; each removed once the distro ships its own .xz/.zst)\n'
  printf 'PLAN: dracut images regenerated/validated when boot packages or the Realtek USB firmware change; remove mkinitcpio; grub-mkconfig when needed\n'
  printf 'PLAN: enable services:\n'
  for package in "${SERVICES[@]}"; do
    printf '  %s\n' "${package}"
  done
  printf '  cockpit.socket (enable --now)\n'
  printf '  rasdaemon.service (AUR: enabled and started after the AUR phase)\n'
  printf 'PLAN: ClamAV: freshclam daemon + one-time DB bootstrap, clamav-daemon,\n'
  printf '      notify-only on-access for ~/Downloads, /run/media mount watcher (read-only scans)\n'
  printf 'PLAN: firewalld workstation default zone (ssh, plex-remote, dhcpv6-client, mdns; reject\n'
  printf '      otherwise) + workstation-lan source zone (%s):\n' "${LAN_SOURCES[*]}"
  printf '  %s\n' "${FIREWALL_LAN_SERVICES[*]}"
  printf 'PLAN: game firewalld service definitions (opened only where the zone or the games policy names them):\n'
  printf '  %s\n' "$(game_firewall_services | paste -sd ' ')"
  printf 'PLAN: auditd with curated high-signal rules (no per-execve logging);\n'
  printf '      the Arch kernel already enables CONFIG_AUDIT (no grub change)\n'
  printf 'PLAN: AIDE config-scoped baseline over /etc, /usr/local, /root\n'
  printf '      (database initialized after the AUR phase; daily check timer)\n'
  printf 'PLAN: Wazuh agent (AUR wazuh-agent)%s\n' \
    "$( if [[ -n ${WAZUH_MANAGER} ]]; then printf ': configured for %s and enabled after the AUR phase' "${WAZUH_MANAGER}"; else printf '; left disabled (pass --wazuh-manager)'; fi )"
  printf 'PLAN: GNOME defaults (dconf profile + local.d keyfiles above) + Freon sensors rendered\n'
  printf '      for this CPU/GPU -> %s, re-rendered at every boot by freon-sensors.service\n' "${FREON_SENSORS_KEYFILE}"
  printf '      (GPU swaps); remove %s\n' "${RETIRED_GNOME_EXTENSION_PKGS[*]}"
  printf 'PLAN: merge required extensions into a saved user enabled-extensions list;\n'
  printf '      reset a saved wallpaper equal to the distro default\n'
  if [[ ${PROFILE} == full ]]; then
    printf 'PLAN: GNOME app-grid Games folder (every launcher in the Game category) -> %s;\n' "${GAMES_FOLDER_KEYFILE}"
    printf '      dconf update; add it to a saved user folder list and drop retired game launchers from a saved dock\n'
  fi
  printf 'PLAN: dconf update when the GDM font or GNOME defaults change\n'
  printf 'PLAN: default browser google-chrome.desktop (/etc/xdg/gnome-mimeapps.list; your saved Firefox or unset default moves to it, another browser you picked stays)\n'
  printf 'PLAN: native self-updating AI tools (%s):\n' \
    "$( (( NO_UPGRADE )) && echo 'missing only' || echo 'latest verified release')"
  printf '  %s\n' 'Antigravity AppImage -> /opt/Antigravity (user-owned)' \
    'agy -> ~/.local/bin' 'claude -> ~/.local/bin (official installer)' \
    'codex -> ~/.local/bin (official installer)'
  printf 'PLAN: remove pacman/AUR builds replaced by the native installs: %s\n' \
    "${RETIRED_AI_PKGS[*]}"
  printf 'PLAN: bootstrap yay-bin from the AUR if needed (interactive PKGBUILD review)\n'
  if (( NO_UPGRADE )); then
    printf 'PLAN: --no-upgrade: skip yay -Sua --devel\n'
  else
    printf 'PLAN: yay -Sua --devel (interactive review)\n'
  fi
  printf 'PLAN: game-packages repository (LAN; AUR fallback off the LAN) (%s):\n' "${#GAME_REPO_PKGS[@]}"
  for package in "${GAME_REPO_PKGS[@]}"; do
    printf '  %s (AUR fallback %s)\n' "${package%%|*}" "${package#*|}"
  done
  printf 'PLAN: install missing AUR packages (%s):\n' "${#PKGS_AUR[@]}"
  for package in "${PKGS_AUR[@]}"; do
    printf '  %s\n' "${package}"
  done
  printf 'PLAN: Switchworks: latest jm2/switchworks release package (%s, SHA-256 verified, pacman -U)\n' "${SWITCHWORKS_ASSET}"
  printf 'PLAN: verify native Antigravity + CLI/Claude/Codex and the claude code codex crush zed cargo rustc commands\n'
}

#--- Preflight --------------------------------------------------------------
if [[ ${MODE} == dry-run ]]; then
  case ${PROFILE} in
    games|big-games) print_games_plan ;;
    games-repo) print_games_repo_plan ;;
    *) print_plan ;;
  esac
  exit 0
fi

[[ ${EUID} -ne 0 ]] || die "Run as your normal user, not root (AUR builds refuse to run as root; sudo is used where needed)."
[[ -f /etc/arch-release ]] || die "This script is for Arch Linux."
[[ $(uname -m) == x86_64 ]] || die "This package set targets Arch Linux x86_64."
[[ -d ${FILES} ]] || die "Payload directory not found: ${FILES}"
# Freon's sensor renderer, shared with freon-sensors.service.
# shellcheck source=files/usr/local/libexec/freon-sensors
source "${FILES}/usr/local/libexec/freon-sensors" || die "could not load ${FILES}/usr/local/libexec/freon-sensors"
command -v pacman-conf >/dev/null || die "pacman-conf is required."
command -v cmp >/dev/null || die "cmp (diffutils) is required."
pacman -Q pacman &>/dev/null || die "the local pacman database is not readable."
[[ -f /etc/pacman.conf ]] || die "/etc/pacman.conf is missing."
if [[ ${PROFILE} == games-repo ]]; then
  WORK_DIR=$(mktemp -d)
  cleanup() { rm -rf "${WORK_DIR}"; }
  trap cleanup EXIT
  if [[ ${MODE} == check ]]; then
    run_games_repo_check
    exit 0
  fi
  command -v sudo >/dev/null || die "sudo is required."
  run_games_repo_apply
  exit 0
fi
if [[ ${PROFILE} == games || ${PROFILE} == big-games ]]; then
  [[ -r ${SELECT_GAMES_AWK} ]] || die "Game selector not found: ${SELECT_GAMES_AWK}"
  command -v bsdtar >/dev/null || die "bsdtar (libarchive) is required."
  WORK_DIR=$(mktemp -d)
  cleanup() {
    [[ -z ${GAMES_SUDO_KEEPALIVE} ]] || kill "${GAMES_SUDO_KEEPALIVE}" 2>/dev/null || true
    rm -rf "${WORK_DIR}"
  }
  trap cleanup EXIT
  if [[ ${MODE} == check ]]; then
    run_games_check
    exit 0
  fi
  command -v sudo >/dev/null || die "sudo is required."
  run_games_apply
  exit 0
fi
[[ -d /boot/grub ]] || die "This setup targets an existing GRUB installation; /boot/grub is missing."

MICROCODE=$(microcode_package)
if [[ -n ${MICROCODE} ]]; then
  PKGS_OFFICIAL+=("${MICROCODE}")
else
  warn "CPU vendor not recognized; no microcode package will be selected"
fi

WORK_DIR=$(mktemp -d)
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

if [[ ${MODE} == check ]]; then
  run_check
  exit 0
fi

command -v sudo >/dev/null || die "sudo is required."
log "Profile: ${PROFILE}$( (( NO_UPGRADE )) && printf ' (--no-upgrade)' )"
log "Authenticating sudo"
sudo -v || die "sudo authentication failed"

log "Arch mirror"
apply_rcac_mirror

log "Retired workstation packages"
purge_legacy_antigravity_arch
purge_replaced_editor_arch
purge_opencode_arch
remove_goose_arch
purge_lutris_arch
purge_nodejs_arch

#--- 1. [multilib] ----------------------------------------------------------
# Only the full profile needs it; core leaves an already-enabled repository
# alone.
ensure_multilib "$( [[ ${PROFILE} == full ]] && echo 1 || echo 0 )"

#--- 1b. game-packages (LAN) ------------------------------------------------
# Games, engines and jm2 tools built from jm2/game-packages, served by
# crossdock on enthoo. Every profile uses it (GAME_REPO_PKGS); the full
# profile adds the games.
ensure_game_packages_repo

# Capture boot-package state so kernel, microcode, GRUB, NVIDIA, and initramfs
# changes can trigger the follow-ups they require.
boot_package_state() {
  local package line
  for package in linux linux-lts dracut grub intel-ucode amd-ucode \
                 nvidia-open nvidia-open-lts mkinitcpio; do
    if line=$(pacman -Q "${package}" 2>/dev/null); then
      printf '%s\n' "${line}"
    else
      printf '%s <absent>\n' "${package}"
    fi
  done
}
BOOT_STATE_BEFORE=$(boot_package_state)

#--- 2. Official packages ---------------------------------------------------
if (( NO_UPGRADE )); then
  sync_dbs_present \
    || die "--no-upgrade needs an existing sync database for every enabled repository (a newly enabled [multilib] has none); rerun without --no-upgrade"
  warn "--no-upgrade: skipping pacman -Syu. Installing against stale sync databases is a partial upgrade (unsupported on Arch) and can fail on rotated mirror files."
else
  log "Syncing databases and applying updates (pacman -Syu)"
  sudo pacman -Syu --noconfirm
fi

transition_openjdk_runtime_arch
transition_rust_to_rustup_arch

log "Official package set (${#PKGS_OFFICIAL[@]} entries)"
group_output=$(pacman -Sg) || die "could not enumerate pacman groups"
while read -r group _; do
  [[ -n ${group} ]] && IS_GROUP[${group}]=1
done <<<"${group_output}"
expand_groups "${PKGS_OFFICIAL[@]}"
find_missing_pkgs "${WANTED_PKGS[@]}"
if (( ${#MISSING_PKGS[@]} )); then
  note "installing ${#MISSING_PKGS[@]} missing: ${MISSING_PKGS[*]}"
  sudo pacman -S --needed --noconfirm "${MISSING_PKGS[@]}"
else
  note "all ${#WANTED_PKGS[@]} packages present"
fi

log "game-packages packages (${#GAME_REPO_PKGS[@]}; AUR fallback off the LAN)"
install_game_repo_pkgs

log "Rust (rustup stable toolchain)"
configure_rustup_toolchain

#--- 3. Dotfiles and system config ------------------------------------------
log "Dotfiles"
put_file "${FILES}/bashrc" "${HOME}/.bashrc"
put_file "${FILES}/vimrc"  "${HOME}/.vimrc"

log "System config"
GRUB_REBUILD=0
put_file -s "${FILES}/grub" /etc/default/grub
(( PUT_FILE_CHANGED )) && GRUB_REBUILD=1
put_file -s "${FILES}/etc/bash.bashrc" /etc/bash.bashrc
# /etc/pacman.conf is deliberately not managed (files/etc/pacman.conf is
# kept for reference); the manifest had this disabled as well:
#   put_file -s "${FILES}/etc/pacman.conf" /etc/pacman.conf
put_file -s "${FILES}/etc/locale.conf" /etc/locale.conf

LOCALE_REBUILD=0
if ! grep -Eq '^[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)' /etc/locale.gen; then
  cp -- /etc/locale.gen "${WORK_DIR}/locale.gen"
  sed -Ei 's/^[[:space:]]*#[[:space:]]*(en_US\.UTF-8[[:space:]]+UTF-8([[:space:]]|$))/\1/' \
    "${WORK_DIR}/locale.gen"
  if ! grep -Eq '^[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)' "${WORK_DIR}/locale.gen"; then
    printf '\nen_US.UTF-8 UTF-8\n' >>"${WORK_DIR}/locale.gen"
  fi
  put_file -s "${WORK_DIR}/locale.gen" /etc/locale.gen
  LOCALE_REBUILD=1
fi
if ! locale -a | grep -Fxi 'en_US.utf8' >/dev/null; then
  LOCALE_REBUILD=1
fi
if (( LOCALE_REBUILD )); then
  sudo locale-gen
  note "en_US.UTF-8 locale: generated"
else
  note "en_US.UTF-8 locale: present"
fi

put_file -s "${FILES}/etc/sysctl.d/99-inotify.conf" /etc/sysctl.d/99-inotify.conf
if (( PUT_FILE_CHANGED )); then
  sudo sysctl -q -p /etc/sysctl.d/99-inotify.conf
fi
put_file -s "${FILES}/etc/systemd/zram-generator.conf" /etc/systemd/zram-generator.conf
put_file -s "${FILES}/etc/cron.daily/pacman-update" /etc/cron.daily/pacman-update 0755
ensure_symlink -s /usr/bin/vim /usr/bin/vi

log "Realtek USB Ethernet firmware (RTL8157, RTL8159)"
apply_rtl_usb_firmware

#--- 4. dracut / mkinitcpio / GRUB ------------------------------------------
# Installing dracut alone does not trigger its ALPM hook for kernels that were
# already installed. Rebuild and validate every exact Arch image before the old
# generator is removed.
log "dracut initramfs validation"
command -v dracut >/dev/null || die "dracut was not installed"
command -v lsinitrd >/dev/null || die "lsinitrd was not installed"

BOOT_STATE_AFTER=$(boot_package_state)
DRACUT_REBUILD=0
[[ ${BOOT_STATE_BEFORE} == "${BOOT_STATE_AFTER}" ]] || DRACUT_REBUILD=1
pkg_installed mkinitcpio && DRACUT_REBUILD=1
# dracut includes the firmware of the modules it packs (r8152 among them).
(( RTL_USB_FW_CHANGED )) && DRACUT_REBUILD=1

kernel_count=0
for pkgbase_file in /usr/lib/modules/*/pkgbase; do
  [[ -f ${pkgbase_file} ]] || continue
  (( kernel_count += 1 ))
  kver=${pkgbase_file#/usr/lib/modules/}
  kver=${kver%/pkgbase}
  read -r pkgbase <"${pkgbase_file}"
  image=/boot/initramfs-${pkgbase}.img
  if ! sudo test -s "${image}" \
     || ! sudo lsinitrd "${image}" 2>/dev/null | grep -F "modules/${kver}/" >/dev/null; then
    DRACUT_REBUILD=1
  fi
done
(( kernel_count )) || die "no installed kernels with /usr/lib/modules/*/pkgbase were found"

if (( DRACUT_REBUILD )); then
  sudo dracut --force --regenerate-all
  GRUB_REBUILD=1
  note "regenerated all installed-kernel images"
else
  note "all installed-kernel images are current"
fi

for pkgbase_file in /usr/lib/modules/*/pkgbase; do
  [[ -f ${pkgbase_file} ]] || continue
  kver=${pkgbase_file#/usr/lib/modules/}
  kver=${kver%/pkgbase}
  read -r pkgbase <"${pkgbase_file}"
  image=/boot/initramfs-${pkgbase}.img
  sudo test -s "${image}" || die "dracut did not produce ${image}"
  sudo lsinitrd "${image}" 2>/dev/null | grep -F "modules/${kver}/" >/dev/null \
    || die "${image} does not contain modules for ${kver}"
done

log "mkinitcpio"
if pkg_installed mkinitcpio; then
  sudo pacman -Rsn --noconfirm mkinitcpio
  GRUB_REBUILD=1
  note "removed"
else
  note "not installed"
fi

if (( GRUB_REBUILD )) || [[ ! -s /boot/grub/grub.cfg ]]; then
  sudo grub-mkconfig -o /boot/grub/grub.cfg
  note "GRUB configuration regenerated"
else
  note "GRUB configuration: up to date"
fi

#--- 5. Services ------------------------------------------------------------
# Enabled only, not started: they come up on the next boot (starting gdm
# from inside a session would tear that session down)
log "Services"
for unit in "${SERVICES[@]}"; do
  enable_unit "${unit}"
done

log "Cockpit (https://localhost:9090)"
sudo systemctl enable --now cockpit.socket

#--- 6. GNOME desktop and GDM -----------------------------------------------
log "GNOME desktop defaults"
DCONF_CHANGED=0
purge_retired_gnome_extensions
put_file -s "${FILES}/etc/dconf/profile/user" /etc/dconf/profile/user
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
put_file -s "${FILES}/etc/dconf/db/local.d/00-workstation" /etc/dconf/db/local.d/00-workstation
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
put_file -s "${FILES}/etc/xdg/gnome-mimeapps.list" /etc/xdg/gnome-mimeapps.list
put_file -s "${FILES}/etc/dconf/db/local.d/10-shell-arch" /etc/dconf/db/local.d/10-shell
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
apply_freon_sensors
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
# The same renderer runs at every boot (freon-sensors.service, ordered before
# GDM), so a swapped GPU gets its sensor without rerunning this script.
put_file -s "${FILES}/usr/local/libexec/freon-sensors" /usr/local/libexec/freon-sensors 0755
put_file -s "${FILES}/etc/systemd/system/freon-sensors.service" /etc/systemd/system/freon-sensors.service
(( PUT_FILE_CHANGED )) && sudo systemctl daemon-reload
enable_unit freon-sensors.service
if [[ ${PROFILE} == full ]]; then
  apply_games_folder
  (( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
fi
put_file -s "${FILES}/usr/local/share/icons/gnome-adwaita/index.theme" /usr/local/share/icons/gnome-adwaita/index.theme

log "GDM"
# Give the login screen the user's monitor layout
if [[ -f ${HOME}/.config/monitors.xml ]]; then
  put_file -s "${HOME}/.config/monitors.xml" /etc/xdg/monitors.xml
else
  note "no ~/.config/monitors.xml - not publishing a monitor layout to GDM"
fi
# Font setting for the login screen; dconf update compiles the gdm database
put_file -s "${FILES}/etc/dconf/db/gdm.d/10-font-settings" /etc/dconf/db/gdm.d/10-font-settings
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
if (( DCONF_CHANGED )) || [[ ! -f /etc/dconf/db/gdm || ! -f /etc/dconf/db/local ]]; then
  sudo dconf update
  note "dconf databases updated"
fi
# After dconf update, so a reset wallpaper falls through to the new default.
# Dash to Dock and Freon arrive with the AUR phase (step 12); enabling them
# now is harmless, GNOME Shell loads them at the next login.
reconcile_user_gnome "${RETIRED_GNOME_EXTENSION_UUIDS}" \
  apps-menu@gnome-shell-extensions.gcampax.github.com \
  places-menu@gnome-shell-extensions.gcampax.github.com \
  appindicatorsupport@rgcjonas.gmail.com dash-to-dock@micxgx.gmail.com \
  freon@UshakovVasilii_Github.yahoo.com \
  system-monitor@gnome-shell-extensions.gcampax.github.com ding@rastersoft.com

#--- 7. Native self-updating AI tools ---------------------------------------
# --no-upgrade resolves vendor manifests only when an Antigravity piece is missing.
if (( ! NO_UPGRADE )) || [[ ! -x ${ANTIGRAVITY_INSTALL_DIR}/Antigravity.AppImage \
      || ! -x ${HOME}/.local/bin/agy ]]; then
  log "Resolving latest verified Antigravity releases"
  resolve_antigravity_desktop_release
  resolve_antigravity_cli_release
  note "resolved Antigravity ${ANTIGRAVITY_VERSION} and Antigravity CLI ${ANTIGRAVITY_CLI_VERSION}"
fi

log "Antigravity 2.0+ desktop (self-updating AppImage) + CLI"
command -v fusermount >/dev/null || die "fuse2 did not provide fusermount for the AppImage"
remove_retired_ai_pkgs_arch antigravity
if (( NO_UPGRADE )) && [[ -x ${ANTIGRAVITY_INSTALL_DIR}/Antigravity.AppImage ]]; then
  note "Antigravity: installed; kept at its current version (--no-upgrade)"
else
  install_antigravity_desktop
fi
if (( NO_UPGRADE )) && [[ -x ${HOME}/.local/bin/agy ]]; then
  note "agy: installed; kept at its current version (--no-upgrade)"
else
  install_antigravity_cli
fi

log "Codex CLI (official standalone release)"
if (( NO_UPGRADE )) && [[ -x ${HOME}/.local/bin/codex ]]; then
  note "codex: installed; kept at its current version (--no-upgrade)"
else
  install_codex_cli
fi

log "Claude Code (official native release)"
if (( NO_UPGRADE )) && [[ -x ${HOME}/.local/bin/claude ]]; then
  note "claude: installed; kept at its current version (--no-upgrade)"
else
  install_claude_cli
fi
remove_retired_ai_pkgs_arch antigravity-cli claude-code openai-codex

log "Switchworks (verified GitHub release package)"
if (( NO_UPGRADE )) && pacman -Q switchworks &>/dev/null; then
  note "switchworks: installed; kept at its current version (--no-upgrade)"
else
  install_switchworks_arch
fi

#--- 8. ClamAV ---------------------------------------------------------------
# Light footprint by design: realtime coverage for ~/Downloads (where browser
# downloads land) plus newly mounted removable media, not all of /home.
# Everything is notify-only; nothing is ever blocked or quarantined
# automatically (the packaged clamonacc unit's --move=/root/quarantine is
# reset by the drop-in below).
log "ClamAV (freshclam, clamav-daemon, Downloads on-access, media scan)"
CLAMD_CONF_CHANGED=0
CLAMONACC_CONF_CHANGED=0
SYSTEMD_RELOAD=0
render_clamd_config "${FILES}/etc/clamav/clamd.conf" "${HOME}/Downloads" \
  >"${WORK_DIR}/clamd.conf"
put_file -s "${WORK_DIR}/clamd.conf" /etc/clamav/clamd.conf
(( PUT_FILE_CHANGED )) && CLAMD_CONF_CHANGED=1
put_file -s "${FILES}/etc/systemd/system/clamav-clamonacc.service.d/50-arch-workstation.conf" /etc/systemd/system/clamav-clamonacc.service.d/50-arch-workstation.conf
(( PUT_FILE_CHANGED )) && CLAMONACC_CONF_CHANGED=1 SYSTEMD_RELOAD=1
MEDIA_SCAN_CHANGED=0
put_file -s "${FILES}/usr/local/libexec/clamav-media-scan" /usr/local/libexec/clamav-media-scan 0755
(( PUT_FILE_CHANGED )) && MEDIA_SCAN_CHANGED=1
put_file -s "${FILES}/etc/systemd/system/clamav-media-scan.service" /etc/systemd/system/clamav-media-scan.service
(( PUT_FILE_CHANGED )) && MEDIA_SCAN_CHANGED=1 SYSTEMD_RELOAD=1
# Earlier revisions triggered the scan from a clamav-media-scan.path unit,
# which only ever saw /run/media/<user> being created (the first drive per
# boot); the long-running watcher service replaces it.
if [[ -e /etc/systemd/system/clamav-media-scan.path ]]; then
  sudo systemctl disable --now clamav-media-scan.path 2>/dev/null || true
  sudo rm -f /etc/systemd/system/clamav-media-scan.path
  SYSTEMD_RELOAD=1
  note "clamav-media-scan.path: retired (replaced by the watcher service)"
fi
if (( SYSTEMD_RELOAD )); then
  sudo systemctl daemon-reload
fi
# The DB bootstrap must precede the clamav-daemon start: both the daemon and
# its socket unit carry ConditionPathExistsGlob on the database files and
# would refuse to start (leaving clamonacc looping on a missing socket).
bootstrap_clamav_db /var/lib/clamav
enable_unit clamav-freshclam.service
enable_unit clamav-daemon.service
enable_unit clamav-clamonacc.service
ensure_started_unit clamav-freshclam.service 0
# Restarting clamav-daemon propagates a stop to clamonacc (Requires=), so
# clamonacc is only restarted when its own drop-in changed; otherwise the
# start below converges it - no double restart.
ensure_started_unit clamav-daemon.service "${CLAMD_CONF_CHANGED}"
ensure_started_unit clamav-clamonacc.service "${CLAMONACC_CONF_CHANGED}"
enable_unit clamav-media-scan.service
ensure_started_unit clamav-media-scan.service "${MEDIA_SCAN_CHANGED}"

#--- 9. Firewall -------------------------------------------------------------
# See the zone files under files/etc/firewalld/ for the policy. libvirt and
# podman manage their own zones (libvirt/trusted on virbr0/podman*) and are
# deliberately left alone.
log "Firewall (firewalld: workstation default + workstation-lan source zone)"
if pacman -Q ufw &>/dev/null; then
  warn "ufw is installed; firewalld does not merge with other firewall front-ends. Remove ufw or keep exactly one enabled."
fi
FIREWALL_CHANGED=0
retire_invalid_games_policy
put_file -s "${FILES}/etc/firewalld/zones/workstation.xml" /etc/firewalld/zones/workstation.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
render_lan_zone "${FIREWALL_LAN_SERVICES[@]}" >"${WORK_DIR}/workstation-lan.xml"
put_file -s "${WORK_DIR}/workstation-lan.xml" /etc/firewalld/zones/workstation-lan.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
# The service definitions are installed unconditionally: a definition only
# names ports, the rendered workstation-lan zone decides which are actually
# opened for the selected profile.
put_file -s "${FILES}/etc/firewalld/services/navidrome.xml" /etc/firewalld/services/navidrome.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/owntone.xml" /etc/firewalld/services/owntone.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/plexmediaserver.xml" /etc/firewalld/services/plexmediaserver.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/steam-streaming.xml" /etc/firewalld/services/steam-streaming.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/transmission.xml" /etc/firewalld/services/transmission.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/iperf3.xml" /etc/firewalld/services/iperf3.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/lancache.xml" /etc/firewalld/services/lancache.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/plex-remote.xml" /etc/firewalld/services/plex-remote.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/hdhomerun-discovery.xml" /etc/firewalld/services/hdhomerun-discovery.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
put_file -s "${FILES}/etc/firewalld/services/jellyfin-discovery.xml" /etc/firewalld/services/jellyfin-discovery.xml
(( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
install_game_firewall_services
enable_unit firewalld.service
systemctl is-active --quiet firewalld.service || sudo systemctl start firewalld.service
systemctl is-active --quiet firewalld.service \
  || die "firewalld did not become active"
# A running firewalld only knows the zone and service files it loaded at
# startup: until it reloads, switching to the new workstation zone fails with
# INVALID_ZONE. The reload below still runs if moving interfaces changes more.
if (( FIREWALL_CHANGED )); then
  sudo firewall-cmd --reload || die "firewalld could not load the new zone/service files"
  FIREWALL_CHANGED=0
  note "firewalld reloaded (new zone/service definitions)"
fi
if [[ $(firewall-cmd --get-default-zone 2>/dev/null) == workstation ]]; then
  note "default zone: workstation"
else
  sudo firewall-cmd --set-default-zone workstation
  [[ $(firewall-cmd --get-default-zone 2>/dev/null) == workstation ]] \
    || die "could not make workstation the default firewalld zone"
  note "default zone: workstation (set now)"
fi
# Move every interface that landed in a stock general-purpose zone into
# workstation so the reject policy actually covers them. Virtualization and
# container interfaces stay put.
STOCK_ZONES='block dmz drop external home internal public trusted work'
while read -r zone interface; do
  [[ -n ${zone} && -n ${interface} ]] || continue
  if grep -qw "${zone}" <<<"${STOCK_ZONES}"; then
    # --permanent only, and deliberately so: NetworkManager-owned interfaces
    # take their zone from the NM connection profile instead (reconciled in
    # the nmcli step below), while interfaces NM does not own get an
    # <interface> entry persisted into the managed workstation.xml here --
    # acceptable drift that --check reports for that zone file.
    sudo firewall-cmd --permanent --zone=workstation --change-interface="${interface}"
    FIREWALL_CHANGED=1
    note "${interface}: moved from ${zone} to workstation"
  fi
done < <(firewall-cmd --get-active-zones 2>/dev/null | awk '
  /^[^ ]/ { zone = $1; next }
  /^  interfaces:/ { sub(/^  interfaces: */, ""); for (i = 1; i <= NF; i++) print zone, $i }
')
# NetworkManager pins a connection to its zone when one is set explicitly;
# clear pins to retired stock zones so re-activations follow the new default.
if command -v nmcli >/dev/null; then
  while read -r connection zone; do
    [[ -n ${connection} && -n ${zone} ]] || continue
    if grep -qw "${zone}" <<<"${STOCK_ZONES}"; then
      sudo nmcli connection modify "${connection}" connection.zone ""
      note "connection ${connection}: zone pin ${zone} cleared"
    fi
  done < <(nmcli -g NAME,connection.zone connection show 2>/dev/null \
    | awk -F: 'length($2) > 0 { print $1, $2 }')
fi
if (( FIREWALL_CHANGED )); then
  sudo firewall-cmd --reload
  note "firewalld reloaded"
fi
# Fail closed: verify the effective policy.
[[ $(firewall-cmd --get-default-zone 2>/dev/null) == workstation ]] \
  || die "the default firewalld zone is not workstation"
for lan_source in "${LAN_SOURCES[@]}"; do
  firewall-cmd --zone=workstation-lan --list-sources 2>/dev/null \
    | tr ' ' '\n' | grep -Fxq -- "${lan_source}" \
    || die "workstation-lan does not include ${lan_source}"
done
while read -r zone interface; do
  [[ -n ${zone} && -n ${interface} ]] || continue
  grep -qw "${zone}" <<<"${STOCK_ZONES}" \
    && die "${interface} is still in the stock zone ${zone}"
done < <(firewall-cmd --get-active-zones 2>/dev/null | awk '
  /^[^ ]/ { zone = $1; next }
  /^  interfaces:/ { sub(/^  interfaces: */, ""); for (i = 1; i <= NF; i++) print zone, $i }
')
note "workstation-lan services: ${FIREWALL_LAN_SERVICES[*]}"

#--- 10. auditd --------------------------------------------------------------
# Arch's official kernel builds CONFIG_AUDIT=y and CONFIG_AUDITSYSCALL=y, so
# auditd works without an audit=1 kernel parameter and /etc/default/grub is
# deliberately left alone.
log "auditd (curated high-signal rules)"
AUDIT_RULES_CHANGED=0
put_file -s "${FILES}/etc/audit/rules.d/50-workstation.rules" /etc/audit/rules.d/50-workstation.rules
(( PUT_FILE_CHANGED )) && AUDIT_RULES_CHANGED=1
enable_unit auditd.service
# Started now (not merely enabled): the rules only protect once loaded.
systemctl is-active --quiet auditd.service || sudo systemctl start auditd.service
systemctl is-active --quiet auditd.service || die "auditd did not become active"
disable_audit_task_never && AUDIT_RULES_CHANGED=1
if (( AUDIT_RULES_CHANGED )) || ! audit_rules_effective; then
  sudo augenrules --load || die "could not load the audit rules"
  audit_rules_effective \
    || die "the workstation audit rules are not fully in effect (check sudo augenrules --load output and sudo auditctl -l: rules missing or a task,never rule remains)"
  note "audit rules loaded"
else
  note "audit rules: loaded"
fi

#--- 11. AIDE (config; the database waits for the AUR-built binary) ---------
log "AIDE (configuration integrity baseline)"
put_file -s "${FILES}/etc/aide.conf" /etc/aide.conf
put_file -s "${FILES}/etc/systemd/system/aide-check.service" /etc/systemd/system/aide-check.service
AIDE_UNIT_CHANGED=${PUT_FILE_CHANGED}
put_file -s "${FILES}/etc/systemd/system/aide-check.timer" /etc/systemd/system/aide-check.timer
(( PUT_FILE_CHANGED )) && AIDE_UNIT_CHANGED=1
(( AIDE_UNIT_CHANGED )) && sudo systemctl daemon-reload
note "AIDE database initialization and timer: after the AUR phase below"

#--- 12. AUR -----------------------------------------------------------------
# AUR PKGBUILDs are third-party code. Keep this phase last so an AUR build
# cannot alter user-writable repository payloads before they are installed as
# root, drop the setup script's cached sudo credential, and leave yay's review
# prompts enabled. The AUR set includes the system tooling that upstream does
# not package (aide, rasdaemon, wazuh-agent); their privileged follow-ups run
# in step 13, after the interactive builds.
log "AUR packages (interactive review required)"
warn "AUR PKGBUILDs execute third-party code. Read yay's diffs before approving builds."
sudo -k

if command -v yay >/dev/null && yay --version >/dev/null 2>&1; then
  note "yay: present and runnable"
else
  git clone -q --depth 1 "${YAY_AUR_URL}" "${WORK_DIR}/yay-bin"
  [[ -t 0 ]] || die "yay bootstrap requires an interactive terminal to review its PKGBUILD"
  printf '\n--- yay-bin PKGBUILD (review before continuing) ---\n'
  sed -n '1,240p' "${WORK_DIR}/yay-bin/PKGBUILD"
  printf '%s' 'Build and install this yay-bin PKGBUILD? [y/N] '
  read -r answer
  [[ ${answer} == y || ${answer} == Y ]] || die "yay-bin bootstrap declined"
  ( cd "${WORK_DIR}/yay-bin" && makepkg -si )
  command -v yay >/dev/null && yay --version >/dev/null 2>&1 \
    || die "yay did not end up runnable after makepkg -si"
  note "installed yay-bin"
fi

# Yay records VCS source commits as it installs packages. Generate that database
# only when it is absent, which also covers packages migrated from another AUR
# helper without resetting known commit baselines on every setup run.
if [[ ! -f ${YAY_VCS_DB} ]]; then
  log "Initializing yay development-package database"
  yay -Y --gendb
fi

if (( NO_UPGRADE )); then
  note "--no-upgrade: installed AUR packages are not updated"
else
  log "Updating installed AUR packages (including VCS/devel packages)"
  yay -Sua --devel
fi

PKGS_AUR+=("${GAME_REPO_AUR_FALLBACK[@]}")
log "AUR package set (${#PKGS_AUR[@]} entries)"
find_missing_pkgs "${PKGS_AUR[@]}"
if (( ${#MISSING_PKGS[@]} )); then
  note "installing ${#MISSING_PKGS[@]} missing: ${MISSING_PKGS[*]}"
  yay -S --needed "${MISSING_PKGS[@]}"
else
  note "all ${#PKGS_AUR[@]} packages present"
fi

verify_native_ai_tools_arch
for command_name in carryout claude code codex crossdock crush zed; do
  PATH="${HOME}/.local/bin:${PATH}" command -v "${command_name}" >/dev/null \
    || die "expected workstation command is unavailable: ${command_name}"
done
for command_name in cargo rustc; do
  command -v "${command_name}" >/dev/null \
    || die "rustup did not provide ${command_name}"
done
! pkg_installed vscodium-bin || die "VSCodium is still installed"
pacman -Q aide &>/dev/null || die "the AUR phase did not install aide"
pacman -Q wazuh-agent &>/dev/null || die "the AUR phase did not install wazuh-agent"
pacman -Q rasdaemon &>/dev/null || die "the AUR phase did not install rasdaemon"

#--- 13. AIDE database, rasdaemon, Wazuh enablement (after the AUR phase) ---
# The AUR phase dropped the cached sudo credential on purpose, so
# re-authenticate here - but only when work actually remains, keeping
# converged reruns prompt-free.
log "AIDE database, rasdaemon and Wazuh agent (post-AUR)"
# /var/lib/aide is root-only, so the database cannot be tested before
# re-authenticating; the timer is only enabled after a successful init, so an
# enabled+active timer stands in for "database present".
aide_work=0
systemctl is-enabled --quiet aide-check.timer 2>/dev/null || aide_work=1
systemctl is-active --quiet aide-check.timer 2>/dev/null || aide_work=1
wazuh_work=0
if [[ -n ${WAZUH_MANAGER} ]]; then
  wazuh_work=1
else
  systemctl is-enabled --quiet wazuh-agent 2>/dev/null && wazuh_work=1
  systemctl is-active --quiet wazuh-agent 2>/dev/null && wazuh_work=1
fi
ras_work=0
systemctl is-enabled --quiet rasdaemon.service 2>/dev/null || ras_work=1
systemctl is-active --quiet rasdaemon.service 2>/dev/null || ras_work=1
if (( aide_work || wazuh_work || ras_work )); then
  sudo -v || die "sudo re-authentication failed for the post-AUR security steps"
fi
# rasdaemon (ECC/MCE/PCIe error logging) comes from the AUR, so it is enabled
# here, and started right away so hardware errors are recorded from this run on.
if (( ras_work )); then
  sudo systemctl enable rasdaemon.service || die "could not enable rasdaemon.service"
  if sudo systemctl start rasdaemon.service; then
    note "rasdaemon.service: enabled and running"
  else
    warn "rasdaemon.service did not start; it is enabled and comes up on the next boot"
  fi
else
  note "rasdaemon.service: running"
fi
if (( aide_work )) && ! sudo test -f /var/lib/aide/aide.db.gz; then
  # One-time baseline. Deliberately not re-run after updates: see the scope
  # rationale in files/etc/aide.conf (pacman -Qkk covers packaged files).
  sudo aide --init || die "could not initialize the AIDE database"
  sudo test -f /var/lib/aide/aide.db.new.gz \
    || die "aide --init did not produce /var/lib/aide/aide.db.new.gz"
  sudo mv /var/lib/aide/aide.db.new.gz /var/lib/aide/aide.db.gz \
    || die "could not activate the AIDE database"
  note "AIDE database initialized (configuration scope)"
else
  note "AIDE database: present"
fi
if (( aide_work )); then
  sudo systemctl enable --now aide-check.timer
  systemctl is-active --quiet aide-check.timer \
    || die "aide-check.timer did not become active"
fi
if [[ -n ${WAZUH_MANAGER} ]]; then
  configure_wazuh_agent
  wazuh_service_action
else
  wazuh_service_action
fi

reconcile_default_browser
log "Done. Kernel/initramfs/GRUB changes and newly enabled services take effect on the next boot."
