<#
.SYNOPSIS
  Runs the Windows Core CI job's steps on this machine; .github/workflows/windows-core.yml calls
  this script, so there is one definition. Needs the Swift 6.2.1 toolchain on PATH, Visual Studio
  with the C++ tools for the architecture, and vcpkg (VCPKG_INSTALLATION_ROOT or `vcpkg` on PATH).

.EXAMPLE
  ./scripts/ci-local.ps1                 # = "Windows Core x64" on this machine
  ./scripts/ci-local.ps1 -Arch arm64     # = "Windows Core arm64" (serial tests)
  ./scripts/ci-local.ps1 -Fast           # build + Core tests only, no DLL / C ABI / tray smokes

  See docs/ci.md.
#>
param(
    [ValidateSet('x64', 'arm64')] [string] $Arch = 'x64',
    [switch] $Fast
)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

function Invoke-Step([string] $Name, [scriptblock] $Block) {
    Write-Host "::group::$Name"
    & $Block
    if ($LASTEXITCODE -ne 0) { throw "$Name failed with exit code $LASTEXITCODE" }
    Write-Host '::endgroup::'
}

# --- Text checks, before any toolchain work ---------------------------------------------------
# Git's own bash (from `git --exec-path`), not whatever `bash` is first on PATH (WSL's in System32).
$gitBash = Join-Path (git --exec-path) '..\..\..\bin\bash.exe'
Invoke-Step 'Engine stays headless (scripts/check-engine-imports.sh)' { & $gitBash scripts/check-engine-imports.sh }

# --- Visual Studio dev shell and SQLite (vcpkg) ---------------------------------------------
$vsArch = if ($Arch -eq 'arm64') { 'arm64' } else { 'amd64' }
$component = if ($Arch -eq 'arm64') { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$visualStudio = & $vswhere -latest -products '*' -requires $component -property installationPath
if (!$visualStudio) { throw "Visual Studio C++ $Arch tools not found" }
& (Join-Path $visualStudio 'Common7\Tools\Launch-VsDevShell.ps1') -Arch $vsArch -HostArch $vsArch -SkipAutomaticLocation

$triplet = "$Arch-windows"
$vcpkgRoot = if ($env:VCPKG_INSTALLATION_ROOT) { $env:VCPKG_INSTALLATION_ROOT } else { Split-Path (Get-Command vcpkg).Source }
Invoke-Step "vcpkg install sqlite3:$triplet" { vcpkg install "sqlite3:$triplet" }
$sqlite = Join-Path $vcpkgRoot "installed\$triplet"
$hostDir = if ($Arch -eq 'arm64') { 'Hostarm64\arm64' } else { 'Hostx64\x64' }
$env:PATH = "$(Join-Path $env:VCToolsInstallDir "bin\$hostDir");$sqlite\bin;$env:PATH"
$env:INCLUDE = "$sqlite\include;$env:INCLUDE"
$env:LIB = "$sqlite\lib;$env:LIB"

# --- Tests and smokes -------------------------------------------------------------------------
if ($Arch -eq 'arm64') {
    # One test at a time: in parallel, the 4-core arm64 runner starved tests whose 10-second
    # "never reached" timeout then fired first (BoundedScriptCallTests, every test ~41 s). No
    # arm64 image has VS 2022, so the STL version gate is lifted for the C++ sources of
    # swift-crypto (BoringSSL), which use almost no STL.
    Invoke-Step 'Run the Core tests (arm64)' {
        swift test --no-parallel -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH -Xcc -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
    }
    return
}
Invoke-Step 'Build and run supported Core tests' { swift test }
if ($Fast) { return }
Invoke-Step 'Build the DLL' { swift build --product BeepbarCore }
Invoke-Step 'Verify C ABI cancellation' { python windows/headless-smoke/run.py }
Invoke-Step 'Verify the Win32 tray lifecycle and sample idle usage' { python windows/tray-spike/run.py }
