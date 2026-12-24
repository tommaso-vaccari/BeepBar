<#
.SYNOPSIS
  Runs the Windows Core CI job's steps on this machine; .github/workflows/windows-core.yml calls
  this script, so there is one definition. The environment comes from scripts/windows/env.ps1 and
  the prerequisites are checked by scripts/windows/check.ps1 -Scope Core, the same scripts a
  developer runs (scripts/windows/bootstrap.ps1 installs what is missing).

.EXAMPLE
  ./scripts/ci-local.ps1                 # = "Windows Core x64" on this machine
  ./scripts/ci-local.ps1 -Arch arm64     # = "Windows Core arm64"
  ./scripts/ci-local.ps1 -Fast           # build + Core tests only, no DLL / C ABI / tray smokes

  See docs/ci.md.
#>
#Requires -Version 7.4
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

# --- Environment and prerequisites (the scripts developers run, issue #450) -------------------
# env.ps1: MSVC developer shell for $Arch (VS 2022 on x64) and SQLite from vcpkg, in this process.
# It throws on failure and returns at once in a session it already configured.
# check.ps1 first, so a machine missing several prerequisites gets the whole table, not env.ps1's first error.
Invoke-Step 'Prerequisites (scripts/windows/check.ps1 -Scope Core)' { & (Join-Path $PSScriptRoot 'windows/check.ps1') -Scope Core -Arch $Arch }
Write-Host "::group::Windows environment ($Arch): scripts/windows/env.ps1"
& (Join-Path $PSScriptRoot 'windows/env.ps1') -Arch $Arch
Write-Host '::endgroup::'

# --- Tests and smokes -------------------------------------------------------------------------
# One test at a time on both architectures. In parallel, Swift Testing starts all ~1,300 tests at
# once and the 4-core runners starve them: each waits most of the run (x64 median 120 s of 160 s) and
# the 10-second and one-minute limits fire first. Serially the whole run takes as long (arm64 158 s).
if ($Arch -eq 'arm64') {
    # No arm64 image has VS 2022, so the STL version gate is lifted for the C++ sources of
    # swift-crypto (BoringSSL), which use almost no STL.
    Invoke-Step 'Run the Core tests (arm64)' {
        swift test --no-parallel -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH -Xcc -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
    }
    return
}
Invoke-Step 'Build tests' { swift build --build-tests }
$filter = 'SyncCoordinatorEndToEndTests/(installsThousandFiles|distinguishesNewDownloads|aRunOfOneCourse|migratesLegacyPluginURL|secondRunWithNothingChanged)'
foreach ($config in @(@(), @('BB_NOSQLITESYNC'), @('BB_NOFILEFLUSH'), @('BB_NOSQLITESYNC','BB_NOFILEFLUSH'), @())) {
    foreach ($name in $config) { Set-Item "env:$name" '1' }
    Write-Host "EXPERIMENT config=[$($config -join ',')]"
    swift test --skip-build --no-parallel --filter $filter 2>&1 | Select-String 'passed after|failed after|Test run with'
    foreach ($name in $config) { Remove-Item "env:$name" }
}
return
if ($Fast) { return }
Invoke-Step 'Build the DLL' { swift build --product BeepbarCore }
Invoke-Step 'Verify C ABI cancellation' { python windows/headless-smoke/run.py }
Invoke-Step 'Verify the Win32 tray lifecycle and sample idle usage' { python windows/tray-spike/run.py }
