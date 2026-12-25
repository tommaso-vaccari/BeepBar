<#
.SYNOPSIS
Read-only check of the Windows development prerequisites for BeepBar (issue #450).

.DESCRIPTION
Prints one row per component (Name, Expected, Found, Status, Fix). Status is OK, MISSING (an
automatic fix exists, see bootstrap.ps1), MANUAL (a person must fix it), MISMATCH (another
version is installed and is never replaced automatically) or INFO (not a requirement).
Exits 0 when no required component is MISSING, MANUAL or MISMATCH, else 1.

Core scope: what `swift test` on the Core package needs (also on the GitHub runners after
env.ps1 or the workflow's MSVC step ran). Full scope adds the Windows app toolchain.

-Json prints only the rows as JSON, for bootstrap.ps1. -Smoke also runs env.ps1 and a filtered
`swift test`, and fails unless at least -SmokeMinTests tests ran. -SelfTest asserts the parsing
helpers and touches nothing else.
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [ValidateSet('Core', 'Full')][string]$Scope = 'Full',
    [ValidateSet('x64', 'arm64')][string]$Arch = $(if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'x64' }),
    [switch]$Json,
    [switch]$Smoke,
    [string]$SmokeFilter = 'AppLanguageTests',
    [int]$SmokeMinTests = 9,
    [switch]$SelfTest
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SwiftVersion = '6.2.1'
$WixVersion = '5.0.2'
$MinimumWindowsBuild = 22621
$VsComponentX64 = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
$VsComponentArm64 = 'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
$VsComponentSdk = 'Microsoft.VisualStudio.Component.Windows11SDK.22621'
$VsInstallCommand = 'winget install --id Microsoft.VisualStudio.2022.BuildTools -e --source winget --no-upgrade --override "--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.Tools.ARM64 --add Microsoft.VisualStudio.Component.Windows11SDK.22621"'
# --skip-dependencies: the manifest pulls Python 3.9 (out of support), Git and VCRedist, which are checked here.
$SwiftInstallCommand = "winget install --id Swift.Toolchain -e --version $SwiftVersion --source winget --no-upgrade --skip-dependencies --accept-package-agreements --accept-source-agreements"

# ---------------------------------------------------------------------------------------------
# Pure helpers: strings in, values out. Covered by -SelfTest.

function Get-SwiftVersionFromText([string]$Text) {
    if ($Text -match 'Swift version (\d+\.\d+(?:\.\d+)?)') { return $Matches[1] }
    return $null
}

function ConvertTo-LooseVersion([string]$Text) {
    if ($Text -match '(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?') {
        $parts = @($Matches[1], $Matches[2], $Matches[3], $Matches[4]) | Where-Object { $_ } | ForEach-Object { [int]$_ }
        if ($parts.Count -eq 2) { return [version]::new($parts[0], $parts[1]) }
        if ($parts.Count -eq 3) { return [version]::new($parts[0], $parts[1], $parts[2]) }
        return [version]::new($parts[0], $parts[1], $parts[2], $parts[3])
    }
    return $null
}

function Test-VersionAtLeast([string]$Found, [string]$Minimum) {
    $f = ConvertTo-LooseVersion $Found
    $m = ConvertTo-LooseVersion $Minimum
    return [bool]($f -and $m -and $f -ge $m)
}

function Get-DotnetSdk10FromText([string]$Text) {
    # `dotnet --list-sdks` lines look like "10.0.100 [C:\Program Files\dotnet\sdk]".
    $found = foreach ($line in $Text -split "`r?`n") { if ($line -match '^\s*(10\.0\.\d+)') { $Matches[1] } }
    return @($found) | Sort-Object { ConvertTo-LooseVersion $_ } | Select-Object -Last 1
}

function Get-WixVersionFromToolList([string]$Text) {
    # `dotnet tool list --global` rows look like "wix      5.0.2      wix".
    foreach ($line in $Text -split "`r?`n") { if ($line -match '^\s*wix\s+(\S+)') { return $Matches[1] } }
    return $null
}

function Resolve-GitBashPath([string]$GitExePath) {
    # Git Bash, never C:\Windows\System32\bash.exe (the WSL launcher).
    if (-not $GitExePath) { return $null }
    $dir = Split-Path $GitExePath -Parent
    if ($dir -match '\\mingw64\\bin$') { $dir = Split-Path $dir -Parent }
    return [IO.Path]::GetFullPath((Join-Path $dir '..\bin\bash.exe'))
}

function Resolve-VcpkgRoot([string[]]$Candidates) {
    # Same order as env.ps1: -VcpkgRoot, VCPKG_INSTALLATION_ROOT (GitHub runners), VCPKG_ROOT, %LOCALAPPDATA%\vcpkg.
    # A root ending in \VC\vcpkg is the VS-bundled vcpkg (no classic-mode installs) and is ignored.
    return $Candidates | Where-Object { $_ -and $_ -notmatch '\\VC\\vcpkg\\?$' } | Select-Object -First 1
}

function Get-BestWindowsSdkBuild([string[]]$IncludeDirNames) {
    $builds = foreach ($n in $IncludeDirNames) { if ($n -match '^10\.0\.(\d+)\.\d+$') { [int]$Matches[1] } }
    return @($builds) | Sort-Object | Select-Object -Last 1
}

if ($SelfTest) {
    $passed = 0
    function Assert-That([bool]$Condition, [string]$Message) {
        if (-not $Condition) { throw "Self-test failed: $Message" }
        $script:passed++
    }
    Assert-That ((Get-SwiftVersionFromText "Swift version 6.2.1 (swift-6.2.1-RELEASE)`nTarget: x86_64-unknown-windows-msvc") -eq '6.2.1') 'swift 6.2.1 parsed'
    Assert-That ((Get-SwiftVersionFromText "compnerd.org Swift version 6.2.1 (swift-6.2.1-RELEASE)`nTarget: aarch64-unknown-windows-msvc") -eq '6.2.1') 'prefixed swift 6.2.1 parsed'
    $other = Get-SwiftVersionFromText "Swift version 6.4.4 (swift-6.4.4-RELEASE)`nTarget: x86_64-unknown-windows-msvc"
    Assert-That ($other -eq '6.4.4' -and $other -ne $SwiftVersion) 'swift 6.4.4 is a mismatch'
    Assert-That ($null -eq (Get-SwiftVersionFromText 'swift: command not found')) 'garbage is not a swift version'
    Assert-That ($null -eq (Get-SwiftVersionFromText '')) 'empty is not a swift version'

    Assert-That ((Get-DotnetSdk10FromText "9.0.300 [C:\Program Files\dotnet\sdk]`r`n10.0.405 [C:\Program Files\dotnet\sdk]") -eq '10.0.405') 'sdk 10 found'
    Assert-That ((Get-DotnetSdk10FromText "10.0.100 [a]`n10.0.405 [a]`n10.0.20 [a]") -eq '10.0.405') 'highest sdk 10 picked'
    Assert-That ($null -eq (Get-DotnetSdk10FromText "8.0.411 [C:\Program Files\dotnet\sdk]`n9.0.300 [C:\Program Files\dotnet\sdk]")) 'only 9.x means no sdk 10'
    Assert-That ($null -eq (Get-DotnetSdk10FromText '')) 'no sdks'

    $toolList = "Package Id      Version      Commands`n-------------------------------------`n{0}      {1}        wix"
    Assert-That ((Get-WixVersionFromToolList ($toolList -f 'wix', '5.0.2')) -eq '5.0.2') 'wix 5.0.2 found'
    Assert-That ((Get-WixVersionFromToolList ($toolList -f 'wix', '7.0.1')) -eq '7.0.1') 'wix 7.0.1 found as other version'
    Assert-That ($null -eq (Get-WixVersionFromToolList ($toolList -f 'wixtoolset.foo', '1.0.0'))) 'other tool is not wix'
    Assert-That ($null -eq (Get-WixVersionFromToolList "Package Id      Version      Commands`n---------")) 'empty tool list'

    Assert-That ((ConvertTo-LooseVersion 'v14.50.35719.00') -eq [version]'14.50.35719.0') 'redist version parsed'
    Assert-That (Test-VersionAtLeast 'v14.50.35719.00' '14.28') 'redist 14.50 >= 14.28'
    Assert-That (-not (Test-VersionAtLeast 'v14.16.27033.00' '14.28')) 'redist 14.16 < 14.28'
    Assert-That (Test-VersionAtLeast '3.14.3' '3.9') 'python 3.14 >= 3.9 (numeric, not lexical)'
    Assert-That (-not (Test-VersionAtLeast '3.8.10' '3.9')) 'python 3.8 < 3.9'
    Assert-That (-not (Test-VersionAtLeast 'garbage' '3.9')) 'garbage is not >= anything'

    Assert-That ((Resolve-GitBashPath 'C:\Program Files\Git\cmd\git.exe') -eq 'C:\Program Files\Git\bin\bash.exe') 'git bash from cmd\git.exe'
    Assert-That ((Resolve-GitBashPath 'C:\Program Files\Git\mingw64\bin\git.exe') -eq 'C:\Program Files\Git\bin\bash.exe') 'git bash from mingw64\bin\git.exe'
    Assert-That ($null -eq (Resolve-GitBashPath '')) 'no git, no bash'

    Assert-That ((Resolve-VcpkgRoot @('', 'D:\vcpkg', 'C:\vcpkg', 'L:\vcpkg')) -eq 'D:\vcpkg') 'vcpkg root order'
    Assert-That ((Resolve-VcpkgRoot @($null, '', '', 'L:\vcpkg')) -eq 'L:\vcpkg') 'vcpkg root fallback'
    Assert-That ((Resolve-VcpkgRoot @('', 'C:\VS\VC\vcpkg', 'L:\vcpkg')) -eq 'L:\vcpkg') 'VS-bundled vcpkg ignored'

    Assert-That ((Get-BestWindowsSdkBuild @('10.0.19041.0', '10.0.22621.0', 'wdf')) -eq 22621) 'best sdk build'
    Assert-That ($null -eq (Get-BestWindowsSdkBuild @())) 'no sdk'

    "Self-test: $passed assertions passed."
    exit 0
}

# ---------------------------------------------------------------------------------------------
# Detection (read-only).

function Invoke-Tool([string]$Exe, [string[]]$Arguments = @()) {
    if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) { return [pscustomobject]@{ Ok = $false; Text = '' } }
    $global:LASTEXITCODE = 0
    try { $text = (& $Exe @Arguments 2>&1 | ForEach-Object { "$_" }) -join "`n" }
    catch { return [pscustomobject]@{ Ok = $false; Text = $_.Exception.Message } }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}

function Get-RegistryValue([string]$Path, [string]$Name) {
    $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
    if ($item) { return [string]$item.$Name }
    return $null
}

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Name, [string]$Expected, [string]$Found, [string]$Status, [bool]$Required, [string]$Fix = '', [bool]$NeedsAdmin = $false) {
    $rows.Add([pscustomobject][ordered]@{
            Name = $Name; Expected = $Expected; Found = $Found; Status = $Status
            Required = $Required; Fix = $Fix; NeedsAdmin = $NeedsAdmin
        })
}

$full = $Scope -eq 'Full'

# OS. The GitHub windows-2022 runner is Windows Server 2022 (build 20348), so the build minimum is
# a Full-scope (app) requirement; Core only reports it.
$build = [Environment]::OSVersion.Version.Build
if ($build -ge $MinimumWindowsBuild) {
    Add-Row 'OS' "Windows 11 build >= $MinimumWindowsBuild" "build $build" 'OK' $full
} elseif ($full) {
    Add-Row 'OS' "Windows 11 build >= $MinimumWindowsBuild" "build $build" 'MISMATCH' $true 'manual: update to Windows 11 22H2 or later'
} else {
    Add-Row 'OS' "Windows 11 build >= $MinimumWindowsBuild (Full scope)" "build $build" 'INFO' $false
}

# Git: never installed by these scripts.
$git = Get-Command git -ErrorAction SilentlyContinue
$gitVersion = Invoke-Tool git @('--version')
if ($git -and $gitVersion.Ok) {
    Add-Row 'Git' 'Git for Windows' "$($gitVersion.Text.Trim()) ($($git.Source))" 'OK' $true
} else {
    Add-Row 'Git' 'Git for Windows' 'not found' 'MANUAL' $true 'manual: install Git for Windows (winget install --id Git.Git -e --source winget --no-upgrade)'
}

# Python 3 >= 3.9, via the py launcher or a real python (the Store stub exits non-zero). Never installed.
$pythonFound = $null
$pyResult = Invoke-Tool py @('-3', '-c', 'import sys; print("%d.%d.%d" % sys.version_info[:3])')
if ($pyResult.Ok -and (Test-VersionAtLeast $pyResult.Text '3.9')) { $pythonFound = "py -3: $($pyResult.Text.Trim())" }
if (-not $pythonFound) {
    $pythonResult = Invoke-Tool python @('-c', 'import sys; print("%d.%d.%d" % sys.version_info[:3])')
    if ($pythonResult.Ok -and (Test-VersionAtLeast $pythonResult.Text '3.9')) { $pythonFound = "python: $($pythonResult.Text.Trim())" }
}
if ($pythonFound) {
    Add-Row 'Python' 'Python >= 3.9' $pythonFound 'OK' $true
} else {
    Add-Row 'Python' 'Python >= 3.9' 'not found' 'MANUAL' $true 'manual: install Python from python.org or winget install --id Python.PythonInstallManager -e --source winget --no-upgrade'
}

# Visual Studio. x64 needs VS 2022: Swift 6.2.1's Clang 19 predates the VS 2026 STL. No arm64 runner
# has VS 2022, so arm64 accepts any VS with the ARM64 tools (same rule as env.ps1).
$installerDir = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer'
$vswhere = Join-Path $installerDir 'vswhere.exe'
function Get-VsInstance([string[]]$Filter) {
    if (-not (Test-Path $vswhere)) { return @() }
    $r = Invoke-Tool $vswhere (@('-products', '*', '-property', 'installationPath') + $Filter)
    if (-not $r.Ok) { return @() }
    return @($r.Text -split "`n" | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })
}
$vs2022 = @(Get-VsInstance @('-version', '[17.0,18.0)'))
if ($Arch -eq 'arm64') {
    $toolsComponent = $VsComponentArm64
    $vsExpected = 'Visual Studio with VC.Tools.ARM64'
    $vsWithTools = @(Get-VsInstance @('-requires', $toolsComponent))
} else {
    $toolsComponent = $VsComponentX64
    $vsExpected = 'Visual Studio 2022 (17.x) with VC.Tools.x86.x64'
    $vsWithTools = @(Get-VsInstance @('-version', '[17.0,18.0)', '-requires', $toolsComponent))
}
function Get-VsModifyCommand([string]$Component) {
    return "& '$(Join-Path $installerDir 'vs_installer.exe')' modify --installPath '$($vs2022[0])' --add $Component --quiet --norestart"
}
if ($vsWithTools.Count -gt 0) {
    Add-Row 'VS' $vsExpected $vsWithTools[0] 'OK' $true
} elseif ($vs2022.Count -gt 0) {
    # An existing installation is never modified by these scripts.
    Add-Row 'VS' $vsExpected "$($vs2022[0]) without $toolsComponent" 'MANUAL' $true "manual: $(Get-VsModifyCommand $toolsComponent)" $true
} else {
    $found = if (Test-Path $vswhere) { 'no matching installation' } else { 'not installed (no vswhere)' }
    Add-Row 'VS' $vsExpected $found 'MISSING' $true $VsInstallCommand $true
}

# Windows SDK: any SDK >= 10.0.22621 with its headers (the VS component installs 22621).
$kitsInclude = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include'
$sdkDirs = @(Get-ChildItem $kitsInclude -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName 'um\Windows.h') } | ForEach-Object Name)
$sdkBuild = Get-BestWindowsSdkBuild $sdkDirs
if ($sdkBuild -and $sdkBuild -ge $MinimumWindowsBuild) {
    Add-Row 'WindowsSDK' "Windows SDK >= 10.0.$MinimumWindowsBuild" "10.0.$sdkBuild.0" 'OK' $true
} elseif ($vs2022.Count -gt 0) {
    $found = if ($sdkBuild) { "10.0.$sdkBuild.0" } else { 'not found' }
    Add-Row 'WindowsSDK' "Windows SDK >= 10.0.$MinimumWindowsBuild" $found 'MANUAL' $true "manual: $(Get-VsModifyCommand $VsComponentSdk)" $true
} else {
    $found = if ($sdkBuild) { "10.0.$sdkBuild.0" } else { 'not found' }
    Add-Row 'WindowsSDK' "Windows SDK >= 10.0.$MinimumWindowsBuild" "$found (installed with VS)" 'MISSING' $true $VsInstallCommand $true
}

# Swift 6.2.1 exactly. Toolchains installed but not on PATH are reported, not used.
$swiftResult = Invoke-Tool swift @('--version')
$swiftFound = if ($swiftResult.Ok) { Get-SwiftVersionFromText $swiftResult.Text } else { $null }
$toolchains = @(foreach ($base in @((Join-Path $env:LOCALAPPDATA 'Programs\Swift\Toolchains'), (Join-Path $env:ProgramFiles 'Swift\Toolchains'))) {
        Get-ChildItem $base -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName
    })
$wantedToolchains = @($toolchains | Where-Object { (Split-Path $_ -Leaf) -like "$SwiftVersion*" })
if ($swiftFound -eq $SwiftVersion) {
    Add-Row 'Swift' "Swift $SwiftVersion" "Swift $swiftFound" 'OK' $true
} elseif ($swiftFound) {
    Add-Row 'Swift' "Swift $SwiftVersion" "Swift $swiftFound on PATH" 'MISMATCH' $true "manual: Swift $swiftFound is not replaced automatically; install $SwiftVersion and put it first on PATH"
} elseif ($wantedToolchains.Count -gt 0) {
    Add-Row 'Swift' "Swift $SwiftVersion" "not on PATH; toolchains: $($wantedToolchains -join ', ')" 'MANUAL' $true 'manual: open a new terminal (installer PATH changes) or add the toolchain''s usr\bin to PATH'
} else {
    $found = if ($toolchains.Count -gt 0) { "not found; other toolchains: $($toolchains -join ', ')" } else { 'not found' }
    Add-Row 'Swift' "Swift $SwiftVersion" $found 'MISSING' $true $SwiftInstallCommand $true
}

# vcpkg, and sqlite3 for the triplet (installed by env.ps1 inside the VS dev shell).
$vcpkgRoot = Resolve-VcpkgRoot @($env:VCPKG_INSTALLATION_ROOT, $env:VCPKG_ROOT, (Join-Path $env:LOCALAPPDATA 'vcpkg'))
$vcpkgExe = Join-Path $vcpkgRoot 'vcpkg.exe'
# The Fix strings run inside single-quoted PowerShell strings (bootstrap.ps1 executes them).
# Escapes every quote variant the tokenizer accepts (also U+2018-U+201B, e.g. D’Amico).
$vcpkgRootQuoted = [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($vcpkgRoot)
$vcpkgBootstrapCommand = "& '$(Join-Path $vcpkgRootQuoted 'bootstrap-vcpkg.bat')' -disableMetrics"
if (Test-Path $vcpkgExe) {
    Add-Row 'vcpkg' 'vcpkg' $vcpkgRoot 'OK' $true
} elseif (Test-Path (Join-Path $vcpkgRoot '.vcpkg-root')) {
    Add-Row 'vcpkg' 'vcpkg' "$vcpkgRoot (checkout not bootstrapped)" 'MISSING' $true $vcpkgBootstrapCommand
} elseif (Test-Path $vcpkgRoot) {
    Add-Row 'vcpkg' 'vcpkg' "$vcpkgRoot exists but is not a vcpkg checkout" 'MANUAL' $true "manual: move $vcpkgRoot aside or set VCPKG_ROOT to a vcpkg checkout"
} else {
    Add-Row 'vcpkg' 'vcpkg' "not found at $vcpkgRoot" 'MISSING' $true "git clone https://github.com/microsoft/vcpkg '$vcpkgRootQuoted'; if (`$LASTEXITCODE -eq 0) { $vcpkgBootstrapCommand }"
}
$triplet = "$Arch-windows"
if (Test-Path (Join-Path $vcpkgRoot "installed\$triplet\lib\sqlite3.lib")) {
    Add-Row 'sqlite3' "sqlite3:$triplet" 'installed' 'OK' $false
} else {
    Add-Row 'sqlite3' "sqlite3:$triplet" 'not installed yet' 'INFO' $false "pwsh -NoProfile -File scripts/windows/env.ps1 -Arch $Arch (installs it)"
}

if ($full) {
    # VC++ Redistributable >= 14.28 for the architecture. An older one is never upgraded in place.
    $redist = Get-RegistryValue "HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$Arch" 'Version'
    $redistExpected = "VC++ Redistributable $Arch >= 14.28"
    if (Test-VersionAtLeast $redist '14.28') {
        Add-Row 'VCRedist' $redistExpected $redist 'OK' $true
    } elseif ($redist) {
        Add-Row 'VCRedist' $redistExpected $redist 'MISMATCH' $true "manual: winget upgrade --id Microsoft.VCRedist.2015+.$Arch -e --source winget" $true
    } else {
        Add-Row 'VCRedist' $redistExpected 'not found' 'MISSING' $true "winget install --id Microsoft.VCRedist.2015+.$Arch -e --source winget --no-upgrade" $true
    }

    # .NET 10 SDK (other SDKs side by side are fine).
    $sdks = Invoke-Tool dotnet @('--list-sdks')
    $sdk10 = if ($sdks.Ok) { Get-DotnetSdk10FromText $sdks.Text } else { $null }
    if ($sdk10) {
        Add-Row 'DotNetSDK' '.NET SDK 10.0.x' $sdk10 'OK' $true
    } else {
        $found = if ($sdks.Ok -and $sdks.Text.Trim()) { ($sdks.Text -split "`n" | ForEach-Object { ($_ -split ' ')[0] }) -join ', ' } elseif ($sdks.Ok) { 'no SDK (runtime only)' } else { 'dotnet not found' }
        Add-Row 'DotNetSDK' '.NET SDK 10.0.x' $found 'MISSING' $true 'winget install --id Microsoft.DotNet.SDK.10 -e --source winget --no-upgrade' $true
    }

    # WiX 5.0.2 as a global dotnet tool. Another version is never updated or downgraded.
    $tools = Invoke-Tool dotnet @('tool', 'list', '--global')
    $wix = if ($tools.Ok) { Get-WixVersionFromToolList $tools.Text } else { $null }
    if ($wix -eq $WixVersion) {
        Add-Row 'WiX' "wix $WixVersion (dotnet global tool)" "wix $wix" 'OK' $true
    } elseif ($wix) {
        Add-Row 'WiX' "wix $WixVersion (dotnet global tool)" "wix $wix" 'MISMATCH' $true "manual: wix $wix is not changed automatically (dotnet tool update --global wix --version $WixVersion)"
    } else {
        $found = if ($tools.Ok) { 'not installed' } else { 'dotnet tool unavailable (needs a .NET SDK)' }
        # --add-source: a user NuGet.Config without sources (seen on a real machine) blocks the install;
        # adding nuget.org (added to, not replacing, configured sources) for this one command leaves
        # that config untouched.
        Add-Row 'WiX' "wix $WixVersion (dotnet global tool)" $found 'MISSING' $true "dotnet tool install --global wix --version $WixVersion --add-source https://api.nuget.org/v3/index.json"
    }

    # WebView2 Runtime: per-machine (either registry view) or per-user.
    $clientKey = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $webView2 = @("HKLM:\SOFTWARE\WOW6432Node\$clientKey", "HKLM:\SOFTWARE\$clientKey", "HKCU:\Software\$clientKey") |
        ForEach-Object { Get-RegistryValue $_ 'pv' } | Where-Object { $_ -and $_ -ne '0.0.0.0' } | Select-Object -First 1
    if ($webView2) {
        Add-Row 'WebView2' 'WebView2 Runtime' $webView2 'OK' $true
    } else {
        Add-Row 'WebView2' 'WebView2 Runtime' 'not found' 'MISSING' $true 'winget install --id Microsoft.EdgeWebView2Runtime -e --source winget --no-upgrade' $true
    }

    $devMode = Get-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' 'AllowDevelopmentWithoutDevLicense'
    if ($devMode -eq '1') {
        Add-Row 'DeveloperMode' 'Developer Mode on' 'on' 'OK' $true
    } else {
        Add-Row 'DeveloperMode' 'Developer Mode on' 'off' 'MANUAL' $true 'manual: Settings > System > For developers > Developer Mode'
    }

    Add-Row 'WindowsAppSDK' 'Windows App SDK 2.x' 'provided by NuGet (self-contained app, pinned by #468)' 'INFO' $false
}

$failed = @($rows | Where-Object { $_.Required -and $_.Status -in 'MISSING', 'MANUAL', 'MISMATCH' })

if ($Json) {
    ConvertTo-Json -InputObject @($rows) -Depth 3
    exit ([int]($failed.Count -gt 0))
}

$rows | Format-Table Name, Expected, Found, Status -Wrap | Out-String -Width 220 | Write-Output
foreach ($row in $rows | Where-Object { $_.Status -ne 'OK' -and $_.Fix }) {
    $admin = if ($row.NeedsAdmin) { ' [admin]' } else { '' }
    Write-Output "$($row.Name) [$($row.Status)]$admin -> $($row.Fix)"
}
if ($failed.Count -gt 0) {
    Write-Output "`n$Scope scope ($Arch): $($failed.Count) required component(s) not ready: $($failed.Name -join ', ')."
    if ($Smoke) { Write-Output 'Smoke test skipped: prerequisites missing.' }
    exit 1
}
Write-Output "`n$Scope scope ($Arch): all required components ready."
if (-not $Smoke) { exit 0 }

# ---------------------------------------------------------------------------------------------
# Smoke: env.ps1, a filtered `swift test`, and the completeness check. A filter matching zero
# tests exits 0, so the test count is what decides.
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$bash = Resolve-GitBashPath $(if ($git) { $git.Source } else { '' })
if (-not $bash -or -not (Test-Path $bash)) { throw "Git Bash not found (looked for '$bash')." }
& (Join-Path $PSScriptRoot 'env.ps1') -Arch $Arch
$log = Join-Path ([IO.Path]::GetTempPath()) "beepbar-smoke-$PID.log"
Push-Location $repoRoot
try {
    swift test --filter $SmokeFilter 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $log
    $testExit = $LASTEXITCODE
    & $bash scripts/checks/check-test-run-complete.sh ($log -replace '\\', '/') 1 $SmokeMinTests
    $completeExit = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($testExit -ne 0) { Write-Output "Smoke failed: swift test exited $testExit (log: $log)."; exit 1 }
if ($completeExit -ne 0) { Write-Output "Smoke failed: fewer than $SmokeMinTests tests ran or a run was incomplete (log: $log)."; exit 1 }
Write-Output "Smoke passed (log: $log)."
exit 0
