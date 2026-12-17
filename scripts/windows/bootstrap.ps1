<#
.SYNOPSIS
Installs the missing Windows development prerequisites for BeepBar (issue #450).

.DESCRIPTION
Without -Apply this is a dry run: it prints the ordered plan and changes nothing.
With -Apply it runs only the automatic steps (components check.ps1 reports as MISSING), in the
order VS, Windows SDK, VC redist, Swift, vcpkg, .NET SDK, WiX, WebView2, each only if still
missing, and stops at the first failure with its exit code. MANUAL and MISMATCH components are
never touched: they are printed and make the final exit code 1. Then, if the Core checks pass,
env.ps1 installs sqlite3 through vcpkg.

The script never elevates itself; winget asks for elevation (UAC) where an installer needs it.
All detection lives in check.ps1; this script only acts on its -Json rows.

-Only restricts the run to the named components (check.ps1 row names, e.g. -Only vcpkg,WiX).
#>
#Requires -Version 7.4
[CmdletBinding()]
param(
    [switch]$Apply,
    [ValidateSet('x64', 'arm64')][string]$Arch = $(if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'x64' }),
    [string[]]$Only
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Installers and git write progress to stderr; only exit codes decide.
$PSNativeCommandUseErrorActionPreference = $false

$pwsh = [Environment]::ProcessPath
$check = Join-Path $PSScriptRoot 'check.ps1'
$envScript = Join-Path $PSScriptRoot 'env.ps1'
$order = @('VS', 'WindowsSDK', 'VCRedist', 'Swift', 'vcpkg', 'DotNetSDK', 'WiX', 'WebView2')
$notReady = @('MISSING', 'MANUAL', 'MISMATCH')

function Get-CheckRows {
    $out = & $pwsh -NoProfile -File $check -Json -Scope Full -Arch $Arch
    if ($LASTEXITCODE -notin 0, 1) { throw "check.ps1 -Json failed with exit code $LASTEXITCODE" }
    return @(($out -join "`n") | ConvertFrom-Json)
}

function Update-ProcessPath {
    # Installers update the machine and user PATH in the registry, not this process. Append the
    # new entries for this process only (read-only on the registry).
    $current = @($env:Path -split ';' | Where-Object { $_ })
    $registry = @([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
    $added = @($registry -split ';' | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) } | Where-Object { $_ -notin $current } | Select-Object -Unique)
    if ($added.Count -gt 0) { $env:Path = ($current + $added) -join ';' }
}

$rows = Get-CheckRows

# `pwsh -File bootstrap.ps1 -Only vcpkg,wix` passes one string; split it.
$Only = @($Only | Where-Object { $_ } | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$unknown = @($Only | Where-Object { $_ -notin $rows.Name })
if ($unknown.Count -gt 0) {
    Write-Output "Unknown component(s) for -Only: $($unknown -join ', '). Valid names: $($rows.Name -join ', ')."
    exit 2
}
$selected = @($rows | Where-Object { $Only.Count -eq 0 -or $_.Name -in $Only })

$automatic = @($selected | Where-Object { $_.Status -eq 'MISSING' } | Sort-Object { $order.IndexOf($_.Name) })
$manual = @($selected | Where-Object { $_.Required -and $_.Status -eq 'MANUAL' })
$mismatch = @($selected | Where-Object { $_.Required -and $_.Status -eq 'MISMATCH' })
$sqlite = @($selected | Where-Object { $_.Name -eq 'sqlite3' -and $_.Status -ne 'OK' })
$envCommand = "pwsh -NoProfile -File scripts/windows/env.ps1 -Arch $Arch"

if ($automatic.Count + $manual.Count + $mismatch.Count + $sqlite.Count -eq 0) {
    Write-Output 'Nothing to install: every selected component is ready.'
    exit 0
}

$mode = if ($Apply) { 'apply' } else { 'dry run, nothing will change' }
Write-Output "Plan for $Arch ($mode):"
$step = 0
foreach ($row in $automatic) {
    $step++
    $admin = if ($row.NeedsAdmin) { 'yes (winget asks for UAC)' } else { 'no' }
    Write-Output (" {0}. {1}: automatic, needs admin: {2}" -f $step, $row.Name, $admin)
    Write-Output "    why: expected $($row.Expected), found $($row.Found)"
    Write-Output "    run: $($row.Fix)"
}
if ($sqlite.Count -gt 0) {
    $step++
    Write-Output (" {0}. sqlite3: automatic once the Core checks pass, needs admin: no" -f $step)
    Write-Output "    why: expected $($sqlite[0].Expected), found $($sqlite[0].Found)"
    Write-Output "    run: $envCommand"
}
if ($manual.Count -gt 0) {
    Write-Output 'Manual steps (never done by this script):'
    foreach ($row in $manual) {
        $admin = if ($row.NeedsAdmin) { ' [admin]' } else { '' }
        Write-Output "  - $($row.Name): expected $($row.Expected), found $($row.Found)$admin"
        Write-Output "    $($row.Fix)"
    }
}
if ($mismatch.Count -gt 0) {
    Write-Output 'Other version installed (never replaced by this script):'
    foreach ($row in $mismatch) {
        Write-Output "  - $($row.Name): expected $($row.Expected), found $($row.Found)"
        Write-Output "    $($row.Fix)"
    }
}

if (-not $Apply) {
    Write-Output 'Dry run: nothing changed. Run again with -Apply to execute the automatic steps.'
    exit 0
}

$installed = $false
# Installers change PATH and SDKROOT persistently; this process does not see all of it, so every
# exit after an install says so (a rerun in this terminal would report stale results).
function Exit-Bootstrap([int]$Code) {
    if ($installed) { Write-Output 'Open a NEW terminal before running scripts/windows/env.ps1: installers changed PATH/SDKROOT and this terminal does not see them.' }
    exit $Code
}
$sqliteSkipped = $false
foreach ($planned in $automatic) {
    $row = Get-CheckRows | Where-Object { $_.Name -eq $planned.Name }
    if ($row.Status -ne 'MISSING') {
        Write-Output "==> $($row.Name): now $($row.Status), skipped."
        continue
    }
    if ($row.NeedsAdmin) { Write-Warning "$($row.Name) needs administrator rights: approve the UAC prompt winget opens." }
    Write-Output "==> $($row.Name): $($row.Fix)"
    $global:LASTEXITCODE = 0
    & ([scriptblock]::Create($row.Fix))
    if ($LASTEXITCODE -ne 0) {
        Write-Output "$($row.Name) failed with exit code $LASTEXITCODE; stopping."
        if ($row.Name -in 'VS', 'WindowsSDK') { Write-Output 'Visual Studio may require a restart: reboot, then run bootstrap.ps1 again.' }
        Exit-Bootstrap $LASTEXITCODE
    }
    $installed = $true
    Update-ProcessPath
}

if ($sqlite.Count -gt 0) {
    Write-Output '==> Core check before installing sqlite3:'
    & $pwsh -NoProfile -File $check -Scope Core -Arch $Arch
    if ($LASTEXITCODE -ne 0) {
        Write-Output 'sqlite3 not installed: the Core checks do not pass yet.'
        $sqliteSkipped = $true
    } else {
        Write-Output "==> sqlite3: $envCommand"
        & $pwsh -NoProfile -File $envScript -Arch $Arch
        if ($LASTEXITCODE -ne 0) {
            Write-Output "env.ps1 failed with exit code $LASTEXITCODE; stopping."
            Exit-Bootstrap $LASTEXITCODE
        }
    }
}

$left = @(Get-CheckRows | Where-Object { ($Only.Count -eq 0 -or $_.Name -in $Only) -and $_.Required -and $_.Status -in $notReady })
$exitCode = 0
if ($left.Count -gt 0) {
    Write-Output "Still not ready: $(($left | ForEach-Object { "$($_.Name) ($($_.Status))" }) -join ', '). Then run check.ps1."
    $exitCode = 1
}
if ($sqliteSkipped) {
    Write-Output 'sqlite3 is still missing: fix the Core checks above, then run bootstrap.ps1 again.'
    $exitCode = 1
}
if ($exitCode -eq 0) { Write-Output 'Done: every selected component is ready.' }
Exit-Bootstrap $exitCode
