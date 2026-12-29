# Upgrades the PUBLISHED previous release, with a profile in its data folder, to the MSI being released, through that
# release's own BeepBarUpdate.exe (#475). The other checks only ever upgrade a payload to itself. Disposable machines
# only: it replaces the user's BeepBar data. No fixed sleeps.
#
# Not covered: the published app's WinSparkle reading the real feed with the real key (only after publication).
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [ValidateSet('x64', 'arm64')] [string]$Arch,
    [Parameter(Mandatory)] [string]$Msi,
    [Parameter(Mandatory)] [string]$Payload
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'msi-common.ps1')

$Msi = (Resolve-Path $Msi).Path
$Payload = (Resolve-Path $Payload).Path
$version = [regex]::Match((Split-Path -Leaf $Msi), '\d+\.\d+\.\d+').Value
# The one place that names the previous release (windows/release/README.md).
$previous = Get-Content -Raw (Join-Path $PSScriptRoot 'previous-release.json') | ConvertFrom-Json
$old = $previous.version

Check (-not (Test-Path $install) -and @(Get-Entry).Count -eq 0) 'no BeepBar installed before the test'
Check ($env:CI -eq 'true' -or -not (Test-Path $data)) 'no user data to lose'
Remove-Item $data, 'HKCU:\Software\BeepBar' -Recurse -Force -ErrorAction SilentlyContinue

$work = Join-Path ($env:RUNNER_TEMP ?? $env:TEMP) "upgrade-$([Guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Force $work, $data
$oldMsi = Join-Path $work "BeepBar-$old-windows-$Arch.msi"
$url = "https://github.com/tommaso-vaccari/BeepBar/releases/download/v$old/BeepBar-windows-$Arch.msi"
Write-Host "--- download $url"
try { Invoke-WebRequest $url -OutFile $oldMsi -TimeoutSec 60 -MaximumRetryCount 2 -RetryIntervalSec 2 }
catch { throw "FAILED: cannot download the previous release from $url : $_" }
Check ((Get-FileHash $oldMsi -Algorithm SHA256).Hash -eq $previous.sha256.$Arch) "the download is the published $old installer"

Write-Host "--- install $old and give it a profile"
Check ((Invoke-Msi /i $oldMsi 'previous-install') -eq 0) "installs $old"
Check-Version $old

# A profile as $old leaves it. The token is made up: without a courses folder or a window BeepBar asks WeBeep nothing,
# and no version deletes a rejected token, only a sign-out or an uninstall does. The automatic check is off, or $old
# would read the real feed.
$prefix = 'io.github.tvaccari.beepbar.'
$settings = [ordered]@{
    "${prefix}onboarding-completed.v1" = $true
    "${prefix}language.v1" = 'it'
    "${prefix}moodle-site.v1" = 'polimi'
    "${prefix}auto-sync.v1" = $false
    "${prefix}auto-sync-interval.v1" = 3600
    "${prefix}notifications-enabled.v1" = $false
    "${prefix}agent-access.v1" = $true
}
$look = [ordered]@{ Theme = 2; Home = 4; Palette = 2; IsSetUp = $true; ChecksForUpdates = $false; Language = 'it'; TourSeen = $true; Materials = 0 }
$settings | ConvertTo-Json | Set-Content (Join-Path $data 'settings.json')
$look | ConvertTo-Json | Set-Content (Join-Path $data 'look.json')
'{"Grid":true,"Progress":0}' | Set-Content (Join-Path $data 'panel.json')
$token = 'smoke-upgrade-token'
Add-Type -AssemblyName System.Security
$credential = Join-Path $data 'credential.dpapi'
[IO.File]::WriteAllBytes($credential, [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($token), $null, 'CurrentUser'))

# The watched marks and places, in the schema of RecordingsSeenStore.swift.
$database = Join-Path $data 'recordings-seen-v2.sqlite'
$seed = @'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE baseline(owner INTEGER, course TEXT, year INTEGER, legacy INTEGER NOT NULL, PRIMARY KEY(owner,course,year)) WITHOUT ROWID;
CREATE TABLE seen(owner INTEGER, course TEXT, year INTEGER, id TEXT, PRIMARY KEY(owner,course,year,id)) WITHOUT ROWID;
CREATE TABLE legacy_seen(owner INTEGER, id TEXT, PRIMARY KEY(owner,id)) WITHOUT ROWID;
CREATE TABLE migrated(owner INTEGER PRIMARY KEY);
CREATE TABLE progress(owner INTEGER, course TEXT, year INTEGER, id TEXT, furthest REAL NOT NULL, completed INTEGER, blocked INTEGER NOT NULL, PRIMARY KEY(owner,course,year,id)) WITHOUT ROWID;
INSERT INTO seen VALUES(1,'course',2026,'watched');
INSERT INTO progress VALUES(1,'course',2026,'watched',1.0,1,0);
INSERT INTO progress VALUES(1,'course',2026,'halfway',0.5,NULL,0);
""")
db.commit()
'@
$dump = 'import sqlite3, sys; db = sqlite3.connect(sys.argv[1]); print([(t, db.execute(f"SELECT * FROM {t} ORDER BY 1, 2").fetchall()) for t in ("seen", "progress")])'
python -c $seed $database
Check ($LASTEXITCODE -eq 0) 'the database is seeded'
$rows = python -c $dump $database
$blob = (Get-FileHash $credential).Hash

# The command line answers `settings` only once BeepBar has read the profile: agents allowed, and a sign-in that
# decrypts. The values are not the defaults (sync-interval 480, notifications on), so they can only come from the file.
function Wait-Answer([string]$What) {
    $null = Wait-Until { $script:answer = (& (Join-Path $install 'beepbar-cli.exe') settings) -join ''; $LASTEXITCODE -eq 0 } $What
    $read = @{}
    foreach ($item in ($script:answer | ConvertFrom-Json).items) { $read[$item.key] = $item.value }
    Check ($read['sync-interval'] -eq '60' -and $read['notifications'] -eq 'off') "$What with the settings of the profile ($script:answer)"
}
function Get-Installed { @(Get-Process BeepBar -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) }
function Stop-App($App) {
    $null = [Smoke.Win32]::PostMessage((Find-HostWindow $App.Id), 0x0010, 0, 0) # WM_CLOSE: BeepBar quits
    Check ($App.WaitForExit(30000)) 'BeepBar quits'
}

$started = Get-Date
$app = Start-App
Wait-Answer "$old to answer"

Write-Host "--- update to $version through the $old helper"
# As UpdateHelper.Start of the installed version does: its helper, copied next to the downloaded MSI.
$update = New-Item -ItemType Directory -Force (Join-Path $work 'update') | ForEach-Object FullName
$newMsi = Join-Path $update (Split-Path -Leaf $Msi)
Copy-Item $Msi $newMsi
$helperExe = Join-Path $update 'BeepBarUpdate.exe'
Copy-Item (Join-Path $install 'BeepBarUpdate.exe') $helperExe
$helper = Start-Process $helperExe -ArgumentList $app.Id, "`"$newMsi`"", '1' -WorkingDirectory $update -PassThru
$null = $helper.Handle
try {
    Stop-App $app
    Check ($helper.WaitForExit(90000)) 'the helper finishes'
    Check ($helper.ExitCode -eq 0) "the helper reports success ($($helper.ExitCode))"
}
finally {
    $log = Join-Path $data 'Logs\update-install.log'
    if (-not $helper.HasExited -or $helper.ExitCode -ne 0) {
        if (Test-Path $log) { Get-Content $log -Tail 40 }
        $helper.Kill($true)
    }
}
Check-Version $version

Check-Files

$back = Wait-Until { $running = @(Get-Installed); if ($running.Count -eq 1) { $running[0] } } 'the new version to be started'
$null = $back.Handle
$command = (Get-CimInstance Win32_Process -Filter "ProcessId = $($back.Id)").CommandLine
Check ($command -match '--background' -and $command -notmatch '--update-failed') "started again in the background ($command)"
$null = Wait-Until { Find-HostWindow $back.Id } 'the new version to be up'
Wait-Answer "$version to answer with the old profile"
Stop-App $back
Check ($back.ExitCode -eq 0) ('it ends by itself (0x{0:X8})' -f $back.ExitCode)
$crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error', '.NET Runtime'; StartTime = $started } -ErrorAction SilentlyContinue |
    Where-Object Message -Match 'BeepBar')
$crashes | ForEach-Object { Write-Host $_.Message }
Check ($crashes.Count -eq 0) 'Windows recorded no crash'

Write-Host '--- the profile is as it was'
Check ((Test-Path $credential) -and (Get-FileHash $credential).Hash -eq $blob) 'the saved sign-in is untouched'
Check ([Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($credential), $null, 'CurrentUser')) -eq $token) 'and still decrypts'
Check ((python -c $dump $database) -ceq $rows) 'the watched lessons and places are as before'
foreach ($file in @{ Name = 'settings.json'; Seeded = $settings }, @{ Name = 'look.json'; Seeded = $look }) {
    $now = Get-Content -Raw (Join-Path $data $file.Name) | ConvertFrom-Json -AsHashtable
    foreach ($key in $file.Seeded.Keys) { Check ($now.Contains($key) -and $now[$key] -eq $file.Seeded[$key]) "$($file.Name) kept $key" }
}
Check ((Get-Content -Raw (Join-Path $data 'panel.json')).Trim() -eq '{"Grid":true,"Progress":0}') 'panel.json is untouched'
Check (-not (Get-ChildItem $data -Filter 'settings.json.corrupt-*')) 'the new version could read the settings'

Check ((Invoke-Msi /x $Msi 'upgrade-uninstall') -eq 0) 'uninstalls'
# The next check must not start from this profile.
Remove-Item $work, $data -Recurse -Force -ErrorAction SilentlyContinue
"### Upgrade from the published $old ($Arch): profile kept, updated by its own helper" |
    Tee-Object -Append -FilePath ($env:GITHUB_STEP_SUMMARY ?? "$logs\summary.md")
exit 0
