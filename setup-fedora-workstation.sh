#!/usr/bin/env bash
#
# Idempotent Fedora Workstation setup. Replaces the former comtrya manifest
# fedora_workstation.yaml (comtrya is unmaintained upstream). Targets Fedora
# 41+ (dnf5) on x86_64 and aarch64, including Fedora Asahi Remix.
#
# Run as your normal user - NOT root - from any directory: the config payloads
# are resolved relative to this script (files/). Privileged steps go through
# sudo (one password prompt; the timestamp is kept alive for the whole run).
#
# Profiles (--profile, default core):
#   core  every developer toolchain, -devel library, editor, agent, browser,
#         Cockpit (including machines/podman) and desktop setting
#   full  core plus games (Steam and its i686 libraries, the io.jor.*
#         Flatpaks) and media extras (Navidrome, OwnTone, Plex,
#         Rhythmbox, Brasero, the Transmission GUI/daemon/remote)
#   games on its own, not on top of core or full, and touching nothing else:
#         the LAN game-packages repo and every game it publishes for this
#         architecture (see lib/select-games.awk: GOG builds before Steam
#         before other sources, and the largest are left out when the set
#         would leave less than 20% of the /opt filesystem free), plus the
#         firewalld policy workstation-games opening every game's
#         hosting/discovery ports to the LAN once core/full has set up
#         firewalld
#   games-repo  on its own as well: only the games profile's repository
#         setup (the game-packages repo, its pinned key and metadata key),
#         so packages can be installed from it by hand; no games, no
#         firewall policy, nothing from core or full
# Modes: --dry-run prints the plan offline (no sudo, network, or writes);
# --check reports CURRENT/DRIFT read-only and exits 2 on drift;
# --no-upgrade installs only what is missing and keeps installed versions.
#
# Safe to re-run: every step checks state first, config files are rewritten
# only when their content, type, mode, or ownership differs (and relabelled for SELinux when
# they are), package/Flatpak steps apply available updates and install what is
# missing, and the follow-ups that only a real change needs (sysctl reload,
# dconf update) run only then. A converged system avoids repeating those
# mutations; vendor installers that manage their own release channel may still
# perform a lightweight update check.
#
# What it does, in order:
#   1. signed third-party repos: VS Code, the jmsqrd/tributary,
#      jmsqrd/balun, jmsqrd/transom, jmsqrd/switchworks, jmsqrd/crossdock and jmsqrd/carryout
#      coprs, RPM Fusion free+nonfree,
#      Chrome, Charm (Crush),
#      sing-box; on
#      x86_64 also Microsoft (PowerShell), plus (full) the RPM Fusion steam
#      repo, Plex Media Server and the LAN's game-packages repo (crossdock on
#      enthoo; its key is vendored in files/keys and pinned by fingerprint,
#      and skip_if_unavailable keeps dnf working off the LAN). The abandoned Antigravity 1.x RPM
#      repo/package, VSCodium and the Claude Code RPM repo/key are retired in
#      favor of native Antigravity 2.0+, VS Code and native Claude Code.
#   2. CA-bundle symlinks at the Debian-style paths some tools hard-code
#   3. the dnf package set, including native Chrome and Chromium on both
#      architectures (plus the x86_64-only PowerShell RPM and Intel VA driver);
#      full adds the games/media packages, the x86_64-only i686 libs, Steam
#      and Plex Media Server, then the latest Navidrome release RPM,
#      checksummed from its GitHub release metadata, and OwnTone built into an
#      RPM from its checksummed latest release tarball with
#      files/rpm/owntone.spec. Retired Lutris (its game installs and settings
#      in the home directory stay) and Node.js/npm (with unused dependencies)
#      are removed first
#   4. Antigravity desktop 2.0+, Antigravity CLI, Claude Code, Codex CLI,
#      and Zed using the latest native vendor artifacts/installers
#      (checksummed from live upstream release metadata where upstream
#      publishes digests). Antigravity, its CLI, Claude Code and Codex update
#      themselves in place; reruns keep a self-updated copy rather than
#      downgrading it, and the Claude Code RPM is removed. OpenCode (CLI and
#      desktop) and goose (CLI and Desktop) are purged; Crush comes from
#      Charm's repository
#   5. Rust via rustup only: a per-user stable toolchain with rustfmt, clippy
#      and rust-analyzer (distro rust/cargo packages are purged)
#   6. a checksum-pinned Ookla speedtest CLI into ~/.local/bin
#   7. flathub + the flatpak set (plus x86_64-only extras; full adds games)
#   8. dotfiles (~/.bashrc, ~/.vimrc) and system config
#      from files/: /etc/locale.conf, the inotify sysctl limit, the Arch-style
#      prompt as /etc/profile.d/01-arch-prompt.sh
#   9. the service set, graphical.target as default, the full profile's
#      OwnTone/Navidrome library (~/music) and OwnTone memory limit, Cockpit,
#      and automatic DNF updates with the controller's
#      apply-updates/reboot-when-needed policy
#  10. ClamAV: freshclam daemon + one-time DB bootstrap, clamd@scan with a
#      real LocalSocket, notify-only on-access scanning of the invoking
#      user's ~/Downloads, and a mount-table watcher that read-only-scans each
#      newly mounted USB/removable drive under /run/media (never whole-/home on-access: the
#      DDD watch cannot follow later mounts, and developer trees are noisy)
#  11. firewalld: a custom workstation default zone (SSH and Plex Remote
#      Access on 32400/tcp broadly reachable because WAN port forwarding is in
#      use; everything else rejected) plus a
#      source-bound workstation-lan zone for the LAN 192.168.0.0/23 (plus its
#      IPv6 ULA prefix and link-local) and the SD-WAN 192.168.2.0/23 with the profile's LAN services (full adds
#      Cro-Mag Rally's; the games profile opens every game's through its
#      own workstation-games policy)
#  12. auditd with curated high-signal rules (identity/auth files, sudoers,
#      sshd config, unit/cron/shell-rc persistence, module loads, time
#      changes, mounts, auditd itself; no per-execve logging)
#  13. AIDE, scoped to configuration trees (/etc, /usr/local, /root) because
#      rpm -Va already verifies package-owned files and a whole-tree baseline
#      would drown in nightly-update noise; database initialized once, daily
#      check via systemd timer
#  14. the Wazuh agent (client only) from Wazuh's signed repository: installed
#      always, but configured for a manager and enabled only when
#      --wazuh-manager/WAZUH_MANAGER is supplied; the agent version must not
#      exceed the future manager's, so the repository stays disabled by
#      default and upgrades never happen implicitly
#  15. GNOME desktop defaults as system dconf keyfiles (Cantarell UI fonts,
#      minimize/maximize/close, weekday clock, battery percentage, dark style,
#      the classic GNOME icon theme, Files' detailed dates and mixed
#      folder/file sorting, GNOME wallpaper over Fedora's, dock layout and favorites, the enabled
#      extensions, Freon's per-platform CPU/GPU panel sensors; full adds an app-grid Games folder), Desktop Icons
#      NG from extensions.gnome.org, merges the required extensions into an
#      existing user list (dropping Fedora's background-logo watermark), then
#      publishes ~/.config/monitors.xml to GDM and applies the GDM font setting

set -euo pipefail

#--- Config -----------------------------------------------------------------
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FILES=${SCRIPT_DIR}/files
ARCH=$(uname -m)
FEDORA_MIN_VERSION=41

COPRS=(jmsqrd/tributary jmsqrd/balun jmsqrd/transom jmsqrd/switchworks jmsqrd/crossdock jmsqrd/carryout)
# Completed with the release number after preflight; no rpm call at load time
# keeps --dry-run usable on non-Fedora hosts.
RPMFUSION_FREE_URL_BASE=https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-
RPMFUSION_NONFREE_URL_BASE=https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-
GOOGLE_KEY_URL=https://dl.google.com/linux/linux_signing_key.pub
MICROSOFT_KEY_URL=https://packages.microsoft.com/keys/microsoft.asc
MICROSOFT_KEY_FINGERPRINT=BC528686B50D79E339D3721CEB3E94ADBE1229CF
MICROSOFT_KEY_FILE=/etc/pki/rpm-gpg/MICROSOFT-RPM-GPG-KEY
PLEX_KEY_URL=https://downloads.plex.tv/plex-keys/PlexSign.v2.key
PLEX_KEY_FINGERPRINT=6EFFEB478A6559D75C7C4FE706C521790B9CFFDE
PLEX_KEY_FILE=/etc/pki/rpm-gpg/PLEX-RPM-GPG-KEY
# crossdock's signing key for the LAN game-packages repo, vendored in files/.
GAME_PACKAGES_KEY_FINGERPRINT=38C92DEA894BB3E48C50D6F0B48EFCBE62AAFAB2
GAME_PACKAGES_KEY_FILE=/etc/pki/rpm-gpg/RPM-GPG-KEY-game-packages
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
# dnf5's system cache, where game_records_fedora reads the repo metadata.
DNF_SYSTEM_CACHE=/var/cache/libdnf5
# Claude Code moved from Anthropic's RPM repo to its self-updating native
# install; the repo file this script used to install and its key are retired.
LEGACY_CLAUDE_REPO=/etc/yum.repos.d/claude-code.repo
LEGACY_CLAUDE_REPO_SHA256=8489cb2a1106315f3f5884a8b3170da6d59ea003635f7852d37e6a121cf71ac3
LEGACY_CLAUDE_KEY_FILE=/etc/pki/rpm-gpg/ANTHROPIC-CLAUDE-CODE-RPM-GPG-KEY
LEGACY_CLAUDE_KEY_FINGERPRINT=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
# Wazuh publishes no fingerprint in its documentation; this pin was verified by
# fetching the key served for their documented rpm --import URL and confirming
# it is the key that actually signs packages.wazuh.com RPMs (rpm -Kv reports
# signature key ID 96B3EE5F29111145, the tail of this fingerprint; UID
# "Wazuh.com (Wazuh Signing Key) <support@wazuh.com>", created 2016-08-01).
WAZUH_KEY_URL=https://packages.wazuh.com/key/GPG-KEY-WAZUH
WAZUH_KEY_FINGERPRINT=0DCFCA5547B19D2A6099506096B3EE5F29111145
WAZUH_KEY_FILE=/etc/pki/rpm-gpg/WAZUH-RPM-GPG-KEY
WAZUH_MANAGER=${WAZUH_MANAGER:-}
SINGBOX_REPO_URL=https://sing-box.app/sing-box.repo
SINGBOX_REPO_FILE=/etc/yum.repos.d/sing-box.repo
LEGACY_ANTIGRAVITY_REPO=/etc/yum.repos.d/antigravity.repo
LEGACY_ANTIGRAVITY_REPO_SHA256=f179474ce91bed5003bb3ea4958fe940900d1e84f868ffef3cfd2e7365d4b3d9
LEGACY_ANTIGRAVITY_REPO_DISABLED_SHA256=97aa428366213a248c2ee1d0fb276481c1a14ef37fd7dd8e99ae306697f7d384
LEGACY_ANTIGRAVITY_SETTINGS=${HOME}/.config/Antigravity/User/settings.json
LEGACY_ANTIGRAVITY_SETTINGS_SHA256=aadc2b67f9758ef209bb7bfdbecd8b4f1662d8f7d225da23c14eaa25ff09db81
LEGACY_VSCODIUM_REPO=/etc/yum.repos.d/vscodium.repo
LEGACY_VSCODIUM_REPO_SHA256=0796014003d89b1c1dcd5f38d8c54e54cead5862039d7a574c28f02d3e3ac079
ANTIGRAVITY_INSTALL_DIR=/opt/Antigravity
ANTIGRAVITY_COMMAND_LINK=/usr/local/bin/antigravity
ANTIGRAVITY_DESKTOP_FILE=/usr/share/applications/antigravity.desktop
ANTIGRAVITY_ICON_FILE=/usr/share/icons/hicolor/512x512/apps/antigravity.png
ANTIGRAVITY_VERSION=
ANTIGRAVITY_DESKTOP_URL=
ANTIGRAVITY_DESKTOP_SHA512=
ANTIGRAVITY_DESKTOP_SIZE=
ANTIGRAVITY_CLI_VERSION=
ANTIGRAVITY_CLI_URL=
ANTIGRAVITY_CLI_ARCHIVE_SHA512=
ANTIGRAVITY_CLI_MANIFEST_BASE=https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests
ANTIGRAVITY_DESKTOP_MANIFEST_BASE=https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/manifest
# goose (CLI and Desktop) is retired: what earlier runs installed is removed.
# Its config and sessions under ~/.config/goose and ~/.local/share/goose stay.
GOOSE_DESKTOP_RPM=Goose
GOOSE_DESKTOP_FLATPAK=io.github.block.Goose
GOOSE_DESKTOP_MARKER=${XDG_STATE_HOME:-${HOME}/.local/state}/lan-ipxe/goose-desktop.release
# Charm publishes no key fingerprint; the repo file pins the key URL over TLS.
CHARM_KEY_URL=https://repo.charm.sh/yum/gpg.key
CODEX_INSTALLER_URL=https://chatgpt.com/codex/install.sh
CLAUDE_INSTALLER_URL=https://claude.ai/install.sh
ZED_VERSION=
ZED_URL=
ZED_ARCHIVE_SHA256=
ZED_RELEASE_API=https://api.github.com/repos/zed-industries/zed/releases/latest
NAVIDROME_RELEASE_API=https://api.github.com/repos/navidrome/navidrome/releases/latest
OWNTONE_RELEASE_API=https://api.github.com/repos/owntone/owntone-server/releases/latest
OWNTONE_SPEC=${FILES}/rpm/owntone.spec
# The full profile points OwnTone and Navidrome at one library (see
# configure_media_servers); both run as their own users.
MEDIA_MUSIC_DIR=${HOME}/music
MEDIA_SERVICE_USERS=(owntone navidrome)
OWNTONE_CONF=/etc/owntone.conf
NAVIDROME_CONF=/etc/navidrome/navidrome.toml
SPEEDTEST_VERSION=1.2.0
SPEEDTEST_ARCHIVE_SHA256_X86_64=5690596c54ff9bed63fa3732f818a05dbc2db19ad36ed68f21ca5f64d5cfeeb7
SPEEDTEST_BINARY_SHA256_X86_64=31f1124c5ab8acdae6b9fe1741e704df420f9f2e7d429679fabe62075453c051
SPEEDTEST_ARCHIVE_SHA256_AARCH64=3953d231da3783e2bf8904b6dd72767c5c6e533e163d3742fd0437affa431bd3
SPEEDTEST_BINARY_SHA256_AARCH64=d99fa13293f658b53eaa79fe81f4b210db39fdfc1e9698f33da3f234a6008df7
CA_BUNDLE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

# Entries may be package names, provides (vim -> vim-enhanced), name.arch,
# or @groups
PKGS=(
  abattis-cantarell-fonts
  aide
  alsa-lib-devel
  alsa-sof-firmware
  android-tools
  arp-scan
  audit
  autoconf
  automake
  avahi-devel
  balun
  bash-completion
  bc
  bison
  bluez
  bluez-tools
  boost-devel
  bzip2
  carryout
  ccache
  chromium
  chrony
  clamav
  clamav-update
  clamd
  clang
  clang-devel
  cmake
  cockpit
  cockpit-files
  cockpit-machines
  cockpit-networkmanager
  cockpit-packagekit
  cockpit-podman
  cockpit-selinux
  cockpit-sosreport
  cockpit-storaged
  cockpit-system
  code
  colordiff
  copr-cli
  cronie
  crossdock
  crush
  cups
  cups-pk-helper
  curl
  dbus-devel
  dnf5-plugin-automatic
  @development-tools
  dos2unix
  dracut
  dtc
  efibootmgr
  elfutils-libelf-devel
  erofs-utils
  # Fedora's disabled Chrome/Steam repository definitions (see VENDOR_REPO_DIR).
  fedora-workstation-repositories
  ffmpeg
  ffmpeg-devel
  firewalld
  flatpak
  flex
  freerdp
  freerdp-devel
  fuse
  fuse-libs
  gcc
  gdb
  genisoimage
  gettext-devel
  gh
  git
  git-lfs
  glibc-langpack-en
  glslang
  gmp-devel
  @gnome-desktop
  gnome-extensions-app
  gnome-icon-theme
  gnome-shell-extension-appindicator
  gnome-shell-extension-apps-menu
  gnome-shell-extension-dash-to-dock
  gnome-shell-extension-freon
  gnome-shell-extension-places-menu
  gnome-shell-extension-system-monitor
  gnome-tweaks
  gnupg2
  htop
  icoutils
  iperf3
  json-c-devel
  kernel-headers
  gnutls-devel
  golang
  google-chrome-stable
  google-noto-cjk-fonts
  google-noto-emoji-color-fonts
  google-noto-sans-fonts
  google-noto-serif-fonts
  gparted
  gperf
  grub2
  gstreamer1-devel
  gstreamer1-plugin-libav
  gstreamer1-plugins-bad-freeworld
  gstreamer1-plugins-ugly
  gtk4-devel
  hfsutils
  ImageMagick
  jq
  less
  libadwaita-devel
  libasan
  libconfuse-devel
  libcurl-devel
  libdecor-devel
  libevent-devel
  libgcrypt-devel
  libicu
  libmpc-devel
  libplist-devel
  libsecret-devel
  libsodium-devel
  libstdc++-devel
  libtool
  libubsan
  libunistring-devel
  libva
  libva-utils
  libwebsockets-devel
  libwinpr-devel
  libXcursor-devel
  libXfixes-devel
  libXi-devel
  libxkbcommon-devel
  libxml2
  libxml2-devel
  libXrandr-devel
  libXScrnSaver-devel
  libxslt
  libXtst-devel
  lld
  lldb
  llvm
  lz4
  lzop
  maven
  meld
  mesa-libEGL-devel
  mesa-libGL-devel
  mesa-va-drivers-freeworld
  mesa-vulkan-drivers
  meson
  mingw64-gcc-c++
  mingw64-zlib-static
  mpfr-devel
  mpv
  mstflint
  nano
  ncurses-devel
  ndisc6
  net-snmp-utils
  NetworkManager
  nmap
  openal-soft-devel
  openssh-server
  openssl-devel
  openssl-libs
  pacman
  perf
  perl-ExtUtils-MakeMaker
  perl-FindBin
  perl-IPC-Cmd
  perl-Time-Piece
  pigz
  pipewire
  pipewire-alsa
  pipewire-devel
  pipewire-pulseaudio
  pngcrush
  protobuf-c-devel
  protobuf-compiler
  pulseaudio-libs-devel
  python3-devel
  python3-protobuf
  qdl
  rasdaemon
  rpm-build
  rpmdevtools
  rsync
  ruby
  rustup
  samba-client
  schedtool
  SDL-devel
  SDL3-devel
  seahorse
  sing-box
  sqlite
  sqlite-devel
  squashfs-tools
  sudo
  swig
  switchworks
  system-config-printer
  tar
  testssl
  texinfo
  tmux
  transmission-cli
  transom
  tree
  tributary
  udisks2-lvm2
  unar
  uv
  vim
  vlc
  vulkan-loader
  vulkan-tools
  vulkan-validation-layers
  wayland-protocols-devel
  wget
  which
  wireplumber
  wpa_supplicant
  xdotool
  xorg-x11-server-Xvfb
  zip
  zlib-ng-compat-devel
  zlib-ng-compat-static
  zram-generator
)

# Full profile only: games and media extras (transmission-cli stays in core)
PKGS_FULL=(
  brasero
  lgogdownloader
  rhythmbox
  transmission
  transmission-daemon
  transmission-gtk
  transmission-remote-gtk
)

# x86_64 only: packages that exist only for that architecture
PKGS_X86_64=(
  intel-media-driver
  libva-intel-media-driver
  powershell
  qemu-user-static-aarch64
)
# aarch64 only: the counterpart of qemu-user-static-aarch64 on x86_64
PKGS_AARCH64=(
  qemu-user-static-x86
)
# x86_64 + full: Steam, its 32-bit Steam/Wine libraries, and Plex
PKGS_FULL_X86_64=(
  glibc-devel.i686
  libstdc++-devel.i686
  libva.i686
  mesa-vulkan-drivers.i686
  plexmediaserver
  readline-devel.i686
  steam
  vulkan-loader.i686
  wine-common
  zlib-ng-compat-devel.i686
)

FLATPAKS=(
  net.nokyan.Resources
)
FLATPAKS_X86_64=(
  com.google.AndroidStudio
  org.getoutline.OutlineClient
  org.getoutline.OutlineManager
)
FLATPAKS_FULL=()
# Games the LAN's game-packages repository (crossdock on enthoo) publishes, as
# "RPM|Flatpak fallback". They install from the repository whenever crossdock
# answers, and the Flatpak is then removed; off the LAN the Flatpak installs
# instead. Cro-Mag Rally is jm2's LAN-multiplayer fork, which only the
# repository carries: it has no fallback (never upstream's Flatpak), and
# upstream's Flatpak is removed once the fork is installed.
GAME_REPO_PKGS_FULL=(
  "bugdom|io.jor.bugdom"
  "bugdom2|io.jor.bugdom2"
  "cro-mag-rally-net-bin|"
  "mightymike|io.jor.mightymike"
  "nanosaur|io.jor.nanosaur"
  "nanosaur2|io.jor.nanosaur2"
  "ottomatic|io.jor.ottomatic"
)
GAME_REPO_RETIRED_FLATPAKS=(io.jor.cromagrally)

SERVICES=(
  bluetooth.service
  chronyd.service
  crond.service
  gdm.service
  gnome-remote-desktop.service
  NetworkManager-dispatcher.service
  NetworkManager-wait-online.service
  NetworkManager.service
  rasdaemon.service
  sshd.service
)
SERVICES_FULL=(
  navidrome.service
  owntone.service
)
SERVICES_FULL_X86_64=(
  plexmediaserver.service
)

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m==> WARNING:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m==> ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<USAGE
Usage: ${0##*/} [--profile core|full|games|big-games|games-repo] [--check | --dry-run] [--no-upgrade]
       [--wazuh-manager HOST] [--keep-free PERCENT]
       ${0##*/} -h|--help

Idempotent Fedora Workstation setup: third-party repos, dnf + flatpak package
sets, rustup, native developer tools, dotfiles and system config from files/,
services, GDM settings. Run as your normal user (sudo is used for the
privileged steps); safe to re-run at any time.

  --profile core  developer toolchains, editors, agents, browsers (default)
  --profile full  core plus games and media extras
  --profile games on its own (not on top of core/full): the LAN
                  game-packages repo and every game it publishes for this
                  architecture (GOG before Steam before other sources),
                  leaving at least ${GAMES_RESERVE_PERCENT}% of the ${GAMES_TARGET} filesystem free;
                  only games under $(( GAMES_SPLIT_BYTES / 1024 / 1024 / 1024 )) GiB installed
  --profile big-games
                  the games profile for the games of $(( GAMES_SPLIT_BYTES / 1024 / 1024 / 1024 )) GiB installed or more
  --keep-free PERCENT
                  games and big-games: keep PERCENT (0-99) of the ${GAMES_TARGET}
                  filesystem free instead of ${GAMES_RESERVE_PERCENT}%. 0 or 1 lets the games
                  fill nearly all of it; dnf still refuses a game that does not
                  fit, and a smaller reserve means smaller transactions
  --profile games-repo
                  on its own: only the game-packages repo setup of the games
                  profile; installs no games and nothing from core/full
  --check         read-only state report; no sudo or network
  --dry-run       offline plan for the selected profile; no sudo, network,
                  or writes
  --no-upgrade    install only what is missing; skip system/Flatpak upgrades
                  and keep installed vendor tools at their current version
  --wazuh-manager HOST
                  write HOST into the Wazuh agent configuration and enable
                  plus start wazuh-agent (also via \$WAZUH_MANAGER). Without
                  it the agent is installed but left disabled: no manager
                  exists yet, and an agent newer than its manager cannot
                  connect.

Exit: 0 converged/dry-run, 1 error, 2 drift found by --check.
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
        *) usage >&2; die "Invalid profile: $2" ;;
      esac
      shift ;;
    --check|--dry-run)
      [[ ${MODE} == apply ]] || { usage >&2; die "Choose one of --check or --dry-run"; }
      MODE=${1#--} ;;
    --no-upgrade) NO_UPGRADE=1 ;;
    --wazuh-manager)
      (( $# >= 2 )) || { usage >&2; die "--wazuh-manager requires a host name or address"; }
      WAZUH_MANAGER=$2
      shift ;;
    --keep-free)
      (( $# >= 2 )) || { usage >&2; die "--keep-free requires a percentage from 0 to 99"; }
      [[ $2 =~ ^[0-9]{1,2}$ ]] || { usage >&2; die "--keep-free takes a whole percentage from 0 to 99: $2"; }
      GAMES_KEEP_FREE=$(( 10#$2 ))
      shift ;;
    *) usage >&2; die "Unknown option: $1" ;;
  esac
  shift
done
if [[ -n ${GAMES_KEEP_FREE} ]]; then
  [[ ${PROFILE} == games || ${PROFILE} == big-games ]] \
    || { usage >&2; die "--keep-free applies to the games and big-games profiles"; }
  GAMES_RESERVE_PERCENT=${GAMES_KEEP_FREE}
fi
if [[ ${ARCH} == x86_64 ]]; then IS_X86_64=1; else IS_X86_64=0; fi
if [[ -n ${WAZUH_MANAGER} && ! ${WAZUH_MANAGER} =~ ^[A-Za-z0-9._:-]+$ ]]; then
  die "--wazuh-manager must be a host name or address: ${WAZUH_MANAGER}"
fi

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
  printf '# Generated at apply time by setup-fedora-workstation.sh: watched\n'
  printf '# Downloads directories (realtime coverage is Downloads-only).\n'
  for path in "$@"; do
    printf 'OnAccessIncludePath %s\n' "${path}"
  done
}

# clamav_db_missing <db-dir>: true while the main or daily definition database
# is absent (each ships as .cvd or the freshclam-optimized .cld form).
clamav_db_missing() {
  local db_dir=$1
  [[ -f ${db_dir}/main.cvd || -f ${db_dir}/main.cld ]] || return 0
  [[ -f ${db_dir}/daily.cvd || -f ${db_dir}/daily.cld ]] || return 0
  return 1
}

# bootstrap_clamav_db <db-dir>: one-time `sudo freshclam`. The running
# freshclam daemon holds the update lock, so it is stopped first (and
# restarted afterwards by the caller's enable+start). Optional dir keeps the
# mocked test unprivileged.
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
  # freshclam runs as the clamupdate user; labels drift when the directory was
  # first created by root (as our put_file runs do).
  if command -v restorecon >/dev/null; then
    sudo restorecon -R "${db_dir}" \
      || die "could not restore SELinux labels under ${db_dir}"
  fi
  note "ClamAV definition database: bootstrapped"
}

# clamd runs as antivirus_t and may only traverse the filesystem when this
# boolean is on (off by default); clamonacc itself is unconfined (bin_t).
ensure_antivirus_selinux_boolean() {
  local state
  if ! command -v getsebool >/dev/null; then
    note "SELinux boolean antivirus_can_scan_system: unverified (getsebool absent)"
    return 0
  fi
  # getsebool also fails outright when SELinux is disabled (not just when
  # absent); treat both the same so such hosts are neither aborted by apply
  # nor reported as drifted by --check.
  state=$(getsebool antivirus_can_scan_system 2>/dev/null) || state=
  if [[ -z ${state} ]]; then
    note "SELinux boolean antivirus_can_scan_system: unverified (getsebool failed; SELinux disabled?)"
    return 0
  fi
  if [[ ${state} == *' --> on' ]]; then
    note "SELinux boolean antivirus_can_scan_system: on"
    return 0
  fi
  sudo setsebool -P antivirus_can_scan_system on \
    || die "could not enable the antivirus_can_scan_system SELinux boolean"
  state=$(getsebool antivirus_can_scan_system 2>/dev/null)
  [[ ${state} == *' --> on' ]] \
    || die "antivirus_can_scan_system is still off after setsebool"
  note "SELinux boolean antivirus_can_scan_system: on (set now)"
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
# they install (x86_64 only, like the client), sorted like
# game_firewall_services.
games_policy_services() {
  {
    game_firewall_services
    if (( IS_X86_64 )); then printf 'steam-streaming\n'; fi
  } | LC_ALL=C sort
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

#--- Helpers ----------------------------------------------------------------
# put_file [-s] <src> <dst> [mode]
# Installs <src> at <dst> (default mode 0644, parent dirs created) only when
# content, file type, mode, or ownership differs; -s installs root:root through
# sudo and restores the SELinux label. PUT_FILE_CHANGED is set to 1 when a
# write occurred. The helper always succeeds or exits fatally so a caller's
# conditional context cannot disable errexit and mask an install failure.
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
  if (( ${#as_root[@]} )) && command -v restorecon >/dev/null; then
    sudo restorecon "${dst}" || die "failed to restore the SELinux label on ${dst}"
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

# flatpak_install <app-id>...: system-wide from flathub, only what is missing
flatpak_install() {
  local id installed missing=()
  installed=$(flatpak list --system --app --columns=application 2>/dev/null) \
    || die "could not query the installed system Flatpaks"
  for id in "$@"; do
    grep -qx -- "${id}" <<<"${installed}" || missing+=("${id}")
  done
  if (( ${#missing[@]} )); then
    note "installing ${#missing[@]} missing: ${missing[*]}"
    sudo flatpak install -y --system --noninteractive flathub "${missing[@]}"
  else
    note "all $# flatpaks present"
  fi
}

# import_rpm_key <url> <uid-fragment> [fingerprint] [trusted-path]: when a
# fingerprint is published, always download and verify that exact key, install
# it at the root-owned path used by repository definitions, then idempotently
# offer it to RPM. Otherwise, use the UID fragment to avoid a redundant import.
import_rpm_key() {
  local url=$1 frag=$2 expected_fingerprint=${3:-} trusted_path=${4:-}
  local key_summaries key_file actual_fingerprint
  local gnupg_home=${WORK_DIR}/gnupg
  if [[ -n ${expected_fingerprint} ]]; then
    [[ -n ${trusted_path} ]] \
      || die "a trusted local path is required for fingerprint-pinned key ${frag}"
    key_file=${WORK_DIR}/$(basename "${url}")
    # --retry-all-errors: plain --retry skips TCP resets (curl 35/56), which
    # some IPv6 paths to CDN edges hit intermittently (packages.microsoft.com
    # and packages.wazuh.com on the SC26v6 IPv6-only network, Nov 2026).
    # Retrying any error is safe because the fingerprint is verified below.
    curl --proto '=https' --tlsv1.2 -fsSL --retry 5 --retry-all-errors \
      --retry-delay 2 --connect-timeout 30 --max-time 120 \
      "${url}" -o "${key_file}" \
      || die "could not download signing key: ${url}"
    install -d -m 0700 "${gnupg_home}"
    actual_fingerprint=$(GNUPGHOME="${gnupg_home}" \
      gpg --batch --show-keys --with-colons "${key_file}" 2>/dev/null \
      | awk -F: '$1 == "fpr" && !found { print toupper($10); found = 1 }') \
      || die "could not inspect signing key: ${url}"
    [[ ${actual_fingerprint} == "${expected_fingerprint}" ]] \
      || die "signing-key fingerprint mismatch for ${frag}"
    put_file -s "${key_file}" "${trusted_path}" 0644
    # rpmkeys --import is idempotent. Always offer RPM the verified key instead
    # of trusting an already-imported key merely because its UID looks right.
    sudo rpmkeys --import "${trusted_path}"
    note "key ${frag}: verified and import ensured"
    return 0
  fi
  key_summaries=$(rpm -q gpg-pubkey --qf '%{SUMMARY}\n' 2>/dev/null) \
    || die "could not query imported RPM signing keys"
  if grep -F -- "${frag}" <<<"${key_summaries}" >/dev/null; then
    note "key ${frag}: imported"
    return 0
  fi
  sudo rpmkeys --import "${url}"
  note "key ${frag}: imported now"
}

# dnf_repo_enabled <repo-id>: true only when DNF currently exposes the exact
# repository as enabled. A stale file existing under /etc/yum.repos.d is not
# treated as sufficient state.
dnf_repo_enabled() {
  local repo_output
  repo_output=$(dnf -q repolist --enabled 2>/dev/null) || return 1
  awk -v repo="$1" 'NR > 1 && $1 == repo { found = 1 } END { exit !found }' \
    <<<"${repo_output}"
}

# Chrome and RPM Fusion's Steam repository come from Fedora's
# fedora-workstation-repositories, which ships them disabled under
# /usr/share/dnf5/repos.d; drop-ins in /etc/dnf/repos.override.d enable them.
# dnf5 reads /etc/yum.repos.d and that directory side by side, so a copy of
# the same repository ID in /etc/yum.repos.d is a second definition, which it
# rejects ("Id is present more than once") instead of treating as an override.
VENDOR_REPOS_PKG=fedora-workstation-repositories
VENDOR_REPO_DIR=/usr/share/dnf5/repos.d
VENDOR_REPO_DUPLICATES=(/etc/yum.repos.d/google-chrome.repo
  /etc/yum.repos.d/rpmfusion-nonfree-steam.repo)

# vendor_repo_defined <repo-id> [dir]: a repository file Fedora ships defines
# <repo-id>. The optional directory is a test seam.
vendor_repo_defined() {
  local file
  for file in "${2:-${VENDOR_REPO_DIR}}"/*.repo; do
    grep -qxF -- "[$1]" "${file}" 2>/dev/null && return 0
  done
  return 1
}

# vendor_repo_duplicate <file> [dir]: <file> exists and every repository it
# defines is one Fedora already ships, so dnf5 sees each of them twice.
vendor_repo_duplicate() {
  local id found=0
  [[ -f $1 ]] || return 1
  while read -r id; do
    vendor_repo_defined "${id}" "${2:-}" || return 1
    found=1
  done < <(sed -n 's/^\[\(.*\)\][[:space:]]*$/\1/p' "$1")
  (( found ))
}

# retire_vendor_repo_duplicates: remove the /etc/yum.repos.d copies earlier
# runs installed (and Google's cron job keeps rewriting while the file exists)
# once Fedora's own definitions are present. A file that also defines a
# repository Fedora does not ship is left alone with a warning.
retire_vendor_repo_duplicates() {
  local file
  for file in "${VENDOR_REPO_DUPLICATES[@]}"; do
    [[ -e ${file} ]] || continue
    if vendor_repo_duplicate "${file}"; then
      sudo rm -f -- "${file}"
      note "${file}: removed (duplicates ${VENDOR_REPO_DIR}/${file##*/})"
    else
      warn "${file}: defines a repository Fedora does not ship; left in place"
    fi
  done
}

# Retire only the exact repository file previously deployed by this project.
# A customized administrator-owned definition is disabled and preserved.
# The optional path is a test seam exercised from the migration test script.
# shellcheck disable=SC2120
remove_legacy_antigravity_repo() {
  local path=${1:-${LEGACY_ANTIGRAVITY_REPO}} sha=
  if [[ -f ${path} && ! -L ${path} ]]; then
    sha=$(sha256sum -- "${path}") || die "could not hash ${path}"
    sha=${sha%% *}
  fi
  case ${sha} in
    "${LEGACY_ANTIGRAVITY_REPO_SHA256}"|"${LEGACY_ANTIGRAVITY_REPO_DISABLED_SHA256}")
      sudo rm -f -- "${path}" || die "could not remove ${path}"
      note "legacy Antigravity RPM repository: removed"
      ;;
    *)
      if dnf_repo_enabled antigravity-rpm; then
        sudo dnf config-manager setopt antigravity-rpm.enabled=0
        dnf_repo_enabled antigravity-rpm \
          && die "could not disable the legacy Antigravity RPM repository"
      fi
      if [[ -e ${path} || -L ${path} ]]; then
        warn "Preserving customized ${path}; its legacy repository is disabled."
      else
        note "legacy Antigravity RPM repository: absent"
      fi
      ;;
  esac
}

is_supported_antigravity_desktop_version() {
  local version=$1
  [[ ${version} =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] \
    || return 1
  printf '%s\n%s\n' 2.0.0 "${version}" | LC_ALL=C sort -V -C
}

remove_legacy_antigravity_rpm() {
  local package_version epoch version extra
  if ! rpm -q --quiet antigravity; then
    note "legacy Antigravity 1.x RPM: absent"
    return 0
  fi

  # The abandoned repository shipped epoch-zero 1.x packages. Fail closed for
  # every other EVR: a current or future native RPM may legitimately reuse the
  # package name, and removing an unrecognized installation would be unsafe.
  package_version=$(rpm -q --qf '%{EPOCHNUM}\t%{VERSION}\n' antigravity 2>/dev/null) \
    || {
      warn "Preserving the installed Antigravity RPM because its epoch/version could not be determined."
      return 0
    }
  if [[ ${package_version} == *$'\n'* ]]; then
    warn "Preserving multiple installed Antigravity RPMs; automatic legacy removal requires exactly one package."
    return 0
  fi
  IFS=$'\t' read -r epoch version extra <<<"${package_version}"
  if [[ -z ${extra} && ${epoch} == 0 \
        && ${version} =~ ^1\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    sudo dnf -y remove antigravity \
      || die "could not remove the legacy Antigravity 1.x RPM"
    rpm -q --quiet antigravity \
      && die "legacy Antigravity RPM is still installed"
    note "legacy Antigravity ${version} RPM: removed"
  elif [[ -z ${extra} && ${epoch} == 0 ]] \
       && is_supported_antigravity_desktop_version "${version}"; then
    note "Antigravity ${version} RPM: preserved (native 2.0.0-or-newer package)"
  else
    warn "Preserving installed Antigravity RPM with unrecognized epoch/version '${epoch:-?}:${version:-?}'; only epoch-zero stable 1.x packages are retired automatically."
  fi
}

# Optional path is used by migration tests for safe temporary fixtures.
# shellcheck disable=SC2120
remove_legacy_antigravity_settings() {
  local path=${1:-${LEGACY_ANTIGRAVITY_SETTINGS}} sha=
  if [[ ! -e ${path} && ! -L ${path} ]]; then
    note "legacy Antigravity IDE settings: absent"
    return 0
  fi
  if [[ -f ${path} && ! -L ${path} ]]; then
    sha=$(sha256sum -- "${path}") || die "could not hash ${path}"
    sha=${sha%% *}
  fi
  if [[ ${sha} == "${LEGACY_ANTIGRAVITY_SETTINGS_SHA256}" ]]; then
    rm -f -- "${path}" || die "could not remove ${path}"
    note "legacy Antigravity IDE settings: removed"
  else
    warn "Preserving customized legacy Antigravity settings at ${path}."
  fi
}

# Optional path is used by migration tests for safe temporary fixtures.
# shellcheck disable=SC2120
remove_replaced_vscodium_fedora() {
  local path=${1:-${LEGACY_VSCODIUM_REPO}} sha=
  if rpm -q --quiet codium; then
    sudo dnf -y remove codium || die "could not remove VSCodium"
    rpm -q --quiet codium && die "VSCodium is still installed"
    note "VSCodium: removed (replaced by Microsoft VS Code)"
  else
    note "VSCodium: absent"
  fi
  if [[ -f ${path} && ! -L ${path} ]]; then
    sha=$(sha256sum -- "${path}") || die "could not hash ${path}"
    sha=${sha%% *}
  fi
  if [[ ${sha} == "${LEGACY_VSCODIUM_REPO_SHA256}" ]]; then
    sudo rm -f -- "${path}" || die "could not remove ${path}"
    note "VSCodium repository: removed"
  else
    if dnf_repo_enabled gitlab.com_paulcarroty_vscodium_repo; then
      sudo dnf config-manager setopt gitlab.com_paulcarroty_vscodium_repo.enabled=0
      dnf_repo_enabled gitlab.com_paulcarroty_vscodium_repo \
        && die "could not disable the VSCodium repository"
    fi
    if [[ -e ${path} || -L ${path} ]]; then
      warn "Preserving customized ${path}; its VSCodium repository is disabled."
    else
      note "VSCodium repository: absent"
    fi
  fi
}

# The Claude Code repo file is removed only while it matches the copy this
# script installed; its signing key goes once no repo file references it.
# The optional paths are test seams exercised from the migration test script.
# shellcheck disable=SC2120
remove_legacy_claude_repo() {
  local path=${1:-${LEGACY_CLAUDE_REPO}} key=${2:-${LEGACY_CLAUDE_KEY_FILE}} sha=
  if [[ -f ${path} && ! -L ${path} ]]; then
    sha=$(sha256sum -- "${path}") || die "could not hash ${path}"
    sha=${sha%% *}
  fi
  if [[ ${sha} == "${LEGACY_CLAUDE_REPO_SHA256}" ]]; then
    sudo rm -f -- "${path}" || die "could not remove ${path}"
    note "Claude Code RPM repository: removed"
  else
    if dnf_repo_enabled claude-code; then
      sudo dnf config-manager setopt claude-code.enabled=0
      dnf_repo_enabled claude-code \
        && die "could not disable the Claude Code RPM repository"
    fi
    if [[ -e ${path} || -L ${path} ]]; then
      warn "Preserving customized ${path}; its Claude Code repository is disabled."
    else
      note "Claude Code RPM repository: absent"
    fi
  fi
  if grep -rlsF -- "${key}" /etc/yum.repos.d >/dev/null; then
    warn "Preserving ${key}: a repository file still references it."
    return 0
  fi
  if [[ -e ${key} ]]; then
    sudo rm -f -- "${key}" || die "could not remove ${key}"
  fi
  if rpmkeys --list 2>/dev/null \
      | awk -v fpr="${LEGACY_CLAUDE_KEY_FINGERPRINT,,}" 'tolower($1) == fpr { found = 1 } END { exit !found }'; then
    sudo rpmkeys --delete "${LEGACY_CLAUDE_KEY_FINGERPRINT}" \
      || die "could not remove the retired Claude Code RPM signing key"
    note "Claude Code RPM signing key: removed"
  fi
}

# Runs after the native install so a failed download never leaves the
# workstation without a claude command.
remove_legacy_claude_rpm() {
  if ! rpm -q --quiet claude-code; then
    note "Claude Code RPM: absent"
    return 0
  fi
  sudo dnf -y remove claude-code || die "could not remove the Claude Code RPM"
  rpm -q --quiet claude-code && die "the Claude Code RPM is still installed"
  note "Claude Code RPM: removed (replaced by the self-updating native install)"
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

resolve_native_tool_releases() {
  resolve_antigravity_desktop_release
  resolve_antigravity_cli_release

  resolve_github_release_asset zed-industries/zed "${ZED_RELEASE_API}" \
    "zed-linux-${ZED_ARCH}.tar.gz"
  ZED_VERSION=${RESOLVED_VERSION}
  ZED_URL=${RESOLVED_URL}
  ZED_ARCHIVE_SHA256=${RESOLVED_SHA256}

  note "resolved Antigravity ${ANTIGRAVITY_VERSION}, Antigravity CLI ${ANTIGRAVITY_CLI_VERSION}, and Zed ${ZED_VERSION}"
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-fedora-workstation.sh' "${marker}"; then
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
      && grep -Fxq 'managed-by=lan-ipxe/setup-fedora-workstation.sh' "${marker}" \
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
    'managed-by=lan-ipxe/setup-fedora-workstation.sh' \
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-fedora-workstation.sh' "${marker}" \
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-fedora-workstation.sh' "${marker}" \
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
    'managed-by=lan-ipxe/setup-fedora-workstation.sh' \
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

# OpenCode is retired in favor of Crush. Removes the CLI this script
# installed (and its release marker), every native install (see
# remove_native_opencode), and any OpenCode CLI/desktop RPM; OpenCode's own
# config and session data are left in place. The optional home is a test seam.
# shellcheck disable=SC2120
remove_legacy_opencode_fedora() {
  local home=${1:-${HOME}} path packages=() removed=()
  for path in "${home}/.local/bin/opencode" "${home}/.local/bin/opencode.lan-ipxe-release"; do
    if [[ -e ${path} || -L ${path} ]]; then
      rm -rf -- "${path}" || die "could not remove ${path}"
      removed+=("${path}")
    fi
  done
  remove_native_opencode "${home}"
  removed+=("${NATIVE_OPENCODE_REMOVED[@]}")
  mapfile -t packages < <(rpm -qa --qf '%{NAME}\n' 2>/dev/null \
    | grep -Ei '^opencode(-desktop)?$' || true)
  if (( ${#packages[@]} )); then
    sudo dnf -y remove "${packages[@]}" \
      || die "could not remove OpenCode package(s): ${packages[*]}"
    removed+=("${packages[@]}")
  fi
  if (( ${#removed[@]} )); then
    note "OpenCode: removed ${removed[*]} (replaced by Crush)"
  else
    note "OpenCode: absent"
  fi
}

# goose is retired: removes the CLI its official installer put in
# ~/.local/bin, the Desktop RPM (x86_64) or Flatpak bundle (aarch64) and the
# bundle's release marker. Its config and sessions stay. The optional home is
# a test seam.
# shellcheck disable=SC2120
remove_goose_fedora() {
  local home=${1:-${HOME}} path removed=()
  for path in "${home}/.local/bin/goose" "${home}/.local/bin/goose.old"; do
    if [[ -e ${path} || -L ${path} ]]; then
      rm -f -- "${path}" || die "could not remove ${path}"
      removed+=("${path}")
    fi
  done
  if rpm -q --quiet -- "${GOOSE_DESKTOP_RPM}" 2>/dev/null; then
    sudo dnf -y remove "${GOOSE_DESKTOP_RPM}" \
      || die "could not remove the goose Desktop RPM"
    removed+=("${GOOSE_DESKTOP_RPM} RPM")
  fi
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

# Lutris is retired on every workstation (full used to install it). Only the
# package goes: ~/Games, ~/.config/lutris and ~/.local/share/lutris hold the
# user's game installs and settings, and stay.
remove_lutris_fedora() {
  if ! rpm -q --quiet lutris 2>/dev/null; then
    note "Lutris: absent"
    return 0
  fi
  sudo dnf -y remove lutris || die "could not remove Lutris"
  ! rpm -q --quiet lutris 2>/dev/null || die "Lutris is still installed"
  note "Lutris: removed (retired; ~/Games and its settings stay)"
}

# Node.js and npm are retired on every workstation (Fedora packages them as
# nodejs / npm or versioned nodejsNN / nodejsNN-npm). Removed with unused
# dependencies so pulled-in libraries (nodejs*-libs, nodejs*-full-i18n, etc.)
# go too.
installed_nodejs_fedora() {
  rpm -qa --qf '%{NAME}\n' 2>/dev/null \
    | grep -Ex 'npm|nodejs([0-9]+)?(-npm)?' \
    | sort -u
}
remove_nodejs_fedora() {
  local packages=()
  mapfile -t packages < <(installed_nodejs_fedora)
  if (( ! ${#packages[@]} )); then
    note "Node.js/npm: absent"
    return 0
  fi
  sudo dnf -y --setopt=clean_requirements_on_remove=True remove "${packages[@]}" \
    || die "could not remove Node.js/npm package(s): ${packages[*]}"
  mapfile -t packages < <(installed_nodejs_fedora)
  (( ! ${#packages[@]} )) \
    || die "Node.js/npm package(s) still installed: ${packages[*]}"
  note "Node.js/npm: removed (retired, with unused dependencies)"
}

# goose_leftovers [home]: what remove_goose_fedora would remove, one per line.
goose_leftovers() {
  local home=${1:-${HOME}} path
  for path in "${home}/.local/bin/goose" "${home}/.local/bin/goose.old"; do
    [[ ! -e ${path} && ! -L ${path} ]] || printf '%s\n' "${path}"
  done
  ! rpm -q --quiet -- "${GOOSE_DESKTOP_RPM}" 2>/dev/null || printf '%s RPM\n' "${GOOSE_DESKTOP_RPM}"
  ! flatpak info --system "${GOOSE_DESKTOP_FLATPAK}" >/dev/null 2>&1 \
    || printf '%s Flatpak\n' "${GOOSE_DESKTOP_FLATPAK}"
  [[ ! -e ${GOOSE_DESKTOP_MARKER} ]] || printf '%s\n' "${GOOSE_DESKTOP_MARKER}"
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

# Microsoft's RHEL repo carries x86_64 PowerShell. ARM uses the official
# binary archive, with each verified release kept in its own directory.
install_powershell_arm64() {
  resolve_github_release_asset PowerShell/PowerShell \
    https://api.github.com/repos/PowerShell/PowerShell/releases/latest \
    'powershell-{version}-linux-arm64.tar.gz'
  local archive=${WORK_DIR}/powershell.tar.gz
  local install_dir=${HOME}/.local/share/powershell/${RESOLVED_VERSION}-arm64
  local command_link=${HOME}/.local/bin/pwsh
  local version=
  [[ ! -e ${command_link} || -L ${command_link} ]] \
    || die "refusing to replace unmanaged path: ${command_link}"
  if [[ -x ${install_dir}/pwsh ]]; then
    version=$("${install_dir}/pwsh" -NoLogo -NoProfile -Command \
      '$PSVersionTable.PSVersion.ToString()') \
      || die "the installed ARM64 PowerShell is not runnable"
  fi
  if [[ ${version} != "${RESOLVED_VERSION}" ]]; then
    [[ ! -e ${install_dir} && ! -L ${install_dir} ]] \
      || die "unexpected PowerShell installation at ${install_dir}"
    curl --proto '=https' --tlsv1.2 -fL --retry 3 \
      -o "${archive}" "${RESOLVED_URL}" \
      || die "could not download ARM64 PowerShell"
    printf '%s  %s\n' "${RESOLVED_SHA256}" "${archive}" | sha256sum -c - \
      || die "PowerShell archive checksum mismatch"
    mkdir -p "${WORK_DIR}/powershell"
    tar -xzf "${archive}" -C "${WORK_DIR}/powershell"
    chmod 0755 "${WORK_DIR}/powershell/pwsh"
    version=$("${WORK_DIR}/powershell/pwsh" -NoLogo -NoProfile -Command \
      '$PSVersionTable.PSVersion.ToString()') \
      || die "the downloaded ARM64 PowerShell is not runnable"
    [[ ${version} == "${RESOLVED_VERSION}" ]] \
      || die "PowerShell reported unexpected version ${version}"
    mkdir -p "$(dirname "${install_dir}")"
    mv -- "${WORK_DIR}/powershell" "${install_dir}"
  fi
  mkdir -p "${HOME}/.local/bin"
  ensure_symlink "${install_dir}/pwsh" "${command_link}"
  note "PowerShell ${RESOLVED_VERSION}: native ARM64 release installed"
}

installed_rpm_version() {
  if rpm -q --quiet "$1"; then
    rpm -q --qf '%{VERSION}' "$1"
  fi
}

# rpm_version_at_least <installed> <release>: true when the installed dotted
# numeric version is that release or newer, so converged hosts skip the work.
rpm_version_at_least() {
  [[ $1 =~ ^[0-9]+(\.[0-9]+)*$ ]] \
    && [[ $(printf '%s\n' "$2" "$1" | sort -V | tail -1) == "$1" ]]
}

# rpm_built_for_this_release <package>: true when the installed package's
# release carries this system's dist tag (.fc45 on Fedora 45). A package built
# locally for an older Fedora keeps its version across a system upgrade, but
# its library dependencies do not, so it has to be rebuilt.
rpm_built_for_this_release() {
  local release dist
  release=$(rpm -q --qf '%{RELEASE}' "$1" 2>/dev/null) || return 1
  dist=$(rpm -E '%{?dist}')
  [[ -n ${dist} && ${release} == *"${dist}" ]]
}

# Navidrome publishes no repository. Install its official release RPM only
# after checking the digest GitHub publishes for that exact asset; DNF then
# upgrades in place and the package scriptlet restarts a running service.
install_navidrome() {
  local rpm_file installed_version
  resolve_github_release_asset navidrome/navidrome "${NAVIDROME_RELEASE_API}" \
    "navidrome_{version}_linux_${NAVIDROME_ARCH}.rpm"
  installed_version=$(installed_rpm_version navidrome)
  if rpm_version_at_least "${installed_version}" "${RESOLVED_VERSION}"; then
    note "Navidrome ${installed_version}: installed (latest release ${RESOLVED_VERSION})"
    return 0
  fi
  rpm_file=${WORK_DIR}/navidrome_${RESOLVED_VERSION}_linux_${NAVIDROME_ARCH}.rpm
  curl --proto '=https' --tlsv1.2 -fL --retry 3 \
    -o "${rpm_file}" "${RESOLVED_URL}" \
    || die "could not download Navidrome ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${rpm_file}" | sha256sum -c - \
    || die "Navidrome RPM checksum mismatch"
  sudo dnf -y install "${rpm_file}"
  installed_version=$(installed_rpm_version navidrome)
  [[ ${installed_version} == "${RESOLVED_VERSION}" ]] \
    || die "Navidrome ${RESOLVED_VERSION} did not install (found '${installed_version:-none}')"
  note "Navidrome ${RESOLVED_VERSION}: installed from verified release RPM"
}

# OwnTone has no Fedora package or repository. Build the latest upstream
# release tarball, checked against its GitHub digest, into an RPM with the
# repository's spec, then let DNF upgrade in place. The build runs unprivileged
# in WORK_DIR; only build dependencies and the finished RPM go through sudo.
install_owntone() {
  local topdir=${WORK_DIR}/rpmbuild installed_version spec tarball
  local build_log=${WORK_DIR}/owntone-build.log built_rpms=()
  resolve_github_release_asset owntone/owntone-server "${OWNTONE_RELEASE_API}" \
    'owntone-{version}.tar.xz' '^([0-9]+\.[0-9]+(\.[0-9]+)?)$'
  installed_version=$(installed_rpm_version owntone)
  if rpm_version_at_least "${installed_version}" "${RESOLVED_VERSION}"; then
    if rpm_built_for_this_release owntone; then
      note "OwnTone ${installed_version}: installed (latest release ${RESOLVED_VERSION})"
      return 0
    fi
    # Rebuilding the latest release would downgrade a newer local build.
    if [[ ${installed_version} != "${RESOLVED_VERSION}" ]]; then
      warn "OwnTone ${installed_version} was built for an older Fedora release and is newer than ${RESOLVED_VERSION}; rebuild it by hand"
      return 0
    fi
    note "OwnTone ${installed_version}: built for an older Fedora release; rebuilding"
  fi
  spec=${topdir}/SPECS/owntone.spec
  tarball=${topdir}/SOURCES/owntone-${RESOLVED_VERSION}.tar.xz
  install -d "${topdir}/SOURCES" "${topdir}/SPECS"
  curl --proto '=https' --tlsv1.2 -fL --retry 3 \
    -o "${tarball}" "${RESOLVED_URL}" \
    || die "could not download OwnTone ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${tarball}" | sha256sum -c - \
    || die "OwnTone source checksum mismatch"
  install -m 0644 -- "${OWNTONE_SPEC}" "${spec}"
  sudo dnf -y builddep --define "owntone_version ${RESOLVED_VERSION}" "${spec}"
  note "building OwnTone ${RESOLVED_VERSION} from source"
  if ! rpmbuild -bb \
      --define "_topdir ${topdir}" \
      --define "owntone_version ${RESOLVED_VERSION}" \
      --define 'debug_package %{nil}' \
      "${spec}" >"${build_log}" 2>&1; then
    tail -n 60 -- "${build_log}" >&2
    die "OwnTone ${RESOLVED_VERSION} failed to build (build log tail above)"
  fi
  mapfile -t built_rpms < <(find "${topdir}/RPMS/${ARCH}" -maxdepth 1 -type f \
    -name "owntone-${RESOLVED_VERSION}-*.${ARCH}.rpm")
  (( ${#built_rpms[@]} == 1 )) \
    || die "OwnTone build did not produce exactly one ${ARCH} package"
  sudo dnf -y install "${built_rpms[0]}"
  installed_version=$(installed_rpm_version owntone)
  [[ ${installed_version} == "${RESOLVED_VERSION}" ]] \
    || die "OwnTone ${RESOLVED_VERSION} did not install (found '${installed_version:-none}')"
  note "OwnTone ${RESOLVED_VERSION}: built and installed from verified release"
}

#--- Media server configuration (full profile) ------------------------------
# OwnTone's and Navidrome's config files are their packages'
# %config(noreplace) files. Only the managed keys are rewritten, in place:
# upstream comments and every other setting stay, and an upgrade keeps the
# edited file. Apply installs these exact renderings; --check compares
# against them.

# render_owntone_config <conf> <music-dir>: print <conf> with the library
# block's name set to "%h" (the bare hostname rather than "My Music on %h")
# and its indexed directories set to <music-dir> alone. An active setting is
# replaced where it stands (a list continued over several lines included); a
# missing or commented-out one is added at the end of the block. Fails when
# <conf> has no library block or <music-dir> cannot be quoted for libconfuse.
render_owntone_config() {
  local conf=$1 music_dir=$2
  [[ ${music_dir} == /* && ${music_dir} != *[\"\\]* ]] || return 1
  OWNTONE_MUSIC_DIR=${music_dir} awk '
    BEGIN {
      name = "\tname = \"%h\""
      dirs = "\tdirectories = { \"" ENVIRON["OWNTONE_MUSIC_DIR"] "\" }"
    }
    !in_lib && /^library[ \t]*\{/ { in_lib = 1; found = 1; print; next }
    in_lib && skip { if (index($0, "}")) skip = 0; next }
    in_lib && /^\}/ {
      if (!have_name) print name
      if (!have_dirs) print dirs
      in_lib = 0
      print
      next
    }
    in_lib && /^[ \t]*name[ \t]*=/ { print name; have_name = 1; next }
    in_lib && /^[ \t]*directories[ \t]*=/ {
      print dirs
      have_dirs = 1
      if (!index($0, "}")) skip = 1
      next
    }
    { print }
    END { exit !found }
  ' "${conf}"
}

# render_navidrome_config <conf> <music-dir>: print <conf> with its top-level
# MusicFolder set to <music-dir>. Navidrome reads keys case-insensitively, so
# any spelling is replaced; a missing key is added before the first table
# (or at the end), and keys inside tables are left alone.
render_navidrome_config() {
  local conf=$1 music_dir=$2
  [[ ${music_dir} == /* && ${music_dir} != *[\"\\]* ]] || return 1
  NAVIDROME_MUSIC_DIR=${music_dir} awk '
    BEGIN { line = "MusicFolder = \"" ENVIRON["NAVIDROME_MUSIC_DIR"] "\"" }
    /^[ \t]*\[/ {
      if (!done) print line
      done = 1
      in_table = 1
      print
      next
    }
    !in_table && tolower($0) ~ /^[ \t]*musicfolder[ \t]*=/ {
      if (!done) print line
      done = 1
      next
    }
    { print }
    END { if (!done) print line }
  ' "${conf}"
}

# rewrite_config_file <rendered> <dst>: give an existing package-owned file
# the rendered content through sudo. cp onto an existing file rewrites it in
# place, so the owner, mode and SELinux label the package set are kept
# (Navidrome's config belongs to navidrome:navidrome). REWRITE_CHANGED is 1
# when the content changed.
REWRITE_CHANGED=0
rewrite_config_file() {
  local rendered=$1 dst=$2
  REWRITE_CHANGED=0
  [[ -f ${dst} ]] || die "${dst} is missing; reinstall the package that owns it"
  if cmp -s -- "${rendered}" "${dst}"; then
    note "${dst}: up to date"
    return 0
  fi
  sudo cp -- "${rendered}" "${dst}" || die "failed to update ${dst}"
  REWRITE_CHANGED=1
  note "${dst}: updated"
}

# ensure_media_music_dir: a missing MEDIA_MUSIC_DIR becomes a link to the XDG
# music directory (created when absent). An existing directory or link is the
# user's and is left alone; one that does not resolve to a directory (a share
# that is not mounted yet, say) only warns.
ensure_media_music_dir() {
  local target
  if [[ -d ${MEDIA_MUSIC_DIR} ]]; then
    note "${MEDIA_MUSIC_DIR}: present"
    return 0
  fi
  if [[ -e ${MEDIA_MUSIC_DIR} || -L ${MEDIA_MUSIC_DIR} ]]; then
    warn "${MEDIA_MUSIC_DIR} is not a directory (or a link to one); OwnTone and Navidrome will find no music there"
    return 0
  fi
  target=$(xdg-user-dir MUSIC 2>/dev/null) || target=
  # xdg-user-dir prints HOME itself for a directory that is not configured.
  [[ -n ${target} && ${target%/} != "${HOME}" ]] || target=${HOME}/Music
  if [[ ! -d ${target} ]]; then
    install -d -m 0755 -- "${target}" || die "could not create ${target}"
  fi
  ln -s -- "${target}" "${MEDIA_MUSIC_DIR}" || die "could not link ${MEDIA_MUSIC_DIR} to ${target}"
  note "${MEDIA_MUSIC_DIR} -> ${target}: linked"
}

# ensure_media_access: Fedora creates home directories 0700, which the media
# servers' own users cannot pass through. Grant each installed one search
# (x, not read) permission on HOME by ACL only when it lacks it, so it can
# reach MEDIA_MUSIC_DIR without listing HOME, then confirm it can read the
# library itself.
ensure_media_access() {
  local user
  for user in "${MEDIA_SERVICE_USERS[@]}"; do
    getent passwd "${user}" >/dev/null || continue
    if sudo -u "${user}" test -x "${HOME}"; then
      note "${HOME}: ${user} can pass through"
    else
      sudo setfacl -m "u:${user}:x" -- "${HOME}" \
        || die "could not grant ${user} search permission on ${HOME}"
      note "${HOME}: search permission granted to ${user} (ACL)"
    fi
    if sudo -u "${user}" test -r "${MEDIA_MUSIC_DIR}/" \
        && sudo -u "${user}" test -x "${MEDIA_MUSIC_DIR}/"; then
      note "${MEDIA_MUSIC_DIR}: readable by ${user}"
    else
      warn "${user} cannot read ${MEDIA_MUSIC_DIR} ($(readlink -f -- "${MEDIA_MUSIC_DIR}")); check that directory's permissions"
    fi
  done
}

# configure_media_servers: the full profile's OwnTone and Navidrome setup.
# Both index MEDIA_MUSIC_DIR; OwnTone also gets its library name and a memory
# limit sized for a desktop. A server is restarted only when it is running
# and its configuration changed; a stopped one picks the change up at boot.
configure_media_servers() {
  local owntone_changed=0 navidrome_changed=0
  ensure_media_music_dir
  ensure_media_access
  put_file -s "${FILES}/etc/systemd/system/owntone.service.d/50-fedora-workstation.conf" /etc/systemd/system/owntone.service.d/50-fedora-workstation.conf
  if (( PUT_FILE_CHANGED )); then
    sudo systemctl daemon-reload
    owntone_changed=1
  fi
  render_owntone_config "${OWNTONE_CONF}" "${MEDIA_MUSIC_DIR}" >"${WORK_DIR}/owntone.conf" \
    || die "could not render ${OWNTONE_CONF} (no library block, or an unquotable ${MEDIA_MUSIC_DIR})"
  rewrite_config_file "${WORK_DIR}/owntone.conf" "${OWNTONE_CONF}"
  (( ! REWRITE_CHANGED )) || owntone_changed=1
  render_navidrome_config "${NAVIDROME_CONF}" "${MEDIA_MUSIC_DIR}" >"${WORK_DIR}/navidrome.toml" \
    || die "could not render ${NAVIDROME_CONF} (unquotable ${MEDIA_MUSIC_DIR}?)"
  rewrite_config_file "${WORK_DIR}/navidrome.toml" "${NAVIDROME_CONF}"
  (( ! REWRITE_CHANGED )) || navidrome_changed=1
  if (( owntone_changed )); then
    sudo systemctl try-restart owntone.service || die "could not restart owntone.service"
  fi
  if (( navidrome_changed )); then
    sudo systemctl try-restart navidrome.service || die "could not restart navidrome.service"
  fi
}

# check_media_state: read-only mirror of configure_media_servers. The memory
# drop-in is a managed file and is compared with the others.
check_media_state() {
  local conf user
  if [[ ! -f ${OWNTONE_CONF} ]]; then
    check_report DRIFT "file ${OWNTONE_CONF}: missing (OwnTone not installed)"
  elif cmp -s <(render_owntone_config "${OWNTONE_CONF}" "${MEDIA_MUSIC_DIR}") "${OWNTONE_CONF}"; then
    check_report CURRENT "file ${OWNTONE_CONF} (library name and ${MEDIA_MUSIC_DIR})"
  else
    check_report DRIFT "file ${OWNTONE_CONF} (library name and ${MEDIA_MUSIC_DIR})"
  fi
  conf=${NAVIDROME_CONF}
  if [[ ! -f ${conf} ]]; then
    check_report DRIFT "file ${conf}: missing (Navidrome not installed)"
  elif cmp -s <(render_navidrome_config "${conf}" "${MEDIA_MUSIC_DIR}") "${conf}"; then
    check_report CURRENT "file ${conf} (MusicFolder ${MEDIA_MUSIC_DIR})"
  else
    check_report DRIFT "file ${conf} (MusicFolder ${MEDIA_MUSIC_DIR})"
  fi
  if [[ -d ${MEDIA_MUSIC_DIR} ]]; then
    check_report CURRENT "media library ${MEDIA_MUSIC_DIR}"
  else
    check_report DRIFT "media library ${MEDIA_MUSIC_DIR}: missing or not a directory"
  fi
  # Testing as the service users needs sudo; ask it non-interactively.
  if ! sudo -n true 2>/dev/null; then
    check_report NOTE "media library access: unverified (needs sudo; run sudo -v first)"
    return 0
  fi
  for user in "${MEDIA_SERVICE_USERS[@]}"; do
    getent passwd "${user}" >/dev/null || continue
    if sudo -n -u "${user}" test -r "${MEDIA_MUSIC_DIR}/" \
        && sudo -n -u "${user}" test -x "${MEDIA_MUSIC_DIR}/"; then
      check_report CURRENT "media library readable by ${user}"
    else
      check_report DRIFT "media library ${MEDIA_MUSIC_DIR}: not readable by ${user}"
    fi
  done
}

reconcile_zed_entrypoints() {
  local install_dir=$1 command_link=$2 desktop_dest=$3
  local desktop_source=${WORK_DIR}/dev.zed.Zed.desktop
  [[ ! -e ${command_link} || -L ${command_link} ]] \
    || die "refusing to replace unmanaged path: ${command_link}"
  ensure_symlink "${install_dir}/bin/zed" "${command_link}"
  cp -- "${install_dir}/share/applications/dev.zed.Zed.desktop" "${desktop_source}"
  sed -i \
    -e "s|Icon=zed|Icon=${install_dir}/share/icons/hicolor/512x512/apps/zed.png|g" \
    -e "s|Exec=zed|Exec=${install_dir}/bin/zed|g" \
    "${desktop_source}"
  grep -Fq "Exec=${install_dir}/bin/zed" "${desktop_source}" \
    || die "could not set the managed Zed launcher executable"
  grep -Fq "Icon=${install_dir}/share/icons/hicolor/512x512/apps/zed.png" \
    "${desktop_source}" || die "could not set the managed Zed launcher icon"
  put_file "${desktop_source}" "${desktop_dest}" 0644
}

# Optional install root keeps artifact/convergence tests isolated.
# shellcheck disable=SC2120
install_zed() {
  local install_dir=${1:-${HOME}/.local/zed.app}
  local marker=${install_dir}/.lan-ipxe-release
  local archive=${WORK_DIR}/zed-linux-${ZED_ARCH}.tar.gz
  local extract_dir=${WORK_DIR}/zed-desktop
  local source_dir=${extract_dir}/zed.app
  local marker_source=${WORK_DIR}/zed-release-marker
  local command_link=${HOME}/.local/bin/zed
  local desktop_dest=${HOME}/.local/share/applications/dev.zed.Zed.desktop
  local stage=${install_dir}.lan-ipxe-stage.$$
  local backup=${install_dir}.lan-ipxe-backup.$$
  local archive_sha='' version='' reported_version=''

  [[ ! -e ${command_link} || -L ${command_link} ]] \
    || die "refusing to replace unmanaged path: ${command_link}"
  if [[ -x ${install_dir}/bin/zed \
        && -f ${install_dir}/share/applications/dev.zed.Zed.desktop \
        && -f ${install_dir}/share/icons/hicolor/512x512/apps/zed.png \
        && -f ${marker} ]] \
     && grep -Fxq 'managed-by=lan-ipxe/setup-fedora-workstation.sh' "${marker}" \
     && grep -Fxq "version=${ZED_VERSION}" "${marker}" \
     && grep -Fxq "archive-sha256=${ZED_ARCHIVE_SHA256}" "${marker}"; then
    version=$("${install_dir}/bin/zed" --version 2>/dev/null) \
      || die "the installed Zed command is not runnable"
    [[ ${version} =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] \
      || die "the managed Zed bundle reported no recognizable version: ${version}"
    reported_version=${BASH_REMATCH[1]}
    [[ ${reported_version} == "${ZED_VERSION}" ]] \
      || die "the managed Zed bundle reported unexpected version ${version}"
    reconcile_zed_entrypoints "${install_dir}" "${command_link}" "${desktop_dest}"
    note "Zed ${ZED_VERSION}: present and runnable"
    return 0
  fi

  curl --proto '=https' --tlsv1.2 -fL --retry 3 \
    -o "${archive}" "${ZED_URL}" \
    || die "could not download Zed ${ZED_VERSION}"
  archive_sha=$(sha256sum -- "${archive}") || die "could not hash ${archive}"
  archive_sha=${archive_sha%% *}
  [[ ${archive_sha} == "${ZED_ARCHIVE_SHA256}" ]] \
    || die "Zed archive checksum mismatch for ${ARCH}"
  mkdir -p "${extract_dir}"
  tar -xzf "${archive}" -C "${extract_dir}" \
    || die "could not extract the Zed archive"
  [[ -x ${source_dir}/bin/zed && -x ${source_dir}/libexec/zed-editor \
     && -f ${source_dir}/share/applications/dev.zed.Zed.desktop \
     && -f ${source_dir}/share/icons/hicolor/512x512/apps/zed.png ]] \
    || die "Zed archive has an unexpected layout"
  version=$("${source_dir}/bin/zed" --version 2>/dev/null) \
    || die "the extracted Zed command is not runnable"
  [[ ${version} =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] \
    || die "the extracted Zed command reported no recognizable version: ${version}"
  reported_version=${BASH_REMATCH[1]}
  [[ ${reported_version} == "${ZED_VERSION}" ]] \
    || die "the extracted Zed command reported unexpected version ${version}"

  [[ ! -e ${stage} && ! -L ${stage} && ! -e ${backup} && ! -L ${backup} ]] \
    || die "stale Zed staging path exists beside ${install_dir}"
  mkdir -p "$(dirname "${install_dir}")"
  cp -a -- "${source_dir}" "${stage}" \
    || die "could not stage Zed under $(dirname "${install_dir}")"
  printf '%s\n' \
    'managed-by=lan-ipxe/setup-fedora-workstation.sh' \
    "version=${ZED_VERSION}" \
    "archive-sha256=${ZED_ARCHIVE_SHA256}" \
    >"${marker_source}"
  install -m 0644 -- "${marker_source}" "${stage}/.lan-ipxe-release"
  if [[ -e ${install_dir} || -L ${install_dir} ]]; then
    mv -- "${install_dir}" "${backup}"
    if ! mv -- "${stage}" "${install_dir}"; then
      mv -- "${backup}" "${install_dir}" || true
      die "could not activate Zed ${ZED_VERSION}"
    fi
    rm -rf -- "${backup}"
  else
    mv -- "${stage}" "${install_dir}"
  fi
  reconcile_zed_entrypoints "${install_dir}" "${command_link}" "${desktop_dest}"
  note "Zed ${ZED_VERSION}: installed from verified official release archive"
}

# install_game_repo_pkgs: with crossdock reachable, installs the missing
# GAME_REPO_PKGS RPMs (dnf upgrade already refreshed installed ones) and
# removes each one's Flatpak fallback and the retired upstream Cro-Mag Rally
# Flatpak; off the LAN, installs the Flatpak fallback of each missing RPM.
install_game_repo_pkgs() {
  local entry rpm flatpak missing=() fallbacks=() retired=()
  (( ${#GAME_REPO_PKGS[@]} )) || return 0
  for entry in "${GAME_REPO_PKGS[@]}"; do
    rpm=${entry%%|*} flatpak=${entry#*|}
    rpm -q --quiet -- "${rpm}" 2>/dev/null && continue
    missing+=("${rpm}")
    [[ -z ${flatpak} ]] || fallbacks+=("${flatpak}")
  done
  if (( ! GAME_PACKAGES_REACHABLE )); then
    if (( ${#fallbacks[@]} )); then
      note "game-packages unreachable: Flatpak fallbacks for ${missing[*]}"
      flatpak_install "${fallbacks[@]}"
    fi
    [[ " ${missing[*]} " != *' cro-mag-rally-net-bin '* ]] \
      || warn "Cro-Mag Rally (jm2's fork) installs from game-packages once crossdock answers"
    return 0
  fi
  if (( ${#missing[@]} )); then
    sudo dnf -y install "${missing[@]}" || die "could not install from game-packages: ${missing[*]}"
  fi
  for entry in "${GAME_REPO_PKGS[@]}"; do
    rpm=${entry%%|*} flatpak=${entry#*|}
    rpm -q --quiet -- "${rpm}" || die "${rpm} is not installed after installing it from game-packages"
    [[ -z ${flatpak} ]] || retired+=("${flatpak}")
  done
  retired+=("${GAME_REPO_RETIRED_FLATPAKS[@]}")
  for flatpak in "${retired[@]}"; do
    if flatpak info --system "${flatpak}" >/dev/null 2>&1; then
      sudo flatpak uninstall -y --system --noninteractive "${flatpak}" \
        || die "could not remove the Flatpak ${flatpak} (replaced by game-packages)"
      note "${flatpak}: removed (replaced by its game-packages RPM)"
    fi
  done
  note "game-packages: ${#GAME_REPO_PKGS[@]} game(s) from the LAN repository"
}

# ensure_game_packages_repo: the LAN game-packages repository (crossdock on
# enthoo) with its pinned key; sets GAME_PACKAGES_REACHABLE when crossdock
# answered and its metadata verified. Used by the full and games profiles.
GAME_PACKAGES_REACHABLE=0
ensure_game_packages_repo() {
  local game_packages_fpr
  # Games and engines built from jm2/game-packages, served by crossdock on the
  # LAN. The key ships in files/ (the repo is plain HTTP); dnf skips the repo
  # when the LAN is out of reach (skip_if_unavailable).
  # Exactly one primary key, the pinned one: rpmkeys would trust every key in
  # the file. Signing subkeys are allowed.
  game_packages_fpr=$(gpg --batch --show-keys --with-colons "${FILES}/keys/game-packages.asc" 2>/dev/null \
    | awk -F: '$1 == "pub" { want = 1; next } $1 == "sub" { want = 0 } $1 == "fpr" && want { print toupper($10); want = 0 }')
  [[ ${game_packages_fpr} == "${GAME_PACKAGES_KEY_FINGERPRINT}" ]] \
    || die "files/keys/game-packages.asc must hold only the pinned key ${GAME_PACKAGES_KEY_FINGERPRINT}"
  put_file -s "${FILES}/keys/game-packages.asc" /etc/pki/rpm-gpg/RPM-GPG-KEY-game-packages
  sudo rpmkeys --import "${GAME_PACKAGES_KEY_FILE}"
  put_file -s "${FILES}/etc/yum.repos.d/game-packages.repo" /etc/yum.repos.d/game-packages.repo
  dnf_repo_enabled game-packages || die "the game-packages repository is not enabled"
  # repo_gpgcheck keeps its own metadata key; import it now, unattended, so
  # dnf-automatic never meets a key prompt. Off the LAN, the first refresh on
  # the LAN imports it (dnf upgrade -y below, or the next run).
  if curl -fsI --max-time 3 -o /dev/null http://192.168.1.11:8080/rpm/game-packages/repodata/repomd.xml; then
    # skip_if_unavailable would let a failed fetch or signature check pass, and
    # without --refresh unexpired cached metadata would be reused.
    if sudo dnf -y -q makecache --refresh --repo game-packages --setopt=game-packages.skip_if_unavailable=False; then
      GAME_PACKAGES_REACHABLE=1
      note "game-packages: metadata key imported, cache refreshed"
    else
      warn "game-packages: crossdock answered but its metadata could not be fetched or verified"
    fi
  else
    note "game-packages: crossdock unreachable; dnf skips it until the LAN answers"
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

# Desktop Icons NG has no Fedora package: the newest extensions.gnome.org
# release for the running GNOME Shell major is installed system-wide under
# /usr/local/share (on gnome-shell's XDG_DATA_DIRS; nothing RPM owns).
# extensions.gnome.org publishes no digests, so this download is HTTPS-only
# and unverified by design. Reruns replace it only when that listed version
# changes; --no-upgrade keeps any installed copy. The archive ships its
# GSettings schema uncompiled, so it is compiled before activation.
DING_UUID=ding@rastersoft.com
DING_DIR=/usr/local/share/gnome-shell/extensions/${DING_UUID}
EGO_URL=https://extensions.gnome.org

ding_installed_version() {
  jq -r '.version // empty' "${DING_DIR}/metadata.json" 2>/dev/null || true
}

install_ding_extension() {
  local installed major info version url stage
  installed=$(ding_installed_version)
  if [[ -n ${installed} && -x ${DING_DIR}/app/ding.js ]] && (( NO_UPGRADE )); then
    note "${DING_UUID} ${installed}: installed (--no-upgrade)"
    return 0
  fi
  major=$(gnome-shell --version 2>/dev/null | awk '{print $3}')
  major=${major%%.*}
  [[ ${major} =~ ^[0-9]+$ ]] || die "could not determine the GNOME Shell version"
  info=$(fetch_release_document "${EGO_URL}/extension-info/?uuid=${DING_UUID}&shell_version=${major}") \
    || die "extensions.gnome.org lists no ${DING_UUID} release for GNOME Shell ${major}"
  version=$(jq -r '.version // empty' <<<"${info}") || version=
  url=$(jq -r '.download_url // empty' <<<"${info}") || url=
  [[ ${version} =~ ^[0-9]+$ && ${url} == /download-extension/* ]] \
    || die "unexpected extensions.gnome.org metadata for ${DING_UUID}"
  if [[ ${installed} == "${version}" && -x ${DING_DIR}/app/ding.js ]]; then
    note "${DING_UUID} ${version}: up to date"
    return 0
  fi
  stage=${WORK_DIR}/ding
  rm -rf -- "${stage}"
  install -d "${stage}/tree"
  fetch_release_document "${EGO_URL}${url}" >"${stage}/ding.zip" \
    || die "could not download ${DING_UUID} ${version}"
  # python's zipfile drops the archive's Unix modes; DING spawns app/ding.js
  # (and app/createThumbnail.js) directly, so their execute bits must survive.
  python3 -I -c '
import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    for info in z.infolist():
        path = z.extract(info, sys.argv[2])
        mode = (info.external_attr >> 16) & 0o777
        if info.create_system == 3 and mode and not info.is_dir():
            os.chmod(path, mode)
' "${stage}/ding.zip" "${stage}/tree" \
    || die "could not unpack ${DING_UUID} ${version}"
  [[ -x ${stage}/tree/app/ding.js ]] \
    || die "${DING_UUID} ${version}: app/ding.js is not executable after unpacking"
  [[ $(jq -r '.uuid // empty' "${stage}/tree/metadata.json" 2>/dev/null) == "${DING_UUID}" ]] \
    || die "the downloaded archive is not ${DING_UUID}"
  glib-compile-schemas --strict "${stage}/tree/schemas" \
    || die "could not compile the ${DING_UUID} schema"
  sudo rm -rf -- "${DING_DIR}.new"
  sudo install -d -m 0755 -- "${DING_DIR%/*}"
  sudo cp -R -- "${stage}/tree" "${DING_DIR}.new" \
    && sudo chown -R root:root -- "${DING_DIR}.new" \
    && sudo chmod -R u=rwX,go=rX -- "${DING_DIR}.new" \
    && sudo rm -rf -- "${DING_DIR}" \
    && sudo mv -- "${DING_DIR}.new" "${DING_DIR}" \
    || die "could not install ${DING_DIR}"
  if command -v restorecon >/dev/null; then
    sudo restorecon -R "${DING_DIR}" || die "could not restore SELinux labels on ${DING_DIR}"
  fi
  note "${DING_UUID}: ${installed:-none} -> ${version} (takes effect at the next GNOME login)"
}

#--- games profile -----------------------------------------------------------
# game_packages_primary_xml: the game-packages primary metadata in dnf's
# system cache (newest repo cache directory), which is world-readable even
# though dnf itself will not read that cache for a normal user (the repository
# sets repo_gpgcheck).
game_packages_primary_xml() {
  local -a files
  mapfile -t files < <(ls -1t -- "${DNF_SYSTEM_CACHE}"/game-packages-*/repodata/*-primary.xml* 2>/dev/null)
  (( ${#files[@]} )) || return 1
  printf '%s\n' "${files[0]}"
}

# game_records_fedora: lib/select-games.awk input from the cached
# game-packages primary metadata (R records for this architecture and noarch;
# only plain capability names survive, so rich dependencies drop out) and the
# RPM database (I records). Needs no sudo or network, so --check uses it too.
game_records_fedora() {
  local primary
  primary=$(game_packages_primary_xml) || return 1
  # shellcheck disable=SC2016 # awk program, not shell expansions
  local rec_awk='
    function has(l, w,   a, k, m) { m = split(l, a, " "); for (k = 1; k <= m; k++) if (a[k] == w) return 1; return 0 }
    function attr(line, key,   v) {
      if (!match(line, key "=\"[^\"]*\"")) return ""
      v = substr(line, RSTART + length(key) + 2, RLENGTH - length(key) - 3)
      return v
    }
    /<package / { name = ""; parch = ""; size = 0; field = ""; f["P"] = ""; f["C"] = ""; f["R"] = "" }
    /<name>/ { v = $0; sub(/.*<name>/, "", v); sub(/<\/name>.*/, "", v); name = v }
    /<arch>/ { v = $0; sub(/.*<arch>/, "", v); sub(/<\/arch>.*/, "", v); parch = v }
    /<size / { size = attr($0, "installed") + 0 }
    /<rpm:provides>/ { field = "P" }
    /<rpm:conflicts>/ { field = "C" }
    /<rpm:requires>/ { field = "R" }
    /<\/rpm:(provides|conflicts|requires)>/ { field = "" }
    /<rpm:entry / && field != "" {
      v = attr($0, "name")
      if (v ~ /^[A-Za-z0-9_][A-Za-z0-9_.+-]*$/ && !has(f[field], v)) f[field] = f[field] (f[field] == "" ? "" : " ") v
    }
    /<\/package>/ {
      if (name != "" && (parch == "noarch" || parch == arch))
        printf "R\t%s\t%s\t%s\t%s\t%s\n", name, size, f["P"], f["C"], f["R"]
    }'
  case ${primary} in
    *.gz) gzip -dc -- "${primary}" ;;
    *.zst) zstd -dcq -- "${primary}" ;;
    *.xz) xz -dc -- "${primary}" ;;
    *) cat -- "${primary}" ;;
  esac | awk -v arch="${ARCH}" "${rec_awk}" || return 1
  rpm -qa --qf '%{name}\t[%{provides} ]\t[%{conflicts} ]\n' \
    | awk -F'\t' '{ printf "I\t%s\t%s\t%s\n", $1, $2, $3 }'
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
  printf 'PLAN: Fedora and updates from the RCAC mirror (no metalink) -> %s\n' "${RCAC_MIRROR_FILE}"
  printf 'PLAN: game-packages repository: pinned key %s, %s; import its metadata key\n' \
    "${GAME_PACKAGES_KEY_FINGERPRINT}" /etc/yum.repos.d/game-packages.repo
  printf 'PLAN: GNOME app-grid Games folder (every launcher in the Game category) -> %s;\n' "${GAMES_FOLDER_KEYFILE}"
  printf '      dconf update; add it to a saved user folder list and drop retired game launchers from a saved dock\n'
}
print_games_plan() {
  printf 'Profile: %s; mode: dry-run (offline; no sudo, network, or writes)\n' "${PROFILE}"
  print_games_repo_plan_lines
  printf 'PLAN: stop unless http://192.168.1.11:8080 answers (the games come only from the LAN repository)\n'
  if (( IS_X86_64 )); then
    printf 'PLAN: Steam client from the RPM Fusion nonfree Steam repository (%s; enabled by override), if missing: %s\n' \
      "${VENDOR_REPOS_PKG}" "${GAMES_STEAM_PKGS[*]}"
  else
    printf 'PLAN: no Steam client (x86_64 only)\n'
  fi
  printf 'PLAN: %s\n' "$( (( NO_UPGRADE )) && echo 'installed games kept at their versions (--no-upgrade)' || echo 'dnf upgrade --from-repo game-packages <installed games> (the rest of the system is left alone)')"
  printf 'PLAN: every game game-packages publishes for %s except tools, servers, libraries and runtimes (%s)\n' "${ARCH}" "${GAMES_EXCLUDE}"
  printf '      %s,\n' "$(games_side_plan)"
  printf '      one alternative per game (installed first, then %s, GOG, Steam, other sources;\n' "${GAMES_PREFER}"
  printf '      %s replaces an installed alternative), dropping the largest\n' "${GAMES_SWAP}"
  printf '      until at least %s%% of the %s filesystem stays free; installed in transactions of up to\n' "${GAMES_RESERVE_PERCENT}" "${GAMES_TARGET}"
  printf '      %s GiB (a larger game alone) without weak dependencies, through a dnf cache on that filesystem\n' "$(( GAMES_BATCH_BYTES / 1024 / 1024 / 1024 ))"
  printf '      (packages are not kept)\n'
  printf 'PLAN: firewalld policy %s opening the game services and Steam streaming to the workstation-lan sources\n' "${GAMES_FIREWALL_POLICY}"
  printf '      (skipped until core/full has set up that zone):\n'
  printf '  %s\n' "$(games_policy_services | paste -sd ' ')"
}

# print_games_repo_plan: the offline --dry-run plan of the games-repo profile.
print_games_repo_plan() {
  printf 'Profile: games-repo; mode: dry-run (offline; no sudo, network, or writes)\n'
  print_games_repo_plan_lines
  printf 'PLAN: refresh the game-packages metadata when http://192.168.1.11:8080 answers (off the LAN, dnf skips the repo)\n'
  printf 'PLAN: no games and no firewalld policy (the games profile installs and opens those)\n'
}

# check_games_repo: --check of the repository setup shared by games and
# games-repo.
check_games_repo() {
  if cmp -s -- "${FILES}/etc/dnf/repos.override.d/80-rcac-mirror.repo" "${RCAC_MIRROR_FILE}"; then
    check_report CURRENT "${RCAC_MIRROR_FILE}"
  else
    check_report DRIFT "${RCAC_MIRROR_FILE}: missing or differs from files/"
  fi
  if [[ -f /etc/yum.repos.d/game-packages.repo && ! -L /etc/yum.repos.d/game-packages.repo ]] \
     && [[ $(<"${FILES}/etc/yum.repos.d/game-packages.repo") == "$(</etc/yum.repos.d/game-packages.repo)" ]]; then
    check_report CURRENT "/etc/yum.repos.d/game-packages.repo"
  else
    check_report DRIFT "/etc/yum.repos.d/game-packages.repo: missing or differs from files/"
  fi
  if [[ -f ${GAME_PACKAGES_KEY_FILE} && ! -L ${GAME_PACKAGES_KEY_FILE} ]] \
     && cmp -s -- "${FILES}/keys/game-packages.asc" "${GAME_PACKAGES_KEY_FILE}"; then
    check_report CURRENT "${GAME_PACKAGES_KEY_FILE}"
  else
    check_report DRIFT "${GAME_PACKAGES_KEY_FILE}: missing or differs from files/keys/game-packages.asc"
  fi
  if ! command -v gnome-shell >/dev/null; then
    check_report NOTE "Games folder: GNOME Shell is not installed"
  elif games_folder_current; then
    check_report CURRENT "file ${GAMES_FOLDER_KEYFILE} (rendered)"
  else
    check_report DRIFT "file ${GAMES_FOLDER_KEYFILE} (rendered)"
  fi
}

# run_games_repo_check: read-only state of the games-repo profile. Exit 0
# converged, 2 drift.
run_games_repo_check() {
  CHECK_DRIFT=0
  printf 'Profile: games-repo; mode: check (read-only)\n'
  check_games_repo
  if game_packages_primary_xml >/dev/null; then
    check_report CURRENT "game-packages metadata: cached"
  else
    check_report NOTE "game-packages metadata: not cached yet (fetched on the LAN)"
  fi
  if (( CHECK_DRIFT )); then
    printf 'Result: drift found\n'
    return 2
  fi
  printf 'Result: converged\n'
}

# run_games_check: read-only state of the games profile against dnf's cached
# metadata (no sudo or network). Exit 0 converged, 2 drift.
run_games_check() {
  local name
  CHECK_DRIFT=0
  printf 'Profile: %s; mode: check (read-only)\n' "${PROFILE}"
  check_games_repo
  if ! game_packages_primary_xml >/dev/null; then
    check_report DRIFT "game-packages metadata: not cached (apply fetches it on the LAN)"
  else
    select_games game_records_fedora
    for name in "${GAMES_KEEP[@]}"; do check_report CURRENT "game ${name}"; done
    for name in "${GAMES_REPLACED[@]}"; do check_report DRIFT "game ${name%% *}: installed; ${name#* } replaces it"; done
    for name in "${GAMES_INSTALL[@]}"; do check_report DRIFT "game ${name}: not installed"; done
    for name in "${GAMES_SKIP[@]}"; do check_report NOTE "game ${name%% *}: skipped, ${name#* }"; done
    check_report NOTE "space: $(games_space_summary)"
  fi
  if (( ! IS_X86_64 )); then
    check_report NOTE "Steam client: x86_64 only"
  elif rpm -q --quiet "${GAMES_STEAM_PKGS[@]}"; then
    check_report CURRENT "Steam client (${GAMES_STEAM_PKGS[*]})"
  else
    check_report DRIFT "Steam client: not installed (${GAMES_STEAM_PKGS[*]})"
  fi
  check_games_firewall
  if (( CHECK_DRIFT )); then
    printf 'Result: drift found\n'
    return 2
  fi
  printf 'Result: converged\n'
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
    check_report DRIFT "${RETIRED_GAMES_POLICY_FILE}: invalid policy name (firewalld ignores its whole configuration); removed on apply"
  fi
  if ! games_firewall_ready; then
    check_report NOTE "firewall: no running firewalld with a workstation-lan zone (core/full sets it up); game ports not managed"
    return 0
  fi
  check_game_firewall_services
  mapfile -t services < <(games_policy_services)
  if printf '%s\n' "${services[@]}" | grep -qx steam-streaming; then
    check_file "${FILES}/etc/firewalld/services/steam-streaming.xml" \
      /etc/firewalld/services/steam-streaming.xml
  fi
  check_file <(render_games_policy "${services[@]}") \
    "/etc/firewalld/policies/${GAMES_FIREWALL_POLICY}.xml" \
    "file /etc/firewalld/policies/${GAMES_FIREWALL_POLICY}.xml (rendered)"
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
  sudo dnf -y --setopt=clean_requirements_on_remove=False remove -- "$@"
}

# games_install_cmd <name>...: one dnf transaction, the games from
# game-packages only (dependencies from any repository), through GAMES_CACHE.
GAMES_CACHE=
DNF_GAMES=()
games_install_cmd() {
  sudo dnf "${DNF_GAMES[@]}" install --from-repo game-packages -- "$@"
}
games_clear_cache() {
  games_clear_downloads "${GAMES_CACHE}"
}

# games_repo_reachable: crossdock still answers with the game-packages metadata.
games_repo_reachable() {
  curl -fsI --max-time 5 -o /dev/null http://192.168.1.11:8080/rpm/game-packages/repodata/repomd.xml
}

# games_clear_downloads <cache>: drop downloaded packages from the games' dnf
# cache, keeping the repository metadata (keepcache=False leaves a failed
# transaction's downloads behind).
games_clear_downloads() {
  sudo find "$1" -path '*/packages/*' -type f -delete
}

# run_games_apply: the games profile. Installed games are upgraded by name
# from game-packages (nothing else on the system), then the selection is made
# against the space that leaves. New games install in batches (install_games),
# from game-packages only (dependencies from any repository),
# without weak dependencies (an optional data package would pull whichever
# alternative dnf prefers), through a dnf cache on the games' filesystem whose
# downloads are cleared after every attempt, so neither / nor the space check
# has to hold the whole set twice. The run stops if crossdock drops off the
# network.
# setup_games_repo: the repository setup shared by games, big-games and games-repo:
# the tools ensure_game_packages_repo needs, then the repository itself.
setup_games_repo() {
  local prereqs=()
  log "Fedora mirror"
  apply_rcac_mirror
  command -v gpg >/dev/null || prereqs+=(gnupg2)
  command -v curl >/dev/null || prereqs+=(curl-minimal)
  if (( ${#prereqs[@]} )); then
    log "Installing prerequisites: ${prereqs[*]}"
    sudo dnf -y install "${prereqs[@]}"
  fi
  log "game-packages repository (LAN)"
  ensure_game_packages_repo
}

# Fedora and updates come from Purdue's RCAC mirror instead of the metalink
# mirror list (dnf config-manager setopt fedora.baseurl=... fedora.metalink=
# updates.baseurl=... updates.metalink=, as a managed override drop-in). Every
# profile installs it before its first dnf call, so no run starts on a slow
# metalink-picked mirror.
RCAC_MIRROR_FILE=/etc/dnf/repos.override.d/80-rcac-mirror.repo
apply_rcac_mirror() {
  put_file -s "${FILES}/etc/dnf/repos.override.d/80-rcac-mirror.repo" /etc/dnf/repos.override.d/80-rcac-mirror.repo
}

# setup_games_folder: the app-grid Games folder for the games, big-games and games-repo
# profiles (the full profile installs it with the GNOME defaults).
setup_games_folder() {
  log "GNOME Games folder"
  if ! command -v gnome-shell >/dev/null || ! command -v dconf >/dev/null; then
    note "GNOME Shell is not installed - no Games folder"
    return 0
  fi
  apply_games_folder
  if (( PUT_FILE_CHANGED )) || [[ ! -f /etc/dconf/db/local ]]; then
    sudo dconf update || die "dconf update failed"
    sudo restorecon -R /etc/dconf || die "failed to restore SELinux labels under /etc/dconf"
    note "dconf databases updated"
  fi
  if session_bus_reachable; then
    export DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR:-/run/user/${UID}}/bus}
    reconcile_user_games_folder
  else
    note "GNOME user settings: no session bus - system defaults only (log in to GNOME and re-run to merge)"
  fi
}

# run_games_repo_apply: the games-repo profile. Sets up the repository only;
# off the LAN it still succeeds, and dnf picks the repository up once
# crossdock answers.
run_games_repo_apply() {
  log "Fedora ${FEDORA_VERSION} on ${ARCH} (profile: games-repo)"
  log "Authenticating sudo"
  sudo -v || die "sudo authentication failed"
  setup_games_repo
  setup_games_folder
  log "Done: game-packages is configured; install from it with: sudo dnf install <package>"
}

# install_games_steam: the Steam client for the games and big-games profiles
# (full installs it with its package set): RPM Fusion's steam from the
# repository Fedora ships disabled, switched on by the same override full uses,
# with the 32-bit Vulkan stack full adds. Installed if missing; Steam updates
# itself. x86_64 only, like Steam's i686 runtime. Returns 1 on failure.
GAMES_STEAM_PKGS=(steam mesa-vulkan-drivers.i686 vulkan-loader.i686)
install_games_steam() {
  local -a missing=()
  local pkg
  if (( ! IS_X86_64 )); then
    note "Steam client: x86_64 only; skipped on ${ARCH}"
    return 0
  fi
  log "Steam client (RPM Fusion nonfree Steam repository)"
  if ! rpm -q --quiet "${VENDOR_REPOS_PKG}"; then
    sudo dnf -y install "${VENDOR_REPOS_PKG}" || return 1
  fi
  retire_vendor_repo_duplicates
  put_file -s "${FILES}/etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo" \
    /etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo
  if ! dnf_repo_enabled rpmfusion-nonfree-steam; then
    warn "the RPM Fusion Steam repository is not enabled"
    return 1
  fi
  for pkg in "${GAMES_STEAM_PKGS[@]}"; do
    rpm -q --quiet "${pkg}" || missing+=("${pkg}")
  done
  if (( ${#missing[@]} == 0 )); then
    note "Steam client: installed"
    return 0
  fi
  sudo dnf -y install -- "${missing[@]}" || return 1
  note "Steam client: installed now"
}

run_games_apply() {
  local name
  log "Fedora ${FEDORA_VERSION} on ${ARCH} (profile: ${PROFILE}$( (( NO_UPGRADE )) && echo '; --no-upgrade'))"
  log "Authenticating sudo"
  sudo -v || die "sudo authentication failed"
  games_sudo_keepalive
  setup_games_repo
  (( GAME_PACKAGES_REACHABLE )) \
    || die "crossdock (http://192.168.1.11:8080) is unreachable; the games profile installs only from the LAN game-packages repository"

  sudo install -d -m 0755 -- "${GAMES_TARGET}"
  GAMES_CACHE=$(sudo mktemp -d -- "${GAMES_TARGET}/.game-packages-cache.XXXXXX") \
    || die "could not create a dnf cache under ${GAMES_TARGET}"
  # shellcheck disable=SC2064 # expand ${GAMES_CACHE} now, while it is set
  trap "sudo rm -rf -- '${GAMES_CACHE}'; cleanup" EXIT
  DNF_GAMES=(-y --setopt=install_weak_deps=False --setopt=keepcache=False "--setopt=system_cachedir=${GAMES_CACHE}")

  GAMES_STEAM_FAILED=0
  install_games_steam || { GAMES_STEAM_FAILED=1; warn "the Steam client was not installed"; }

  log "Selecting games"
  select_games game_records_fedora
  if (( NO_UPGRADE )); then
    note "installed games kept at their versions (--no-upgrade)"
  elif (( ${#GAMES_KEEP[@]} )); then
    # dnf applies --from-repo only to the packages named; with none it would
    # upgrade the whole system.
    log "Updating ${#GAMES_KEEP[@]} installed game(s) from game-packages"
    sudo dnf "${DNF_GAMES[@]}" upgrade --from-repo game-packages -- "${GAMES_KEEP[@]}"
    games_clear_cache
    select_games game_records_fedora
  fi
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

# keep_installed <command|rpm:name>: with --no-upgrade, succeed (and skip the
# installer) when the tool is already present; otherwise fail so it runs.
tool_present() {
  case $1 in
    rpm:*) rpm -q --quiet -- "${1#rpm:}" 2>/dev/null ;;
    *) PATH="${HOME}/.local/bin:${PATH}" command -v "$1" >/dev/null ;;
  esac
}
keep_installed() {
  (( NO_UPGRADE )) && tool_present "$1" || return 1
  note "${1#rpm:}: installed; kept at its current version (--no-upgrade)"
}

# Fedora 45's protobuf3-c compat package Obsoletes protobuf-c < 1.5.2-52 even
# though protobuf-c 1.5.2-5 is the current library, so an earlier upgrade may
# already have replaced protobuf-c (x86_64 and i686) and protobuf-c-devel can
# then never install. Swap it back once. obsoletes=0 lets protobuf-c beat the
# installed obsoleter; disable_excludes lets the transaction see the package
# that files/etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf hides from every other
# run. DNF pulls protobuf-c.i686 back in for the 32-bit libprotobuf-c users.
# Fedora's ffmpeg-free build lacks the patent-encumbered codecs; the script
# uses RPM Fusion's full FFmpeg instead. Its packages Conflict with the -free
# ones rather than Obsolete them, so a plain install cannot replace them. Swap
# once, as RPM Fusion documents; this also removes the -free -devel packages,
# and the package set then installs ffmpeg-devel. DNF accepts the swap on a
# host that only has the -free libraries, without ffmpeg-free itself.
installed_ffmpeg_free() {
  rpm -qa --qf '%{NAME}\n' 2>/dev/null \
    | grep -Ex '(ffmpeg|libav[a-z]+|libsw[a-z]+|libpostproc)-free(-devel)?' \
    | sort -u
}
use_rpmfusion_ffmpeg() {
  local free=()
  mapfile -t free < <(installed_ffmpeg_free)
  if (( ! ${#free[@]} )); then
    note "ffmpeg-free: absent"
    return 0
  fi
  sudo dnf -y swap --allowerasing ffmpeg-free ffmpeg \
    || die "could not replace ffmpeg-free with RPM Fusion ffmpeg"
  mapfile -t free < <(installed_ffmpeg_free)
  (( ! ${#free[@]} )) || die "still installed after the ffmpeg swap: ${free[*]}"
  note "ffmpeg-free replaced by RPM Fusion ffmpeg"
}

restore_protobuf_c() {
  if ! rpm -q --quiet protobuf3-c 2>/dev/null; then
    note "protobuf3-c: absent"
    return 0
  fi
  sudo dnf -y --setopt=obsoletes=0 --setopt=disable_excludes='*' \
    swap protobuf3-c protobuf-c \
    || die "could not replace protobuf3-c with protobuf-c"
  ! rpm -q --quiet protobuf3-c 2>/dev/null \
    || die "protobuf3-c is still installed"
  rpm -q --quiet protobuf-c 2>/dev/null \
    || die "protobuf-c was not installed in place of protobuf3-c"
  note "protobuf3-c replaced by protobuf-c"
}

# Per-user rustup is the only Rust source on every platform: distro rust/cargo
# packages are purged first (only Rust-family packages depend on them).
purge_distro_rust() {
  local pkg installed=()
  for pkg in "${DISTRO_RUST_PKGS[@]}"; do
    if rpm -q --quiet -- "${pkg}" 2>/dev/null; then
      installed+=("${pkg}")
    fi
  done
  if (( ! ${#installed[@]} )); then
    note "distro Rust packages: absent"
    return 0
  fi
  sudo dnf -y remove "${installed[@]}"
  for pkg in "${installed[@]}"; do
    ! rpm -q --quiet -- "${pkg}" 2>/dev/null \
      || die "distro package ${pkg} is still installed"
  done
  note "distro Rust packages purged in favor of rustup: ${installed[*]}"
}

install_rustup_toolchain() {
  local rustup=${CARGO_HOME:-${HOME}/.cargo}/bin/rustup
  if [[ ! -x ${rustup} ]]; then
    command -v rustup-init >/dev/null \
      || die "rustup-init is unavailable; the rustup package did not provide it"
    rustup-init -y --no-modify-path --default-toolchain stable --profile minimal
    [[ -x ${rustup} ]] || die "rustup-init did not produce ${rustup}"
    note "rustup: stable toolchain installed"
  elif (( NO_UPGRADE )) && "${rustup}" toolchain list 2>/dev/null | grep -q '^stable'; then
    note "rustup: stable toolchain kept at its current version (--no-upgrade)"
  else
    "${rustup}" toolchain install stable --profile minimal --no-self-update
  fi
  "${rustup}" default >/dev/null 2>&1 || "${rustup}" default stable
  "${rustup}" component add --toolchain stable "${RUST_COMPONENTS[@]}"
}

#--- Profile selection, dry-run plan, and read-only check -------------------
SELECTED_PKGS=()
SELECTED_FLATPAKS=()
SELECTED_SERVICES=()
SELECTED_REPOS=()
SELECTED_TOOLS=()
GAME_REPO_PKGS=()
FIREWALL_LAN_SERVICES=()
MANAGED_FILES=()
RUST_COMPONENTS=(rustfmt clippy rust-analyzer)
DISTRO_RUST_PKGS=(rust cargo clippy rustfmt rust-analyzer rust-std-static rust-src
  rust-gdb rust-lldb rust-debugger-common rust-doc)
select_profile() {
  SELECTED_PKGS=("${PKGS[@]}")
  SELECTED_FLATPAKS=("${FLATPAKS[@]}")
  SELECTED_SERVICES=("${SERVICES[@]}")
  SELECTED_REPOS=(code google-chrome charm sing-box rpmfusion-free rpmfusion-nonfree)
  local copr
  for copr in "${COPRS[@]}"; do
    SELECTED_REPOS+=("copr:copr.fedorainfracloud.org:${copr/\//:}")
  done
  SELECTED_TOOLS=(antigravity agy claude codex zed speedtest)
  # LAN-reachable services for the source-bound workstation-lan zone. SSH is
  # listed too: firewalld puts each packet in exactly one zone, so LAN peers
  # never fall through to the default workstation zone (where SSH stays
  # broadly reachable for WAN port forwarding) and would otherwise be
  # rejected. GNOME Remote Desktop (rdp) and Cockpit are core; iperf3 ships
  # in the core package set. LanCache, NFS (v4 plus the v3 mountd/rpcbind
  # surface) and Samba are not installed by this script but are run by hand
  # on some of these hosts, so their ports open in every profile.
  # hdhomerun-discovery and jellyfin-discovery admit the replies to
  # Balun's and Tributary's (core) broadcast discovery, which connection
  # tracking does not match.
  FIREWALL_LAN_SERVICES=(ssh cockpit rdp ipp-client mdns iperf3
    hdhomerun-discovery jellyfin-discovery lancache nfs mountd rpc-bind samba)
  # Config payloads as source under files/|destination (no owner/mode fields:
  # --check only compares content). The *rendered* security configs
  # (/etc/clamd.d/scan.conf, /etc/firewalld/zones/workstation-lan.xml, and
  # /var/ossec/etc/ossec.conf, all generated from the invoking user's HOME,
  # the selected profile, or the Wazuh manager) are deliberately not listed
  # here; they have dedicated apply and check logic around
  # render_clamd_config, render_lan_zone, and configure_wazuh_agent instead.
  MANAGED_FILES=(
    "etc/yum.repos.d/vscode.repo|/etc/yum.repos.d/vscode.repo"
    "etc/dnf/repos.override.d/80-rcac-mirror.repo|/etc/dnf/repos.override.d/80-rcac-mirror.repo"
    "etc/dnf/repos.override.d/80-google-chrome.repo|/etc/dnf/repos.override.d/80-google-chrome.repo"
    "etc/yum.repos.d/charm.repo|/etc/yum.repos.d/charm.repo"
    "etc/yum.repos.d/wazuh.repo|/etc/yum.repos.d/wazuh.repo"
    "bashrc|${HOME}/.bashrc"
    "vimrc|${HOME}/.vimrc"
    "etc/locale.conf|/etc/locale.conf"
    "etc/sysctl.d/99-inotify.conf|/etc/sysctl.d/99-inotify.conf"
    "etc/systemd/zram-generator.conf|/etc/systemd/zram-generator.conf"
    "etc/bash.bashrc|/etc/profile.d/01-arch-prompt.sh"
    "etc/dnf/automatic.conf|/etc/dnf/automatic.conf"
    "etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf|/etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf"
    "etc/dconf/db/gdm.d/10-font-settings|/etc/dconf/db/gdm.d/10-font-settings"
    "etc/dconf/db/local.d/00-workstation|/etc/dconf/db/local.d/00-workstation"
    "etc/xdg/gnome-mimeapps.list|/etc/xdg/gnome-mimeapps.list"
    "etc/dconf/db/local.d/10-shell-fedora|/etc/dconf/db/local.d/10-shell"
    "usr/local/share/icons/gnome-adwaita/index.theme|/usr/local/share/icons/gnome-adwaita/index.theme"
    "etc/audit/rules.d/50-workstation.rules|/etc/audit/rules.d/50-workstation.rules"
    "etc/aide.conf|/etc/aide.conf"
    "etc/firewalld/zones/workstation.xml|/etc/firewalld/zones/workstation.xml"
    "etc/firewalld/services/navidrome.xml|/etc/firewalld/services/navidrome.xml"
    "etc/firewalld/services/owntone.xml|/etc/firewalld/services/owntone.xml"
    "etc/firewalld/services/plexmediaserver.xml|/etc/firewalld/services/plexmediaserver.xml"
    "etc/firewalld/services/steam-streaming.xml|/etc/firewalld/services/steam-streaming.xml"
    "etc/firewalld/services/transmission.xml|/etc/firewalld/services/transmission.xml"
    "etc/firewalld/services/iperf3.xml|/etc/firewalld/services/iperf3.xml"
    "etc/firewalld/services/lancache.xml|/etc/firewalld/services/lancache.xml"
    "etc/firewalld/services/plex-remote.xml|/etc/firewalld/services/plex-remote.xml"
    "etc/firewalld/services/hdhomerun-discovery.xml|/etc/firewalld/services/hdhomerun-discovery.xml"
    "etc/firewalld/services/jellyfin-discovery.xml|/etc/firewalld/services/jellyfin-discovery.xml"
    "etc/systemd/system/clamav-clamonacc.service.d/50-fedora-workstation.conf|/etc/systemd/system/clamav-clamonacc.service.d/50-fedora-workstation.conf"
    "etc/systemd/system/clamav-media-scan.service|/etc/systemd/system/clamav-media-scan.service"
    "usr/local/libexec/clamav-media-scan|/usr/local/libexec/clamav-media-scan"
    "etc/systemd/system/aide-check.service|/etc/systemd/system/aide-check.service"
    "etc/systemd/system/aide-check.timer|/etc/systemd/system/aide-check.timer"
    "etc/systemd/system/freon-sensors.service|/etc/systemd/system/freon-sensors.service"
    "usr/local/libexec/freon-sensors|/usr/local/libexec/freon-sensors"
  )
  if (( IS_X86_64 )); then
    SELECTED_PKGS+=("${PKGS_X86_64[@]}")
    SELECTED_FLATPAKS+=("${FLATPAKS_X86_64[@]}")
    SELECTED_REPOS+=(packages-microsoft-com-prod)
    MANAGED_FILES+=(
      "etc/yum.repos.d/microsoft-prod.repo|/etc/yum.repos.d/microsoft-prod.repo"
    )
  else
    SELECTED_PKGS+=("${PKGS_AARCH64[@]}")
    # Microsoft's PowerShell RPM is x86_64-only; aarch64 uses the release tarball.
    SELECTED_TOOLS+=(pwsh)
  fi
  if [[ ${PROFILE} == full ]]; then
    SELECTED_PKGS+=("${PKGS_FULL[@]}")
    SELECTED_FLATPAKS+=("${FLATPAKS_FULL[@]}")
    SELECTED_SERVICES+=("${SERVICES_FULL[@]}")
    SELECTED_TOOLS+=(navidrome owntone)
    GAME_REPO_PKGS=("${GAME_REPO_PKGS_FULL[@]}")
    # The game RPMs are built for x86_64 and aarch64.
    SELECTED_REPOS+=(game-packages)
    MANAGED_FILES+=(
      "etc/yum.repos.d/game-packages.repo|/etc/yum.repos.d/game-packages.repo"
      "keys/game-packages.asc|${GAME_PACKAGES_KEY_FILE}"
      "etc/systemd/system/owntone.service.d/50-fedora-workstation.conf|/etc/systemd/system/owntone.service.d/50-fedora-workstation.conf"
    )
    # Media servers join the LAN zone with the profile that installs them;
    # transmission-daemon's RPC/peer ports are full-profile only as well.
    FIREWALL_LAN_SERVICES+=(navidrome owntone transmission)
    # Cro-Mag Rally (GAME_REPO_PKGS_FULL) is the one networked game full
    # installs; the games profile opens the rest through its own policy.
    FIREWALL_LAN_SERVICES+=(game-cro-mag-rally)
    if (( IS_X86_64 )); then
      SELECTED_PKGS+=("${PKGS_FULL_X86_64[@]}")
      SELECTED_SERVICES+=("${SERVICES_FULL_X86_64[@]}")
      SELECTED_REPOS+=(rpmfusion-nonfree-steam PlexTv)
      # Plex publishes x86_64 RPMs only; Steam's i686 stack is x86_64-only,
      # and so is its in-home streaming surface.
      FIREWALL_LAN_SERVICES+=(plexmediaserver steam-streaming)
      MANAGED_FILES+=(
        "etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo|/etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo"
        "etc/yum.repos.d/plex.repo|/etc/yum.repos.d/plex.repo"
      )
    fi
  fi
}

print_plan() {
  local entry
  printf 'Profile: %s; mode: dry-run (offline; no sudo, network, or writes)\n' "${PROFILE}"
  printf 'Architecture: %s; upgrades: %s\n' "${ARCH}" \
    "$( (( NO_UPGRADE )) && echo 'skipped (--no-upgrade)' || echo 'dnf upgrade --refresh + flatpak update')"
  printf 'PLAN: retire legacy Antigravity 1.x repo/package/settings, VSCodium, the Claude Code RPM repo/key/package, OpenCode (CLI + desktop: packages, native ~/.opencode/bin, its shell PATH lines, desktop AppImage/launcher), goose (~/.local/bin/goose, the Goose RPM or Flatpak; its config stays), the Lutris package (~/Games and its settings stay) and Node.js/npm (with unused dependencies)\n'
  printf 'PLAN: enable %d repositories:\n' "${#SELECTED_REPOS[@]}"
  printf '  %s\n' "${SELECTED_REPOS[@]}"
  printf 'PLAN: CA-bundle symlinks /etc/ssl/certs/ca-certificates.crt, /etc/pki/tls/certs/ca-bundle.crt\n'
  printf 'PLAN: exclude protobuf3-c* from DNF; swap an installed protobuf3-c back to protobuf-c\n'
  printf 'PLAN: swap Fedora ffmpeg-free (and its -free libraries) for RPM Fusion ffmpeg\n'
  printf 'PLAN: dnf install %d entries:\n' "${#SELECTED_PKGS[@]}"
  printf '  %s\n' "${SELECTED_PKGS[@]}"
  printf 'PLAN: native vendor tools (%s):\n' \
    "$( (( NO_UPGRADE )) && echo 'missing only' || echo 'latest verified release')"
  printf '  %s\n' "${SELECTED_TOOLS[@]}"
  printf 'PLAN: rustup stable toolchain (minimal) + %s; purge installed distro rust packages\n' \
    "${RUST_COMPONENTS[*]}"
  if (( ${#GAME_REPO_PKGS[@]} )); then
    printf 'PLAN: game-packages RPMs (LAN; Flatpak fallback off the LAN) (%d):\n' "${#GAME_REPO_PKGS[@]}"
    for entry in "${GAME_REPO_PKGS[@]}"; do
      fallback=${entry#*|}
      printf '  %s (fallback %s)\n' "${entry%%|*}" "${fallback:-none: jm2 fork, LAN only}"
    done
  fi
  printf 'PLAN: flathub + %d flatpaks:\n' "${#SELECTED_FLATPAKS[@]}"
  printf '  %s\n' "${SELECTED_FLATPAKS[@]}"
  printf 'PLAN: managed files:\n'
  for entry in "${MANAGED_FILES[@]}"; do
    printf '  %s -> %s\n' "files/${entry%%|*}" "${entry#*|}"
  done
  printf 'PLAN: default browser google-chrome.desktop (/etc/xdg/gnome-mimeapps.list; your saved Firefox or unset default moves to it, another browser you picked stays)\n'
  printf 'PLAN: enable %d services:\n' "${#SELECTED_SERVICES[@]}"
  printf '  %s\n' "${SELECTED_SERVICES[@]}"
  printf 'PLAN: graphical.target default, cockpit.socket, dnf5-automatic.timer\n'
  printf 'PLAN: ClamAV: freshclam daemon + one-time DB bootstrap, clamd@scan,\n'
  printf '      notify-only on-access for ~/Downloads, /run/media mount watcher (read-only scans)\n'
  printf 'PLAN: firewalld workstation default zone (ssh, plex-remote, dhcpv6-client, mdns; reject\n'
  printf '      otherwise) + workstation-lan source zone (%s):\n' "${LAN_SOURCES[*]}"
  printf '  %s\n' "${FIREWALL_LAN_SERVICES[*]}"
  printf 'PLAN: game firewalld service definitions (opened only where the zone or the games policy names them):\n'
  printf '  %s\n' "$(game_firewall_services | paste -sd ' ')"
  printf 'PLAN: auditd with curated high-signal rules (no per-execve logging)\n'
  printf 'PLAN: AIDE baseline over /etc, /usr/local, /root (initialized once; daily check timer)\n'
  printf 'PLAN: Wazuh agent from the disabled-by-default wazuh repo%s\n' \
    "$( if [[ -n ${WAZUH_MANAGER} ]]; then printf ', configured for %s and enabled' "${WAZUH_MANAGER}"; else printf '; left disabled (pass --wazuh-manager)'; fi )"
  printf 'PLAN: Realtek USB Ethernet firmware -> %s: %s\n' "${RTL_USB_FW_DIR}" "${RTL_USB_FW[*]%%|*}"
  printf '      (SHA-256 checked; each removed once the distro ships its own .xz/.zst); dracut --regenerate-all when one changes\n'
  printf 'PLAN: GNOME defaults (local.d keyfiles above) + Freon sensors rendered for this CPU/GPU,\n'
  printf '      re-rendered at every boot by freon-sensors.service (GPU swaps)\n'
  printf '      -> %s; %s from extensions.gnome.org (%s)\n' "${FREON_SENSORS_KEYFILE}" "${DING_UUID}" \
    "$( (( NO_UPGRADE )) && echo 'missing only' || echo 'newest for this GNOME Shell')"
  printf 'PLAN: merge required extensions into a saved user enabled-extensions list;\n'
  printf '      reset a saved wallpaper equal to the distro default\n'
  if [[ ${PROFILE} == full ]]; then
    printf 'PLAN: OwnTone + Navidrome index %s (a missing one links to the XDG music directory);\n' "${MEDIA_MUSIC_DIR}"
    printf '      OwnTone library name "%%h", MemoryMax=1G drop-in; %s gain ACL search permission on HOME when they lack it\n' \
      "${MEDIA_SERVICE_USERS[*]}"
    printf 'PLAN: GNOME app-grid Games folder (every launcher in the Game category) -> %s;\n' "${GAMES_FOLDER_KEYFILE}"
    printf '      dconf update; add it to a saved user folder list and drop retired game launchers from a saved dock\n'
  fi
  printf 'PLAN: publish ~/.config/monitors.xml to GDM when present; dconf update\n'
}

CHECK_DRIFT=0
check_report() {
  printf '%-8s %s\n' "$1" "$2"
  [[ $1 != DRIFT ]] || CHECK_DRIFT=1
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

# check_file <src> <dst> [label]: CURRENT/DRIFT for one file, or a NOTE when
# only root can read it and sudo is not cached.
check_file() {
  local label=${3:-file $2} rc=0
  file_matches "$1" "$2" || rc=$?
  case ${rc} in
    0) check_report CURRENT "${label}" ;;
    1) check_report DRIFT "${label}" ;;
    *) check_report NOTE "${label}: unverified (root-only; run sudo -v first)" ;;
  esac
}

package_present() {
  rpm -q --quiet -- "$1" 2>/dev/null || rpm -q --quiet --whatprovides -- "$1" 2>/dev/null
}

# check_security_state: read-only mirror of the security steps (split out so
# tests can stub the parts that need a live system). Rendered files are
# compared against the same deterministic rendering the apply steps install.
check_security_state() {
  local unit state
  if cmp -s \
      <(render_clamd_config "${FILES}/etc/clamd.d/scan.conf" "${HOME}/Downloads") \
      /etc/clamd.d/scan.conf; then
    check_report CURRENT "file /etc/clamd.d/scan.conf (rendered)"
  else
    check_report DRIFT "file /etc/clamd.d/scan.conf (rendered)"
  fi
  check_file <(render_lan_zone "${FIREWALL_LAN_SERVICES[@]}") \
    /etc/firewalld/zones/workstation-lan.xml "file /etc/firewalld/zones/workstation-lan.xml (rendered)"
  if [[ -e ${RETIRED_GAMES_POLICY_FILE} ]]; then
    check_report DRIFT "${RETIRED_GAMES_POLICY_FILE}: invalid policy name (firewalld ignores its whole configuration); removed on apply"
  fi
  check_game_firewall_services
  for unit in clamav-freshclam.service clamd@scan.service clamav-clamonacc.service \
              clamav-media-scan.service firewalld.service auditd.service aide-check.timer \
              freon-sensors.service; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null; then
      check_report CURRENT "unit ${unit}"
    else
      check_report DRIFT "unit ${unit}"
    fi
  done
  # Audit rules: /etc/audit is root-only, so this needs cached sudo.
  if sudo -n true 2>/dev/null; then
    if sudo grep -rqE --include='*.rules' "${AUDIT_TASK_NEVER_RE}" /etc/audit/rules.d 2>/dev/null; then
      check_report DRIFT "audit rules.d: a task,never rule disables all syscall auditing"
    fi
    if audit_rules_effective; then
      check_report CURRENT "audit rules: loaded"
    else
      check_report DRIFT "audit rules: not in effect (identity rules missing or task,never loaded)"
    fi
  else
    check_report NOTE "audit rules: unverified (root-only /etc/audit; run sudo -v first)"
  fi
  if command -v getsebool >/dev/null; then
    # A failing getsebool (SELinux disabled) is a NOTE, not drift.
    state=$(getsebool antivirus_can_scan_system 2>/dev/null) || state=
    if [[ -z ${state} ]]; then
      check_report NOTE "SELinux boolean antivirus_can_scan_system: unverified (getsebool failed; SELinux disabled?)"
    elif [[ ${state} == *' --> on' ]]; then
      check_report CURRENT "SELinux boolean antivirus_can_scan_system"
    else
      check_report DRIFT "SELinux boolean antivirus_can_scan_system"
    fi
  fi
  # /var/lib/aide is root-only (0700), so an unprivileged test always fails;
  # ask sudo non-interactively and say so when it cannot answer.
  if sudo -n test -f /var/lib/aide/aide.db.gz 2>/dev/null; then
    check_report CURRENT "AIDE database"
  elif sudo -n true 2>/dev/null; then
    check_report NOTE "AIDE database: initialized on the next apply"
  else
    check_report NOTE "AIDE database: unverified (root-only /var/lib/aide; run sudo -v first)"
  fi
  if [[ -n ${WAZUH_MANAGER} ]]; then
    package_present wazuh-agent \
      && check_report CURRENT "package wazuh-agent" \
      || check_report DRIFT "package wazuh-agent"
    systemctl is-enabled --quiet wazuh-agent 2>/dev/null \
      && check_report CURRENT "unit wazuh-agent" \
      || check_report DRIFT "unit wazuh-agent"
  else
    check_report NOTE "wazuh-agent: manager not configured (pass --wazuh-manager to enable)"
  fi
}

check_state() {
  local entry pkg id unit repo repolist groups='' groups_ok=0 tool src dst status name
  local rustup=${CARGO_HOME:-${HOME}/.cargo}/bin/rustup components
  printf 'Profile: %s; mode: check (read-only)\n' "${PROFILE}"
  repolist=$(dnf -q repolist --enabled 2>/dev/null) || repolist=''
  for repo in "${SELECTED_REPOS[@]}"; do
    if awk -v repo="${repo}" 'NR > 1 && $1 == repo { found = 1 } END { exit !found }' \
        <<<"${repolist}"; then
      check_report CURRENT "repo ${repo}"
    else
      check_report DRIFT "repo ${repo}"
    fi
  done
  # -C keeps the group query on the local cache: --check never touches the network.
  if groups=$(dnf -q -C group list --installed 2>/dev/null); then groups_ok=1; fi
  for pkg in "${SELECTED_PKGS[@]}"; do
    if [[ ${pkg} == @* ]]; then
      if (( ! groups_ok )); then
        check_report NOTE "group ${pkg#@}: unverified (no local dnf cache)"
      elif awk -v id="${pkg#@}" '$1 == id { found = 1 } END { exit !found }' <<<"${groups}"; then
        check_report CURRENT "group ${pkg#@}"
      else
        check_report DRIFT "group ${pkg#@}"
      fi
    elif package_present "${pkg}"; then
      check_report CURRENT "package ${pkg}"
    else
      check_report DRIFT "package ${pkg}"
    fi
  done
  for tool in "${SELECTED_TOOLS[@]}"; do
    case ${tool} in
      navidrome|owntone) id=rpm:${tool} ;;
      # The RPM's /usr/bin/claude does not count as the native install.
      claude) id=${HOME}/.local/bin/claude ;;
      *) id=${tool} ;;
    esac
    if [[ ${tool} == owntone ]] && tool_present "${id}" \
        && ! rpm_built_for_this_release owntone; then
      check_report DRIFT "tool owntone (built for an older Fedora release)"
    elif tool_present "${id}"; then
      check_report CURRENT "tool ${tool}"
    else
      check_report DRIFT "tool ${tool}"
    fi
  done
  if [[ -x ${rustup} ]] && "${rustup}" default >/dev/null 2>&1; then
    components=$("${rustup}" component list --installed --toolchain stable 2>/dev/null) || components=''
    for id in "${RUST_COMPONENTS[@]}"; do
      if grep -q "^${id}" <<<"${components}"; then
        check_report CURRENT "rustup component ${id}"
      else
        check_report DRIFT "rustup component ${id}"
      fi
    done
  else
    check_report DRIFT "rustup stable toolchain (${rustup})"
  fi
  for pkg in "${DISTRO_RUST_PKGS[@]}"; do
    ! rpm -q --quiet -- "${pkg}" 2>/dev/null \
      || check_report DRIFT "distro package ${pkg}: installed (purged in favor of rustup)"
  done
  ! rpm -q --quiet claude-code 2>/dev/null \
    || check_report DRIFT "package claude-code: installed (replaced by the native install)"
  [[ ! -e ${LEGACY_CLAUDE_REPO} ]] \
    || check_report DRIFT "file ${LEGACY_CLAUDE_REPO}: present (retired)"
  [[ ! -e ${HOME}/.local/bin/opencode && ! -L ${HOME}/.local/bin/opencode ]] \
    || check_report DRIFT "${HOME}/.local/bin/opencode: present (OpenCode is replaced by Crush)"
  while read -r _ dst; do
    check_report DRIFT "${dst}: native OpenCode install (replaced by Crush)"
  done < <(native_opencode_leftovers "${HOME}")
  ! rpm -qa --qf '%{NAME}\n' 2>/dev/null | grep -Eiq '^opencode(-desktop)?$' \
    || check_report DRIFT "OpenCode package: installed (replaced by Crush)"
  while read -r dst; do
    check_report DRIFT "goose: ${dst} installed (goose is retired)"
  done < <(goose_leftovers "${HOME}")
  ! rpm -q --quiet lutris 2>/dev/null \
    || check_report DRIFT "package lutris: installed (Lutris is retired)"
  while read -r id; do
    check_report DRIFT "package ${id}: installed (Node.js/npm is retired)"
  done < <(installed_nodejs_fedora)
  ! rpm -q --quiet protobuf3-c 2>/dev/null \
    || check_report DRIFT "package protobuf3-c: installed (obsoletes protobuf-c; swapped back)"
  while read -r id; do
    check_report DRIFT "package ${id}: installed (replaced by RPM Fusion ffmpeg)"
  done < <(installed_ffmpeg_free)
  for id in "${SELECTED_FLATPAKS[@]}"; do
    if flatpak info --system "${id}" >/dev/null 2>&1; then
      check_report CURRENT "flatpak ${id}"
    else
      check_report DRIFT "flatpak ${id}"
    fi
  done
  for entry in "${GAME_REPO_PKGS[@]}"; do
    pkg=${entry%%|*} id=${entry#*|}
    if rpm -q --quiet -- "${pkg}" 2>/dev/null; then
      check_report CURRENT "package ${pkg} (game-packages)"
      [[ -z ${id} ]] || ! flatpak info --system "${id}" >/dev/null 2>&1 \
        || check_report DRIFT "flatpak ${id}: still installed beside its game-packages RPM"
    elif [[ -n ${id} ]] && flatpak info --system "${id}" >/dev/null 2>&1; then
      check_report NOTE "flatpak ${id}: fallback for game-packages ${pkg} (replaced on a run that reaches the LAN)"
    else
      check_report DRIFT "package ${pkg} (game-packages): not installed"
    fi
  done
  for id in "${GAME_REPO_RETIRED_FLATPAKS[@]}"; do
    (( ${#GAME_REPO_PKGS[@]} )) || break
    ! flatpak info --system "${id}" >/dev/null 2>&1 \
      || check_report DRIFT "flatpak ${id}: upstream build, replaced by jm2's fork from game-packages"
  done
  for entry in "${MANAGED_FILES[@]}"; do
    src=${FILES}/${entry%%|*} dst=${entry#*|}
    check_file "${src}" "${dst}"
  done
  for entry in "${RTL_USB_FW[@]}"; do
    name=${entry%%|*}
    if rtl_usb_fw_current "${name}" "${entry#*|}"; then
      check_report CURRENT "Realtek USB firmware $(rtl_usb_fw_distro "${name}" || printf '%s' "${RTL_USB_FW_DIR}/${name}")"
    else
      check_report DRIFT "Realtek USB firmware ${RTL_USB_FW_DIR}/${name}: missing, different, or superseded by the distro's copy"
    fi
  done
  status=$(default_browser_status)
  [[ -z ${status} ]] || check_report "${status%% *}" "${status#* }"
  if freon_sensors_current; then
    check_report CURRENT "file ${FREON_SENSORS_KEYFILE} (rendered)"
  else
    check_report DRIFT "file ${FREON_SENSORS_KEYFILE} (rendered)"
  fi
  if [[ ${PROFILE} == full ]]; then
    if games_folder_current; then
      check_report CURRENT "file ${GAMES_FOLDER_KEYFILE} (rendered)"
    else
      check_report DRIFT "file ${GAMES_FOLDER_KEYFILE} (rendered)"
    fi
    check_media_state
  fi
  if [[ -n $(ding_installed_version) ]]; then
    check_report CURRENT "extension ${DING_UUID} $(ding_installed_version)"
  else
    check_report DRIFT "extension ${DING_UUID}: not installed under ${DING_DIR%/*}"
  fi
  if rpm -q --quiet "${VENDOR_REPOS_PKG}"; then
    check_report CURRENT "package ${VENDOR_REPOS_PKG} (Chrome/Steam repository definitions)"
  else
    check_report DRIFT "package ${VENDOR_REPOS_PKG} (Chrome/Steam repository definitions)"
  fi
  for dst in "${VENDOR_REPO_DUPLICATES[@]}"; do
    ! vendor_repo_duplicate "${dst}" \
      || check_report DRIFT "file ${dst}: duplicates ${VENDOR_REPO_DIR}/${dst##*/} (dnf5 rejects the repository ID twice)"
  done
  for dst in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt; do
    if [[ -L ${dst} && $(readlink -- "${dst}") == "${CA_BUNDLE}" ]]; then
      check_report CURRENT "symlink ${dst}"
    else
      check_report DRIFT "symlink ${dst}"
    fi
  done
  for unit in "${SELECTED_SERVICES[@]}" cockpit.socket dnf5-automatic.timer; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null; then
      check_report CURRENT "unit ${unit}"
    else
      check_report DRIFT "unit ${unit}"
    fi
  done
  if [[ $(systemctl get-default 2>/dev/null) == graphical.target ]]; then
    check_report CURRENT "default target graphical.target"
  else
    check_report DRIFT "default target graphical.target"
  fi
  check_security_state
  if (( CHECK_DRIFT )); then
    printf 'Result: drift found\n'
    return 2
  fi
  printf 'Result: converged\n'
}

if [[ ${PROFILE} == games || ${PROFILE} == big-games || ${PROFILE} == games-repo ]]; then
  if [[ ${MODE} == dry-run ]]; then
    if [[ ${PROFILE} != games-repo ]]; then print_games_plan; else print_games_repo_plan; fi
    exit 0
  fi
  [[ ${EUID} -ne 0 ]] || die "Run as your normal user, not root (sudo is used where needed)."
  [[ -f /etc/fedora-release ]] || die "This script is for Fedora."
  [[ -d ${FILES} ]] || die "Payload directory not found: ${FILES}"
  [[ ${PROFILE} == games-repo || -r ${SELECT_GAMES_AWK} ]] || die "Game selector not found: ${SELECT_GAMES_AWK}"
  command -v dnf >/dev/null || die "dnf is required."
  command -v rpm >/dev/null || die "rpm is required."
  if [[ ${MODE} == check ]]; then
    check_status=0
    if [[ ${PROFILE} != games-repo ]]; then
      run_games_check || check_status=$?
    else
      run_games_repo_check || check_status=$?
    fi
    exit "${check_status}"
  fi
  command -v sudo >/dev/null || die "sudo is required."
  FEDORA_VERSION=$(rpm -E %fedora)
  DNF_VERSION_OUTPUT=$(dnf --version 2>/dev/null) || die "could not query the DNF version"
  [[ ${DNF_VERSION_OUTPUT} == dnf5\ version* ]] || die "DNF5 is required."
  WORK_DIR=$(mktemp -d)
  cleanup() {
    [[ -z ${GAMES_SUDO_KEEPALIVE} ]] || kill "${GAMES_SUDO_KEEPALIVE}" 2>/dev/null || true
    rm -rf "${WORK_DIR}"
  }
  trap cleanup EXIT
  if [[ ${PROFILE} != games-repo ]]; then run_games_apply; else run_games_repo_apply; fi
  exit 0
fi

select_profile
if [[ ${MODE} == dry-run ]]; then
  print_plan
  exit 0
fi

#--- Preflight --------------------------------------------------------------
[[ ${EUID} -ne 0 ]] || die "Run as your normal user, not root (sudo is used where needed)."
[[ -f /etc/fedora-release ]] || die "This script is for Fedora."
[[ -d ${FILES} ]] || die "Payload directory not found: ${FILES}"
# Freon's sensor renderer, shared with freon-sensors.service.
# shellcheck source=files/usr/local/libexec/freon-sensors
source "${FILES}/usr/local/libexec/freon-sensors" || die "could not load ${FILES}/usr/local/libexec/freon-sensors"
if [[ ${MODE} == check ]]; then
  command -v rpm >/dev/null || die "rpm is required."
  check_status=0
  check_state || check_status=$?
  exit "${check_status}"
fi
command -v sudo >/dev/null || die "sudo is required."
command -v dnf  >/dev/null || die "dnf is required."
command -v sha256sum >/dev/null || die "sha256sum is required."
FEDORA_VERSION=$(rpm -E %fedora)
[[ ${FEDORA_VERSION} =~ ^[0-9]+$ ]] || die "could not determine the Fedora release number"
(( FEDORA_VERSION >= FEDORA_MIN_VERSION )) \
  || die "Fedora ${FEDORA_MIN_VERSION}+ is required (found ${FEDORA_VERSION})."
RPMFUSION_FREE_URL=${RPMFUSION_FREE_URL_BASE}${FEDORA_VERSION}.noarch.rpm
RPMFUSION_NONFREE_URL=${RPMFUSION_NONFREE_URL_BASE}${FEDORA_VERSION}.noarch.rpm
DNF_VERSION_OUTPUT=$(dnf --version 2>/dev/null) || die "could not query the DNF version"
[[ ${DNF_VERSION_OUTPUT} == dnf5\ version* ]] || die "DNF5 is required."
if (( IS_X86_64 )); then X86_64_EXTRAS=on; else X86_64_EXTRAS=off; fi
case ${ARCH} in
  x86_64)
    SPEEDTEST_ARCHIVE_SHA256=${SPEEDTEST_ARCHIVE_SHA256_X86_64}
    SPEEDTEST_BINARY_SHA256=${SPEEDTEST_BINARY_SHA256_X86_64}
    ANTIGRAVITY_DESKTOP_MANIFEST_URL=${ANTIGRAVITY_DESKTOP_MANIFEST_BASE}/latest-x64-linux.yml
    ANTIGRAVITY_DESKTOP_URL_SUFFIX=/linux-x64/Antigravity.AppImage
    ANTIGRAVITY_CLI_MANIFEST_URL=${ANTIGRAVITY_CLI_MANIFEST_BASE}/linux_amd64.json
    ANTIGRAVITY_CLI_URL_SUFFIX=/linux-x64/cli_linux_x64.tar.gz
    ZED_ARCH=x86_64
    NAVIDROME_ARCH=amd64
    ;;
  aarch64)
    SPEEDTEST_ARCHIVE_SHA256=${SPEEDTEST_ARCHIVE_SHA256_AARCH64}
    SPEEDTEST_BINARY_SHA256=${SPEEDTEST_BINARY_SHA256_AARCH64}
    ANTIGRAVITY_DESKTOP_MANIFEST_URL=${ANTIGRAVITY_DESKTOP_MANIFEST_BASE}/latest-arm64-linux-arm64.yml
    ANTIGRAVITY_DESKTOP_URL_SUFFIX=/linux-arm/Antigravity.AppImage
    ANTIGRAVITY_CLI_MANIFEST_URL=${ANTIGRAVITY_CLI_MANIFEST_BASE}/linux_arm64.json
    ANTIGRAVITY_CLI_URL_SUFFIX=/linux-arm/cli_linux_arm64.tar.gz
    ZED_ARCH=aarch64
    NAVIDROME_ARCH=arm64
    ;;
  *)
    die "Antigravity, Codex, and Zed support only x86_64 and aarch64 (found ${ARCH})."
    ;;
esac
log "Fedora ${FEDORA_VERSION} on ${ARCH} (profile: ${PROFILE}; x86_64-only extras: ${X86_64_EXTRAS}$( (( NO_UPGRADE )) && echo '; --no-upgrade'))"

WORK_DIR=$(mktemp -d)
SUDO_KEEPALIVE=
cleanup() {
  [[ -z ${SUDO_KEEPALIVE} ]] || kill "${SUDO_KEEPALIVE}" 2>/dev/null || true
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

log "Authenticating sudo (kept alive for the rest of the run)"
sudo -v || die "sudo authentication failed"
# Detached from stdout/stderr so a lingering sleep never holds a pipe open
# (./setup ... | tee log) after the script has finished
( while kill -0 "$$" 2>/dev/null; do sudo -n true || true; sleep 50; done ) >/dev/null 2>&1 &
SUDO_KEEPALIVE=$!

log "Fedora mirror"
apply_rcac_mirror

# copr and config-manager live in dnf5-plugins; gpg verifies published key
# fingerprints. Fedora Minimal normally supplies curl-minimal, but bootstrap it
# explicitly if an even smaller starting package set omitted the curl command.
REPO_PREREQS=()
if ! dnf copr --help &>/dev/null || ! dnf config-manager --help &>/dev/null; then
  REPO_PREREQS+=(dnf5-plugins)
fi
command -v gpg >/dev/null || REPO_PREREQS+=(gnupg2)
command -v curl >/dev/null || REPO_PREREQS+=(curl-minimal)
if (( ${#REPO_PREREQS[@]} )); then
  log "Installing repository prerequisites: ${REPO_PREREQS[*]}"
  sudo dnf -y install "${REPO_PREREQS[@]}"
fi

#--- 1. Repositories --------------------------------------------------------
log "Repositories"
remove_legacy_antigravity_repo
remove_legacy_antigravity_rpm
remove_legacy_antigravity_settings
remove_replaced_vscodium_fedora
remove_legacy_claude_repo
import_rpm_key "${MICROSOFT_KEY_URL}" gpgsecurity@microsoft.com \
  "${MICROSOFT_KEY_FINGERPRINT}" "${MICROSOFT_KEY_FILE}"
put_file -s "${FILES}/etc/yum.repos.d/vscode.repo" /etc/yum.repos.d/vscode.repo
dnf_repo_enabled code || die "the Microsoft VS Code repository is not enabled"

for copr in "${COPRS[@]}"; do
  repo_id="copr:copr.fedorainfracloud.org:${copr/\//:}"
  if dnf_repo_enabled "${repo_id}"; then
    note "copr ${copr}: enabled"
  else
    sudo dnf copr enable -y "${copr}"
    dnf_repo_enabled "${repo_id}" || die "copr ${copr} was not enabled successfully"
    note "copr ${copr}: enabled now"
  fi
done

if rpm -q --quiet rpmfusion-free-release rpmfusion-nonfree-release; then
  note "RPM Fusion free + nonfree: installed"
else
  sudo dnf -y install "${RPMFUSION_FREE_URL}" "${RPMFUSION_NONFREE_URL}"
  note "RPM Fusion free + nonfree: installed now"
fi

#--- 2. CA bundle paths -----------------------------------------------------
log "CA bundle symlinks"
ensure_symlink -s "${CA_BUNDLE}" /etc/ssl/certs/ca-certificates.crt
ensure_symlink -s "${CA_BUNDLE}" /etc/pki/tls/certs/ca-bundle.crt

#--- 1b. Repositories, continued -------------------------------------------
log "Repositories (Chrome, Charm, x86_64 extras, Microsoft, full-profile Steam/Plex, sing-box)"
# Chrome (and below, Steam) are Fedora's own disabled definitions, enabled by
# override drop-ins; see VENDOR_REPO_DIR. An override cannot create a
# repository, so the package shipping the definitions comes first.
if rpm -q --quiet "${VENDOR_REPOS_PKG}"; then
  note "${VENDOR_REPOS_PKG}: installed"
else
  sudo dnf -y install "${VENDOR_REPOS_PKG}"
  note "${VENDOR_REPOS_PKG}: installed now"
fi
retire_vendor_repo_duplicates
put_file -s "${FILES}/etc/dnf/repos.override.d/80-google-chrome.repo" /etc/dnf/repos.override.d/80-google-chrome.repo
import_rpm_key "${GOOGLE_KEY_URL}" linux-packages-keymaster@google.com
dnf_repo_enabled google-chrome || die "the Google Chrome repository is not enabled"
# Charm's signed repository is its documented Fedora channel for Crush.
put_file -s "${FILES}/etc/yum.repos.d/charm.repo" /etc/yum.repos.d/charm.repo
import_rpm_key "${CHARM_KEY_URL}" Charm
dnf_repo_enabled charm || die "the Charm repository is not enabled"
if (( IS_X86_64 )); then
  put_file -s "${FILES}/etc/yum.repos.d/microsoft-prod.repo" /etc/yum.repos.d/microsoft-prod.repo
fi
if (( IS_X86_64 )) && [[ ${PROFILE} == full ]]; then
  put_file -s "${FILES}/etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo" \
    /etc/dnf/repos.override.d/80-rpmfusion-nonfree-steam.repo
  dnf_repo_enabled rpmfusion-nonfree-steam \
    || die "the RPM Fusion Steam repository is not enabled"
  # Plex publishes x86_64 RPMs only; the key signs both metadata and packages.
  import_rpm_key "${PLEX_KEY_URL}" "Plex Inc." \
    "${PLEX_KEY_FINGERPRINT}" "${PLEX_KEY_FILE}"
  put_file -s "${FILES}/etc/yum.repos.d/plex.repo" /etc/yum.repos.d/plex.repo
  dnf_repo_enabled PlexTv || die "the Plex Media Server repository is not enabled"
fi
if [[ ${PROFILE} == full ]]; then
  ensure_game_packages_repo
fi
# sing-box: modern multi-protocol proxy (shadowsocks incl. 2022 ciphers).
# Reconcile enabled state rather than treating any file as sufficient.
if dnf_repo_enabled sing-box; then
  note "${SINGBOX_REPO_FILE}: enabled"
else
  if [[ -f ${SINGBOX_REPO_FILE} ]]; then
    sudo dnf config-manager setopt sing-box.enabled=1
  else
    sudo dnf config-manager addrepo --from-repofile="${SINGBOX_REPO_URL}"
  fi
  dnf_repo_enabled sing-box || die "sing-box repository was not enabled successfully"
  note "${SINGBOX_REPO_FILE}: enabled now"
fi

# Wazuh agent repository. Deliberately enabled=0 (see files/etc/yum.repos.d/
# wazuh.repo): an agent newer than its manager cannot connect, and Wazuh's own
# documentation recommends keeping the repository disabled so the agent only
# moves when the manager does. The install step below uses --enablerepo.
import_rpm_key "${WAZUH_KEY_URL}" 'Wazuh.com' \
  "${WAZUH_KEY_FINGERPRINT}" "${WAZUH_KEY_FILE}"
put_file -s "${FILES}/etc/yum.repos.d/wazuh.repo" /etc/yum.repos.d/wazuh.repo

#--- 3. Packages ------------------------------------------------------------
# Before any upgrade: Fedora 45's protobuf3-c would otherwise obsolete
# protobuf-c again and make protobuf-c-devel uninstallable.
log "protobuf-c (Fedora 45 protobuf3-c obsolete workaround)"
put_file -s "${FILES}/etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf" \
  /etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf
restore_protobuf_c

# RPM Fusion (enabled above) must be in place; ffmpeg-devel is in the package set.
log "FFmpeg (RPM Fusion full build in place of ffmpeg-free)"
use_rpmfusion_ffmpeg

# Before the upgrade, so retired Lutris and Node.js/npm are not updated first.
log "Lutris retirement"
remove_lutris_fedora

log "Node.js/npm retirement"
remove_nodejs_fedora

if (( NO_UPGRADE )); then
  log "Skipping DNF package updates (--no-upgrade)"
else
  log "Applying all available DNF package updates"
  sudo dnf -y upgrade --refresh
fi

log "Package set (${PROFILE}: ${#SELECTED_PKGS[@]} entries)"
# DNF handles installed packages and partially installed groups itself. Keep
# queries/transactions in the same root cache, with prompts answered and output
# visible: an unprivileged, captured `group list` can wait on unseen key prompts.
sudo dnf -y install "${SELECTED_PKGS[@]}"
locale -a | grep -Fxi 'en_US.utf8' >/dev/null \
  || die "glibc-langpack-en was installed, but the en_US.UTF-8 locale is unavailable"
for required_command in base64 git jq od sha512sum; do
  command -v "${required_command}" >/dev/null \
    || die "release resolution requires ${required_command}"
done

if [[ ${PROFILE} == full ]]; then
  log "Navidrome (verified official release RPM)"
  keep_installed rpm:navidrome || install_navidrome

  log "OwnTone (verified upstream release, built as an RPM)"
  keep_installed rpm:owntone || install_owntone
fi

#--- 4. Native developer tools ---------------------------------------------
if [[ ${ARCH} == aarch64 ]]; then
  log "PowerShell (verified native ARM64 release)"
  keep_installed pwsh || install_powershell_arm64
fi
# --no-upgrade resolves upstream releases only when a tool is still missing.
if (( ! NO_UPGRADE )) || ! tool_present antigravity || ! tool_present agy \
    || ! tool_present zed; then
  log "Resolving latest verified native developer-tool releases"
  resolve_native_tool_releases
fi

log "Antigravity 2.0+ desktop + CLI"
keep_installed antigravity || install_antigravity_desktop
keep_installed agy || install_antigravity_cli

# Crush, which replaces both, is a package from Charm's signed repository
# (step 3).
log "OpenCode retirement (replaced by Crush)"
remove_legacy_opencode_fedora
log "goose retirement (CLI and Desktop)"
remove_goose_fedora

# OpenAI's supported standalone installer resolves the current native release
# and validates its published checksums before activating it under ~/.local.
log "Codex CLI (official standalone release)"
keep_installed codex || install_codex_cli

# Anthropic's native install updates itself in the background; the RPM it
# replaces is removed only after the native command is in place.
log "Claude Code (official native release)"
if (( NO_UPGRADE )) && [[ -x ${HOME}/.local/bin/claude ]]; then
  note "claude: installed; kept at its current version (--no-upgrade)"
else
  install_claude_cli
fi
remove_legacy_claude_rpm

# Fedora has no first-party Zed RPM. Install Zed's official release archive
# only after checking the digest published with the immutable GitHub asset.
log "Zed (verified official native release)"
keep_installed zed || install_zed

for command_name in agy antigravity carryout claude code codex crossdock crush zed; do
  PATH="${HOME}/.local/bin:${PATH}" command -v "${command_name}" >/dev/null \
    || die "expected workstation command is unavailable: ${command_name}"
done

#--- 5. Rust (rustup only) --------------------------------------------------
log "Rust via rustup (stable + ${RUST_COMPONENTS[*]})"
purge_distro_rust
install_rustup_toolchain

#--- 6. speedtest CLI -------------------------------------------------------
log "Ookla speedtest CLI"
if [[ -z ${SPEEDTEST_ARCHIVE_SHA256} ]]; then
  warn "Ookla publishes no ${ARCH} archive; skipping speedtest CLI"
else
  speedtest_dest=${HOME}/.local/bin/speedtest
  speedtest_current_sha=
  if [[ -f ${speedtest_dest} ]]; then
    speedtest_current_sha=$(sha256sum -- "${speedtest_dest}") \
      || die "could not hash ${speedtest_dest}"
    speedtest_current_sha=${speedtest_current_sha%% *}
  fi
  if [[ ${speedtest_current_sha} == "${SPEEDTEST_BINARY_SHA256}" \
        && -x ${speedtest_dest} ]]; then
    note "${SPEEDTEST_VERSION}: present and checksum verified"
  else
    curl -fsSL -o "${WORK_DIR}/speedtest.tgz" \
      "https://install.speedtest.net/app/cli/ookla-speedtest-${SPEEDTEST_VERSION}-linux-${ARCH}.tgz"
    speedtest_archive_sha=$(sha256sum -- "${WORK_DIR}/speedtest.tgz") \
      || die "could not hash the speedtest archive"
    speedtest_archive_sha=${speedtest_archive_sha%% *}
    [[ ${speedtest_archive_sha} == "${SPEEDTEST_ARCHIVE_SHA256}" ]] \
      || die "speedtest archive checksum mismatch for ${ARCH}"
    mkdir -p "${WORK_DIR}/speedtest"
    tar xzf "${WORK_DIR}/speedtest.tgz" -C "${WORK_DIR}/speedtest" speedtest
    speedtest_binary_sha=$(sha256sum -- "${WORK_DIR}/speedtest/speedtest") \
      || die "could not hash the extracted speedtest binary"
    speedtest_binary_sha=${speedtest_binary_sha%% *}
    [[ ${speedtest_binary_sha} == "${SPEEDTEST_BINARY_SHA256}" ]] \
      || die "extracted speedtest binary checksum mismatch for ${ARCH}"
    put_file "${WORK_DIR}/speedtest/speedtest" "${speedtest_dest}" 0755
    note "installed checksum-verified ${SPEEDTEST_VERSION} to ~/.local/bin/speedtest"
  fi
fi

#--- 7. Flatpaks ------------------------------------------------------------
log "Flatpaks"
sudo flatpak remote-add --if-not-exists --system flathub https://flathub.org/repo/flathub.flatpakrepo
flatpak_install "${SELECTED_FLATPAKS[@]}"
if (( NO_UPGRADE )); then
  note "Flatpak updates skipped (--no-upgrade)"
else
  sudo flatpak update -y --system --noninteractive
  note "all installed system Flatpaks checked for updates"
fi

if [[ ${PROFILE} == full ]]; then
  log "Games from game-packages (LAN; Flatpak fallback off the LAN)"
  install_game_repo_pkgs
fi

#--- 8. Dotfiles and system config ------------------------------------------
log "Dotfiles"
put_file "${FILES}/bashrc" "${HOME}/.bashrc"
put_file "${FILES}/vimrc"  "${HOME}/.vimrc"

log "System config"
put_file -s "${FILES}/etc/locale.conf" /etc/locale.conf
put_file -s "${FILES}/etc/sysctl.d/99-inotify.conf" /etc/sysctl.d/99-inotify.conf
if (( PUT_FILE_CHANGED )); then
  sudo sysctl -q -p /etc/sysctl.d/99-inotify.conf
fi
put_file -s "${FILES}/etc/systemd/zram-generator.conf" /etc/systemd/zram-generator.conf
# The Arch-style colour prompt, hooked in through profile.d on Fedora
put_file -s "${FILES}/etc/bash.bashrc" /etc/profile.d/01-arch-prompt.sh

log "Realtek USB Ethernet firmware (RTL8157, RTL8159)"
apply_rtl_usb_firmware
if (( RTL_USB_FW_CHANGED )); then
  # dracut includes the firmware of the modules it packs, so an initramfs
  # that carries r8152 picks the change up.
  sudo dracut --force --regenerate-all || die "dracut failed to regenerate the initramfs images"
  note "initramfs images regenerated"
fi

#--- 9. Services ------------------------------------------------------------
# Enabled only, not started: they come up on the next boot (starting gdm
# from inside a session would tear that session down)
log "Services"
for unit in "${SELECTED_SERVICES[@]}"; do
  enable_unit "${unit}"
done
# rasdaemon (ECC/MCE/PCIe error logging) is safe to start now, so hardware
# errors are recorded from this run on rather than only after the next boot.
if systemctl is-active --quiet rasdaemon.service; then
  note "rasdaemon.service: running"
elif sudo systemctl start rasdaemon.service; then
  note "rasdaemon.service: started"
else
  warn "rasdaemon.service did not start; it is enabled and comes up on the next boot"
fi
if [[ $(systemctl get-default) == graphical.target ]]; then
  note "default target: graphical.target"
else
  sudo systemctl set-default graphical.target
  note "default target: graphical.target (set now)"
fi

if [[ ${PROFILE} == full ]]; then
  log "Media servers (OwnTone + Navidrome library ${MEDIA_MUSIC_DIR}, OwnTone memory limit)"
  configure_media_servers
fi

# Socket activation makes Cockpit available without starting a desktop session.
log "Cockpit (https://localhost:9090)"
sudo systemctl enable --now cockpit.socket

log "Automatic OS updates (apply updates, reboot when needed)"
put_file -s "${FILES}/etc/dnf/automatic.conf" /etc/dnf/automatic.conf
sudo systemctl enable --now dnf5-automatic.timer

#--- 10. ClamAV --------------------------------------------------------------
# Light footprint by design: realtime coverage for ~/Downloads (where browser
# downloads land) plus newly mounted removable media, not all of /home.
# Everything is notify-only; nothing is ever blocked or quarantined
# automatically.
log "ClamAV (freshclam, clamd@scan, Downloads on-access, media scan)"
CLAMD_CONF_CHANGED=0
CLAMONACC_CONF_CHANGED=0
SYSTEMD_RELOAD=0
render_clamd_config "${FILES}/etc/clamd.d/scan.conf" "${HOME}/Downloads" \
  >"${WORK_DIR}/clamd-scan.conf"
put_file -s "${WORK_DIR}/clamd-scan.conf" /etc/clamd.d/scan.conf
(( PUT_FILE_CHANGED )) && CLAMD_CONF_CHANGED=1
put_file -s "${FILES}/etc/systemd/system/clamav-clamonacc.service.d/50-fedora-workstation.conf" /etc/systemd/system/clamav-clamonacc.service.d/50-fedora-workstation.conf
(( PUT_FILE_CHANGED )) && CLAMONACC_CONF_CHANGED=1 SYSTEMD_RELOAD=1
MEDIA_SCAN_CHANGED=0
put_file -s "${FILES}/usr/local/libexec/clamav-media-scan" \
  /usr/local/libexec/clamav-media-scan 0755
(( PUT_FILE_CHANGED )) && MEDIA_SCAN_CHANGED=1
put_file -s "${FILES}/etc/systemd/system/clamav-media-scan.service" \
  /etc/systemd/system/clamav-media-scan.service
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
ensure_antivirus_selinux_boolean
# The DB bootstrap must precede the clamd start: clamd@scan blocks in its
# start job until the database is loaded, and with no database it fails.
bootstrap_clamav_db /var/lib/clamav
enable_unit clamav-freshclam.service
enable_unit clamd@scan.service
enable_unit clamav-clamonacc.service
ensure_started_unit clamav-freshclam.service 0
# Restarting clamd propagates a stop to clamonacc (Requires=), so clamonacc is
# only restarted here when its own drop-in changed; otherwise the start below
# converges it after a clamd restart - no double restart.
ensure_started_unit clamd@scan.service "${CLAMD_CONF_CHANGED}"
ensure_started_unit clamav-clamonacc.service "${CLAMONACC_CONF_CHANGED}"
enable_unit clamav-media-scan.service
ensure_started_unit clamav-media-scan.service "${MEDIA_SCAN_CHANGED}"

#--- 11. Firewall ------------------------------------------------------------
# See the zone files under files/etc/firewalld/ for the policy. libvirt and
# podman manage their own zones (libvirt/trusted on virbr0/podman*) and are
# deliberately left alone.
log "Firewall (firewalld: workstation default + workstation-lan source zone)"
FIREWALL_CHANGED=0
retire_invalid_games_policy
put_file -s "${FILES}/etc/firewalld/zones/workstation.xml" \
  /etc/firewalld/zones/workstation.xml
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
# Fedora Workstation ships the permissive FedoraWorkstation zone
# (1025-65535/tcp open) as the effective default; move every interface that
# landed in a stock general-purpose zone into workstation so the reject policy
# actually covers them. Virtualization/container interfaces stay put.
STOCK_ZONES='FedoraWorkstation block dmz drop external home internal public trusted work'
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

#--- 12. auditd --------------------------------------------------------------
log "auditd (curated high-signal rules)"
AUDIT_RULES_CHANGED=0
put_file -s "${FILES}/etc/audit/rules.d/50-workstation.rules" \
  /etc/audit/rules.d/50-workstation.rules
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

#--- 13. AIDE ----------------------------------------------------------------
log "AIDE (configuration integrity baseline)"
AIDE_UNIT_CHANGED=0
put_file -s "${FILES}/etc/aide.conf" /etc/aide.conf
put_file -s "${FILES}/etc/systemd/system/aide-check.service" \
  /etc/systemd/system/aide-check.service
(( PUT_FILE_CHANGED )) && AIDE_UNIT_CHANGED=1
put_file -s "${FILES}/etc/systemd/system/aide-check.timer" \
  /etc/systemd/system/aide-check.timer
(( PUT_FILE_CHANGED )) && AIDE_UNIT_CHANGED=1
(( AIDE_UNIT_CHANGED )) && sudo systemctl daemon-reload
# /var/lib/aide is root-only (0700): every existence test goes through sudo.
if ! sudo test -f /var/lib/aide/aide.db.gz; then
  # One-time baseline. Deliberately not re-run after updates: see the scope
  # rationale in files/etc/aide.conf (rpm -Va covers packaged files).
  sudo aide --init || die "could not initialize the AIDE database"
  sudo test -f /var/lib/aide/aide.db.new.gz \
    || die "aide --init did not produce /var/lib/aide/aide.db.new.gz"
  sudo mv /var/lib/aide/aide.db.new.gz /var/lib/aide/aide.db.gz \
    || die "could not activate the AIDE database"
  if command -v restorecon >/dev/null; then
    sudo restorecon /var/lib/aide/aide.db.gz \
      || die "could not restore the SELinux label on the AIDE database"
  fi
  note "AIDE database initialized (configuration scope)"
else
  note "AIDE database: present"
fi
sudo systemctl enable --now aide-check.timer
systemctl is-active --quiet aide-check.timer \
  || die "aide-check.timer did not become active"

#--- 14. Wazuh agent ---------------------------------------------------------
log "Wazuh agent (client only)"
if ! rpm -q --quiet wazuh-agent 2>/dev/null; then
  # The repository is disabled by default (version pinning; see 1b), so the
  # agent is pulled in explicitly. wazuh-agent publishes x86_64 and aarch64
  # RPMs, so both Fedora architectures install it.
  sudo dnf -y --enablerepo=wazuh install wazuh-agent \
    || die "could not install wazuh-agent from the (pinned) Wazuh repository"
  rpm -q --quiet wazuh-agent || die "wazuh-agent did not install"
  note "wazuh-agent installed"
else
  note "wazuh-agent: installed"
fi
if [[ -n ${WAZUH_MANAGER} ]]; then
  configure_wazuh_agent
  wazuh_service_action
else
  wazuh_service_action
fi

#--- 15. GNOME desktop and GDM ----------------------------------------------
log "GNOME desktop defaults"
DCONF_CHANGED=0
put_file -s "${FILES}/etc/dconf/db/local.d/00-workstation" /etc/dconf/db/local.d/00-workstation
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
put_file -s "${FILES}/etc/xdg/gnome-mimeapps.list" /etc/xdg/gnome-mimeapps.list
put_file -s "${FILES}/etc/dconf/db/local.d/10-shell-fedora" /etc/dconf/db/local.d/10-shell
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
install_ding_extension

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
  sudo restorecon -R /etc/dconf || die "failed to restore SELinux labels under /etc/dconf"
  note "dconf databases updated"
fi
# After dconf update, so the reset wallpaper falls through to the new default.
# Fedora's background-logo (its watermark over the wallpaper) is dropped from
# a saved list too: it belongs with Fedora's wallpaper, which is replaced.
reconcile_user_gnome background-logo@fedorahosted.org \
  apps-menu@gnome-shell-extensions.gcampax.github.com \
  places-menu@gnome-shell-extensions.gcampax.github.com \
  appindicatorsupport@rgcjonas.gmail.com dash-to-dock@micxgx.gmail.com \
  freon@UshakovVasilii_Github.yahoo.com \
  system-monitor@gnome-shell-extensions.gcampax.github.com "${DING_UUID}"
reconcile_default_browser
log "Done. Newly enabled services, zram and the default target take effect on the next boot."
