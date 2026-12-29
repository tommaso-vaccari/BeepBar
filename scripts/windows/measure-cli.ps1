# Size and start time of beepbar-cli.exe, built both ways that add no runtime to install (#595): NativeAOT, and
# self-contained beside the app, sharing its runtime. BeepBar must not be running and agent access must be off.
#   ./scripts/windows/measure-cli.ps1 -Arch x64 -AppDir publish/x64 -OutputDir out
#Requires -Version 7.4
param(
    [ValidateSet('x64', 'arm64')] [string]$Arch = 'x64',
    [Parameter(Mandatory)] [string]$AppDir,
    [Parameter(Mandatory)] [string]$OutputDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$platform = $Arch -eq 'arm64' ? 'ARM64' : 'x64'
$out = New-Item -ItemType Directory -Force $OutputDir | ForEach-Object FullName
$aot = Join-Path $out 'aot'
$shared = Join-Path $out 'shared'
if (Test-Path $shared) { Remove-Item -Recurse -Force $shared }
Copy-Item -Recurse $AppDir $shared

function Measure-Folder($path) { (Get-ChildItem $path -Recurse -File | Where-Object Extension -ne '.pdb' | Measure-Object Length -Sum).Sum }
function Measure-Start($exe) {
    $PSNativeCommandUseErrorActionPreference = $false
    $times = 1..21 | ForEach-Object {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $answer = & $exe courses
        $watch.Stop()
        if ($LASTEXITCODE -ne 1 -or "$answer" -notmatch 'agent_access_disabled') { throw "unexpected answer ($LASTEXITCODE): $answer" }
        $watch.Elapsed.TotalMilliseconds
    }
    [math]::Round(($times | Sort-Object)[10], 1)
}

dotnet publish windows/app/BeepBar.Cli -c Release -r "win-$Arch" -p:Platform=$platform -p:PublishAot=true -o $aot | Out-Host
$before = Measure-Folder $shared
dotnet publish windows/app/BeepBar.Cli -c Release -r "win-$Arch" -p:Platform=$platform --self-contained true -p:PublishReadyToRun=true -o $shared | Out-Host

$report = @(
    "| beepbar-cli $Arch | added to the install | median start, 21 runs |"
    '|---|---|---|'
    "| NativeAOT | $([math]::Round((Measure-Folder $aot) / 1MB, 2)) MB | $(Measure-Start (Join-Path $aot 'beepbar-cli.exe')) ms |"
    "| self-contained beside the app | $([math]::Round(((Measure-Folder $shared) - $before) / 1MB, 2)) MB | $(Measure-Start (Join-Path $shared 'beepbar-cli.exe')) ms |"
)
$report | Out-Host
if ($env:GITHUB_STEP_SUMMARY) { $report | Add-Content $env:GITHUB_STEP_SUMMARY }
# Every start above ends with 1 (the app is not there to answer), and the step would take the last one as its own.
exit 0
