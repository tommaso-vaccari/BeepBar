# Configures the current process for building BeepBar Core on Windows: MSVC developer shell,
# SQLite from vcpkg and a working Python. Run it (no dot-sourcing needed) before swift:
#   ./scripts/windows/env.ps1; swift test --filter X
# Nothing persistent is changed. In CI (GITHUB_ENV set) the entries later steps need are also
# written to GITHUB_PATH/GITHUB_ENV.
#Requires -Version 7.4
param(
    [ValidateSet('x64', 'arm64')]
    [string]$Arch = $(if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'x64' }),
    [string]$VcpkgRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Fail([string]$Message) {
    throw "$Message Run scripts/windows/bootstrap.ps1 to install the missing prerequisites."
}

if ($env:BEEPBAR_WINDOWS_ENV -eq $Arch) {
    Write-Host "BeepBar Windows environment ($Arch) already configured in this session."
    return
}
if ($env:BEEPBAR_WINDOWS_ENV) {
    # A second developer shell on top of the first would mix the two architectures' tools.
    throw "This session is already configured for $env:BEEPBAR_WINDOWS_ENV; open a new pwsh session for $Arch."
}

if (-not (Get-Command swift -ErrorAction SilentlyContinue)) { Fail 'swift not found on PATH.' }
$swiftVersion = (& swift --version 2>&1 | Out-String).Trim()
if ($swiftVersion -notmatch 'Swift version 6\.2\.1\b') {
    Fail "Swift 6.2.1 is required, found: $swiftVersion."
}

# The runner's vcpkg (VCPKG_INSTALLATION_ROOT) wins in CI. A VCPKG_ROOT ending in \VC\vcpkg is the
# VS-bundled vcpkg (a VS developer shell sets it), which does not support classic-mode installs.
$vcpkgRoot = @($VcpkgRoot, $env:VCPKG_INSTALLATION_ROOT, $env:VCPKG_ROOT, "$env:LOCALAPPDATA\vcpkg") |
    Where-Object { $_ -and $_ -notmatch '\\VC\\vcpkg\\?$' } | Select-Object -First 1
# vcpkg.exe warns when VCPKG_ROOT (set by a VS developer shell) names another checkout than its own.
$env:VCPKG_ROOT = $vcpkgRoot
$vcpkg = Join-Path $vcpkgRoot 'vcpkg.exe'
if (-not (Test-Path $vcpkg)) { Fail "vcpkg.exe not found in $vcpkgRoot." }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { Fail "vswhere.exe not found at $vswhere." }
$vsArch = @{ x64 = 'amd64'; arm64 = 'arm64' }[$Arch]
$vswhereArgs = @('-latest', '-products', '*', '-property', 'installationPath')
if ($Arch -eq 'x64') {
    # Swift 6.2.1's Clang 19 predates the VS 2026 STL, so x64 stays on VS 2022. No arm64 image
    # has VS 2022; arm64 builds lift the STL version gate instead (see windows-core.yml).
    $vswhereArgs += @('-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-version', '[17.0,18.0)')
} else {
    $vswhereArgs += @('-requires', 'Microsoft.VisualStudio.Component.VC.Tools.ARM64')
}
$visualStudio = & $vswhere @vswhereArgs | Select-Object -First 1
if (-not $visualStudio) {
    Fail "Visual Studio C++ $Arch tools not found$(if ($Arch -eq 'x64') { ' (VS 2022 required)' })."
}

# The developer shell scripts call vswhere.exe by name; GitHub runners have it on PATH, a fresh
# Build Tools install does not ("vswhere.exe is not recognized").
$env:PATH = "$(Split-Path $vswhere);$env:PATH"
# Launch-VsDevShell is Microsoft's script and is not written for strict mode, which child scopes
# inherit. It sets the environment of the whole process, so this scope does not limit it.
& {
    Set-StrictMode -Off
    & (Join-Path $visualStudio 'Common7\Tools\Launch-VsDevShell.ps1') -Arch $vsArch -HostArch $vsArch -SkipAutomaticLocation
}

$triplet = "$Arch-windows"
$sqlite = Join-Path $vcpkgRoot "installed\$triplet"
# Classic-mode `vcpkg install` never upgrades an installed package, so skip it: even as a no-op, or
# restoring from vcpkg's binary cache, it spends ~30 s on a fresh CI runner that restored `installed`.
$missing = 'include\sqlite3.h', 'lib\sqlite3.lib', 'bin\sqlite3.dll' | Where-Object { -not (Test-Path (Join-Path $sqlite $_)) }
if ($missing) {
    & $vcpkg install "sqlite3:$triplet"
    if ($LASTEXITCODE -ne 0) { throw "vcpkg install sqlite3:$triplet failed with exit code $LASTEXITCODE." }
}
$vcBin = Join-Path $env:VCToolsInstallDir "bin\Host$Arch\$Arch"
$env:PATH = "$vcBin;$sqlite\bin;$env:PATH"
$env:INCLUDE = "$sqlite\include;$env:INCLUDE"
$env:LIB = "$sqlite\lib;$env:LIB"

if ($env:GITHUB_ENV) {
    $vcBin, "$sqlite\bin" | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
    "INCLUDE=$env:INCLUDE", "LIB=$env:LIB", "LIBPATH=$env:LIBPATH" |
        Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
} else {
    # Without a real python the Store alias in WindowsApps answers instead; it exits non-zero when
    # given arguments. The py launcher still finds an installed Python, so its directory goes first on PATH.
    $pythonBroken = $true
    if (Get-Command python -CommandType Application -ErrorAction SilentlyContinue) {
        & python -c 'import sys' 2>$null
        $pythonBroken = $LASTEXITCODE -ne 0
    }
    if ($pythonBroken -and (Get-Command py -ErrorAction SilentlyContinue)) {
        $pyExe = & py -3 -c 'import sys;print(sys.executable)'
        if ($LASTEXITCODE -eq 0 -and $pyExe) { $env:PATH = "$(Split-Path $pyExe);$env:PATH" }
    }
}

$env:BEEPBAR_WINDOWS_ENV = $Arch
Write-Host "BeepBar Windows environment ($Arch)"
Write-Host "  Visual Studio: $visualStudio"
Write-Host "  vcpkg root:    $vcpkgRoot"
Write-Host "  triplet:       $triplet"
Write-Host "  swift:         $(($swiftVersion -split "`n")[0])"
