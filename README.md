# lan-ipxe

A personal homelab network-boot environment: iPXE menu generation for live-booting
Linux distros over the LAN, a custom Arch Linux live image, a Windows 11 iSCSI-boot
image builder, idempotent workstation setup scripts, and Mellanox NIC firmware tooling.

## Architecture

Three roles, three sets of scripts:

| Host | Role | Runs |
|---|---|---|
| PXE server (enthoo: Arch Linux, `192.168.1.11`) | TFTP (`/srv/tftp`), HTTP on `:81` (`/srv/http/pxe`), proxy DHCP (PXE answers only), iSCSI target (LIO/targetcli) | `update-pxe-images.sh`, `build_archiso.sh` |
| Windows build machine | Builds the Win11 iSCSI boot image | `build_win11pxe.ps1` + the `Get-*.ps1` scrapers |
| Clients | x86_64 UEFI, ARM64 UEFI (Secure Boot on or off) and BIOS PXE boot into the generated menu | — |

Boot flow: DHCP (the router hands out the address; the PXE server's proxy DHCP names
the boot file for the client type) → TFTP (UEFI: iPXE's Microsoft-signed shim,
`x86_64-sb/snponly-shimx64.efi` or `arm64-sb/snponly-shimaa64.efi`, which loads iPXE's
signed `snponly.efi` beside it; BIOS: `undionly.kpxe`) → `default.ipxe` menu → live boot
from public mirrors (kernels cached on the PXE server) / netboot.xyz (Clonezilla and its
own menu) / local HTTP artifacts / Windows 11 via iSCSI
`sanboot`. With Secure Boot on, Linux entries boot through their distribution's signed
shim (see `ENABLE_SECURE_BOOT` below).

**Router (UniFi gateway) settings:** in the LAN network's DHCP settings, turn **Network
Boot** and **TFTP Server** off. A UniFi gateway can name only one boot file for every
client: iPXE would get `ipxe.efi` again and load itself in a loop, and ARM64 and BIOS
clients would get an x86 UEFI binary. The proxy DHCP answers that part instead, but only
with Network Boot off: iPXE and the UEFI shim both prefer the router's boot file to the
proxy's, so leaving it on brings the loop back. Leave
the gateway's other DHCP options (43 for UniFi adoption, 119, 138) as they are. The proxy
reaches only the PXE server's own network (`PXE_LAN_CIDR`); a client on another VLAN
would need a DHCP relay.

## Components

### PXE menu generator — `update-pxe-images.sh`

Scrapes the Purdue RCAC (PLUG) mirror for the current Debian, Fedora, Rocky, and Ubuntu LTS
live ISOs and generates `/srv/tftp/default.ipxe` with per-distro menu entries plus
Clonezilla, netboot.xyz, and an iPXE shell. Finishes with a HEAD-check pass over the
embedded URLs.

Fedora and Rocky publish their netboot kernels in their repository trees. Debian and
Ubuntu boot their live ISOs with the kernel and initrd from inside the ISO itself
(Ubuntu's signed shim too): the script reads them out with HTTP range requests (about
160 MB of a 2–6 GB image, with a small Python 3 ISO9660 reader) and keeps them in
`/srv/http/pxe/live/<iso>/`, so clients load them over the LAN while the ISO itself
still streams from the mirror. They match the ISO exactly and come from Debian and
Canonical rather than a third party. A file is read again only when the image changes
(its volume id, creation time or size), and copies the new menu no longer names are
removed. Ubuntu's ARM64 desktop ISO comes from Canonical's `cdimage.ubuntu.com`; the
menu uses the newest point release on both architectures. Debian publishes no ARM64
live ISO, so there is no Debian ARM64 entry.

Both live systems download the whole ISO into RAM before they start, so a client needs
about the ISO's size in memory plus room to run the desktop: roughly 8 GB for Debian's
3.5–4 GB desktop ISOs and 12 GB for Ubuntu's 6.5 GB one (16 GB is comfortable). The
entries pass `root=/dev/ram0`, as Ubuntu's netboot guide does, so the kernel keeps the
download in an uncapped ramfs; without it the limit is half the RAM. Ubuntu's also pass
`cloud-config-url=/dev/null`, without which cloud-init downloads the ISO a second time
after boot and holds the boot up for minutes.

It also adds the official Arch Linux live ISO (x86_64) from the same mirror. It picks
the newest monthly release directory (`archlinux/iso/YYYY.MM.DD/`) that has all of
the netboot files and pins the menu entry to that release. The kernel, initramfs and
`airootfs.sfs` then always come from one release, even if `iso/latest` moves while a
client boots. Nothing is downloaded to the server. `checksum=y` makes archiso verify
the root image against the release's `airootfs.sha512`. Each run moves the entry to
the newest release.

Feature toggles (edit the variables at the top of the script):

- `ENABLE_TFTP_BOOTSTRAP` — download iPXE binaries (`snponly.efi` saved as
  `ipxe.efi`, `undionly.kpxe`, ARM64 EFI) into the TFTP dir.
- `ENABLE_LOCAL_ARCH` — copy a local Arch kernel/initramfs from `/srv/arch` and add
  an NBD-root boot entry.
- `ENABLE_CUSTOM_ARCHISO` — add menu entries for the custom archiso image (below).
- `ENABLE_WIN11_PXE` — add the Windows 11 iSCSI `sanboot` entry.
- `ENABLE_PROXY_DHCP` (on) — answer PXE from this server with a proxy DHCP. This is for a
  router whose DHCP gives every client a single boot file, such as a UniFi gateway's
  "Network Boot". With such a router, iPXE gets `ipxe.efi` again and loads itself in a
  loop, and ARM64 and BIOS clients can't be served at all. A dedicated dnsmasq
  (`lan-ipxe-proxydhcp.service`, config in `/etc/lan-ipxe/proxydhcp.conf`) answers only
  the PXE part. It gives each client type the right iPXE binary, then `default.ipxe`
  once iPXE asks. The router keeps handing out addresses: turn its Network Boot and
  TFTP Server options off (see the router settings above). It serves no DNS or TFTP and
  keeps no lease file (`leasefile-ro`). It answers only on the interface that holds the
  server's address (`br0` on enthoo; set `PROXY_DHCP_INTERFACE` to choose another), and
  `bind-dynamic` binds its sockets to that interface alone, so another DHCP server on
  the host (libvirt, podman) can still use port 67. Each run validates the config with
  `dnsmasq --test` and restarts the service when it changes. With firewalld running,
  it opens the needed ports through two policies of its own: `lan-ipxe-pxe` (proxy
  DHCP 4011, TFTP and the HTTP port, from the LAN zone) and `lan-ipxe-pxe-dhcp` (DHCP
  discovery, which arrives from `0.0.0.0` on the interface's zone). The workstation
  scripts rewrite their zones whole but leave these policies alone. Turning the
  setting off removes the service, its files and the policies.
- `ENABLE_IPXE_BUILD` (on) — build iPXE (pinned to v2.0.0) with a script embedded that
  chains `default.ipxe` from this server, so the binary ignores the DHCP filename. On an
  x86_64 host it replaces `ipxe.efi` and `undionly.kpxe`, and also `ipxe-arm64.efi` when
  the ARM64 cross compiler is installed (`IPXE_ARM64_CROSS`, `aarch64-linux-gnu-`: the
  `aarch64-linux-gnu-gcc` package on Arch, `gcc-aarch64-linux-gnu` on Fedora). Without
  it, `ipxe-arm64.efi` stays as it is: the stock binary still works, because the proxy
  DHCP and `autoexec.ipxe` send it to the menu. An ARM64 host builds `ipxe-arm64.efi`
  natively. It needs git, make, gcc, perl and the liblzma headers. It builds with
  `NO_WERROR=1`, since GCC 16 turns harmless warnings in the iPXE v2.0.0 source into
  errors. Each build (native, ARM64) rebuilds only when the pinned commit or the script
  changes, and a failed one keeps the binaries it would have replaced. With
  `ENABLE_SECURE_BOOT` on, UEFI clients get iPXE's signed binaries instead, and the
  UEFI builds only stand in while those are missing; BIOS clients still get the build.
- `ENABLE_SECURE_BOOT` (on) — let UEFI clients PXE boot with Secure Boot on. UEFI
  clients (x86_64 and ARM64) get iPXE's shim, which Microsoft signs (with both the 2011
  and the 2023 UEFI CA), and the shim loads iPXE's own `snponly.efi`, signed by the iPXE
  Secure Boot CA, from the same directory (`/srv/tftp/x86_64-sb/`, `/srv/tftp/arm64-sb/`).
  Both are pinned sha256 downloads from iPXE's releases (the v2.0.0 tarball, kept in
  `/var/cache/lan-ipxe/secureboot`, and shim `ipxe-16.1`); a failed or changed download
  keeps what is installed, and until both files of an architecture are in place its
  clients get the unsigned iPXE. These binaries work with Secure Boot off as well, and
  DHCP can't tell the two apart, so every UEFI client gets them. Secure Boot rules out
  custom builds, so they reach the menu through `autoexec.ipxe` (and the proxy DHCP's
  answer to iPXE) rather than an embedded script. In the menu, each Linux entry names
  its distribution's signed shim, and iPXE's `shim` command boots the kernel through it
  when Secure Boot is on; when it is off, iPXE boots the kernel directly and downloads
  no shim. Clonezilla and Debian use Debian's shim from the mirror's installer files;
  Fedora and Rocky use the shim in their `BaseOS`/`Server` trees; Ubuntu's comes out of
  the same ISO as its kernel. Limits with Secure Boot on:
  - Arch Linux and netboot.xyz are not signed: turn Secure Boot off in the client's
    firmware to boot them.
  - Every shim is signed through Microsoft's third-party UEFI CA, which some PCs ship
    with turned off (a firmware option, sometimes "Allow Microsoft 3rd-party UEFI CA").
  - Ubuntu's shim carries only the 2011 Microsoft signature (26.04.1 on both
    architectures, and every Ubuntu series as of December 2026; Ubuntu plans
    2023-signed shims, and the menu takes whichever shim the ISO carries), and Fedora's
    ARM64 shim only the 2023 one, so they don't boot on firmware that trusts only the
    other CA.
  - Secure Boot checks iPXE and each kernel. The menu, the initrds, the kernel
    command lines and the live systems' ISOs (their root filesystems) still come over
    plain TFTP and HTTP unchecked.

Every run also publishes `autoexec.ipxe` next to the menu, with the same chain script.
A UEFI iPXE downloads it from the TFTP server it was loaded from (its own directory,
then the root) before it looks at the DHCP filename, so even the stock and the signed
binaries go straight to the menu. The chain script
tries three times to get an address and load the menu. Then it exits, and the firmware
moves on to its next boot option (normally the local disk).

The script needs root for the server paths. Run it with `--test` (or `DRY_RUN=true`) to
generate everything into `./pxe_test/` instead, without touching systemd.

### Windows 11 iSCSI boot ("Win2Go") — `build_win11pxe.ps1`

Run as Administrator with PowerShell 7 on a Windows machine:

```powershell
.\build_win11pxe.ps1 -IsoPath .\Win11_25H2_English_x64.iso -OutPath .\win11_netboot.vhdx -ImageIndex 6 [-Drivers] [-Updates]
```

Creates a dynamic VHDX (GPT: ESP / MSR / NTFS), applies the Windows image with DISM,
writes boot files with `bcdboot`, then edits the offline SYSTEM/SOFTWARE hives:
promotes iSCSI/NIC/storage services to boot-start, sets the SAN policy, disables
BitLocker auto-encryption, injects LabConfig hardware-check bypasses and `BypassNRO`,
and drops an `unattend.xml` (local `lan` admin account with autologon) plus a
`SetupComplete.cmd` that disables supported NIC sleep features without restarting adapters.
The helper logs errors to `%SystemRoot%\Logs\DisableNetPower.log`; SetupComplete
logs to `DisableNetPower-setup.log` in the same directory. OEM-keyed editions can
skip SetupComplete, so confirm execution on the target.

- `-Drivers` runs every NIC/Wi-Fi `Get-*Drivers.ps1` scraper in parallel (the
  `Get-*GraphicsDrivers.ps1` shims are excluded — see `-GraphicsDrivers`) and injects
  the results with `DISM /Add-Driver`.
- `-DriverPath .\drivers\boot-nic` injects extracted, tested driver packages from a
  local directory (recursively) or an individual INF. Multiple paths are allowed.
  Use it instead of `-Drivers` to avoid changing the NIC package on each catalog
  refresh; it can still be combined with `-GraphicsDrivers`. The original driver
  directory is never deleted. DISM servicing failures stop the build.
- `-GraphicsDrivers Intel|AMD|NVIDIA|All` additionally injects GPU display drivers
  (also catalog-sourced) into the same image. GPU CABs are large (~0.6–1.2 GB each),
  so it is opt-in and separate from `-Drivers`; `All` injects the ~3–5 GB union of all
  three vendors, so prefer a single vendor matching the target machine. GPU drivers are
  post-boot-only (a GPU never serves iSCSI boot), so they get plain `DISM /Add-Driver`
  with **no** boot-start promotion. A bare INF install yields a fully accelerated driver
  (incl. the OpenGL/Vulkan/OpenCL/D3D and CUDA/NVENC runtimes); the vendor control-panel
  apps (NVIDIA App, AMD Adrenalin, Intel Graphics Software — all Microsoft Store) are not
  installed, and Radeon Pro cards get the base WHQL driver, not the ISV-certified PRO
  Edition. x64 only (discrete GPUs have no ARM64 Windows driver; Qualcomm Adreno is not
  on the catalog). The same shims run standalone on a live system (`-Install` → `pnputil`).
- `-Updates` runs `Get-Win11CumulativeUpdates.ps1` and injects the latest cumulative
  update (with checkpoint prerequisites) via folder-based `DISM /Add-Package`.

**Serving the image:** convert the VHDX to a raw image first
(`qemu-img convert -f vhdx -O raw win11_netboot.vhdx win11.img`) and expose it as an
LIO/targetcli backstore behind `iqn.2026-02.lan.pxe:win11`. LIO serves file bytes
raw — it does not parse the VHDX container. The targetcli configuration itself is
not versioned in this repo.

**Boot NIC (`-BootAdapterGuid`):** optionally run the undocumented DISM
`/Add-NetAdapter` operation. The adapter must be present with a working driver in
**the Windows session running this builder**. A GUID from another machine or a
previous WinPE session is not a portable hardware identifier. Invalid/missing
host adapters fail validation before a VHDX is created; a failed requested DISM
operation stops the build.

```powershell
# Run on the build host; select the intended NIC rather than the first result:
Get-CimInstance Win32_NetworkAdapter | Select-Object GUID,Name,ServiceName
.\build_win11pxe.ps1 -IsoPath .\Win11_25H2_English_x64.iso -DriverPath .\drivers\boot-nic -BootAdapterGuid '{GUID}'
```

GUID-less builds remain available with boot-NIC preparation marked **unverified**.
Windows can enumerate new hardware during first boot; missing pre-existing PnP
entries alone do not prove failure. Driver staging and the fallback service table
also do not prove iSCSI first-boot compatibility. Different `.sys` binaries with
the same filename now stop fallback service creation instead of selecting the
first file found; byte-identical duplicates are accepted. The fallback still
cannot reproduce arbitrary INF/WDF/device installation requirements.

**Output and diagnostics:** builds use a unique temporary VHDX beside `-OutPath`.
The previous output is replaced only after image preparation, registry hive
unloads and image dismounts succeed. Failed builds retain their temporary VHDX
for inspection; a hive-unload failure deliberately leaves that disk attached.
Each run writes `<OutPath>.<build-id>.build.json` and a DISM log alongside the
output. The report includes source/serviced Windows versions, NIC package
versions, native DISM results, service paths, start overrides and warnings.
`Complete` means the build and cleanup succeeded, **not** that hardware boot was
tested; `ColdBootValidated` remains false. Keep the matching report when copying
an image. The large failed temporary images can be removed after inspection and
successful hive/disk cleanup.

**PXE interface selection:** the Windows menu entry tries interfaces `net0` through
`net63` individually, preserving existing IPv4 settings and using DHCP only when
an interface lacks an address. A successful iSCSI attachment identifies the NIC
whose MAC supplies the initiator IQN. For ordinary subnet/default-gateway routing,
it first tests attachment without a gateway; failure restores the gateway and
tries routed access. DHCP option 121 routes bypass this workaround because a
no-gateway probe would not establish on-link access. Each client's ACL must map
LUN 0 to a separate writable backstore; unique initiator IQNs alone do not isolate
NTFS volumes. The entry closes other iPXE interfaces to prevent ambiguous routing.

Driver/update scrapers (Microsoft Update Catalog):

| Script | Covers |
|---|---|
| `Get-IntelEthernetDrivers.ps1` | Intel I210/I219/I225/I226, X540/X550, X710, E810, AVF |
| `Get-RealtekEthernetDrivers.ps1` | RTL8125/8126/8127/8168 PCIe, RTL8153/8156/8157 USB |
| `Get-MarvellEthernetDrivers.ps1` | Aquantia/Marvell AQC107/AQC113 PCIe, AQC111U USB |
| `Get-IntelWiFiDrivers.ps1` | Intel Wi-Fi 6/6E/7 (post-boot convenience) |
| `Get-MediatekWiFiDrivers.ps1` | MediaTek MT79xx Wi-Fi (post-boot convenience) |
| `Get-QualcommWiFiDrivers.ps1` | Qualcomm WCN/FastConnect Wi-Fi (post-boot convenience) |
| `Get-IntelGraphicsDrivers.ps1` | Intel Arc / Iris Xe / UHD GPU (post-boot convenience) |
| `Get-NvidiaGraphicsDrivers.ps1` | NVIDIA GeForce + RTX/Quadro GPU (post-boot convenience) |
| `Get-AmdGraphicsDrivers.ps1` | AMD Radeon RX + Radeon Pro GPU (post-boot convenience) |
| `Get-Win11CumulativeUpdates.ps1` | Latest monthly CU + checkpoint chain + SSU per Windows version |

**Status:** offline build hardening is implemented; first boot, OOBE and subsequent
cold boots still require testing on the intended NIC, firmware and Windows build.
There is no automatic WinPE provisioning stage. If offline NIC preparation is
insufficient, Setup over an iBFT-attached LUN remains an alternative.

### Custom Arch live image — `build_archiso.sh`

Run as root on an Arch system with `archiso` installed. Clones the releng profile,
applies customizations (local pacman.conf, zstd squashfs, `archlinux-custom` ISO
name, a large multi-desktop package set), and injects a systemd generator +
`configure-desktop.sh` that enable exactly one desktop environment per boot based on
the `desktop=` kernel argument (gnome, kde, xfce, sway, enlightenment — selected by
the corresponding iPXE menu entry). Outputs the ISO plus extracted
`vmlinuz-linux` / `initramfs-linux.img` / `airootfs.sfs` into `/srv/http/pxe/archiso`
(or `./archiso` when not on the server) for HTTP PXE boot.

### Workstation provisioning — `setup-*-workstation.*`

One convergent script per platform. Package-manager
refreshes and updates normally run on each pass (including Arch's full `pacman -Syu` and AUR
update). They replaced the earlier comtrya manifests; comtrya is
unmaintained upstream. Run from any directory: the Linux scripts resolve their config
payloads (`files/`) relative to their own location.

macOS now has `setup-macos-workstation.sh`, targeting native Apple Silicon on
macOS 26 and macOS 27. Its default **core** profile includes Linux CLI parity, **wget and Go**,
Python/Rust, everyday apps and the portable Bash configuration. **Full** adds
large toolchains, Java/Maven/Gradle, stable Android SDK/build-tools/NDK, optional
apps and games. All Store apps and supplemental game-data downloads are excluded.
Full prints the per-engine data directories to populate manually. Games and apps from
GitHub releases are kept at their release on every run (the reviewed pin for games, the
newest stable release for the jm2 apps), replacing an older copy whoever installed it.

Start with `./setup-macos-workstation.sh --dry-run` or `--check`; both are offline
and read-only. Apply as the console user with no arguments for core, or
`--profile full`. `--no-upgrade` retains installed versions; Xcode selection,
Sharing and power settings each require their explicit `--with-*` flag.
Exit codes are 0 for satisfied/dry-run, 1 for failures and 2 for drift/manual work.
See the [macOS guide](docs/macos-workstation.md), [approved plan](docs/setup-macos-workstation-plan.md)
and [package comparison](docs/macos-package-parity.md) for ownership, exclusions,
manual steps and validation limits. Initial validation uses mocked tests and
read-only previews; a clean-machine installation smoke test remains outstanding.

Every workstation script takes the same profile and mode options (PowerShell spells
them `-Profile`, `-Check`, `-DryRun`, `-NoUpgrade`):

- `--profile core|full` — core (the default) installs every developer toolchain,
  editor, AI agent, and everyday app; full adds games and media servers/apps.
  Switching a machine from full to core removes nothing.
- `--profile games` (Arch, Fedora, Windows) — a profile of its own, not added on top
  of core or full: it sets up only the LAN game-packages repository (on Arch also
  `[multilib]`; on Windows GooGet) and installs
  every game the repository publishes for that platform and architecture. Tools,
  servers, libraries and runtimes are left out (games pull in what they need). It takes only
  the games under 50 GiB installed; the larger ones belong to big-games. It also installs the
  Steam client if it's missing, the same way full does: `steam` and the lib32 graphics drivers
  from `[multilib]` on Arch, `steam` from RPM Fusion's nonfree Steam repository on Fedora x86_64,
  and `Valve.Steam` from WinGet on Windows. The repository's Steam games don't need the client
  (they use the Goldberg emulator), but it's there for Steam's own library. The games policy
  also opens Steam's in-home streaming, Remote Play and LAN game-transfer ports
  (`steam-streaming`, x86_64 only on Fedora) to the LAN, as full's zone does. Where a
  game comes from several sources, an installed copy is kept and otherwise GOG wins,
  then Steam, then archive.org and the rest (`lib/select-games.awk`; the Windows
  script mirrors it). Builds that play over the LAN with the other PCs win over
  the rest (`GAMES_PREFER`, `$GamesPreferPattern`): `broforce-steam`, whose
  Goldberg build hosts and joins LAN games; Wreckfest's Steam build
  (`wreckfest-wine-steam`, `wreckfest-steam`), whose LAN player ID comes from
  Goldberg, where GOG's derives it from the Windows user name, which umu/Proton
  reports as `steamuser` on every Linux PC ("Already Logged In"); and on Linux
  the Windows builds of Serious Sam 2 and Trine 1-3, the same builds the
  Windows PCs run.
  These also replace a copy of the game installed from another source
  (`GAMES_SWAP`, `$GamesSwapPattern`), along with its installed DLC: the old
  ones are removed right before the new one installs, and stay if there is no
  room for it. Saves of a replaced
  native Serious Sam 2 or Trine stay in the home directory but don't carry over
  to the Wine build. On Windows both
  profiles also install `gbe-hostname` from the repo, which sets every user's
  Goldberg player name to the computer's host name, as gamelaunch does on Linux. The largest games are left out until at least 20% of the
  filesystem holding `/opt` (Program Files on Windows) stays free afterwards: a
  ballpark from the packages' installed sizes (download size × 1.25 on Windows,
  whose GooGet index has none). `--keep-free PERCENT` (`-KeepFree PERCENT` on
  Windows) changes the 20% to any whole percentage from 0 to 99, for games and
  big-games only; 0 or 1 lets the games fill nearly the whole drive. A game that
  still doesn't fit is left out as before, and on Linux a smaller reserve also
  means smaller transactions (at 0, one game each). On Linux, games install in transactions of up to
  16 GiB of consecutive games (a larger game alone; a failed batch is retried one
  game at a time) with sudo kept alive throughout; on Windows each is a separate
  googet install. Downloaded packages are not kept, so the disk never holds the whole
  set twice; on Windows `googet remove` downloads a game again when it needs it. The profile stops when enthoo
  is unreachable. `--check` lists the games that would still install and why the
  others are skipped.
- `--profile big-games` (Arch, Fedora, Windows) — the games profile for the games of
  50 GiB or more installed (currently the Call of Duty titles, GRID (2019), DOOM (2016) and
  DOOM Eternal). The rest of a big game goes with it: its other sources (a smaller Steam copy
  of a big GOG game), its DLC (by dependency, or by a `<game>-dlcN` name, since GooGet
  packages declare no dependencies), and engines whose data only it provides. That way a game and its
  add-ons always land in the same profile, and the two profiles never install the same game.
  It does the same repository setup, source order, 20%-free rule (and `--keep-free`), firewall policy and Games
  folder as games. Windows estimates installed size as download size × 1.25.
- `--profile games-repo` (all but Debian): also a profile of its own. It does
  only the games profile's setup: the game-packages repository and its pinned key
  (on Arch also `[multilib]` and a `pacman -Syu` so both sync, which `--no-upgrade`
  skips; on Windows GooGet). It installs no
  games and opens no firewall ports, so you can install individual packages
  yourself (`dnf install`, `pacman -S`, `googet install`). Unlike games, it also
  succeeds while enthoo is unreachable; the repository is used once the LAN answers.
  On macOS, which has no games profile yet, it sets up Munki, and you pick games in
  Managed Software Center; see [docs/macos-workstation.md](docs/macos-workstation.md#game-packages).
- `--dry-run` — offline, read-only plan for the selected profile (no sudo, network, or
  writes); exits 0.
- `--check` — read-only state report (`CURRENT`/`DRIFT`); exits 0 when converged, 2 on
  drift, 1 on error. On Linux, files only root can read (the firewalld and audit
  configuration) are compared through a cached `sudo` and listed as unverified `NOTE`s
  without one, so run `sudo -v` first for a complete report.
- `--no-upgrade` — install what is missing without upgrading what is already
  installed. On Arch this refuses without existing sync databases and warns that it is
  a partial upgrade.
- `--wazuh-manager HOST` (Linux scripts, or `WAZUH_MANAGER`) — configure and start the
  Wazuh agent against that manager. Without it the agent is installed but left
  disabled: no manager exists yet, and an agent newer than its manager cannot connect.

Every platform installs Balun and Transom alongside Tributary in core (`balun` and
`transom` from the `jmsqrd/balun` and `jmsqrd/transom` COPRs on Fedora, `balun-bin` and
`transom-bin` on Arch, release apps on macOS and Windows). Fedora, Arch and Windows also install jm2's crossdock and carryout in
core (the `jmsqrd/crossdock` and `jmsqrd/carryout` COPRs on Fedora, `crossdock-bin` and
`carryout-bin` on Arch, the `crossdock` and `carryout` GooGet packages on Windows).

Anything the LAN's game-packages repository (crossdock on enthoo, built from
jm2/game-packages) publishes comes from it in place of the AUR, Flathub or nothing: on
Arch `balun-bin`, `transom-bin`, `tributary-bin`, `crossdock-bin`, `carryout-bin` (each
from the AUR while the repository does not publish it yet) and, in full,
`bugdom`, `bugdom2`, `cro-mag-rally-net-bin`, `mightymike`, `nanosaur`, `nanosaur2`,
`ottomatic` and `steamcmd`; on Fedora's full profile the same Pangea games as RPMs
(x86_64 and aarch64) instead of the `io.jor.*` Flatpaks; on Windows `crossdock` and
`carryout`, plus that game set in full, through GooGet. Cro-Mag Rally is always jm2's
LAN-multiplayer fork (`cro-mag-rally-net`), never upstream's build, which Fedora now
removes. Off the LAN the scripts carry on: Arch installs the AUR builds and Fedora the
Flatpaks (no fallback for the Cro-Mag Rally fork), Windows defers its GooGet packages,
and a later run on the LAN moves each to the repository build. COPR and vendor WinGet
packages stay where they are: game-packages deliberately builds no Fedora package
for software with its own COPR. Fedora, Arch and macOS also install Switchworks, the coding-agent control plane
(`switchworks` from the `jmsqrd/switchworks` COPR on Fedora; on Arch, the
`switchworks-x86_64.pkg.tar.zst` asset of its latest GitHub release, verified against
the release's published SHA-256 and installed with `pacman -U`; on macOS, the release's
`Switchworks.app`, with its `swk` command linked into `~/.local/bin`). Fedora and Arch also install Cockpit with file management, package
updates, Podman containers, and storage/LVM support, and start `cockpit.socket` for access at `https://localhost:9090`.
Before their first `dnf` or `pacman` call, every Fedora and Arch workstation profile
(games, big-games and games-repo included) points the distro repositories at Purdue's RCAC mirror:
Fedora's `fedora` and `updates` repositories get `plug-mirror.rcac.purdue.edu` base URLs
with the metalink cleared (`/etc/dnf/repos.override.d/80-rcac-mirror.repo`, the managed
equivalent of `dnf config-manager setopt`), and Arch's `/etc/pacman.d/mirrorlist` lists
only `https://plug-mirror.rcac.purdue.edu/archlinux/$repo/os/$arch`.

Every Fedora and Arch workstation profile also installs the Realtek USB Ethernet firmware
that linux-firmware doesn't ship yet to `/usr/lib/firmware/rtl_nic/`:

- `rtl8157-1.fw` for the RTL8157 5GbE adapter (`0bda:8157`).
- `rtl8159-1.fw` for the RTL8159 10GbE adapter (`0bda:815a`). Without it, the link flaps at 10G
  and settles at 1G.
- `rtl8159-2.fw` for the QFN100 package of the RTL8159, which Realtek's pending split of the chip
  versions requests. Realtek's own driver loads the same patch on both packages.

The in-kernel `r8152` driver (kernel 7.2 and later) requests the first two. Its other files, for
the RTL8153 and RTL8156, already come from linux-firmware. The three files are vendored in
`files/usr/lib/firmware/rtl_nic/` and built by `pack.py` there from Realtek's GPL driver v2.22.1.
The README there has their provenance and rebuild steps. The scripts check each SHA-256 before
installing and rebuild the dracut images when a file changes. Once the distro ships its own
`.xz`/`.zst` of a file, they remove their copy of that file. `build_archiso.sh` adds all three to
the Arch netboot image and its initramfs, which fetches the root over the network. A patch is
loaded into the adapter's PHY RAM at every probe and nothing is flashed, so deleting a file (and
rebuilding the initramfs) reverts it. Check an adapter with `ethtool -i <iface>`
(`firmware-version: rtl8159-1 v2.22.1 2026/06/03`, or `rtl8157-1 ...`) and `ethtool <iface>`
(`Speed: 10000Mb/s`, or `5000Mb/s` on an RTL8157).

Every Fedora and Arch workstation profile installs `rasdaemon`, enables it, and starts it
right away. On Arch it comes from the AUR, so it is enabled and started after the AUR phase. It records the hardware errors the kernel reports: RAM errors from the memory
controller (corrected and uncorrected ECC, where the platform has an EDAC driver), CPU
machine checks and PCIe errors. They go to the journal and to a local database. Use
`ras-mc-ctl --summary` or `--errors` to see them, and `ras-mc-ctl --status` to check that the
memory controller is supported. A rising count of corrected errors on an ECC machine is an
early sign that a DIMM is failing.

On GNOME (Fedora and Arch), core and full runs make Google Chrome the default web browser.
`/etc/xdg/gnome-mimeapps.list` sets it for every user, ahead of Fedora's own list, which names
Firefox. At the end of the run, a default you saved yourself is moved to Chrome only when it is
still Firefox or unset. Any other browser you picked stays. `--check` reports a Firefox or unset
default as drift.

On GNOME (Fedora and Arch), full, games, big-games and games-repo runs add a **Games** folder to
the app grid, the counterpart of the macOS Dock's Games folder. It is defined in
`/etc/dconf/db/local.d/30-games-folder` and gathers every launcher in the freedesktop
`Game` category, so game-packages games, Flatpaks, and games installed by hand from
crossdock outside the script all land in it as they appear. Steam (package or Flatpak) and
Battle.net installed under Wine are listed by launcher ID as well, since Wine's launcher has no
category. Dash to Dock cannot pin a
folder, so games are no longer pinned to the dock: the dock's Show Applications
button leads to the folder. A folder list or dock you have saved is merged, not
replaced. The folder is added to your list, and the game launchers earlier releases
pinned are taken off your dock. The folder lives in the app grid rather than as a
DING desktop folder because Nautilus, which opens desktop folders, no longer launches
`.desktop` files.

- `setup-arch-workstation.sh` — run as your normal user; sudo is used for the
  privileged steps (AUR builds refuse to run as root). Requires an existing GRUB
  installation, safely enables `[multilib]`, runs `pacman -Syu`, installs the official
  package set and detected Intel/AMD microcode, installs dotfiles/system config and
  zram policy from `files/`, explicitly generates and validates every dracut image
  before removing mkinitcpio, then enables services and GDM settings. The AI tools then
  come from self-updating native installs, as on Fedora: the Antigravity 2.0+ AppImage
  (user-owned under `/opt/Antigravity`, mounted through `fuse2`) and its CLI from the
  checksummed vendor manifests, and Claude Code and Codex CLI from their official
  installers under `~/.local/bin`; reruns keep a copy that updated itself. The
  `antigravity`, `antigravity-cli`, `claude-code`, and `openai-codex` packages they
  replace are removed. goose is retired: `~/.local/bin/goose` and the goose Desktop
  Flatpak (`io.github.block.Goose`) that earlier runs installed are removed, and its
  config and sessions stay. AUR work is last: a self-bootstrapped `yay` interactively
  presents PKGBUILD diffs, updates installed AUR packages (including VCS/devel packages), and
  installs the requested set, including Charm's own `crush-bin` for Crush (a CLI;
  Charm ships no desktop app). Arch's signed repositories provide Code OSS and Zed.
  The script removes VSCodium, Antigravity IDE, any installed Antigravity 1.x
  package, and OpenCode before installing their replacements. The OpenCode purge covers
  the `opencode` CLI and desktop packages and every native install: upstream's
  `~/.opencode/bin` (and a `~/.local/bin/opencode` link into it), the
  `# opencode` PATH lines its installer appends to bash/zsh/fish startup files, and a
  desktop AppImage in `~/Applications` or `~/.local/bin` with its launcher; OpenCode's
  config and data stay. The package selection intentionally includes Intel/AMD graphics
  support and NVIDIA open modules for both `linux` and `linux-lts`. Rust comes only
  from rustup: an installed distro `rust` (and its split packages) is replaced by
  `rustup`, and each user gets the stable toolchain with rustfmt, clippy, and
  rust-analyzer. `[multilib]` is enabled only by the full profile, which adds Steam,
  the lib32 graphics stack, and the AUR games. Lutris and Node.js/npm are retired:
  every core or full run removes them (`pacman -Rns`, with unused dependencies),
  leaving `~/Games` and Lutris's settings in the home directory. Full also adds the LAN's
  `[game-packages]` repository (crossdock on enthoo): crossdock's key from
  `files/keys/game-packages.asc`, pinned by fingerprint and locally signed with
  `pacman-key`, and `Include = /etc/pacman.d/game-packages.conf` at the end of
  `/etc/pacman.conf`. pacman fails a whole sync when any repository is down, so that
  file holds the section only while crossdock answers: `/usr/local/libexec/game-packages-repo`
  rewrites it from a NetworkManager dispatcher hook and before the daily
  `pacman-update` run, and laptops off the LAN update as usual. GNOME uses Vitals for sensors,
  Dash to Dock from the AUR, and the bundled System Monitor extension with `libgtop`.
  The security baseline (see "Workstation security layer" under the Fedora bullet)
  uses the same ClamAV/firewalld/auditd/AIDE/Wazuh pieces with Arch package and unit
  names: `clamav-daemon` on the `/run/clamav/clamd.ctl` socket, `audit` from the
  official repos (the Arch kernel builds `CONFIG_AUDIT=y`, so no GRUB change), and
  `aide` + `wazuh-agent` from the AUR — their privileged setup (AIDE database init,
  Wazuh enablement) runs right after the interactive AUR phase.
- `setup-fedora-workstation.sh` — run as your normal user; Fedora 41+ (dnf5). Adds the
  signed third-party repos (`files/etc/yum.repos.d/`, the Tributary/Balun/Transom/Switchworks coprs, RPM Fusion,
  Microsoft VS Code, Chrome, Charm (for Crush), sing-box; the PowerShell repo on x86_64, plus the Steam/Plex
  repos in the full profile), installs the dnf and flatpak sets,
  applies available DNF/Flatpak updates, and installs Zed plus native AI tools. Rust
  comes only from rustup (`rustup-init` per user, stable with rustfmt, clippy, and
  rust-analyzer); installed distro Rust packages are purged first.
  Both x86_64 and aarch64 are supported, including Fedora Asahi's 16K kernel variant.
  DNF reconciles the package/group set directly with visible output and automatic
  confirmation; there is no separate user-cache group query to block on hidden
  repository-key prompts. Chrome and GitHub CLI are installed on both architectures;
  ARM64 PowerShell uses Microsoft's checksum-verified release archive.
  Media servers (full profile only): Plex Media Server comes from Plex's signed
  repository (x86_64 only; Plex publishes no aarch64 RPM), Navidrome from its latest GitHub release RPM, and
  OwnTone from its latest release tarball, built unprivileged into an RPM with
  `files/rpm/owntone.spec`. Navidrome and OwnTone downloads are checked against the
  SHA-256 digests GitHub publishes, and both are skipped when the installed version is
  already current, and their services are enabled. Both index `~/music` (a missing
  one becomes a link to the XDG music directory; an existing one is left alone):
  only the managed keys of their packaged configs are rewritten in place, OwnTone's
  library `name` (`"%h"`, the bare hostname) and `directories`, and Navidrome's
  `MusicFolder`, keeping each file's comments, other settings, owner and SELinux
  label. Fedora creates home directories 0700, so the `owntone` and `navidrome`
  users get search-only ACL access to `$HOME` when they cannot already pass
  through, and the run warns if either still cannot read the library. A drop-in
  raises OwnTone's upstream `MemoryMax=256M` (sized for a Raspberry Pi, and filled
  by page cache when a library of ~12,000 files is indexed) to 1G. A server whose
  configuration changed is restarted only if it is running. Full also adds Steam with its
  i686 libraries (x86_64), the io.jor.* game Flatpaks, and desktop media apps.
  Lutris and Node.js/npm are retired: every core or full run removes them (with
  unused dependencies for Node.js/npm), leaving `~/Games` and Lutris's settings in
  the home directory.
  Full on x86_64 also adds the LAN's `game-packages` repo (crossdock on enthoo) with
  `repo_gpgcheck=1` against the vendored, fingerprint-pinned key and
  `skip_if_unavailable=True`, so dnf carries on without it off the LAN.
  Installs `dnf5-plugin-automatic` and enables `dnf5-automatic.timer` immediately,
  with the controller setup's `apply_updates = yes` and `reboot = when-needed`
  policy in `/etc/dnf/automatic.conf`.
  Antigravity 2.0+ and its CLI, and Zed resolve the latest stable native artifacts and
  their published checksums on each run; Codex and Claude Code use OpenAI's and
  Anthropic's native installers under `~/.local/bin`. goose is retired:
  `~/.local/bin/goose` and the goose Desktop RPM (`Goose`) or Flatpak that earlier runs
  installed are removed, and its config and sessions stay. Crush (a
  CLI; Charm ships no desktop app) comes from Charm's signed repository and updates
  with DNF. OpenCode is purged: the script-managed `~/.local/bin/opencode`, any OpenCode
  CLI/desktop RPM, and every native install (as on Arch: `~/.opencode/bin`, the
  installer's shell PATH lines, a desktop AppImage and its launcher); its config and
  data stay.
  Antigravity, its CLI, Claude Code, and Codex all update themselves in place. The
  Antigravity AppImage under `/opt/Antigravity` is owned by the desktop user (and
  needs the `fuse` package's `fusermount`); reruns keep a self-updated AppImage or
  `agy` that is at least the manifest version, and install the bundled launcher icon.
  The abandoned unsigned Antigravity 1.x RPM/repository, its exact
  script-managed IDE settings, VSCodium, and the retired Claude Code RPM, repository,
  and signing key are removed (the RPM only after the native `claude` is in place), while customized settings or
  repo files are preserved (and retired repos disabled). The script also installs a
  deliberately fixed, checksum-pinned Ookla speedtest CLI, then applies dotfiles, zram
  policy, services, and GDM settings.
  **Workstation security layer** (core profile, Arch gets the same layer with its own
  package/unit names): ClamAV with a light footprint — the freshclam daemon plus a
  one-time `freshclam` database bootstrap, `clamd@scan` with a real LocalSocket,
  notify-only on-access scanning of `~/Downloads` (never all of `/home`; detections
  are logged, nothing is blocked or quarantined), and a `clamav-media-scan` watcher
  service that follows the mount table (`findmnt --poll`) and read-only-scans each
  newly mounted USB/removable filesystem under `/run/media` via
  `clamdscan --fdpass --multiscan --infected` with per-filesystem scan stamps (each
  distinct filesystem is scanned once; the journal is the source of truth and desktop
  notifications are best effort). firewalld replaces the permissive stock
  FedoraWorkstation default: a custom `workstation` zone keeps SSH and Plex Remote
  Access (32400/tcp only) broadly reachable (WAN port forwarding is in use) and
  rejects everything else, while the
  source-bound `workstation-lan` zone (192.168.0.0/23 with its IPv6 ULA prefix and
  link-local, + SD-WAN 192.168.2.0/23) opens
  SSH (firewalld puts each packet in exactly one zone, so LAN peers never fall
  through to the default zone) plus the LAN services — Cockpit, GNOME Remote
  Desktop, mDNS/printer discovery, iperf3, and the hand-run LanCache (HTTP/HTTPS/DNS),
  NFS (with mountd/rpcbind) and Samba in every profile; Navidrome, OwnTone (library
  and web UI 3689, the web UI's live-update websocket 3688, MPD 6600), Plex
  (with its DLNA/GDM ports), Transmission's RPC/peer ports and Steam in-home
  streaming in full. Arch opens the media servers, Transmission and iperf3 in
  every profile because its hosts run them outside the script. Each networked game
  has its own firewalld service (`files/etc/firewalld/services/game-*.xml`, hosting
  and LAN-discovery ports): full adds Cro-Mag Rally's, the one networked game it
  installs, to `workstation-lan`, and the standalone games profile opens all of them
  through a separate `workstation-games` policy (ingress `workstation-lan`,
  egress `HOST`), so it never rewrites the zone core/full own. The games profile
  skips that step until core/full has set up firewalld. Games whose clients search
  the LAN from a random port (UT99/UT2004/UT3, the idTech 4 games, Quake II, RVGL,
  Wreckfest) also carry `<source-port>` entries so the servers' replies get in;
  firewalld cannot pair a source port with destination ports, so LAN peers sending
  from those ports reach any UDP port on the host. That is accepted for the trusted
  LAN sources only: drop the `<source-port>` lines to trade LAN browsing (direct
  connects still work) for a tighter policy. auditd runs with curated high-signal rules (identity/auth
  files, sudoers, sshd config, unit/cron/shell-rc persistence, module loading, time
  changes, mounts, auditd itself — no per-execve logging); Fedora's stock
  `-a task,never` rule, which silently disables all syscall auditing, is commented out. AIDE is scoped to
  configuration trees (`/etc`, `/usr/local`, `/root`) because `rpm -Va` already
  verifies packaged files and a whole-tree baseline would drown in nightly-update
  noise; the database is initialized once and a daily timer checks it without
  auto-rebaselining. The Wazuh agent is installed from Wazuh's signed repository
  (GPG key pinned by fingerprint, repo disabled by default so the agent never
  outpaces a future manager). It collects the audit log, plus one journald block filtered
  to the ClamAV units and `rasdaemon.service`, so ECC, machine-check and PCIe error records
  reach the manager too. It stays disabled until `--wazuh-manager` is supplied.
- `setup-debian-workstation.sh` — run as your normal user; Debian 13 (trixie) or later
  on amd64 or arm64. The Fedora script's counterpart, written for the Debian guests
  Google offers as much as for bare metal: ChromeOS's Linux development environment
  (Baguette, the container-less VM new installs get from ChromeOS 147, runs Debian 13),
  and the Android Linux Terminal and Googlebook OS (the same Terminal-app Debian VM).
  Debian 12 (bookworm, which older ChromeOS containers still run) is refused, with a
  pointer to a new Debian 13 guest. The environment is detected (ChromeOS:
  `/opt/google/cros-containers`, `cros.list` or `cros-garcon`; Android/Googlebook:
  the `droid` user plus its AVF/Terminal guest units such as `linux_vm_manager.service`,
  `ttyd_uds.service` + `ttyd_vsock_bridge`/`mnt-shared`, an `android` `virtiofs`
  `mnt-shared.mount`, or the legacy AVF packages/`ttyd.service`+`virtiofs.service`)
  and `--guest auto|none|crostini|android` overrides it. In a guest the host owns the
  kernel, firmware, display, audio, network, firewall, boot and host taskbar/Shelf
  pinning (which cannot be configured from inside the VM), so only the portable part
  runs: the repositories, developer packages, native tools, Rust, Flatpaks, dotfiles,
  the locale and prompt, and the held Wazuh agent. ChromeOS guests also keep Chrome,
  Chromium, Antigravity Desktop and unattended-upgrades (without automatic reboots);
  Android/Googlebook guests skip host-native duplicates (Antigravity Desktop, Chrome,
  Chromium — keeping `agy` CLI), USB/L2 tools (`arp-scan`, `ndisc6`, `qdl`, plus distro
  `adb`/`fastboot` on arm64), heavy media, cross-compile and high-fan-out packages (`fonts-noto-cjk`,
  `libboost-all-dev`, `maven`) and background unattended-upgrades, point
  high-churn tool caches at local `ext4` (`/etc/profile.d/90-android-guest-caches.sh`,
  away from the `virtiofs` `/mnt/shared` mount), expose Weston/Sommelier display sockets
  and software Vulkan/Wayland Ozone defaults across login shells, non-login shells and
  `systemd --user` (`/etc/profile.d/91-android-guest-display.sh` and
  `/etc/systemd/user-environment-generators/90-android-guest-display`, staying out of
  the way when `venus_enabled` or `gfxstream_enabled` is active), and merge 24×24 Weston
  panel launchers as a fenced block in `~/.config/weston.ini` (preserving Googlebook's
  stock `[libinput]`, `[core]` and `[shell]` settings), and on `linux_vm_manager` guests
  turn off the 3-minute `systemd-networkd` and `systemd-resolved` sleep watchdogs and
  configure `FallbackDNS` — and when `en*` is statically host-configured (rather than
  DHCPv4, as on arm64 Googlebook builds) also disable `cloud-init`/`netplan` DHCP on
  `en*` (`/etc/cloud/cloud.cfg.d/99-disable-network-config.cfg`,
  `/etc/systemd/network/05-unmanaged-en.network`) — so host sleep cannot wipe static
  IPv4, DNS or forwarded SSH without breaking DHCP-based guests. Re-running in a guest that
  previously ran under bare-metal detection automatically repairs it (and resumes cleanly
  if interrupted): updates any legacy bare-metal `debian.sources`, disables bare-metal services while
  keeping `ssh.service`, resets `default.target` to `multi-user.target`, purges
  bare-metal packages (including `pipewire-audio`/`xdg-terminal-exec`, restoring stock
  `pulseaudio` without pulling in `gnome-terminal`), and retires host-duplicated desktop
  apps. Bare metal (or an ordinary VM) also gets GNOME and GDM, Cockpit, zram, the
  Realtek USB firmware, rasdaemon and
  the same ClamAV/firewalld/auditd/AIDE layer as Fedora. `--profile full` is bare metal
  only; the games profiles are not ported, since game-packages publishes no apt
  repository.
  Vendor repositories (VS Code, Chrome, Charm, sing-box, GitHub CLI, Microsoft's
  Debian 13 repository for PowerShell, Wazuh, and Plex in full) are deb822
  `workstation-*.sources` files whose keys go into `/etc/apt/keyrings` only when the
  download holds exactly the pinned primary fingerprints (an already-installed pinned
  keyring is reused offline under `--no-upgrade` and kept with a warning on a transient
  key-download failure). Another sources file for one
  of those repositories is removed (apt refuses one repository with two keys), and a file
  that mixes one with other entries stops the run for a hand edit. Across bare metal,
  ordinary VMs and guests, Debian's own sources become `debian.sources` on Purdue's
  RCAC/PLUG mirror (updates, backports, every component, plus `security.debian.org`),
  and matching Debian entries (including cloud `mirror+file:` mirrorlists) in
  `sources.list` are commented out while ChromeOS's `cros.list` is left untouched. apt runs noninteractively with download retries and keeps locally changed
  conffiles; inside VMs and guests it also passes ephemeral `dpkg --force-unsafe-io`
  (flushed with `sync` afterward) and defers synchronous `man-db` dpkg triggers to
  `man-db.timer`. When packages from `<codename>-backports` are already installed (such as
  Mesa 26.x in Android's Debian 13 Terminal image), ephemeral per-source apt preferences
  align uninstalled sibling binaries (such as `libgbm-dev` and `mesa-va-drivers`) with
  backports while keeping unrelated packages on stable. debconf is
  preseeded so VS Code doesn't add its own repository and clamav-daemon leaves
  `clamd.conf` to the script.
  Tributary, Balun, Switchworks, Crossdock and Carryout install from the `-amd64.deb`
  or `-arm64.deb` of their latest GitHub release, checked against the SHA-256 GitHub
  publishes for the asset and skipped when the installed version is current. Transom
  installs from its release's Flatpak bundle, because its `.deb` needs newer FreeRDP and
  FFmpeg than Debian 13 has. uv, which Debian doesn't package, comes from Astral's
  checksummed release into `~/.local/bin`. On `amd64` (bare metal and guests alike),
  Google's official stable Android SDK Platform-Tools (`adb` and `fastboot`, verified
  against `repository2-3.xml`) install into `~/.local/share/android-platform-tools`
  (linked into `~/.local/bin`) while Debian's older `adb`/`fastboot` packages are purged
  (bare metal keeps `android-udev-rules`, and `arm64` bare metal/ChromeOS keeps Debian's
  packages since Google publishes no Linux arm64 archive). Antigravity, Codex, Claude Code and Zed
  install exactly as on Fedora (the installers are shared code, and a test keeps the
  copies identical), and OpenCode and goose are purged the same way. Debian's `rustup`
  replaces an installed `rustc`/`cargo` toolchain in one transaction. Lutris and
  Node.js/npm (with unused dependencies) are purged.
  Debian's non-login shells never read `/etc/profile.d`, so the Arch-style prompt
  replaces `/etc/bash.bashrc` and Debian's copy is moved aside with `dpkg-divert`.
  Full adds Plex (amd64 and arm64), the Navidrome release `.deb`, OwnTone built
  unprivileged from its checksummed release tarball into a `.deb` (`files/deb/owntone`,
  so dpkg tracks and removes it), Steam with its i386 libraries on amd64, the io.jor.*
  game Flatpaks and the desktop media apps, with the same `~/music` library setup as
  Fedora. Debian-specific security details: clamd's packaged AppArmor profile reads only
  home directories, so `/etc/apparmor.d/local/usr.sbin.clamd` lets it read the
  removable drives that udisks2 mounts under `/media`, which the media scan watches.
  Debian's `dailyaidecheck.timer` is disabled in favour of `aide-check.timer`, and the
  Wazuh agent is held with `apt-mark hold` instead of a disabled repository.
- `setup-win11-workstation.ps1` — run from an elevated PowerShell (5.1 is enough):
  `powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1`
  (`-Check`/`-DryRun` also run unelevated). Sets up
  OpenSSH Server via `enable-openssh-win11.ps1`, then installs the winget package set.
  Every managed package is checked for upgrades on every run unless explicitly marked
  presence-only: the deliberately fixed Speedtest CLI, and the Antigravity app, which
  updates itself. Claude Code, Codex CLI, and the Antigravity CLI come from each
  vendor's official per-user `install.ps1` so they update themselves; once a native
  command runs, the `Anthropic.ClaudeCode`, `OpenAI.Codex`, or `Google.AntigravityCLI`
  WinGet package it replaces is uninstalled. goose is retired: the goose CLI
  (`%USERPROFILE%\.local\bin\goose.exe`) and Goose Desktop
  (`%LOCALAPPDATA%\Programs\Goose` and its Start menu shortcut) that earlier runs
  installed are removed, and its settings stay.
  Crush (CLI only; there is no Crush desktop app) comes from Charm's
  `charmbracelet.crush` WinGet package. PowerShell 7 must be the MSI
  (`C:\Program Files\PowerShell\7`), not the Microsoft Store package: Codex's Windows
  sandbox can't launch the Store app-execution alias, so sandboxed agents could run no
  command. Apply installs the LTS MSI from the `PowerShell/PowerShell` GitHub release that
  `tools/metadata.json` names as LTS (WinGet's `Microsoft.PowerShell` follows the newer
  non-LTS line), SHA-256 checked against `hashes.sha256` and the asset digest, verifies it
  runs, then removes the Store package; `-Check` reports a Store copy or a non-LTS line as
  drift. A newer patch of the LTS line is kept; a newer line (7.7 from WinGet) is
  uninstalled first, after the LTS MSI is downloaded and verified, since the MSI refuses
  downgrades; runs from that `pwsh` skip the switch (its MSI closes every `pwsh`). The MSI
  opts into Microsoft Update (`USE_MU=1 ENABLE_MU=1`; this enables Microsoft Update
  machine-wide), which keeps it on its LTS line between runs. WinGet still matches the
  MSI to `Microsoft.PowerShell`, so a manual `winget upgrade --all` moves it to the
  non-LTS line until the next run switches it back. The highest stable Python 3 minor-package channel is resolved from WinGet
  rather than hard-coded. Antigravity IDE, VSCodium, and the OpenCode CLI and desktop app
  (`SST.opencode`, `SST.OpenCodeDesktop`) are removed, as are native OpenCode installs
  WinGet does not track: `%USERPROFILE%\.opencode\bin` with its user PATH entry and the
  `# opencode` PATH lines its install script adds to Git Bash rc files, and a desktop app
  installed directly from opencode.ai (through its own uninstaller; config and data
  stay), with
  Microsoft VS Code kept as the supported Windows editor. One `winget export` snapshot
  per source (winget, plus msstore for full's Store apps) decides the remaining state;
  `--include-unknown` keeps versionless registrations from
  silently freezing, so those vendor installers may run again. "Already installed" /
  "reboot required" results count as success, and any other failure is reported at the
  end (exit code 1) without stopping the run. `-HyperV`
  additionally enables the supported Windows optional feature on Pro, Enterprise, or
  Education; Windows 11 Home is rejected. Rust comes only from `Rustlang.Rustup`
  (legacy Rust MSI packages are removed). Balun and Transom have no WinGet packages yet,
  so each installs from its SHA-256-verified GitHub release (silent Inno Setup) and switches
  to `jm2.Balun` / `jm2.Transom` automatically once that ID resolves. GooGet comes from `google/googet`'s
  v3.5.1 GitHub release (3.5.0 was the first upstream release whose `googet install`
  honours `Provides`): the portable zip for the machine's architecture, checked against the
  SHA-256 pinned in the script before googet.exe and its licence notices are copied in.
  A googet the script installed from an earlier pinned release (such as v3.5.0 or the
  `jm2/googet` v3.5.0-rc2 fork build) is replaced on the next run without `-NoUpgrade`.
  googet is installed to `%ProgramData%\GooGet` the way googet's own
  `install.ps1` does, but with the root created already locked. A pre-existing root is
  used only when nothing in it is owned or writable by any account but Administrators and
  SYSTEM and it contains no junctions or symlinks; otherwise apply stops for you to remove
  it (nothing is repaired in place, since googet runs elevated from the machine PATH).
  Each run replaces googet.exe when the pinned release changes. `googet.conf` sets
  `allowunsafeurl: true` and `repos\game-packages.repo` points at crossdock's
  plain-HTTP GooGet repo on the LAN (`http://192.168.1.11:8080/goo/game-packages`). The
  `repos\linux-packages.repo` written before the rename is removed while it still holds
  what the script wrote.
  googet needs `GooGetRoot`, so shells opened before the first run must be reopened.
  From that repo, core installs `crossdock` and `carryout` (jm2 tools with no WinGet
  package) and full adds the Linux full profile's games: `bugdom`, `bugdom2`,
  `cro-mag-rally-net` (jm2's LAN-multiplayer Cro-Mag Rally), `mightymike`, `nanosaur`,
  `nanosaur2` and `ottomatic`. Each run installs what is missing and runs `googet
  install` over the rest so they move to the repo's latest (missing only with
  `-NoUpgrade`); while enthoo does not answer they are reported as deferred, not failed.
  Full adds Steam, GOG Galaxy, the SuperTux games, benchmarks, Plex, HDHomeRun, MakeMKV,
  and Google Drive from WinGet, plus Apple Music and Apple TV from the Microsoft Store
  (WinGet's `msstore` source; per-user apps, installed for the account running apply).
  iTunes is no longer installed; an existing copy is left in place.
  Full, games, big-games and games-repo runs keep a `Games` folder on your Desktop (the counterpart
  of the macOS Dock's Games folder): copies of every Start menu shortcut under a
  `Games (*)` folder (game-packages GooGet games, including crossdock games installed by
  hand outside the script), plus these shortcuts when installed: full's WinGet games and
  launchers (Extreme Tux Racer, SuperTux, SuperTuxKart, Heaven Benchmark, GOG Galaxy, Steam)
  and Battle.net, which is installed by hand. Each run adds missing copies,
  refreshes changed ones and removes the copies it made once their game is gone (recorded
  in a hidden `.lan-ipxe-games` file); anything you put in the folder is left alone.

Missing package-set entries are installed and existing Arch/AUR packages are updated.
Config files are rewritten only when their content, type, mode, or ownership differs;
follow-ups (`grub-mkconfig`, `sysctl`, `dconf update`, dracut builds) run only when
their inputs or validation require them. Workstation zram uses zstd, priority 100, and
`min(RAM, 8 GiB)`. Linux systemd services are enabled, not started, and come up on the
next boot. The Windows OpenSSH helper starts `sshd` immediately and opens Microsoft's
standard inbound TCP/22 firewall rule on all profiles; narrow that rule separately if
the workstation's policy requires it.

Windows helpers (called by `setup-win11-workstation.ps1`, also usable standalone):

- `enable-openssh-win11.ps1` — installs the OpenSSH Server capability, starts/enables
  `sshd`, ensures the firewall rule, sets PowerShell as the default SSH shell. The slow
  DISM capability query runs only when `sshd` is not already registered on the inbox
  binary (falling back to native Windows PowerShell when the DISM cmdlets report "Class
  not registered", as under PowerShell 7); `-Test` is a read-only, DISM-free probe the
  workstation setup uses to skip the whole step on a converged machine.
- `enable-hyperv-win11.ps1` — enables Hyper-V through the supported optional-feature
  API on eligible Windows editions and refuses the unsupported Windows 11 Home hack.

### Controller host — `setup-fedora-controllers.sh`

`setup-fedora-controllers.sh` sets up a Rocky/EL10 controller box: UniFi OS Server, Omada, Shadowsocks, Cockpit and a
dnsmasq LAN resolver (DNS only, never DHCP). The resolver uses the HaGeZi Pro blocklist and Cloudflare + Google upstreams
over IPv4 and IPv6. The script is self-contained: it writes every helper and unit itself, and it is idempotent. Run
`--help` to see the component flags.

Before its first `dnf` call on Rocky Linux, the script points the `baseos`, `appstream` and `extras` repositories at
Purdue's RCAC mirror (`https://plug-mirror.rcac.purdue.edu/rocky/$releasever/...`) and comments out their mirrorlists.
Rocky 10 still ships dnf 4, which has no `repos.override.d`, so it edits `/etc/yum.repos.d/rocky.repo` and
`rocky-extras.repo` in place; `rocky-repos` updates then arrive as `.rpmnew`. Other EL10 systems keep their mirrors.

#### Dry run (`--dry-run`)

`--dry-run` (or `DRY_RUN=1`) takes the same flags as a real run and walks every step against the live host without
changing anything. It still needs root, because it reads root-only state.

- **Read-only queries run for real**, so every decision matches a real run: rpm, `systemctl is-active`/`is-enabled`,
  firewalld zone and service queries, podman image identities, `tune2fs -l`, and the UniFi OS release metadata.
- **Host-changing commands are printed instead of run**, as `[dry-run] would ...` lines. The packages listed are the
  ones still missing; the unit lines show enable/start/stop/restart decisions; the firewall lines are net zone changes.
- **File writes go to a private overlay** under `${TMPDIR:-/var/tmp}`. The script's own later reads see the would-be
  content, so the restart decisions are the real ones, and Quadlet and `dnsmasq --test` validation run on the merged
  result. The run ends with a diff of every file it would create, change or remove, secrets redacted.
  `DRY_RUN_KEEP=1` keeps the rendered files for inspection.
- **Lancache preview.** With `--lancache`, the dry run runs the would-be `lancache-gen` into the overlay, so the report
  shows the exact overrides it would install. It also probes the heartbeat once to say whether the overrides would go
  live.
- **Reported but not done:** pulling images (restart decisions assume the local copy is current), downloading and
  running the UniFi OS installer (its URL gets a HEAD check), readiness waits, and the MongoDB user check.

`tests/test-controller-dry-run.sh` runs the dry run in a throwaway Rocky 10 container as root, using shims that log
any mutating call. It covers five scenarios: a fresh host, an existing DNS box with the legacy Steam toggle and
small-storage on, DNS turned off, a fresh UniFi OS install, and a host already converged by a previous run. Each one
must leave the filesystem byte-identical and send no mutating call to a shim. The converged host must also show zero
file changes and no restarts. A separate check confirms the dry-run restart hash equals the real one.

#### LanCache steering (`--lancache <ip>`)

The site with the cache runs `--lancache 192.168.1.11` (enthoo). dnsmasq then answers every
[uklans/cache-domains](https://github.com/uklans/cache-domains) name (Steam, Epic, Battle.net, Riot, Windows Update and
others) with the cache's IPv4 address. If the cache goes down, the overrides are withdrawn and clients download straight
from the CDNs. There is no `lancache-dns` container, and enthoo is never used as a resolver.

| Piece | Role |
| --- | --- |
| `lancache-gen` (`lancache-gen.timer`, weekly) | Clones cache-domains into `/var/lib/cache-domains` (later runs fetch it and hard-reset, which survives upstream history rewrites) and writes `/etc/dnsmasq.lancache/lancache.conf`, which sits outside the conf-dir. If the fetch fails, it still rebuilds from the existing checkout, so a changed cache IP takes effect, and it exits non-zero. For each domain it writes an `address=/<d>/<ip>` line and a `local=/<d>/` line. It refuses a list with fewer than 20 domains, or one that fails `dnsmasq --test`, and keeps the last good file. If the overrides are live, it hands the refresh to the toggle. |
| `lancache-toggle` (`lancache-toggle.timer`, every 10 s) | Probes `http://<ip>/lancache-heartbeat` with a 2 s timeout. After 3 consecutive passes it copies the overrides to `/etc/dnsmasq.d/50-lancache.conf`; after 2 consecutive misses it removes them. Each change restarts dnsmasq, because SIGHUP doesn't re-read `address=` lines. It refuses a source generated for a different cache IP. Runs are serialised with `flock` on `/run/lancache-toggle.lock`, and counters live in `/run/lancache-toggle/`. Only state changes are logged (`journalctl -t lancache-toggle`); `LogLevelMax=notice` drops systemd's start/finish lines for each probe. |
| Toggle failure handling | Before installing anything, the toggle runs `dnsmasq --test` on the current config. A config that is already broken is never restarted, and the toggle retries after 10 minutes. The previous live copy is kept until the new one has passed `--test` and a restart. If the overrides break `--test`, the previous state comes back and they stay off until lancache-gen writes a new source. If the restart fails, the previous state comes back, `systemctl restart dnsmasq` recovers DNS, and the toggle retries after 10 minutes. `lancache-ctl enable`/`regen` retry at once. |
| `lancache-ctl status\|enable\|disable\|regen` | `status` shows whether the overrides are active, the source commit, the counters, the manual flag, any failed attempt with its retry time, and live A/AAAA lookups of `lancache.steamcontent.com`. `disable` creates `/etc/dnsmasq.lancache/disabled`, which keeps the overrides off whatever the heartbeat says (including after a reboot) and applies at once. `enable` clears that flag and any failure hold-off. |
| `/etc/dnsmasq.d/40-lancache-base.conf` | `local-ttl=30`, always loaded. dnsmasq's default of 0 makes answers from local data uncacheable. With 30, the UXG and clients cache each override for up to 30 s, which saves repeat lookups during big downloads but lets them use the cache IP for up to 30 s after a withdrawal. Worst-case failover is about 20 s of detection plus 30 s. The TTL also applies to `/etc/hosts` answers and blocked names. |

`--no-lancache` (or `--no-dns`) removes the timers, scripts, overrides, the cache-domains checkout and the flag, and then
restarts dnsmasq. Re-running the script also removes the Steam-only steering this replaced (`lancache-watch.timer`,
`/etc/dnsmasq.d/lancache.conf`). `tests/test-controller-lancache.sh` runs the real helper text, unprivileged and
offline. It uses a fixture repo, a fake heartbeat, a stub upstream and a scratch dnsmasq to cover hysteresis, the
AAAA/TTL answers, the manual flag, refresh, rejection and locking.

Verified November 2026:

- **cache-domains layout:** `cache_domains.json` → `.cache_domains[].domain_files[]` → `.txt` lists that use `#`
  comments and `*.` wildcards. The list held 131 domains at commit `f7d6206f4769`, and Rocky's `dnsmasq --test` accepts
  the generated file.
- **AAAA leak:** an `address=` line on its own does **not** produce NODATA for AAAA. Both dnsmasq 2.90 (EL10) and 2.93
  forward the AAAA query upstream, so dual-stack clients could reach the CDN over IPv6 and skip the cache. A `local=/<d>/`
  line next to it, as uklans' own `create-dnsmasq.sh` emits, makes AAAA (and every other non-A type) NOERROR/NODATA.
  Every other name keeps its A and AAAA records.
- **Heartbeat:** the monolithic image serves `location = /lancache-heartbeat { return 204; }`
  (`overlay/etc/nginx/sites-available/cache.conf.d/90_lancache_heartbeat.conf`).
- **Copy, not symlink:** EL10's SELinux policy gives `dnsmasq_t` no read on `dnsmasq_etc_t` symlinks, so a symlink in
  `/etc/dnsmasq.d` would be denied. The toggle therefore stages a dotfile (which conf-dir always skips) and renames it
  into place atomically.
- **Upstreams:** the IPv6 Cloudflare and Google upstreams are already present beside the IPv4 ones.

**Enthoo requirement:** the monolithic container's `UPSTREAM_DNS` must point at public resolvers (for example
`1.1.1.1 8.8.8.8`), never at the controller or the UXG. Otherwise nginx resolves the CDN names to itself and loops.
HTTPS requests for these names reach enthoo's SNI passthrough on port 443. The heartbeat checks only the HTTP cache.

### `files/` — config payloads

Dotfiles and system config consumed by the workstation setup scripts: `bashrc`,
`vimrc`, `grub` defaults, `etc/locale.conf`, `etc/sysctl.d/99-inotify.conf`,
`etc/systemd/zram-generator.conf`,
`etc/cron.daily/pacman-update` (unattended Arch updates + reboot scheduling),
`etc/dnf/automatic.conf` (Fedora automatic updates + reboot when needed),
`etc/dnf/libdnf5.conf.d/80-protobuf3-c.conf` (Fedora 45 protobuf-c repair),
`etc/dconf/db/gdm.d/10-font-settings`, `etc/xdg/gnome-mimeapps.list` (Google Chrome as
GNOME's default browser), Fedora repo definitions under
`etc/yum.repos.d/` (including the disabled-by-default `wazuh.repo`), and the Fedora
Antigravity desktop entry under `usr/share/applications/`. `etc/pacman.conf` is kept
for reference only — the Arch script deliberately does not install it.

The workstation security layer also lives here, mirroring its destination paths:
`etc/clamd.d/scan.conf` and `etc/clamav/clamd.conf` (ClamAV daemon configs whose
watched `~/Downloads` directories are generated at apply time, since clamd.conf has
no glob support), the `clamav-clamonacc.service.d/` drop-ins (notify-only on-access:
detections go to the journal; Arch's packaged `--move` quarantine flag is reset),
`etc/systemd/system/clamav-media-scan.service` plus
`usr/local/libexec/clamav-media-scan` (mount watcher that read-only-scans newly
mounted removable media), `etc/firewalld/zones/workstation.xml` and the service
definitions under `etc/firewalld/services/` (the source-bound
`workstation-lan.xml` zone is rendered per profile), `etc/audit/rules.d/50-workstation.rules`, `etc/aide.conf`, and the
`aide-check.{service,timer}` units.

### Untrusted-media malware triage — `scan-untrusted-media.sh`

Read-only triage of untrusted removable media from any platform (Windows,
macOS, iOS/iPadOS/tvOS, Linux, Android) — USB drives, disk images, or
already-mounted directories. Run as your normal
user; privileged steps go through sudo. Missing tools are installed with dnf
(Fedora 41+), pacman (Arch; apfs-fuse is AUR-only) or apt (Debian 13+ and
Ubuntu; apfs-fuse is not packaged there, so APFS volumes become coverage
gaps).

**ChromeOS (Crostini):** ChromeOS keeps USB drives for itself, and the Linux
container can neither see their block devices nor mount, loop-attach or lock
anything read-only, so only directory targets work there: plug the drive in,
choose "Share with Linux" for it in the Files app, and scan
`/mnt/chromeos/removable/<label>` (block devices and images are refused with
that hint). ChromeOS's own sandboxed drivers parse the filesystem, which is a
reasonable place for hostile metadata, but the drive is mounted read-write and
may be previewed by the Files app first (managed devices can enforce the
external-storage read-only policy), the shared folder is slow for a scan that
reads all data three times, and imaging, LVM/LUKS/BitLocker and the udev hold
do not apply.

```bash
scan-untrusted-media.sh --prepare-session          # first, before any drive is plugged in
scan-untrusted-media.sh /dev/sdb                   # scan the drive in place, read-only
scan-untrusted-media.sh --image-dir /data/images /dev/sdb   # image it first, scan the image
scan-untrusted-media.sh /data/images/drive1.img    # rescan an existing image
scan-untrusted-media.sh --restore-session          # afterwards, undo --prepare-session
```

Run `--prepare-session` before attaching any drive: it turns GNOME automount,
autorun, thumbnailers and removable-media indexing off (saving a restore script
under `~/.local/state/scan-untrusted-media/`), installs a runtime udev rule that
keeps udev from auto-processing untrusted block devices (no md RAID assembly,
btrfs device scan or LVM auto-activation on plug or revalidation — USB drives
and the loop devices `--image-dir` uses alike; `/run`-local, gone at reboot)
and exits, so a freshly plugged drive is not mounted, previewed or parsed
before the scan starts. `--restore-session` undoes both and removes the rule.
A scan run installs the same protections for its duration (needs sudo). Block devices are
refused while mounted or held by md/LVM/device-mapper, set read-only and
scanned in place — or, only with
`--image-dir`, imaged with ddrescue first (image SHA-256 and unreadable
sectors recorded) and the image attached read-only; every
partition and APFS volume is mounted `ro,nosuid,nodev,noexec` with journal
replay off: FAT/exFAT, NTFS, ext2/3/4, XFS, Btrfs (at `subvolid=5`, the
volume's real top level, so the media cannot point the scan at an empty
default subvolume; subvolumes are scanned, each one an honest gap if that
fails), F2FS, HFS+, ISO/UDF,
SquashFS/EROFS, and APFS via apfs-fuse (per-volume enumeration, FileVault
password prompt; apfs-fuse and apfsutil run as your user, not root, over an
ACL-granted read-only device node). LVM volume groups are activated with every
logical volume read-only and only linear/striped segments (thin/cache/raid/vdo
LVs stay down as coverage gaps; refused when the VG name clashes with one on
the host), and LUKS
or BitLocker volumes are unlocked read-only after a y/N prompt for their
passphrase or recovery key, so the usual LUKS→LVM→ext4/XFS layouts are
covered. Any other filesystem type is not mounted at all: obsolete or rarely
audited kernel drivers (classic HFS, JFS, ReiserFS, UFS, ...) are not exposed
to hostile metadata, and there is no ntfs-3g fallback (its userspace parser
has a history of heap overflows; NTFS goes through the kernel's ntfs3 only).
Each
volume is scanned inside a transient systemd sandbox — invoking user +
`CAP_DAC_READ_SEARCH` only, no network, no sockets at all, a `@system-service`
syscall allowlist (no ptrace), its own PID namespace on systemd 257+ (no
view of the scan script's process at all), `/root`, `/etc/ssh`, `~/.ssh`,
`~/.gnupg` and the VirusTotal key inaccessible (`/etc/shadow` cannot be
hidden: SELinux forbids systemd from mounting over it), and the worker's only writable path is its own output
directory, where any symlink or special file it leaves is removed and
recorded as tampering: a compromised scanner cannot rewrite the report the
host reads back, reach the session bus or trace the scan script (it still runs as your user, so treat a scanner compromise as a
user-account compromise). Inside: full inventory with
SHA-256 manifest, ClamAV with raised limits (PUA and macro alerts;
encrypted/oversize files become coverage gaps, not silent passes), YARA with
the checksum-verified YARA Forge rules (score ≥ 75 → LIKELY, lower → REVIEW),
an executable/auto-run inventory for every platform (PE/ELF/Mach-O/DEX
binaries; APK, IPA, MSI/MSIX, DMG/PKG, deb/rpm/AppImage packages; scripts;
app bundles and extensions; iOS/macOS configuration profiles; shortcuts and
disk images; macro documents; launch agents, Startup folders, scheduled tasks,
autostart/systemd/cron entries, shell start-up files; setuid), and
content-vs-extension checks (an executable named like a document is LIKELY,
any other mismatch such as a ".pdf" that is not a PDF is REVIEW). OS metadata
(AppleDouble `._*`, Spotlight, Recycle Bin) is scanned but counted separately.
Files of 2 GiB or more are recorded as ClamAV coverage gaps (its hard limit).
The report TSVs escape every control character in file names — including raw
C1 bytes and Unicode bidi overrides, which a terminal would otherwise execute
or use to disguise a path — so they are safe
to view in a terminal; `clamscan.log`/`yara.log` are raw tool output. The
report lists DEFINITE / LIKELY / REVIEW findings plus coverage gaps; exit 0 no
DEFINITE or LIKELY findings (REVIEW-only findings also exit 0), 3 findings, 1
error. Everything printed during the run is also saved as
`console.log` in the report directory (colour codes and control characters
stripped from both the terminal and the log copy), so the report folder alone is a complete record. While each volume scans, its phase and progress are
printed once a minute (inventory size, hashing files/GiB with an ETA, file
typing, classification, ClamAV batches with an ETA, YARA); the data is read
three times (hashing, ClamAV, YARA), and the classification pass is CPU-only,
so a pause in disk activity there is expected.

- `--image-dir DIR` — image block devices with ddrescue into DIR (an existing
  directory) and scan the image; without it devices are scanned in place,
  strictly read-only;
  `--report-dir DIR` (default `./media-scan-YYYYmmdd-HHMMSS`); `--resume` continues
  an interrupted image of the same drive (an existing image or map is otherwise
  refused, since readers and serial-less sticks would reuse another drive's image).
- `--yara-set core|extended|full` (default extended), `--yara-rules FILE`,
  `--no-yara`, `--clam-db PATH`, `--no-update` — rule and signature sources,
  and whether definitions/rules are refreshed.
- `--vt` — VirusTotal lookups of SHA-256 hashes only, never file contents (key
  from `$VT_API_KEY` or `~/.config/virustotal/api-key`), rate-limited to the
  public-API 4/min (`--vt-rate N`; `--vt-all` looks up every file).
- `--keep-mounted` — leave volumes mounted read-only for manual review;
  `--no-session-hardening` — skip the GNOME changes.

Limitations: HFS+ transparent-compression (decmpfs) files read as zero-length
on Linux; encrypted volumes need their passphrase at the terminal; md RAID,
ZFS, Windows ReFS/Storage Spaces, thin/cache/raid LVM volumes, LVM groups
spanning other disks and unlisted filesystems are not opened — all of these
surface as coverage gaps; installing `kernel-modules-extra` for HFS+ leaves
the classic HFS and similar modules loadable on the host even after
`--restore-session` (blacklist them with `install <module> /bin/false` in
`/etc/modprobe.d` if that matters to you); no scan can prove media clean —
the coverage-gap list is the confidence indicator.

#### Neutralizing reviewed threats (`--export`, `--quarantine`)

Every scan also writes `quarantine.tsv` next to `findings.tsv`: one line per
flagged file (`volume_tag, sha256, class, detail, relpath`), DEFINITE and LIKELY
lines active, REVIEW lines commented out with `# `. Review it, uncomment what
you also want gone and comment out false positives — only active lines are
acted on. `volumes.tsv` records each volume's source, filesystem UUID, APFS
volume index and partition number so the same volume is found again later (by
UUID, else by filesystem type + partition number; ambiguity is refused).

```bash
scan-untrusted-media.sh --image-dir /data/images /dev/sdb    # 1. scan
$EDITOR media-scan-*/quarantine.tsv                          # 2. review the selection
scan-untrusted-media.sh --export media-scan-X ~/clean /dev/sdb   # 3a. copy the rest out
scan-untrusted-media.sh --quarantine media-scan-X /dev/sdb       # 3b. or neutralize in place
```

- `--export REPORT_DIR DEST TARGET` (preferred; never writes to the media) —
  TARGET (the drive, its image, or a scanned directory) is mounted read-only
  exactly as for a scan, and every regular file is copied to `DEST/<tag>/` inside
  the same systemd sandbox as the scan worker (user + `CAP_DAC_READ_SEARCH`, no
  network, writes only to DEST and the report). Left out: selected files and
  anything else with the SHA-256 of a selected file; files not in the scan's
  inventory (never scanned); symlinks, devices and FIFOs; OS clutter (`._*`,
  `.DS_Store`, `.Spotlight-V100`, `.fseventsd`, `.Trashes`, `$RECYCLE.BIN`,
  `System Volume Information`, ... — `--keep-metadata` keeps it). Copies are
  plain 0644 files in 0755 directories (no exec/setuid bits, owners, xattrs or
  ACLs), and each copy's SHA-256 is recomputed and must equal the scan's —
  otherwise the copy is deleted and logged as changed since the scan. DEST
  must be new or empty and outside `/tmp`, `/var/tmp` and the media.
- `--quarantine REPORT_DIR TARGET` (when the drive must stay in use) — after a
  y/N confirmation (`--yes` skips it), each affected partition (and its disk,
  if the kernel requires it) is made writable, mounted
  `rw,nosuid,nodev,noexec`, and every selected file whose SHA-256 still
  matches is archived to `REPORT_DIR/quarantine/<sha256>.7z` (7-Zip, password
  `infected`, encrypted headers, member named by its hash), the archive is
  tested and its content re-hashed, and only then is the original deleted and
  `<name>.QUARANTINED.txt` left in its place (hash, detection, date, archive,
  how to restore; never written through a planted symlink). The volume is then
  synced, unmounted and set read-only again. Only vfat, exfat, ntfs (ntfs3),
  ext2/3/4, btrfs and xfs are accepted; APFS and HFS+ have no
  safe Linux write driver — do those on a Mac or macOS VM, or use `--export`.
  Installs the `7zip` package (provides `7z` on Fedora and Arch) when missing.

Each run writes `REPORT_DIR/export-<timestamp>.log` or
`quarantine-<timestamp>.log` (one line per file: status, reason, volume,
SHA-256, path) and prints counts per status and reason; exit 0 complete, 3
incomplete (mismatches, missing files, unmatched volumes, selected lines that
matched nothing), 1 error. `--export` refuses to start while any active
`quarantine.tsv` line does not map to a scanned file (same volume, path and
SHA-256), since it could not leave that file out.

Residual risk: any mount, read-only included, runs the kernel's filesystem
driver on metadata an attacker may have crafted, and `--quarantine`'s
read-write mount also replays journals and exercises the driver's write
paths. The allowlisted drivers (ntfs3, hfsplus, f2fs, udf, ...) have open
syzbot bugs, and cryptsetup's BitLocker parser, LVM metadata and `blkid`
still run as root. The scan worker itself runs as your user with
`CAP_DAC_READ_SEARCH`, so a parser compromise there means user-account
compromise. For truly hostile media, do the whole scan inside a disposable VM
(prefer `--export` from the ddrescue image, and run `--quarantine` only
there); on the host, prefer `--export` over `--quarantine`.

### Mellanox firmware tool — `mlnx-fw-flash-update.sh`

Detector and cross-flasher for ConnectX-3 through ConnectX-7 NICs. It queries cards with
`mstflint`, flashes stock NVIDIA firmware (including an OEM→stock cross-flash with
`-allow_psid_change`), and sets up UEFI or legacy boot ROM options with `mstconfig`.
Requires root, `mstflint` and `pciutils`. **Firmware flashing is inherently risky.**

It asks for everything by default, and every prompt also has a flag (`--help` lists
them):

- **Image:** `--image` takes a downloaded `.zip` or `.bin`, or a URL to one, so you can
  download in a browser and skip pasting links. `--checksum` verifies the SHA-256 or MD5
  from NVIDIA's download page.
- **Repeat runs:** `--device`, `--uefi`/`--no-uefi`, `--reset`/`--no-reset` and `--yes`
  make a repeat run one command. `--all-matching` also flashes every other card with the
  same PSID and family.
- **Backup:** before each burn it asks (y/n, Enter = yes) whether to read the card's
  current firmware back with `mstflint ri`, along with its query and `mstconfig` output,
  into a dated folder under `/var/lib/lan-ipxe/mlnx-fw-backups`. `--backup` or
  `--no-backup` answers the question in advance, and `--yes` backs up. Once you choose a
  backup, a failed read-back blocks the burn.
- **OEM cards:** it lists the NVIDIA models of the same family from the KCORES list,
  with their part number, PSID, ports and speed. On a cross-flash it shows which model
  the image is for, and refuses an image KCORES places in another family.
- **Online update (`--online`):** standard (`MT_`) cards can be updated by NVIDIA's
  `mlxfwmanager` (MFT) instead, which fetches the latest image itself.
- **Always refused:** an unqueryable card, an image of another family, and a checksum
  mismatch. A downgrade needs `--allow-downgrade` (or typing DOWNGRADE). With `--yes`, a
  cross-flash also needs `--allow-crossflash`.
- **After a UEFI change:** it reports the boot settings the card will use from the next
  boot.

## Typical run order

1. One-time: point DHCP at the TFTP server (`ipxe.efi` for UEFI, `undionly.kpxe` for
   BIOS); set `ENABLE_TFTP_BOOTSTRAP=true` for the first run to fetch the binaries. If
   the router can hand out only one boot file (a UniFi gateway), use
   `ENABLE_PROXY_DHCP` instead and turn the router's Network Boot off. For Secure Boot
   clients, keep `ENABLE_SECURE_BOOT` on (it needs the proxy DHCP or a DHCP server that
   names `x86_64-sb/snponly-shimx64.efi` and `arm64-sb/snponly-shimaa64.efi`).
2. Periodically (cron or manual): `./update-pxe-images.sh` on the server to refresh
   distro versions and regenerate the menu.
3. Optional: `sudo ./build_archiso.sh` to rebuild the custom Arch image; enable
   `ENABLE_CUSTOM_ARCHISO`.
4. Optional: build the Win11 VHDX on the Windows machine, convert to raw, configure
   the iSCSI target, enable `ENABLE_WIN11_PXE`.
5. After installing an OS on a workstation: run the matching
   `setup-*-workstation.*` script (re-run any time to converge).

## Notes

- `update-pxe-images.sh` writes to the live server paths and needs root; pass
  `--test` (or `DRY_RUN=true`) to generate into `./pxe_test/` instead. It publishes
  `default.ipxe` atomically and keeps a `.bak` of the previous menu. Besides curl it
  needs `python3` (the live-ISO reader).
- CI discovers every Bash and PowerShell/data file instead of relying on a hand-kept
  list. It runs actionlint on workflows, Bash syntax + ShellCheck, PowerShell parsing +
  PSScriptAnalyzer with a no-growth warning baseline, imports every `.psd1`, and
  parses/tests the Windows workstation helpers under both PowerShell Core and an
  actual Windows PowerShell 5.1 runner. It
  also runs the catalog, WinGet-inventory, Hyper-V state, file-convergence, Arch
  kernel-reboot, and zram-generator tests under `tests/`. The test scripts can be run
  locally; the zram test requires `systemd-zram-generator` and the static checks
  require ShellCheck and PSScriptAnalyzer 1.25.0.
- Build artifacts (`*.vhdx`, `*.iso`, `*.img`, `*.raw`, `pxe_test/`, `archiso/`,
  `custom_archiso/`) are gitignored.
- Server address/ports, mirror URLs, and the iSCSI IQN namespace
  (`iqn.2026-02.lan.pxe`) are currently hard-coded constants at the top of
  `update-pxe-images.sh` and inside the Win11 stanza.
- The Win11 image intentionally trades security for LAN convenience (blank-password
  autologon admin, hardware-check bypasses, no CHAP on the target) — do not expose
  any of this beyond a trusted network.
