<#
.SYNOPSIS
Idempotent Windows 11 workstation setup with core, full, games, big-games and games-repo profiles.

.DESCRIPTION
Replaces the former comtrya manifest win11_workstation.yaml (comtrya is
unmaintained upstream). Apply from an elevated PowerShell; Windows PowerShell
5.1 is enough (PowerShell 7 is one of the packages it installs). -DryRun and
-Check never change the system and do not require elevation.

Profiles: core (the default) is every developer toolchain, editor, agent,
browser and everyday utility. Full adds games/launchers and media
servers/players/rippers, plus Apple Music and Apple TV from the Microsoft
Store (WinGet's msstore source; per-user apps, so they install for the
account running apply). Games stands alone - it is not added on top of core
or full and touches nothing else: it installs GooGet from its GitHub
release (step 7) and installs every game the LAN
game-packages GooGet repo publishes for this machine, one source per game
(GOG, then Steam, then any other), leaving out the largest when the set would
leave less than 20% of the Program Files drive free. Games takes only the
games under 50 GiB installed (estimated from the download size); big-games
does the same for the games of 50 GiB or more, with their other sources and
DLC. Each game is a separate
googet install whose cached .goo is cleared afterwards (googet remove
downloads it again when needed). Games-repo also stands alone and does only
the games profile's setup steps: GooGet, googet.conf
and the game-packages repo. It installs no games and nothing from core or full.

Safe to re-run: every step reconciles state first. Installed desired packages
receive an exact-ID WinGet upgrade check unless they are explicitly exempted
as presence-only or -NoUpgrade is given.

  1. OpenSSH Server via enable-openssh-win11.ps1. Every run reconciles the
     capability, sshd state/start type, firewall rule, and DefaultShell.
  2. Hyper-V via the supported Windows optional feature - only with -HyperV.
     Windows 11 Pro/Enterprise (not Home) and compatible hardware are required.
  3. The winget package set for the selected profile. One `winget export`
     snapshot per source (winget, plus msstore for full's Store apps) decides
     what is missing; an unavailable msstore source fails only the Store
     apps. Installed desired
     packages are checked for updates every run, except for the explicitly
     presence-only Speedtest CLI and the Antigravity app, which updates
     itself. The legacy Antigravity IDE, VSCodium and
     standalone Rust MSI packages are removed in favor of Antigravity 2.0,
     Microsoft VS Code and rustup; the OpenCode CLI and desktop app
     (SST.opencode, SST.OpenCodeDesktop) and any native OpenCode install
     (%USERPROFILE%\.opencode\bin with its PATH entry and Git Bash rc lines,
     or a desktop app installed directly from opencode.ai) are removed in
     favor of Goose and
     Crush (charmbracelet.crush, Charm's own WinGet package; Crush has no
     desktop app). An update whose installer technology changed (LLVM 23
     moved from NSIS to MSI) is applied as an uninstall plus a fresh
     install, as winget requires. PowerShell 7 is not a WinGet package: it
     is the LTS MSI from the PowerShell/PowerShell GitHub release that
     tools/metadata.json names as LTS (WinGet's Microsoft.PowerShell follows
     the newer non-LTS line), SHA-256 checked against hashes.sha256 and the
     asset digest, and opted into Microsoft Update, which keeps it on its LTS
     line in between. A newer patch of the LTS line is kept; a newer line
     (7.7 from WinGet) is uninstalled first (the MSI refuses downgrades),
     after the LTS MSI is downloaded and verified. Run from that PowerShell
     7, the switch is skipped (its MSI closes every pwsh, ending the run);
     run from powershell.exe. A Store copy is removed once the MSI runs.
     "Already installed" and "reboot required"
     results count as success; any other failure is reported at the end
     (exit code 1) without stopping the run, so one broken installer never
     blocks the rest.
  4. Claude Code, Codex CLI, the Antigravity CLI and the goose CLI from each
     vendor's official per-user installer, so they update themselves in
     place. The WinGet packages they replace (Anthropic.ClaudeCode,
     OpenAI.Codex, Google.AntigravityCLI) are uninstalled once the native
     command runs. goose publishes x64 Windows builds only, so it is skipped
     on ARM64.
  5. Goose Desktop from the latest stable aaif-goose/goose release: the
     official Goose-win32-x64.zip, SHA-256 checked against the GitHub asset
     digest, unpacked per user under %LOCALAPPDATA%\Programs\Goose with a
     Start menu shortcut. The zip build does not update itself, so each run
     replaces it when a newer release exists. x64 only; skipped on ARM64.
  6. Rust through rustup only: a stable default toolchain (only when none is
     configured) with rustfmt, clippy and rust-analyzer.
  7. GooGet from jm2/googet's v3.5.0-rc2 GitHub release (the portable zip
     for this architecture, SHA-256 pinned in this script), installed to
     %ProgramData%\GooGet the way googet's own install.ps1 does (GooGetRoot,
     machine PATH, ACLs), except that the root is created already locked and
     a pre-existing one is used only when nothing in it is owned or writable
     by any account but Administrators and SYSTEM and it holds no junctions
     or symlinks; otherwise apply stops for a person to remove it. Each run
     replaces googet.exe when the pinned release changes.
     googet.conf allows plain-HTTP repos and repos\game-packages.repo points
     at crossdock's game-packages GooGet repo on enthoo. The repo file from
     before the rename (repos\linux-packages.repo) is removed. From that repo,
     core installs crossdock and carryout and full adds the Linux full
     profile's games (bugdom, bugdom2, cro-mag-rally-net, mightymike,
     nanosaur, nanosaur2, ottomatic): missing ones are installed, installed
     ones updated to the repo's latest (missing only with -NoUpgrade), and
     everything is deferred while enthoo is unreachable.

Exit codes: 0 converged (or -DryRun), 1 error/failed install, 2 drift found by
-Check.

.PARAMETER WorkstationProfile
core (default), full, games, big-games or games-repo; also accepted as -Profile. Full adds games/launchers
and media extras. Games runs on its own: GooGet and every
game under 50 GiB in the LAN game-packages repo that fits. Big-games is the same for the
games of 50 GiB or more. Games-repo runs on its own too: the same GooGet and
repo setup, without installing any games.

.PARAMETER KeepFree
games and big-games only: keep this percentage (0-99) of the Program Files
drive free instead of the default 20. 0 or 1 lets the games fill nearly all
of it; a game GooGet cannot fit still fails on its own.

.PARAMETER Check
Read-only state check: report CURRENT/DRIFT for OpenSSH, Hyper-V (with
-HyperV), every package in the profile, legacy packages, the native CLIs,
Goose Desktop, the Rust toolchain, and GooGet with its repo. Exits 2 when anything drifted. Requires Windows and winget.

.PARAMETER DryRun
Offline, read-only plan: print every step and WinGet ID the profile would
apply without querying or changing anything. Runs on any PowerShell host.

.PARAMETER NoUpgrade
Install missing packages only; skip upgrade checks of installed packages,
native CLI and Goose Desktop refreshes, the rustup toolchain update, and
GooGet release changes.

.PARAMETER HyperV
Also enable the supported Hyper-V optional feature. Windows 11 Home is rejected;
supported editions generally need a reboot afterwards.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Profile full -HyperV

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Profile full -DryRun

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Check -NoUpgrade

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Profile games

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Profile big-games

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Profile games -KeepFree 1

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup-win11-workstation.ps1 -Profile games-repo
#>
[CmdletBinding()]
param(
    # Not named $Profile: that would shadow the automatic $PROFILE variable.
    [Alias('Profile')]
    [ValidateSet('core', 'full', 'games', 'big-games', 'games-repo')]
    [string]$WorkstationProfile = 'core',

    # games and big-games: the percentage of the drive to keep free.
    [ValidateRange(0, 99)]
    [int]$KeepFree,

    [switch]$Check,

    [switch]$DryRun,

    [switch]$NoUpgrade,

    [switch]$HyperV
)

$ErrorActionPreference = 'Stop'
# winget's non-zero exit codes are interpreted by hand below; keep
# PowerShell 7.4+ from turning them into terminating errors.
$PSNativeCommandUseErrorActionPreference = $false

#--- Config -----------------------------------------------------------------
$OpenSshDefaultShell = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'

# core: every developer toolchain, editor, agent, browser and everyday utility.
$WingetPackages = @(
    '7zip.7zip'
    # Crush (CLI only; Charm ships no desktop app) from Charm's WinGet package.
    'charmbracelet.crush'
    'GIMP.GIMP.3'
    'Git.Git'
    'GitHub.GitHubDesktop'
    'GitHub.cli'
    'GoLang.Go'
    'Google.AndroidStudio'
    'Google.Antigravity'
    'Google.Chrome'
    'Google.PlatformTools'
    'Inkscape.Inkscape'
    'Jigsaw.OutlineManager'
    # 'Jigsaw.Outline'                # not present upstream
    'jm2.Tributary'
    'Kitware.CMake'
    'LLVM.LLVM'
    'MediaArea.MediaInfo.GUI'
    'Meld.Meld'
    # PowerShell 7 is not here: it is the LTS MSI from GitHub (see below).
    'Microsoft.VisualStudio.Community'
    'Microsoft.VisualStudioCode'
    'Microsoft.WindowsTerminal'
    'Microsoft.WingetCreate'
    'Microsoft.WSL'
    'Mozilla.Firefox'
    'mpv.net'
    # 'MSYS2.MSYS2'                   # not handled cleanly
    'Ninja-build.Ninja'
    'Ookla.Speedtest.CLI'
    'Ookla.Speedtest.Desktop'
    'PuTTY.PuTTY'
    'Rufus.Rufus'
    # Rust comes only from rustup; the toolchain is initialized per user below.
    'Rustlang.Rustup'
    'Tailscale.Tailscale'
    # Ventoy is not here: WinGet's portable install of it fails ("Hash not
    # found for hardlink target"), so it is the verified GitHub release (below).
    'VideoLAN.VLC'
    'WinDirStat.WinDirStat'
    'WinSCP.WinSCP'
    'WiresharkFoundation.Wireshark'
    'Xming.Xming'
    'ZedIndustries.Zed'
    # x64-only candidate, never enabled in the manifest:
    # 'Intel.IntelDriverAndSupportAssistant'
)
# full adds games/launchers and media servers, players and rippers.
$WingetFullPackages = @(
    # 'Blizzard.BattleNet'            # broken: interactive installer
    'ExtremeTuxRacer.ExtremeTuxRacer'
    'GOG.Galaxy'
    'Google.GoogleDrive'
    'GuinpinSoft.MakeMKV'
    'Plex.Plex'
    'Silicondust.HDHomeRun'
    'SuperTux.SuperTux'
    'SuperTuxKart.SuperTuxKart'
    'Unigine.HeavenBenchmark'
    'Valve.Steam'
)
# full also installs these Microsoft Store apps (WinGet's msstore source, by
# Store product ID). Apple Music and Apple TV replace iTunes on Windows.
$WingetFullStorePackages = @(
    '9PFHDD62MXS1'  # Apple Music
    '9NM4T8B9JQZ1'  # Apple TV
)
$WingetStorePackageNames = @{
    '9PFHDD62MXS1' = 'Apple Music'
    '9NM4T8B9JQZ1' = 'Apple TV'
}
$WingetStorePackages = @()
$WingetPresenceOnlyPackages = @(
    # The Antigravity app is a per-user installer that updates itself; WinGet
    # only installs it when missing.
    'Google.Antigravity'
    # Preserve the deliberately fixed Speedtest CLI once it is installed.
    'Ookla.Speedtest.CLI'
)
$WingetLegacyPackages = @(
    'Google.AntigravityIDE'
    'VSCodium.VSCodium'
    # OpenCode CLI and desktop are replaced by Goose and Crush.
    'SST.opencode'
    'SST.OpenCodeDesktop'
    # Standalone Rust installers conflict with the rustup-managed toolchain.
    'Rustlang.Rust.GNU'
    'Rustlang.Rust.MSVC'
    # Replaced by the verified GitHub release in %ProgramFiles%\Ventoy.
    'Ventoy.Ventoy'
)
$RustComponents = @('rustfmt', 'clippy', 'rust-analyzer')

# Extra WinGet arguments by package ID, for every install, upgrade and
# reinstall of it. None are needed at present.
$WingetPackageArgs = @{}

# PowerShell 7 is the LTS MSI from PowerShell/PowerShell's GitHub releases:
# WinGet's Microsoft.PowerShell follows the newest stable line, which is not
# always LTS (7.7 after 7.6 LTS). The current LTS tag comes from the repo's
# tools/metadata.json (LTSReleaseTag, which the official install-powershell.ps1
# -LTS also follows); the MSI is SHA-256 checked against the release's
# hashes.sha256 and GitHub's asset digest. USE_MU/ENABLE_MU opt it into
# Microsoft Update (ENABLE_MU turns Microsoft Update on machine-wide, for other
# Microsoft products too), which services an LTS install within its LTS line
# between runs - including the runs that skip its update because they execute
# from that pwsh. WinGet still matches the MSI to Microsoft.PowerShell, so a
# manual `winget upgrade --all` moves it to the non-LTS line; the next run
# switches it back.
$PowerShellRepo = 'PowerShell/PowerShell'
$PowerShellMetadataUrl = "https://raw.githubusercontent.com/$PowerShellRepo/master/tools/metadata.json"
$PowerShellMsiProperties = @('USE_MU=1', 'ENABLE_MU=1')
# Verbose msiexec log of the last PowerShell MSI operation, kept for diagnosis.
$PowerShellMsiLog = Join-Path ([IO.Path]::GetTempPath()) 'lan-ipxe-pwsh-msi.log'
# msiexec results: success, reboot required (ERROR_SUCCESS_REBOOT_REQUIRED),
# reboot initiated (ERROR_SUCCESS_REBOOT_INITIATED).
$MsiOkCodes = @(0, 3010, 1641)
$MsiRebootCodes = @(3010, 1641)
# ERROR_INSTALL_ALREADY_RUNNING: another installation holds the msiexec mutex.
$MsiBusyCode = 1618
$MsiBusyAttempts = 6
$MsiBusyRetrySeconds = 10

# AI CLIs that update themselves come from each vendor's official per-user
# installer: their WinGet portable/zip packages pin them to a WinGet-managed
# copy that never self-updates. Each replaces the WinGet package named by
# WingetId (when it has one), which is uninstalled only after the native
# command is verified. Architectures, when present, lists the native
# PROCESSOR_ARCHITECTURE values upstream builds for; others skip the tool.
# AddToUserPath puts the command's directory on the user PATH for installers
# that leave that to the user.
$NativeCliTools = @(
    @{
        Name = 'Claude Code'
        Installer = 'https://claude.ai/install.ps1'
        Root = 'USERPROFILE'
        RelativePath = '.local\bin\claude.exe'
        WingetId = 'Anthropic.ClaudeCode'
        # Its installer only warns when %USERPROFILE%\.local\bin is not on PATH.
        AddToUserPath = $true
        Environment = @{}
    }
    @{
        Name = 'Codex CLI'
        Installer = 'https://chatgpt.com/codex/install.ps1'
        Root = 'LOCALAPPDATA'
        RelativePath = 'Programs\OpenAI\Codex\bin\codex.exe'
        WingetId = 'OpenAI.Codex'
        Environment = @{ CODEX_NON_INTERACTIVE = 'true' }
    }
    @{
        # Its installer is a no-op once agy.exe exists; agy then updates itself.
        Name = 'Antigravity CLI'
        Installer = 'https://antigravity.google/cli/install.ps1'
        Root = 'LOCALAPPDATA'
        RelativePath = 'agy\bin\agy.exe'
        WingetId = 'Google.AntigravityCLI'
        Environment = @{}
    }
    @{
        # The URL goose's install docs give; `goose update` refreshes it in place.
        # Its default GOOSE_BIN_DIR is %USERPROFILE%\.local\bin. Upstream ships
        # x64 Windows builds only and the installer rejects ARM64.
        Name = 'goose CLI'
        Installer = 'https://raw.githubusercontent.com/aaif-goose/goose/main/download_cli.ps1'
        Root = 'USERPROFILE'
        RelativePath = '.local\bin\goose.exe'
        Architectures = @('AMD64')
        AddToUserPath = $true
        Environment = @{ CONFIGURE = 'false' }
    }
)

# Goose Desktop: Windows releases ship only the portable Goose-win32-x64.zip,
# which does not update itself, so apply replaces it whenever the latest
# stable release differs from the recorded one.
$GooseRepo = 'aaif-goose/goose'
$GooseDesktopAsset = 'Goose-win32-x64.zip'
$GooseDesktopArchitectures = @('AMD64')
$GooseDesktopMarkerName = '.lan-ipxe-release'

# Ventoy (core): the latest stable ventoy/Ventoy release's
# ventoy-X.Y.Z-windows.zip, SHA-256 checked against the release's sha256.txt
# and GitHub's asset digest, unpacked to %ProgramFiles%\Ventoy with an
# all-users Start menu shortcut to the native Ventoy2Disk build. Replaced
# whenever the latest stable release differs from the recorded one.
$VentoyRepo = 'ventoy/Ventoy'
$VentoyMarkerName = '.lan-ipxe-release'

# Git Bash rc files OpenCode's own install script appends its PATH line to.
$OpenCodeRcFiles = @('.bashrc', '.bash_profile', '.profile')

# GooGet: jm2/googet's GitHub release (the fork's 3.5.0 line carries googet
# install with Provides, google/googet PRs #227 and #228). The portable zip
# for this machine's architecture is downloaded and checked against the
# SHA-256 pinned here (the release's SHA256SUMS), then googet.exe and its
# licence notices are copied into the GooGet root. To move to another
# release, update the tag, version and both hashes together.
$GooGetReleaseRepo = 'jm2/googet'
$GooGetReleaseTag = 'v3.5.0-rc2'
$GooGetReleaseVersion = '3.5.0-rc2@0'
$GooGetReleaseZips = @{
    AMD64 = @{ Name = 'googet-3.5.0-rc2-windows-x64.zip'; Sha256 = 'b6b226550c95448d7dcf85e889f487c8ea5f7395c3bbe1ad1993635eac74c091' }
    ARM64 = @{ Name = 'googet-3.5.0-rc2-windows-arm64.zip'; Sha256 = '33073ca03254a5f4218de14b79ce3a1539ac7d90d7d58de56ac654fd55610c39' }
}
$GooGetMarkerName = '.lan-ipxe-build'
# crossdock on enthoo serves game-packages' GooGet repo over plain HTTP on
# the trusted LAN, which googet 2.11+ refuses unless googet.conf sets
# allowunsafeurl.
$GooGetRepoName = 'game-packages'
$GooGetRepoUrl = 'http://192.168.1.11:8080/goo/game-packages'
# Repo files this script wrote under earlier names, by name and URL. Apply
# removes one only while it still holds exactly what was written, so a repo
# someone set up by hand under the same name stays.
# Packages installed from the game-packages GooGet repo. Core: jm2 tools with
# no WinGet package (Tributary, Balun and Transom stay on their vendor WinGet sources).
# Full adds the game set the Linux full profiles install: the Pangea ports,
# with Cro-Mag Rally as jm2's LAN-multiplayer fork. Real package names only:
# googet 3.4.1 cannot install a dependency that only a Provides satisfies.
$GooGetPackages = @('crossdock', 'carryout')
$GooGetFullPackages = @('bugdom', 'bugdom2', 'cro-mag-rally-net', 'mightymike', 'nanosaur', 'nanosaur2', 'ottomatic')
# The repo is LAN-only; a short probe keeps an off-LAN run from waiting on it.
$GooGetProbeTimeoutSeconds = 5
$GooGetRetiredRepos = @(
    @{ Name = 'linux-packages'; Url = 'http://192.168.1.11:8080/goo/linux-packages' }
)
# The games profile (standalone): every game the game-packages GooGet repo
# publishes except these whole names (jm2 tools and helpers), one source per
# game (GOG, then Steam, then any other), keeping $GamesReservePercent of the
# Program Files drive free (-KeepFree overrides it, 0-99). GooGet's index carries no installed sizes, so a
# game's .goo download size times $GamesSizeFactor stands in (installed vs.
# download ran 1.0-2.1x across the repo's games in 2026-11).
$GamesExcludePattern = '^(balun|carryout|crossdock|switchworks|transom|tributary|gbe-hostname)$'
# Games whose build wins over the GOG-first order (whole names), because it is
# the one that plays over the LAN: broforce-steam has Goldberg and a fix for
# its join race; GOG's Broforce has no offline LAN play. wreckfest-steam gets
# its LAN player ID from Goldberg instead of the Windows user name (GOG's
# build), the same build the Linux PCs run, whose GOG copy clashes under umu.
# (GAMES_PREFER on Arch and Fedora also lists the Windows builds of Serious Sam
# 2 and Trine, which are the only builds here.) An installed copy from another
# source is kept, except for $GamesSwapPattern games, which replace it along
# with its installed DLC.
$GamesPreferPattern = '^(broforce-steam|wreckfest-steam)$'
$GamesSwapPattern = '^(broforce-steam|wreckfest-steam)$'
# GooGet packages the games and big-games profiles install besides the games
# (updated with them): gbe-hostname sets every user's Goldberg player name to
# the computer's host name, as gamelaunch does on Linux; without it Windows
# players are all "gse orca". It stays out of the game selection.
$GamesGooGetHelpers = @('gbe-hostname')
# The games profile takes the games under $GamesSplitBytes of estimated
# installed size (download x $GamesSizeFactor), big-games the ones at or over
# it, with their other sources, DLC and engines (Select-GamePackage).
$GamesSplitBytes = 50GB
# The games and big-games profiles also install the Steam client from WinGet
# (full installs it with its own package set), updated like full's packages.
$GamesWingetPackages = @('Valve.Steam')
$GamesReservePercent = 20
$GamesSizeFactor = 1.25

# The Desktop "Games" folder (full, games, big-games and games-repo profiles): copies of
# the Start menu shortcuts of installed games, like the macOS Dock's Games
# folder. Every shortcut under a Start menu folder named "Games (<repo>)" is
# a game (game-packages GooGet packages, and crossdock games installed by
# hand, use MENU "Games (linux-packages)"); the full profile's WinGet games
# are found by shortcut name (.lnk base name, Start menu Programs trees of all
# users then the current user; first match wins). The marker file records the
# copies this script made, so only those are ever replaced or removed.
$DesktopGamesFolderName = 'Games'
$DesktopGamesMarkerName = '.lan-ipxe-games'
$DesktopGamesMenuPattern = 'Games (*)'
$DesktopGamesExcludePatterns = @('*uninstall*', '*readme*', '*manual*', '*website*', '*help*')
$DesktopGamesWingetShortcuts = [ordered]@{
    'ExtremeTuxRacer.ExtremeTuxRacer' = @{ Include = @('Extreme Tux Racer*', 'ExtremeTuxRacer*'); Exclude = @() }
    'SuperTux.SuperTux'               = @{ Include = @('SuperTux', 'SuperTux *'); Exclude = @('SuperTuxKart*') }
    'SuperTuxKart.SuperTuxKart'       = @{ Include = @('SuperTuxKart*'); Exclude = @() }
    'Unigine.HeavenBenchmark'         = @{ Include = @('Heaven Benchmark*', 'Unigine Heaven*'); Exclude = @() }
    'GOG.Galaxy'                      = @{ Include = @('GOG GALAXY*', 'GOG Galaxy*'); Exclude = @() }
    'Valve.Steam'                     = @{ Include = @('Steam'); Exclude = @() }
    # Not installed by the script (its installer is interactive); picked up
    # when installed by hand.
    'Blizzard.BattleNet'              = @{ Include = @('Battle.net'); Exclude = @() }
}

# The only principals that may own or write anything under
# %ProgramData%\GooGet, as well-known SIDs (account names are localized):
# Administrators and SYSTEM. An owner keeps implicit WRITE_DAC, and googet
# runs elevated from the machine PATH. TrustedInstaller is deliberately
# absent: nothing there is a system file, and a hard link to one must fail.
$GooGetAclTrustedSids = @('S-1-5-32-544', 'S-1-5-18')

# jm2 apps whose WinGet manifests are pending review (core, beside
# jm2.Tributary): apply prefers WinGet as soon as an ID resolves and otherwise
# falls back to the verified GitHub-release Inno Setup installer. Once an ID is
# published for good, move it into $WingetPackages and drop its entry here.
# DisplayName is the Inno AppVerName, which the uninstall entry carries.
$ReleaseApps = @(
    [pscustomobject]@{ Name = 'Balun'; WingetId = 'jm2.Balun'; Repo = 'jm2/balun'; DisplayName = 'Balun'; AssetFormat = 'balun-windows-{0}-setup.exe' }
    [pscustomobject]@{ Name = 'Transom'; WingetId = 'jm2.Transom'; Repo = 'jm2/transom'; DisplayName = 'Transom'; AssetFormat = 'transom-windows-{0}-setup.exe' }
)
# Inno Setup silent switches (each app's build-aux/inno/*.iss documents the same set).
$ReleaseAppInstallerArgs = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-')

# winget exit codes (AppInstallerErrors.h). PowerShell parses these hex
# literals as the negative Int32 values $LASTEXITCODE actually carries.
$WingetOkCodes = @{
    0          = 'installed'
    0x8A15002B = 'already current (no applicable update)'      # UPDATE_NOT_APPLICABLE
    0x8A150061 = 'already installed'                           # PACKAGE_ALREADY_INSTALLED
    0x8A15010D = 'already installed'                           # INSTALL_ALREADY_INSTALLED
    0x8A150109 = 'installed - reboot required to finish'       # INSTALL_REBOOT_REQUIRED_TO_FINISH
    0x8A15010B = 'installed - the installer initiated a reboot' # INSTALL_REBOOT_INITIATED
}
# winget upgrade declines a package whose manifest leaves updates to its own
# updater (Android Studio). Accepted as current on the upgrade path only: on an
# install it would mean nothing was installed.
$WingetSelfUpdatingCode = 0x8A150114 # INSTALL_UPGRADE_NOT_SUPPORTED
# Accepted results that changed nothing (no applicable update, already installed).
$WingetNoChangeCodes = @(0x8A15002B, 0x8A150061, 0x8A15010D)
$WingetRebootCodes = @(0x8A150109, 0x8A15010A, 0x8A15010B)
# Not installed yet, but only a reboot stands in the way: re-run afterwards
$WingetDeferredCodes = @{
    0x8A15010A = 'a reboot is required before this can be installed'  # INSTALL_REBOOT_REQUIRED_FOR_INSTALL
    # MSIX installer result passed through by winget (Microsoft.WSL): another
    # signed-in user has the package, so it cannot be replaced right now.
    0x80073D25 = 'another signed-in user has this package; sign them out (or reboot) and re-run'  # ERROR_PACKAGES_IN_USE
}
$WingetRemoveOkCodes = @{
    0          = 'removed'
    0x8A150014 = 'already absent'                            # NO_APPLICATIONS_FOUND
    0x8A150109 = 'removed - reboot required to finish'      # INSTALL_REBOOT_REQUIRED_TO_FINISH
    0x8A15010B = 'removed - the uninstaller initiated a reboot' # INSTALL_REBOOT_INITIATED
}
$WingetExportOkCodes = @(0, 0x8A150035) # success, or NOT_ALL_PACKAGES_FOUND
# winget refuses to install, uninstall or upgrade a user-scope package from an elevated
# process. Such a package belongs to this account, so the operation is retried
# from a one-shot scheduled task that runs winget unelevated in this account's
# interactive session.
$WingetUserScopeElevatedCode = 0x8A15007D
$WingetUnelevatedTimeoutSeconds = 600
# The newer version uses a different installer technology (LLVM 23 moved from
# NSIS to MSI); winget asks for an uninstall followed by a fresh install.
$WingetInstallTechMismatchCode = 0x8A15008E # INSTALL_TECHNOLOGY_MISMATCH
# NSIS uninstallers relaunch themselves from %TEMP% and return at once, so the
# reinstall waits until winget no longer lists the package.
$WingetUninstallWaitSeconds = 600
$WingetUninstallPollSeconds = 5

#--- Helpers ----------------------------------------------------------------
function Write-Step { param([string]$Message) Write-Host "==> $Message" -ForegroundColor Green }
function Write-Note { param([string]$Message) Write-Host "    $Message" }

# winget is an App Installer execution alias. When the Store updates or
# re-registers App Installer mid-run, the alias briefly cannot be launched
# ("Access is denied" or not found). Only a launch failure is retried - winget
# never started, so nothing runs twice. Output and $LASTEXITCODE pass through.
$WingetLaunchAttempts = 6
$WingetLaunchRetrySeconds = 10
function Invoke-Winget {
    for ($attempt = 1; ; $attempt++) {
        try {
            & winget @args
            return
        }
        catch [System.Management.Automation.ApplicationFailedException], [System.Management.Automation.CommandNotFoundException] {
            if ($attempt -ge $WingetLaunchAttempts) { throw }
            Write-Warning "winget could not be launched ($($_.Exception.Message.Split([Environment]::NewLine)[0])); retrying in $WingetLaunchRetrySeconds s"
            Start-Sleep -Seconds $WingetLaunchRetrySeconds
        }
    }
}

function Get-WingetPackageArgument {
    param([Parameter(Mandatory = $true)][string]$Id)
    if ($WingetPackageArgs -and $WingetPackageArgs.ContainsKey($Id)) { return @($WingetPackageArgs[$Id]) }
    return @()
}

# Ids of every installed package winget can match to a source. One
# `winget export` is far cheaper than a `winget list` per package, and its
# JSON is exact where the list's table output is truncated.
function Get-WingetInventory {
    param([ValidateSet('winget', 'msstore')][string]$Source = 'winget')
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("winget-export-{0}.json" -f [Guid]::NewGuid().ToString('N'))
    try {
        # 0x8A150035 means some unrelated installed applications could not be
        # matched to this source; the matched winget inventory is still valid.
        Invoke-Winget export -o $tmp --source $Source --accept-source-agreements --disable-interactivity | Out-Null
        $code = $LASTEXITCODE
        if ($WingetExportOkCodes -notcontains $code) {
            throw ("winget export failed with 0x{0:X8} ({0})" -f $code)
        }
        if (-not (Test-Path -LiteralPath $tmp)) {
            throw "winget export produced no file (exit code $code)"
        }
        try {
            $snapshot = Get-Content -Raw -LiteralPath $tmp | ConvertFrom-Json
        }
        catch {
            throw "winget export produced invalid JSON: $($_.Exception.Message)"
        }
        if ($snapshot.PSObject.Properties.Name -notcontains 'Sources') {
            # An export from the msstore source omits Sources when none of
            # its apps is installed; the winget source always matches some.
            if ($Source -ne 'winget') { return }
            throw 'winget export JSON has no Sources property'
        }
        $sources = @($snapshot.Sources)
        $ids = New-Object System.Collections.Generic.List[string]
        foreach ($exportSource in $sources) {
            if ($exportSource.PSObject.Properties.Name -notcontains 'Packages') {
                throw 'winget export JSON contains a source without a Packages collection'
            }
            $packages = @($exportSource.Packages)
            if ($packages.Count -eq 0) {
                throw 'winget export JSON contains an empty Packages collection'
            }
            foreach ($package in $packages) {
                if ($package.PSObject.Properties.Name -notcontains 'PackageIdentifier' -or
                    [string]::IsNullOrWhiteSpace([string]$package.PackageIdentifier)) {
                    throw 'winget export JSON contains a package without a PackageIdentifier'
                }
                $ids.Add([string]$package.PackageIdentifier)
            }
        }
        return $ids
    }
    finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# The uninstall registry entry winget correlates with an installed package,
# from the "Local Identifier: ARP\<Machine|User>\<arch>\<key>" detail; $null
# when winget reports none (or prints it in another UI language).
function Get-WingetArpEntry {
    param([Parameter(Mandatory = $true)][string]$Id)
    $output = @(Invoke-Winget list --id $Id --exact --details --source winget --accept-source-agreements --disable-interactivity 2>&1)
    if ($LASTEXITCODE -ne 0) { return $null }
    $match = [regex]::Match((([string[]]$output) -join "`n"), '(?m)^\s*Local Identifier:\s*ARP\\(?<Scope>Machine|User)\\(?<Arch>[^\\]+)\\(?<Key>[^\r\n]+?)\s*$')
    if (-not $match.Success) { return $null }
    $uninstall = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $path = if ($match.Groups['Scope'].Value -eq 'User') { "HKCU:\$uninstall" }
    elseif ($match.Groups['Arch'].Value -eq 'X86' -and [Environment]::Is64BitOperatingSystem) { "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" }
    else { "HKLM:\$uninstall" }
    # Concatenated, not Join-Path: Join-Path needs the registry drive to exist.
    return Get-ItemProperty -LiteralPath "$path\$($match.Groups['Key'].Value)" -ErrorAction SilentlyContinue
}

# Runs winget with $Arguments ($Verb first) for $Id unelevated, as this account
# in its interactive session, and returns winget's exit code; $null when that
# is not possible (no interactive session for this account, or the task never
# reported back).
function Invoke-WingetUnelevated {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][ValidateSet('install', 'uninstall', 'upgrade')][string]$Verb,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $user = $identity.Name
    # An Interactive-logon task runs only while this account has a desktop
    # session, console or RDP; its explorer.exe shows that, by SID.
    $sessionSids = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'explorer.exe'" | ForEach-Object {
        try { (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid).Sid } catch { $null }
    })
    if ($sessionSids -notcontains $identity.User.Value) {
        Write-Warning "$Id`: installed for $user only, who has no interactive session here to $Verb it unelevated"
        return $null
    }
    $tag = [Guid]::NewGuid().ToString('N')
    $dir = Join-Path ([IO.Path]::GetTempPath()) "winget-unelevated-$tag"
    $taskName = "lan-ipxe-winget-$Verb-$tag"
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $log = Join-Path $dir 'winget.log'
        $codeFile = Join-Path $dir 'exitcode.txt'
        $runner = Join-Path $dir "$Verb.ps1"
        $quote = { param([string]$Text) "'" + $Text.Replace("'", "''") + "'" }
        # The exit code is written to a temporary name and renamed into place,
        # so the poll below never reads a half-written file. A winget that
        # could not be launched writes 'not-run' instead of a stale or empty
        # $LASTEXITCODE.
        @(
            "`$result = 'not-run'"
            "try {"
            "    & winget $(($Arguments | ForEach-Object { & $quote $_ }) -join ' ') *> $(& $quote $log)"
            "    if (`$null -ne `$LASTEXITCODE) { `$result = [string]`$LASTEXITCODE }"
            "}"
            "catch { `$_ | Out-File -LiteralPath $(& $quote $log) -Append }"
            "Set-Content -LiteralPath $(& $quote "$codeFile.tmp") -Value `$result -Encoding ASCII"
            "Move-Item -LiteralPath $(& $quote "$codeFile.tmp") -Destination $(& $quote $codeFile)"
        ) | Set-Content -LiteralPath $runner -Encoding UTF8
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $action = New-ScheduledTaskAction -Execute $powershell -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runner`""
        # By SID: account names (AzureAD\..., renamed accounts) may not resolve.
        $principal = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds $WingetUnelevatedTimeoutSeconds)
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings | Out-Null
        Write-Note "$Id`: user-scope package; retrying the $Verb unelevated"
        $started = Get-Date
        Start-ScheduledTask -TaskName $taskName
        $deadline = $started.AddSeconds($WingetUnelevatedTimeoutSeconds + 30)
        while (-not (Test-Path -LiteralPath $codeFile)) {
            $task = Get-ScheduledTask -TaskName $taskName
            $info = Get-ScheduledTaskInfo -TaskName $taskName
            $finished = $task.State -eq 'Ready' -and $info.LastRunTime -and $info.LastRunTime -ge $started.AddSeconds(-1)
            if ($finished -or (Get-Date) -ge $deadline) {
                # The exit-code line can trail the task's completion by a moment.
                Start-Sleep -Seconds 2
                if (Test-Path -LiteralPath $codeFile) { break }
                Write-Warning ("{0}: the unelevated {1} task ended without an exit code (task result 0x{2:X8})" -f $Id, $Verb, $info.LastTaskResult)
                return $null
            }
            Start-Sleep -Seconds 2
        }
        if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log | Out-Host }
        $text = ([string](Get-Content -Raw -LiteralPath $codeFile)).Trim()
        $code = 0
        if (-not [int]::TryParse($text, [ref]$code)) {
            Write-Warning "$Id`: winget did not run in the unelevated task ($text)"
            return $null
        }
        return $code
    }
    catch {
        Write-Warning "$Id`: unelevated $Verb failed: $($_.Exception.Message)"
        return $null
    }
    finally {
        # Ends a winget still running after a timeout before the task goes.
        Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-WingetUninstallUnelevated {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [ValidateSet('winget', 'msstore')][string]$Source = 'winget'
    )
    return Invoke-WingetUnelevated -Id $Id -Verb uninstall -Arguments @(
        'uninstall', '--id', $Id, '--exact', '--source', $Source, '--silent',
        '--accept-source-agreements', '--disable-interactivity')
}

# The same refusal applies to upgrading a user-scope package (portable ones
# such as Google.PlatformTools): the upgrade, with its usual arguments, is
# retried in this account's unelevated session.
function Invoke-WingetUpgradeUnelevated {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    return Invoke-WingetUnelevated -Id $Id -Verb upgrade -Arguments $Arguments
}

# And to installing one that this account already has in user scope outside
# winget's inventory (charmbracelet.crush, for example).
function Invoke-WingetInstallUnelevated {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    return Invoke-WingetUnelevated -Id $Id -Verb install -Arguments $Arguments
}

# `winget uninstall` for $Id, retried unelevated when winget refuses to remove
# a user-scope package from this elevated run. Returns winget's exit code.
function Invoke-WingetUninstall {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [ValidateSet('winget', 'msstore')][string]$Source = 'winget'
    )
    Invoke-Winget uninstall --id $Id --exact --source $Source --silent --accept-source-agreements --disable-interactivity | Out-Host
    $code = $LASTEXITCODE
    if ($code -eq $WingetUserScopeElevatedCode) {
        $retry = Invoke-WingetUninstallUnelevated -Id $Id -Source $Source
        if ($null -ne $retry) { $code = $retry }
    }
    return $code
}

# NSIS-built executables (installers and uninstallers) carry this signature in
# their first header.
function Test-NsisExecutable {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    if ((Get-Item -LiteralPath $Path).Length -gt 64MB) { return $false }
    return [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path)).Contains('NullsoftInst')
}

# Uninstalls a package ahead of a reinstall; returns $true when the uninstall
# was accepted. winget only knows an NSIS package registered without a quiet
# command as a plain "exe" and runs its uninstaller without /S, which then
# waits on a confirmation dialog, so NSIS uninstallers are run with /S here.
function Remove-WingetPackageForReinstall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [ValidateSet('winget', 'msstore')][string]$Source = 'winget'
    )
    if (-not $PSCmdlet.ShouldProcess($Id, 'uninstall ahead of a reinstall')) { return $false }
    $entry = if ($Source -eq 'winget') { Get-WingetArpEntry -Id $Id } else { $null }
    if ($entry -and $entry.PSObject.Properties.Name -contains 'UninstallString' -and $entry.UninstallString -and
        -not ($entry.PSObject.Properties.Name -contains 'QuietUninstallString' -and $entry.QuietUninstallString)) {
        $parsed = Split-UninstallCommand -Command ([string]$entry.UninstallString)
        if (Test-NsisExecutable -Path $parsed.FilePath) {
            Write-Note "$Id`: running its NSIS uninstaller silently"
            $code = Invoke-UninstallCommand -FilePath $parsed.FilePath -Arguments ("$($parsed.Arguments) /S".Trim())
            if ($code -ne 0) { Write-Warning "$Id`: NSIS uninstaller exited with $code" }
            return ($code -eq 0)
        }
    }
    $code = Invoke-WingetUninstall -Id $Id -Source $Source
    if ($WingetRebootCodes -contains $code) { $script:RebootNeeded = $true }
    if (-not $WingetRemoveOkCodes.ContainsKey($code)) {
        Write-Warning ("{0}: winget uninstall before reinstall exited with 0x{1:X8} ({1})" -f $Id, $code)
        return $false
    }
    return $true
}

# $true once winget no longer lists $Id as installed; $false on timeout.
function Wait-WingetPackageRemoved {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [ValidateSet('winget', 'msstore')][string]$Source = 'winget'
    )
    $deadline = (Get-Date).AddSeconds($WingetUninstallWaitSeconds)
    while ($true) {
        Invoke-Winget list --id $Id --exact --source $Source --accept-source-agreements --disable-interactivity | Out-Null
        if ($LASTEXITCODE -ne 0) { return $true }
        if ((Get-Date) -ge $deadline) { return $false }
        Start-Sleep -Seconds $WingetUninstallPollSeconds
    }
}

# Python publishes a separate WinGet package ID for each 3.x minor release, so
# upgrading one exact ID can never migrate to the next minor. Resolve the
# highest numeric Python.Python.3.N ID exposed by the native WinGet source.
function Resolve-LatestPythonWingetPackageId {
    $prefix = 'Python.Python.3.'
    $output = @(
        Invoke-Winget search --id $prefix --source winget --count 1000 `
            --accept-source-agreements --disable-interactivity 2>&1
    )
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw ("winget could not resolve the latest Python 3 package ID (0x{0:X8} / {0})" -f $code)
    }

    $text = ([string[]]$output) -join [Environment]::NewLine
    $idMatches = [regex]::Matches(
        $text,
        '(?<![A-Za-z0-9.])Python\.Python\.3\.(?<Minor>[0-9]+)(?=[\t ]|$)'
    )
    $ids = @($idMatches | ForEach-Object { $_.Value } | Sort-Object -Unique)
    if ($ids.Count -eq 0) {
        throw 'winget returned no stable Python.Python.3.N package IDs'
    }

    $ranked = @($ids | ForEach-Object {
        $minor = 0
        if (-not [int]::TryParse($_.Substring($prefix.Length), [ref]$minor)) {
            throw "winget returned an unsupported Python package ID: $_"
        }
        [pscustomobject]@{ Id = $_; Minor = $minor }
    })
    $highestMinor = ($ranked | Measure-Object -Property Minor -Maximum).Maximum
    $latest = @($ranked | Where-Object { $_.Minor -eq $highestMinor })
    if ($latest.Count -ne 1) {
        throw "winget returned ambiguous Python 3 package IDs for minor $highestMinor"
    }
    return [string]$latest[0].Id
}

# Reconcile the package set from a single inventory snapshot. Installed desired
# packages are checked for updates unless explicitly declared presence-only.
# Superseded packages are removed before their supported replacements are
# installed/upgraded.
function Invoke-WingetPackageSet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]]$InstalledIds,

        [Parameter(Mandatory = $true)]
        [string[]]$DesiredIds,

        # The WinGet source every ID belongs to (the inventory must match).
        [ValidateSet('winget', 'msstore')]
        [string]$Source = 'winget',

        [string[]]$PresenceOnlyIds = @(),

        [string[]]$LegacyIds = @(),

        # Installed packages whose update would close the process running this
        # script. Never upgraded here; none at present (PowerShell 7, the case
        # this was for, is now the GitHub LTS MSI, which checks its host itself).
        [string[]]$HostIds = @(),

        # Install missing packages only; leave installed ones at their version.
        [switch]$NoUpgrade
    )

    foreach ($id in $PresenceOnlyIds) {
        if ($DesiredIds -notcontains $id) {
            throw "Presence-only WinGet package is not in the desired set: $id"
        }
    }

    $present = @()
    $missing = @()
    $upgrade = @()
    $hostSkipped = @()
    foreach ($id in $DesiredIds) {
        if ($InstalledIds -contains $id) {
            if ($NoUpgrade -or $PresenceOnlyIds -contains $id) {
                $present += $id
            }
            elseif ($HostIds -contains $id) {
                $present += $id
                $hostSkipped += $id
            }
            else {
                $upgrade += $id
            }
        }
        else {
            $missing += $id
        }
    }

    Write-Note "$($present.Count) presence-only, $($missing.Count) missing, $($upgrade.Count) checking for updates"
    foreach ($id in $hostSkipped) {
        Write-Note "$id`: update skipped - it hosts this run; run the script from Windows PowerShell (powershell.exe) to update it"
    }

    $removedLegacy = @()
    $installedNow = @()
    $updatedOrCurrent = @()
    $deferred = @()
    $failed = @()

    foreach ($id in $LegacyIds) {
        if ($InstalledIds -notcontains $id) { continue }

        Write-Note "removing legacy $id"
        $code = Invoke-WingetUninstall -Id $id -Source $Source
        if ($WingetRebootCodes -contains $code) { $script:RebootNeeded = $true }
        if ($WingetRemoveOkCodes.ContainsKey($code)) {
            $removedLegacy += $id
            Write-Note "$id`: $($WingetRemoveOkCodes[$code])"
        }
        elseif ($WingetDeferredCodes.ContainsKey($code)) {
            $deferred += "uninstall $id"
            Write-Warning "$id`: $($WingetDeferredCodes[$code])"
        }
        else {
            $failed += "uninstall $id"
            Write-Warning ("{0}: winget uninstall exited with 0x{1:X8} ({1})" -f $id, $code)
        }
    }

    foreach ($id in $missing) {
        Write-Note "installing $id"
        $extra = @(Get-WingetPackageArgument -Id $id)
        $installArgs = @('install', '--id', $id, '--exact', '--source', $Source, '--no-upgrade', '--silent',
            '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') + $extra
        Invoke-Winget @installArgs | Out-Host
        $code = $LASTEXITCODE
        if ($code -eq $WingetUserScopeElevatedCode) {
            $retry = Invoke-WingetInstallUnelevated -Id $id -Arguments $installArgs
            if ($null -ne $retry) { $code = $retry }
        }
        if ($WingetRebootCodes -contains $code) { $script:RebootNeeded = $true }
        if ($WingetOkCodes.ContainsKey($code)) {
            $installedNow += $id
            Write-Note "$id`: $($WingetOkCodes[$code])"
        }
        elseif ($WingetDeferredCodes.ContainsKey($code)) {
            $deferred += "install $id"
            Write-Warning "$id`: $($WingetDeferredCodes[$code])"
        }
        else {
            $failed += "install $id"
            Write-Warning ("{0}: winget install exited with 0x{1:X8} ({1})" -f $id, $code)
        }
    }

    foreach ($id in $upgrade) {
        Write-Note "updating $id"
        # include-unknown prevents packages whose installed version is not
        # registered from silently freezing forever. Such a vendor installer
        # may be invoked again on a later setup run; Speedtest is exempt above.
        $extra = @(Get-WingetPackageArgument -Id $id)
        $reinstalled = $false
        $upgradeArgs = @('upgrade', '--id', $id, '--exact', '--source', $Source, '--include-unknown', '--silent',
            '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') + $extra
        Invoke-Winget @upgradeArgs | Out-Host
        $code = $LASTEXITCODE
        if ($code -eq $WingetUserScopeElevatedCode) {
            $retry = Invoke-WingetUpgradeUnelevated -Id $id -Arguments $upgradeArgs
            if ($null -ne $retry) { $code = $retry }
        }
        if ($code -eq $WingetInstallTechMismatchCode) {
            Write-Note "$id`: the update uses a different installer technology; reinstalling"
            if (-not (Remove-WingetPackageForReinstall -Id $id -Source $Source)) {
                $failed += "upgrade $id"
                continue
            }
            if (-not (Wait-WingetPackageRemoved -Id $id -Source $Source)) {
                $failed += "upgrade $id"
                Write-Warning "$id`: still installed $WingetUninstallWaitSeconds s after its uninstaller returned; re-run to reinstall"
                continue
            }
            # A failed install leaves the package missing; the next run installs it.
            Invoke-Winget install --id $id --exact --source $Source --silent --accept-package-agreements --accept-source-agreements --disable-interactivity @extra | Out-Host
            $code = $LASTEXITCODE
            $reinstalled = $true
        }
        if ($WingetRebootCodes -contains $code) { $script:RebootNeeded = $true }
        if ($code -eq $WingetSelfUpdatingCode -and -not $reinstalled) {
            $updatedOrCurrent += $id
            Write-Note "$id`: current - updated by its own updater, not WinGet"
        }
        elseif ($WingetOkCodes.ContainsKey($code)) {
            $updatedOrCurrent += $id
            Write-Note "$id`: $($WingetOkCodes[$code])"
        }
        elseif ($WingetDeferredCodes.ContainsKey($code)) {
            $deferred += "upgrade $id"
            Write-Warning "$id`: $($WingetDeferredCodes[$code])"
        }
        else {
            $failed += "upgrade $id"
            Write-Warning ("{0}: winget upgrade exited with 0x{1:X8} ({1})" -f $id, $code)
        }
    }

    return [pscustomobject]@{
        Present = @($present)
        HostSkipped = @($hostSkipped)
        Installed = @($installedNow)
        UpdatedOrCurrent = @($updatedOrCurrent)
        RemovedLegacy = @($removedLegacy)
        Deferred = @($deferred)
        Failed = @($failed)
    }
}

# The machine's architecture, even from a 32-bit or emulated host process.
function Get-NativeProcessorArchitecture {
    if ($env:PROCESSOR_ARCHITEW6432) { return $env:PROCESSOR_ARCHITEW6432 }
    return $env:PROCESSOR_ARCHITECTURE
}

function Test-NativeCliSupported {
    param([Parameter(Mandatory = $true)][hashtable]$Tool)
    if (-not $Tool.ContainsKey('Architectures')) { return $true }
    return @($Tool.Architectures) -contains (Get-NativeProcessorArchitecture)
}

# Appends a directory to the user PATH unless an entry already names it. The
# registry value is edited directly so %VAR% entries stay unexpanded (the
# .NET user-scope setter rewrites PATH as a plain string). Returns $true when
# PATH changed; new sessions see it, this one is updated in place.
function Add-UserPathEntry {
    param([Parameter(Mandatory = $true)][string]$Directory)
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $entries = @($raw -split ';' | Where-Object { $_ })
        foreach ($entry in $entries) {
            if ([Environment]::ExpandEnvironmentVariables($entry).TrimEnd('\') -ieq $Directory.TrimEnd('\')) {
                return $false
            }
        }
        $key.SetValue('Path', ((@($entries) + $Directory) -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
    }
    finally {
        $key.Close()
    }
    $env:Path = "$env:Path;$Directory"
    return $true
}

function Get-NativeCliPath {
    param([Parameter(Mandatory = $true)][hashtable]$Tool)
    $base = [Environment]::GetEnvironmentVariable($Tool.Root)
    if ([string]::IsNullOrWhiteSpace($base)) { return $null }
    return Join-Path $base $Tool.RelativePath
}

# Runs one vendor installer in a child PowerShell, so its own exit and
# strict-mode settings cannot end this script.
function Invoke-NativeCliInstaller {
    param([Parameter(Mandatory = $true)][hashtable]$Tool)
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("native-cli-{0}" -f [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    $saved = @{}
    try {
        $installer = Join-Path $dir 'install.ps1'
        Invoke-WebRequest -Uri $Tool.Installer -OutFile $installer -UseBasicParsing
        $tokens = $null
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($installer, [ref]$tokens, [ref]$parseErrors) | Out-Null
        if ($parseErrors.Count) {
            throw "the downloaded $($Tool.Name) installer is not valid PowerShell"
        }
        foreach ($name in $Tool.Environment.Keys) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name)
            [Environment]::SetEnvironmentVariable($name, $Tool.Environment[$name])
        }
        $hostPath = (Get-Process -Id $PID).Path
        # Installers call tar.exe; launched from Git Bash, /usr/bin's GNU tar
        # would shadow Windows' bsdtar and read "C:\..." as a remote host.
        $savedPath = $env:Path
        $env:Path = (Join-Path $env:SystemRoot 'System32') + ";$env:Path"
        # Some installers (goose) download their archive into the working
        # directory; keep that inside the scratch directory.
        Push-Location -LiteralPath $dir
        # Vendor installers print UTF-8 (the Claude Code installer's ellipses and
        # check marks); read through the pipe with the console's legacy code page
        # they turn into mojibake, so decode UTF-8 for the installer's run.
        $savedEncoding = $null
        try { $savedEncoding = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { $savedEncoding = $null }
        try {
            & $hostPath -NoProfile -ExecutionPolicy Bypass -File $installer | Out-Host
            $code = $LASTEXITCODE
        }
        finally {
            Pop-Location
            $env:Path = $savedPath
            if ($null -ne $savedEncoding) { try { [Console]::OutputEncoding = $savedEncoding } catch { $null = $_ } }
        }
        if ($code -ne 0) {
            throw "the official $($Tool.Name) installer exited with $code"
        }
    }
    finally {
        foreach ($name in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name])
        }
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-NativeCliCommand {
    param([Parameter(Mandatory = $true)][string]$Path)
    & $Path --version | Out-Null
    return $LASTEXITCODE -eq 0
}

# Installs or refreshes each native CLI, then uninstalls the WinGet package it
# replaces. A failed install leaves that WinGet copy in place.
function Invoke-NativeCliSet {
    param(
        [string[]]$InstalledIds = @(),
        [switch]$NoUpgrade
    )
    $current = @()
    $installedNow = @()
    $skipped = @()
    $retired = @()
    $failed = @()
    foreach ($tool in $NativeCliTools) {
        if (-not (Test-NativeCliSupported -Tool $tool)) {
            Write-Note "$($tool.Name): skipped (upstream publishes no $(Get-NativeProcessorArchitecture) Windows build)"
            $skipped += $tool.Name
            continue
        }
        $path = Get-NativeCliPath -Tool $tool
        try {
            if (-not $path) { throw "%$($tool.Root)% is not set" }
            $existing = Test-Path -LiteralPath $path
            if ($existing -and $NoUpgrade) {
                Write-Note "$($tool.Name): present (-NoUpgrade)"
            }
            else {
                Write-Note "$($tool.Name): official installer $($tool.Installer)"
                Invoke-NativeCliInstaller -Tool $tool
                if (-not (Test-Path -LiteralPath $path)) {
                    throw "the official installer did not create $path"
                }
            }
            if (-not (Test-NativeCliCommand -Path $path)) { throw "$path --version failed" }
            if ($tool.AddToUserPath -and (Add-UserPathEntry -Directory (Split-Path -Parent $path))) {
                Write-Note "$($tool.Name): added $(Split-Path -Parent $path) to the user PATH"
            }
            if ($existing) { $current += $tool.Name } else { $installedNow += $tool.Name }
        }
        catch {
            Write-Warning "$($tool.Name): $($_.Exception.Message)"
            $failed += "install $($tool.Name)"
            continue
        }
        if (-not $tool.WingetId -or $InstalledIds -notcontains $tool.WingetId) { continue }
        Write-Note "removing $($tool.WingetId) (replaced by the self-updating native install)"
        $code = Invoke-WingetUninstall -Id $tool.WingetId -Source winget
        if ($WingetRebootCodes -contains $code) { $script:RebootNeeded = $true }
        if ($WingetRemoveOkCodes.ContainsKey($code)) {
            $retired += $tool.WingetId
            Write-Note "$($tool.WingetId): $($WingetRemoveOkCodes[$code])"
        }
        else {
            $failed += "uninstall $($tool.WingetId)"
            Write-Warning ("{0}: winget uninstall exited with 0x{1:X8} ({1})" -f $tool.WingetId, $code)
        }
    }
    return [pscustomobject]@{
        Current = @($current)
        Installed = @($installedNow)
        Skipped = @($skipped)
        RetiredWinget = @($retired)
        Failed = @($failed)
    }
}

#--- PowerShell 7: the LTS MSI from GitHub, not the Microsoft Store package --
# The Store package runs through an app-execution alias that Codex's Windows
# sandbox (a restricted token) cannot launch, so sandboxed agents can't run any
# command. Install the verified LTS MSI, check it runs, then remove the Store copy.
function Get-PowerShellMsiPath {
    # The 64-bit Program Files even from a 32-bit (WOW64) host.
    $programFiles = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
    Join-Path $programFiles 'PowerShell\7\pwsh.exe'
}

function Get-StorePowerShell {
    @(Get-AppxPackage -Name Microsoft.PowerShell -AllUsers -ErrorAction SilentlyContinue)
}

# False (rather than a terminating error) when the exe cannot even launch.
function Test-PowerShellMsiRun {
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        & $Path -NoProfile -Command 'exit 0'
        return $LASTEXITCODE -eq 0
    }
    catch {
        return $false
    }
}

# The MSI install in Program Files\PowerShell\7 as the MSI registers it under
# PowerShellCore\InstalledVersions (SemanticVersion, ProductCode), read from the
# 64-bit registry view even from a 32-bit host; $null when there is none
# (preview installs live in 7-preview and are ignored).
function Get-PowerShellMsiInstall {
    $dir = (Split-Path -Parent (Get-PowerShellMsiPath)).TrimEnd('\')
    $view = if ([Environment]::Is64BitOperatingSystem) { [Microsoft.Win32.RegistryView]::Registry64 } else { [Microsoft.Win32.RegistryView]::Default }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $view)
    try {
        $root = $base.OpenSubKey('SOFTWARE\Microsoft\PowerShellCore\InstalledVersions')
        if (-not $root) { return $null }
        try {
            foreach ($name in $root.GetSubKeyNames()) {
                $key = $root.OpenSubKey($name)
                if (-not $key) { continue }
                try {
                    $version = [string]$key.GetValue('SemanticVersion')
                    $location = [string]$key.GetValue('InstallLocation')
                    if (-not $version -or $location.TrimEnd('\') -ne $dir) { continue }
                    return [pscustomobject]@{ Version = $version; ProductCode = [string]$key.GetValue('ProductCode') }
                }
                finally { $key.Close() }
            }
        }
        finally { $root.Close() }
    }
    finally { $base.Close() }
    return $null
}

# True when this run executes from the Program Files PowerShell 7, whose MSI
# install shuts down every pwsh (ending the run and rolling back).
function Test-PowerShellMsiHost {
    if ($PSVersionTable.PSEdition -ne 'Core') { return $false }
    return (Get-Process -Id $PID).Path -like (Join-Path (Split-Path -Parent (Get-PowerShellMsiPath)) '*')
}

# The newest tag metadata.json lists as LTS, without its leading v.
function Get-PowerShellLtsVersion {
    $metadata = Invoke-RestMethod -Uri $PowerShellMetadataUrl -Headers @{ 'User-Agent' = 'lan-ipxe-setup' }
    $versions = @(@($metadata.LTSReleaseTag) | ForEach-Object { [string]$_ } |
        Where-Object { $_ -match '^v\d+\.\d+\.\d+$' } | ForEach-Object { $_.Substring(1) })
    if ($versions.Count -eq 0) {
        throw "$PowerShellMetadataUrl lists no stable LTSReleaseTag"
    }
    return [string]($versions | Sort-Object { [version]$_ } -Descending | Select-Object -First 1)
}

# The LTS release's MSI for this architecture and its verified SHA-256.
function Get-PowerShellLtsRelease {
    $version = Get-PowerShellLtsVersion
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$PowerShellRepo/releases/tags/v$version" -Headers @{ 'User-Agent' = 'lan-ipxe-setup' }
    if ($release.prerelease -or $release.draft) {
        throw "$PowerShellRepo release v$version is not a stable release"
    }
    $native = Get-NativeProcessorArchitecture
    $arch = switch ($native) {
        'AMD64' { 'x64' }
        'ARM64' { 'arm64' }
        default { throw "PowerShell publishes no Windows MSI for architecture '$native'" }
    }
    $asset = Get-VerifiedReleaseAsset -Release $release -AssetName "PowerShell-$version-win-$arch.msi" -SumsName 'hashes.sha256'
    return [pscustomobject]@{
        Version = $version
        Name = $asset.Name
        Url = $asset.Url
        Sha256 = $asset.Sha256
    }
}

# Runs msiexec quietly with a verbose log; throws unless it succeeded (a
# reboot request counts). 1618 (another installation is in progress - e.g.
# a Windows Update scan right after the WinGet phase) is retried.
function Invoke-Msiexec {
    param([Parameter(Mandatory = $true)][string[]]$Arguments, [int[]]$ExtraOkCodes = @())
    $all = @($Arguments) + @('/l*v', "`"$PowerShellMsiLog`"")
    for ($attempt = 1; ; $attempt++) {
        $code = (Start-Process -FilePath 'msiexec.exe' -ArgumentList $all -Wait -PassThru).ExitCode
        if ($code -ne $MsiBusyCode -or $attempt -ge $MsiBusyAttempts) { break }
        Write-Note "msiexec: another installation is in progress; retrying in $MsiBusyRetrySeconds s"
        Start-Sleep -Seconds $MsiBusyRetrySeconds
    }
    if ($MsiRebootCodes -contains $code) { $script:RebootNeeded = $true }
    if ($MsiOkCodes -notcontains $code -and $ExtraOkCodes -notcontains $code) {
        throw "msiexec $($Arguments[0]) exited with $code (log: $PowerShellMsiLog)"
    }
}

# Downloads the release MSI into a fresh temp directory and verifies it;
# returns the directory and the MSI path. The caller removes the directory.
function Save-PowerShellMsi {
    param([Parameter(Mandatory = $true)]$Release)
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("pwsh-msi-{0}" -f [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $package = Join-Path $dir $Release.Name
        Invoke-WebRequest -Uri $Release.Url -OutFile $package -UseBasicParsing
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $package).Hash.ToLowerInvariant()
        if ($actual -ne $Release.Sha256) {
            throw "PowerShell MSI checksum mismatch: expected $($Release.Sha256), got $actual"
        }
    }
    catch {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    return [pscustomobject]@{ Directory = $dir; Path = $package }
}

function Install-PowerShellMsi {
    param([Parameter(Mandatory = $true)][string]$Path)
    Invoke-Msiexec -Arguments (@('/i', "`"$Path`"", '/quiet', '/norestart') + $PowerShellMsiProperties)
}

# Installs the PowerShell 7 LTS MSI when missing and keeps an installed one on
# the current LTS release: an older release is upgraded in place, a newer
# patch of the same LTS line (Microsoft Update can be ahead of metadata.json)
# is kept, and a newer line (7.7 from WinGet) or a registered install whose
# files are gone is uninstalled first - the MSI refuses downgrades. The MSI is
# downloaded and verified before anything is uninstalled. Then any Store copy
# is removed. Returns 'current', 'installed', 'updated', 'store-removed',
# 'store-kept', 'host-skipped' or 'failed'.
function Invoke-PowerShellMsiSwitch {
    param([switch]$NoUpgrade)
    $msi = Get-PowerShellMsiPath
    $status = 'current'
    try {
        $existing = Get-PowerShellMsiInstall
        $present = Test-Path -LiteralPath $msi
        $installedVersion = $null
        if ($existing) {
            $parsed = $null
            if ([version]::TryParse(($existing.Version -replace '-.*$', ''), [ref]$parsed)) { $installedVersion = $parsed }
        }
        $from = if ($existing) { $existing.Version } elseif ($present) { 'an unregistered copy' } else { $null }
        if ($present -and $NoUpgrade) {
            Write-Note "PowerShell 7 $(if ($existing) { $existing.Version } else { '(unregistered)' }): present; LTS line not checked (-NoUpgrade)"
        }
        else {
            $release = Get-PowerShellLtsRelease
            $target = [version]$release.Version
            $sameLine = $null -ne $installedVersion -and $installedVersion.Major -eq $target.Major -and $installedVersion.Minor -eq $target.Minor
            $newerLine = $null -ne $installedVersion -and ($installedVersion.Major -gt $target.Major -or
                ($installedVersion.Major -eq $target.Major -and $installedVersion.Minor -gt $target.Minor))
            if ($present -and $sameLine -and $installedVersion -ge $target) {
                Write-Note "PowerShell 7 $($existing.Version): current (LTS $($release.Version))"
            }
            elseif ($present -and (Test-PowerShellMsiHost)) {
                Write-Note "PowerShell 7: $from -> LTS $($release.Version) skipped - it hosts this run; run the script from Windows PowerShell (powershell.exe) to switch it"
                $status = 'host-skipped'
            }
            else {
                $removeFirst = $null -ne $existing -and ($newerLine -or -not $present)
                if ($removeFirst -and -not $existing.ProductCode) {
                    throw "PowerShell 7 $from must be uninstalled first, but it has no recorded ProductCode"
                }
                $saved = Save-PowerShellMsi -Release $release
                try {
                    $removed = $false
                    if ($removeFirst) {
                        $why = if ($present) { 'newer than LTS; the MSI refuses downgrades' } else { 'registered, but its files are gone' }
                        Write-Note "PowerShell 7: uninstalling $from ($why)"
                        # 1605: the product is already gone.
                        Invoke-Msiexec -Arguments @('/x', $existing.ProductCode, '/quiet', '/norestart') -ExtraOkCodes @(1605)
                        $removed = $true
                    }
                    $action = if ($present -and -not $removed) { "updating $from to" } else { 'installing' }
                    Write-Note "PowerShell 7: $action the verified LTS MSI $($release.Version) ($($release.Name))"
                    try {
                        Install-PowerShellMsi -Path $saved.Path
                    }
                    catch {
                        if ($removed) {
                            throw "PowerShell 7 $from was uninstalled, but LTS $($release.Version) failed to install ($($_.Exception.Message)); PowerShell 7 is not installed - re-run from powershell.exe"
                        }
                        throw
                    }
                }
                finally {
                    Remove-Item -LiteralPath $saved.Directory -Recurse -Force -ErrorAction SilentlyContinue
                }
                $status = if ($present) { 'updated' } else { 'installed' }
            }
        }
    }
    catch {
        Write-Warning "PowerShell 7 LTS MSI: $($_.Exception.Message); leaving any Store copy in place"
        return 'failed'
    }
    if (-not (Test-Path -LiteralPath $msi)) {
        Write-Warning "PowerShell 7 MSI: $msi is missing after install; leaving any Store copy in place"
        return 'failed'
    }
    if (-not (Test-PowerShellMsiRun -Path $msi)) {
        Write-Warning "PowerShell 7 MSI: $msi does not run; leaving any Store copy in place"
        return 'failed'
    }
    $store = @(Get-StorePowerShell)
    if ($store.Count -and (Get-Process -Id $PID).Path -like '*\WindowsApps\*') {
        Write-Warning 'PowerShell 7 Store package: this script runs from it, so it stays; re-run from the MSI pwsh or powershell.exe to remove it'
        return 'store-kept'
    }
    if ($store.Count) {
        Write-Note "PowerShell 7: removing the Store package $($store[0].Version) (replaced by the MSI)"
        try {
            $store | Remove-AppxPackage -AllUsers -ErrorAction Stop
            if ($status -eq 'current') { $status = 'store-removed' }
        }
        catch {
            Write-Warning "PowerShell 7 Store package: $($_.Exception.Message)"
            return 'failed'
        }
    }
    return $status
}

# Rust comes only from rustup. A fresh WinGet install is not on this session's
# PATH yet, so look in the per-user cargo directory first.
function Get-RustupPath {
    if ($env:USERPROFILE) {
        $candidate = Join-Path (Join-Path (Join-Path $env:USERPROFILE '.cargo') 'bin') 'rustup.exe'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    $command = Get-Command rustup -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    return $null
}

# Read-only: the stable toolchain's installed components (by base name), or
# $null when rustup has no usable stable toolchain.
function Get-RustupStableComponent {
    param([Parameter(Mandatory = $true)][string]$Rustup)
    $output = @(& $Rustup component list --installed --toolchain stable 2>$null)
    if ($LASTEXITCODE -ne 0) { return $null }
    $names = foreach ($line in $output) {
        $text = ([string]$line).Trim()
        foreach ($name in $RustComponents) {
            if ($text -eq $name -or $text.StartsWith("$name-")) { $name }
        }
    }
    return @($names | Select-Object -Unique)
}

function Test-RustupDefaultToolchain {
    param([Parameter(Mandatory = $true)][string]$Rustup)
    $output = @(& $Rustup default 2>$null)
    return ($LASTEXITCODE -eq 0 -and (([string[]]$output) -join ' ') -notmatch 'no default')
}

# Stable default (only when none is configured, so a chosen default survives)
# plus the editor components. Returns 'current', 'changed', 'deferred' or
# 'failed'.
function Initialize-RustupToolchain {
    param([switch]$NoUpgrade)
    $rustup = Get-RustupPath
    if (-not $rustup) {
        Write-Note 'rustup is not on PATH yet (fresh install); open a new session and re-run to initialize the stable toolchain'
        return 'deferred'
    }
    $changed = $false
    if (-not (Test-RustupDefaultToolchain -Rustup $rustup)) {
        & $rustup default stable | Out-Host
        if ($LASTEXITCODE -ne 0) { Write-Warning 'rustup default stable failed'; return 'failed' }
        $changed = $true
    }
    elseif (-not $NoUpgrade) {
        & $rustup update stable --no-self-update | Out-Host
        if ($LASTEXITCODE -ne 0) { Write-Warning 'rustup update stable failed'; return 'failed' }
    }
    $installed = Get-RustupStableComponent -Rustup $rustup
    $missing = @($RustComponents | Where-Object { $installed -notcontains $_ })
    if ($missing.Count) {
        & $rustup component add --toolchain stable @missing | Out-Host
        if ($LASTEXITCODE -ne 0) { Write-Warning "rustup component add failed: $($missing -join ', ')"; return 'failed' }
        $changed = $true
    }
    if ($changed) { return 'changed' }
    return 'current'
}

#--- jm2 release apps (WinGet first, verified GitHub release fallback) -------
# Each Inno installer registers a fixed AppId under Uninstall\{...}_is1 with
# the app's DisplayName; per-user installs land under HKCU.
function Get-ReleaseAppInstall {
    param([Parameter(Mandatory = $true)]$App)
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($root in $roots) {
        $entry = Get-ItemProperty -Path $root -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties.Name -contains 'DisplayName' -and $_.DisplayName -eq $App.DisplayName } |
            Select-Object -First 1
        if ($entry) {
            return [pscustomobject]@{ Version = [string]$entry.DisplayVersion; Key = [string]$entry.PSChildName }
        }
    }
    return $null
}

function Test-WingetPackageAvailable {
    param([Parameter(Mandatory = $true)][string]$Id)
    Invoke-Winget show --id $Id --exact --source winget --accept-source-agreements --disable-interactivity | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Get-WindowsArchitectureName {
    $native = Get-NativeProcessorArchitecture
    switch ($native) {
        'AMD64' { return 'x86_64' }
        'ARM64' { return 'aarch64' }
        default { throw "no Windows installer is published for architecture '$native'" }
    }
}

# One GitHub release asset and the single SHA-256 that the release's checksum
# file and (when present) GitHub's asset digest agree on.
function Get-VerifiedReleaseAsset {
    param(
        [Parameter(Mandatory = $true)]$Release,
        [Parameter(Mandatory = $true)][string]$AssetName,
        [Parameter(Mandatory = $true)][string]$SumsName
    )
    $asset = @($Release.assets | Where-Object { $_.name -eq $AssetName })
    $sums = @($Release.assets | Where-Object { $_.name -eq $SumsName })
    if ($asset.Count -ne 1 -or $sums.Count -ne 1) {
        throw "release $($Release.tag_name) lacks exactly one $AssetName and $SumsName"
    }
    # Saved to a file: release downloads are application/octet-stream, which
    # Invoke-RestMethod does not reliably decode to text on 5.1, and Get-Content
    # honors a byte-order mark (PowerShell's hashes.sha256 is UTF-16).
    $sumsFile = Join-Path ([IO.Path]::GetTempPath()) ("release-sums-{0}.txt" -f [Guid]::NewGuid().ToString('N'))
    try {
        Invoke-WebRequest -Uri $sums[0].browser_download_url -OutFile $sumsFile -UseBasicParsing
        $sumsText = Get-Content -Raw -LiteralPath $sumsFile
    }
    finally {
        Remove-Item -LiteralPath $sumsFile -Force -ErrorAction SilentlyContinue
    }
    $lines = @($sumsText -split "`r?`n" | Where-Object { $_ -match ('^(?<Hash>[0-9a-fA-F]{64})\s+\*?' + [regex]::Escape($AssetName) + '\s*$') })
    if ($lines.Count -ne 1) {
        throw "$SumsName has no single entry for $AssetName"
    }
    $expected = ([regex]::Match($lines[0], '^[0-9a-fA-F]{64}')).Value.ToLowerInvariant()
    $digest = [string]$asset[0].digest
    if ($digest) {
        if (-not $digest.StartsWith('sha256:') -or $digest.Substring(7).ToLowerInvariant() -ne $expected) {
            throw "GitHub asset digest for $AssetName disagrees with $SumsName"
        }
    }
    return [pscustomobject]@{
        Name = $AssetName
        Url = [string]$asset[0].browser_download_url
        Sha256 = $expected
    }
}

# Resolve the latest stable release asset for this architecture and the one
# SHA-256 that SHA256SUMS.txt and (when present) GitHub's asset digest agree on.
function Get-ReleaseAppRelease {
    param([Parameter(Mandatory = $true)]$App)
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$($App.Repo)/releases/latest" -Headers @{ 'User-Agent' = 'lan-ipxe-setup' }
    if ($release.prerelease -or $release.draft) {
        throw "latest $($App.Repo) release is not a stable release"
    }
    $assetName = $App.AssetFormat -f (Get-WindowsArchitectureName)
    $asset = Get-VerifiedReleaseAsset -Release $release -AssetName $assetName -SumsName 'SHA256SUMS.txt'
    return [pscustomobject]@{
        Version = ([string]$release.tag_name).TrimStart('v')
        Name = $asset.Name
        Url = $asset.Url
        Sha256 = $asset.Sha256
    }
}

function Install-ReleaseAppFromRelease {
    param(
        [Parameter(Mandatory = $true)]$App,
        [Parameter(Mandatory = $true)]$Release
    )
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("{0}-{1}" -f $App.Name.ToLowerInvariant(), [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $installer = Join-Path $dir $Release.Name
        Invoke-WebRequest -Uri $Release.Url -OutFile $installer -UseBasicParsing
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $installer).Hash.ToLowerInvariant()
        if ($actual -ne $Release.Sha256) {
            throw "$($App.Name) installer checksum mismatch: expected $($Release.Sha256), got $actual"
        }
        $process = Start-Process -FilePath $installer -ArgumentList $ReleaseAppInstallerArgs -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "$($App.Name) installer exited with $($process.ExitCode)"
        }
    }
    finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (-not (Get-ReleaseAppInstall -App $App)) {
        throw "$($App.Name) installer finished but no $($App.Name) uninstall entry was registered"
    }
}

# Returns 'current', 'installed', 'updated', 'deferred' or 'failed'. WinGet owns
# an app whenever its ID resolves; it adopts a release-installed copy in place
# (same Inno AppId), so the app is never installed twice.
function Invoke-ReleaseAppStep {
    param(
        [Parameter(Mandatory = $true)]$App,
        [string[]]$InstalledIds = @(),
        [switch]$NoUpgrade
    )
    $existing = Get-ReleaseAppInstall -App $App
    try {
        if (Test-WingetPackageAvailable -Id $($App.WingetId)) {
            if ($existing -and $NoUpgrade) {
                Write-Note "$($App.Name) $($existing.Version): present (-NoUpgrade)"
                return 'current'
            }
            $verb = if ($InstalledIds -contains $($App.WingetId)) { 'upgrade' } else { 'install' }
            Write-Note "$($App.Name): winget $verb $($App.WingetId)"
            if ($verb -eq 'upgrade') {
                Invoke-Winget upgrade --id $($App.WingetId) --exact --source winget --include-unknown --silent --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
            }
            else {
                # No --no-upgrade: an existing release install is adopted in place.
                Invoke-Winget install --id $($App.WingetId) --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
            }
            $code = $LASTEXITCODE
            if ($WingetRebootCodes -contains $code) { $script:RebootNeeded = $true }
            if ($WingetOkCodes.ContainsKey($code)) {
                Write-Note "$($App.Name): $($WingetOkCodes[$code])"
                if ($WingetNoChangeCodes -contains $code) { return 'current' }
                if ($existing) { return 'updated' }
                return 'installed'
            }
            if ($WingetDeferredCodes.ContainsKey($code)) {
                Write-Warning "$($App.Name): $($WingetDeferredCodes[$code])"
                return 'deferred'
            }
            Write-Warning ("$($App.Name): winget {0} exited with 0x{1:X8} ({1})" -f $verb, $code)
            return 'failed'
        }

        if ($existing -and $NoUpgrade) {
            Write-Note "$($App.Name) $($existing.Version): present (-NoUpgrade)"
            return 'current'
        }
        $release = Get-ReleaseAppRelease -App $App
        if ($existing -and $existing.Version -eq $release.Version) {
            Write-Note "$($App.Name) $($existing.Version): current (GitHub release)"
            return 'current'
        }
        Write-Note "$($App.Name): installing verified GitHub release $($release.Version) ($($release.Name))"
        Install-ReleaseAppFromRelease -App $App -Release $release
        if ($existing) { return 'updated' }
        return 'installed'
    }
    catch {
        Write-Warning "$($App.Name): $($_.Exception.Message)"
        return 'failed'
    }
}

#--- OpenCode native-install purge ------------------------------------------
# Native installs WinGet does not see: the CLI from OpenCode's own install
# script (run under Git Bash) in %USERPROFILE%\.opencode\bin, the PATH lines
# that script adds, and a desktop app installed straight from opencode.ai.
# OpenCode's config and session data (~\.config\opencode,
# ~\.local\share\opencode) are left in place.
function Get-OpenCodeNativeBin {
    if ([string]::IsNullOrWhiteSpace($env:USERPROFILE)) { return $null }
    return Join-Path (Join-Path $env:USERPROFILE '.opencode') 'bin'
}

# Pure: the PATH entries that do not name $Directory (after expanding %VAR%).
function Get-PathListWithout {
    param(
        [string[]]$Entries = @(),
        [Parameter(Mandatory = $true)][string]$Directory
    )
    $wanted = $Directory.Replace('/', '\').TrimEnd('\')
    return @($Entries | Where-Object {
            $_ -and [Environment]::ExpandEnvironmentVariables($_).Replace('/', '\').TrimEnd('\') -ine $wanted
        })
}

function Get-UserPathEntry {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    if (-not $key) { return @() }
    try {
        $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    }
    finally {
        $key.Close()
    }
    return @($raw -split ';' | Where-Object { $_ })
}

# Mirrors Add-UserPathEntry: drops every user PATH entry naming $Directory,
# keeping %VAR% entries unexpanded. Returns $true when PATH changed.
function Remove-UserPathEntry {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Directory)
    if (-not $PSCmdlet.ShouldProcess('user PATH', "remove $Directory")) { return $false }
    $env:Path = (Get-PathListWithout -Entries @($env:Path -split ';') -Directory $Directory) -join ';'
    $entries = Get-UserPathEntry
    $kept = Get-PathListWithout -Entries $entries -Directory $Directory
    if ($kept.Count -eq $entries.Count) { return $false }
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $key.SetValue('Path', ($kept -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
    }
    finally {
        $key.Close()
    }
    return $true
}

# Pure: removes each block OpenCode's install script appends to a shell rc
# file - a blank line, "# opencode", then `export PATH=<home>/.opencode/bin:$PATH`
# - and nothing else. Line endings are kept as found.
function Get-OpenCodeRcCleanText {
    param([AllowEmptyString()][string]$Text = '')
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($Text -split "`n")) {
        $bare = $line.TrimEnd("`r")
        if ($bare -match '^export PATH=\S*/\.opencode/bin:\$PATH$' -and
            $lines.Count -and $lines[$lines.Count - 1].TrimEnd("`r") -eq '# opencode') {
            $lines.RemoveAt($lines.Count - 1)
            if ($lines.Count -and $lines[$lines.Count - 1].TrimEnd("`r") -eq '') {
                $lines.RemoveAt($lines.Count - 1)
            }
            continue
        }
        $lines.Add($line)
    }
    return ($lines -join "`n")
}

# Pure: splits an uninstall command line into the executable and its
# arguments. Accepts a quoted path ("C:\x y\u.exe" /S) or an unquoted one
# ending in .exe (C:\x\u.exe /S).
function Split-UninstallCommand {
    param([Parameter(Mandatory = $true)][string]$Command)
    $text = $Command.Trim()
    if ($text -match '^"(?<File>[^"]+)"\s*(?<Arguments>.*)$' -or
        $text -match '^(?<File>.+?\.exe)(?:\s+(?<Arguments>.*))?$') {
        return [pscustomobject]@{ FilePath = $Matches.File; Arguments = ([string]$Matches.Arguments).Trim() }
    }
    throw "unrecognized uninstall command: $Command"
}

$OpenCodeUninstallWaitSeconds = 120

# Uninstall entries of a directly installed OpenCode desktop app (Tauri NSIS,
# per-user or per-machine). Only these exact display names are touched.
function Get-OpenCodeUninstallEntry {
    $roots = @(
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($root in $roots) {
        Get-ItemProperty -Path $root -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties.Name -contains 'DisplayName' -and [string]$_.DisplayName -imatch '^OpenCode( Desktop)?$' } |
            ForEach-Object {
                $quiet = if ($_.PSObject.Properties.Name -contains 'QuietUninstallString') { [string]$_.QuietUninstallString } else { '' }
                $plain = if ($_.PSObject.Properties.Name -contains 'UninstallString') { [string]$_.UninstallString } else { '' }
                [pscustomobject]@{
                    DisplayName = [string]$_.DisplayName
                    Key = [string]$_.PSPath
                    QuietUninstallString = $quiet
                    UninstallString = $plain
                }
            }
    }
}

function Invoke-UninstallCommand {
    param([Parameter(Mandatory = $true)][string]$FilePath, [string]$Arguments = '')
    $start = @{ FilePath = $FilePath; Wait = $true; PassThru = $true }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    return (Start-Process @start).ExitCode
}

function Get-OpenCodeRcPath {
    if ([string]::IsNullOrWhiteSpace($env:USERPROFILE)) { return @() }
    return @($OpenCodeRcFiles | ForEach-Object { Join-Path $env:USERPROFILE $_ })
}

# Read-only: one description per OpenCode native leftover (for -Check).
function Get-OpenCodeNativeLeftover {
    $leftovers = @()
    $bin = Get-OpenCodeNativeBin
    if ($bin) {
        if (Test-Path -LiteralPath $bin) { $leftovers += "$bin (native CLI)" }
        $entries = Get-UserPathEntry
        if ((Get-PathListWithout -Entries $entries -Directory $bin).Count -ne @($entries).Count) {
            $leftovers += "user PATH entry $bin"
        }
    }
    foreach ($rc in Get-OpenCodeRcPath) {
        if (-not (Test-Path -LiteralPath $rc -PathType Leaf)) { continue }
        $text = [IO.File]::ReadAllText($rc)
        if ((Get-OpenCodeRcCleanText -Text $text) -cne $text) { $leftovers += "$rc (OpenCode PATH lines)" }
    }
    foreach ($entry in @(Get-OpenCodeUninstallEntry)) {
        $leftovers += "$($entry.DisplayName) (directly installed desktop app)"
    }
    return @($leftovers)
}

# Removes every leftover Get-OpenCodeNativeLeftover reports. Runs after the
# WinGet legacy removal, so WinGet-owned copies are already gone.
function Invoke-OpenCodeNativePurge {
    $removed = @()
    $failed = @()
    $bin = Get-OpenCodeNativeBin
    if ($bin) {
        try {
            if (Test-Path -LiteralPath $bin) {
                Remove-Item -LiteralPath $bin -Recurse -Force
                $removed += $bin
                $parent = Split-Path -Parent $bin
                if (-not @(Get-ChildItem -LiteralPath $parent -Force).Count) {
                    Remove-Item -LiteralPath $parent -Force
                }
            }
        }
        catch {
            Write-Warning "OpenCode CLI: could not remove $bin`: $($_.Exception.Message)"
            $failed += "remove $bin"
        }
        try {
            if (Remove-UserPathEntry -Directory $bin) { $removed += "user PATH entry $bin" }
        }
        catch {
            Write-Warning "OpenCode CLI: could not update the user PATH: $($_.Exception.Message)"
            $failed += 'remove the OpenCode user PATH entry'
        }
    }
    foreach ($rc in Get-OpenCodeRcPath) {
        if (-not (Test-Path -LiteralPath $rc -PathType Leaf)) { continue }
        try {
            $text = [IO.File]::ReadAllText($rc)
            $clean = Get-OpenCodeRcCleanText -Text $text
            if ($clean -cne $text) {
                [IO.File]::WriteAllText($rc, $clean, (New-Object System.Text.UTF8Encoding $false))
                $removed += "OpenCode PATH lines in $rc"
            }
        }
        catch {
            Write-Warning "OpenCode CLI: could not clean $rc`: $($_.Exception.Message)"
            $failed += "clean $rc"
        }
    }
    foreach ($entry in @(Get-OpenCodeUninstallEntry)) {
        try {
            $commandLine = if ($entry.QuietUninstallString) { $entry.QuietUninstallString }
            elseif ($entry.UninstallString) { "$($entry.UninstallString) /S" }
            else { throw 'no uninstall command is registered' }
            $parsed = Split-UninstallCommand -Command $commandLine
            $code = Invoke-UninstallCommand -FilePath $parsed.FilePath -Arguments $parsed.Arguments
            if ($code -ne 0) { throw "uninstaller exited with $code" }
            # NSIS uninstallers relaunch themselves from %TEMP% and return at
            # once, so give the real uninstall time to remove its entry.
            $deadline = (Get-Date).AddSeconds($OpenCodeUninstallWaitSeconds)
            while (@(Get-OpenCodeUninstallEntry | Where-Object { $_.Key -eq $entry.Key }).Count) {
                if ((Get-Date) -ge $deadline) { throw 'uninstaller finished but its uninstall entry remains' }
                Start-Sleep -Seconds 1
            }
            $removed += "$($entry.DisplayName) desktop app"
        }
        catch {
            Write-Warning "$($entry.DisplayName): $($_.Exception.Message)"
            $failed += "uninstall $($entry.DisplayName)"
        }
    }
    foreach ($item in $removed) { Write-Note "OpenCode: removed $item" }
    if (-not $removed.Count -and -not $failed.Count) { Write-Note 'OpenCode: no native installs found' }
    return [pscustomobject]@{ Removed = @($removed); Failed = @($failed) }
}

#--- Release trees unpacked in place (Goose Desktop, Ventoy) ----------------
# A release tree is staged at <root>.lan-ipxe-new and swapped in with two
# renames, keeping the old tree at <root>.lan-ipxe-old until the new one is in
# place.

# An interrupted swap can leave only the previous tree (the root renamed away,
# then the new tree's rename and the rename back both failed). Put it back
# before anything else, so it is neither lost nor deleted as stale.
function Restore-InterruptedTreeSwap {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $previous = "$Root.lan-ipxe-old"
    if (-not (Test-Path -LiteralPath $Root) -and (Test-Path -LiteralPath $previous)) {
        Rename-Item -LiteralPath $previous -NewName (Split-Path -Leaf $Root)
        Write-Note "$Label`: restored the previous copy from an interrupted update"
    }
}

# Swaps the complete $Staging tree in at $Root. A running app blocks the
# first rename ($CloseHint names what to close). Removing the previous tree
# afterwards only warns: the new tree is already in place, and a leftover is
# removed by the next update.
function Switch-StagedTree {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Staging,
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][string]$CloseHint
    )
    $previous = "$Root.lan-ipxe-old"
    if (Test-Path -LiteralPath $Root) {
        try { Rename-Item -LiteralPath $Root -NewName (Split-Path -Leaf $previous) }
        catch { throw "could not replace $Root (close $CloseHint and re-run): $($_.Exception.Message)" }
    }
    try { Rename-Item -LiteralPath $Staging -NewName (Split-Path -Leaf $Root) }
    catch {
        if (Test-Path -LiteralPath $previous) { Rename-Item -LiteralPath $previous -NewName (Split-Path -Leaf $Root) }
        throw
    }
    if (Test-Path -LiteralPath $previous) {
        try { Remove-Item -LiteralPath $previous -Recurse -Force }
        catch { Write-Warning "$Label`: updated, but the previous copy $previous could not be removed yet: $($_.Exception.Message)" }
    }
}

# Writes <Start menu Programs>\$Name.lnk to $Target, per user or for all users.
function Install-StartMenuShortcut {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Target,
        [switch]$AllUsers
    )
    $folder = if ($AllUsers) { 'CommonPrograms' } else { 'Programs' }
    $programs = [Environment]::GetFolderPath($folder)
    if ([string]::IsNullOrWhiteSpace($programs)) { throw "the Start menu folder $folder is unknown" }
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut((Join-Path $programs "$Name.lnk"))
    $shortcut.TargetPath = $Target
    $shortcut.WorkingDirectory = Split-Path -Parent $Target
    $shortcut.IconLocation = "$Target,0"
    $shortcut.Save()
}

#--- Goose Desktop (verified GitHub release zip) ----------------------------
function Get-GooseDesktopRoot {
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { return $null }
    return Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'Goose'
}

# The release this script last unpacked, read from the marker beside Goose.exe;
# $null when Goose Desktop is absent or was not installed by this script.
function Get-GooseDesktopInstall {
    $root = Get-GooseDesktopRoot
    if (-not $root) { return $null }
    $exe = Join-Path $root 'Goose.exe'
    $marker = Join-Path $root $GooseDesktopMarkerName
    if (-not (Test-Path -LiteralPath $exe) -or -not (Test-Path -LiteralPath $marker)) { return $null }
    $fields = @{}
    foreach ($line in @(Get-Content -LiteralPath $marker)) {
        if ($line -match '^(?<Key>[a-z0-9-]+)=(?<Value>.*)$') { $fields[$Matches.Key] = $Matches.Value }
    }
    return [pscustomobject]@{ Version = [string]$fields['version']; Sha256 = [string]$fields['sha256']; Exe = $exe }
}

# Pure selection over GitHub's latest-release JSON: one stable vX.Y.Z release
# with exactly one $GooseDesktopAsset under its own download path and a
# published SHA-256 digest.
function Select-GooseDesktopAsset {
    param([Parameter(Mandatory = $true)]$Release)
    if ($Release.prerelease -or $Release.draft) {
        throw "latest $GooseRepo release is not a stable release"
    }
    $tag = [string]$Release.tag_name
    if ($tag -notmatch '^v(?<Version>\d+\.\d+\.\d+)$') {
        throw "latest $GooseRepo release has an unsupported tag '$tag'"
    }
    $version = $Matches.Version
    $asset = @($Release.assets | Where-Object { $_.name -eq $GooseDesktopAsset })
    if ($asset.Count -ne 1) {
        throw "release $tag lacks exactly one $GooseDesktopAsset"
    }
    $url = [string]$asset[0].browser_download_url
    if ($url -ne "https://github.com/$GooseRepo/releases/download/$tag/$GooseDesktopAsset") {
        throw "$GooseDesktopAsset URL is outside the expected GitHub release path"
    }
    $digest = [string]$asset[0].digest
    if ($digest -notmatch '^sha256:(?<Hash>[0-9a-fA-F]{64})$') {
        throw "$GooseDesktopAsset has no published SHA-256 digest"
    }
    return [pscustomobject]@{
        Version = $version
        Name = $GooseDesktopAsset
        Url = $url
        Sha256 = $Matches.Hash.ToLowerInvariant()
    }
}

function Get-GooseDesktopRelease {
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$GooseRepo/releases/latest" -Headers @{ 'User-Agent' = 'lan-ipxe-setup' }
    return Select-GooseDesktopAsset -Release $release
}

# The unpacked app's root: the one directory holding Goose.exe beside the
# Electron resources/ folder. The zip wraps it (dist-windows/) and also ships
# the bundled CLI as resources\bin\goose.exe, which a case-insensitive name
# match alone would pick up too.
function Find-GooseDesktopAppDirectory {
    param([Parameter(Mandatory = $true)][string]$Path)
    $roots = @(Get-ChildItem -LiteralPath $Path -Recurse -File |
        Where-Object { $_.Name -ieq 'Goose.exe' -and (Test-Path -LiteralPath (Join-Path $_.DirectoryName 'resources') -PathType Container) })
    if ($roots.Count -ne 1) {
        throw "the Goose Desktop archive does not contain exactly one Goose.exe app directory"
    }
    return $roots[0].DirectoryName
}

# Downloads and verifies the zip, unpacks it beside the install directory, and
# swaps the new tree in only once it is complete (Switch-StagedTree).
function Install-GooseDesktop {
    param([Parameter(Mandatory = $true)]$Release)
    $root = Get-GooseDesktopRoot
    if (-not $root) { throw '%LOCALAPPDATA% is not set' }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("goose-desktop-{0}" -f [Guid]::NewGuid().ToString('N'))
    $staging = "$root.lan-ipxe-new"
    $previous = "$root.lan-ipxe-old"
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $archive = Join-Path $dir $Release.Name
        Invoke-WebRequest -Uri $Release.Url -OutFile $archive -UseBasicParsing
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash.ToLowerInvariant()
        if ($actual -ne $Release.Sha256) {
            throw "Goose Desktop archive checksum mismatch: expected $($Release.Sha256), got $actual"
        }
        $extract = Join-Path $dir 'extract'
        Expand-Archive -LiteralPath $archive -DestinationPath $extract
        $appDirectory = Find-GooseDesktopAppDirectory -Path $extract
        foreach ($path in @($staging, $previous)) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
        }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $root) | Out-Null
        Copy-Item -LiteralPath $appDirectory -Destination $staging -Recurse
        Set-Content -LiteralPath (Join-Path $staging $GooseDesktopMarkerName) -Value @(
            'managed-by=lan-ipxe/setup-win11-workstation.ps1'
            "version=$($Release.Version)"
            "source-url=$($Release.Url)"
            "sha256=$($Release.Sha256)"
        )
        Switch-StagedTree -Root $root -Staging $staging -Label 'Goose Desktop' -CloseHint 'Goose'
    }
    finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
    Install-StartMenuShortcut -Name 'Goose' -Target (Join-Path $root 'Goose.exe')
}

# Returns 'current', 'installed', 'updated', 'skipped' or 'failed'.
function Invoke-GooseDesktopStep {
    param([switch]$NoUpgrade)
    if ($GooseDesktopArchitectures -notcontains (Get-NativeProcessorArchitecture)) {
        Write-Note "Goose Desktop: skipped (upstream publishes no $(Get-NativeProcessorArchitecture) Windows build)"
        return 'skipped'
    }
    try {
        $gooseRoot = Get-GooseDesktopRoot
        if ($gooseRoot) { Restore-InterruptedTreeSwap -Root $gooseRoot -Label 'Goose Desktop' }
        $existing = Get-GooseDesktopInstall
        if ($existing -and $NoUpgrade) {
            Write-Note "Goose Desktop $($existing.Version): present (-NoUpgrade)"
            return 'current'
        }
        $release = Get-GooseDesktopRelease
        if ($existing -and $existing.Version -eq $release.Version -and $existing.Sha256 -eq $release.Sha256) {
            Write-Note "Goose Desktop $($existing.Version): current"
            return 'current'
        }
        Write-Note "Goose Desktop: installing verified release $($release.Version) ($($release.Name))"
        Install-GooseDesktop -Release $release
        if ($existing) { return 'updated' }
        return 'installed'
    }
    catch {
        Write-Warning "Goose Desktop: $($_.Exception.Message)"
        return 'failed'
    }
}

#--- Ventoy (verified GitHub release zip) -----------------------------------
function Get-VentoyRoot {
    if ([string]::IsNullOrWhiteSpace($env:ProgramFiles)) { return $null }
    return Join-Path $env:ProgramFiles 'Ventoy'
}

# The Ventoy in %ProgramFiles%\Ventoy, $null when absent. Version and Sha256
# come from the marker this script writes; both are empty (Managed $false) for
# a copy unpacked there by hand, which apply replaces unless -NoUpgrade.
function Get-VentoyInstall {
    $root = Get-VentoyRoot
    if (-not $root) { return $null }
    $exe = Join-Path $root 'Ventoy2Disk.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return $null }
    $marker = Join-Path $root $VentoyMarkerName
    $fields = @{}
    if (Test-Path -LiteralPath $marker) {
        foreach ($line in @(Get-Content -LiteralPath $marker)) {
            if ($line -match '^(?<Key>[a-z0-9-]+)=(?<Value>.*)$') { $fields[$Matches.Key] = $Matches.Value }
        }
    }
    $version = [string]$fields['version']
    return [pscustomobject]@{
        Version = $version
        Sha256 = [string]$fields['sha256']
        Managed = [bool]$version
        Label = $(if ($version) { $version } else { '(not installed by this script)' })
        Exe = $exe
    }
}


# Pure selection over GitHub's latest-release JSON: one stable vX.Y.Z release
# with exactly one ventoy-X.Y.Z-windows.zip under its own download path.
# Returns the version and the asset name.
function Select-VentoyAsset {
    param([Parameter(Mandatory = $true)]$Release)
    if ($Release.prerelease -or $Release.draft) {
        throw "latest $VentoyRepo release is not a stable release"
    }
    $tag = [string]$Release.tag_name
    if ($tag -notmatch '^v(?<Version>\d+\.\d+\.\d+)$') {
        throw "latest $VentoyRepo release has an unsupported tag '$tag'"
    }
    $version = $Matches.Version
    $name = "ventoy-$version-windows.zip"
    $asset = @($Release.assets | Where-Object { $_.name -eq $name })
    if ($asset.Count -ne 1) {
        throw "release $tag lacks exactly one $name"
    }
    if ([string]$asset[0].browser_download_url -ne "https://github.com/$VentoyRepo/releases/download/$tag/$name") {
        throw "$name URL is outside the expected GitHub release path"
    }
    return [pscustomobject]@{ Version = $version; Name = $name }
}

# The latest stable release zip and the one SHA-256 that the release's
# sha256.txt and GitHub's asset digest agree on.
function Get-VentoyRelease {
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$VentoyRepo/releases/latest" -Headers @{ 'User-Agent' = 'lan-ipxe-setup' }
    $selected = Select-VentoyAsset -Release $release
    $asset = Get-VerifiedReleaseAsset -Release $release -AssetName $selected.Name -SumsName 'sha256.txt'
    return [pscustomobject]@{
        Version = $selected.Version
        Name = $asset.Name
        Url = $asset.Url
        Sha256 = $asset.Sha256
    }
}

# The unpacked tree's root: the one directory holding Ventoy2Disk.exe beside
# the boot\ and ventoy\ folders it writes to the USB drive.
function Find-VentoyAppDirectory {
    param([Parameter(Mandatory = $true)][string]$Path)
    $roots = @(Get-ChildItem -LiteralPath $Path -Recurse -File |
        Where-Object {
            $_.Name -ieq 'Ventoy2Disk.exe' -and
            (Test-Path -LiteralPath (Join-Path $_.DirectoryName 'boot') -PathType Container) -and
            (Test-Path -LiteralPath (Join-Path $_.DirectoryName 'ventoy') -PathType Container)
        })
    if ($roots.Count -ne 1) {
        throw 'the Ventoy archive does not contain exactly one Ventoy2Disk.exe app directory'
    }
    return $roots[0].DirectoryName
}

# Ventoy2Disk.exe is x86; the release's altexe\ holds native builds, which
# Ventoy's docs say to run from beside Ventoy2Disk.exe. $null when there is no
# native build for this machine (the x86 one then runs as is).
function Get-VentoyNativeExeName {
    switch (Get-NativeProcessorArchitecture) {
        'AMD64' { return 'Ventoy2Disk_X64.exe' }
        'ARM64' { return 'Ventoy2Disk_ARM64.exe' }
        default { return $null }
    }
}

# The Start menu target: the native build when it sits beside Ventoy2Disk.exe.
function Get-VentoyShortcutTarget {
    $root = Get-VentoyRoot
    $native = Get-VentoyNativeExeName
    if ($native -and (Test-Path -LiteralPath (Join-Path $root $native))) { return Join-Path $root $native }
    return Join-Path $root 'Ventoy2Disk.exe'
}

# Downloads and verifies the zip, unpacks it beside %ProgramFiles%\Ventoy, and
# swaps the new tree in only once it is complete (Switch-StagedTree).
# Ventoy2Disk.ini (its saved language and options) carries over. A release
# without this machine's native Ventoy2Disk build falls back to the x86 one.
function Install-Ventoy {
    param([Parameter(Mandatory = $true)]$Release)
    $root = Get-VentoyRoot
    if (-not $root) { throw '%ProgramFiles% is not set' }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("ventoy-{0}" -f [Guid]::NewGuid().ToString('N'))
    $staging = "$root.lan-ipxe-new"
    $previous = "$root.lan-ipxe-old"
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $archive = Join-Path $dir $Release.Name
        Invoke-WebRequest -Uri $Release.Url -OutFile $archive -UseBasicParsing
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash.ToLowerInvariant()
        if ($actual -ne $Release.Sha256) {
            throw "Ventoy archive checksum mismatch: expected $($Release.Sha256), got $actual"
        }
        $extract = Join-Path $dir 'extract'
        Expand-Archive -LiteralPath $archive -DestinationPath $extract
        $appDirectory = Find-VentoyAppDirectory -Path $extract
        foreach ($path in @($staging, $previous)) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
        }
        Copy-Item -LiteralPath $appDirectory -Destination $staging -Recurse
        $native = Get-VentoyNativeExeName
        if ($native) {
            $nativeSource = Join-Path (Join-Path $staging 'altexe') $native
            if (Test-Path -LiteralPath $nativeSource) {
                Copy-Item -LiteralPath $nativeSource -Destination (Join-Path $staging $native)
            }
            else {
                Write-Warning "Ventoy: release $($Release.Version) has no altexe\$native; the Start menu shortcut uses the x86 Ventoy2Disk.exe"
            }
        }
        $settings = Join-Path $root 'Ventoy2Disk.ini'
        if (Test-Path -LiteralPath $settings) { Copy-Item -LiteralPath $settings -Destination $staging }
        Set-Content -LiteralPath (Join-Path $staging $VentoyMarkerName) -Value @(
            'managed-by=lan-ipxe/setup-win11-workstation.ps1'
            "version=$($Release.Version)"
            "source-url=$($Release.Url)"
            "sha256=$($Release.Sha256)"
        )
        Switch-StagedTree -Root $root -Staging $staging -Label 'Ventoy' -CloseHint 'Ventoy2Disk'
    }
    finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Returns 'current', 'installed', 'updated' or 'failed'. The Start menu
# shortcut is rewritten on every run Ventoy is present, so one lost to an
# earlier failure or deleted by hand comes back.
function Invoke-VentoyStep {
    param([switch]$NoUpgrade)
    try {
        $ventoyRoot = Get-VentoyRoot
        if (-not $ventoyRoot) { throw '%ProgramFiles% is not set' }
        Restore-InterruptedTreeSwap -Root $ventoyRoot -Label 'Ventoy'
        $existing = Get-VentoyInstall
        if ($existing -and $NoUpgrade) {
            Write-Note "Ventoy $($existing.Label): present (-NoUpgrade)"
            $status = 'current'
        }
        else {
            $release = Get-VentoyRelease
            if ($existing -and $existing.Version -eq $release.Version -and $existing.Sha256 -eq $release.Sha256) {
                Write-Note "Ventoy $($existing.Version): current"
                $status = 'current'
            }
            else {
                Write-Note "Ventoy: installing verified release $($release.Version) ($($release.Name))"
                Install-Ventoy -Release $release
                $status = if ($existing) { 'updated' } else { 'installed' }
            }
        }
        Install-StartMenuShortcut -Name 'Ventoy2Disk' -Target (Get-VentoyShortcutTarget) -AllUsers
        return $status
    }
    catch {
        Write-Warning "Ventoy: $($_.Exception.Message)"
        return 'failed'
    }
}

#--- GooGet (jm2/googet GitHub release) -------------------------------------
function Get-GooGetRoot {
    if ([string]::IsNullOrWhiteSpace($env:ProgramData)) { return $null }
    return Join-Path $env:ProgramData 'GooGet'
}

# googet.exe and the release this script last installed (from the marker
# beside it); Sha256 is empty for a googet installed some other way.
function Get-GooGetInstall {
    $root = Get-GooGetRoot
    if (-not $root) { return $null }
    $exe = Join-Path $root 'googet.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return $null }
    $fields = @{}
    $marker = Join-Path $root $GooGetMarkerName
    if (Test-Path -LiteralPath $marker) {
        foreach ($line in @(Get-Content -LiteralPath $marker)) {
            if ($line -match '^(?<Key>[a-z0-9-]+)=(?<Value>.*)$') { $fields[$Matches.Key] = $Matches.Value }
        }
    }
    return [pscustomobject]@{
        Exe = $exe; Version = [string]$fields['version']; Repo = [string]$fields['repo']
        Tag = [string]$fields['tag']; Sha256 = [string]$fields['sha256']
    }
}

# Pure: the pinned release zip for a PROCESSOR_ARCHITECTURE value.
function Get-GooGetRelease {
    param([string]$Architecture = (Get-NativeProcessorArchitecture))
    $zip = $GooGetReleaseZips[[string]$Architecture]
    if (-not $zip) { throw "$GooGetReleaseRepo $GooGetReleaseTag has no Windows build for architecture '$Architecture'" }
    return [pscustomobject]@{
        Repo = $GooGetReleaseRepo; Tag = $GooGetReleaseTag; Version = $GooGetReleaseVersion
        Name = $zip.Name; Sha256 = $zip.Sha256
        Url = "https://github.com/$GooGetReleaseRepo/releases/download/$GooGetReleaseTag/$($zip.Name)"
    }
}

# Pure: whether an installed googet is the pinned release.
function Test-GooGetReleaseCurrent {
    param($Install, [Parameter(Mandatory = $true)]$Release)
    return $null -ne $Install -and $Install.Repo -eq $Release.Repo -and $Install.Tag -eq $Release.Tag -and
        $Install.Sha256 -eq $Release.Sha256
}

# Downloads the release zip, checks its SHA-256 and that googet.exe reports
# the release version, then locks the root, copies googet.exe and its licence
# notices in and writes the marker.
function Install-GooGet {
    param([Parameter(Mandatory = $true)]$Release)
    $root = Get-GooGetRoot
    if (-not $root) { throw '%ProgramData% is not set' }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("googet-release-{0}" -f [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $zip = Join-Path $dir $Release.Name
        Invoke-WebRequest -Uri $Release.Url -OutFile $zip -UseBasicParsing
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $Release.Sha256) { throw "$($Release.Name) has SHA-256 $hash, expected $($Release.Sha256)" }
        $unpacked = Join-Path $dir 'unpacked'
        Expand-Archive -LiteralPath $zip -DestinationPath $unpacked
        $built = Join-Path $unpacked 'googet.exe'
        if (-not (Test-Path -LiteralPath $built -PathType Leaf)) { throw "$($Release.Name) holds no googet.exe" }
        $reported = (@(& $built -version 2>&1) -join ' ')
        if ($reported -notlike "*$($Release.Version)*") { throw "googet.exe from $($Release.Name) reports '$reported', expected $($Release.Version)" }
        Initialize-GooGetRoot | Out-Null
        try { Copy-Item -LiteralPath $built -Destination (Join-Path $root 'googet.exe') -Force }
        catch { throw "could not replace $root\googet.exe (is googet running?): $($_.Exception.Message)" }
        foreach ($notice in @('LICENSE.txt', 'THIRD_PARTY_LICENSES')) {
            $path = Join-Path $unpacked $notice
            if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination $root -Recurse -Force }
        }
        Set-Content -LiteralPath (Join-Path $root $GooGetMarkerName) -Value @(
            'managed-by=lan-ipxe/setup-win11-workstation.ps1'
            "version=$($Release.Version)"
            "repo=$($Release.Repo)"
            "tag=$($Release.Tag)"
            "sha256=$($Release.Sha256)"
        )
    }
    finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Pure: googet.conf text with allowunsafeurl set to true, other keys kept.
function Get-GooGetConfText {
    param([AllowEmptyString()][string]$Text = '')
    $lines = @($Text -split "`r?`n" | Where-Object { $_ -notmatch '^\s*allowunsafeurl\s*:' })
    while ($lines.Count -and $lines[-1] -eq '') { $lines = @($lines | Select-Object -SkipLast 1) }
    return ((@($lines) + 'allowunsafeurl: true') -join "`n") + "`n"
}

# Pure: the repos\<name>.repo file googet's addrepo would write.
function Get-GooGetRepoFileText {
    return "- name: $GooGetRepoName`n  url: $GooGetRepoUrl`n"
}

# The retired repo files still present with the content this script
# wrote, as @{ Name; Path }.
function Get-GooGetRetiredRepoFile {
    param([Parameter(Mandatory)][string]$Root)
    foreach ($r in $GooGetRetiredRepos) {
        $path = Join-Path (Join-Path $Root 'repos') "$($r.Name).repo"
        if ([string]::Equals((Read-TextOrEmpty -Path $path), "- name: $($r.Name)`n  url: $($r.Url)`n", [StringComparison]::Ordinal)) {
            [pscustomobject]@{ Name = $r.Name; Path = $path }
        }
    }
}

function Read-TextOrEmpty {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (Test-Path -LiteralPath $Path) { return [IO.File]::ReadAllText($Path) }
    return ''
}

function Get-MachinePathEntry {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment')
    try { $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
    finally { $key.Close() }
    return @($raw -split ';' | Where-Object { $_ })
}

# Every item under $Root, without descending into reparse points (junctions
# and symlinks are reported, never followed).
function Get-GooGetTreeItem {
    param([Parameter(Mandatory = $true)][string]$Root)
    $stack = New-Object System.Collections.Stack
    $stack.Push((Get-Item -LiteralPath $Root -Force))
    while ($stack.Count) {
        $item = $stack.Pop()
        $item
        if ($item -is [IO.DirectoryInfo] -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            foreach ($child in $item.GetFileSystemInfos()) { $stack.Push($child) }
        }
    }
}

# Pure: whether an ACE's access mask allows writing. .NET doesn't map
# generic rights, so GENERIC_WRITE and GENERIC_ALL (common on inherit-only
# ACEs) are checked as raw bits. FileSystemRights is an Int32 enum, so a mask
# with GENERIC_READ (0x80000000) arrives negative and sign-extends; keeping
# only the low 32 bits stops that from looking like every right.
function Test-GooGetWriteRight {
    param([Parameter(Mandatory = $true)][long]$Rights)
    $value = $Rights -band [long]4294967295
    $mask = [long][Security.AccessControl.FileSystemRights]'Write, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    $mask = $mask -bor [long]1073741824 -bor [long]268435456   # GENERIC_WRITE, GENERIC_ALL
    return (($value -band $mask) -ne 0)
}

# Read-only: why the tree under an existing $Root can't be trusted by an
# elevated googet. Any finding means another account may have controlled part
# of it - or edited googet.conf, a .repo file or googet.exe - so apply refuses
# and nothing is repaired in place: in-place ACL repair can be steered through
# a junction created after the check, and relocking doesn't vouch for content
# written before it.
function Get-GooGetTreeProblem {
    param([Parameter(Mandatory = $true)][string]$Root)
    foreach ($item in Get-GooGetTreeItem -Root $Root) {
        $path = $item.FullName
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            "$path is a reparse point"
            continue
        }
        try { $acl = Get-Acl -LiteralPath $path }
        catch {
            "$path has an unreadable security descriptor"
            continue
        }
        $owner = [string]$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
        if ($GooGetAclTrustedSids -notcontains $owner) { "$path is owned by $owner" }
        if ($path.TrimEnd('\') -ieq $Root.TrimEnd('\') -and -not $acl.AreAccessRulesProtected) {
            "$path inherits permissions from its parent"
        }
        foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
            if ($GooGetAclTrustedSids -contains $rule.IdentityReference.Value) { continue }
            if (Test-GooGetWriteRight -Rights ([long]$rule.FileSystemRights)) { "$path lets $($rule.IdentityReference.Value) write" }
        }
    }
}

# Creates $Root with install.ps1's ACLs (inheritance off; Administrators and
# SYSTEM full, Users read) and Administrators as owner in one call, so no
# other user can add anything before it is locked.
function New-GooGetRootDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Root)
    if (-not $PSCmdlet.ShouldProcess($Root, 'create with locked ACLs')) { return }
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($grant in @(@('S-1-5-32-544', 'FullControl'), @('S-1-5-18', 'FullControl'), @('S-1-5-32-545', 'ReadAndExecute'))) {
        $sid = New-Object Security.Principal.SecurityIdentifier $grant[0]
        # ::new, not New-Object: in New-Object's argument mode the enum
        # expressions reach the constructor as literal strings.
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, $grant[1], $inherit, [Security.AccessControl.PropagationFlags]::None, [Security.AccessControl.AccessControlType]::Allow))
    }
    $security.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
    if ($PSVersionTable.PSEdition -eq 'Core') {
        [IO.FileSystemAclExtensions]::Create((New-Object IO.DirectoryInfo $Root), $security)
    }
    else {
        [IO.Directory]::CreateDirectory($Root, $security) | Out-Null
    }
}

# Makes sure %ProgramData%\GooGet is safe before anything is written to it. A
# missing root is created locked. An existing root (including one another
# user created between the check and the creation) is used only when the
# whole tree passes Get-GooGetTreeProblem; otherwise apply stops and a person
# removes it, after which the next run recreates it locked. Returns 'created'
# or 'current'.
function Initialize-GooGetRoot {
    $root = Get-GooGetRoot
    if (-not $root) { throw '%ProgramData% is not set' }
    $result = 'current'
    if (-not (Test-Path -LiteralPath $root)) {
        New-GooGetRootDirectory -Root $root
        $result = 'created'
    }
    $problems = @(Get-GooGetTreeProblem -Root $root)
    if ($problems.Count) {
        throw "refusing to use $root ($(@($problems | Select-Object -First 3) -join '; ')). Another account may have controlled it; inspect it, remove it, and re-run to recreate it locked. (If this root was made by this script, check the 'Default owner for objects created by members of the Administrators group' policy: 'Object creator' makes files owned by your user, not Administrators.)"
    }
    return $result
}

# Read-only: what install.ps1 and this repo's config would still change.
function Get-GooGetConfigurationDrift {
    $root = Get-GooGetRoot
    if (-not $root) { return @('%ProgramData% is not set') }
    $drift = @()
    if (-not (Test-Path -LiteralPath $root)) { $drift += 'root missing' }
    else {
        try {
            $problems = @(Get-GooGetTreeProblem -Root $root)
            if ($problems.Count) { $drift += "untrusted root, refused on apply ($(@($problems | Select-Object -First 3) -join '; '))" }
        }
        catch { $drift += "root permissions (not readable: $($_.Exception.Message))" }
    }
    if ([Environment]::GetEnvironmentVariable('GooGetRoot', 'Machine') -ne $root) { $drift += 'GooGetRoot machine variable' }
    if ((Get-PathListWithout -Entries (Get-MachinePathEntry) -Directory $root).Count -eq (Get-MachinePathEntry).Count) { $drift += 'machine PATH entry' }
    $conf = Read-TextOrEmpty -Path (Join-Path $root 'googet.conf')
    if ($conf -ne (Get-GooGetConfText -Text $conf)) { $drift += 'googet.conf allowunsafeurl' }
    $repoFile = Join-Path (Join-Path $root 'repos') "$GooGetRepoName.repo"
    if ((Read-TextOrEmpty -Path $repoFile) -ne (Get-GooGetRepoFileText)) { $drift += "$GooGetRepoName repo" }
    foreach ($old in @(Get-GooGetRetiredRepoFile -Root $root)) { $drift += "retired $($old.Name) repo" }
    return $drift
}

# Applies googet's install.ps1 (ACLs on the root, GooGetRoot, machine PATH)
# and this repo's googet.conf and repo file. The root is created locked or
# validated first (Initialize-GooGetRoot), so it is safe before it joins
# PATH. Files are UTF-8 without a BOM. Returns the names of the items it
# changed.
function Sync-GooGetConfiguration {
    $root = Get-GooGetRoot
    if (-not $root) { throw '%ProgramData% is not set' }
    $changed = @()
    $utf8 = New-Object System.Text.UTF8Encoding $false
    $rootState = Initialize-GooGetRoot
    if ($rootState -ne 'current') { $changed += "root $rootState" }
    if ([Environment]::GetEnvironmentVariable('GooGetRoot', 'Machine') -ne $root) {
        [Environment]::SetEnvironmentVariable('GooGetRoot', $root, 'Machine')
        $changed += 'GooGetRoot'
    }
    $env:GooGetRoot = $root
    $entries = Get-MachinePathEntry
    if ((Get-PathListWithout -Entries $entries -Directory $root).Count -eq $entries.Count) {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
        try { $key.SetValue('Path', ((@($entries) + $root) -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString) }
        finally { $key.Close() }
        $env:Path = "$env:Path;$root"
        $changed += 'machine PATH'
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'repos') | Out-Null
    $confPath = Join-Path $root 'googet.conf'
    $conf = Read-TextOrEmpty -Path $confPath
    $wantConf = Get-GooGetConfText -Text $conf
    if ($conf -ne $wantConf) { [IO.File]::WriteAllText($confPath, $wantConf, $utf8); $changed += 'googet.conf' }
    $repoFile = Join-Path (Join-Path $root 'repos') "$GooGetRepoName.repo"
    $wantRepo = Get-GooGetRepoFileText
    if ((Read-TextOrEmpty -Path $repoFile) -ne $wantRepo) { [IO.File]::WriteAllText($repoFile, $wantRepo, $utf8); $changed += "$GooGetRepoName repo" }
    foreach ($old in @(Get-GooGetRetiredRepoFile -Root $root)) {
        Remove-Item -LiteralPath $old.Path -Force
        $changed += "removed $($old.Name) repo"
    }
    return $changed
}

# Returns 'current', 'changed', 'installed', 'updated', 'deferred' or 'failed'.
function Invoke-GooGetStep {
    param([switch]$NoUpgrade)
    try {
        $existing = Get-GooGetInstall
        $result = 'current'
        if ($existing -and $NoUpgrade) {
            Write-Note "GooGet $($existing.Version): present (-NoUpgrade)"
        }
        else {
            $release = Get-GooGetRelease
            if (Test-GooGetReleaseCurrent -Install $existing -Release $release) {
                Write-Note "GooGet $($existing.Version) ($($release.Repo) $($release.Tag)): current"
            }
            else {
                Write-Note "GooGet: installing $($release.Version) from $($release.Repo) $($release.Tag) ($($release.Name))"
                Install-GooGet -Release $release
                $result = if ($existing) { 'updated' } else { 'installed' }
            }
        }
        $changed = @(Sync-GooGetConfiguration)
        if ($changed.Count) {
            Write-Note "GooGet: set $($changed -join ', ')"
            if ($changed -contains 'GooGetRoot' -or $changed -contains 'machine PATH') {
                Write-Note 'GooGet: open a new shell to use googet (shells started earlier lack GooGetRoot and the PATH entry)'
            }
            if ($result -eq 'current') { $result = 'changed' }
        }
        return $result
    }
    catch {
        Write-Warning "GooGet: $($_.Exception.Message)"
        return 'failed'
    }
}

#--- game-packages GooGet packages -----------------------------------------
# googet with the root passed explicitly: shells started before GooGetRoot
# was set machine-wide do not have it. Output and $LASTEXITCODE pass through.
function Invoke-GooGetCommand {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    & $Exe -root $Root @Arguments
}

# Pure: package names from `googet installed` output ("  <name>.<arch> <ver>").
function Get-GooGetInstalledName {
    param([AllowEmptyCollection()][string[]]$Lines = @())
    foreach ($line in $Lines) {
        if ([string]$line -match '^\s+(?<Name>\S+)\.(?<Arch>noarch|x86_64|x86_32|arm64)\s+\S+\s*$') { $Matches.Name }
    }
}

# Installed package names. `googet installed` exits 1 when nothing is
# installed, which is not an error.
function Get-GooGetInstalledPackage {
    param([Parameter(Mandatory = $true)][string]$Exe, [Parameter(Mandatory = $true)][string]$Root)
    $output = @(Invoke-GooGetCommand -Exe $Exe -Root $Root -Arguments @('installed') 2>&1 | ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0 -and -not ($output -match '^Installed packages:')) {
        throw "googet installed exited with $LASTEXITCODE`: $($output -join ' ')"
    }
    return @(Get-GooGetInstalledName -Lines $output)
}

# googet reads <repo>/index.gz, falling back to <repo>/index.
function Test-GooGetRepoReachable {
    foreach ($index in @('index.gz', 'index')) {
        try {
            Invoke-WebRequest -Uri "$GooGetRepoUrl/$index" -UseBasicParsing -TimeoutSec $GooGetProbeTimeoutSeconds | Out-Null
            return $true
        }
        catch {
            Write-Verbose "game-packages probe $index`: $($_.Exception.Message)"
        }
    }
    return $false
}

# Installs the missing packages and, unless -NoUpgrade, brings installed ones
# to the repo's latest (googet install upgrades an older installed version
# and skips a current one). Off the LAN, or before googet exists, everything
# is deferred to a later run rather than failed.
function Invoke-GooGetPackageSet {
    param([Parameter(Mandatory = $true)][string[]]$Packages, [switch]$NoUpgrade)
    $result = [pscustomobject]@{ Current = @(); Installed = @(); Deferred = @(); Failed = @() }
    $googet = Get-GooGetInstall
    if (-not $googet) {
        Write-Note 'game-packages: googet is not built yet; these install on a later run'
        $result.Deferred = @($Packages)
        return $result
    }
    if (-not (Test-GooGetRepoReachable)) {
        Write-Note "game-packages: $GooGetRepoUrl is unreachable; $($Packages -join ', ') install from it once enthoo answers"
        $result.Deferred = @($Packages)
        return $result
    }
    $root = Get-GooGetRoot
    try {
        $before = @(Get-GooGetInstalledPackage -Exe $googet.Exe -Root $root)
        $missing = @($Packages | Where-Object { $before -notcontains $_ })
        $targets = if ($NoUpgrade) { $missing } else { @($Packages) }
        if ($targets.Count) {
            Write-Note "game-packages: googet install $($targets -join ' ')"
            Invoke-GooGetCommand -Exe $googet.Exe -Root $root -Arguments (@('-noconfirm', 'install') + $targets) | Out-Host
            $code = $LASTEXITCODE
            $after = @(Get-GooGetInstalledPackage -Exe $googet.Exe -Root $root)
            $result.Failed = @($Packages | Where-Object { $after -notcontains $_ })
            if ($code -ne 0 -and -not $result.Failed.Count) {
                Write-Warning "game-packages: googet install exited with $code"
                $result.Failed = @($targets)
            }
        }
        $result.Installed = @($missing | Where-Object { $result.Failed -notcontains $_ })
        $result.Current = @($Packages | Where-Object { $missing -notcontains $_ -and $result.Failed -notcontains $_ })
    }
    catch {
        Write-Warning "game-packages: $($_.Exception.Message)"
        $result.Failed = @($Packages)
        $result.Installed = @()
        $result.Current = @()
    }
    foreach ($name in $result.Failed) { Write-Warning "game-packages: $name is not installed" }
    return $result
}

#--- games profile (standalone) ---------------------------------------------
# The same rules as lib/select-games.awk, which the Arch and Fedora scripts
# share. Pure: a $PreferPattern match ranks first, then GOG, then Steam, then
# any other source.
function Get-GameSourceRank {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$PreferPattern = ''
    )
    if ($PreferPattern -and $Name -match $PreferPattern) { return -1 }
    if ($Name -match '(^|-)gog(-|$)') { return 0 }
    if ($Name -match '(^|-)steam(-|$)') { return 1 }
    return 2
}

# Pure: the name without a trailing source, so wreckfest-gog and
# wreckfest-steam are recognized as one game.
function Get-GameKey {
    param([Parameter(Mandatory = $true)][string]$Name)
    return ($Name -replace '-(gog|steam|archiveorg|revoltio|hib)$', '')
}

# Pure: what the games profile installs. $Packages are objects with Name,
# Size (bytes, estimated installed), Provides, Conflicts and Depends (names;
# Replaces counts as a conflict). Installed candidates are kept; alternatives
# of one game (declared conflicts or provides, or the same name with another
# source) resolve to the best-ranked source ($PreferPattern, then GOG, Steam,
# others; Get-GameSourceRank); a candidate conflicting with an
# installed package is skipped; one depending on something only a skipped
# candidate provides is skipped too; and the largest are dropped until at
# least $ReservePercent of $Total stays free. A package without a known size
# (Size below 0) is skipped rather than counted as free. Install is in
# dependency order, each with Needs: the new packages it depends on.
function Select-GamePackage {
    param(
        [AllowEmptyCollection()][object[]]$Packages = @(),
        [AllowEmptyCollection()][string[]]$Installed = @(),
        # Installed packages' own specs (Name, Provides, Conflicts), from
        # `googet installed -format=json`; the catalog entry, or the bare
        # name, stands in for any missing here.
        [AllowEmptyCollection()][object[]]$InstalledSpecs = @(),
        [Parameter(Mandatory = $true)][double]$Available,
        [Parameter(Mandatory = $true)][double]$Total,
        [Parameter(Mandatory = $true)][double]$ReservePercent,
        [string]$ExcludePattern = '',
        # Whole names that win over every other source of their game.
        [string]$PreferPattern = '',
        # Whole names (also preferred) that replace an installed alternative
        # instead of deferring to it: Replace lists those, and the Install
        # entry's Replaces what it removes first. If the replacement is
        # dropped (space, dependencies), the installed one stays.
        [string]$SwapPattern = '',
        # The size split: a package of $SplitBytes or more is big, and so are
        # its alternatives and whatever needs something only big packages
        # provide (DLC, engines), as is a <game>-dlcN named after a big <game>
        # (.goo packages declare no dependencies). $Side 'small' leaves the big ones out, 'big'
        # takes only them; '' (or $SplitBytes 0) selects everything.
        [double]$SplitBytes = 0,
        [ValidateSet('', 'small', 'big')][string]$Side = ''
    )
    $byName = [ordered]@{}
    foreach ($p in $Packages) {
        if ($byName.Contains($p.Name)) { continue }
        $byName[$p.Name] = [pscustomobject]@{
            Name      = [string]$p.Name
            Size      = [double]$p.Size
            Provides  = @(@($p.Name) + @($p.Provides) | Where-Object { $_ })
            Conflicts = @($p.Conflicts | Where-Object { $_ })
            Depends   = @($p.Depends | Where-Object { $_ })
        }
    }
    # .goo packages declare no dependencies: a <game>-dlcN needs its <game>
    # when the catalog has it, so DLC never installs without its game.
    foreach ($p in $byName.Values) {
        if (-not $p.Depends.Count -and $p.Name -match '^(.+)-dlc\d+$' -and $byName.Contains($Matches[1])) { $p.Depends = @($Matches[1]) }
    }
    $test = { param($a, $b) @($a | Where-Object { $b -contains $_ }).Count -gt 0 }
    $alternatives = {
        param($a, $b)
        $key = Get-GameKey -Name $a.Name
        ($key -ne $a.Name -and $key -eq (Get-GameKey -Name $b.Name)) -or
            (& $test $a.Conflicts $b.Provides) -or (& $test $b.Conflicts $a.Provides)
    }
    $eligible = @($byName.Values | Where-Object { -not ($ExcludePattern -and $_.Name -match $ExcludePattern) })
    $isBig = @{}
    if ($SplitBytes -gt 0) {
        foreach ($p in $eligible) { if ($p.Size -ge $SplitBytes) { $isBig[$p.Name] = $true } }
        do {
            $changed = $false
            foreach ($p in $eligible) {
                if ($isBig.ContainsKey($p.Name)) { continue }
                $big = @($eligible | Where-Object { $isBig.ContainsKey($_.Name) -and (& $alternatives $p $_) }).Count -gt 0
                if (-not $big -and $p.Name -match '^(.+)-dlc\d+$') { $big = $isBig.ContainsKey($Matches[1]) }
                if (-not $big) {
                    foreach ($d in $p.Depends) {
                        $providers = @($eligible | Where-Object { $_.Name -ne $p.Name -and $_.Provides -contains $d })
                        if ($providers.Count -and -not @($providers | Where-Object { -not $isBig.ContainsKey($_.Name) }).Count) { $big = $true; break }
                    }
                }
                if ($big) { $isBig[$p.Name] = $true; $changed = $true }
            }
        } while ($changed)
    }
    $candidates = @($eligible | Where-Object { $Side -eq '' -or (($Side -eq 'big') -eq $isBig.ContainsKey($_.Name)) })
    $candidateNames = @($candidates | ForEach-Object { $_.Name })
    $chosen = [ordered]@{}
    foreach ($c in $candidates) { if ($Installed -contains $c.Name) { $chosen[$c.Name] = $c } }
    $installedPackages = @(foreach ($name in $Installed) {
        $spec = @($InstalledSpecs | Where-Object { $_.Name -eq $name })[0]
        if ($spec) {
            [pscustomobject]@{ Name = $name; Provides = @(@($name) + @($spec.Provides) | Where-Object { $_ }); Conflicts = @($spec.Conflicts | Where-Object { $_ }) }
        }
        elseif ($byName.Contains($name)) { $byName[$name] }
        else { [pscustomobject]@{ Name = $name; Provides = @($name); Conflicts = @() } }
    })
    $isAlternative = {
        param($c, $i)
        $key = Get-GameKey -Name $c.Name
        (& $test $c.Conflicts $i.Provides) -or (& $test $i.Conflicts $c.Provides) -or
            ($key -ne $c.Name -and $key -eq (Get-GameKey -Name $i.Name))
    }
    $replaced = [ordered]@{}
    if ($SwapPattern) {
        foreach ($c in $candidates) {
            if ($Installed -contains $c.Name -or $c.Name -notmatch $SwapPattern) { continue }
            foreach ($i in $installedPackages) {
                if ($i.Name -ne $c.Name -and (& $isAlternative $c $i)) { $replaced[$i.Name] = $c.Name; $chosen.Remove($i.Name) }
            }
        }
        # Their add-ons (DLC) go with them: an installed package needing
        # something only replaced packages provide (by its catalog entry) and
        # their replacement does not, or a <game>-dlcN named after a replaced
        # <game> (.goo packages declare no dependencies).
        do {
            $changed = $false
            foreach ($i in $installedPackages) {
                if ($replaced.Contains($i.Name)) { continue }
                $owner = $null
                if ($i.Name -match '^(.+)-dlc\d+$' -and $replaced.Contains($Matches[1])) { $owner = [string]$replaced[$Matches[1]] }
                elseif ($byName.Contains($i.Name)) {
                    foreach ($d in $byName[$i.Name].Depends) {
                        $owners = @($installedPackages | Where-Object { $_.Name -ne $i.Name -and $_.Provides -contains $d })
                        if (-not $owners.Count -or @($owners | Where-Object { -not $replaced.Contains($_.Name) }).Count) { continue }
                        $by = [string]$replaced[$owners[0].Name]
                        if ($byName[$by].Provides -notcontains $d) { $owner = $by; break }
                    }
                }
                if ($owner) { $replaced[$i.Name] = $owner; $chosen.Remove($i.Name); $changed = $true }
            }
        } while ($changed)
    }
    $rank = @{}
    foreach ($c in $candidates) { $rank[$c.Name] = Get-GameSourceRank -Name $c.Name -PreferPattern $PreferPattern }
    $order = @($candidates | Where-Object { $Installed -notcontains $_.Name } |
        Sort-Object -Property @{ Expression = { $rank[$_.Name] } }, @{ Expression = { $_.Name } })
    $reasons = [ordered]@{}
    $fresh = [ordered]@{}
    $cKey = $null
    foreach ($c in $order) {
        $why = $null
        if ($c.Size -lt 0) { $why = 'download size unknown, so it cannot be budgeted' }
        $cKey = Get-GameKey -Name $c.Name
        foreach ($i in $installedPackages) {
            if ($why) { break }
            if ($replaced.Contains($i.Name)) { continue }
            if ((& $test $c.Conflicts $i.Provides) -or (& $test $i.Conflicts $c.Provides)) { $why = "conflicts with installed $($i.Name)"; break }
            if ($cKey -ne $c.Name -and $cKey -eq (Get-GameKey -Name $i.Name)) { $why = "alternative to installed $($i.Name)"; break }
        }
        if (-not $why) {
            foreach ($o in @($chosen.Values)) { if (& $alternatives $c $o) { $why = "alternative to $($o.Name)"; break } }
        }
        if ($why) { $reasons[$c.Name] = $why; continue }
        $chosen[$c.Name] = $c
        $fresh[$c.Name] = $c
    }
    $closeDeps = {
        do {
            $changed = $false
            foreach ($n in @($fresh.Keys)) {
                foreach ($d in $fresh[$n].Depends) {
                    $ok = @($chosen.Values | Where-Object { $_.Provides -contains $d }).Count -or
                        @($installedPackages | Where-Object { $_.Provides -contains $d }).Count -or
                        -not @($candidates | Where-Object { $_.Provides -contains $d }).Count
                    if ($ok) { continue }
                    $reasons[$n] = "needs $d, which is not selected"
                    $fresh.Remove($n); $chosen.Remove($n); $changed = $true
                    break
                }
            }
        } while ($changed)
    }
    & $closeDeps
    # An installed package whose replacement was dropped stays: keep it again
    # and drop new packages that are alternatives of it.
    $restoreReplaced = {
        do {
            $changed = $false
            foreach ($old in @($replaced.Keys)) {
                if ($fresh.Contains($replaced[$old])) { continue }
                $replaced.Remove($old)
                if ($candidateNames -contains $old) { $chosen[$old] = $byName[$old] }
                $i = @($installedPackages | Where-Object { $_.Name -eq $old })[0]
                foreach ($n in @($fresh.Keys)) {
                    if (& $isAlternative $fresh[$n] $i) {
                        $reasons[$n] = "alternative to installed $old"
                        $fresh.Remove($n); $chosen.Remove($n); $changed = $true
                    }
                }
            }
            if ($changed) { & $closeDeps }
        } while ($changed)
    }
    & $restoreReplaced
    $reserve = $Total * $ReservePercent / 100
    $need = { [double](($fresh.Values | Measure-Object -Property Size -Sum).Sum) }
    while ($fresh.Count -and ($Available - (& $need)) -lt $reserve) {
        $big = @($fresh.Values | Sort-Object -Property Size -Descending)[0]
        $reasons[$big.Name] = "would leave less than $ReservePercent% of the disk free"
        $fresh.Remove($big.Name); $chosen.Remove($big.Name)
        & $closeDeps
        & $restoreReplaced
    }
    $install = [System.Collections.Generic.List[object]]::new()
    $done = @{}
    while ($done.Count -lt $fresh.Count) {
        $progress = $false
        foreach ($c in $order) {
            if (-not $fresh.Contains($c.Name) -or $done.ContainsKey($c.Name)) { continue }
            $needs = @($fresh.Values | Where-Object { $_.Name -ne $c.Name -and (& $test $c.Depends $_.Provides) } | ForEach-Object { $_.Name })
            if (@($needs | Where-Object { -not $done.ContainsKey($_) }).Count) { continue }
            $replaces = @($replaced.Keys | Where-Object { $replaced[$_] -eq $c.Name })
            $install.Add([pscustomobject]@{ Name = $c.Name; Size = $c.Size; Needs = $needs; Replaces = $replaces })
            $done[$c.Name] = $true; $progress = $true
        }
        if (-not $progress) {
            foreach ($c in $order) {
                if ($fresh.Contains($c.Name) -and -not $done.ContainsKey($c.Name)) {
                    $replaces = @($replaced.Keys | Where-Object { $replaced[$_] -eq $c.Name })
                    $install.Add([pscustomobject]@{ Name = $c.Name; Size = $c.Size; Needs = @(); Replaces = $replaces }); $done[$c.Name] = $true
                }
            }
        }
    }
    return [pscustomobject]@{
        Keep    = @($candidateNames | Where-Object { $Installed -contains $_ -and -not $replaced.Contains($_) })
        Replace = @(foreach ($old in $replaced.Keys) { [pscustomobject]@{ Name = $old; By = $replaced[$old] } })
        Install = @($install)
        Skip    = @(foreach ($c in $order) { if ($reasons.Contains($c.Name)) { [pscustomobject]@{ Name = $c.Name; Reason = $reasons[$c.Name] } } })
        Need    = & $need
        Reserve = $reserve
    }
}

# Pure: googet's installable architectures for the machine, best first
# (system.InstallableArchs in googet).
function Get-GooGetArchPreference {
    param([string]$Architecture = (Get-NativeProcessorArchitecture))
    if ($Architecture -eq 'ARM64') { return @('arm64', 'x86_64', 'x86_32', 'noarch') }
    if ($Architecture -eq 'x86') { return @('x86_32', 'noarch') }
    return @('x86_64', 'x86_32', 'noarch')
}

# Pure: googet's version order (goolib.Compare): "major.minor.patch@release",
# a version with fewer than three parts filled from the left with zeros, then
# the release number. Returns -1, 0 or 1.
function Compare-GooGetVersion {
    param([AllowEmptyString()][string]$Left = '', [AllowEmptyString()][string]$Right = '')
    $parse = {
        param($v)
        $halves = @($v -split '@', 2)
        $release = if ($halves.Count -gt 1) { $halves[1] } else { '0' }
        $semver = ($halves[0] -split '[+-]', 2)[0]
        $parts = @($semver -split '\.', 3)
        $nums = @([decimal]0, [decimal]0, [decimal]0)
        for ($k = 0; $k -lt $parts.Count; $k++) {
            $n = [decimal]0
            [void][decimal]::TryParse($parts[$k], [ref]$n)
            $nums[$k + 3 - $parts.Count] = $n
        }
        $r = [decimal]0
        [void][decimal]::TryParse([string]$release, [ref]$r)
        return @($nums + $r)
    }
    $a = & $parse $Left
    $b = & $parse $Right
    for ($k = 0; $k -lt 4; $k++) {
        if ($a[$k] -gt $b[$k]) { return 1 }
        if ($a[$k] -lt $b[$k]) { return -1 }
    }
    return 0
}

# Pure: one index entry per package name, the one googet would install
# (client.FindRepoLatest): the newest version, then the best architecture;
# entries for architectures this machine cannot install are dropped.
function Select-GooGetIndexEntry {
    param([AllowEmptyCollection()][object[]]$Index = @(), [Parameter(Mandatory = $true)][string[]]$Archs)
    $best = [ordered]@{}
    foreach ($entry in $Index) {
        $spec = $entry.PackageSpec
        $rank = [Array]::IndexOf($Archs, [string]$spec.Arch)
        if ($rank -lt 0) { continue }
        $name = [string]$spec.Name
        if ($best.Contains($name)) {
            $cmp = Compare-GooGetVersion -Left ([string]$spec.Version) -Right ([string]$best[$name].Entry.PackageSpec.Version)
            if ($cmp -lt 0 -or ($cmp -eq 0 -and $rank -ge $best[$name].Rank)) { continue }
        }
        $best[$name] = [pscustomobject]@{ Rank = $rank; Entry = $entry }
    }
    return @($best.Values | ForEach-Object { $_.Entry })
}

# The repo's packages for this machine as Select-GamePackage input. Sizes are
# HEAD Content-Length of each .goo times $GamesSizeFactor (two tries); -1 when
# unknown, which Select-GamePackage skips.
function Get-GamePackageCatalog {
    $index = @(Invoke-RestMethod -Uri "$GooGetRepoUrl/index" -UseBasicParsing -TimeoutSec 30)
    if ($index.Count -eq 1 -and $index[0] -is [array]) { $index = @($index[0]) }
    $base = $GooGetRepoUrl.Substring(0, $GooGetRepoUrl.LastIndexOf('/') + 1)
    foreach ($entry in (Select-GooGetIndexEntry -Index $index -Archs (Get-GooGetArchPreference))) {
        $spec = $entry.PackageSpec
        $size = -1
        foreach ($try in 1..2) {
            try {
                $head = Invoke-WebRequest -Uri ($base + $entry.Source) -Method Head -UseBasicParsing -TimeoutSec 30
                $length = [double]0
                if ([double]::TryParse([string](@($head.Headers['Content-Length'])[0]), [ref]$length) -and $length -gt 0) {
                    $size = $length * $GamesSizeFactor
                    break
                }
            }
            catch { Write-Verbose "games: no size for $($spec.Name) (try $try): $($_.Exception.Message)" }
        }
        $deps = @()
        if ($spec.PkgDependencies) { $deps = @($spec.PkgDependencies.PSObject.Properties | ForEach-Object { $_.Name }) }
        [pscustomobject]@{
            Name      = [string]$spec.Name
            Size      = $size
            Provides  = @($spec.Provides | ForEach-Object { ([string]$_ -split '=')[0] })
            Conflicts = @(@($spec.Conflicts) + @($spec.Replaces) | Where-Object { $_ } | ForEach-Object { ([string]$_ -split '=')[0] })
            Depends   = $deps
        }
    }
}

# Free and total bytes of the drive holding Program Files, where game
# packages install (<ProgramFiles>\Games\<dir>).
function Get-GameDrive {
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($env:ProgramFiles))
    return [pscustomobject]@{ Name = $drive.Name; Available = [double]$drive.AvailableFreeSpace; Total = [double]$drive.TotalSize }
}

function Format-GameSize {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return '{0:N1} TB' -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    return '{0:N0} MB' -f ($Bytes / 1MB)
}

# Installed packages' own specs (Name, Provides, Conflicts with Replaces), from
# `googet installed -format=json`; empty when googet cannot report them, and
# Select-GamePackage then falls back to the catalog.
function Get-GooGetInstalledSpec {
    param([Parameter(Mandatory = $true)][string]$Exe, [Parameter(Mandatory = $true)][string]$Root)
    try {
        $json = (Invoke-GooGetCommand -Exe $Exe -Root $Root -Arguments @('installed', '-format=json') 2>$null) -join "`n"
        if ($LASTEXITCODE -ne 0 -or -not $json.Trim()) { return @() }
        foreach ($state in @($json | ConvertFrom-Json | ForEach-Object { $_ })) {
            $spec = $state.PackageSpec
            if (-not $spec) { continue }
            [pscustomobject]@{
                Name      = [string]$spec.Name
                Provides  = @($spec.Provides | Where-Object { $_ } | ForEach-Object { ([string]$_ -split '=')[0] })
                Conflicts = @(@($spec.Conflicts) + @($spec.Replaces) | Where-Object { $_ } | ForEach-Object { ([string]$_ -split '=')[0] })
            }
        }
    }
    catch {
        Write-Verbose "games: googet installed -format=json: $($_.Exception.Message)"
        return @()
    }
}

# Selects the games against the live repo (or a catalog already read), the
# installed set and the drive as they are now.
function Get-GameSelection {
    param([Parameter(Mandatory = $true)]$GooGet, [object[]]$Catalog)
    $root = Get-GooGetRoot
    $installed = @(Get-GooGetInstalledPackage -Exe $GooGet.Exe -Root $root)
    $installedSpecs = @(Get-GooGetInstalledSpec -Exe $GooGet.Exe -Root $root)
    if (-not $Catalog) { $Catalog = @(Get-GamePackageCatalog) }
    if (-not $Catalog.Count) { throw "$GooGetRepoUrl lists no packages for this machine" }
    $drive = Get-GameDrive
    $selection = Select-GamePackage -Packages $Catalog -Installed $installed -InstalledSpecs $installedSpecs `
        -Available $drive.Available -Total $drive.Total -ReservePercent $GamesReservePercent -ExcludePattern $GamesExcludePattern -PreferPattern $GamesPreferPattern -SwapPattern $GamesSwapPattern `
        -SplitBytes $GamesSplitBytes -Side $(if ($WorkstationProfile -eq 'big-games') { 'big' } else { 'small' })
    $selection | Add-Member -NotePropertyName Drive -NotePropertyValue $drive
    $selection | Add-Member -NotePropertyName Catalog -NotePropertyValue $Catalog
    return $selection
}

function Write-GameSpace {
    param([Parameter(Mandatory = $true)]$Selection)
    Write-Note ("{0} to install (estimated), {1} free of {2} on {3}; {4} ({5}%) stays free" -f
        (Format-GameSize $Selection.Need), (Format-GameSize $Selection.Drive.Available), (Format-GameSize $Selection.Drive.Total),
        $Selection.Drive.Name, (Format-GameSize $Selection.Reserve), $GamesReservePercent)
}

# One googet install from the game-packages repo only (-sources overrides the
# other .repo files, so another repo cannot supply a package selection did not
# measure), followed by clearing the downloads: this package's cached .goo,
# and with `googet clean` anything left by a failed attempt. Returns whether
# googet exited 0 and the package is installed.
function Invoke-GameInstall {
    param([Parameter(Mandatory = $true)]$GooGet, [Parameter(Mandatory = $true)][string]$Name)
    $root = Get-GooGetRoot
    $ok = $false
    try {
        Invoke-GooGetCommand -Exe $GooGet.Exe -Root $root -Arguments @('-noconfirm', 'install', '-sources', $GooGetRepoUrl, $Name) | Out-Host
        $code = $LASTEXITCODE
        $ok = $code -eq 0 -and @(Get-GooGetInstalledPackage -Exe $GooGet.Exe -Root $root) -contains $Name
        if (-not $ok) { Write-Warning "games: $Name is not installed or updated (googet exited with $code)" }
    }
    finally {
        Invoke-GooGetCommand -Exe $GooGet.Exe -Root $root -Arguments @('clean', "-packages=$Name") | Out-Null
        if (-not $ok) { Invoke-GooGetCommand -Exe $GooGet.Exe -Root $root -Arguments @('clean') | Out-Null }
    }
    return $ok
}

# googet remove <Name>: $true once it is no longer installed.
function Invoke-GameRemove {
    param([Parameter(Mandatory = $true)]$GooGet, [Parameter(Mandatory = $true)][string]$Name)
    $root = Get-GooGetRoot
    try {
        Invoke-GooGetCommand -Exe $GooGet.Exe -Root $root -Arguments @('-noconfirm', 'remove', $Name) | Out-Host
        $code = $LASTEXITCODE
        $ok = @(Get-GooGetInstalledPackage -Exe $GooGet.Exe -Root $root) -notcontains $Name
        if (-not $ok) { Write-Warning "games: $Name is still installed (googet remove exited with $code)" }
    }
    finally {
        Invoke-GooGetCommand -Exe $GooGet.Exe -Root $root -Arguments @('clean') | Out-Null
    }
    return $ok
}

# Each game installs on its own, so a failure costs only that game (and the
# games needing it, which are skipped rather than letting googet pick another
# alternative). Its cached .goo is cleared afterwards, so the drive does not
# hold every game twice; `googet remove` downloads it again when it needs it.
# Stops when the repo stops answering.
function Install-GameSet {
    param([Parameter(Mandatory = $true)]$GooGet, [Parameter(Mandatory = $true)]$Selection)
    $failed = @()
    foreach ($game in $Selection.Install) {
        $missingNeed = @($game.Needs | Where-Object { $failed -contains $_ })
        if ($missingNeed.Count) {
            Write-Warning "games: $($game.Name) skipped; it needs $($missingNeed -join ', '), which failed"
            $failed += $game.Name
            continue
        }
        $old = @($game.Replaces | Where-Object { $_ })
        if ($old.Count) {
            Write-Note "games: replacing $($old -join ', ') with $($game.Name)"
            $removed = @($old | Where-Object { Invoke-GameRemove -GooGet $GooGet -Name $_ })
            if ($removed.Count -ne $old.Count) {
                Write-Warning "games: $($game.Name) not installed; $(@($old | Where-Object { $removed -notcontains $_ }) -join ', '), which it replaces, could not be removed"
                $failed += $game.Name
                continue
            }
        }
        Write-Note "games: googet install $($game.Name) (~$(Format-GameSize $game.Size))"
        if (-not (Invoke-GameInstall -GooGet $GooGet -Name $game.Name)) {
            $failed += $game.Name
            if (-not (Test-GooGetRepoReachable)) {
                Write-Warning "games: $GooGetRepoUrl stopped answering; the rest of the selection is not installed"
                $done = $false
                foreach ($rest in $Selection.Install) {
                    if ($rest.Name -eq $game.Name) { $done = $true; continue }
                    if ($done -and $failed -notcontains $rest.Name) { $failed += $rest.Name }
                }
                break
            }
        }
    }
    return $failed
}

function Write-GameRepoSetupPlan {
    Write-Note 'Standalone: nothing from the core or full profiles is installed or configured.'
    Write-Note "GooGet: $GooGetReleaseRepo $GooGetReleaseTag release zip for this architecture (SHA-256 pinned; skipped when present and -NoUpgrade)"
    Write-Note "    into %ProgramData%\GooGet; googet.conf allowunsafeurl: true; repo $GooGetRepoName -> $GooGetRepoUrl"
}

function Write-GameRepoProfilePlan {
    Write-Step 'Plan (offline; nothing is queried or changed)'
    Write-GameRepoSetupPlan
    Write-Note 'No games: install from the repo by hand with googet install <package>'
    Write-DesktopGamesPlan
}

function Write-GameProfilePlan {
    Write-Step 'Plan (offline; nothing is queried or changed)'
    Write-GameRepoSetupPlan
    Write-Note "Games: every package in $GooGetRepoUrl for this machine except $GamesExcludePattern"
    $gib = [int]($GamesSplitBytes / 1GB)
    if ($WorkstationProfile -eq 'big-games') { Write-Note "    of $gib GiB or more installed, estimated (-Profile games has the rest)," }
    else { Write-Note "    under $gib GiB installed, estimated (-Profile big-games has the larger ones)," }
    Write-Note "    one source per game (installed first, then $GamesPreferPattern, GOG, Steam, other sources; $GamesSwapPattern"
    Write-Note '    replaces an installed alternative), dropping the largest until at'
    Write-Note "    least $GamesReservePercent% of the Program Files drive stays free (size: .goo download x $GamesSizeFactor);"
    Write-Note '    installed games updated first; one googet install per game from that repo only (-sources),'
    Write-Note '    its cached .goo cleared afterwards; stops while enthoo is unreachable'
    Write-Note "Steam client from WinGet: $($GamesWingetPackages -join ', ') (installed if missing, otherwise upgraded unless -NoUpgrade)"
    Write-Note "From the repo besides the games: $($GamesGooGetHelpers -join ', ') (Goldberg player name = host name; installed if missing, otherwise updated unless -NoUpgrade)"
    Write-DesktopGamesPlan
}

# GooGet and its repo configuration, shared by the games, big-games and games-repo
# checks. Returns the googet install, or $null.
function Invoke-GameRepoCheck {
    Write-Step 'GooGet'
    $googet = Get-GooGetInstall
    $current = $false
    try { $current = Test-GooGetReleaseCurrent -Install $googet -Release (Get-GooGetRelease) } catch { Write-Note "GooGet: $($_.Exception.Message)" }
    $detail = if (-not $googet) { 'not installed' } elseif ($current) { "$($googet.Version) ($($googet.Repo) $($googet.Tag))" } else { "$(if ($googet.Version) { $googet.Version } else { 'unknown version' }); replaced by $GooGetReleaseRepo $GooGetReleaseTag on apply" }
    Write-State $current 'googet.exe' $detail
    $drift = @(Get-GooGetConfigurationDrift)
    Write-State ($drift.Count -eq 0) "GooGet configuration ($GooGetRepoName repo)" $(if ($drift.Count) { 'missing ' + ($drift -join ', ') } else { '' })
    return $googet
}

function Invoke-GameProfileCheck {
    $googet = Invoke-GameRepoCheck
    Write-Step 'Games'
    if (-not $googet) { Write-Note 'NOTE    games: not queried; googet is not installed'; return }
    if (-not (Test-GooGetRepoReachable)) { Write-Note "NOTE    games: not queried; $GooGetRepoUrl is unreachable"; return }
    try { $selection = Get-GameSelection -GooGet $googet }
    catch { Write-Note "NOTE    games: not queried ($($_.Exception.Message))"; return }
    foreach ($name in $selection.Keep) { Write-State $true "game $name" }
    foreach ($r in $selection.Replace) { Write-State $false "game $($r.Name)" "installed; $($r.By) replaces it" }
    foreach ($game in $selection.Install) { Write-State $false "game $($game.Name)" 'not installed' }
    $installed = @(Get-GooGetInstalledPackage -Exe $googet.Exe -Root (Get-GooGetRoot))
    foreach ($name in $GamesGooGetHelpers) { Write-State ($installed -contains $name) "game helper $name" 'not installed' }
    foreach ($skip in $selection.Skip) { Write-Note "NOTE    game $($skip.Name): skipped, $($skip.Reason)" }
    Write-GameSpace -Selection $selection
}

function Invoke-GameSteamCheck {
    Write-Step 'Steam client'
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { Write-Note 'NOTE    Steam client: not queried; winget not found'; return }
    $inventory = @(Get-WingetInventory)
    foreach ($id in $GamesWingetPackages) { Write-State ($inventory -contains $id) $id $(if ($inventory -contains $id) { '' } else { 'not installed' }) }
}

# The setup shared by the games, big-games and games-repo profiles: GooGet and its
# game-packages repo. Returns the googet install; throws when googet is
# unusable.
function Invoke-GameRepoSetup {
    param([switch]$NoUpgrade)
    Write-Step "GooGet ($GooGetReleaseRepo $GooGetReleaseTag) and the game-packages repo"
    $googetResult = Invoke-GooGetStep -NoUpgrade:$NoUpgrade
    Write-Note "GooGet: $googetResult"
    # A failed step can mean Initialize-GooGetRoot rejected the existing root;
    # its googet.exe must then not run elevated.
    if ($googetResult -eq 'failed') { throw 'GooGet setup failed; not running googet (see the warning above)' }
    $googet = Get-GooGetInstall
    if (-not $googet) { throw "googet is not installed ($googetResult)" }
    return [pscustomobject]@{ GooGet = $googet }
}

# The Steam client for the games and big-games profiles. Returns the WinGet
# result, or $null when winget is missing (Steam is then skipped, not failed).
function Invoke-GameSteamStep {
    param([switch]$NoUpgrade)
    Write-Step "Steam client (WinGet: $($GamesWingetPackages -join ', '))"
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Warning 'winget not found; the Steam client is skipped. Install/update "App Installer" from the Microsoft Store, then re-run.'
        return $null
    }
    return Invoke-WingetPackageSet -InstalledIds (Get-WingetInventory) -DesiredIds $GamesWingetPackages `
        -LegacyIds @() -HostIds @() -NoUpgrade:$NoUpgrade
}

function Invoke-GameProfile {
    param([switch]$NoUpgrade)
    $result = [pscustomobject]@{ Failed = @(); Installed = 0; Kept = 0; Skipped = 0; Steam = $null }
    $setup = Invoke-GameRepoSetup -NoUpgrade:$NoUpgrade
    $result.Steam = Invoke-GameSteamStep -NoUpgrade:$NoUpgrade
    $googet = $setup.GooGet
    if (-not (Test-GooGetRepoReachable)) { throw "$GooGetRepoUrl is unreachable; the games profile installs only from the LAN game-packages repo" }
    Write-Step 'Selecting games'
    $selection = Get-GameSelection -GooGet $googet
    $updateFailed = @()
    if (-not $NoUpgrade -and $selection.Keep.Count) {
        Write-Step "Updating installed games ($($selection.Keep.Count))"
        foreach ($name in $selection.Keep) {
            if (-not (Invoke-GameInstall -GooGet $googet -Name $name)) { $updateFailed += $name }
        }
        # Updates change both the free space and the installed set.
        $selection = Get-GameSelection -GooGet $googet -Catalog $selection.Catalog
    }
    Write-Note "$($selection.Keep.Count) installed, $($selection.Install.Count) to install, $($selection.Skip.Count) skipped"
    foreach ($r in $selection.Replace) { Write-Note "replacing $($r.Name) with $($r.By)" }
    Write-GameSpace -Selection $selection
    foreach ($skip in $selection.Skip) { Write-Note "skipped $($skip.Name): $($skip.Reason)" }
    $installFailed = @()
    if ($selection.Install.Count) {
        Write-Step "Installing $($selection.Install.Count) game(s)"
        $installFailed = @(Install-GameSet -GooGet $googet -Selection $selection)
    }
    $helperFailed = @()
    $installedNow = @(Get-GooGetInstalledPackage -Exe $googet.Exe -Root (Get-GooGetRoot))
    foreach ($name in $GamesGooGetHelpers) {
        if ($NoUpgrade -and $installedNow -contains $name) { continue }
        Write-Note "games: googet install $name (helper)"
        if (-not (Invoke-GameInstall -GooGet $googet -Name $name)) { $helperFailed += $name }
    }
    $result.Failed = @($updateFailed) + @($installFailed) + @($helperFailed)
    $result.Installed = $selection.Install.Count - $installFailed.Count
    $result.Kept = $selection.Keep.Count
    $result.Skipped = $selection.Skip.Count
    return $result
}

#--- Desktop Games folder ----------------------------------------------------
# $true when the shortcut base name $Name matches an -Include pattern and no
# -Exclude or $DesktopGamesExcludePatterns pattern (case-insensitive -like).
function Test-DesktopGameShortcutName {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string[]]$Include = @('*'),
        [string[]]$Exclude = @()
    )
    foreach ($pattern in @($Exclude) + @($DesktopGamesExcludePatterns)) {
        if ($pattern -and $Name -like $pattern) { return $false }
    }
    foreach ($pattern in @($Include)) {
        if ($pattern -and $Name -like $pattern) { return $true }
    }
    return $false
}

# The Start menu Programs trees searched, all users first.
function Get-DesktopGameProgramRoot {
    $roots = @()
    foreach ($folder in @('CommonPrograms', 'Programs')) {
        $path = [Environment]::GetFolderPath($folder)
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path -PathType Container)) { $roots += $path }
    }
    return $roots
}

function Get-DesktopGamesFolderPath {
    $desktop = [Environment]::GetFolderPath('Desktop')
    if ([string]::IsNullOrWhiteSpace($desktop)) { return $null }
    return Join-Path $desktop $DesktopGamesFolderName
}

# The shortcuts the Games folder should hold: [pscustomobject]@{ Name =
# '<leaf>.lnk'; Source = <full path> }, one per leaf name (first found wins):
# every shortcut under a "Games (*)" folder of each root, then the first
# match per $Patterns entry (an ordered map of @{ Include; Exclude }).
function Get-DesktopGameShortcut {
    param(
        [string[]]$ProgramRoots = @(),
        [System.Collections.IDictionary]$Patterns = $DesktopGamesWingetShortcuts
    )
    $desired = New-Object System.Collections.ArrayList
    $names = @{}
    $add = {
        param($file)
        if ($names.ContainsKey($file.Name.ToLowerInvariant())) { return }
        $names[$file.Name.ToLowerInvariant()] = $true
        [void]$desired.Add([pscustomobject]@{ Name = $file.Name; Source = $file.FullName })
    }
    $trees = @{}
    foreach ($root in @($ProgramRoots)) {
        if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        $trees[$root] = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.lnk' } | Sort-Object FullName)
        foreach ($menu in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like $DesktopGamesMenuPattern } | Sort-Object Name)) {
            $prefix = $menu.FullName.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
            foreach ($file in @($trees[$root] | Where-Object { $_.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })) {
                if (Test-DesktopGameShortcutName -Name $file.BaseName) { & $add $file }
            }
        }
    }
    foreach ($id in @($Patterns.Keys)) {
        $entry = $Patterns[$id]
        $match = $null
        foreach ($root in @($ProgramRoots)) {
            if (-not $trees.ContainsKey($root)) { continue }
            $match = @($trees[$root] | Where-Object { Test-DesktopGameShortcutName -Name $_.BaseName -Include $entry.Include -Exclude $entry.Exclude }) | Select-Object -First 1
            if ($match) { break }
        }
        if ($match) { & $add $match }
    }
    return @($desired)
}

function Read-DesktopGamesMarker {
    param([Parameter(Mandatory = $true)][string]$Folder)
    $marker = Join-Path $Folder $DesktopGamesMarkerName
    if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) { return @() }
    return @([IO.File]::ReadAllLines($marker) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Test-SameFileContent {
    param([string]$Left, [string]$Right)
    if (-not (Test-Path -LiteralPath $Left -PathType Leaf) -or -not (Test-Path -LiteralPath $Right -PathType Leaf)) { return $false }
    $a = [IO.File]::ReadAllBytes($Left)
    $b = [IO.File]::ReadAllBytes($Right)
    if ($a.Length -ne $b.Length) { return $false }
    for ($i = 0; $i -lt $a.Length; $i++) { if ($a[$i] -ne $b[$i]) { return $false } }
    return $true
}

# What reconciling $Folder with $Desired takes. Add: missing copies; Update:
# copies this script made whose source changed; Remove: copies this script
# made whose game is gone; Current: up to date (an identical copy the user
# made is adopted); Kept: a different item of the same name that the user
# owns, left alone. Managed is the marker content afterwards.
function Get-DesktopGamesPlan {
    param(
        [object[]]$Desired = @(),
        [Parameter(Mandatory = $true)][string]$Folder,
        [string[]]$Managed = @()
    )
    $plan = [pscustomobject]@{ Add = @(); Update = @(); Remove = @(); Current = @(); Kept = @(); Managed = @() }
    $managedSet = @{}
    foreach ($name in @($Managed)) { if ($name) { $managedSet[$name.ToLowerInvariant()] = $true } }
    $wanted = @{}
    foreach ($item in @($Desired)) {
        $wanted[$item.Name.ToLowerInvariant()] = $true
        $target = Join-Path $Folder $item.Name
        $isManaged = $managedSet.ContainsKey($item.Name.ToLowerInvariant())
        if (-not (Test-Path -LiteralPath $target)) { $plan.Add += $item; $plan.Managed += $item.Name }
        elseif (Test-SameFileContent -Left $item.Source -Right $target) { $plan.Current += $item; $plan.Managed += $item.Name }
        elseif ($isManaged) { $plan.Update += $item; $plan.Managed += $item.Name }
        else { $plan.Kept += $item }
    }
    foreach ($name in @($Managed)) {
        if (-not $name -or $wanted.ContainsKey($name.ToLowerInvariant())) { continue }
        if (Test-Path -LiteralPath (Join-Path $Folder $name) -PathType Leaf) { $plan.Remove += $name }
    }
    return $plan
}

function Write-DesktopGamesMarker {
    param([Parameter(Mandatory = $true)][string]$Folder, [string[]]$Names = @())
    $marker = Join-Path $Folder $DesktopGamesMarkerName
    if (Test-Path -LiteralPath $marker) { [IO.File]::SetAttributes($marker, [IO.FileAttributes]::Normal) }
    [IO.File]::WriteAllLines($marker, [string[]]@($Names | Sort-Object -Unique))
    try { [IO.File]::SetAttributes($marker, [IO.FileAttributes]::Hidden) } catch { Write-Verbose "marker not hidden: $($_.Exception.Message)" }
}

# Applies Get-DesktopGamesPlan. Returns counts and the names that failed.
function Invoke-DesktopGamesFolder {
    param(
        [Parameter(Mandatory = $true)][string]$Folder,
        [object[]]$Desired = @()
    )
    $result = [pscustomobject]@{ Added = 0; Updated = 0; Removed = 0; Kept = @(); Failed = @() }
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { New-Item -ItemType Directory -Path $Folder -Force | Out-Null }
    $plan = Get-DesktopGamesPlan -Desired $Desired -Folder $Folder -Managed (Read-DesktopGamesMarker -Folder $Folder)
    $managed = New-Object System.Collections.ArrayList
    foreach ($item in @($plan.Current)) { [void]$managed.Add($item.Name) }
    $copies = @($plan.Add | ForEach-Object { @{ Item = $_; Update = $false } }) + @($plan.Update | ForEach-Object { @{ Item = $_; Update = $true } })
    foreach ($copy in $copies) {
        $item = $copy.Item
        try {
            Copy-Item -LiteralPath $item.Source -Destination (Join-Path $Folder $item.Name) -Force
            [void]$managed.Add($item.Name)
            if ($copy.Update) { $result.Updated++ } else { $result.Added++ }
        }
        catch {
            Write-Warning "Games folder: $($item.Name) not copied: $($_.Exception.Message)"
            $result.Failed += $item.Name
            # A failed refresh leaves the old copy, still ours.
            if ($copy.Update) { [void]$managed.Add($item.Name) }
        }
    }
    foreach ($name in @($plan.Remove)) {
        try { Remove-Item -LiteralPath (Join-Path $Folder $name) -Force; $result.Removed++ }
        catch {
            Write-Warning "Games folder: $name not removed: $($_.Exception.Message)"
            $result.Failed += $name
            [void]$managed.Add($name)
        }
    }
    $result.Kept = @($plan.Kept | ForEach-Object { $_.Name })
    Write-DesktopGamesMarker -Folder $Folder -Names @($managed)
    return $result
}

# The apply step shared by the full, games, big-games and games-repo profiles.
function Invoke-DesktopGamesStep {
    Write-Step "Desktop $DesktopGamesFolderName folder (installed games' Start menu shortcuts)"
    $result = [pscustomobject]@{ Added = 0; Updated = 0; Removed = 0; Kept = @(); Failed = @() }
    $folder = Get-DesktopGamesFolderPath
    if (-not $folder) { Write-Warning 'Games folder: the Desktop folder is unknown'; $result.Failed += $DesktopGamesFolderName; return $result }
    try {
        $result = Invoke-DesktopGamesFolder -Folder $folder -Desired (Get-DesktopGameShortcut -ProgramRoots (Get-DesktopGameProgramRoot))
    }
    catch {
        Write-Warning "Games folder: $($_.Exception.Message)"
        $result.Failed += $DesktopGamesFolderName
    }
    foreach ($name in $result.Kept) { Write-Note "kept $name (not made by this script; it differs from the game's shortcut)" }
    return $result
}

function Write-DesktopGamesSummary {
    param([Parameter(Mandatory = $true)]$Result)
    Write-Note "Games folder: $($Result.Added) added, $($Result.Updated) updated, $($Result.Removed) removed$(if ($Result.Failed.Count) { ", $($Result.Failed.Count) failed" })"
    if ($Result.Failed.Count) { Write-Note "failed: $($Result.Failed -join ', ')" }
}

function Invoke-DesktopGamesCheck {
    Write-Step "Desktop $DesktopGamesFolderName folder"
    $folder = Get-DesktopGamesFolderPath
    if (-not $folder) { Write-Note 'NOTE    Games folder: the Desktop folder is unknown'; return }
    $exists = Test-Path -LiteralPath $folder -PathType Container
    Write-State $exists "Games folder ($folder)" $(if ($exists) { '' } else { 'missing' })
    $managed = if ($exists) { @(Read-DesktopGamesMarker -Folder $folder) } else { @() }
    $plan = Get-DesktopGamesPlan -Desired (Get-DesktopGameShortcut -ProgramRoots (Get-DesktopGameProgramRoot)) -Folder $folder -Managed $managed
    foreach ($item in $plan.Current) { Write-State $true "Games folder: $($item.Name)" }
    foreach ($item in $plan.Add) { Write-State $false "Games folder: $($item.Name)" 'missing' }
    foreach ($item in $plan.Update) { Write-State $false "Games folder: $($item.Name)" 'outdated' }
    foreach ($name in $plan.Remove) { Write-State $false "Games folder: $name" 'game no longer installed' }
    foreach ($item in $plan.Kept) { Write-Note "NOTE    Games folder: $($item.Name) kept (not made by this script)" }
}

function Write-DesktopGamesPlan {
    Write-Note "Desktop $DesktopGamesFolderName folder (created when missing): copies of every Start menu shortcut under"
    Write-Note "    `"$DesktopGamesMenuPattern`" folders (game-packages and hand-installed crossdock games), plus these game and launcher"
    $names = @($DesktopGamesWingetShortcuts.Values | ForEach-Object { ($_.Include | Select-Object -First 1) -replace '\*', '' })
    Write-Note "    shortcuts when installed: $($names -join ', ');"
    Write-Note "    copies refreshed when their shortcut changes; copies this script made removed once their game is gone"
    Write-Note "    (recorded in $DesktopGamesMarkerName); items you add are never touched"
}

# Mirrors enable-openssh-win11.ps1 (which -Check cannot run unelevated):
# installing the OpenSSH.Server capability registers sshd on the inbox binary.
function Test-InboxSshdService {
    $imagePath = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\sshd' -Name ImagePath -ErrorAction SilentlyContinue).ImagePath
    if (-not $imagePath) { return $false }
    $inbox = Join-Path $env:SystemRoot 'System32\OpenSSH\sshd.exe'
    $registered = [Environment]::ExpandEnvironmentVariables(([string]$imagePath).Trim().Trim('"'))
    return (($registered -replace '/', '\') -ieq ($inbox -replace '/', '\')) -and (Test-Path -LiteralPath $inbox -PathType Leaf)
}

# -Check output: one CURRENT/DRIFT line per item, drift counted for the exit code.
function Write-State {
    param(
        [Parameter(Mandatory = $true)][bool]$Current,
        [Parameter(Mandatory = $true)][string]$Item,
        [string]$Detail = ''
    )
    $label = if ($Current) { 'CURRENT' } else { 'DRIFT  '; $script:DriftCount++ }
    Write-Note ("{0} {1}{2}" -f $label, $Item, $(if ($Detail) { ": $Detail" } else { '' }))
}

#--- Preflight --------------------------------------------------------------
if ($Check -and $DryRun) {
    throw 'Choose one preview mode: -Check or -DryRun.'
}
if ($PSBoundParameters.ContainsKey('KeepFree')) {
    if ($WorkstationProfile -notin 'games', 'big-games') {
        throw '-KeepFree applies to the games and big-games profiles.'
    }
    $GamesReservePercent = $KeepFree
}
$mode = if ($DryRun) { 'dry-run' } elseif ($Check) { 'check' } else { 'apply' }
if ($WorkstationProfile -eq 'full') {
    $WingetPackages += $WingetFullPackages
    $WingetStorePackages += $WingetFullStorePackages
    $GooGetPackages += $GooGetFullPackages
}
Write-Step "Profile: $WorkstationProfile; mode: $mode"

#--- games, big-games and games-repo: profiles of their own -------------------
if ($WorkstationProfile -eq 'games-repo') {
    if ($DryRun) {
        Write-GameRepoProfilePlan
        exit 0
    }
    $script:DriftCount = 0
    if ($Check) {
        Invoke-GameRepoCheck | Out-Null
        Invoke-DesktopGamesCheck
        Write-Step 'Summary'
        Write-Note "$script:DriftCount drifted item(s)"
        if ($script:DriftCount) { exit 2 }
        exit 0
    }
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Apply requires an elevated PowerShell (Run as administrator). -Check and -DryRun do not.'
    }
    $repoSetup = Invoke-GameRepoSetup -NoUpgrade:$NoUpgrade
    $desktopGamesResult = Invoke-DesktopGamesStep
    Write-Step 'Summary'
    Write-Note "GooGet $($repoSetup.GooGet.Version): $GooGetRepoName repo -> $GooGetRepoUrl; install from it with googet install <package>"
    if (-not (Test-GooGetRepoReachable)) { Write-Note "$GooGetRepoUrl is unreachable right now; googet uses it once the LAN answers" }
    Write-DesktopGamesSummary -Result $desktopGamesResult
    if ($desktopGamesResult.Failed.Count) { exit 1 }
    exit 0
}
if ($WorkstationProfile -in @('games', 'big-games')) {
    if ($DryRun) {
        Write-GameProfilePlan
        exit 0
    }
    $script:DriftCount = 0
    if ($Check) {
        Invoke-GameProfileCheck
        Invoke-GameSteamCheck
        Invoke-DesktopGamesCheck
        Write-Step 'Summary'
        Write-Note "$script:DriftCount drifted item(s)"
        if ($script:DriftCount) { exit 2 }
        exit 0
    }
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Apply requires an elevated PowerShell (Run as administrator). -Check and -DryRun do not.'
    }
    $gamesResult = Invoke-GameProfile -NoUpgrade:$NoUpgrade
    $desktopGamesResult = Invoke-DesktopGamesStep
    Write-Step 'Summary'
    Write-Note "$($WorkstationProfile): $($gamesResult.Installed) installed now, $($gamesResult.Kept) already installed, $($gamesResult.Skipped) skipped, $($gamesResult.Failed.Count) failed"
    if ($gamesResult.Failed.Count) { Write-Note "failed: $($gamesResult.Failed -join ', ')" }
    $steam = $gamesResult.Steam
    $steamFailed = $steam -and $steam.Failed.Count
    if (-not $steam) { Write-Note 'Steam client: skipped (winget not found)' }
    else { Write-Note "Steam client: $(if ($steam.Installed.Count) { 'installed now' } elseif ($steamFailed) { 'failed' } elseif ($steam.Deferred.Count) { 'deferred' } else { 'present' })" }
    Write-DesktopGamesSummary -Result $desktopGamesResult
    if ($gamesResult.Failed.Count -or $steamFailed -or $desktopGamesResult.Failed.Count) { exit 1 }
    exit 0
}

#--- Dry run: offline plan, no queries --------------------------------------
if ($DryRun) {
    Write-Step 'Plan (offline; nothing is queried or changed)'
    Write-Note 'OpenSSH Server: capability, sshd automatic + running, firewall rule TCP/22, DefaultShell'
    Write-Note "    DefaultShell = $OpenSshDefaultShell"
    if ($HyperV) {
        Write-Note 'Hyper-V: enable the Microsoft-Hyper-V optional feature (reboot usually required)'
    }
    else {
        Write-Note 'Hyper-V: skipped (pass -HyperV)'
    }
    $updatePolicy = if ($NoUpgrade) { 'install if missing (-NoUpgrade)' } else { 'install if missing, otherwise upgrade check' }
    Write-Note "WinGet packages ($($WingetPackages.Count) + latest Python.Python.3.N resolved at apply time; $updatePolicy):"
    foreach ($id in $WingetPackages) {
        $suffix = if ($WingetPresenceOnlyPackages -contains $id) { ' (presence-only)' } else { '' }
        Write-Note "    $id$suffix"
    }
    if ($WingetStorePackages.Count) {
        Write-Note "Microsoft Store apps (WinGet msstore source; $updatePolicy):"
        foreach ($id in $WingetStorePackages) { Write-Note "    $id ($($WingetStorePackageNames[$id]))" }
    }
    Write-Note "PowerShell 7: the LTS MSI from $PowerShellRepo releases (LTSReleaseTag in tools/metadata.json)"
    Write-Note '    PowerShell-<version>-win-<x64|arm64>.msi, SHA-256 checked against hashes.sha256 and the asset digest,'
    Write-Note "    msiexec /quiet $($PowerShellMsiProperties -join ' '); a newer non-LTS install is uninstalled first;"
    Write-Note '    skipped while this run executes from that pwsh, and when present and -NoUpgrade; then any Store copy is removed'
    foreach ($app in $ReleaseApps) {
        Write-Note "$($app.Name): WinGet $($app.WingetId) when it resolves; otherwise the latest stable $($app.Repo) release"
        Write-Note "    $($app.AssetFormat -f '<x86_64|aarch64>'), SHA-256 checked against SHA256SUMS.txt and the asset digest,"
        Write-Note "    run silently ($($ReleaseAppInstallerArgs -join ' ')); skipped when present and -NoUpgrade"
    }
    Write-Note "Ventoy: latest stable $VentoyRepo release ventoy-<version>-windows.zip, SHA-256 checked against sha256.txt and the asset digest,"
    Write-Note '    unpacked to %ProgramFiles%\Ventoy + all-users Start menu shortcut to the native Ventoy2Disk;'
    Write-Note '    replaced whenever the latest release differs from the recorded one (a copy this script did not'
    Write-Note '    install included); left alone when present and -NoUpgrade'
    Write-Note 'Legacy packages removed if installed:'
    foreach ($id in $WingetLegacyPackages) { Write-Note "    $id" }
    Write-Note 'Native OpenCode installs removed after the WinGet legacy packages:'
    Write-Note '    %USERPROFILE%\.opencode\bin and its user PATH entry; the "# opencode" PATH lines in'
    Write-Note "    %USERPROFILE%\{$($OpenCodeRcFiles -join ',')}; a directly installed OpenCode desktop app (its uninstaller)"
    Write-Note 'Self-updating native CLIs (official per-user installers; the WinGet package each replaces is removed afterwards):'
    foreach ($tool in $NativeCliTools) {
        $details = @()
        if ($tool.WingetId) { $details += "replaces $($tool.WingetId)" }
        if ($tool.ContainsKey('Architectures')) { $details += "$($tool.Architectures -join '/') only; skipped elsewhere" }
        $suffix = if ($details.Count) { " ($($details -join '; '))" } else { '' }
        Write-Note "    $($tool.Name): $($tool.Installer) -> %$($tool.Root)%\$($tool.RelativePath)$suffix"
    }
    Write-Note "Goose Desktop ($($GooseDesktopArchitectures -join '/') only; skipped elsewhere): latest stable $GooseRepo release $GooseDesktopAsset,"
    Write-Note '    SHA-256 checked against the GitHub asset digest, unpacked to %LOCALAPPDATA%\Programs\Goose + Start menu shortcut;'
    Write-Note '    replaced when a newer release exists; skipped when present and -NoUpgrade'
    Write-Note "Rust: rustup stable default (when none set) + $($RustComponents -join ', ')"
    Write-Note "GooGet: $GooGetReleaseRepo $GooGetReleaseTag release zip for this architecture (SHA-256 pinned;"
    Write-Note '    replaced when the pinned release changes; skipped when present and -NoUpgrade)'
    Write-Note '    into %ProgramData%\GooGet with GooGetRoot, the machine PATH entry and ACLs as googet''s install.ps1 sets them;'
    Write-Note "    googet.conf allowunsafeurl: true; repo $GooGetRepoName -> $GooGetRepoUrl"
    foreach ($r in $GooGetRetiredRepos) { Write-Note "    removes repos\$($r.Name).repo while it still points at $($r.Url)" }
    $gooPolicy = if ($NoUpgrade) { 'install if missing (-NoUpgrade)' } else { 'install if missing, otherwise update to the repo''s latest' }
    Write-Note "game-packages GooGet packages ($gooPolicy; deferred while enthoo is unreachable):"
    foreach ($name in $GooGetPackages) { Write-Note "    $name" }
    if ($WorkstationProfile -eq 'full') { Write-DesktopGamesPlan }
    exit 0
}

$script:RebootNeeded = $false
$script:DriftCount = 0
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw 'winget not found. Install/update "App Installer" from the Microsoft Store, then re-run.'
}

#--- Check: read-only state report ------------------------------------------
if ($Check) {
    Write-Step 'OpenSSH Server'
    # The capability is what registers sshd on the inbox binary, so that
    # registration answers without the slow DISM query. Otherwise ask DISM,
    # which needs elevation (and the native Windows PowerShell host); when it
    # cannot answer, the service state below still shows what is missing.
    if (Test-InboxSshdService) {
        Write-State $true 'OpenSSH.Server capability' 'inbox sshd service registered'
    }
    else {
        try {
            $capability = Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
            Write-State ($capability.State -eq 'Installed') 'OpenSSH.Server capability' ([string]$capability.State)
        }
        catch {
            Write-Note "NOTE    OpenSSH.Server capability: not queried ($($_.Exception.Message))"
        }
    }
    $service = Get-Service sshd -ErrorAction SilentlyContinue
    Write-State ($null -ne $service -and $service.Status -eq 'Running' -and [string]$service.StartType -eq 'Automatic') 'sshd service' $(if ($service) { "$($service.Status), $($service.StartType)" } else { 'missing' })
    $rule = @(Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)
    Write-State ($rule.Count -eq 1 -and [string]$rule[0].Enabled -eq 'True') 'OpenSSH-Server-In-TCP firewall rule'
    $shell = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction SilentlyContinue).DefaultShell
    Write-State ($shell -eq $OpenSshDefaultShell) 'OpenSSH DefaultShell' ([string]$shell)

    if ($HyperV) {
        Write-Step 'Hyper-V'
        try {
            $state = (Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -ErrorAction Stop).State
            Write-State ($state -eq 'Enabled') 'Microsoft-Hyper-V' ([string]$state)
        }
        catch {
            Write-Note "NOTE    Microsoft-Hyper-V: not queried ($($_.Exception.Message)); rerun -Check elevated"
        }
    }

    Write-Step "winget package set ($($WingetPackages.Count) entries + Python 3)"
    $installedIds = Get-WingetInventory
    foreach ($id in $WingetPackages) {
        Write-State ($installedIds -contains $id) $id $(if ($installedIds -contains $id) { '' } else { 'not installed' })
    }
    $python = @($installedIds | Where-Object { $_ -like 'Python.Python.3.*' })
    Write-State ($python.Count -gt 0) 'Python 3' $(if ($python.Count) { ($python -join ', ') + ' (latest channel checked on apply)' } else { 'no Python.Python.3.N installed' })
    foreach ($id in $WingetLegacyPackages) {
        if ($installedIds -contains $id) { Write-State $false $id 'legacy package still installed' }
    }
    if ($WingetStorePackages.Count) {
        try {
            $installedStoreIds = @(Get-WingetInventory -Source msstore)
            foreach ($id in $WingetStorePackages) {
                $label = "$($WingetStorePackageNames[$id]) [$id] (Store)"
                Write-State ($installedStoreIds -contains $id) $label $(if ($installedStoreIds -contains $id) { '' } else { 'not installed' })
            }
        }
        catch {
            Write-Note "NOTE    Microsoft Store apps: not queried ($($_.Exception.Message))"
        }
    }
    foreach ($tool in $NativeCliTools) {
        if (-not (Test-NativeCliSupported -Tool $tool)) {
            Write-Note "NOTE    $($tool.Name) (native): not available for $(Get-NativeProcessorArchitecture)"
            continue
        }
        $path = Get-NativeCliPath -Tool $tool
        $present = $path -and (Test-Path -LiteralPath $path)
        Write-State $present "$($tool.Name) (native)" $(if ($present) { $path } else { 'not installed' })
        if ($tool.WingetId -and $installedIds -contains $tool.WingetId) {
            Write-State $false $tool.WingetId 'replaced by the native install; removed on apply'
        }
    }
    if ($GooseDesktopArchitectures -contains (Get-NativeProcessorArchitecture)) {
        $gooseDesktop = Get-GooseDesktopInstall
        Write-State ($null -ne $gooseDesktop) 'Goose Desktop' $(if ($gooseDesktop) { "$($gooseDesktop.Version) (newer releases checked on apply)" } else { 'not installed' })
    }
    else {
        Write-Note "NOTE    Goose Desktop: not available for $(Get-NativeProcessorArchitecture)"
    }
    foreach ($leftover in Get-OpenCodeNativeLeftover) {
        Write-State $false "OpenCode: $leftover" 'native install; removed on apply'
    }
    $pwshMsi = Get-PowerShellMsiPath
    $hasMsi = Test-Path -LiteralPath $pwshMsi
    if (-not $hasMsi) {
        Write-State $false 'PowerShell 7 LTS (MSI)' 'not installed'
    }
    else {
        $pwshInstall = Get-PowerShellMsiInstall
        $pwshVersion = if ($pwshInstall) { $pwshInstall.Version } else { 'unregistered' }
        try {
            # CURRENT on the LTS line; newer LTS patches are applied on apply
            # (and by Microsoft Update in between).
            $ltsVersion = [version](Get-PowerShellLtsVersion)
            $parsedPwsh = $null
            $onLts = $pwshInstall -and [version]::TryParse(($pwshVersion -replace '-.*$', ''), [ref]$parsedPwsh) -and
                $parsedPwsh.Major -eq $ltsVersion.Major -and $parsedPwsh.Minor -eq $ltsVersion.Minor
            $detail = if ($onLts) { "$pwshVersion (LTS $ltsVersion; newer LTS patches applied on apply)" }
                else { "$pwshVersion, not the LTS line ($ltsVersion); switched on apply" }
            Write-State $onLts 'PowerShell 7 LTS (MSI)' $detail
        }
        catch {
            Write-State $true 'PowerShell 7 (MSI)' $pwshVersion
            Write-Note "NOTE    PowerShell 7 LTS line: not queried ($($_.Exception.Message))"
        }
    }
    $storePwsh = @(Get-StorePowerShell)
    if ($storePwsh.Count) {
        Write-State $false 'PowerShell 7 (Store package)' "$($storePwsh[0].Version); its alias can't run in Codex's sandbox; replaced by the MSI on apply"
    }
    foreach ($app in $ReleaseApps) {
        $appInstall = Get-ReleaseAppInstall -App $app
        $appOwner = if ($installedIds -contains $app.WingetId) { "WinGet $($app.WingetId)" } else { 'GitHub release' }
        Write-State ($null -ne $appInstall) $app.Name $(if ($appInstall) { "$($appInstall.Version) via $appOwner" } else { 'not installed' })
    }
    $ventoy = Get-VentoyInstall
    Write-State ($null -ne $ventoy) 'Ventoy' $(if ($ventoy) { "$($ventoy.Label) (newer releases checked on apply)" } else { 'not installed' })

    Write-Step 'Rust (rustup)'
    $rustup = Get-RustupPath
    if (-not $rustup) {
        Write-State $false 'rustup' 'not found'
    }
    else {
        Write-State (Test-RustupDefaultToolchain -Rustup $rustup) 'rustup default toolchain'
        $components = Get-RustupStableComponent -Rustup $rustup
        $missingComponents = @($RustComponents | Where-Object { $components -notcontains $_ })
        Write-State ($missingComponents.Count -eq 0) 'stable components' $(if ($missingComponents.Count) { 'missing ' + ($missingComponents -join ', ') } else { '' })
    }

    Write-Step 'GooGet'
    $googet = Get-GooGetInstall
    $googetRelease = $null
    try { $googetRelease = Get-GooGetRelease } catch { Write-Note "GooGet: $($_.Exception.Message)" }
    $googetCurrent = $googetRelease -and (Test-GooGetReleaseCurrent -Install $googet -Release $googetRelease)
    $googetDetail = if (-not $googet) { 'not installed' }
        elseif ($googetCurrent) { "$($googet.Version) ($($googet.Repo) $($googet.Tag))" }
        else { "$(if ($googet.Version) { $googet.Version } else { 'unknown version' }); replaced by $GooGetReleaseRepo $GooGetReleaseTag on apply" }
    Write-State ([bool]$googetCurrent) 'googet.exe' $googetDetail
    $googetDrift = @(Get-GooGetConfigurationDrift)
    Write-State ($googetDrift.Count -eq 0) "GooGet configuration ($GooGetRepoName repo)" $(if ($googetDrift.Count) { 'missing ' + ($googetDrift -join ', ') } else { '' })
    if ($googet) {
        try {
            $gooInstalled = @(Get-GooGetInstalledPackage -Exe $googet.Exe -Root (Get-GooGetRoot))
            foreach ($name in $GooGetPackages) {
                Write-State ($gooInstalled -contains $name) "$name (game-packages)" $(if ($gooInstalled -contains $name) { '' } else { 'not installed' })
            }
        }
        catch {
            Write-Note "NOTE    game-packages packages: not queried ($($_.Exception.Message))"
        }
    }
    else {
        Write-Note "NOTE    game-packages packages ($($GooGetPackages -join ', ')): googet is not installed; they install after it"
    }
    if ($WorkstationProfile -eq 'full') { Invoke-DesktopGamesCheck }

    Write-Step 'Summary'
    Write-Note "$script:DriftCount drifted item(s)"
    if ($script:DriftCount) { exit 2 }
    exit 0
}

#--- Apply requires elevation -----------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Apply requires an elevated PowerShell (Run as administrator). -Check and -DryRun do not.'
}

#--- 1. OpenSSH Server ------------------------------------------------------
Write-Step 'OpenSSH Server'
$openSshHelper = Join-Path $PSScriptRoot 'enable-openssh-win11.ps1'
# The read-only probe never queries DISM, so a converged machine skips the
# slow capability check entirely.
if (& $openSshHelper -Test) {
    Write-Note 'capability, sshd, firewall, and DefaultShell already in place'
}
else {
    & $openSshHelper
    $defaultShell = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction Stop).DefaultShell
    if ($defaultShell -ne $OpenSshDefaultShell) {
        throw 'OpenSSH helper returned without converging DefaultShell'
    }
    Write-Note 'capability, sshd, firewall, and DefaultShell reconciled'
}

#--- 2. Hyper-V (opt-in) ----------------------------------------------------
if ($HyperV) {
    Write-Step 'Hyper-V (supported Windows optional feature)'
    $state = (Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -ErrorAction SilentlyContinue).State
    if ($state -eq 'Enabled') {
        Write-Note 'enabled'
    }
    elseif ($state -eq 'EnablePending') {
        $script:RebootNeeded = $true
        Write-Note 'enable pending - reboot required'
    }
    else {
        $hyperVResult = @(& (Join-Path $PSScriptRoot 'enable-hyperv-win11.ps1') -PassThru)
        if ($hyperVResult.Count -ne 1) {
            throw 'Hyper-V helper did not return exactly one status result'
        }
        $newState = [string]$hyperVResult[0].State
        if ($newState -ne 'Enabled' -and $newState -ne 'EnablePending') {
            throw "Hyper-V helper returned with unexpected feature state: $newState"
        }
        if ([bool]$hyperVResult[0].RestartNeeded -or $newState -eq 'EnablePending') {
            $script:RebootNeeded = $true
            Write-Note 'enable pending - reboot required'
        }
        else {
            Write-Note 'enabled'
        }
    }
}

#--- 3. winget packages -----------------------------------------------------
Write-Step 'Resolving dynamic WinGet package channels'
$latestPythonPackageId = Resolve-LatestPythonWingetPackageId
$WingetPackages += $latestPythonPackageId
Write-Note "Python 3: selected current WinGet channel $latestPythonPackageId"

Write-Step "winget package set ($($WingetPackages.Count) entries)"
$installedIds = Get-WingetInventory
$wingetResult = Invoke-WingetPackageSet `
    -InstalledIds $installedIds `
    -DesiredIds $WingetPackages `
    -PresenceOnlyIds $WingetPresenceOnlyPackages `
    -LegacyIds $WingetLegacyPackages `
    -NoUpgrade:$NoUpgrade

if ($WingetStorePackages.Count) {
    Write-Step "Microsoft Store apps ($($WingetStorePackages.Count) entries, WinGet msstore source)"
    # The msstore source can be disabled by policy or unreachable; that fails
    # these apps without stopping the rest of the run.
    $installedStoreIds = $null
    try {
        $installedStoreIds = @(Get-WingetInventory -Source msstore)
    }
    catch {
        Write-Warning "Microsoft Store apps: msstore inventory failed ($($_.Exception.Message)); skipping them"
        $wingetResult.Failed = @($wingetResult.Failed) + @($WingetStorePackages | ForEach-Object { "install $_" })
    }
    if ($null -ne $installedStoreIds) {
        $storeResult = Invoke-WingetPackageSet `
            -InstalledIds $installedStoreIds `
            -DesiredIds $WingetStorePackages `
            -Source msstore `
            -NoUpgrade:$NoUpgrade
        foreach ($key in 'Present', 'Installed', 'UpdatedOrCurrent', 'Deferred', 'Failed') {
            $wingetResult.$key = @($wingetResult.$key) + @($storeResult.$key)
        }
    }
}

Write-Step 'OpenCode native installs (replaced by Goose and Crush)'
$openCodeResult = Invoke-OpenCodeNativePurge

Write-Step 'PowerShell 7 (LTS MSI from GitHub, not the Store package)'
$pwshResult = Invoke-PowerShellMsiSwitch -NoUpgrade:$NoUpgrade
Write-Note "PowerShell 7: $pwshResult"

$releaseAppResults = [ordered]@{}
foreach ($app in $ReleaseApps) {
    Write-Step "$($app.Name) (WinGet when published, otherwise verified GitHub release)"
    $releaseAppResults[$app.Name] = Invoke-ReleaseAppStep -App $app -InstalledIds $installedIds -NoUpgrade:$NoUpgrade
    Write-Note "$($app.Name): $($releaseAppResults[$app.Name])"
}

Write-Step 'Ventoy (verified GitHub release)'
$ventoyResult = Invoke-VentoyStep -NoUpgrade:$NoUpgrade
Write-Note "Ventoy: $ventoyResult"

#--- 4. Self-updating native CLIs ------------------------------------------
Write-Step 'Claude Code, Codex CLI, Antigravity CLI and goose CLI (official native installers)'
$nativeResult = Invoke-NativeCliSet -InstalledIds $installedIds -NoUpgrade:$NoUpgrade

#--- 5. Goose Desktop (verified release zip) --------------------------------
Write-Step 'Goose Desktop (verified GitHub release)'
$gooseDesktopResult = Invoke-GooseDesktopStep -NoUpgrade:$NoUpgrade
Write-Note "Goose Desktop: $gooseDesktopResult"

#--- 6. Rust toolchain (rustup only) ----------------------------------------
Write-Step 'Rust (rustup stable + components)'
$rustResult = Initialize-RustupToolchain -NoUpgrade:$NoUpgrade
Write-Note "rustup: $rustResult"

#--- 7. GooGet (built from google/googet head) ------------------------------
Write-Step 'GooGet (built from source) and the game-packages repo'
$googetResult = Invoke-GooGetStep -NoUpgrade:$NoUpgrade
Write-Note "GooGet: $googetResult"

Write-Step "game-packages GooGet packages ($($GooGetPackages.Count) entries)"
$gooResult = Invoke-GooGetPackageSet -Packages $GooGetPackages -NoUpgrade:$NoUpgrade

#--- 8. Desktop Games folder (full profile) ---------------------------------
$desktopGamesResult = if ($WorkstationProfile -eq 'full') { Invoke-DesktopGamesStep } else { $null }

#--- Summary ----------------------------------------------------------------
Write-Step 'Summary'
Write-Note "winget: $($wingetResult.Installed.Count) installed now, $($wingetResult.UpdatedOrCurrent.Count) updated/current, $($wingetResult.Present.Count) presence-only, $($wingetResult.RemovedLegacy.Count) legacy removed, $($wingetResult.Deferred.Count) deferred, $($wingetResult.Failed.Count) failed"
if ($wingetResult.Deferred.Count) { Write-Note "deferred (re-run after a reboot): $($wingetResult.Deferred -join ', ')" }
if ($wingetResult.Failed.Count)   { Write-Note "failed: $($wingetResult.Failed -join ', ')" }
if ($pwshResult -eq 'host-skipped') { Write-Note 'not switched (hosts this run; re-run from powershell.exe): PowerShell 7 LTS MSI' }
if ($script:RebootNeeded) {
    Write-Warning 'A reboot is required to finish; re-run this script afterwards to pick up anything deferred.'
}
Write-Note "native CLIs: $($nativeResult.Installed.Count) installed now, $($nativeResult.Current.Count) current, $($nativeResult.Skipped.Count) unsupported here, $($nativeResult.RetiredWinget.Count) WinGet copies removed, $($nativeResult.Failed.Count) failed"
if ($nativeResult.Failed.Count) { Write-Note "failed: $($nativeResult.Failed -join ', ')" }
Write-Note "OpenCode native installs: $($openCodeResult.Removed.Count) removed, $($openCodeResult.Failed.Count) failed"
if ($openCodeResult.Failed.Count) { Write-Note "failed: $($openCodeResult.Failed -join ', ')" }
$deferredApps = @($releaseAppResults.Keys | Where-Object { $releaseAppResults[$_] -eq 'deferred' })
if ($deferredApps.Count) { Write-Note "deferred (re-run after a reboot): $($deferredApps -join ', ')" }
if ($googetResult -eq 'deferred') { Write-Note 'deferred (re-run once Go is installed): GooGet' }
Write-Note "game-packages: $($gooResult.Installed.Count) installed now, $($gooResult.Current.Count) current, $($gooResult.Deferred.Count) deferred, $($gooResult.Failed.Count) failed"
if ($gooResult.Deferred.Count) { Write-Note "deferred (install once enthoo answers): $($gooResult.Deferred -join ', ')" }
if ($gooResult.Failed.Count) { Write-Note "failed: $($gooResult.Failed -join ', ')" }
if ($desktopGamesResult) { Write-DesktopGamesSummary -Result $desktopGamesResult }
if (($desktopGamesResult -and $desktopGamesResult.Failed.Count) -or $wingetResult.Failed.Count -or $openCodeResult.Failed.Count -or $nativeResult.Failed.Count -or $rustResult -eq 'failed' -or @($releaseAppResults.Values) -contains 'failed' -or $ventoyResult -eq 'failed' -or $gooseDesktopResult -eq 'failed' -or $pwshResult -eq 'failed' -or $googetResult -eq 'failed' -or $gooResult.Failed.Count) { exit 1 }
