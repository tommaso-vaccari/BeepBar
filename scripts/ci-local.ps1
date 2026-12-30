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

  ./scripts/ci-local.ps1 -BuildOnly      # compile tests and DLL, run nothing
  ./scripts/ci-local.ps1 -SkipBuild      # after -BuildOnly: tests and smokes, no rebuild (CI splits them so)

  See docs/ci.md.
#>
#Requires -Version 7.4
param(
    [ValidateSet('x64', 'arm64')] [string] $Arch = 'x64',
    [switch] $Fast,
    [switch] $BuildOnly,
    [switch] $SkipBuild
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
Invoke-Step 'Engine stays headless (scripts/checks/check-engine-imports.sh)' { & $gitBash scripts/checks/check-engine-imports.sh }

# --- Environment and prerequisites (the scripts developers run, issue #450) -------------------
# env.ps1: MSVC developer shell for $Arch (VS 2022 on x64) and SQLite from vcpkg, in this process.
# It throws on failure and returns at once in a session it already configured.
# check.ps1 first, so a machine missing several prerequisites gets the whole table, not env.ps1's first error.
Invoke-Step 'Prerequisites (scripts/windows/check.ps1 -Scope Core)' { & (Join-Path $PSScriptRoot 'windows/check.ps1') -Scope Core -Arch $Arch }
Write-Host "::group::Windows environment ($Arch): scripts/windows/env.ps1"
& (Join-Path $PSScriptRoot 'windows/env.ps1') -Arch $Arch
Write-Host '::endgroup::'

# --- Tests and smokes -------------------------------------------------------------------------
# Parallel and serial passes: scripts/windows/test.ps1. No arm64 image has VS 2022, so there the STL
# version gate is lifted for the C++ sources of swift-crypto (BoringSSL), which use almost no STL.
$buildFlags = @(
    # Match the macOS gate: CI needs debug information for crashes, but has no editor to use the index (#960).
    # Use the same flags for both build products so the DLL build can reuse the test build's objects.
    if ($env:CI -eq 'true') { '--disable-index-store' }
    if ($Arch -eq 'arm64') { '-Xcxx', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH', '-Xcc', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH' }
)
if ($BuildOnly) {
    Invoke-Step 'Build the Core tests' { swift build --build-tests @buildFlags }
    Invoke-Step 'Build the DLL' { swift build --product BeepbarCore @buildFlags }
    return
}
$env:BEEPBAR_SKIP_BUILD = if ($SkipBuild) { '1' } else { '' }
Invoke-Step "Build and run the Core tests ($Arch)" { & (Join-Path $PSScriptRoot 'windows/test.ps1') @buildFlags }
if ($Fast -or $Arch -eq 'arm64') { return }
if (-not $SkipBuild) { Invoke-Step 'Build the DLL' { swift build --product BeepbarCore @buildFlags } }
Invoke-Step 'Verify C ABI cancellation' { python windows/headless-smoke/run.py }
