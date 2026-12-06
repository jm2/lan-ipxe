param(
    [string]$ScriptPath = (Join-Path (Join-Path $PSScriptRoot '..') 'setup-win11-workstation.ps1')
)

$ErrorActionPreference = 'Stop'

# Load only the package declarations and WinGet helper functions. This keeps
# the behavior test portable while avoiding #Requires and Windows-only setup.
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Resolve-Path -LiteralPath $ScriptPath),
    [ref]$tokens,
    [ref]$parseErrors
)
if ($parseErrors.Count) {
    throw "Script has parser errors: $($parseErrors -join '; ')"
}
$tokens.Count | Out-Null

$assignmentNames = @(
    'WingetPackages'
    'WingetPresenceOnlyPackages'
    'WingetLegacyPackages'
    'WingetOkCodes'
    'WingetRebootCodes'
    'WingetDeferredCodes'
    'WingetRemoveOkCodes'
    'WingetUserScopeElevatedCode'
    'WingetNoChangeCodes'
    'WingetSelfUpdatingCode'
    'WingetLaunchAttempts'
    'WingetLaunchRetrySeconds'
    'WingetPackageArgs'
    'NativeCliTools'
    'GooseCliRelativePath'
    'GooseDesktopRelativePath'
    'GooseShortcutName'
)
foreach ($assignmentName in $assignmentNames) {
    $assignmentAst = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $node.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $node.Left.VariablePath.UserPath -eq $assignmentName
    }, $true)
    if (-not $assignmentAst) { throw "$assignmentName declaration not found" }
    . ([scriptblock]::Create($assignmentAst.Extent.Text))
}

foreach ($functionName in @('Invoke-Winget', 'Invoke-WingetUninstall', 'Get-WingetPackageArgument', 'Resolve-LatestPythonWingetPackageId', 'Invoke-WingetPackageSet',
        'Get-NativeProcessorArchitecture', 'Test-NativeCliSupported', 'Get-NativeCliPath', 'Invoke-NativeCliSet',
        'Get-StartMenuProgramsFolder', 'Get-GoosePath', 'Get-GooseLeftover', 'Invoke-GoosePurge')) {
    $functionAst = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -eq $functionName
    }, $true)
    if (-not $functionAst) { throw "$functionName function not found" }
    . ([scriptblock]::Create($functionAst.Extent.Text))
}

function Write-Note {
    param([string]$Message)
    $Message | Out-Null
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ([string]$Actual -cne [string]$Expected) {
        throw "ASSERT: $Message (actual=[$Actual], expected=[$Expected])"
    }
}

function Assert-CollectionItem {
    param([object[]]$Collection, [object]$Expected, [string]$Message)
    if ($Collection -notcontains $Expected) {
        throw "ASSERT: $Message (missing [$Expected])"
    }
}

$currentPackages = @(
    'charmbracelet.crush'
    'ZedIndustries.Zed'
)
# Self-updating native installs replace these WinGet packages.
$nativeReplacedPackages = @{
    'Anthropic.ClaudeCode' = 'https://claude.ai/install.ps1'
    'OpenAI.Codex' = 'https://chatgpt.com/codex/install.ps1'
    'Google.AntigravityCLI' = 'https://antigravity.google/cli/install.ps1'
}
foreach ($id in $nativeReplacedPackages.Keys) {
    if ($WingetPackages -contains $id -or $WingetLegacyPackages -contains $id) {
        throw "ASSERT: $id must be retired by the native step, not managed by WinGet"
    }
    $tool = @($NativeCliTools | Where-Object { $_.WingetId -eq $id })
    Assert-Equal $tool.Count 1 "$id has exactly one native replacement"
    Assert-Equal $tool[0].Installer $nativeReplacedPackages[$id] "$id is replaced by its vendor's official installer"
}
# goose is retired: no native installer, no WinGet package.
Assert-Equal (@($NativeCliTools | Where-Object { $_.Name -match '(?i)goose' -or $_.Installer -match '(?i)goose' }).Count) 0 'goose CLI is no longer installed'
foreach ($id in @($WingetPackages + $WingetLegacyPackages)) {
    if ($id -match '(?i)goose') { throw "ASSERT: Goose must not be managed through WinGet ($id)" }
}
Assert-Equal $GooseCliRelativePath '.local\bin\goose.exe' 'the purge removes the CLI where goose''s installer put it'
# The Antigravity app updates itself; WinGet only installs it when missing.
Assert-CollectionItem $WingetPackages 'Google.Antigravity' 'Antigravity app remains in the desired package set'
Assert-CollectionItem $WingetPresenceOnlyPackages 'Google.Antigravity' 'Antigravity app is presence-only so its own updater owns it'
$legacyPackages = @(
    'Google.AntigravityIDE'
    'VSCodium.VSCodium'
    'SST.opencode'
    'SST.OpenCodeDesktop'
)
foreach ($id in $currentPackages) {
    Assert-CollectionItem $WingetPackages $id "$id is in desired package set"
    if ($WingetPresenceOnlyPackages -contains $id) {
        throw "ASSERT: current developer package $id must be refreshed every run"
    }
}
Assert-CollectionItem $WingetPackages 'Microsoft.VisualStudioCode' 'VS Code remains the supported Windows editor fallback'
if (@($WingetPackages | Where-Object { $_ -like 'Python.Python.3.*' }).Count -ne 0) {
    throw 'ASSERT: desired package set retains a hard-coded Python 3 minor channel'
}
$scriptText = Get-Content -Raw -LiteralPath $ScriptPath
if ($scriptText -notmatch '(?m)^\$latestPythonPackageId = Resolve-LatestPythonWingetPackageId\r?$' -or
    $scriptText -notmatch '(?m)^\$WingetPackages \+= \$latestPythonPackageId\r?$') {
    throw 'ASSERT: dynamically resolved Python channel is not added to the desired WinGet set'
}
Assert-Equal ($WingetPresenceOnlyPackages -join ',') 'Google.Antigravity,Ookla.Speedtest.CLI' 'only the self-updating Antigravity app and the pinned Speedtest CLI are presence-only'
foreach ($id in $WingetPresenceOnlyPackages) {
    Assert-CollectionItem $WingetPackages $id "$id presence-only exemption belongs to the desired package set"
}
foreach ($id in $WingetPackages) {
    if ($id -notin @('Google.Antigravity', 'Ookla.Speedtest.CLI') -and $WingetPresenceOnlyPackages -contains $id) {
        throw "ASSERT: ordinary desired package $id was unexpectedly exempted from upgrades"
    }
}
foreach ($id in $legacyPackages) {
    if ($WingetPackages -contains $id) {
        throw "ASSERT: legacy $id must not be in desired package set"
    }
    Assert-CollectionItem $WingetLegacyPackages $id "$id is explicitly purged"
}
Assert-Equal (@($WingetPackages | Select-Object -Unique).Count) $WingetPackages.Count 'desired package IDs are unique'
Assert-Equal (@($WingetPresenceOnlyPackages | Select-Object -Unique).Count) $WingetPresenceOnlyPackages.Count 'presence-only package IDs are unique'
Assert-Equal (@($WingetLegacyPackages | Select-Object -Unique).Count) $WingetLegacyPackages.Count 'legacy package IDs are unique'

$script:WingetCalls = @()
$script:ExitCodes = @{}
$script:WingetSearchOutput = @()
$script:WingetSearchExitCode = 0
function global:winget {
    $call = @($args) -join '|'
    $script:WingetCalls += $call
    if ($args[0] -eq 'search') {
        $global:LASTEXITCODE = $script:WingetSearchExitCode
        return $script:WingetSearchOutput
    }
    $key = '{0}|{1}' -f [string]$args[0], [string]$args[2]
    if ($script:ExitCodes.ContainsKey($key)) {
        $global:LASTEXITCODE = $script:ExitCodes[$key]
    }
    else {
        $global:LASTEXITCODE = 0
    }
}

try {
    # WinGet's Python packages use one ID per minor release. Search output is
    # intentionally treated as unstructured except for exact package-ID tokens.
    $script:WingetCalls = @()
    $script:WingetSearchExitCode = 0
    $script:WingetSearchOutput = @(
        'Name          Id                          Version Source'
        '-------------------------------------------------------'
        'Python 3.9    Python.Python.3.9           3.9.99  winget'
        'Python 3.14   Python.Python.3.14          3.14.2  winget'
        'Duplicate     Python.Python.3.14          3.14.2  winget'
        'Preview       Python.Python.3.99-preview  3.99.0  winget'
        'Free threaded Python.Python.3.14.FreeThreaded 3.14.2 winget'
    )
    $resolvedPython = Resolve-LatestPythonWingetPackageId
    Assert-Equal $resolvedPython 'Python.Python.3.14' 'highest stable Python minor ID is selected numerically'
    Assert-Equal ($script:WingetCalls -join "`n") 'search|--id|Python.Python.3.|--source|winget|--count|1000|--accept-source-agreements|--disable-interactivity' 'Python resolver uses the native WinGet source'

    $script:WingetSearchOutput = @('no matching package IDs')
    $noPythonRejected = $false
    try { Resolve-LatestPythonWingetPackageId | Out-Null }
    catch { $noPythonRejected = $_.Exception.Message -eq 'winget returned no stable Python.Python.3.N package IDs' }
    Assert-Equal $noPythonRejected $true 'empty Python search result is rejected'

    $script:WingetSearchExitCode = 7
    $failedSearchRejected = $false
    try { Resolve-LatestPythonWingetPackageId | Out-Null }
    catch { $failedSearchRejected = $_.Exception.Message -like 'winget could not resolve the latest Python 3 package ID*' }
    Assert-Equal $failedSearchRejected $true 'failed Python WinGet search is rejected'

    # Migration: purge both superseded products first, install a missing CLI,
    # refresh developer and ordinary packages, and leave only the deliberately
    # fixed Speedtest CLI untouched.
    $script:RebootNeeded = $false
    $script:WingetCalls = @()
    $script:WingetSearchExitCode = 0
    $script:ExitCodes = @{
        'uninstall|Google.AntigravityIDE' = [int]0x8A150014
        'upgrade|Git.Git' = [int]0x8A15002B
    }
    $focusedDesired = @('Git.Git', 'Ookla.Speedtest.CLI', 'Google.Antigravity', 'Microsoft.VisualStudioCode') + $currentPackages
    $inventory = @(
        'Git.Git'
        'Ookla.Speedtest.CLI'
        'Google.Antigravity'
        'Google.AntigravityIDE'
        'SST.opencode'
        'SST.OpenCodeDesktop'
        'VSCodium.VSCodium'
        'ZedIndustries.Zed'
    )
    $result = Invoke-WingetPackageSet `
        -InstalledIds $inventory `
        -DesiredIds $focusedDesired `
        -PresenceOnlyIds $WingetPresenceOnlyPackages `
        -LegacyIds $WingetLegacyPackages

    $expectedCalls = @(
        'uninstall|--id|Google.AntigravityIDE|--exact|--source|winget|--silent|--accept-source-agreements|--disable-interactivity'
        'uninstall|--id|VSCodium.VSCodium|--exact|--source|winget|--silent|--accept-source-agreements|--disable-interactivity'
        'uninstall|--id|SST.opencode|--exact|--source|winget|--silent|--accept-source-agreements|--disable-interactivity'
        'uninstall|--id|SST.OpenCodeDesktop|--exact|--source|winget|--silent|--accept-source-agreements|--disable-interactivity'
        'install|--id|Microsoft.VisualStudioCode|--exact|--source|winget|--no-upgrade|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity'
        'install|--id|charmbracelet.crush|--exact|--source|winget|--no-upgrade|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity'
        'upgrade|--id|Git.Git|--exact|--source|winget|--include-unknown|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity'
        'upgrade|--id|ZedIndustries.Zed|--exact|--source|winget|--include-unknown|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity'
    )
    Assert-Equal ($script:WingetCalls -join "`n") ($expectedCalls -join "`n") 'migration command sequence and exact arguments'
    Assert-Equal ($result.Present -join ',') 'Ookla.Speedtest.CLI,Google.Antigravity' 'installed Speedtest CLI and self-updating Antigravity app are presence-only'
    Assert-Equal ($result.Installed -join ',') 'Microsoft.VisualStudioCode,charmbracelet.crush' 'missing desired packages are installed'
    Assert-Equal ($result.UpdatedOrCurrent -join ',') 'Git.Git,ZedIndustries.Zed' 'ordinary and current tools are refreshed, including an accepted no-update result'
    Assert-Equal ($result.RemovedLegacy -join ',') 'Google.AntigravityIDE,VSCodium.VSCodium,SST.opencode,SST.OpenCodeDesktop' 'legacy packages, including OpenCode CLI and desktop, are removed or already absent'
    Assert-Equal $result.Deferred.Count 0 'migration has no deferred operations'
    Assert-Equal $result.Failed.Count 0 'migration has no failed operations'

    # A converged second run checks every desired package except the explicit
    # presence-only exemption, without issuing an install or uninstall.
    $script:WingetCalls = @()
    $script:ExitCodes = @{}
    $result = Invoke-WingetPackageSet `
        -InstalledIds $focusedDesired `
        -DesiredIds $focusedDesired `
        -PresenceOnlyIds $WingetPresenceOnlyPackages `
        -LegacyIds $WingetLegacyPackages
    Assert-Equal $script:WingetCalls.Count ($currentPackages.Count + 2) 'second run refresh count'
    foreach ($call in $script:WingetCalls) {
        if ($call -notlike 'upgrade|*') {
            throw "ASSERT: converged run issued a non-upgrade command: $call"
        }
    }
    Assert-Equal ($result.UpdatedOrCurrent -join ',') ((@('Git.Git', 'Microsoft.VisualStudioCode') + $currentPackages) -join ',') 'second run refreshes ordinary and current packages'
    Assert-Equal ($result.Present -join ',') 'Ookla.Speedtest.CLI,Google.Antigravity' 'second run still skips only the presence-only packages'

    # Presence-only affects only an installed package; a missing exempt package
    # still receives the same exact-ID install as the rest of the desired set.
    $script:WingetCalls = @()
    $script:ExitCodes = @{}
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('Example.Unrelated') `
        -DesiredIds @('Ookla.Speedtest.CLI') `
        -PresenceOnlyIds @('Ookla.Speedtest.CLI')
    Assert-Equal ($script:WingetCalls -join "`n") 'install|--id|Ookla.Speedtest.CLI|--exact|--source|winget|--no-upgrade|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity' 'missing Speedtest CLI is installed exactly'
    Assert-Equal ($result.Installed -join ',') 'Ookla.Speedtest.CLI' 'missing presence-only package installs'

    # A typo in the exemption list cannot silently suppress updates for a
    # package outside the declared desired set.
    $invalidExemptionRejected = $false
    try {
        Invoke-WingetPackageSet `
            -InstalledIds @('Example.Unrelated') `
            -DesiredIds @('Git.Git') `
            -PresenceOnlyIds @('Example.NotDesired') | Out-Null
    }
    catch {
        if ($_.Exception.Message -notlike 'Presence-only WinGet package is not in the desired set:*') {
            throw
        }
        $invalidExemptionRejected = $true
    }
    Assert-Equal $invalidExemptionRejected $true 'invalid presence-only exemption is rejected'

    # A failed legacy removal is visible in the final result but does not stop
    # reconciliation of the supported replacement.
    $script:WingetCalls = @()
    $script:ExitCodes = @{ 'uninstall|VSCodium.VSCodium' = 7 }
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('VSCodium.VSCodium') `
        -DesiredIds @('Microsoft.VisualStudioCode') `
        -LegacyIds @('VSCodium.VSCodium')
    Assert-Equal ($result.Failed -join ',') 'uninstall VSCodium.VSCodium' 'failed purge is reported'
    Assert-Equal ($result.Installed -join ',') 'Microsoft.VisualStudioCode' 'replacement still installs after a failed purge'

    # winget refuses to remove a user-scope package from an elevated run; the
    # uninstall is retried unelevated and that result is what counts.
    $script:UnelevatedCalls = @()
    $script:UnelevatedResult = 0
    function Invoke-WingetUninstallUnelevated {
        param([string]$Id, [string]$Source)
        $script:UnelevatedCalls += "$Source|$Id"
        return $script:UnelevatedResult
    }
    $script:WingetCalls = @()
    $script:ExitCodes = @{ 'uninstall|VSCodium.VSCodium' = [int]$WingetUserScopeElevatedCode }
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('VSCodium.VSCodium') `
        -DesiredIds @('Microsoft.VisualStudioCode') `
        -LegacyIds @('VSCodium.VSCodium')
    Assert-Equal ($script:UnelevatedCalls -join ',') 'winget|VSCodium.VSCodium' 'user-scope refusal is retried unelevated'
    Assert-Equal ($result.RemovedLegacy -join ',') 'VSCodium.VSCodium' 'unelevated retry removes the user-scope package'
    Assert-Equal $result.Failed.Count 0 'a successful unelevated retry is not a failure'
    # When no unelevated retry is possible, the original refusal is reported.
    $script:UnelevatedCalls = @()
    $script:UnelevatedResult = $null
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('VSCodium.VSCodium') `
        -DesiredIds @('Microsoft.VisualStudioCode') `
        -LegacyIds @('VSCodium.VSCodium')
    Assert-Equal ($result.Failed -join ',') 'uninstall VSCodium.VSCodium' 'impossible unelevated retry still fails visibly'
    # Other uninstall failures are not retried.
    $script:UnelevatedCalls = @()
    $script:ExitCodes = @{ 'uninstall|VSCodium.VSCodium' = 7 }
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('VSCodium.VSCodium') `
        -DesiredIds @('Microsoft.VisualStudioCode') `
        -LegacyIds @('VSCodium.VSCodium')
    Assert-Equal $script:UnelevatedCalls.Count 0 'only the user-scope refusal is retried unelevated'

    # The same refusal on an upgrade (a portable user-scope package such as
    # Google.PlatformTools) is retried unelevated with the same arguments.
    $script:UpgradeCalls = @()
    $script:UpgradeResult = [int]0x8A15002B
    function Invoke-WingetUpgradeUnelevated {
        param([string]$Id, [string[]]$Arguments)
        $script:UpgradeCalls += "$Id=$($Arguments -join '|')"
        return $script:UpgradeResult
    }
    $script:WingetCalls = @()
    $script:ExitCodes = @{ 'upgrade|Google.PlatformTools' = [int]$WingetUserScopeElevatedCode }
    $result = Invoke-WingetPackageSet -InstalledIds @('Google.PlatformTools') -DesiredIds @('Google.PlatformTools')
    Assert-Equal ($script:UpgradeCalls -join ',') 'Google.PlatformTools=upgrade|--id|Google.PlatformTools|--exact|--source|winget|--include-unknown|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity' 'user-scope upgrade refusal is retried unelevated with the same arguments'
    Assert-Equal ($result.UpdatedOrCurrent -join ',') 'Google.PlatformTools' 'the unelevated upgrade result counts'
    Assert-Equal $result.Failed.Count 0 'a successful unelevated upgrade is not a failure'
    $script:UpgradeResult = $null
    $result = Invoke-WingetPackageSet -InstalledIds @('Google.PlatformTools') -DesiredIds @('Google.PlatformTools')
    Assert-Equal ($result.Failed -join ',') 'upgrade Google.PlatformTools' 'an impossible unelevated upgrade still fails visibly'
    $script:UpgradeCalls = @()
    $script:ExitCodes = @{ 'upgrade|Google.PlatformTools' = 7 }
    Invoke-WingetPackageSet -InstalledIds @('Google.PlatformTools') -DesiredIds @('Google.PlatformTools') 3>$null | Out-Null
    Assert-Equal $script:UpgradeCalls.Count 0 'only the user-scope upgrade refusal is retried unelevated'

    # An install refused because this account already has the package in user
    # scope (charmbracelet.crush) is retried unelevated too.
    $script:InstallCalls = @()
    function Invoke-WingetInstallUnelevated {
        param([string]$Id, [string[]]$Arguments)
        $script:InstallCalls += "$Id=$($Arguments -join '|')"
        return 0
    }
    $script:ExitCodes = @{ 'install|charmbracelet.crush' = [int]$WingetUserScopeElevatedCode }
    $result = Invoke-WingetPackageSet -InstalledIds @('Example.Unrelated') -DesiredIds @('charmbracelet.crush')
    Assert-Equal ($script:InstallCalls -join ',') 'charmbracelet.crush=install|--id|charmbracelet.crush|--exact|--source|winget|--no-upgrade|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity' 'user-scope install refusal is retried unelevated with the same arguments'
    Assert-Equal ($result.Installed -join ',') 'charmbracelet.crush' 'the unelevated install result counts'
    Assert-Equal $result.Failed.Count 0 'a successful unelevated install is not a failure'

    # Another signed-in user holding an MSIX package (Microsoft.WSL) defers the
    # upgrade to a later run instead of failing it.
    $script:ExitCodes = @{ 'upgrade|Microsoft.WSL' = [int]0x80073D25 }
    $result = Invoke-WingetPackageSet -InstalledIds @('Microsoft.WSL') -DesiredIds @('Microsoft.WSL') 3>$null
    Assert-Equal ($result.Deferred -join ',') 'upgrade Microsoft.WSL' 'a package in use by another user is deferred'
    Assert-Equal $result.Failed.Count 0 'a package in use by another user is not a failure'

    # A package whose manifest leaves updates to its own updater (Android
    # Studio) is current, not a failed upgrade.
    $script:WingetCalls = @()
    $script:ExitCodes = @{ 'upgrade|Google.AndroidStudio' = [int]0x8A150114 }
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('Google.AndroidStudio') `
        -DesiredIds @('Google.AndroidStudio')
    Assert-Equal ($result.UpdatedOrCurrent -join ',') 'Google.AndroidStudio' 'self-updating package is reported current'
    Assert-Equal $result.Failed.Count 0 'self-updating package is not a failed upgrade'
    # On an install the same code means nothing was installed.
    $script:WingetCalls = @()
    $script:ExitCodes = @{ 'install|Google.AndroidStudio' = [int]0x8A150114 }
    $result = Invoke-WingetPackageSet `
        -InstalledIds @() `
        -DesiredIds @('Google.AndroidStudio')
    Assert-Equal ($result.Failed -join ',') 'install Google.AndroidStudio' 'upgrade-not-supported on an install is a failure'

    # Store apps: an empty msstore inventory binds, and every command names
    # the msstore source.
    $script:WingetCalls = @()
    $script:ExitCodes = @{}
    $result = Invoke-WingetPackageSet `
        -InstalledIds @() `
        -DesiredIds @('9PFHDD62MXS1') `
        -Source msstore
    Assert-Equal ($script:WingetCalls -join "`n") 'install|--id|9PFHDD62MXS1|--exact|--source|msstore|--no-upgrade|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity' 'missing Store app installs from msstore'
    Assert-Equal ($result.Installed -join ',') '9PFHDD62MXS1' 'missing Store app is reported installed'
    $script:WingetCalls = @()
    $result = Invoke-WingetPackageSet `
        -InstalledIds @('9NM4T8B9JQZ1') `
        -DesiredIds @('9NM4T8B9JQZ1') `
        -Source msstore
    Assert-Equal ($script:WingetCalls -join "`n") 'upgrade|--id|9NM4T8B9JQZ1|--exact|--source|msstore|--include-unknown|--silent|--accept-package-agreements|--accept-source-agreements|--disable-interactivity' 'installed Store app is updated from msstore'

    # Native CLIs: each official installer runs, the command is verified, and
    # only then is the WinGet copy it replaces uninstalled. A failed install
    # keeps the WinGet copy.
    $nativeRoot = Join-Path ([IO.Path]::GetTempPath()) ("native-cli-test-{0}" -f [Guid]::NewGuid().ToString('N'))
    $savedRoots = @{
        USERPROFILE = $env:USERPROFILE; LOCALAPPDATA = $env:LOCALAPPDATA
        PROCESSOR_ARCHITECTURE = $env:PROCESSOR_ARCHITECTURE; PROCESSOR_ARCHITEW6432 = $env:PROCESSOR_ARCHITEW6432
    }
    $env:USERPROFILE = Join-Path $nativeRoot 'profile'
    $env:LOCALAPPDATA = Join-Path $nativeRoot 'local'
    $env:PROCESSOR_ARCHITECTURE = 'AMD64'
    $env:PROCESSOR_ARCHITEW6432 = $null
    $script:PathAdds = @()
    function Add-UserPathEntry {
        param([string]$Directory)
        $script:PathAdds += $Directory
        return $true
    }
    $script:InstallerRuns = @()
    $script:FailInstaller = ''
    function Invoke-NativeCliInstaller {
        param([hashtable]$Tool)
        $script:InstallerRuns += $Tool.Name
        if ($Tool.Name -eq $script:FailInstaller) { throw 'download failed' }
        $path = Get-NativeCliPath -Tool $Tool
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        Set-Content -LiteralPath $path -Value 'native'
    }
    function Test-NativeCliCommand {
        param([string]$Path)
        return (Get-Content -Raw -LiteralPath $Path).Trim() -eq 'native'
    }
    try {
        $script:WingetCalls = @()
        $script:ExitCodes = @{}
        $script:FailInstaller = 'Codex CLI'
        $native = Invoke-NativeCliSet -InstalledIds @('Anthropic.ClaudeCode', 'OpenAI.Codex', 'Git.Git') 3>$null
        Assert-Equal ($script:InstallerRuns -join ',') 'Claude Code,Codex CLI,Antigravity CLI' 'every native installer runs on x64'
        Assert-Equal ($script:WingetCalls -join "`n") 'uninstall|--id|Anthropic.ClaudeCode|--exact|--source|winget|--silent|--accept-source-agreements|--disable-interactivity' 'only the verified replacement retires its WinGet copy'
        Assert-Equal ($native.RetiredWinget -join ',') 'Anthropic.ClaudeCode' 'retired WinGet copies are reported'
        Assert-Equal ($native.Installed -join ',') 'Claude Code,Antigravity CLI' 'new native installs are reported'
        Assert-Equal ($native.Failed -join ',') 'install Codex CLI' 'a failed native install is reported'
        Assert-Equal $native.Skipped.Count 0 'nothing is skipped on x64'
        $localBin = Join-Path (Join-Path $env:USERPROFILE '.local') 'bin'
        Assert-Equal ($script:PathAdds -join ',') $localBin 'Claude Code (the .local\bin installer) asks for it on the user PATH'

        # -NoUpgrade keeps an existing native command without running its installer.
        $script:InstallerRuns = @()
        $script:WingetCalls = @()
        $script:FailInstaller = ''
        $native = Invoke-NativeCliSet -InstalledIds @() -NoUpgrade
        Assert-Equal ($script:InstallerRuns -join ',') 'Codex CLI' '-NoUpgrade runs only the missing installer'
        Assert-Equal ($native.Current -join ',') 'Claude Code,Antigravity CLI' '-NoUpgrade keeps present native commands'
        Assert-Equal $script:WingetCalls.Count 0 'no WinGet copies remain to retire'

        # ARM64 (native, even from an emulated x64 host): a tool gated to
        # other architectures is skipped rather than failed.
        $env:PROCESSOR_ARCHITECTURE = 'AMD64'
        $env:PROCESSOR_ARCHITEW6432 = 'ARM64'
        Assert-Equal (Test-NativeCliSupported -Tool @{ Name = 'x64 tool'; Architectures = @('AMD64') }) $false 'ARM64 skips a tool built for x64 only'
        Assert-Equal (Test-NativeCliSupported -Tool @{ Name = 'any' }) $true 'tools without an architecture list run everywhere'
        $env:PROCESSOR_ARCHITEW6432 = $null

        # goose purge: the CLI, Goose Desktop's tree (and an interrupted
        # update's copy) and its shortcut go; other tools and its settings stay.
        $programs = Join-Path $nativeRoot 'programs'
        function Get-StartMenuProgramsFolder { return $programs }
        $gooseDesktop = Join-Path $env:LOCALAPPDATA $GooseDesktopRelativePath
        $settings = Join-Path $nativeRoot 'roaming\Block\goose\config\config.yaml'
        foreach ($file in @((Join-Path $env:USERPROFILE $GooseCliRelativePath), (Join-Path $gooseDesktop 'Goose.exe'),
                (Join-Path "$gooseDesktop.lan-ipxe-old" 'Goose.exe'), (Join-Path $programs $GooseShortcutName), $settings)) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
            Set-Content -LiteralPath $file -Value 'x'
        }
        $claude = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
        Assert-Equal (Test-Path -LiteralPath $claude) $true 'the fixture has another tool beside goose'
        Assert-Equal (Get-GooseLeftover).Count 4 'every goose leftover is found'
        $purge = Invoke-GoosePurge
        Assert-Equal $purge.Removed.Count 4 'every goose leftover is removed'
        Assert-Equal $purge.Failed.Count 0 'the goose purge reports no failure'
        Assert-Equal (Get-GooseLeftover).Count 0 'no goose leftover remains'
        Assert-Equal ((Test-Path -LiteralPath $claude) -and (Test-Path -LiteralPath $settings)) $true 'the goose purge keeps other tools and goose''s settings'
        $purge = Invoke-GoosePurge
        Assert-Equal ($purge.Removed.Count + $purge.Failed.Count) 0 'the goose purge converges'
        $env:LOCALAPPDATA = ''
        Assert-Equal (Get-GooseLeftover).Count 0 'an unset LOCALAPPDATA is not a goose path'
    }
    finally {
        $env:USERPROFILE = $savedRoots.USERPROFILE
        $env:LOCALAPPDATA = $savedRoots.LOCALAPPDATA
        $env:PROCESSOR_ARCHITECTURE = $savedRoots.PROCESSOR_ARCHITECTURE
        $env:PROCESSOR_ARCHITEW6432 = $savedRoots.PROCESSOR_ARCHITEW6432
        Remove-Item -LiteralPath $nativeRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
finally {
    Remove-Item -Path Function:\global:winget -ErrorAction SilentlyContinue
}

Write-Output 'ALL WINGET MIGRATION ASSERTIONS PASSED'

# The OpenCode native-purge tests ride along with this CI-listed test.
& (Join-Path $PSScriptRoot 'Test-OpenCodePurge.ps1')
