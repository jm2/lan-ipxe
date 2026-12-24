#!/usr/bin/env bash
#
# Idempotent Debian workstation setup: the Debian counterpart of
# setup-fedora-workstation.sh. Targets Debian 13 (trixie) and later on amd64
# and arm64, on bare metal or an ordinary VM, and inside the Debian guests
# Google offers, which are the reason this port exists:
#   crostini  ChromeOS's Linux development environment (Baguette, the
#             container-less VM new installs get from ChromeOS 147, runs
#             Debian 13; older LXD "penguin" containers stay on Debian 12)
#   android   the Android "Linux Terminal" (AVF) and Googlebook OS, whose Linux
#             is the same Terminal-app Debian VM on pKVM
# Detected automatically (--guest overrides). In a guest the host owns the
# kernel, firmware, display, audio, network, firewall, boot and host taskbar/
# Shelf pinning, so only the portable part runs: repositories, developer
# packages, editors, agents, Rust, Flatpaks, dotfiles and Wazuh. An Android/
# Googlebook guest is trimmed further for its ~4 GiB RAM VM and Android host:
# host-duplicated desktop apps (Antigravity Desktop, Chrome, Chromium), USB/L2
# tools and background unattended-upgrades are skipped (agy CLI stays), tool
# caches are pointed at local ext4 ($HOME/.cache) away from virtiofs,
# Weston panel launchers are rendered into ~/.config/weston.ini, and on
# linux_vm_manager guests the 3-minute networkd/resolved sleep watchdogs are
# disabled with FallbackDNS configured (and cloud-init/netplan DHCP is
# disabled only when en* is host-configured statically rather than via DHCP)
# so host sleep cannot wipe IPv4, DNS or forwarded SSH. On amd64 everywhere,
# Google's official stable Android SDK Platform-Tools (adb/fastboot) replace
# Debian's distro packages. Debian 12 (bookworm) is refused with a pointer to
# a Debian 13 guest.
#
# Run as your normal user - NOT root - from any directory: the config payloads
# are resolved relative to this script (files/). Privileged steps go through
# sudo (one password prompt; the timestamp is kept alive for the whole run).
#
# Profiles (--profile, default core):
#   core  every developer toolchain, -dev library, editor, agent and browser;
#         on bare metal also the GNOME desktop, Cockpit (including
#         machines/podman) and the security stack
#   full  bare metal only: core plus games (Steam and its i386 libraries on
#         amd64, the io.jor.* Flatpaks) and media extras (Navidrome, OwnTone,
#         Plex, Rhythmbox, Brasero, the Transmission GUI/daemon/remote)
# The Fedora/Arch games, big-games and games-repo profiles are not ported:
# jm2/game-packages publishes no apt repository.
# Modes: --dry-run prints the plan offline (no sudo, network, or writes);
# --check reports CURRENT/DRIFT read-only and exits 2 on drift;
# --no-upgrade installs only what is missing and keeps installed versions.
#
# Safe to re-run: every step checks state first, config files are rewritten
# only when their content, type, mode, or ownership differs, package/Flatpak
# steps apply available updates and install what is missing, and the
# follow-ups that only a real change needs (sysctl reload, dconf update,
# locale-gen) run only then.
#
# What it does, in order (G: also in a Google guest; M: bare metal/VM only):
#   1. G  signed vendor apt repositories as deb822 files in
#         /etc/apt/sources.list.d/workstation-*.sources, each key downloaded
#         and installed in /etc/apt/keyrings only when its primary keys are
#         exactly the pinned fingerprints: VS Code, Chrome, Charm (Crush),
#         sing-box, GitHub CLI, Microsoft (PowerShell), Wazuh, and (full)
#         Plex. A vendor's own sources file for one of them is removed (apt
#         rejects one repository with two keys), and the VS Code and Chrome
#         packages are told not to write theirs back.
#      G  Debian's own sources rendered as debian.sources (the RCAC mirror,
#         updates, backports, every component, Debian's security archive);
#         the matching one-line entries in /etc/apt/sources.list are
#         commented out (ChromeOS's cros.list is never touched).
#   2. G  CA-bundle symlinks at the Fedora-style paths some tools hard-code
#   3. G  apt full-upgrade (unless --no-upgrade) and the package set; retired
#         Lutris and Node.js/npm (with unused deps) are purged first, and
#         distro rustc/cargo are swapped for Debian's rustup in one
#         transaction. Then the latest Tributary, Balun, Switchworks,
#         Crossdock and Carryout release .debs (SHA-256 from GitHub's release
#         metadata).
#      M  full: Steam (contrib, with i386 enabled on amd64), Plex, the latest
#         Navidrome release .deb, and OwnTone built into a .deb from its
#         checksummed release tarball with files/deb/owntone
#   4. G  Antigravity desktop 2.0+, Antigravity CLI, Claude Code, Codex CLI,
#         Zed, uv and (on amd64) Google's official Android SDK Platform-Tools
#         from their native vendor artifacts/installers (checksummed from live
#         upstream release metadata where upstream publishes digests);
#         OpenCode, goose and (on amd64) distro adb/fastboot are purged
#   5. G  Rust via rustup only: a per-user stable toolchain with rustfmt,
#         clippy and rust-analyzer
#   6. G  a checksum-pinned Ookla speedtest CLI into ~/.local/bin
#   7. G  flathub + the flatpak set, and Transom from its release's Flatpak
#         bundle (its .deb needs newer FreeRDP and FFmpeg than Debian 13 has)
#   8. G  dotfiles (~/.bashrc, ~/.vimrc), the en_US.UTF-8 locale, the
#         Arch-style prompt as /etc/bash.bashrc (Debian's own copy diverted
#         with dpkg-divert), the inotify sysctl limit
#      M  zram, the Realtek USB Ethernet firmware and update-initramfs
#   9. G  unattended-upgrades applying every available update
#      M  the service set, graphical.target, Cockpit, automatic reboots after
#         updates that need one, and the full profile's OwnTone/Navidrome
#         library (~/music) and OwnTone memory limit
#  10. M  ClamAV: freshclam, clamav-daemon, notify-only on-access scanning of
#         ~/Downloads and a read-only scan of each removable drive mounted
#         under /media
#  11. M  firewalld: the workstation default zone and the source-bound
#         workstation-lan zone, as on Fedora
#  12. M  auditd with the curated high-signal rules
#  13. M  AIDE over /etc, /usr/local and /root (Debian's own daily check is
#         replaced by aide-check.timer)
#  14. G  the Wazuh agent (client only), held at its installed version;
#         configured and enabled only with --wazuh-manager
#  15. M  GNOME defaults as system dconf keyfiles (shared with Fedora/Arch,
#         plus 10-shell-debian), Freon's per-platform sensors, the GDM monitor
#         layout and font, and the per-user extension/dock/browser merges

set -euo pipefail

#--- Config -----------------------------------------------------------------
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FILES=${SCRIPT_DIR}/files
ARCH=$(uname -m)
DEBIAN_MIN_VERSION=13
# The release marker Antigravity, Zed and the other native installs carry.
MANAGED_BY='managed-by=lan-ipxe/setup-debian-workstation.sh'

# Vendor apt repositories, as
#   name|keyring file|key URL|pinned primary key fingerprint(s)
# Each is files/etc/apt/sources.list.d/workstation-<name>.sources, whose
# Signed-By names /etc/apt/keyrings/<keyring file>. apt trusts every key in a
# Signed-By file, so the downloaded file must hold exactly the pinned primary
# keys (GitHub's holds two; the second is its current signer). Every pin was
# checked against a VALIDSIG on that repository's InRelease.
APT_REPOS=(
  "vscode|microsoft.asc|https://packages.microsoft.com/keys/microsoft.asc|BC528686B50D79E339D3721CEB3E94ADBE1229CF"
  "google-chrome|google-chrome.asc|https://dl.google.com/linux/linux_signing_key.pub|EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796"
  "charm|charm.asc|https://repo.charm.sh/apt/gpg.key|ED927B38BE981E53CA09153D03BBF595D4DFD35C"
  "sing-box|sagernet.asc|https://deb.sagernet.org/gpg.key|2C317FBD5D886B4E89BAE8DA6D9152172A2B2F0C"
  "github-cli|githubcli-archive-keyring.gpg|https://cli.github.com/packages/githubcli-archive-keyring.gpg|2C6106201985B60E6C7AC87323F3D4EA75716059 7F38BBB59D064DBCB3D84D725612B36462313325"
  "microsoft-prod|microsoft-2025.asc|https://packages.microsoft.com/keys/microsoft-2025.asc|AA86F75E427A19DD33346403EE4D7792F748182B"
  "wazuh|wazuh.asc|https://packages.wazuh.com/key/GPG-KEY-WAZUH|0DCFCA5547B19D2A6099506096B3EE5F29111145"
  "plex|plex.asc|https://downloads.plex.tv/plex-keys/PlexSign.v2.key|6EFFEB478A6559D75C7C4FE706C521790B9CFFDE"
)
APT_KEYRING_DIR=/etc/apt/keyrings
APT_SOURCES_DIR=/etc/apt/sources.list.d
# The repositories above as other files may name them (vendor packages and
# setup instructions write their own sources files, with other keys).
MANAGED_APT_URI_RE='^https?://(packages\.microsoft\.com/(repos/(code|vscode)|debian/13/prod)|dl\.google\.com/linux/chrome(-stable)?/deb|repo\.charm\.sh/apt|deb\.sagernet\.org|cli\.github\.com/packages|packages\.wazuh\.com/4\.x/apt|repo\.plex\.tv/deb|downloads\.plex\.tv/repo/deb)/?$'
# Debian from the RCAC/PLUG mirror (as Fedora's 80-rcac-mirror), the security
# archive from Debian itself.
DEBIAN_MIRROR=https://plug-mirror.rcac.purdue.edu/debian/
DEBIAN_SECURITY_MIRROR=https://security.debian.org/debian-security/
DEBIAN_SOURCES=${APT_SOURCES_DIR}/debian.sources
DEBIAN_LIST=/etc/apt/sources.list
# Answers for package questions, set before anything installs: VS Code must
# not rewrite its sources file (we ship workstation-vscode.sources),
# clamav-daemon must not regenerate /etc/clamav/clamd.conf (rendered below),
# and unattended-upgrades is on.
DEBCONF_SELECTIONS=(
  'code code/add-microsoft-repo boolean false'
  'locales locales/default_environment_locale select en_US.UTF-8'
)
DEBCONF_SELECTIONS_UNATTENDED=(
  'unattended-upgrades unattended-upgrades/enable_auto_updates boolean true'
)
DEBCONF_SELECTIONS_METAL=(
  'clamav-daemon clamav-daemon/debconf boolean false'
)
# Inside VMs and guests, defer man-db index rebuilds from synchronous dpkg
# triggers to man-db.timer (man pages still work immediately).
DEBCONF_SELECTIONS_VM=(
  'man-db man-db/auto-update boolean false'
)
# Every apt-get call: no questions, retry transient network glitches, keep a
# changed configuration file, no pager from apt-listchanges.
APT_GET=(sudo env DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none UCF_FORCE_CONFFOLD=1
  apt-get -y -o Acquire::Retries=3 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
# Our dpkg-divert of Debian's /etc/bash.bashrc (a bash conffile) keeps
# upgrades from asking about the managed copy.
BASHRC_DIVERT=/etc/bash.bashrc.debian
CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
CA_BUNDLE_LINKS=(/etc/pki/tls/certs/ca-bundle.crt /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)
WAZUH_MANAGER=${WAZUH_MANAGER:-}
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
# goose (CLI and Desktop) is retired: what earlier installs left is removed.
# Its config and sessions under ~/.config/goose and ~/.local/share/goose stay.
GOOSE_DESKTOP_FLATPAK=io.github.block.Goose
GOOSE_DESKTOP_MARKER=${XDG_STATE_HOME:-${HOME}/.local/state}/lan-ipxe/goose-desktop.release
# Node.js and npm are retired on every workstation (purged with unused deps).
NODEJS_RETIRED_PKGS=(npm nodejs)
CODEX_INSTALLER_URL=https://chatgpt.com/codex/install.sh
CLAUDE_INSTALLER_URL=https://claude.ai/install.sh
ZED_VERSION=
ZED_URL=
ZED_ARCHIVE_SHA256=
ZED_RELEASE_API=https://api.github.com/repos/zed-industries/zed/releases/latest
UV_RELEASE_API=https://api.github.com/repos/astral-sh/uv/releases/latest
# Official Google Android SDK Platform-Tools (x86_64 Linux only): replaces
# Debian 13's older 34.0.5 adb/fastboot packages on every amd64 machine.
DISTRO_ANDROID_TOOLS_PKGS=(adb fastboot)
ANDROID_PLATFORM_TOOLS_REPO_URL=https://dl.google.com/android/repository/repository2-3.xml
ANDROID_PLATFORM_TOOLS_BASE_URL=https://dl.google.com/android/repository
ANDROID_PLATFORM_TOOLS_CMDS=(adb fastboot)
ANDROID_PLATFORM_TOOLS_VERSION=
ANDROID_PLATFORM_TOOLS_URL=
ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE=
ANDROID_PLATFORM_TOOLS_CHECKSUM=
NAVIDROME_RELEASE_API=https://api.github.com/repos/navidrome/navidrome/releases/latest
OWNTONE_RELEASE_API=https://api.github.com/repos/owntone/owntone-server/releases/latest
OWNTONE_DEB_TEMPLATE=${FILES}/deb/owntone
# OwnTone's configure dependencies (Debian names for the spec's BuildRequires).
OWNTONE_BUILD_DEPS=(build-essential pkgconf bison flex gperf libunistring-dev zlib1g-dev
  libconfuse-dev libxml2-dev libsqlite3-dev libevent-dev libjson-c-dev libgcrypt20-dev
  libgpg-error-dev libavcodec-dev libavformat-dev libavfilter-dev libavutil-dev
  libswscale-dev libcurl4-openssl-dev libssl-dev libwebsockets-dev libsodium-dev
  libavahi-client-dev libprotobuf-c-dev libplist-dev libasound2-dev libpulse-dev
  xz-utils dpkg-dev)
# jm2's tools: the latest GitHub release's <package>-<arch>.deb ("repo|package").
JM2_DEBS=(
  "jm2/tributary|tributary"
  "jm2/balun|balun"
  "jm2/switchworks|switchworks"
  "jm2/crossdock|crossdock"
  "jm2/carryout|carryout"
)
# Transom's .deb needs FreeRDP >= 3.33.1 and FFmpeg >= 7.1.6, newer than
# Debian 13 ships; its release also publishes a Flatpak bundle on the GNOME
# runtime, which works everywhere Flatpak does.
TRANSOM_REPO=jm2/transom
TRANSOM_APP_ID=io.github.jm2.Transom
TRANSOM_MARKER=${XDG_STATE_HOME:-${HOME}/.local/state}/lan-ipxe/transom-flatpak.release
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
AIDE_CONF=/etc/aide/aide.conf

# Every environment, guests included: the developer set. Each name is a
# Debian 13 package on both amd64 and arm64 (main, or a vendor repository
# above for code, crush, gh, powershell and sing-box).
PKGS=(
  acl
  autoconf
  automake
  autopoint
  bash-completion
  bc
  bison
  build-essential
  bzip2
  ca-certificates
  ccache
  clang
  cmake
  code
  colordiff
  crush
  curl
  device-tree-compiler
  dos2unix
  erofs-utils
  ffmpeg
  flatpak
  flex
  fonts-cantarell
  fonts-noto-color-emoji
  fonts-noto-core
  fonts-noto-ui-core
  freerdp3-dev
  freerdp3-wayland
  freerdp3-x11
  fuse3
  g++
  gcc
  gdb
  genisoimage
  gettext
  gh
  git
  git-lfs
  glslang-tools
  gnupg
  golang-go
  gperf
  gpg
  gstreamer1.0-libav
  gstreamer1.0-plugins-bad
  gstreamer1.0-plugins-ugly
  htop
  icoutils
  imagemagick
  iperf3
  jq
  less
  libadwaita-1-dev
  libasan8
  libasound2-dev
  libavahi-client-dev
  libavcodec-dev
  libavdevice-dev
  libavfilter-dev
  libavformat-dev
  libavutil-dev
  libclang-dev
  libconfuse-dev
  libcurl4-openssl-dev
  libdbus-1-dev
  libdecor-0-dev
  libegl-dev
  libelf-dev
  libevent-dev
  libfuse2t64
  libgcrypt20-dev
  libgl-dev
  libgmp-dev
  libgnutls28-dev
  libgstreamer1.0-dev
  libgtk-4-dev
  libicu-dev
  libjson-c-dev
  libmpc-dev
  libmpfr-dev
  libncurses-dev
  libopenal-dev
  libpipewire-0.3-dev
  libplist-dev
  libprotobuf-c-dev
  libpulse-dev
  libsdl1.2-dev
  libsdl3-dev
  libsecret-1-dev
  libsodium-dev
  libsqlite3-dev
  libssl-dev
  libswresample-dev
  libswscale-dev
  libtool
  libubsan1
  libunistring-dev
  libva-dev
  libvulkan-dev
  libvulkan1
  libwebsockets-dev
  libwinpr3-dev
  libxcursor-dev
  libxfixes-dev
  libxi-dev
  libxkbcommon-dev
  libxml2-dev
  libxml2-utils
  libxrandr-dev
  libxss-dev
  libxtst-dev
  linux-libc-dev
  lld
  lldb
  llvm
  locales
  lz4
  lzop
  mesa-va-drivers
  mesa-vulkan-drivers
  meson
  nano
  nmap
  openssl
  pacman-package-manager
  pigz
  pngcrush
  powershell
  protobuf-c-compiler
  protobuf-compiler
  python3-dev
  python3-protobuf
  rpm
  rsync
  ruby
  rustup
  schedtool
  sing-box
  smbclient
  snmp
  sqlite3
  squashfs-tools
  sudo
  swig
  tar
  testssl.sh
  texinfo
  tmux
  transmission-cli
  tree
  unar
  vainfo
  vim
  vulkan-tools
  vulkan-validationlayers
  wayland-protocols
  wget
  xdg-user-dirs
  xdotool
  xsltproc
  xvfb
  xz-utils
  zip
  zlib1g-dev
)

# Bare metal and ChromeOS (Crostini/Baguette), skipped in Android Terminal /
# Googlebook guests: browsers the Android host already runs natively, USB/L2
# tools that have no passthrough or host ADB bridge in AVF, heavy media,
# cross-compile and high-fan-out packages (fonts-noto-cjk, libboost-all-dev
# and maven pull in large dependency trees in Debian), and background
# unattended-upgrades in a low-RAM VM.
PKGS_NON_ANDROID=(
  arp-scan
  chromium
  fonts-noto-cjk
  g++-mingw-w64-x86-64
  google-chrome-stable
  libboost-all-dev
  libz-mingw-w64-dev
  maven
  meld
  mpv
  ndisc6
  qdl
  unattended-upgrades
  vlc
)
# arm64 bare metal and ChromeOS: Google publishes no Linux arm64 archive for
# Android SDK Platform-Tools, so arm64 keeps Debian's distro packages.
PKGS_NON_ANDROID_ARM64=(
  adb
  fastboot
)

# Bare metal and ordinary VMs only: the desktop, hardware, network and
# security packages a Google guest's host provides (or forbids).
PKGS_METAL=(
  aide
  android-udev-rules
  apparmor
  auditd
  bluez
  bluez-tools
  chrony
  clamav
  clamav-daemon
  clamav-freshclam
  cockpit
  cockpit-machines
  cockpit-networkmanager
  cockpit-packagekit
  cockpit-podman
  cockpit-sosreport
  cockpit-storaged
  cron
  cups
  cups-pk-helper
  dconf-cli
  desktop-base
  efibootmgr
  firewalld
  firmware-sof-signed
  gnome-core
  gnome-icon-theme
  gnome-shell-extension-appindicator
  gnome-shell-extension-apps-menu
  gnome-shell-extension-dashtodock
  gnome-shell-extension-desktop-icons-ng
  gnome-shell-extension-freon
  gnome-shell-extension-places-menu
  gnome-shell-extension-prefs
  gnome-shell-extension-system-monitor
  gnome-software-plugin-flatpak
  gnome-text-editor
  gnome-tweaks
  gparted
  initramfs-tools
  linux-perf
  # Freon's sensor source; also read when rendering its panel defaults.
  lm-sensors
  mstflint
  network-manager
  openssh-server
  pipewire
  pipewire-alsa
  pipewire-pulse
  # gnome-core accepts any terminal; Ptyxis is the one the dock pins.
  ptyxis
  qemu-user
  qemu-user-binfmt
  rasdaemon
  seahorse
  system-config-printer
  systemd-zram-generator
  udisks2-lvm2
  wireplumber
  wpasupplicant
)
# amd64 only (bare metal): the Intel media driver has no arm64 build.
PKGS_METAL_AMD64=(
  intel-media-va-driver-non-free
)
# Full profile (bare metal only): media extras (transmission-cli stays in
# core). Plex publishes arm64 packages for Debian, unlike its RPMs.
PKGS_FULL=(
  brasero
  plexmediaserver
  rhythmbox
  transmission-daemon
  transmission-gtk
  transmission-remote-gtk
)
# amd64 + full: Steam and its 32-bit Steam/Wine libraries (the i386
# architecture is added first).
PKGS_FULL_AMD64=(
  g++-multilib
  gcc-multilib
  lib32readline-dev
  lib32z1-dev
  libva2:i386
  libvulkan1:i386
  mesa-vulkan-drivers:i386
  steam-installer
  wine
)

FLATPAKS=(
  net.nokyan.Resources
)
FLATPAKS_AMD64=(
  com.google.AndroidStudio
  org.getoutline.OutlineClient
  org.getoutline.OutlineManager
)
# Full: Pangea's games from Flathub (Fedora installs them from the LAN's
# game-packages RPMs when it can; there is no apt counterpart yet).
FLATPAKS_FULL=(
  io.jor.bugdom
  io.jor.bugdom2
  io.jor.mightymike
  io.jor.nanosaur
  io.jor.nanosaur2
  io.jor.ottomatic
)

# Debian's unit names for Fedora's set (sshd -> ssh, crond -> cron,
# chronyd -> chrony; gdm3 installs gdm.service).
SERVICES=(
  bluetooth.service
  chrony.service
  cron.service
  gdm.service
  gnome-remote-desktop.service
  NetworkManager-dispatcher.service
  NetworkManager-wait-online.service
  NetworkManager.service
  rasdaemon.service
  ssh.service
)
SERVICES_FULL=(
  navidrome.service
  owntone.service
  plexmediaserver.service
)
# apt's own timers run unattended-upgrades (every environment).
UPDATE_TIMERS=(apt-daily.timer apt-daily-upgrade.timer)
# firewalld service definitions installed on bare metal; the rendered
# workstation-lan zone decides which are open.
FIREWALLD_SERVICE_FILES=(navidrome owntone plexmediaserver steam-streaming transmission
  iperf3 lancache plex-remote hdhomerun-discovery jellyfin-discovery)

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m==> WARNING:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m==> ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<USAGE
Usage: ${0##*/} [--profile core|full] [--guest auto|none|crostini|android]
       [--check | --dry-run] [--no-upgrade] [--wazuh-manager HOST]
       ${0##*/} -h|--help

Idempotent Debian 13+ workstation setup: vendor apt repositories, apt +
flatpak package sets, rustup, native developer tools, dotfiles and system
config from files/, and on bare metal the GNOME desktop, services and
security stack. Run as your normal user (sudo is used for the privileged
steps); safe to re-run at any time.

  --profile core  developer toolchains, editors, agents, browsers (default)
  --profile full  core plus games and media extras (bare metal only)
  --guest auto    detect a ChromeOS (Crostini/Baguette) or Android
                  Terminal/Googlebook guest (default)
  --guest none|crostini|android
                  treat this system as bare metal, or as that guest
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

The Fedora and Arch scripts' games, big-games and games-repo profiles are not
available: jm2/game-packages publishes no apt repository.

Exit: 0 converged/dry-run, 1 error, 2 drift found by --check.
USAGE
}

PROFILE=core
MODE=apply
NO_UPGRADE=0
GUEST=auto
while (( $# )); do
  case $1 in
    -h|--help) usage; exit 0 ;;
    --profile)
      (( $# >= 2 )) || { usage >&2; die "--profile requires core or full"; }
      case $2 in
        core|full) PROFILE=$2 ;;
        games|big-games|games-repo)
          die "the ${2} profile is Fedora/Arch only: jm2/game-packages publishes no apt repository" ;;
        *) usage >&2; die "Invalid profile: $2" ;;
      esac
      shift ;;
    --guest)
      (( $# >= 2 )) || { usage >&2; die "--guest requires auto, none, crostini or android"; }
      case $2 in
        auto|none|crostini|android) GUEST=$2 ;;
        *) usage >&2; die "Invalid --guest: $2 (auto, none, crostini or android)" ;;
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
    *) usage >&2; die "Unknown option: $1" ;;
  esac
  shift
done
case ${ARCH} in
  x86_64) DEB_ARCH=amd64 ;;
  aarch64) DEB_ARCH=arm64 ;;
  *) DEB_ARCH= ;;
esac
if [[ ${DEB_ARCH} == amd64 ]]; then IS_AMD64=1; else IS_AMD64=0; fi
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
  printf '# Generated at apply time by setup-debian-workstation.sh: watched\n'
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
  # SELinux systems only: labels drift when the directory was first created
  # by root.
  if command -v restorecon >/dev/null; then
    sudo restorecon -R "${db_dir}" \
      || die "could not restore SELinux labels under ${db_dir}"
  fi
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
# stock audit.rules ships it (Debian's does not, so this normally finds
# nothing) to avoid per-syscall overhead, but it turns off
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
# sudo and restores the SELinux label where SELinux tools exist. PUT_FILE_CHANGED is set to 1 when a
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

#--- Debian helpers: release, environment, apt ------------------------------
# read_os_release [file]: sets OS_ID, OS_VERSION_ID and OS_CODENAME from
# os-release(5) without sourcing it.
OS_ID=
OS_VERSION_ID=
OS_CODENAME=
# The optional argument is a test seam.
# shellcheck disable=SC2120
read_os_release() {
  local file=${1:-/etc/os-release} key value
  OS_ID='' OS_VERSION_ID='' OS_CODENAME=''
  [[ -r ${file} ]] || return 1
  while IFS='=' read -r key value; do
    value=${value%\"} value=${value#\"} value=${value%\'} value=${value#\'}
    case ${key} in
      ID) OS_ID=${value} ;;
      VERSION_ID) OS_VERSION_ID=${value} ;;
      VERSION_CODENAME) OS_CODENAME=${value} ;;
    esac
  done <"${file}"
}

# debian_release_problem: prints why this release is unsupported (nothing
# when it is Debian 13 or later). Testing and unstable carry no VERSION_ID.
debian_release_problem() {
  if [[ ${OS_ID} != debian ]]; then
    printf 'This script is for Debian (found ID=%s in /etc/os-release).\n' "${OS_ID:-unknown}"
  elif [[ ! ${OS_VERSION_ID} =~ ^[0-9]+$ ]]; then
    printf 'Debian %s has no release number (testing or unstable); this script supports Debian %s (trixie) and later stable releases.\n' \
      "${OS_CODENAME:-testing}" "${DEBIAN_MIN_VERSION}"
  elif (( OS_VERSION_ID < DEBIAN_MIN_VERSION )); then
    printf 'Debian %s (%s) is too old: this script needs Debian %s (trixie) or later. ' \
      "${OS_VERSION_ID}" "${OS_CODENAME:-unknown}" "${DEBIAN_MIN_VERSION}"
    printf 'On ChromeOS 147 or later, removing and reinstalling the Linux development environment gives a Debian 13 (Baguette) guest; '
    printf 'an Android/Googlebook Terminal gets Debian 13 with a newer Terminal image. Otherwise upgrade this system to Debian 13 first.\n'
  fi
}

# detect_environment [root]: crostini, android or metal. The optional root
# is a test seam. Crostini (penguin or Baguette): Google's guest tools under
# /opt/google/cros-containers, the cros-packages source, or the garcon
# package. Android Terminal / Googlebook (AVF): its droid user together with
# one of the AVF guest packages, the legacy ttyd+virtiofs units, or the newer
# Googlebook/Terminal units (linux_vm_manager.service, ttyd_uds.service with
# its vsock bridge or mnt-shared virtiofs mount, or an android virtiofs
# mnt-shared.mount).
# The optional argument is a test seam.
# shellcheck disable=SC2120
detect_environment() {
  local root=${1:-} pkg sysd=${1:-}/etc/systemd/system
  if [[ -d ${root}/opt/google/cros-containers || -e ${root}/etc/apt/sources.list.d/cros.list ]]; then
    printf 'crostini\n'
    return 0
  fi
  for pkg in cros-garcon cros-guest-tools; do
    if dpkg_info_present "${root}" "${pkg}"; then
      printf 'crostini\n'
      return 0
    fi
  done
  if grep -q '^droid:' "${root}/etc/passwd" 2>/dev/null; then
    for pkg in forwarder-guest storage-balloon-agent shutdown-runner; do
      if dpkg_info_present "${root}" "${pkg}"; then
        printf 'android\n'
        return 0
      fi
    done
    if [[ -e ${sysd}/linux_vm_manager.service ]]; then
      printf 'android\n'
      return 0
    fi
    if [[ -e ${sysd}/ttyd.service && -e ${sysd}/virtiofs.service ]]; then
      printf 'android\n'
      return 0
    fi
    if [[ -e ${sysd}/ttyd_uds.service ]] \
        && [[ -e ${sysd}/ttyd_vsock_bridge.service || -e ${sysd}/ttyd_vsock_bridge.path \
              || -e ${sysd}/mnt-shared.mount || -e ${sysd}/mnt-shared.automount ]]; then
      printf 'android\n'
      return 0
    fi
    if [[ -r ${sysd}/mnt-shared.mount ]] \
        && grep -Eq '^[[:space:]]*Type=virtiofs[[:space:]]*$' "${sysd}/mnt-shared.mount" 2>/dev/null \
        && grep -Eq '^[[:space:]]*What=android[[:space:]]*$' "${sysd}/mnt-shared.mount" 2>/dev/null; then
      printf 'android\n'
      return 0
    fi
  fi
  printf 'metal\n'
}

# dpkg_info_present <root> <package>: dpkg's file list for the package exists
# (plain, or arch-qualified for Multi-Arch: same packages).
dpkg_info_present() {
  local file
  for file in "$1/var/lib/dpkg/info/$2.list" "$1/var/lib/dpkg/info/$2":*.list; do
    [[ -e ${file} ]] && return 0
  done
  return 1
}

# Ephemeral apt/dpkg options populated by prepare_vm_apt_opts inside VMs and
# guests: --force-unsafe-io skips dpkg's per-file fsync() across virtualized
# storage (flushed with a single sync afterward) without modifying /etc/dpkg.
APT_VM_OPTS=()
MAN_DB_AUTO_UPDATE_FLAG=/var/lib/man-db/auto-update

# Ephemeral apt preferences populated by prepare_backports_preferences when
# installed packages already come from <codename>-backports (such as Mesa 26.x
# in Android's Debian 13 Terminal image), so uninstalled sibling binaries from
# the same source package (e.g. libgbm-dev, mesa-va-drivers, or :i386 drivers)
# resolve from backports instead of failing on exact-version conflicts with
# stable. Unrelated packages stay on stable.
APT_BACKPORTS_OPTS=()
BACKPORTS_PREF_FILE=zzz-workstation-backports.pref

# is_virtualized: true inside a detected Google guest (crostini/android) or
# any VM/container reported by systemd-detect-virt.
is_virtualized() {
  (( IS_GUEST )) && return 0
  command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --quiet 2>/dev/null
}

# prepare_vm_apt_opts [man-db-flag]: enables ephemeral dpkg --force-unsafe-io
# and clears the man-db dpkg-trigger flag inside VMs/guests so bulk installs do
# not burn minutes on per-file fsync() or synchronous mandb runs (man pages
# still work immediately; man-db.timer refreshes the apropos index in the
# background). The optional argument is a test seam.
# shellcheck disable=SC2120
prepare_vm_apt_opts() {
  local flag=${1:-${MAN_DB_AUTO_UPDATE_FLAG}}
  APT_VM_OPTS=()
  is_virtualized || return 0
  APT_VM_OPTS=(-o Dpkg::Options::=--force-unsafe-io)
  if [[ -e ${flag} || -L ${flag} ]]; then
    sudo rm -f -- "${flag}" || warn "could not clear ${flag} to defer man-db triggers"
  fi
  note "VM apt optimizations: dpkg --force-unsafe-io (synced after install), man-db triggers deferred to man-db.timer"
}

# apt_get <args>: apt-get through sudo, non-interactive (see APT_GET).
apt_get() { "${APT_GET[@]}" "${APT_VM_OPTS[@]}" "${APT_BACKPORTS_OPTS[@]}" "$@"; }

# apt_get_local install <file.deb>...: as apt_get, for package files in
# WORK_DIR, which apt's unprivileged _apt download user cannot read.
apt_get_local() { "${APT_GET[@]}" "${APT_VM_OPTS[@]}" "${APT_BACKPORTS_OPTS[@]}" -o APT::Sandbox::User=root "$@"; }

# installed_backports_sources [release]: sorted unique Debian source package
# names that currently have an installed binary from <release>'s backports
# (version matching ~bpo<release>+). The optional argument is a test seam.
# shellcheck disable=SC2120
installed_backports_sources() {
  local release=${1:-${OS_VERSION_ID:-}} pat='~bpo[0-9]+[+]'
  [[ ${release} =~ ^[0-9]+$ ]] && pat="~bpo${release}[+]"
  dpkg-query -W -f='${db:Status-Abbrev}\t${source:Package}\t${Version}\n' 2>/dev/null \
    | awk -F'\t' -v pat="${pat}" '
        substr($1, 2, 1) == "i" && $2 ~ /^[a-z0-9][a-z0-9+.-]*$/ && $3 ~ pat { print $2 }
      ' \
    | LC_ALL=C sort -u
}

# backports_pin_priority [codename] [preferences.d-dir]: pin priority for
# backports sibling stanzas. Starts at 500 (ties stable and security so higher
# versions win without blocking security updates), rises to match
# APT::Default-Release (990) or any higher configured priority for <codename>
# (such as a Package: * pin in /etc/apt/preferences or preferences.d), and
# stays capped at 990 (< 1000 never forces downgrades). Arguments are test
# seams.
# shellcheck disable=SC2120
backports_pin_priority() {
  local codename=${1:-${CODENAME:-}} pref_dir=${2:-} priority=500 policy_prio
  local policy_opts=()
  [[ -d ${pref_dir} ]] && policy_opts=(-o "Dir::Etc::PreferencesParts=${pref_dir}")
  if [[ -n $(apt-config --format '%v' dump APT::Default-Release 2>/dev/null) ]]; then
    priority=990
  fi
  if [[ ${codename} =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    policy_prio=$(
      LC_ALL=C apt-cache "${policy_opts[@]}" policy 2>/dev/null \
        | awk -v c="${codename}" '
            /^[[:space:]]+[0-9]+[[:space:]]/ { prio = $1 + 0; next }
            /^[[:space:]]+release[[:space:]]/ && prio > 0 {
              if ($0 ~ ("([[:space:],])n=" c "(-updates|-security)?(,|$)")) {
                if (prio > max) max = prio
              }
              prio = 0
            }
            END { if (max > 0) print max }
          '
    )
    if [[ ${policy_prio} =~ ^[0-9]+$ ]]; then
      (( policy_prio > priority )) && priority=${policy_prio}
      (( priority > 990 )) && priority=990
    fi
  fi
  printf '%s\n' "${priority}"
}

# render_backports_preferences <codename> <priority> <source-pkg>...:
# apt_preferences(5) stanzas aligning uninstalled sibling binaries (and
# foreign-arch counterparts) of already-installed backports source packages
# with <codename>-backports. Uses n= (Codename), not a= (Suite/Archive),
# because Debian Backports publishes Suite: stable-backports (later
# oldstable-backports) alongside Codename: <codename>-backports.
render_backports_preferences() {
  local codename=$1 priority=$2 src
  shift 2
  for src in "$@"; do
    printf 'Explanation: Align sibling binaries of installed %s-backports source %s\n' \
      "${codename}" "${src}"
    printf 'Package: src:%s:any\n' "${src}"
    printf 'Pin: release n=%s-backports\n' "${codename}"
    printf 'Pin-Priority: %s\n\n' "${priority}"
  done
}

# prepare_backports_preferences [preferences.d-dir]: populates APT_BACKPORTS_OPTS
# with an ephemeral Dir::Etc::PreferencesParts directory preserving any existing
# system preferences.d entries when installed backports source packages exist.
# The optional argument is a test seam.
# shellcheck disable=SC2120
prepare_backports_preferences() {
  local sys_pref_dir=${1:-/etc/apt/preferences.d}
  local sources=() src pref_dir priority entry
  APT_BACKPORTS_OPTS=()
  while IFS= read -r src; do
    [[ -n ${src} ]] && sources+=("${src}")
  done < <(installed_backports_sources)
  (( ${#sources[@]} )) || return 0
  pref_dir=${WORK_DIR}/apt-preferences.d
  rm -rf -- "${pref_dir}"
  mkdir -p -- "${pref_dir}" || die "could not create ${pref_dir}"
  if [[ -d ${sys_pref_dir} ]]; then
    sys_pref_dir=$(cd -- "${sys_pref_dir}" && pwd)
    for entry in "${sys_pref_dir}"/*; do
      [[ -e ${entry} || -L ${entry} ]] || continue
      [[ ${entry##*/} == "${BACKPORTS_PREF_FILE}" ]] && continue
      ln -s -- "${entry}" "${pref_dir}/${entry##*/}" \
        || die "could not link ${entry} into ${pref_dir}"
    done
  fi
  priority=$(backports_pin_priority "${CODENAME}" "${sys_pref_dir}")
  render_backports_preferences "${CODENAME}" "${priority}" "${sources[@]}" \
    >"${pref_dir}/${BACKPORTS_PREF_FILE}" \
    || die "could not write ${pref_dir}/${BACKPORTS_PREF_FILE}"
  APT_BACKPORTS_OPTS=(-o "Dir::Etc::PreferencesParts=${pref_dir}")
  note "backports sibling pins (${CODENAME}-backports, priority ${priority}): ${sources[*]}"
}

# deb_installed <package[:arch]>: dpkg reports the package installed.
deb_installed() {
  local status
  status=$(dpkg-query -W -f='${db:Status-Abbrev}\n' -- "$1" 2>/dev/null) || return 1
  # The second letter is the state: "ii" when installed, "hi" when also held
  # (as wazuh-agent is).
  [[ ${status:1:1} == i ]]
}

# deb_version <package>: the installed version (empty when not installed).
deb_version() {
  deb_installed "$1" || return 0
  dpkg-query -W -f='${Version}' -- "$1" 2>/dev/null || true
}

# deb_upstream_version <version>: the upstream part of a Debian version
# (no epoch, no revision).
deb_upstream_version() {
  local version=${1#*:}
  [[ $1 == *:* ]] || version=$1
  printf '%s\n' "${version%-*}"
}

# version_at_least <installed> <release>: the installed dotted version is that
# release or newer.
version_at_least() {
  [[ $1 =~ ^[0-9]+(\.[0-9]+)*$ ]] \
    && [[ $(printf '%s\n' "$2" "$1" | sort -V | tail -1) == "$1" ]]
}

# apt_repo_field <name> <field>: one field of the APT_REPOS entry (2 keyring
# file, 3 key URL, 4 fingerprints).
apt_repo_field() {
  local entry
  for entry in "${APT_REPOS[@]}"; do
    [[ ${entry%%|*} == "$1" ]] || continue
    cut -d'|' -f"$2" <<<"${entry}"
    return 0
  done
  die "unknown apt repository: $1"
}

# apt_key_fingerprints <key-file>: the primary key fingerprints in the file,
# sorted, one per line (subkeys are not listed).
apt_key_fingerprints() {
  local home
  home=$(mktemp -d) || return 1
  GNUPGHOME=${home} gpg --batch --show-keys --with-colons "$1" 2>/dev/null \
    | awk -F: '$1 == "pub" { want = 1; next } $1 == "sub" { want = 0 } $1 == "fpr" && want { print toupper($10); want = 0 }' \
    | LC_ALL=C sort
  rm -rf -- "${home}"
}

# apt_key_matches <key-file> <fingerprints>: the file holds exactly the
# pinned primary keys.
apt_key_matches() {
  [[ -s $1 ]] || return 1
  [[ $(apt_key_fingerprints "$1") == "$(tr ' ' '\n' <<<"$2" | LC_ALL=C sort)" ]]
}

# import_apt_key <repo>: download the repository's key and install it in
# APT_KEYRING_DIR once it holds exactly the pinned primary keys. When an
# already-installed regular keyring matches the pinned primary keys,
# --no-upgrade keeps it offline and a transient download failure warns and
# keeps it rather than aborting.
import_apt_key() {
  local repo=$1 keyring url fingerprints key_file dst
  keyring=$(apt_repo_field "${repo}" 2)
  url=$(apt_repo_field "${repo}" 3)
  fingerprints=$(apt_repo_field "${repo}" 4)
  key_file=${WORK_DIR}/${keyring}
  dst=${APT_KEYRING_DIR}/${keyring}
  if (( ${NO_UPGRADE:-0} )) && [[ -f ${dst} && ! -L ${dst} ]] \
      && apt_key_matches "${dst}" "${fingerprints}"; then
    cp -- "${dst}" "${key_file}" || die "could not read ${dst}"
    put_file -s "${key_file}" "${dst}" 0644
    return 0
  fi
  # --retry-all-errors: plain --retry skips TCP resets (curl 35/56), which
  # some IPv6 paths to CDN edges hit intermittently; the pin is checked below.
  if curl --proto '=https' --tlsv1.2 -fsSL --retry 5 --retry-all-errors \
      --retry-delay 2 --connect-timeout 30 --max-time 120 \
      "${url}" -o "${key_file}"; then
    apt_key_matches "${key_file}" "${fingerprints}" \
      || die "the ${repo} signing key is not exactly the pinned ${fingerprints}"
    put_file -s "${key_file}" "${dst}" 0644
  elif [[ -f ${dst} && ! -L ${dst} ]] && apt_key_matches "${dst}" "${fingerprints}"; then
    warn "could not refresh the ${repo} signing key (${url}); keeping the installed pinned key ${dst}"
    cp -- "${dst}" "${key_file}" || die "could not read ${dst}"
    put_file -s "${key_file}" "${dst}" 0644
  else
    die "could not download the ${repo} signing key: ${url}"
  fi
}

# apt_source_uris <file>: the URIs of the active entries of a one-line .list
# file or a deb822 .sources file, one per line.
apt_source_uris() {
  case $1 in
    *.sources)
      awk 'BEGIN { RS = ""; FS = "\n" }
        {
          enabled = 1; n = 0
          for (i = 1; i <= NF; i++) {
            line = $i
            if (line ~ /^[ \t]*#/) continue
            if (tolower(line) ~ /^enabled:[ \t]*no[ \t]*$/) enabled = 0
            if (tolower(line) ~ /^uris:/) {
              sub(/^[^:]*:[ \t]*/, "", line)
              k = split(line, parts, /[ \t]+/)
              for (j = 1; j <= k; j++) if (parts[j] != "") uris[++n] = parts[j]
            }
          }
          if (enabled) for (j = 1; j <= n; j++) print uris[j]
        }' "$1" ;;
    *)
      sed -nE 's/^[[:space:]]*deb(-src)?[[:space:]]+(\[[^]]*\][[:space:]]+)?([^[:space:]]+).*/\3/p' "$1" ;;
  esac
}

# apt_source_duplicates [root]: every other sources file that configures a
# repository APT_REPOS manages, as "remove <file>" when that is all it
# configures and "mixed <file>" when it also configures something else (or is
# sources.list itself). apt refuses one repository with two Signed-By keys.
# ChromeOS's cros.list and this script's own files are never listed.
# The optional argument is a test seam.
# shellcheck disable=SC2120
apt_source_duplicates() {
  local root=${1:-} file uri managed other
  for file in "${root}${DEBIAN_LIST}" "${root}${APT_SOURCES_DIR}"/*.list "${root}${APT_SOURCES_DIR}"/*.sources; do
    [[ -f ${file} ]] || continue
    case ${file##*/} in
      workstation-*.sources|cros.list|debian.sources) continue ;;
    esac
    managed=0 other=0
    while read -r uri; do
      [[ -n ${uri} ]] || continue
      if [[ ${uri} =~ ${MANAGED_APT_URI_RE} ]]; then managed=1; else other=1; fi
    done < <(apt_source_uris "${file}")
    (( managed )) || continue
    if (( other )) || [[ ${file} == */sources.list ]]; then
      printf 'mixed %s\n' "${file}"
    else
      printf 'remove %s\n' "${file}"
    fi
  done
}

# retire_duplicate_apt_sources: removes the "remove" files above; stops at a
# "mixed" one, whose other entries are the administrator's.
retire_duplicate_apt_sources() {
  local action file
  while read -r action file; do
    case ${action} in
      remove)
        sudo rm -f -- "${file}" || die "could not remove ${file}"
        note "${file}: removed (the same repository as a workstation-*.sources file, with another key)" ;;
      mixed)
        die "${file} configures a repository this script manages (one of ${APT_SOURCES_DIR}/workstation-*.sources) beside other entries; remove that entry by hand (apt rejects one repository with two different keys) and re-run" ;;
    esac
  done < <(apt_source_duplicates)
}

# render_debian_sources <codename>: deb822 debian.sources for all environments
# (bare metal, ordinary VMs, and Google guests; ChromeOS's cros.list is never
# touched).
render_debian_sources() {
  cat <<SOURCES
# Installed by setup-debian-workstation.sh: Debian ${1} from the RCAC mirror at
# Purdue with updates, backports and every component (non-free-firmware
# carries the SOF audio firmware; backports carries cockpit-files and guest
# Mesa updates), and the security archive from Debian itself.
Types: deb
URIs: ${DEBIAN_MIRROR}
Suites: ${1} ${1}-updates ${1}-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: ${DEBIAN_SECURITY_MIRROR}
Suites: ${1}-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SOURCES
}

# DEBIAN_LIST_ENTRY_RE: an active one-line entry for a Debian archive: the
# installer's cdrom:, a mirror's /debian or /debian-security path, or a cloud
# image's mirror+file: debian/debian-security mirrorlist, with only Debian's
# components (Docker's repository also ends in /debian, with component
# "stable").
DEBIAN_LIST_ENTRY_RE='^[[:space:]]*deb(-src)?[[:space:]]+(\[[^]]*\][[:space:]]+)?(cdrom:|((https?|ftp)://[^[:space:]]*/debian(-security)?/?|mirror(\+file)?:/+[^[:space:]]*/debian(-security)?(\.list)?)[[:space:]]+[^[:space:]]+([[:space:]]+(main|contrib|non-free|non-free-firmware))+[[:space:]]*(#.*)?$)'

# render_debian_list <file>: the file with its Debian archive entries
# commented out (debian.sources replaces them); other lines are kept.
render_debian_list() {
  # Through the environment: awk -v would eat the regex's backslashes.
  DEBIAN_LIST_ENTRY_RE=${DEBIAN_LIST_ENTRY_RE} awk '
    $0 ~ ENVIRON["DEBIAN_LIST_ENTRY_RE"] { print "# disabled by setup-debian-workstation.sh (see debian.sources): " $0; next }
    { print }' "$1"
}

# debian_list_active <file>: the file still has an active Debian entry.
debian_list_active() {
  [[ -f $1 ]] && grep -Eq -- "${DEBIAN_LIST_ENTRY_RE}" "$1"
}

# preseed_debconf: answer the package questions in DEBCONF_SELECTIONS (plus
# unattended-upgrades outside Android guests, bare-metal answers, and VM
# man-db deferral) before anything installs.
preseed_debconf() {
  local selections=("${DEBCONF_SELECTIONS[@]}")
  (( IS_ANDROID )) || selections+=("${DEBCONF_SELECTIONS_UNATTENDED[@]}")
  (( IS_GUEST )) || selections+=("${DEBCONF_SELECTIONS_METAL[@]}")
  if is_virtualized; then
    selections+=("${DEBCONF_SELECTIONS_VM[@]}")
  fi
  printf '%s\n' "${selections[@]}" | sudo debconf-set-selections \
    || die "could not preseed the package questions"
  note "debconf: ${#selections[@]} package answers set"
}

# install_release_deb <repo> <package>: the latest release's
# <package>-<arch>.deb, checked against the SHA-256 GitHub publishes for it,
# unless the installed version is that release or newer (or --no-upgrade
# keeps an installed one).
install_release_deb() {
  local repo=$1 pkg=$2 asset installed deb
  asset=${pkg}-${DEB_ARCH}.deb
  installed=$(deb_version "${pkg}")
  if [[ -n ${installed} ]] && (( NO_UPGRADE )); then
    note "${pkg} ${installed}: installed; kept at its current version (--no-upgrade)"
    return 0
  fi
  resolve_github_release_asset "${repo}" "https://api.github.com/repos/${repo}/releases/latest" "${asset}"
  if [[ -n ${installed} ]] && version_at_least "$(deb_upstream_version "${installed}")" "${RESOLVED_VERSION}"; then
    note "${pkg} ${installed}: installed (latest release ${RESOLVED_VERSION})"
    return 0
  fi
  deb=${WORK_DIR}/${asset}
  curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "${deb}" "${RESOLVED_URL}" \
    || die "could not download ${pkg} ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${deb}" | sha256sum -c - >/dev/null \
    || die "${pkg} checksum mismatch for ${asset}"
  apt_get_local install "${deb}" || die "could not install ${asset}"
  deb_installed "${pkg}" || die "${pkg} is not installed after installing ${asset}"
  note "${pkg} ${RESOLVED_VERSION}: installed from the verified GitHub release package"
}

# install_transom_flatpak: Transom from its latest release's Flatpak bundle
# (see TRANSOM_REPO), checked against GitHub's digest; its GNOME runtime comes
# from flathub. A marker records the installed release, since a bundle has no
# remote to compare against.
install_transom_flatpak() {
  local bundle asset installed=''
  asset=transom-linux-${ARCH}.flatpak
  if flatpak info --system "${TRANSOM_APP_ID}" >/dev/null 2>&1; then
    installed=$(sed -n 's/^version=//p' "${TRANSOM_MARKER}" 2>/dev/null | tail -1) || installed=
    if (( NO_UPGRADE )); then
      note "${TRANSOM_APP_ID} ${installed:-(unknown release)}: installed; kept at its current version (--no-upgrade)"
      return 0
    fi
  fi
  resolve_github_release_asset "${TRANSOM_REPO}" "https://api.github.com/repos/${TRANSOM_REPO}/releases/latest" "${asset}"
  if [[ -n ${installed} ]] && version_at_least "${installed}" "${RESOLVED_VERSION}"; then
    note "${TRANSOM_APP_ID} ${installed}: installed (latest release ${RESOLVED_VERSION})"
    return 0
  fi
  bundle=${WORK_DIR}/${asset}
  curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "${bundle}" "${RESOLVED_URL}" \
    || die "could not download Transom ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${bundle}" | sha256sum -c - >/dev/null \
    || die "Transom checksum mismatch for ${asset}"
  sudo flatpak install -y --system --noninteractive --reinstall --bundle "${bundle}" \
    || die "could not install the Transom Flatpak bundle"
  flatpak info --system "${TRANSOM_APP_ID}" >/dev/null 2>&1 \
    || die "${TRANSOM_APP_ID} is not installed after installing its bundle"
  install -d -- "${TRANSOM_MARKER%/*}"
  printf '%s\n' "${MANAGED_BY}" "version=${RESOLVED_VERSION}" "bundle-sha256=${RESOLVED_SHA256}" >"${TRANSOM_MARKER}"
  note "${TRANSOM_APP_ID} ${RESOLVED_VERSION}: installed from the verified release bundle"
}

# install_uv: Astral's uv and uvx from the latest release archive (Debian 13
# has no uv package), checked against GitHub's digest, into ~/.local/bin.
install_uv() {
  local bin_dir=${HOME}/.local/bin asset archive dir installed=''
  if [[ -x ${bin_dir}/uv ]]; then
    installed=$("${bin_dir}/uv" --version 2>/dev/null | awk '{print $2}') || installed=
  fi
  asset=uv-${ARCH}-unknown-linux-gnu.tar.gz
  resolve_github_release_asset astral-sh/uv "${UV_RELEASE_API}" "${asset}" '^([0-9]+\.[0-9]+\.[0-9]+)$'
  if [[ -n ${installed} ]] && version_at_least "${installed}" "${RESOLVED_VERSION}"; then
    note "uv ${installed}: installed (latest release ${RESOLVED_VERSION})"
    return 0
  fi
  archive=${WORK_DIR}/${asset}
  dir=${WORK_DIR}/uv
  curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "${archive}" "${RESOLVED_URL}" \
    || die "could not download uv ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${archive}" | sha256sum -c - >/dev/null \
    || die "uv checksum mismatch for ${asset}"
  mkdir -p "${dir}"
  tar -xzf "${archive}" -C "${dir}" --strip-components=1 \
    "uv-${ARCH}-unknown-linux-gnu/uv" "uv-${ARCH}-unknown-linux-gnu/uvx" \
    || die "the uv archive has an unexpected layout"
  [[ $("${dir}/uv" --version 2>/dev/null | awk '{print $2}') == "${RESOLVED_VERSION}" ]] \
    || die "the downloaded uv does not report version ${RESOLVED_VERSION}"
  put_file "${dir}/uv" "${bin_dir}/uv" 0755
  put_file "${dir}/uvx" "${bin_dir}/uvx" 0755
  note "uv ${RESOLVED_VERSION}: installed from the verified release archive"
}

# purge_distro_android_tools_debian: removes Debian's distro adb/fastboot
# packages on amd64 so they never shadow Google's official platform-tools.
purge_distro_android_tools_debian() {
  local pkg installed=()
  for pkg in "${DISTRO_ANDROID_TOOLS_PKGS[@]}"; do
    if deb_installed "${pkg}"; then
      installed+=("${pkg}")
    fi
  done
  if (( ! ${#installed[@]} )); then
    note "distro Android platform-tools (${DISTRO_ANDROID_TOOLS_PKGS[*]}): absent"
    return 0
  fi
  if [[ -x /usr/bin/adb ]]; then
    /usr/bin/adb kill-server >/dev/null 2>&1 || true
  fi
  apt_get purge --auto-remove "${installed[@]}" \
    || die "could not purge distro Android platform-tools package(s): ${installed[*]}"
  for pkg in "${installed[@]}"; do
    ! deb_installed "${pkg}" || die "${pkg} is still installed"
  done
  note "distro Android platform-tools: purged ${installed[*]} (replaced by Google's official platform-tools)"
}

# android_platform_tools_installed [install_dir] [bin_dir]: true when our
# managed Google platform-tools bundle and ~/.local/bin symlinks are in place.
# shellcheck disable=SC2120
android_platform_tools_installed() {
  local install_dir=${1:-${HOME}/.local/share/android-platform-tools}
  local bin_dir=${2:-${HOME}/.local/bin}
  local cmd
  [[ -f ${install_dir}/.lan-ipxe-release ]] \
    && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${install_dir}/.lan-ipxe-release" \
    || return 1
  for cmd in "${ANDROID_PLATFORM_TOOLS_CMDS[@]}"; do
    [[ -x ${install_dir}/${cmd} && -L ${bin_dir}/${cmd} \
       && $(readlink -f -- "${bin_dir}/${cmd}") == "$(readlink -f -- "${install_dir}/${cmd}")" ]] \
      || return 1
  done
}

# resolve_android_platform_tools_release: resolves the latest stable Linux
# x86_64 Android SDK Platform-Tools zip and published checksum from Google's
# official SDK repository XML.
resolve_android_platform_tools_release() {
  local xml parsed filename=''
  xml=$(fetch_release_document "${ANDROID_PLATFORM_TOOLS_REPO_URL}") \
    || die "could not fetch Android SDK repository metadata from ${ANDROID_PLATFORM_TOOLS_REPO_URL}"
  parsed=$(python3 -c '
import re, sys, xml.etree.ElementTree as ET
root = ET.fromstring(sys.stdin.read())
stable_ids = {
    el.attrib["id"]
    for el in root.iter()
    if el.tag.endswith("channel") and (el.text or "").strip() == "stable" and "id" in el.attrib
}
if not stable_ids:
    sys.exit("stable channel not found")
best = None
for pkg in root.iter():
    if not (pkg.tag.endswith("remotePackage") and pkg.attrib.get("path") == "platform-tools"):
        continue
    ch_ref = next((c.attrib.get("ref") for c in pkg if c.tag.endswith("channelRef")), None)
    if ch_ref not in stable_ids:
        continue
    rev = next((c for c in pkg if c.tag.endswith("revision")), None)
    if rev is None:
        continue
    parts = {c.tag.split("}")[-1]: (c.text or "").strip() for c in rev}
    major, minor, micro = parts.get("major", ""), parts.get("minor", "0"), parts.get("micro", "0")
    if not (major.isdigit() and minor.isdigit() and micro.isdigit()):
        continue
    ver_tuple = (int(major), int(minor), int(micro))
    ver_str = f"{major}.{minor}.{micro}"
    for archives in pkg:
        if not archives.tag.endswith("archives"):
            continue
        for archive in archives:
            hos = next(((x.text or "").strip() for x in archive.iter() if x.tag.endswith("host-os")), None)
            harch = next(((x.text or "").strip() for x in archive.iter() if x.tag.endswith("host-arch")), None)
            if hos != "linux" or (harch is not None and harch not in ("x64", "x86_64")):
                continue
            url = next(((x.text or "").strip() for x in archive.iter() if x.tag.endswith("url")), "")
            cs_el = next((x for x in archive.iter() if x.tag.endswith("checksum")), None)
            if cs_el is None:
                continue
            cs_type = cs_el.attrib.get("type", "sha1").strip().lower()
            cs_val = (cs_el.text or "").strip().lower()
            if best is None or ver_tuple > best[0]:
                best = (ver_tuple, ver_str, url, cs_type, cs_val)
if best is None:
    sys.exit("no stable Linux platform-tools archive found")
_, ver_str, url, cs_type, cs_val = best
if not re.fullmatch(r"[A-Za-z0-9._-]+\.zip", url):
    sys.exit(f"unexpected archive URL: {url}")
if cs_type == "sha256" and not re.fullmatch(r"[0-9a-f]{64}", cs_val):
    sys.exit("invalid sha256 checksum")
elif cs_type == "sha1" and not re.fullmatch(r"[0-9a-f]{40}", cs_val):
    sys.exit("invalid sha1 checksum")
elif cs_type not in ("sha1", "sha256"):
    sys.exit(f"unsupported checksum type: {cs_type}")
print(f"{ver_str}\t{url}\t{cs_type}\t{cs_val}")
' <<<"${xml}") \
    || die "could not parse stable Linux Android platform-tools metadata"
  IFS=$'\t' read -r ANDROID_PLATFORM_TOOLS_VERSION filename \
    ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE ANDROID_PLATFORM_TOOLS_CHECKSUM <<<"${parsed}"
  [[ -n ${ANDROID_PLATFORM_TOOLS_VERSION} && -n ${filename} && -n ${ANDROID_PLATFORM_TOOLS_CHECKSUM} ]] \
    || die "incomplete Android platform-tools metadata"
  ANDROID_PLATFORM_TOOLS_URL=${ANDROID_PLATFORM_TOOLS_BASE_URL}/${filename}
}

# install_android_platform_tools [install_dir] [bin_dir]: installs Google's
# official stable Android SDK Platform-Tools (adb, fastboot and their bundled
# lib64/mke2fs helpers) into ~/.local/share/android-platform-tools and links
# adb/fastboot into ~/.local/bin.
# shellcheck disable=SC2120
install_android_platform_tools() {
  local install_dir=${1:-${HOME}/.local/share/android-platform-tools}
  local bin_dir=${2:-${HOME}/.local/bin}
  local marker=${install_dir}/.lan-ipxe-release
  local archive=${WORK_DIR}/android-platform-tools.zip
  local extract_dir=${WORK_DIR}/android-platform-tools
  local source_dir=${extract_dir}/platform-tools
  local marker_source=${WORK_DIR}/android-platform-tools-marker
  local stage=${install_dir}.lan-ipxe-stage.$$
  local backup=${install_dir}.lan-ipxe-backup.$$
  local cmd adb_ver='' fastboot_ver=''

  resolve_android_platform_tools_release

  for cmd in "${ANDROID_PLATFORM_TOOLS_CMDS[@]}"; do
    [[ ! -e ${bin_dir}/${cmd} || -L ${bin_dir}/${cmd} ]] \
      || die "refusing to replace unmanaged path: ${bin_dir}/${cmd}"
  done

  if [[ -x ${install_dir}/adb && -x ${install_dir}/fastboot && -f ${marker} ]] \
      && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${marker}" \
      && grep -Fxq "version=${ANDROID_PLATFORM_TOOLS_VERSION}" "${marker}" \
      && grep -Fxq "archive-${ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE}=${ANDROID_PLATFORM_TOOLS_CHECKSUM}" "${marker}"; then
    adb_ver=$("${install_dir}/adb" --version 2>/dev/null) \
      || die "the installed adb command is not runnable"
    [[ ${adb_ver} =~ Version[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+) ]] \
      && [[ ${BASH_REMATCH[1]} == "${ANDROID_PLATFORM_TOOLS_VERSION}" ]] \
      || die "the managed adb reported unexpected version: ${adb_ver}"
    fastboot_ver=$("${install_dir}/fastboot" --version 2>/dev/null) \
      || die "the installed fastboot command is not runnable"
    [[ ${fastboot_ver} =~ fastboot[[:space:]]+version[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+) ]] \
      && [[ ${BASH_REMATCH[1]} == "${ANDROID_PLATFORM_TOOLS_VERSION}" ]] \
      || die "the managed fastboot reported unexpected version: ${fastboot_ver}"
    mkdir -p -- "${bin_dir}"
    for cmd in "${ANDROID_PLATFORM_TOOLS_CMDS[@]}"; do
      ensure_symlink "${install_dir}/${cmd}" "${bin_dir}/${cmd}"
    done
    note "Android platform-tools ${ANDROID_PLATFORM_TOOLS_VERSION}: present and runnable"
    return 0
  fi

  curl --proto '=https' --tlsv1.2 -fL --retry 3 \
    -o "${archive}" "${ANDROID_PLATFORM_TOOLS_URL}" \
    || die "could not download Android platform-tools ${ANDROID_PLATFORM_TOOLS_VERSION}"
  if [[ ${ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE} == sha256 ]]; then
    printf '%s  %s\n' "${ANDROID_PLATFORM_TOOLS_CHECKSUM}" "${archive}" | sha256sum -c - >/dev/null \
      || die "Android platform-tools checksum mismatch"
  else
    printf '%s  %s\n' "${ANDROID_PLATFORM_TOOLS_CHECKSUM}" "${archive}" | sha1sum -c - >/dev/null \
      || die "Android platform-tools checksum mismatch"
  fi
  rm -rf -- "${extract_dir}"
  mkdir -p -- "${extract_dir}"
  python3 -c '
import os, stat, sys, zipfile
archive_path, dest_dir = sys.argv[1], os.path.realpath(sys.argv[2])
with zipfile.ZipFile(archive_path) as zf:
    for info in zf.infolist():
        name = info.filename
        if os.path.isabs(name) or ".." in name.split("/"):
            sys.exit(f"unsafe path in zip: {name}")
        target = os.path.realpath(os.path.join(dest_dir, name))
        if target != dest_dir and not target.startswith(dest_dir + os.sep):
            sys.exit(f"zip path escapes destination: {name}")
        mode = (info.external_attr >> 16) & 0o7777
        if stat.S_ISLNK(info.external_attr >> 16):
            link_target = zf.read(info).decode("utf-8")
            if os.path.isabs(link_target) or ".." in link_target.split("/"):
                sys.exit(f"unsafe symlink in zip: {name} -> {link_target}")
            os.makedirs(os.path.dirname(target), exist_ok=True)
            if os.path.lexists(target):
                os.unlink(target)
            os.symlink(link_target, target)
        elif info.is_dir():
            os.makedirs(target, exist_ok=True)
        else:
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with zf.open(info) as src_f, open(target, "wb") as dst_f:
                dst_f.write(src_f.read())
            if mode:
                os.chmod(target, mode)
' "${archive}" "${extract_dir}" \
    || die "could not extract the Android platform-tools archive"
  [[ -x ${source_dir}/adb && -x ${source_dir}/fastboot ]] \
    || die "Android platform-tools archive has an unexpected layout"
  adb_ver=$("${source_dir}/adb" --version 2>/dev/null) \
    || die "the extracted adb command is not runnable"
  [[ ${adb_ver} =~ Version[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+) ]] \
    && [[ ${BASH_REMATCH[1]} == "${ANDROID_PLATFORM_TOOLS_VERSION}" ]] \
    || die "the extracted adb reported unexpected version: ${adb_ver}"
  fastboot_ver=$("${source_dir}/fastboot" --version 2>/dev/null) \
    || die "the extracted fastboot command is not runnable"
  [[ ${fastboot_ver} =~ fastboot[[:space:]]+version[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+) ]] \
    && [[ ${BASH_REMATCH[1]} == "${ANDROID_PLATFORM_TOOLS_VERSION}" ]] \
    || die "the extracted fastboot reported unexpected version: ${fastboot_ver}"

  [[ ! -e ${stage} && ! -L ${stage} && ! -e ${backup} && ! -L ${backup} ]] \
    || die "stale Android platform-tools staging path exists beside ${install_dir}"
  mkdir -p -- "$(dirname "${install_dir}")"
  cp -a -- "${source_dir}" "${stage}" \
    || die "could not stage Android platform-tools under $(dirname "${install_dir}")"
  printf '%s\n' \
    'managed-by=lan-ipxe/setup-debian-workstation.sh' \
    "version=${ANDROID_PLATFORM_TOOLS_VERSION}" \
    "archive-${ANDROID_PLATFORM_TOOLS_CHECKSUM_TYPE}=${ANDROID_PLATFORM_TOOLS_CHECKSUM}" \
    >"${marker_source}"
  install -m 0644 -- "${marker_source}" "${stage}/.lan-ipxe-release"
  if [[ -x ${install_dir}/adb ]]; then
    "${install_dir}/adb" kill-server >/dev/null 2>&1 || true
  fi
  if [[ -e ${install_dir} || -L ${install_dir} ]]; then
    mv -- "${install_dir}" "${backup}"
    if ! mv -- "${stage}" "${install_dir}"; then
      mv -- "${backup}" "${install_dir}" || true
      die "could not activate Android platform-tools ${ANDROID_PLATFORM_TOOLS_VERSION}"
    fi
    rm -rf -- "${backup}"
  else
    mv -- "${stage}" "${install_dir}"
  fi
  mkdir -p -- "${bin_dir}"
  for cmd in "${ANDROID_PLATFORM_TOOLS_CMDS[@]}"; do
    ensure_symlink "${install_dir}/${cmd}" "${bin_dir}/${cmd}"
  done
  note "Android platform-tools ${ANDROID_PLATFORM_TOOLS_VERSION}: installed from verified official stable release"
}

# bashrc_diverted: Debian's /etc/bash.bashrc is diverted to BASHRC_DIVERT.
bashrc_diverted() {
  [[ $(dpkg-divert --truename /etc/bash.bashrc 2>/dev/null) == "${BASHRC_DIVERT}" ]]
}

# ensure_bashrc_diversion: moves Debian's /etc/bash.bashrc aside with a local
# dpkg diversion, so bash upgrades update the diverted copy and never ask
# about the managed one.
ensure_bashrc_diversion() {
  if bashrc_diverted; then
    note "/etc/bash.bashrc: Debian's copy diverted to ${BASHRC_DIVERT}"
    return 0
  fi
  sudo dpkg-divert --local --rename --divert "${BASHRC_DIVERT}" --add /etc/bash.bashrc >/dev/null \
    || die "could not divert Debian's /etc/bash.bashrc"
  bashrc_diverted || die "the /etc/bash.bashrc diversion did not take"
  note "/etc/bash.bashrc: Debian's copy diverted to ${BASHRC_DIVERT}"
}

# locale_available: en_US.UTF-8 is generated (or shipped by locales-all).
locale_available() {
  grep -Fxqi -e en_US.utf8 -e en_US.UTF-8 <<<"$(locale -a 2>/dev/null)"
}

# ensure_locale: en_US.UTF-8 enabled in /etc/locale.gen and generated.
ensure_locale() {
  local changed=0
  if ! grep -Eq '^[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8' /etc/locale.gen 2>/dev/null; then
    if grep -Eq '^#[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8' /etc/locale.gen 2>/dev/null; then
      sudo sed -i -E 's/^#[[:space:]]*(en_US\.UTF-8[[:space:]]+UTF-8)/\1/' /etc/locale.gen
    else
      printf 'en_US.UTF-8 UTF-8\n' | sudo tee -a /etc/locale.gen >/dev/null
    fi
    changed=1
  fi
  if (( changed )) || ! locale_available; then
    sudo locale-gen || die "locale-gen failed"
  fi
  locale_available || die "the en_US.UTF-8 locale is unavailable after locale-gen"
  note "locale en_US.UTF-8: available"
}

# is_supported_antigravity_desktop_version <x.y.z>: a stable release at or
# above 2.0.0 (the 1.x line was a different, retired product).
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

# Android/Googlebook guests run Antigravity Desktop natively on the host, so
# only Antigravity CLI (agy) and Zed are resolved inside the VM. Kept separate
# from resolve_native_tool_releases so that helper stays identical to Fedora's.
resolve_android_native_tool_releases() {
  resolve_antigravity_cli_release

  resolve_github_release_asset zed-industries/zed "${ZED_RELEASE_API}" \
    "zed-linux-${ZED_ARCH}.tar.gz"
  ZED_VERSION=${RESOLVED_VERSION}
  ZED_URL=${RESOLVED_URL}
  ZED_ARCHIVE_SHA256=${RESOLVED_SHA256}

  note "resolved Antigravity CLI ${ANTIGRAVITY_CLI_VERSION} and Zed ${ZED_VERSION} (Antigravity Desktop runs on the Android host)"
}

# Refresh freedesktop launcher caches after installing custom .desktop files
# (antigravity.desktop, dev.zed.Zed.desktop) so desktop environments and
# ChromeOS's cros-garcon pick them up immediately.
refresh_desktop_databases() {
  command -v update-desktop-database >/dev/null 2>&1 || return 0
  if (( ! IS_ANDROID )) && [[ -d /usr/share/applications ]]; then
    sudo update-desktop-database -q /usr/share/applications 2>/dev/null \
      || warn "could not refresh /usr/share/applications desktop database"
  fi
  if [[ -d ${HOME}/.local/share/applications ]]; then
    update-desktop-database -q "${HOME}/.local/share/applications" 2>/dev/null \
      || warn "could not refresh ${HOME}/.local/share/applications desktop database"
  fi
}

# Android Terminal / Googlebook Weston panel launchers (~/.config/weston.ini).
# Host taskbar/dock pinning is owned by Android/Googlebook OS and cannot be
# modified from inside the VM; Weston's top panel is the guest-side equivalent
# inside the Terminal's Display activity. Googlebook's image already ships
# ~/.config/weston.ini with [libinput]/[core]/[shell] settings, so only a
# fenced block is managed and everything outside it is preserved untouched.
# Weston's 32px panel draws launcher PNGs at native size, so 24x24 icons are
# used directly when packaged and oversized PNGs (VS Code 1024x1024, Zed
# 512x512) are cached at 24x24 under ~/.local/share/lan-ipxe/weston-icons.
WESTON_INI_BEGIN='# BEGIN lan-ipxe weston launchers'
WESTON_INI_END='# END lan-ipxe weston launchers'
# Each entry: binary|preferred-24px-icon|fallback-icon|launcher-path
WESTON_LAUNCHERS=(
  '/usr/bin/weston-terminal|/usr/share/weston/terminal.png|/usr/share/weston/terminal.png|/usr/bin/weston-terminal'
  '/usr/bin/code|@WESTON_ICONS@/vscode.png|/usr/share/pixmaps/vscode.png|/usr/bin/code'
  '@HOME@/.local/bin/zed|@WESTON_ICONS@/zed.png|@HOME@/.local/zed.app/share/icons/hicolor/512x512/apps/zed.png|@HOME@/.local/bin/zed'
  '/usr/bin/tributary|/usr/share/icons/hicolor/24x24/apps/io.github.jm2.tributary.png|/usr/share/icons/hicolor/48x48/apps/io.github.jm2.tributary.png|/usr/bin/tributary'
  '/usr/bin/balun|/usr/share/icons/hicolor/24x24/apps/io.github.jm2.Balun.png|/usr/share/icons/hicolor/48x48/apps/io.github.jm2.Balun.png|/usr/bin/balun'
  '/usr/bin/flatpak|/var/lib/flatpak/exports/share/icons/hicolor/24x24/apps/io.github.jm2.Transom.png|/var/lib/flatpak/exports/share/icons/hicolor/48x48/apps/io.github.jm2.Transom.png|/usr/bin/flatpak run io.github.jm2.Transom'
)
WESTON_ENV_CHANGED=0

weston_ini_path() {
  printf '%s/weston.ini\n' "${XDG_CONFIG_HOME:-${HOME}/.config}"
}

weston_icons_dir() {
  printf '%s/lan-ipxe/weston-icons\n' "${XDG_DATA_HOME:-${HOME}/.local/share}"
}

# prepare_weston_icons: scales oversized launcher PNGs (VS Code, Zed) down to
# 24x24 so Weston's 32px top panel renders them cleanly without clipping.
prepare_weston_icons() {
  local icons_dir entry _bin pref src real_src
  command -v convert >/dev/null 2>&1 || return 0
  icons_dir=$(weston_icons_dir)
  for entry in "${WESTON_LAUNCHERS[@]}"; do
    IFS='|' read -r _bin pref src _ <<<"${entry}"
    [[ ${pref} == @WESTON_ICONS@/* ]] || continue
    pref=${pref//@WESTON_ICONS@/${icons_dir}}
    src=${src//@HOME@/${HOME}}
    real_src=${src}
    [[ -f ${real_src} ]] || continue
    if [[ ! -f ${pref} || ${real_src} -nt ${pref} ]]; then
      install -d -- "${icons_dir}"
      convert "${real_src}" -resize 24x24 "${pref}" 2>/dev/null \
        || warn "could not scale Weston panel icon ${real_src}"
    fi
  done
}

# render_weston_launchers [root]: prints the fenced [launcher] block for every
# curated guest GUI app whose binary and PNG icon are present.
# The optional root is a test seam.
# shellcheck disable=SC2120
render_weston_launchers() {
  local root=${1:-} icons_dir entry bin pref fallback cmd real_bin real_pref real_fallback chosen
  icons_dir=$(weston_icons_dir)
  printf '%s\n' "${WESTON_INI_BEGIN}"
  printf '# Managed by setup-debian-workstation.sh (panel launchers for Android\n'
  printf '# Terminal / Googlebook Weston). Host taskbar pinning is host-owned.\n'
  for entry in "${WESTON_LAUNCHERS[@]}"; do
    IFS='|' read -r bin pref fallback cmd <<<"${entry}"
    bin=${bin//@HOME@/${HOME}}
    pref=${pref//@WESTON_ICONS@/${icons_dir}}
    pref=${pref//@HOME@/${HOME}}
    fallback=${fallback//@HOME@/${HOME}}
    cmd=${cmd//@HOME@/${HOME}}
    if [[ ${bin} == "${HOME}"/* ]]; then real_bin=${bin}; else real_bin=${root}${bin}; fi
    if [[ ${pref} == "${HOME}"/* || ${pref} == "${icons_dir}"/* ]]; then real_pref=${pref}; else real_pref=${root}${pref}; fi
    if [[ ${fallback} == "${HOME}"/* ]]; then real_fallback=${fallback}; else real_fallback=${root}${fallback}; fi
    [[ -x ${real_bin} ]] || continue
    if [[ -f ${real_pref} ]]; then
      chosen=${pref}
    elif [[ -f ${real_fallback} ]]; then
      chosen=${fallback}
    else
      continue
    fi
    printf '\n[launcher]\nicon=%s\npath=%s\n' "${chosen}" "${cmd}"
  done
  printf '%s\n' "${WESTON_INI_END}"
}

# render_weston_ini_merged <existing-file> [root]: preserves all non-managed
# sections in <existing-file> (such as Googlebook's stock [libinput]/[core]/
# [shell] stanzas) and appends/replaces the fenced launcher block cleanly.
render_weston_ini_merged() {
  local existing=$1 root=${2:-} kept=''
  if [[ -f ${existing} && ! -L ${existing} ]]; then
    kept=$(awk -v b="${WESTON_INI_BEGIN}" -v e="${WESTON_INI_END}" '
      $0 == b { skip = 1; next }
      skip && $0 == e { skip = 0; next }
      !skip { lines[++n] = $0 }
      END {
        while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--
        for (i = 1; i <= n; i++) print lines[i]
      }
    ' "${existing}")
  fi
  if [[ -n ${kept} ]]; then
    printf '%s\n\n' "${kept}"
  fi
  render_weston_launchers "${root}"
}

apply_weston_ini() {
  local dest rendered=${WORK_DIR}/weston.ini weston_changed=0
  dest=$(weston_ini_path)
  if [[ -L ${dest} ]]; then
    note "${dest}: symlink; kept untouched"
    return 0
  fi
  prepare_weston_icons
  render_weston_ini_merged "${dest}" >"${rendered}"
  put_file "${rendered}" "${dest}" 0644
  (( PUT_FILE_CHANGED )) && weston_changed=1
  if (( weston_changed || WESTON_ENV_CHANGED )) \
      && command -v systemctl >/dev/null 2>&1 \
      && systemctl --user is-active --quiet weston.service 2>/dev/null; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    if systemctl --user restart weston.service >/dev/null 2>&1; then
      note "weston.service: restarted to apply updated panel launchers and display environment"
    fi
  fi
}

weston_ini_status() {
  local dest
  dest=$(weston_ini_path)
  if [[ -L ${dest} ]]; then
    printf 'NOTE file %s: symlink (kept)\n' "${dest}"
  elif [[ -f ${dest} ]] && cmp -s <(render_weston_ini_merged "${dest}") "${dest}"; then
    printf 'CURRENT file %s (managed launcher block)\n' "${dest}"
  else
    printf 'DRIFT file %s (managed launcher block)\n' "${dest}"
  fi
}

#--- Guest repair (prior mis-detected bare-metal run or pre-tailoring run) ---
# Bare-metal-only packages safe to purge when repairing a guest that previously
# ran under metal detection. Stock Googlebook/Debian image packages (apparmor,
# initramfs-tools, openssh-server, systemd-zram-generator, unattended-upgrades)
# are deliberately excluded so host connectivity and VM boot stay intact.
METAL_REPAIR_PURGE_PKGS=(
  aide auditd bluez bluez-tools chrony clamav clamav-daemon clamav-freshclam
  cockpit cockpit-files cockpit-machines cockpit-networkmanager
  cockpit-packagekit cockpit-podman cockpit-sosreport cockpit-storaged
  cron cups cups-pk-helper dconf-cli desktop-base efibootmgr firewalld
  firmware-sof-signed gdm3 gnome-core gnome-icon-theme gnome-session
  gnome-shell gnome-shell-extension-appindicator
  gnome-shell-extension-apps-menu gnome-shell-extension-dashtodock
  gnome-shell-extension-desktop-icons-ng gnome-shell-extension-freon
  gnome-shell-extension-places-menu gnome-shell-extension-prefs
  gnome-shell-extension-system-monitor gnome-software-plugin-flatpak
  gnome-text-editor gnome-tweaks gparted linux-perf lm-sensors mstflint
  nautilus network-manager pipewire pipewire-alsa pipewire-audio
  pipewire-pulse ptyxis qemu-user qemu-user-binfmt rasdaemon seahorse
  system-config-printer udisks2-lvm2 wireplumber wpasupplicant
  xdg-terminal-exec
)
# Unmistakable bare-metal workstation packages whose co-presence in a guest
# proves an earlier bare-metal run even if file markers were already cleaned.
METAL_REPAIR_SENTINEL_PKGS=(
  gdm3 gnome-core clamav-daemon firewalld auditd aide cockpit
  network-manager rasdaemon
)
# Bare-metal services to disable when repairing a guest (never ssh.service!).
METAL_REPAIR_SERVICES=(
  gdm.service gdm3.service gnome-remote-desktop.service
  NetworkManager.service NetworkManager-dispatcher.service
  NetworkManager-wait-online.service wpa_supplicant.service
  ModemManager.service bluetooth.service chrony.service cron.service
  cups.service cups.path cups-browsed.service rasdaemon.service
  ras-mc-ctl.service lm-sensors.service cockpit.socket cockpit.service
  libvirtd.service libvirt-guests.service virtlockd.service virtlogd.service
  clamav-clamonacc.service clamav-media-scan.service clamav-daemon.service
  clamav-freshclam.service firewalld.service auditd.service audit-rules.service
  aide-check.timer aide-check.service freon-sensors.service
)
# Unmistakably workstation-owned bare-metal files removed unconditionally during
# guest metal repair.
METAL_REPAIR_OWNED_FILES=(
  /etc/apt/apt.conf.d/53-workstation-auto-reboot
  /etc/dconf/db/local.d/00-workstation
  /etc/dconf/db/local.d/10-shell
  /etc/dconf/db/local.d/20-freon-sensors
  /etc/dconf/db/local.d/30-games-folder
  /etc/dconf/db/gdm.d/10-font-settings
  /etc/audit/rules.d/50-workstation.rules
  /etc/firewalld/zones/workstation.xml
  /etc/firewalld/zones/workstation-lan.xml
  /etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf
  /etc/systemd/system/clamav-media-scan.service
  /etc/systemd/system/clamav-media-scan.service.d/50-debian-workstation.conf
  /usr/local/libexec/clamav-media-scan
  /etc/systemd/system/aide-check.service
  /etc/systemd/system/aide-check.timer
  /etc/systemd/system/freon-sensors.service
  /usr/local/libexec/freon-sensors
)
# Shared/distro paths removed during guest metal repair only when their content
# still matches our shipped payload (never touching hand-edited admin files).
METAL_REPAIR_MATCHED_FILES=(
  "etc/systemd/zram-generator.conf|/etc/systemd/zram-generator.conf"
  "etc/dconf/profile/user|/etc/dconf/profile/user"
  "etc/xdg/gnome-mimeapps.list|/etc/xdg/gnome-mimeapps.list"
  "usr/local/share/icons/gnome-adwaita/index.theme|/usr/local/share/icons/gnome-adwaita/index.theme"
  "etc/aide.conf|${AIDE_CONF}"
  "etc/apparmor.d/local/usr.sbin.clamd|/etc/apparmor.d/local/usr.sbin.clamd"
)
# Non-android packages retired when repairing an earlier metal or pre-tailoring
# run on an android guest (unattended-upgrades is stock in Debian 13 and kept).
ANDROID_REPAIR_PURGE_PKGS=(
  adb arp-scan chromium fastboot g++-mingw-w64-x86-64 google-chrome-stable
  libz-mingw-w64-dev meld mpv ndisc6 qdl vlc
)
GUEST_METAL_REPAIRED=0
GUEST_AUTOREMOVE_NEEDED=0

# guest_file_exists <path>: true if <path> exists (using cached sudo for
# root-only directories like /etc/firewalld or /etc/audit).
guest_file_exists() {
  local path=$1
  if [[ -e ${path} || -L ${path} ]]; then
    return 0
  fi
  if [[ ! -x ${path%/*} ]]; then
    sudo -n test -e "${path}" 2>/dev/null || sudo -n test -L "${path}" 2>/dev/null
    return $?
  fi
  return 1
}

# guest_metal_markers [root]: prints unmistakable artifacts left by a prior
# bare-metal run of setup-debian-workstation.sh (one path per line).
# The optional root is a test seam.
# shellcheck disable=SC2120
guest_metal_markers() {
  local root=${1:-} f entry src dst name sha
  # Legacy bare-metal header from earlier versions before guests also used PLUG.
  if [[ -r ${root}${DEBIAN_SOURCES} ]] \
      && head -n 1 "${root}${DEBIAN_SOURCES}" 2>/dev/null \
         | grep -Fq '# Installed by setup-debian-workstation.sh (bare metal'; then
    printf '%s\n' "${root}${DEBIAN_SOURCES}"
  fi
  for f in "${METAL_REPAIR_OWNED_FILES[@]}"; do
    guest_file_exists "${root}${f}" && printf '%s\n' "${root}${f}"
  done
  for entry in "${METAL_REPAIR_MATCHED_FILES[@]}"; do
    src=${FILES}/${entry%%|*} dst=${root}${entry#*|}
    [[ -f ${dst} && ! -L ${dst} ]] && cmp -s -- "${src}" "${dst}" && printf '%s\n' "${dst}"
  done
  if [[ -r ${root}/etc/clamav/clamd.conf ]] \
      && grep -Fq '# Generated at apply time by setup-debian-workstation.sh:' "${root}/etc/clamav/clamd.conf" 2>/dev/null; then
    printf '%s\n' "${root}/etc/clamav/clamd.conf"
  fi
  for entry in "${RTL_USB_FW[@]}"; do
    name=${entry%%|*} sha=${entry#*|}
    dst=${root}${RTL_USB_FW_DIR}/${name}
    if rtl_usb_fw_is_ours "${dst}" "${sha}" \
        && { [[ -n ${root} ]] || ! rtl_usb_fw_dpkg_owned "${RTL_USB_FW_DIR}/${name}"; }; then
      printf '%s\n' "${dst}"
    fi
  done
}

# pulseaudio_needs_restore [root]: true when pipewire-pulse displaced a stock
# pulseaudio install (pulseaudio left in rc state, or the image's user unit
# wants pulseaudio.service while pulseaudio is absent).
# shellcheck disable=SC2120
pulseaudio_needs_restore() {
  local root=${1:-} status=''
  deb_installed pulseaudio && return 1
  status=$(dpkg-query -W -f='${db:Status-Abbrev}\n' -- pulseaudio 2>/dev/null) || status=''
  [[ ${status:0:2} == rc ]] && return 0
  [[ -L ${root}/etc/systemd/user/default.target.wants/pulseaudio.service ]]
}

# android_managed_antigravity_present [root]: true if this script installed the
# Linux Antigravity Desktop AppImage into /opt/Antigravity.
# shellcheck disable=SC2120
android_managed_antigravity_present() {
  local root=${1:-} marker=${1:-}${ANTIGRAVITY_INSTALL_DIR}/.lan-ipxe-release
  [[ -f ${marker} ]] && grep -Fxq "${MANAGED_BY}" "${marker}" 2>/dev/null
}

# guest_metal_packages_present [root]: true when bare-metal packages from a
# prior mis-detected metal run are still installed (even if an earlier repair
# already removed the file markers and restored debian.sources).
# shellcheck disable=SC2120
guest_metal_packages_present() {
  local root=${1:-} pkg count=0
  if deb_installed pipewire-pulse && pulseaudio_needs_restore "${root}"; then
    return 0
  fi
  if [[ -r ${root}${DEBIAN_SOURCES} ]] \
      && head -n 1 "${root}${DEBIAN_SOURCES}" 2>/dev/null \
         | grep -Fq '# Restored by setup-debian-workstation.sh'; then
    for pkg in "${METAL_REPAIR_PURGE_PKGS[@]}"; do
      if deb_installed "${pkg}"; then
        return 0
      fi
    done
  fi
  for pkg in "${METAL_REPAIR_SENTINEL_PKGS[@]}"; do
    if deb_installed "${pkg}"; then
      (( count += 1 ))
      (( count >= 2 )) && return 0
    fi
  done
  return 1
}

# repair_guest_from_metal: undoes a prior mis-detected bare-metal run inside a
# guest (updates any legacy bare-metal debian.sources header, disables
# bare-metal services without touching ssh.service, resets default.target to
# multi-user.target, removes bare-metal files/firmware, and purges
# METAL_REPAIR_PURGE_PKGS while restoring stock pulseaudio when displaced by
# pipewire-pulse).
repair_guest_from_metal() {
  local markers=() unit f entry src dst name sha pkg purge_args=() install_args=()
  local need_repair=0 systemd_changed=0 dconf_removed=0
  mapfile -t markers < <(guest_metal_markers)
  if (( ${#markers[@]} )); then
    need_repair=1
  elif guest_metal_packages_present; then
    need_repair=1
  elif deb_installed gdm3 && [[ $(systemctl get-default 2>/dev/null) == graphical.target ]]; then
    need_repair=1
  else
    for unit in clamav-media-scan.service aide-check.timer freon-sensors.service; do
      if systemctl is-enabled --quiet "${unit}" 2>/dev/null; then
        need_repair=1
        break
      fi
    done
  fi
  if (( ! need_repair )); then
    note "guest metal repair: clean (no bare-metal leftovers)"
    return 0
  fi

  log "Repairing guest from a prior bare-metal run"
  if [[ -r ${DEBIAN_SOURCES} ]] \
      && head -n 1 "${DEBIAN_SOURCES}" 2>/dev/null \
         | grep -Fq '# Installed by setup-debian-workstation.sh (bare metal'; then
    render_debian_sources "${CODENAME}" >"${WORK_DIR}/debian.sources"
    put_file -s "${WORK_DIR}/debian.sources" "${DEBIAN_SOURCES}"
    note "${DEBIAN_SOURCES}: updated legacy bare-metal header to shared Debian ${CODENAME} sources"
  fi
  for unit in "${METAL_REPAIR_SERVICES[@]}"; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null \
        || systemctl is-active --quiet "${unit}" 2>/dev/null; then
      sudo systemctl disable --now "${unit}" >/dev/null 2>&1 || true
      systemd_changed=1
      note "${unit}: disabled and stopped"
    fi
  done
  if [[ $(systemctl get-default 2>/dev/null) == graphical.target ]]; then
    sudo systemctl set-default multi-user.target >/dev/null 2>&1 \
      || warn "could not restore default target to multi-user.target"
    note "default target: restored to multi-user.target"
  fi
  for f in "${METAL_REPAIR_OWNED_FILES[@]}"; do
    if sudo test -e "${f}" || sudo test -L "${f}"; then
      sudo rm -f -- "${f}" || die "could not remove bare-metal file ${f}"
      [[ ${f} == /etc/dconf/* ]] && dconf_removed=1
      [[ ${f} == /etc/systemd/system/* ]] && systemd_changed=1
      note "${f}: removed"
    fi
  done
  for f in "${FIREWALLD_SERVICE_FILES[@]}"; do
    dst=/etc/firewalld/services/${f}.xml
    if sudo test -e "${dst}" || sudo test -L "${dst}"; then
      sudo rm -f -- "${dst}" || die "could not remove ${dst}"
      note "${dst}: removed"
    fi
  done
  for entry in "${METAL_REPAIR_MATCHED_FILES[@]}"; do
    src=${FILES}/${entry%%|*} dst=${entry#*|}
    if [[ -f ${dst} && ! -L ${dst} ]] && cmp -s -- "${src}" "${dst}"; then
      sudo rm -f -- "${dst}" || die "could not remove ${dst}"
      [[ ${dst} == /etc/dconf/* ]] && dconf_removed=1
      note "${dst}: removed"
    fi
  done
  if [[ -f /etc/clamav/clamd.conf && ! -L /etc/clamav/clamd.conf ]] \
      && grep -Fq '# Generated at apply time by setup-debian-workstation.sh:' /etc/clamav/clamd.conf 2>/dev/null; then
    sudo rm -f -- /etc/clamav/clamd.conf || die "could not remove /etc/clamav/clamd.conf"
    note "/etc/clamav/clamd.conf: removed"
  fi
  for entry in "${RTL_USB_FW[@]}"; do
    name=${entry%%|*} sha=${entry#*|} dst=${RTL_USB_FW_DIR}/${name}
    if rtl_usb_fw_is_ours "${dst}" "${sha}" && ! rtl_usb_fw_dpkg_owned "${dst}"; then
      sudo rm -f -- "${dst}" || die "could not remove vendored firmware ${dst}"
      note "${dst}: removed"
    fi
  done
  if (( dconf_removed )) && command -v dconf >/dev/null 2>&1; then
    sudo dconf update >/dev/null 2>&1 || true
  fi
  if (( systemd_changed )); then
    sudo systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  if (( IS_ANDROID )) && [[ -e ${APT_SOURCES_DIR}/workstation-google-chrome.sources ]]; then
    sudo rm -f -- "${APT_SOURCES_DIR}/workstation-google-chrome.sources"
    note "${APT_SOURCES_DIR}/workstation-google-chrome.sources: removed"
  fi
  for pkg in "${METAL_REPAIR_PURGE_PKGS[@]}"; do
    if deb_installed "${pkg}"; then
      purge_args+=("${pkg}-")
    fi
  done
  if (( ${#purge_args[@]} )); then
    if pulseaudio_needs_restore; then
      install_args+=(pulseaudio)
      note "pulseaudio: restoring stock audio server alongside bare-metal package purge"
    fi
    apt_get update || die "apt-get update failed during guest repair"
    apt_get install --no-install-recommends --purge "${install_args[@]}" "${purge_args[@]}" \
      || die "could not purge bare-metal packages from guest"
    note "purged ${#purge_args[@]} bare-metal packages from guest"
    GUEST_AUTOREMOVE_NEEDED=1
  fi
  GUEST_METAL_REPAIRED=1
}

# retire_android_guest_extras: cleans up host-duplicated desktop apps and
# non-android workstation configs left by a prior bare-metal or pre-tailoring
# run inside an Android/Googlebook guest.
retire_android_guest_extras() {
  local had_prior=0 pkg purge_args=()
  (( GUEST_METAL_REPAIRED )) && had_prior=1
  if android_managed_antigravity_present; then
    had_prior=1
    sudo rm -rf -- "${ANTIGRAVITY_INSTALL_DIR}" \
      || die "could not remove ${ANTIGRAVITY_INSTALL_DIR}"
    if [[ -L ${ANTIGRAVITY_COMMAND_LINK} \
          && $(readlink -- "${ANTIGRAVITY_COMMAND_LINK}") == "${ANTIGRAVITY_INSTALL_DIR}/Antigravity.AppImage" ]]; then
      sudo rm -f -- "${ANTIGRAVITY_COMMAND_LINK}"
    fi
    if [[ -f ${ANTIGRAVITY_DESKTOP_FILE} ]] \
        && cmp -s -- "${FILES}/usr/share/applications/antigravity.desktop" "${ANTIGRAVITY_DESKTOP_FILE}"; then
      sudo rm -f -- "${ANTIGRAVITY_DESKTOP_FILE}"
    fi
    [[ ! -f ${ANTIGRAVITY_ICON_FILE} ]] || sudo rm -f -- "${ANTIGRAVITY_ICON_FILE}"
    note "Antigravity Desktop AppImage: retired (runs natively on the Android/Googlebook host; agy CLI kept)"
  fi
  if [[ -e ${APT_SOURCES_DIR}/workstation-google-chrome.sources ]]; then
    had_prior=1
    sudo rm -f -- "${APT_SOURCES_DIR}/workstation-google-chrome.sources"
    note "${APT_SOURCES_DIR}/workstation-google-chrome.sources: removed"
  fi
  if [[ -e ${APT_KEYRING_DIR}/google-chrome.asc ]]; then
    sudo rm -f -- "${APT_KEYRING_DIR}/google-chrome.asc"
    note "${APT_KEYRING_DIR}/google-chrome.asc: removed"
  fi
  if [[ -f /etc/default/google-chrome && ! -L /etc/default/google-chrome ]] \
      && cmp -s -- "${FILES}/etc/default/google-chrome" /etc/default/google-chrome; then
    had_prior=1
    sudo rm -f -- /etc/default/google-chrome
    note "/etc/default/google-chrome: removed"
  fi
  if [[ -e /etc/apt/apt.conf.d/52-workstation-unattended-upgrades ]]; then
    had_prior=1
    sudo rm -f -- /etc/apt/apt.conf.d/52-workstation-unattended-upgrades
    note "/etc/apt/apt.conf.d/52-workstation-unattended-upgrades: removed"
  fi
  if (( had_prior )); then
    for pkg in "${ANDROID_REPAIR_PURGE_PKGS[@]}"; do
      if deb_installed "${pkg}"; then
        purge_args+=("${pkg}")
      fi
    done
    if (( ${#purge_args[@]} )); then
      apt_get purge "${purge_args[@]}" \
        || die "could not purge non-android packages: ${purge_args[*]}"
      note "purged host-duplicated/non-android packages: ${purge_args[*]}"
      GUEST_AUTOREMOVE_NEEDED=1
    fi
  fi
}

# check_guest_repair_state: read-only drift report for leftover bare-metal or
# retired android-guest artifacts.
check_guest_repair_state() {
  local marker pkg metal_pkgs=()
  while IFS= read -r marker; do
    [[ -n ${marker} ]] || continue
    check_report DRIFT "guest bare-metal leftover ${marker} (repaired on apply)"
  done < <(guest_metal_markers)
  if guest_metal_packages_present; then
    for pkg in "${METAL_REPAIR_PURGE_PKGS[@]}"; do
      if deb_installed "${pkg}"; then
        metal_pkgs+=("${pkg}")
      fi
    done
    if (( ${#metal_pkgs[@]} )); then
      check_report DRIFT "guest bare-metal packages installed (${#metal_pkgs[@]}: ${metal_pkgs[*]:0:6}...) (purged on apply)"
    fi
  fi
  if deb_installed gdm3 && [[ $(systemctl get-default 2>/dev/null) == graphical.target ]]; then
    check_report DRIFT "default target graphical.target with gdm3 installed (repaired to multi-user.target on apply)"
  fi
  if deb_installed pipewire-pulse && pulseaudio_needs_restore; then
    check_report DRIFT "package pipewire-pulse displaced stock pulseaudio (repaired on apply)"
  fi
  if (( IS_ANDROID )); then
    if android_managed_antigravity_present; then
      check_report DRIFT "Antigravity Desktop AppImage at ${ANTIGRAVITY_INSTALL_DIR} (retired on apply; host provides it)"
    fi
    if [[ -e ${APT_SOURCES_DIR}/workstation-google-chrome.sources ]]; then
      check_report DRIFT "file ${APT_SOURCES_DIR}/workstation-google-chrome.sources (retired on apply)"
    fi
    if [[ -f /etc/default/google-chrome ]] \
        && cmp -s -- "${FILES}/etc/default/google-chrome" /etc/default/google-chrome; then
      check_report DRIFT "file /etc/default/google-chrome (retired on apply)"
    fi
    if [[ -e /etc/apt/apt.conf.d/52-workstation-unattended-upgrades ]]; then
      check_report DRIFT "file /etc/apt/apt.conf.d/52-workstation-unattended-upgrades (retired on apply)"
    fi
  fi
}

# Android Terminal / Googlebook guests with linux_vm_manager hit the 3-minute
# systemd watchdogs across Android host sleep (killing networkd and resolved).
# On builds where linux_vm_manager configures en* statically via rtnetlink (e.g.
# enp0s14) and pushes DNS into systemd-resolved over D-Bus, /etc/netplan/
# 50-cloud-init.yaml also regenerates /run/systemd/network/10-netplan-all-en.network
# on any daemon-reload, causing networkd to reclaim en* for DHCP (wiping static
# IPv4 and breaking both DNS and socat's AI_ADDRCONFIG loopback SSH forwarder).
# Other Googlebook builds (e.g. arm64 Debian 13 with enp0s13) rely on
# systemd-networkd DHCPv4 across rotating 10.x.y.0/24 subnets, so disabling
# netplan/marking en* unmanaged must be gated on static en* configuration while
# the sleep-watchdog and FallbackDNS guards apply to all linux_vm_manager guests.
ANDROID_VM_WATCHDOG_FILES=(
  "etc/systemd/system/systemd-networkd.service.d/99-no-watchdog.conf|/etc/systemd/system/systemd-networkd.service.d/99-no-watchdog.conf"
  "etc/systemd/system/systemd-resolved.service.d/99-no-watchdog.conf|/etc/systemd/system/systemd-resolved.service.d/99-no-watchdog.conf"
  "etc/systemd/resolved.conf.d/99-fallback-dns.conf|/etc/systemd/resolved.conf.d/99-fallback-dns.conf"
)
ANDROID_VM_STATIC_NET_FILES=(
  "etc/cloud/cloud.cfg.d/99-disable-network-config.cfg|/etc/cloud/cloud.cfg.d/99-disable-network-config.cfg"
  "etc/systemd/network/05-unmanaged-en.network|/etc/systemd/network/05-unmanaged-en.network"
)
# shellcheck disable=SC2034  # union checked by unit tests for payload existence
ANDROID_VM_NET_FILES=(
  "${ANDROID_VM_STATIC_NET_FILES[@]}"
  "${ANDROID_VM_WATCHDOG_FILES[@]}"
)
ANDROID_VM_NET_REMOVE=(
  /etc/netplan/50-cloud-init.yaml
  /run/systemd/network/10-netplan-all-en.network
)

# android_linux_vm_manager_present [root]: true on Android/Googlebook Debian 13
# guests with linux_vm_manager.service (older AVF images without it are left
# untouched).
# shellcheck disable=SC2120
android_linux_vm_manager_present() {
  local root=${1:-}
  [[ -e ${root}/etc/systemd/system/linux_vm_manager.service \
     || -e ${root}/usr/lib/systemd/system/linux_vm_manager.service ]]
}

# android_vm_static_network: true when this guest's en* IPv4 interface is
# statically configured by the host (non-DHCP default route and permanent
# global IPv4) rather than leased via DHCPv4 by systemd-networkd/netplan.
# Fails safe (returns 1) when no live global IPv4 on en* is observable so
# netplan DHCP is never stripped on a guest that needs it at boot.
android_vm_static_network() {
  local line iface addr_line seen_static=0 seen_default=0

  while IFS= read -r line; do
    if [[ ${line} =~ ^default[[:space:]].*[[:space:]]dev[[:space:]]+(en[^[:space:]]+) ]]; then
      iface=${BASH_REMATCH[1]}
      seen_default=1
      [[ " ${line} " == *' proto dhcp '* ]] && return 1
      while IFS= read -r addr_line; do
        [[ " ${addr_line} " == *' inet '* ]] || continue
        [[ " ${addr_line} " == *' dynamic '* ]] && return 1
        seen_static=1
      done < <(ip -o -4 addr show dev "${iface}" scope global 2>/dev/null || true)
    fi
  done < <(ip -4 route show default 2>/dev/null || true)

  if (( seen_default )); then
    if (( seen_static )); then return 0; fi
    return 1
  fi

  while IFS= read -r addr_line; do
    if [[ ${addr_line} =~ ^[0-9]+:[[:space:]]+(en[^[:space:]:]+)[[:space:]]+inet[[:space:]] ]]; then
      [[ " ${addr_line} " == *' dynamic '* ]] && return 1
      seen_static=1
    fi
  done < <(ip -o -4 addr show scope global 2>/dev/null || true)

  if (( seen_static )); then return 0; fi
  return 1
}

# configure_android_vm_network [root]: installs the linux_vm_manager sleep-
# watchdog and FallbackDNS guard on every linux_vm_manager guest, and removes
# netplan DHCP / marks en* unmanaged only when en* is statically configured by
# the host, preserving live en* IPv4/route/DNS across any service restarts.
# shellcheck disable=SC2120
configure_android_vm_network() {
  local root=${1:-}
  android_linux_vm_manager_present "${root}" || return 0

  local entry src dst static_net=0 net_changed=0 resolved_changed=0 daemon_reload_needed=0
  local iface='' gw='' cidr='' dns_servers='' default_route='' current_dns='' line
  local files=("${ANDROID_VM_WATCHDOG_FILES[@]}")
  local dns_arr=()
  local i

  if android_vm_static_network; then
    static_net=1
    files=("${ANDROID_VM_STATIC_NET_FILES[@]}" "${files[@]}")
  fi

  if (( static_net )); then
    for dst in "${ANDROID_VM_NET_REMOVE[@]}"; do
      if [[ -e ${root}${dst} || -L ${root}${dst} ]] \
          || { [[ -z ${root} && ! -x ${dst%/*} ]] && sudo test -e "${dst}" 2>/dev/null; }; then
        sudo rm -f -- "${root}${dst}" || die "could not remove ${root}${dst}"
        note "${dst}: removed (prevents netplan from reclaiming en* for DHCP)"
        net_changed=1
        daemon_reload_needed=1
      fi
    done
  else
    note "Android VM en* uses DHCP (or has no static IPv4); keeping netplan DHCP and installing watchdog/FallbackDNS guard only"
  fi

  for entry in "${files[@]}"; do
    src=${entry%%|*}
    dst=${entry#*|}
    put_file -s "${FILES}/${src}" "${root}${dst}"
    if (( PUT_FILE_CHANGED )); then
      case ${dst} in
        /etc/systemd/system/systemd-networkd.service.d/*)
          net_changed=1
          daemon_reload_needed=1
          ;;
        /etc/systemd/system/systemd-resolved.service.d/*)
          resolved_changed=1
          daemon_reload_needed=1
          ;;
        /etc/systemd/resolved.conf.d/*)
          resolved_changed=1
          ;;
        *)
          net_changed=1
          ;;
      esac
    fi
  done

  (( daemon_reload_needed || net_changed || resolved_changed )) || return 0

  if (( daemon_reload_needed )); then
    sudo systemctl daemon-reload \
      || die "could not reload systemd after updating Android VM network guard"
  fi

  if (( net_changed )) && systemctl is-active --quiet systemd-networkd.service 2>/dev/null; then
    while IFS= read -r line; do
      if [[ ${line} =~ ^default[[:space:]]+via[[:space:]]+([^[:space:]]+)[[:space:]]+dev[[:space:]]+(en[^[:space:]]+) ]]; then
        gw=${BASH_REMATCH[1]}
        iface=${BASH_REMATCH[2]}
        break
      fi
    done < <(ip -4 route show default 2>/dev/null || true)
    if (( static_net )) && [[ -n ${iface} ]]; then
      cidr=$(ip -o -4 addr show dev "${iface}" scope global 2>/dev/null \
        | awk '$3 == "inet" { print $4; exit }') || cidr=
    fi
    sudo systemctl restart systemd-networkd.service \
      || die "could not restart systemd-networkd after updating Android VM network guard"
    if (( static_net )); then
      if [[ -n ${iface} && -n ${cidr} ]] \
          && ! ip -o -4 addr show dev "${iface}" 2>/dev/null | grep -Fq " ${cidr}"; then
        sudo ip addr replace "${cidr}" dev "${iface}" \
          || die "could not restore ${cidr} on ${iface}"
        note "${iface}: restored ${cidr} after transitioning off netplan DHCP"
      fi
      if [[ -n ${iface} && -n ${gw} ]] \
          && ! ip -4 route show default dev "${iface}" 2>/dev/null | grep -Fq "via ${gw}"; then
        sudo ip route replace default via "${gw}" dev "${iface}" \
          || die "could not restore default route via ${gw} on ${iface}"
      fi
    elif [[ -n ${iface} ]]; then
      for (( i = 0; i < 40; i++ )); do
        ip -4 route show default dev "${iface}" 2>/dev/null | grep -Fq 'default ' && break
        sleep 0.25
      done
    fi
  fi

  if (( resolved_changed )) && systemctl is-active --quiet systemd-resolved.service 2>/dev/null; then
    if [[ -z ${iface} ]]; then
      while IFS= read -r line; do
        if [[ ${line} =~ ^default[[:space:]]+via[[:space:]]+[^[:space:]]+[[:space:]]+dev[[:space:]]+(en[^[:space:]]+) ]]; then
          iface=${BASH_REMATCH[1]}
          break
        fi
      done < <(ip -4 route show default 2>/dev/null || true)
    fi
    if [[ -n ${iface} ]]; then
      dns_servers=$(resolvectl dns "${iface}" 2>/dev/null \
        | sed -E 's/^Link [0-9]+ \([^)]+\):[[:space:]]*//') || dns_servers=
      default_route=$(resolvectl default-route "${iface}" 2>/dev/null \
        | awk '{ print $NF }') || default_route=
    fi
    sudo systemctl restart systemd-resolved.service \
      || die "could not restart systemd-resolved after updating Android VM network guard"
    if [[ -n ${iface} && -n ${dns_servers} ]]; then
      current_dns=$(resolvectl dns "${iface}" 2>/dev/null \
        | sed -E 's/^Link [0-9]+ \([^)]+\):[[:space:]]*//') || current_dns=
      if (( static_net )) || [[ -z ${current_dns} ]]; then
        read -r -a dns_arr <<<"${dns_servers}"
        sudo resolvectl dns "${iface}" "${dns_arr[@]}" \
          || warn "could not restore runtime DNS (${dns_servers}) on ${iface}; FallbackDNS remains active"
        if [[ ${default_route} == yes ]]; then
          sudo resolvectl default-route "${iface}" yes \
            || warn "could not restore default-route DNS setting on ${iface}"
        fi
      fi
    fi
  fi
}

# check_android_vm_network_state [root]: read-only drift report for the
# linux_vm_manager network/watchdog/fallback-DNS guard.
# shellcheck disable=SC2120
check_android_vm_network_state() {
  local root=${1:-} entry dst
  android_linux_vm_manager_present "${root}" || return 0
  if android_vm_static_network; then
    for dst in "${ANDROID_VM_NET_REMOVE[@]}"; do
      if [[ -e ${root}${dst} || -L ${root}${dst} ]]; then
        check_report DRIFT "file ${dst} (removed on apply; prevents netplan from reclaiming en* for DHCP)"
      fi
    done
    for entry in "${ANDROID_VM_STATIC_NET_FILES[@]}"; do
      check_file "${FILES}/${entry%%|*}" "${root}${entry#*|}" "file ${entry#*|}"
    done
  fi
  for entry in "${ANDROID_VM_WATCHDOG_FILES[@]}"; do
    check_file "${FILES}/${entry%%|*}" "${root}${entry#*|}" "file ${entry#*|}"
  done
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${marker}"; then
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
      && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${marker}" \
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
    'managed-by=lan-ipxe/setup-debian-workstation.sh' \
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${marker}" \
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${marker}" \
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
    'managed-by=lan-ipxe/setup-debian-workstation.sh' \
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

# OpenCode is retired in favor of Crush. Removes the CLI earlier installs put
# in ~/.local/bin (and its release marker) and every native install (see
# remove_native_opencode); Debian has no OpenCode package. OpenCode's own
# config and session data are left in place. The optional home is a test seam.
# shellcheck disable=SC2120
remove_legacy_opencode_debian() {
  local home=${1:-${HOME}} path removed=()
  for path in "${home}/.local/bin/opencode" "${home}/.local/bin/opencode.lan-ipxe-release"; do
    if [[ -e ${path} || -L ${path} ]]; then
      rm -rf -- "${path}" || die "could not remove ${path}"
      removed+=("${path}")
    fi
  done
  remove_native_opencode "${home}"
  removed+=("${NATIVE_OPENCODE_REMOVED[@]}")
  if (( ${#removed[@]} )); then
    note "OpenCode: removed ${removed[*]} (replaced by Crush)"
  else
    note "OpenCode: absent"
  fi
}

# goose is retired: removes the CLI its official installer put in
# ~/.local/bin, the Desktop Flatpak bundle and its release marker. Its config
# and sessions stay. The optional home is a test seam.
# shellcheck disable=SC2120
remove_goose_debian() {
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

# goose_leftovers [home]: what remove_goose_debian would remove, one per line.
goose_leftovers() {
  local home=${1:-${HOME}} path
  for path in "${home}/.local/bin/goose" "${home}/.local/bin/goose.old"; do
    [[ ! -e ${path} && ! -L ${path} ]] || printf '%s\n' "${path}"
  done
  ! flatpak info --system "${GOOSE_DESKTOP_FLATPAK}" >/dev/null 2>&1 \
    || printf '%s Flatpak\n' "${GOOSE_DESKTOP_FLATPAK}"
  [[ ! -e ${GOOSE_DESKTOP_MARKER} ]] || printf '%s\n' "${GOOSE_DESKTOP_MARKER}"
}

# Lutris is retired on every workstation. Only the package goes (purged):
# ~/Games, ~/.config/lutris and ~/.local/share/lutris hold the user's game
# installs and settings, and stay.
purge_lutris_debian() {
  if ! deb_installed lutris; then
    note "Lutris: absent"
    return 0
  fi
  apt_get purge lutris || die "could not purge Lutris"
  ! deb_installed lutris || die "Lutris is still installed"
  note "Lutris: purged (retired; ~/Games and its settings stay)"
}

# Node.js and npm are retired on every workstation (purged along with any
# pulled-in automatic dependencies such as Debian's node-* packages).
purge_nodejs_debian() {
  local pkg installed=()
  for pkg in "${NODEJS_RETIRED_PKGS[@]}"; do
    if deb_installed "${pkg}"; then
      installed+=("${pkg}")
    fi
  done
  if (( ! ${#installed[@]} )); then
    note "Node.js/npm: absent"
    return 0
  fi
  apt_get purge --auto-remove "${installed[@]}" \
    || die "could not purge Node.js/npm package(s): ${installed[*]}"
  for pkg in "${installed[@]}"; do
    ! deb_installed "${pkg}" || die "${pkg} is still installed"
  done
  note "Node.js/npm: purged ${installed[*]} (retired, with unused dependencies)"
}

# Navidrome publishes no apt repository. Install its official release .deb
# only after checking the digest GitHub publishes for that exact asset; the
# package's own scripts create its user and keep its configuration.
install_navidrome() {
  local deb installed
  resolve_github_release_asset navidrome/navidrome "${NAVIDROME_RELEASE_API}" \
    "navidrome_{version}_linux_${DEB_ARCH}.deb"
  installed=$(deb_version navidrome)
  if [[ -n ${installed} ]] && version_at_least "$(deb_upstream_version "${installed}")" "${RESOLVED_VERSION}"; then
    note "Navidrome ${installed}: installed (latest release ${RESOLVED_VERSION})"
    return 0
  fi
  deb=${WORK_DIR}/navidrome_${RESOLVED_VERSION}_linux_${DEB_ARCH}.deb
  curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "${deb}" "${RESOLVED_URL}" \
    || die "could not download Navidrome ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${deb}" | sha256sum -c - >/dev/null \
    || die "Navidrome package checksum mismatch"
  apt_get_local install "${deb}" || die "could not install Navidrome ${RESOLVED_VERSION}"
  installed=$(deb_version navidrome)
  [[ $(deb_upstream_version "${installed}") == "${RESOLVED_VERSION}" ]] \
    || die "Navidrome ${RESOLVED_VERSION} did not install (found '${installed:-none}')"
  note "Navidrome ${RESOLVED_VERSION}: installed from the verified release package"
}

# owntone_built_here <version>: the installed OwnTone package was built on
# this Debian release (its revision ends in +debian<VERSION_ID>). A local
# build keeps its version across a Debian upgrade, but its library
# dependencies do not, so it has to be rebuilt.
owntone_built_here() {
  [[ $1 == *"+debian${OS_VERSION_ID}" ]]
}

# OwnTone has no Debian package or repository. Build the latest upstream
# release tarball, checked against its GitHub digest, install it into a
# staging root, and package that with files/deb/owntone (control template,
# maintainer scripts, sysusers entry) and dpkg-shlibdeps' library
# dependencies, so dpkg tracks every file and /etc/owntone.conf stays a
# conffile. The build runs unprivileged in WORK_DIR; only the build
# dependencies and the finished package go through sudo.
install_owntone() {
  local build=${WORK_DIR}/owntone installed upstream tarball src root deb
  local build_log=${WORK_DIR}/owntone-build.log version depends size elf=() file
  resolve_github_release_asset owntone/owntone-server "${OWNTONE_RELEASE_API}" \
    'owntone-{version}.tar.xz' '^([0-9]+\.[0-9]+(\.[0-9]+)?)$'
  installed=$(deb_version owntone)
  upstream=$(deb_upstream_version "${installed}")
  if [[ -n ${installed} ]] && version_at_least "${upstream}" "${RESOLVED_VERSION}"; then
    if owntone_built_here "${installed}"; then
      note "OwnTone ${installed}: installed (latest release ${RESOLVED_VERSION})"
      return 0
    fi
    # Rebuilding the latest release would downgrade a newer local build.
    if [[ ${upstream} != "${RESOLVED_VERSION}" ]]; then
      warn "OwnTone ${installed} was built for another Debian release and is newer than ${RESOLVED_VERSION}; rebuild it by hand"
      return 0
    fi
    note "OwnTone ${installed}: built for another Debian release; rebuilding"
  fi
  version=${RESOLVED_VERSION}-1+debian${OS_VERSION_ID}
  tarball=${build}/owntone-${RESOLVED_VERSION}.tar.xz
  src=${build}/owntone-${RESOLVED_VERSION}
  root=${build}/root
  deb=${build}/owntone_${version}_${DEB_ARCH}.deb
  install -d "${build}"
  curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "${tarball}" "${RESOLVED_URL}" \
    || die "could not download OwnTone ${RESOLVED_VERSION}"
  printf '%s  %s\n' "${RESOLVED_SHA256}" "${tarball}" | sha256sum -c - >/dev/null \
    || die "OwnTone source checksum mismatch"
  apt_get install "${OWNTONE_BUILD_DEPS[@]}" || die "could not install OwnTone's build dependencies"
  tar -xJf "${tarball}" -C "${build}" || die "could not unpack OwnTone ${RESOLVED_VERSION}"
  [[ -x ${src}/configure ]] || die "the OwnTone tarball has an unexpected layout"
  note "building OwnTone ${RESOLVED_VERSION} from source"
  if ! (
      cd -- "${src}" \
        && ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
             --with-alsa --with-pulseaudio --with-libwebsockets --with-avahi \
             --with-user=owntone --with-group=owntone \
             --with-systemddir=/usr/lib/systemd/system \
        && make -j"$(nproc)" \
        && make install-strip DESTDIR="${root}"
    ) >"${build_log}" 2>&1; then
    tail -n 60 -- "${build_log}" >&2
    die "OwnTone ${RESOLVED_VERSION} failed to build (build log tail above)"
  fi
  [[ -x ${root}/usr/sbin/owntone && -f ${root}/etc/owntone.conf \
     && -f ${root}/usr/lib/systemd/system/owntone.service ]] \
    || die "the OwnTone install tree lacks owntone, owntone.conf or owntone.service"
  find "${root}" -name '*.la' -delete
  install -d -m 0755 "${root}/var/lib/owntone" "${root}/var/cache/owntone" "${root}/DEBIAN"
  install -D -m 0644 -- "${OWNTONE_DEB_TEMPLATE}/sysusers.conf" "${root}/usr/lib/sysusers.d/owntone.conf"
  for file in postinst prerm postrm; do
    install -m 0755 -- "${OWNTONE_DEB_TEMPLATE}/${file}" "${root}/DEBIAN/${file}"
  done
  printf '/etc/owntone.conf\n' >"${root}/DEBIAN/conffiles"
  # dpkg-shlibdeps reads the package list from a debian/control beside it.
  while IFS= read -r -d '' file; do
    [[ $(head -c 4 -- "${file}" | od -An -tx1 | tr -d ' \n') == 7f454c46 ]] && elf+=("${file}")
  done < <(find "${root}/usr" -type f -print0)
  (( ${#elf[@]} )) || die "the OwnTone install tree has no ELF files"
  install -d "${build}/shlibs/debian"
  printf 'Source: owntone\n\nPackage: owntone\nArchitecture: any\n' >"${build}/shlibs/debian/control"
  depends=$(cd -- "${build}/shlibs" && dpkg-shlibdeps -O "${elf[@]}" 2>>"${build_log}") \
    || { tail -n 20 -- "${build_log}" >&2; die "dpkg-shlibdeps could not compute OwnTone's dependencies"; }
  depends=${depends#shlibs:Depends=}
  [[ -n ${depends} ]] || die "dpkg-shlibdeps found no library dependencies for OwnTone"
  size=$(du -sk --exclude=DEBIAN -- "${root}" | cut -f1)
  sed -e "s|@VERSION@|${version}|" -e "s|@ARCH@|${DEB_ARCH}|" \
      -e "s|@INSTALLED_SIZE@|${size}|" -e "s|@DEPENDS@|${depends}|" \
      -- "${OWNTONE_DEB_TEMPLATE}/control.in" >"${root}/DEBIAN/control"
  ! grep -q '@[A-Z_]*@' "${root}/DEBIAN/control" || die "unfilled placeholder in OwnTone's control file"
  dpkg-deb --root-owner-group --build "${root}" "${deb}" >/dev/null \
    || die "could not build the OwnTone package"
  apt_get_local install "${deb}" || die "could not install the OwnTone package"
  installed=$(deb_version owntone)
  [[ ${installed} == "${version}" ]] \
    || die "OwnTone ${version} did not install (found '${installed:-none}')"
  note "OwnTone ${version}: built and installed from the verified release"
}

#--- Media server configuration (full profile) ------------------------------
# OwnTone's and Navidrome's config files are their packages' conffiles
# (kept across upgrades). Only the managed keys are rewritten, in place:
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
# place, so the owner and mode the package set are kept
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

# ensure_media_access: Debian 13 creates home directories 0700, which the media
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
  put_file -s "${FILES}/etc/systemd/system/owntone.service.d/50-debian-workstation.conf" /etc/systemd/system/owntone.service.d/50-debian-workstation.conf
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
     && grep -Fxq 'managed-by=lan-ipxe/setup-debian-workstation.sh' "${marker}" \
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
    'managed-by=lan-ipxe/setup-debian-workstation.sh' \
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
# probe; nothing is flashed. Debian ships firmware uncompressed, so its own
# copy of a file is the same plain path, owned by a dpkg package
# (firmware-realtek): that file is the distro's and is never touched. A
# compressed copy (other distributions, or a later Debian) retires ours, the
# plain name the kernel tries first.
RTL_USB_FW_DIR=/usr/lib/firmware/rtl_nic
RTL_USB_FW=(
  "rtl8157-1.fw|9aa2b3faf0d1f34c54e7c6fdb0400df74728b3bb3cff0a09182a7c9eb1ae509e"
  "rtl8159-1.fw|b72e6aeaea41549e29e3ecf0e13195dce9df65271058163583164a2de5ae6856"
  "rtl8159-2.fw|3526d9571ffb1b4e9ce9d0c4296ed473ba21ecc56956d56c03af83056634a691"
)
RTL_USB_FW_CHANGED=0

# rtl_usb_fw_dpkg_owned <path>: a Debian package ships <path> (also under
# the /lib alias merged /usr leaves in older package file lists).
rtl_usb_fw_dpkg_owned() {
  command -v dpkg-query >/dev/null || return 1
  dpkg-query -S -- "$1" >/dev/null 2>&1 || dpkg-query -S -- "${1#/usr}" >/dev/null 2>&1
}

# rtl_usb_fw_distro <name>: prints the distro's own <name>.{xz,zst}, or the
# plain <name> when a package owns it.
rtl_usb_fw_distro() {
  local ext
  for ext in xz zst; do
    if [[ -e ${RTL_USB_FW_DIR}/$1.${ext} ]]; then
      printf '%s\n' "${RTL_USB_FW_DIR}/$1.${ext}"
      return 0
    fi
  done
  if [[ -e ${RTL_USB_FW_DIR}/$1 ]] && rtl_usb_fw_dpkg_owned "${RTL_USB_FW_DIR}/$1"; then
    printf '%s\n' "${RTL_USB_FW_DIR}/$1"
    return 0
  fi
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
      if [[ ${distro} != "${dst}" ]] && rtl_usb_fw_is_ours "${dst}" "${sha}"; then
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
  local distro
  if distro=$(rtl_usb_fw_distro "$1"); then
    [[ ${distro} == "${RTL_USB_FW_DIR}/$1" ]] || ! rtl_usb_fw_is_ours "${RTL_USB_FW_DIR}/$1" "$2"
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

# keep_installed <command|deb:package|flatpak:app-id>: with --no-upgrade,
# succeed (and skip the installer) when the tool is already present;
# otherwise fail so it runs.
tool_present() {
  case $1 in
    deb:*) deb_installed "${1#deb:}" ;;
    flatpak:*) flatpak info --system "${1#flatpak:}" >/dev/null 2>&1 ;;
    *) PATH="${HOME}/.local/bin:${PATH}" command -v "$1" >/dev/null ;;
  esac
}
keep_installed() {
  (( NO_UPGRADE )) && tool_present "$1" || return 1
  note "${1#*:}: installed; kept at its current version (--no-upgrade)"
}

# Per-user rustup is the only Rust source on every platform. Debian's rustup
# package (rustup itself plus the cargo/rustc proxies in /usr/bin) Conflicts
# with the distro toolchain packages, so an installed toolchain is purged in
# the same transaction that installs rustup; apt removes whatever depends on
# it too, which is only Rust-family packages.
replace_distro_rust() {
  local pkg installed=() removals=()
  for pkg in "${DISTRO_RUST_PKGS[@]}"; do
    deb_installed "${pkg}" && installed+=("${pkg}")
  done
  if (( ! ${#installed[@]} )); then
    note "distro Rust packages: absent"
    return 0
  fi
  for pkg in "${installed[@]}"; do removals+=("${pkg}-"); done
  apt_get install --purge rustup "${removals[@]}" \
    || die "could not replace the distro Rust packages with rustup: ${installed[*]}"
  for pkg in "${installed[@]}"; do
    ! deb_installed "${pkg}" || die "distro package ${pkg} is still installed"
  done
  deb_installed rustup || die "rustup was not installed in place of the distro Rust packages"
  note "distro Rust replaced by rustup: ${installed[*]}"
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

#--- Profile selection, dry-run plan, and read-only check -------------------
SELECTED_PKGS=()
SELECTED_FLATPAKS=()
SELECTED_SERVICES=()
SELECTED_REPOS=()
SELECTED_TOOLS=()
FIREWALL_LAN_SERVICES=()
MANAGED_FILES=()
RUST_COMPONENTS=(rustfmt clippy rust-analyzer)
RUST_TOOLCHAIN=stable-${ARCH}-unknown-linux-gnu
# Debian's toolchain packages, which its rustup package Conflicts with.
DISTRO_RUST_PKGS=(rustc cargo rust-clippy rustfmt rust-analyzer rust-src rust-gdb
  rust-lldb rust-doc)
ENVIRONMENT=metal
IS_GUEST=0
IS_ANDROID=0
CODENAME=trixie
COCKPIT_FILES_PKG=cockpit-files

# resolve_environment: ENVIRONMENT/IS_GUEST/IS_ANDROID from --guest (auto
# detects), and CODENAME from os-release (trixie for a plan made on another
# system).
resolve_environment() {
  case ${GUEST} in
    auto) ENVIRONMENT=$(detect_environment) ;;
    none) ENVIRONMENT=metal ;;
    *) ENVIRONMENT=${GUEST} ;;
  esac
  if [[ ${ENVIRONMENT} == metal ]]; then IS_GUEST=0; else IS_GUEST=1; fi
  if [[ ${ENVIRONMENT} == android ]]; then IS_ANDROID=1; else IS_ANDROID=0; fi
  read_os_release || true
  if [[ ${OS_ID} == debian && -n ${OS_CODENAME} ]]; then CODENAME=${OS_CODENAME}; else CODENAME=trixie; fi
  # cockpit-files reached Debian 13 through backports.
  if [[ ${CODENAME} == trixie ]]; then
    COCKPIT_FILES_PKG=cockpit-files/trixie-backports
  else
    COCKPIT_FILES_PKG=cockpit-files
  fi
}

select_profile() {
  local repo
  SELECTED_PKGS=("${PKGS[@]}")
  SELECTED_FLATPAKS=("${FLATPAKS[@]}")
  SELECTED_SERVICES=()
  SELECTED_REPOS=(vscode charm sing-box github-cli microsoft-prod wazuh)
  SELECTED_TOOLS=(agy claude codex zed uv speedtest
    tributary balun switchworks crossdock carryout transom)
  FIREWALL_LAN_SERVICES=()
  # Config payloads as source under files/|destination (--check compares
  # content). Rendered files (debian.sources, /etc/clamav/clamd.conf, the
  # workstation-lan zone, ossec.conf, ~/.config/weston.ini) have their own
  # apply and check logic.
  MANAGED_FILES=(
    "bashrc|${HOME}/.bashrc"
    "vimrc|${HOME}/.vimrc"
    "etc/locale.conf|/etc/locale.conf"
    "etc/sysctl.d/99-inotify.conf|/etc/sysctl.d/99-inotify.conf"
    "etc/bash.bashrc|/etc/bash.bashrc"
  )
  if (( ! IS_ANDROID )); then
    SELECTED_PKGS+=("${PKGS_NON_ANDROID[@]}")
    (( IS_AMD64 )) || SELECTED_PKGS+=("${PKGS_NON_ANDROID_ARM64[@]}")
    SELECTED_REPOS=(vscode google-chrome charm sing-box github-cli microsoft-prod wazuh)
    SELECTED_TOOLS=(antigravity "${SELECTED_TOOLS[@]}")
    MANAGED_FILES=(
      "etc/default/google-chrome|/etc/default/google-chrome"
      "etc/apt/apt.conf.d/52-workstation-unattended-upgrades|/etc/apt/apt.conf.d/52-workstation-unattended-upgrades"
      "${MANAGED_FILES[@]}"
    )
  else
    MANAGED_FILES+=(
      "etc/profile.d/90-android-guest-caches.sh|/etc/profile.d/90-android-guest-caches.sh"
      "etc/profile.d/91-android-guest-display.sh|/etc/profile.d/91-android-guest-display.sh"
      "etc/systemd/user-environment-generators/90-android-guest-display|/etc/systemd/user-environment-generators/90-android-guest-display"
    )
  fi
  if (( IS_AMD64 )); then
    SELECTED_TOOLS+=(platform-tools)
    SELECTED_FLATPAKS+=("${FLATPAKS_AMD64[@]}")
  fi
  if (( ! IS_GUEST )); then
    SELECTED_PKGS+=("${PKGS_METAL[@]}" "${COCKPIT_FILES_PKG}")
    (( ! IS_AMD64 )) || SELECTED_PKGS+=("${PKGS_METAL_AMD64[@]}")
    SELECTED_SERVICES=("${SERVICES[@]}")
    # The same LAN services as Fedora's workstation-lan zone (see there).
    FIREWALL_LAN_SERVICES=(ssh cockpit rdp ipp-client mdns iperf3
      hdhomerun-discovery jellyfin-discovery lancache nfs mountd rpc-bind samba)
    MANAGED_FILES+=(
      "etc/apt/apt.conf.d/53-workstation-auto-reboot|/etc/apt/apt.conf.d/53-workstation-auto-reboot"
      "etc/systemd/zram-generator.conf|/etc/systemd/zram-generator.conf"
      "etc/dconf/profile/user|/etc/dconf/profile/user"
      "etc/dconf/db/gdm.d/10-font-settings|/etc/dconf/db/gdm.d/10-font-settings"
      "etc/dconf/db/local.d/00-workstation|/etc/dconf/db/local.d/00-workstation"
      "etc/xdg/gnome-mimeapps.list|/etc/xdg/gnome-mimeapps.list"
      "etc/dconf/db/local.d/10-shell-debian|/etc/dconf/db/local.d/10-shell"
      "usr/local/share/icons/gnome-adwaita/index.theme|/usr/local/share/icons/gnome-adwaita/index.theme"
      "etc/audit/rules.d/50-workstation.rules|/etc/audit/rules.d/50-workstation.rules"
      "etc/aide.conf|${AIDE_CONF}"
      "etc/firewalld/zones/workstation.xml|/etc/firewalld/zones/workstation.xml"
      "etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf|/etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf"
      "etc/systemd/system/clamav-media-scan.service|/etc/systemd/system/clamav-media-scan.service"
      "etc/systemd/system/clamav-media-scan.service.d/50-debian-workstation.conf|/etc/systemd/system/clamav-media-scan.service.d/50-debian-workstation.conf"
      "usr/local/libexec/clamav-media-scan|/usr/local/libexec/clamav-media-scan"
      "etc/apparmor.d/local/usr.sbin.clamd|/etc/apparmor.d/local/usr.sbin.clamd"
      "etc/systemd/system/aide-check.service|/etc/systemd/system/aide-check.service"
      "etc/systemd/system/aide-check.timer|/etc/systemd/system/aide-check.timer"
      "etc/systemd/system/freon-sensors.service|/etc/systemd/system/freon-sensors.service"
      "usr/local/libexec/freon-sensors|/usr/local/libexec/freon-sensors"
    )
    for repo in "${FIREWALLD_SERVICE_FILES[@]}"; do
      MANAGED_FILES+=("etc/firewalld/services/${repo}.xml|/etc/firewalld/services/${repo}.xml")
    done
  fi
  if [[ ${PROFILE} == full ]]; then
    SELECTED_PKGS+=("${PKGS_FULL[@]}")
    SELECTED_FLATPAKS+=("${FLATPAKS_FULL[@]}")
    SELECTED_SERVICES+=("${SERVICES_FULL[@]}")
    SELECTED_REPOS+=(plex)
    SELECTED_TOOLS+=(navidrome owntone)
    FIREWALL_LAN_SERVICES+=(navidrome owntone transmission plexmediaserver)
    MANAGED_FILES+=(
      "etc/systemd/system/owntone.service.d/50-debian-workstation.conf|/etc/systemd/system/owntone.service.d/50-debian-workstation.conf"
    )
    if (( IS_AMD64 )); then
      SELECTED_PKGS+=("${PKGS_FULL_AMD64[@]}")
      # Steam's in-home streaming, with the client it opens for.
      FIREWALL_LAN_SERVICES+=(steam-streaming)
    fi
  fi
  for repo in "${SELECTED_REPOS[@]}"; do
    MANAGED_FILES=("etc/apt/sources.list.d/workstation-${repo}.sources|${APT_SOURCES_DIR}/workstation-${repo}.sources" "${MANAGED_FILES[@]}")
  done
}

print_plan() {
  local entry repo
  printf 'Profile: %s; mode: dry-run (offline; no sudo, network, or writes)\n' "${PROFILE}"
  printf 'Environment: %s%s; architecture: %s (%s); Debian %s\n' "${ENVIRONMENT}" \
    "$( [[ ${GUEST} == auto ]] && echo ' (detected)' || echo ' (--guest)')" "${ARCH}" "${DEB_ARCH:-unsupported}" "${CODENAME}"
  printf 'Upgrades: %s\n' \
    "$( (( NO_UPGRADE )) && echo 'skipped (--no-upgrade)' || echo 'apt-get full-upgrade + flatpak update')"
  if (( IS_GUEST )); then
    printf 'GUEST: the host owns the kernel, firmware, display, audio, network, firewall, boot\n'
    printf '       and host taskbar/Shelf pinning; skipped here: GNOME/GDM, services, zram,\n'
    printf '       firmware, ClamAV, firewalld, auditd, AIDE, Cockpit and automatic reboots\n'
    if (( IS_ANDROID )); then
      printf '       Android/Googlebook tailoring: host-native Antigravity Desktop, Chrome and\n'
      printf '       Chromium, USB/L2 tools, heavy media/cross-compile/high-fan-out packages\n'
      printf '       (fonts-noto-cjk, libboost-all-dev, maven) and background\n'
      printf '       unattended-upgrades are skipped; caches target local ext4; Weston panel\n'
      printf '       launchers are rendered into ~/.config/weston.ini\n'
    fi
  fi
  printf 'PLAN: purge Lutris (~/Games and its settings stay) and Node.js/npm (with unused dependencies); retire OpenCode (native ~/.opencode/bin, its shell PATH lines, desktop AppImage/launcher) and goose (~/.local/bin/goose, its Flatpak; its config stays)\n'
  printf 'PLAN: remove other sources files for the repositories below (apt rejects one repository with two keys); stop at one that mixes them with other entries\n'
  printf 'PLAN: %d vendor apt repositories (deb822, keys pinned by fingerprint in %s):\n' "${#SELECTED_REPOS[@]}" "${APT_KEYRING_DIR}"
  for repo in "${SELECTED_REPOS[@]}"; do
    printf '  %s (%s)\n' "${repo}" "$(apt_repo_field "${repo}" 4)"
  done
  printf 'PLAN: %s rendered for %s (%s; security from %s); Debian entries in %s commented out%s\n' \
    "${DEBIAN_SOURCES}" "${CODENAME}" "${DEBIAN_MIRROR}" "${DEBIAN_SECURITY_MIRROR}" "${DEBIAN_LIST}" \
    "$( (( IS_GUEST )) && echo " (ChromeOS's cros.list is never touched)" || true )"
  if [[ ${PROFILE} == full ]] && (( IS_AMD64 )); then
    printf 'PLAN: dpkg --add-architecture i386 (Steam and its 32-bit libraries)\n'
  fi
  printf 'PLAN: debconf answers (VS Code keeps our sources file%s%s%s, en_US.UTF-8)\n' \
    "$( (( IS_GUEST )) || echo ', clamav-daemon leaves clamd.conf to us')" \
    "$( (( IS_ANDROID )) || echo ', unattended-upgrades on')" \
    "$( (( IS_GUEST )) && echo ', man-db triggers deferred to man-db.timer')"
  printf 'PLAN: CA-bundle symlinks %s -> %s\n' "${CA_BUNDLE_LINKS[*]}" "${CA_BUNDLE}"
  printf 'PLAN: replace installed distro Rust packages (%s) with rustup in one transaction\n' "${DISTRO_RUST_PKGS[*]}"
  if (( IS_AMD64 )); then
    printf 'PLAN: purge distro Android platform-tools (%s) and install Google official stable platform-tools into ~/.local/share/android-platform-tools (linked into ~/.local/bin)\n' "${DISTRO_ANDROID_TOOLS_PKGS[*]}"
  fi
  printf 'PLAN: apt-get install %d packages:\n' "${#SELECTED_PKGS[@]}"
  printf '  %s\n' "${SELECTED_PKGS[@]}"
  printf 'PLAN: jm2 release packages (%s; SHA-256 from GitHub):\n' \
    "$( (( NO_UPGRADE )) && echo 'missing only' || echo 'latest release')"
  for entry in "${JM2_DEBS[@]}"; do
    printf '  %s-%s.deb (%s)\n' "${entry#*|}" "${DEB_ARCH:-ARCH}" "${entry%%|*}"
  done
  printf '  transom-linux-%s.flatpak (%s; Flatpak bundle)\n' "${ARCH}" "${TRANSOM_REPO}"
  if [[ ${PROFILE} == full ]]; then
    printf 'PLAN: Navidrome (latest release .deb, SHA-256 from GitHub); OwnTone built into a .deb\n'
    printf '      from its verified release tarball with files/deb/owntone (rebuilt after a Debian upgrade)\n'
  fi
  printf 'PLAN: native vendor tools (%s):\n' \
    "$( (( NO_UPGRADE )) && echo 'missing only' || echo 'latest verified release')"
  printf '  %s\n' "${SELECTED_TOOLS[@]}"
  printf 'PLAN: rustup stable toolchain (minimal) + %s\n' "${RUST_COMPONENTS[*]}"
  printf 'PLAN: flathub + %d flatpaks:\n' "${#SELECTED_FLATPAKS[@]}"
  printf '  %s\n' "${SELECTED_FLATPAKS[@]}"
  printf 'PLAN: managed files:\n'
  for entry in "${MANAGED_FILES[@]}"; do
    printf '  %s -> %s\n' "files/${entry%%|*}" "${entry#*|}"
  done
  printf "PLAN: divert Debian's /etc/bash.bashrc to %s; en_US.UTF-8 in /etc/locale.gen (locale-gen);\n" "${BASHRC_DIVERT}"
  printf '      /etc/default/locale linked to /etc/locale.conf (as Debian 13 relinks it at boot)\n'
  if (( IS_ANDROID )); then
    printf 'PLAN: unattended-upgrades: skipped in an android guest (avoid low-RAM / dpkg lock contention)\n'
    printf 'PLAN: Android linux_vm_manager network guard (when linux_vm_manager.service is present): disable networkd/resolved sleep watchdogs and set FallbackDNS (and disable cloud-init/netplan DHCP / mark en* unmanaged only when en* is static, not DHCP)\n'
    printf 'PLAN: Weston panel launchers -> %s (managed fenced block; preserves stock [libinput]/[core]/[shell] and host taskbar pinning is host-owned)\n' "$(weston_ini_path)"
  else
    printf 'PLAN: unattended-upgrades applies every update (%s)%s\n' "${UPDATE_TIMERS[*]}" \
      "$( (( IS_GUEST )) && echo '; no automatic reboot in a guest' || echo ', rebooting when one needs it')"
  fi
  if (( IS_GUEST )); then
    printf 'PLAN: guest repair: if a prior run applied bare-metal defaults here, update legacy bare-metal\n'
    printf '      debian.sources, disable bare-metal services (keeping ssh.service), reset default.target to\n'
    printf '      multi-user.target, purge bare-metal packages (restoring stock pulseaudio when displaced)\n'
    printf '      and clean retired guest extras\n'
  fi
  if (( ! IS_GUEST )); then
    printf 'PLAN: enable %d services:\n' "${#SELECTED_SERVICES[@]}"
    printf '  %s\n' "${SELECTED_SERVICES[@]}"
    printf 'PLAN: graphical.target default, cockpit.socket\n'
    printf "PLAN: ClamAV: the freshclam daemon (Debian's one-shot freshclam units disabled) + one-time\n"
    printf '      DB bootstrap, clamav-daemon, notify-only on-access for\n'
    printf '      ~/Downloads, /media mount watcher (read-only scans; AppArmor lets clamd read /media)\n'
    printf 'PLAN: firewalld workstation default zone (ssh, plex-remote, dhcpv6-client, mdns; reject\n'
    printf '      otherwise) + workstation-lan source zone (%s):\n' "${LAN_SOURCES[*]}"
    printf '  %s\n' "${FIREWALL_LAN_SERVICES[*]}"
    printf 'PLAN: auditd with curated high-signal rules (no per-execve logging)\n'
    printf "PLAN: AIDE baseline over /etc, /usr/local, /root (%s; initialized once; aide-check.timer replaces Debian's dailyaidecheck.timer)\n" "${AIDE_CONF}"
    printf 'PLAN: Realtek USB Ethernet firmware -> %s: %s\n' "${RTL_USB_FW_DIR}" "${RTL_USB_FW[*]%%|*}"
    printf "      (SHA-256 checked; a packaged copy is the distro's); update-initramfs -u -k all when one changes\n"
    printf 'PLAN: GNOME defaults (local.d keyfiles above) + Freon sensors rendered for this CPU/GPU,\n'
    printf '      re-rendered at every boot by freon-sensors.service -> %s\n' "${FREON_SENSORS_KEYFILE}"
    printf 'PLAN: merge required extensions into a saved user enabled-extensions list;\n'
    printf '      reset a saved wallpaper equal to the distro default; default browser google-chrome.desktop\n'
    if [[ ${PROFILE} == full ]]; then
      printf 'PLAN: OwnTone + Navidrome index %s (a missing one links to the XDG music directory);\n' "${MEDIA_MUSIC_DIR}"
      printf '      OwnTone library name "%%h", MemoryMax=1G drop-in; %s gain ACL search permission on HOME when they lack it\n' \
        "${MEDIA_SERVICE_USERS[*]}"
      printf 'PLAN: GNOME app-grid Games folder (every launcher in the Game category) -> %s\n' "${GAMES_FOLDER_KEYFILE}"
    fi
    printf 'PLAN: publish ~/.config/monitors.xml to GDM when present; dconf update\n'
  fi
  printf 'PLAN: Wazuh agent from its repository, held at the installed version%s\n' \
    "$( if [[ -n ${WAZUH_MANAGER} ]]; then printf '; configured for %s and enabled' "${WAZUH_MANAGER}"; else printf '; left disabled (pass --wazuh-manager)'; fi )"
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

# default_locale_linked: /etc/default/locale is the link to /etc/locale.conf
# that Debian 13's systemd keeps there (any form that resolves to it).
DEFAULT_LOCALE_LINK=/etc/default/locale
default_locale_linked() {
  [[ -L ${DEFAULT_LOCALE_LINK} \
     && $(readlink -f -- "${DEFAULT_LOCALE_LINK}") == "${DEFAULT_LOCALE_LINK%/default/locale}/locale.conf" ]]
}

# check_unit_enabled <unit>...: CURRENT/DRIFT per unit.
check_unit_enabled() {
  local unit
  for unit in "$@"; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null; then
      check_report CURRENT "unit ${unit}"
    else
      check_report DRIFT "unit ${unit}"
    fi
  done
}

# check_security_state: read-only mirror of the bare-metal security steps.
# Rendered files are compared against the same deterministic rendering the
# apply steps install.
check_security_state() {
  if cmp -s <(render_clamd_config "${FILES}/etc/clamav/clamd.conf" "${HOME}/Downloads") \
      /etc/clamav/clamd.conf; then
    check_report CURRENT "file /etc/clamav/clamd.conf (rendered)"
  else
    check_report DRIFT "file /etc/clamav/clamd.conf (rendered)"
  fi
  check_file <(render_lan_zone "${FIREWALL_LAN_SERVICES[@]}") \
    /etc/firewalld/zones/workstation-lan.xml "file /etc/firewalld/zones/workstation-lan.xml (rendered)"
  check_unit_enabled clamav-freshclam.service clamav-daemon.service clamav-clamonacc.service \
    clamav-media-scan.service firewalld.service auditd.service aide-check.timer freon-sensors.service
  if systemctl is-enabled --quiet dailyaidecheck.timer 2>/dev/null; then
    check_report DRIFT "unit dailyaidecheck.timer: enabled (replaced by aide-check.timer)"
  fi
  local once
  for once in clamav-freshclam-once.timer clamav-freshclam-once.service; do
    if systemctl is-enabled --quiet "${once}" 2>/dev/null; then
      check_report DRIFT "unit ${once}: enabled (races the freshclam daemon)"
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
  # /var/lib/aide is not world-readable; ask sudo non-interactively.
  if sudo -n test -f /var/lib/aide/aide.db.gz 2>/dev/null; then
    check_report CURRENT "AIDE database"
  elif sudo -n true 2>/dev/null; then
    check_report NOTE "AIDE database: initialized on the next apply"
  else
    check_report NOTE "AIDE database: unverified (root-only /var/lib/aide; run sudo -v first)"
  fi
}

# check_wazuh_state: the agent is installed and held everywhere; enabled only
# with a manager.
check_wazuh_state() {
  if deb_installed wazuh-agent; then
    if [[ $(dpkg-query -W -f='${db:Status-Want}' wazuh-agent 2>/dev/null) == hold ]]; then
      check_report CURRENT "package wazuh-agent (held)"
    else
      check_report DRIFT "package wazuh-agent: not held (an agent newer than its manager cannot connect)"
    fi
  else
    check_report DRIFT "package wazuh-agent"
  fi
  if [[ -n ${WAZUH_MANAGER} ]]; then
    check_unit_enabled wazuh-agent.service
  else
    check_report NOTE "wazuh-agent: manager not configured (pass --wazuh-manager to enable)"
  fi
}

check_state() {
  local entry pkg id repo tool src dst status name action version
  printf 'Profile: %s; mode: check (read-only); environment: %s\n' "${PROFILE}" "${ENVIRONMENT}"
  while read -r action dst; do
    if [[ ${action} == remove ]]; then
      check_report DRIFT "${dst}: configures a managed repository with another key (removed on apply)"
    else
      check_report DRIFT "${dst}: configures a managed repository with another key beside other entries (edit it by hand)"
    fi
  done < <(apt_source_duplicates)
  for repo in "${SELECTED_REPOS[@]}"; do
    dst=${APT_KEYRING_DIR}/$(apt_repo_field "${repo}" 2)
    if apt_key_matches "${dst}" "$(apt_repo_field "${repo}" 4)"; then
      check_report CURRENT "key ${dst} (pinned)"
    else
      check_report DRIFT "key ${dst}: missing or not the pinned key(s)"
    fi
  done
  if cmp -s <(render_debian_sources "${CODENAME}") "${DEBIAN_SOURCES}"; then
    check_report CURRENT "file ${DEBIAN_SOURCES} (rendered)"
  else
    check_report DRIFT "file ${DEBIAN_SOURCES} (rendered)"
  fi
  if debian_list_active "${DEBIAN_LIST}"; then
    check_report DRIFT "file ${DEBIAN_LIST}: active Debian entries (replaced by ${DEBIAN_SOURCES})"
  fi
  if [[ ${PROFILE} == full ]] && (( IS_AMD64 )); then
    if grep -Fxq i386 <<<"$(dpkg --print-foreign-architectures 2>/dev/null)"; then
      check_report CURRENT "dpkg architecture i386"
    else
      check_report DRIFT "dpkg architecture i386"
    fi
  fi
  for pkg in "${SELECTED_PKGS[@]}"; do
    if deb_installed "${pkg%%/*}"; then
      check_report CURRENT "package ${pkg%%/*}"
    else
      check_report DRIFT "package ${pkg%%/*}"
    fi
  done
  for tool in "${SELECTED_TOOLS[@]}"; do
    case ${tool} in
      tributary|balun|switchworks|crossdock|carryout|navidrome|owntone) id=deb:${tool} ;;
      transom) id=flatpak:${TRANSOM_APP_ID} ;;
      claude) id=${HOME}/.local/bin/claude ;;
      *) id=${tool} ;;
    esac
    if [[ ${tool} == owntone ]] && tool_present "${id}" \
        && ! owntone_built_here "$(deb_version owntone)"; then
      check_report DRIFT "tool owntone (built for another Debian release)"
    elif [[ ${tool} == platform-tools ]]; then
      if android_platform_tools_installed; then
        check_report CURRENT "tool platform-tools"
      else
        check_report DRIFT "tool platform-tools"
      fi
    elif tool_present "${id}"; then
      check_report CURRENT "tool ${tool}"
    else
      check_report DRIFT "tool ${tool}"
    fi
  done
  rustup_state
  if (( RUSTUP_TOOLCHAIN_PRESENT && RUSTUP_DEFAULT_SET )); then
    for id in "${RUST_COMPONENTS[@]}"; do
      if [[ " ${RUSTUP_MISSING_COMPONENTS[*]} " == *" ${id} "* ]]; then
        check_report DRIFT "rustup component ${id}"
      else
        check_report CURRENT "rustup component ${id}"
      fi
    done
  else
    check_report DRIFT "rustup ${RUST_TOOLCHAIN} toolchain (default set: ${RUSTUP_DEFAULT_SET})"
  fi
  for pkg in "${DISTRO_RUST_PKGS[@]}"; do
    ! deb_installed "${pkg}" \
      || check_report DRIFT "distro package ${pkg}: installed (replaced by rustup)"
  done
  if (( IS_AMD64 )); then
    for pkg in "${DISTRO_ANDROID_TOOLS_PKGS[@]}"; do
      ! deb_installed "${pkg}" \
        || check_report DRIFT "distro package ${pkg}: installed (replaced by official Android platform-tools)"
    done
  fi
  [[ ! -e ${HOME}/.local/bin/opencode && ! -L ${HOME}/.local/bin/opencode ]] \
    || check_report DRIFT "${HOME}/.local/bin/opencode: present (OpenCode is replaced by Crush)"
  while read -r _ dst; do
    check_report DRIFT "${dst}: native OpenCode install (replaced by Crush)"
  done < <(native_opencode_leftovers "${HOME}")
  while read -r dst; do
    check_report DRIFT "goose: ${dst} installed (goose is retired)"
  done < <(goose_leftovers "${HOME}")
  ! deb_installed lutris \
    || check_report DRIFT "package lutris: installed (Lutris is retired)"
  for pkg in "${NODEJS_RETIRED_PKGS[@]}"; do
    ! deb_installed "${pkg}" \
      || check_report DRIFT "package ${pkg}: installed (Node.js/npm is retired)"
  done
  for id in "${SELECTED_FLATPAKS[@]}"; do
    if flatpak info --system "${id}" >/dev/null 2>&1; then
      check_report CURRENT "flatpak ${id}"
    else
      check_report DRIFT "flatpak ${id}"
    fi
  done
  for entry in "${MANAGED_FILES[@]}"; do
    src=${FILES}/${entry%%|*} dst=${entry#*|}
    check_file "${src}" "${dst}"
  done
  if bashrc_diverted; then
    check_report CURRENT "diversion /etc/bash.bashrc -> ${BASHRC_DIVERT}"
  else
    check_report DRIFT "diversion /etc/bash.bashrc -> ${BASHRC_DIVERT}"
  fi
  if locale_available; then
    check_report CURRENT "locale en_US.UTF-8"
  else
    check_report DRIFT "locale en_US.UTF-8"
  fi
  if default_locale_linked; then
    check_report CURRENT "link ${DEFAULT_LOCALE_LINK} -> /etc/locale.conf"
  else
    check_report DRIFT "link ${DEFAULT_LOCALE_LINK} -> /etc/locale.conf"
  fi
  for dst in "${CA_BUNDLE_LINKS[@]}"; do
    if [[ -L ${dst} && $(readlink -- "${dst}") == "${CA_BUNDLE}" ]]; then
      check_report CURRENT "symlink ${dst}"
    else
      check_report DRIFT "symlink ${dst}"
    fi
  done
  if (( IS_GUEST )); then
    check_guest_repair_state
  fi
  if (( IS_ANDROID )); then
    check_android_vm_network_state
    status=$(weston_ini_status)
    [[ -z ${status} ]] || check_report "${status%% *}" "${status#* }"
  else
    check_unit_enabled "${UPDATE_TIMERS[@]}"
  fi
  if (( ! IS_GUEST )); then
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
    check_unit_enabled "${SELECTED_SERVICES[@]}" cockpit.socket
    if [[ $(systemctl get-default 2>/dev/null) == graphical.target ]]; then
      check_report CURRENT "default target graphical.target"
    else
      check_report DRIFT "default target graphical.target"
    fi
    check_security_state
  fi
  check_wazuh_state
  version=$(deb_version wazuh-agent)
  [[ -z ${version} ]] || check_report NOTE "wazuh-agent ${version} (held; the manager must be at least this version)"
  if (( CHECK_DRIFT )); then
    printf 'Result: drift found\n'
    return 2
  fi
  printf 'Result: converged\n'
}

resolve_environment
if (( IS_GUEST )) && [[ ${PROFILE} == full ]]; then
  die "--profile full is for bare metal: in a ${ENVIRONMENT} guest the host owns the hardware, display and network its games and media servers need (use --profile core, or --guest none if detection is wrong)"
fi
select_profile
if [[ ${MODE} == dry-run ]]; then
  print_plan
  exit 0
fi

#--- Preflight --------------------------------------------------------------
[[ ${EUID} -ne 0 ]] || die "Run as your normal user, not root (sudo is used where needed)."
[[ -d ${FILES} ]] || die "Payload directory not found: ${FILES}"
read_os_release || die "could not read /etc/os-release"
release_problem=$(debian_release_problem)
[[ -z ${release_problem} ]] || die "${release_problem}"
[[ -n ${DEB_ARCH} ]] || die "Debian on amd64 or arm64 is required (found ${ARCH})."
# Freon's sensor renderer, shared with freon-sensors.service.
# shellcheck source=files/usr/local/libexec/freon-sensors
source "${FILES}/usr/local/libexec/freon-sensors" || die "could not load ${FILES}/usr/local/libexec/freon-sensors"
if [[ ${MODE} == check ]]; then
  command -v dpkg-query >/dev/null || die "dpkg-query is required."
  check_status=0
  check_state || check_status=$?
  exit "${check_status}"
fi
command -v sudo >/dev/null || die "sudo is required."
command -v apt-get >/dev/null || die "apt-get is required."
command -v sha256sum >/dev/null || die "sha256sum is required."
case ${ARCH} in
  x86_64)
    SPEEDTEST_ARCHIVE_SHA256=${SPEEDTEST_ARCHIVE_SHA256_X86_64}
    SPEEDTEST_BINARY_SHA256=${SPEEDTEST_BINARY_SHA256_X86_64}
    ANTIGRAVITY_DESKTOP_MANIFEST_URL=${ANTIGRAVITY_DESKTOP_MANIFEST_BASE}/latest-x64-linux.yml
    ANTIGRAVITY_DESKTOP_URL_SUFFIX=/linux-x64/Antigravity.AppImage
    ANTIGRAVITY_CLI_MANIFEST_URL=${ANTIGRAVITY_CLI_MANIFEST_BASE}/linux_amd64.json
    ANTIGRAVITY_CLI_URL_SUFFIX=/linux-x64/cli_linux_x64.tar.gz
    ZED_ARCH=x86_64
    ;;
  aarch64)
    SPEEDTEST_ARCHIVE_SHA256=${SPEEDTEST_ARCHIVE_SHA256_AARCH64}
    SPEEDTEST_BINARY_SHA256=${SPEEDTEST_BINARY_SHA256_AARCH64}
    ANTIGRAVITY_DESKTOP_MANIFEST_URL=${ANTIGRAVITY_DESKTOP_MANIFEST_BASE}/latest-arm64-linux-arm64.yml
    ANTIGRAVITY_DESKTOP_URL_SUFFIX=/linux-arm/Antigravity.AppImage
    ANTIGRAVITY_CLI_MANIFEST_URL=${ANTIGRAVITY_CLI_MANIFEST_BASE}/linux_arm64.json
    ANTIGRAVITY_CLI_URL_SUFFIX=/linux-arm/cli_linux_arm64.tar.gz
    ZED_ARCH=aarch64
    ;;
esac
log "Debian ${OS_VERSION_ID} (${CODENAME}) on ${ARCH} (environment: ${ENVIRONMENT}; profile: ${PROFILE}$( (( NO_UPGRADE )) && echo '; --no-upgrade'))"

WORK_DIR=$(mktemp -d)
SUDO_KEEPALIVE=
cleanup() {
  (( ${#APT_VM_OPTS[@]} )) && sync 2>/dev/null || true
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

prepare_vm_apt_opts

# curl and gpg fetch and verify the repository keys; a minimal image may
# lack either.
REPO_PREREQS=()
command -v curl >/dev/null || REPO_PREREQS+=(curl)
command -v gpg >/dev/null || REPO_PREREQS+=(gpg)
[[ -f ${CA_BUNDLE} ]] || REPO_PREREQS+=(ca-certificates)
if (( ${#REPO_PREREQS[@]} )); then
  log "Installing repository prerequisites: ${REPO_PREREQS[*]}"
  apt_get update || die "apt-get update failed"
  apt_get install "${REPO_PREREQS[@]}" || die "could not install ${REPO_PREREQS[*]}"
fi

#--- 0. Guest repair (prior mis-detected bare-metal / pre-tailoring run) ----
if (( IS_GUEST )); then
  repair_guest_from_metal
fi
if (( IS_ANDROID )); then
  if android_linux_vm_manager_present; then
    log "Android VM network guard (linux_vm_manager)"
    configure_android_vm_network
  fi
  retire_android_guest_extras
fi

#--- 1. Repositories --------------------------------------------------------
log "Repositories"
retire_duplicate_apt_sources
render_debian_sources "${CODENAME}" >"${WORK_DIR}/debian.sources"
put_file -s "${WORK_DIR}/debian.sources" "${DEBIAN_SOURCES}"
if debian_list_active "${DEBIAN_LIST}"; then
  render_debian_list "${DEBIAN_LIST}" >"${WORK_DIR}/sources.list"
  put_file -s "${WORK_DIR}/sources.list" "${DEBIAN_LIST}"
  note "${DEBIAN_LIST}: Debian entries commented out (${DEBIAN_SOURCES} replaces them)"
fi
sudo install -d -m 0755 "${APT_KEYRING_DIR}"
for repo in "${SELECTED_REPOS[@]}"; do
  import_apt_key "${repo}"
  put_file -s "${FILES}/etc/apt/sources.list.d/workstation-${repo}.sources" \
    "${APT_SOURCES_DIR}/workstation-${repo}.sources"
done
if (( ! IS_ANDROID )); then
  # Chrome's package writes its own sources file unless this says not to.
  put_file -s "${FILES}/etc/default/google-chrome" /etc/default/google-chrome
fi
preseed_debconf
if [[ ${PROFILE} == full ]] && (( IS_AMD64 )); then
  if grep -Fxq i386 <<<"$(dpkg --print-foreign-architectures)"; then
    note "dpkg architecture i386: enabled"
  else
    sudo dpkg --add-architecture i386 || die "could not add the i386 architecture"
    note "dpkg architecture i386: enabled now"
  fi
fi
# --error-on=any: a repository that fails to download or verify stops the
# run instead of leaving its packages silently stale.
apt_get update --error-on=any || die "apt-get update failed"

#--- 2. CA bundle paths -----------------------------------------------------
log "CA bundle symlinks"
for ca_link in "${CA_BUNDLE_LINKS[@]}"; do
  sudo install -d -m 0755 "${ca_link%/*}"
  ensure_symlink -s "${CA_BUNDLE}" "${ca_link}"
done

#--- 3. Packages ------------------------------------------------------------
# Before the upgrade, so retired Lutris and Node.js/npm are not updated first.
log "Lutris retirement"
purge_lutris_debian

log "Node.js/npm retirement"
purge_nodejs_debian

if (( IS_AMD64 )); then
  log "Distro Android platform-tools retirement (replaced by Google's official release)"
  purge_distro_android_tools_debian
fi

log "Rust packages (rustup replaces the distro toolchain)"
replace_distro_rust

prepare_backports_preferences

if (( NO_UPGRADE )); then
  log "Skipping apt package updates (--no-upgrade)"
else
  log "Applying all available apt package updates"
  apt_get full-upgrade || die "apt-get full-upgrade failed"
fi

log "Package set (${PROFILE}, ${ENVIRONMENT}: ${#SELECTED_PKGS[@]} packages)"
apt_install_args=()
(( ! NO_UPGRADE )) || apt_install_args+=(--no-upgrade)
apt_get install "${apt_install_args[@]}" "${SELECTED_PKGS[@]}" \
  || die "could not install the package set"
if (( GUEST_AUTOREMOVE_NEEDED )); then
  log "Reclaiming orphaned dependencies from guest repair"
  apt_get autoremove --purge || die "apt-get autoremove failed after guest repair"
fi
(( ${#APT_VM_OPTS[@]} )) && sync
for required_command in base64 git jq od python3 sha1sum sha512sum; do
  command -v "${required_command}" >/dev/null \
    || die "release resolution requires ${required_command}"
done

log "jm2 tools (verified GitHub release packages)"
for jm2_deb in "${JM2_DEBS[@]}"; do
  install_release_deb "${jm2_deb%%|*}" "${jm2_deb#*|}"
done

if [[ ${PROFILE} == full ]]; then
  log "Navidrome (verified official release package)"
  keep_installed deb:navidrome || install_navidrome

  log "OwnTone (verified upstream release, built as a .deb)"
  keep_installed deb:owntone || install_owntone
fi

#--- 4. Native developer tools ---------------------------------------------
# --no-upgrade resolves upstream releases only when a tool is still missing.
if (( IS_ANDROID )); then
  if (( ! NO_UPGRADE )) || ! tool_present agy || ! tool_present zed; then
    log "Resolving latest verified native developer-tool releases (Android/Googlebook guest)"
    resolve_android_native_tool_releases
  fi
  log "Antigravity CLI (Antigravity Desktop runs natively on the Android/Googlebook host)"
  keep_installed agy || install_antigravity_cli
else
  if (( ! NO_UPGRADE )) || ! tool_present antigravity || ! tool_present agy \
      || ! tool_present zed; then
    log "Resolving latest verified native developer-tool releases"
    resolve_native_tool_releases
  fi
  log "Antigravity 2.0+ desktop + CLI"
  keep_installed antigravity || install_antigravity_desktop
  keep_installed agy || install_antigravity_cli
fi

# Crush, which replaces both, is a package from Charm's signed repository
# (step 3).
log "OpenCode retirement (replaced by Crush)"
remove_legacy_opencode_debian
log "goose retirement (CLI and Desktop)"
remove_goose_debian

# OpenAI's supported standalone installer resolves the current native release
# and validates its published checksums before activating it under ~/.local.
log "Codex CLI (official standalone release)"
keep_installed codex || install_codex_cli

# Anthropic's native install updates itself in the background.
log "Claude Code (official native release)"
if (( NO_UPGRADE )) && [[ -x ${HOME}/.local/bin/claude ]]; then
  note "claude: installed; kept at its current version (--no-upgrade)"
else
  install_claude_cli
fi

# Debian has no Zed package. Install Zed's official release archive only
# after checking the digest published with the GitHub asset.
log "Zed (verified official native release)"
keep_installed zed || install_zed

log "uv (verified official release)"
keep_installed uv || install_uv

if (( IS_AMD64 )); then
  log "Android SDK Platform-Tools (verified official stable release)"
  if (( NO_UPGRADE )) && android_platform_tools_installed; then
    note "platform-tools: installed; kept at its current version (--no-upgrade)"
  else
    install_android_platform_tools
  fi
fi

refresh_desktop_databases

expected_commands=(agy carryout claude code codex crossdock crush pwsh uv zed)
(( IS_ANDROID )) || expected_commands=(antigravity "${expected_commands[@]}")
(( ! IS_AMD64 )) || expected_commands+=(adb fastboot)
for command_name in "${expected_commands[@]}"; do
  PATH="${HOME}/.local/bin:${PATH}" command -v "${command_name}" >/dev/null \
    || die "expected workstation command is unavailable: ${command_name}"
done

#--- 5. Rust (rustup only) --------------------------------------------------
log "Rust via rustup (stable + ${RUST_COMPONENTS[*]})"
configure_rustup_toolchain

#--- 6. speedtest CLI -------------------------------------------------------
log "Ookla speedtest CLI"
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
log "Transom (verified release Flatpak bundle)"
install_transom_flatpak

#--- 8. Dotfiles and system config ------------------------------------------
log "Dotfiles"
put_file "${FILES}/bashrc" "${HOME}/.bashrc"
put_file "${FILES}/vimrc"  "${HOME}/.vimrc"

log "System config"
ensure_locale
# Debian 13's systemd (tmpfiles.d/debian.conf: L+ /etc/default/locale) makes
# /etc/default/locale a link to /etc/locale.conf at every boot, so the
# managed file is /etc/locale.conf, and the link is made now rather than at
# the next boot (pam_env and update-locale read and write through it).
put_file -s "${FILES}/etc/locale.conf" /etc/locale.conf
if default_locale_linked; then
  note "${DEFAULT_LOCALE_LINK} -> ../locale.conf: up to date"
else
  sudo ln -sfn -- ../locale.conf "${DEFAULT_LOCALE_LINK}" \
    || die "could not link ${DEFAULT_LOCALE_LINK} to /etc/locale.conf"
  note "${DEFAULT_LOCALE_LINK} -> ../locale.conf: linked"
fi
put_file -s "${FILES}/etc/sysctl.d/99-inotify.conf" /etc/sysctl.d/99-inotify.conf
if (( PUT_FILE_CHANGED )); then
  sudo sysctl -q -p /etc/sysctl.d/99-inotify.conf
fi
# The Arch-style colour prompt. Debian's non-login shells (a desktop or guest
# terminal) read /etc/bash.bashrc but never /etc/profile.d, so the managed
# file takes bash.bashrc's place and Debian's copy is diverted.
ensure_bashrc_diversion
put_file -s "${FILES}/etc/bash.bashrc" /etc/bash.bashrc
if (( IS_ANDROID )); then
  put_file -s "${FILES}/etc/profile.d/90-android-guest-caches.sh" /etc/profile.d/90-android-guest-caches.sh
  put_file -s "${FILES}/etc/profile.d/91-android-guest-display.sh" /etc/profile.d/91-android-guest-display.sh
  put_file -s "${FILES}/etc/systemd/user-environment-generators/90-android-guest-display" /etc/systemd/user-environment-generators/90-android-guest-display 0755
  (( PUT_FILE_CHANGED )) && WESTON_ENV_CHANGED=1
fi
if (( IS_GUEST )); then
  note "zram and Realtek USB firmware: skipped in a ${ENVIRONMENT} guest (the host owns memory and hardware)"
else
  put_file -s "${FILES}/etc/systemd/zram-generator.conf" /etc/systemd/zram-generator.conf

  log "Realtek USB Ethernet firmware (RTL8157, RTL8159)"
  apply_rtl_usb_firmware
  if (( RTL_USB_FW_CHANGED )); then
    # initramfs-tools copies the firmware of the modules it includes, so an
    # initramfs that carries r8152 picks the change up.
    sudo update-initramfs -u -k all || die "update-initramfs failed"
    note "initramfs images updated"
  fi
fi

#--- 9. Services ------------------------------------------------------------
if (( IS_ANDROID )); then
  log "Automatic OS updates: skipped in an android guest (avoid low-RAM / dpkg lock contention)"
else
  log "Automatic OS updates (unattended-upgrades: every available update)"
  put_file -s "${FILES}/etc/apt/apt.conf.d/52-workstation-unattended-upgrades" \
    /etc/apt/apt.conf.d/52-workstation-unattended-upgrades
  if (( IS_GUEST )); then
    # The host restarts the guest VM; an update never reboots it from inside.
    note "automatic reboots: off in a ${ENVIRONMENT} guest"
  else
    put_file -s "${FILES}/etc/apt/apt.conf.d/53-workstation-auto-reboot" \
      /etc/apt/apt.conf.d/53-workstation-auto-reboot
  fi
  for unit in "${UPDATE_TIMERS[@]}"; do
    enable_unit "${unit}"
  done
fi

if (( IS_GUEST )); then
  log "Services, ClamAV, firewall, auditd, AIDE: skipped in a ${ENVIRONMENT} guest (the host owns them)"
else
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

  #--- 10. ClamAV ------------------------------------------------------------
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
  put_file -s "${FILES}/etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf" \
    /etc/systemd/system/clamav-clamonacc.service.d/50-debian-workstation.conf
  (( PUT_FILE_CHANGED )) && CLAMONACC_CONF_CHANGED=1 SYSTEMD_RELOAD=1
  MEDIA_SCAN_CHANGED=0
  put_file -s "${FILES}/usr/local/libexec/clamav-media-scan" /usr/local/libexec/clamav-media-scan 0755
  (( PUT_FILE_CHANGED )) && MEDIA_SCAN_CHANGED=1
  put_file -s "${FILES}/etc/systemd/system/clamav-media-scan.service" /etc/systemd/system/clamav-media-scan.service
  (( PUT_FILE_CHANGED )) && MEDIA_SCAN_CHANGED=1 SYSTEMD_RELOAD=1
  put_file -s "${FILES}/etc/systemd/system/clamav-media-scan.service.d/50-debian-workstation.conf" \
    /etc/systemd/system/clamav-media-scan.service.d/50-debian-workstation.conf
  (( PUT_FILE_CHANGED )) && MEDIA_SCAN_CHANGED=1 SYSTEMD_RELOAD=1
  # clamd's AppArmor profile reads home directories only; the media scan
  # passes it descriptors for files under /media.
  put_file -s "${FILES}/etc/apparmor.d/local/usr.sbin.clamd" /etc/apparmor.d/local/usr.sbin.clamd
  if (( PUT_FILE_CHANGED )) && command -v aa-enabled >/dev/null && aa-enabled --quiet 2>/dev/null; then
    sudo apparmor_parser -r -T -W /etc/apparmor.d/usr.sbin.clamd \
      || die "could not reload clamd's AppArmor profile"
    note "clamd AppArmor profile reloaded"
  fi
  if (( SYSTEMD_RELOAD )); then
    sudo systemctl daemon-reload
  fi
  # The DB bootstrap must precede the clamav-daemon start: both the daemon and
  # its socket unit carry ConditionPathExistsGlob on the database files and
  # would refuse to start (leaving clamonacc looping on a missing socket).
  # Debian's package also enables a one-shot freshclam, at every boot and
  # daily; it races the daemon (and the bootstrap below) for freshclam's log
  # lock, and the loser fails. The daemon alone keeps the database current, as
  # on Fedora and Arch.
  for unit in clamav-freshclam-once.timer clamav-freshclam-once.service; do
    if systemctl is-enabled --quiet "${unit}" 2>/dev/null \
        || systemctl is-active --quiet "${unit}" 2>/dev/null; then
      sudo systemctl disable --now "${unit}" || die "could not disable ${unit}"
      note "${unit}: disabled (the freshclam daemon keeps the database current)"
    fi
  done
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

  #--- 11. Firewall ----------------------------------------------------------
  # See the zone files under files/etc/firewalld/ for the policy. libvirt and
  # podman manage their own zones and are deliberately left alone. Debian
  # installs firewalld's server polkit policy, which authorizes even read-only
  # queries only for root, so every firewall-cmd call here goes through sudo.
  log "Firewall (firewalld: workstation default + workstation-lan source zone)"
  if deb_installed ufw && systemctl is-enabled --quiet ufw.service 2>/dev/null; then
    warn "ufw is enabled beside firewalld; both program the same netfilter hooks (sudo systemctl disable --now ufw)"
  fi
  FIREWALL_CHANGED=0
  put_file -s "${FILES}/etc/firewalld/zones/workstation.xml" /etc/firewalld/zones/workstation.xml
  (( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
  render_lan_zone "${FIREWALL_LAN_SERVICES[@]}" >"${WORK_DIR}/workstation-lan.xml"
  put_file -s "${WORK_DIR}/workstation-lan.xml" /etc/firewalld/zones/workstation-lan.xml
  (( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
  # The service definitions are installed unconditionally: a definition only
  # names ports, the rendered workstation-lan zone decides which are open.
  for service in "${FIREWALLD_SERVICE_FILES[@]}"; do
    put_file -s "${FILES}/etc/firewalld/services/${service}.xml" "/etc/firewalld/services/${service}.xml"
    (( PUT_FILE_CHANGED )) && FIREWALL_CHANGED=1
  done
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
  if [[ $(sudo firewall-cmd --get-default-zone 2>/dev/null) == workstation ]]; then
    note "default zone: workstation"
  else
    sudo firewall-cmd --set-default-zone workstation
    [[ $(sudo firewall-cmd --get-default-zone 2>/dev/null) == workstation ]] \
      || die "could not make workstation the default firewalld zone"
    note "default zone: workstation (set now)"
  fi
  # Debian's firewalld starts every interface in the stock public zone; move
  # every interface that landed in a stock general-purpose zone into
  # workstation so the reject policy actually covers them.
  # Virtualization/container interfaces stay put.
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
  done < <(sudo firewall-cmd --get-active-zones 2>/dev/null | awk '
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
  [[ $(sudo firewall-cmd --get-default-zone 2>/dev/null) == workstation ]] \
    || die "the default firewalld zone is not workstation"
  for lan_source in "${LAN_SOURCES[@]}"; do
    sudo firewall-cmd --zone=workstation-lan --list-sources 2>/dev/null \
      | tr ' ' '\n' | grep -Fxq -- "${lan_source}" \
      || die "workstation-lan does not include ${lan_source}"
  done
  while read -r zone interface; do
    [[ -n ${zone} && -n ${interface} ]] || continue
    grep -qw "${zone}" <<<"${STOCK_ZONES}" \
      && die "${interface} is still in the stock zone ${zone}"
  done < <(sudo firewall-cmd --get-active-zones 2>/dev/null | awk '
    /^[^ ]/ { zone = $1; next }
    /^  interfaces:/ { sub(/^  interfaces: */, ""); for (i = 1; i <= NF; i++) print zone, $i }
  ')
  note "workstation-lan services: ${FIREWALL_LAN_SERVICES[*]}"

  #--- 12. auditd ------------------------------------------------------------
  log "auditd (curated high-signal rules)"
  AUDIT_RULES_CHANGED=0
  put_file -s "${FILES}/etc/audit/rules.d/50-workstation.rules" \
    /etc/audit/rules.d/50-workstation.rules
  (( PUT_FILE_CHANGED )) && AUDIT_RULES_CHANGED=1
  enable_unit auditd.service
  # Debian loads rules.d at boot from its own unit.
  if systemctl cat audit-rules.service >/dev/null 2>&1; then
    enable_unit audit-rules.service
  fi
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

  #--- 13. AIDE --------------------------------------------------------------
  log "AIDE (configuration integrity baseline)"
  AIDE_UNIT_CHANGED=0
  # Debian's aide reads /etc/aide/aide.conf (a ucf-managed file: package
  # upgrades keep this copy).
  put_file -s "${FILES}/etc/aide.conf" "${AIDE_CONF}"
  put_file -s "${FILES}/etc/systemd/system/aide-check.service" /etc/systemd/system/aide-check.service
  (( PUT_FILE_CHANGED )) && AIDE_UNIT_CHANGED=1
  put_file -s "${FILES}/etc/systemd/system/aide-check.timer" /etc/systemd/system/aide-check.timer
  (( PUT_FILE_CHANGED )) && AIDE_UNIT_CHANGED=1
  (( AIDE_UNIT_CHANGED )) && sudo systemctl daemon-reload
  # Debian's own daily check would run the same configuration a second time
  # (and mail root); aide-check.timer replaces it.
  if systemctl is-enabled --quiet dailyaidecheck.timer 2>/dev/null \
      || systemctl is-active --quiet dailyaidecheck.timer 2>/dev/null; then
    sudo systemctl disable --now dailyaidecheck.timer \
      || die "could not disable Debian's dailyaidecheck.timer"
    note "dailyaidecheck.timer: disabled (replaced by aide-check.timer)"
  fi
  # /var/lib/aide is not world-readable: every existence test goes through sudo.
  if ! sudo test -f /var/lib/aide/aide.db.gz; then
    # One-time baseline. Deliberately not re-run after updates: see the scope
    # rationale in files/etc/aide.conf (dpkg --verify covers packaged files).
    sudo aide --config "${AIDE_CONF}" --init || die "could not initialize the AIDE database"
    sudo test -f /var/lib/aide/aide.db.new.gz \
      || die "aide --init did not produce /var/lib/aide/aide.db.new.gz"
    sudo mv /var/lib/aide/aide.db.new.gz /var/lib/aide/aide.db.gz \
      || die "could not activate the AIDE database"
    note "AIDE database initialized (configuration scope)"
  else
    note "AIDE database: present"
  fi
  sudo systemctl enable --now aide-check.timer
  systemctl is-active --quiet aide-check.timer \
    || die "aide-check.timer did not become active"
fi

#--- 14. Wazuh agent ---------------------------------------------------------
log "Wazuh agent (client only)"
if ! deb_installed wazuh-agent; then
  # The repository stays configured; the hold below keeps upgrades (apt and
  # unattended-upgrades) from moving the agent past its future manager.
  apt_get install wazuh-agent \
    || die "could not install wazuh-agent from the Wazuh repository"
  deb_installed wazuh-agent || die "wazuh-agent did not install"
  note "wazuh-agent installed"
else
  note "wazuh-agent: installed"
fi
if [[ $(dpkg-query -W -f='${db:Status-Want}' wazuh-agent 2>/dev/null) == hold ]]; then
  note "wazuh-agent: held at $(deb_version wazuh-agent)"
else
  sudo apt-mark hold wazuh-agent >/dev/null || die "could not hold wazuh-agent"
  note "wazuh-agent: held at $(deb_version wazuh-agent) (set now)"
fi
if [[ -n ${WAZUH_MANAGER} ]]; then
  configure_wazuh_agent
fi
wazuh_service_action

#--- 15. GNOME desktop and GDM ----------------------------------------------
if (( IS_GUEST )); then
  if (( IS_ANDROID )); then
    log "Weston panel launchers ($(weston_ini_path))"
    apply_weston_ini
    note "host taskbar/dock pinning is owned by Android/Googlebook OS and must be pinned from the host"
  else
    note "ChromeOS Shelf pinning is owned by ChromeOS and must be pinned from the ChromeOS launcher"
  fi
  log "Done (${ENVIRONMENT} guest). Open a new terminal for the prompt, PATH and locale."
  exit 0
fi
log "GNOME desktop defaults"
DCONF_CHANGED=0
# Debian ships no user profile, so the system database needs one (as on Arch).
put_file -s "${FILES}/etc/dconf/profile/user" /etc/dconf/profile/user
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
put_file -s "${FILES}/etc/dconf/db/local.d/00-workstation" /etc/dconf/db/local.d/00-workstation
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
put_file -s "${FILES}/etc/xdg/gnome-mimeapps.list" /etc/xdg/gnome-mimeapps.list
put_file -s "${FILES}/etc/dconf/db/local.d/10-shell-debian" /etc/dconf/db/local.d/10-shell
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
# (gdm3's profile reads system-db:gdm).
put_file -s "${FILES}/etc/dconf/db/gdm.d/10-font-settings" /etc/dconf/db/gdm.d/10-font-settings
(( PUT_FILE_CHANGED )) && DCONF_CHANGED=1
if (( DCONF_CHANGED )) || [[ ! -f /etc/dconf/db/gdm || ! -f /etc/dconf/db/local ]]; then
  sudo dconf update
  if command -v restorecon >/dev/null; then
    sudo restorecon -R /etc/dconf || die "failed to restore SELinux labels under /etc/dconf"
  fi
  note "dconf databases updated"
fi
# After dconf update, so the reset wallpaper falls through to the new default
# (desktop-base's Debian wallpaper is the vendor default reset here).
reconcile_user_gnome "" \
  apps-menu@gnome-shell-extensions.gcampax.github.com \
  places-menu@gnome-shell-extensions.gcampax.github.com \
  ubuntu-appindicators@ubuntu.com dash-to-dock@micxgx.gmail.com \
  freon@UshakovVasilii_Github.yahoo.com \
  system-monitor@gnome-shell-extensions.gcampax.github.com ding@rastersoft.com
reconcile_default_browser
log "Done. Newly enabled services, zram and the default target take effect on the next boot."
