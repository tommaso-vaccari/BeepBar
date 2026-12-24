# Updates an installed BeepBar through the real WinSparkle flow (#475): local feed, throwaway EdDSA key, two test
# builds. Checks that the new version comes back, that a tampered file and an older version are not installed, and
# that a failed installer leaves the old version running. Disposable machines only. No fixed sleeps.
#Requires -Version 7.4
param(
    [ValidateSet('x64', 'arm64')] [string]$Arch = 'x64',
    [Parameter(Mandatory)] [string]$WorkDir,
    # As in build-msi.ps1.
    [Parameter(Mandatory)] [string]$FFmpeg,
    # The restart after an install has failed only some of the time before (#640): one pass proves little.
    [int]$Repeat = 5
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'msi-common.ps1')

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$FFmpeg = (Resolve-Path $FFmpeg).Path
$work = New-Item -ItemType Directory -Force $WorkDir | ForEach-Object FullName
$feed = New-Item -ItemType Directory -Force (Join-Path $work 'feed') | ForEach-Object FullName
$port = 8765
$base = "http://127.0.0.1:$port"
$old = '4.0.99'
$new = '4.1.0'
$report = Join-Path $work 'update-test.log'
Check (-not (Test-Path $install) -and @(Get-Entry).Count -eq 0) 'no BeepBar installed before the test'

# A key that exists only in this run. windows_release.py signs only with the key its Info.plist names.
$keys = python -c "import base64; from cryptography.hazmat.primitives import serialization as s; from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey as K; k=K.generate(); b=lambda x: base64.b64encode(x).decode(); print(b(k.private_bytes(s.Encoding.Raw, s.PrivateFormat.Raw, s.NoEncryption()))); print(b(k.public_key().public_bytes(s.Encoding.Raw, s.PublicFormat.Raw)))"
$env:BEEPBAR_UPDATE_TEST_KEY = $keys[0]
$public = $keys[1]
$plist = Join-Path $work 'Info.plist'
Set-Content $plist "<?xml version=`"1.0`" encoding=`"UTF-8`"?><plist version=`"1.0`"><dict><key>SUPublicEDKey</key><string>$public</string></dict></plist>"

$msis = @{}
foreach ($v in $old, $new) {
    & (Join-Path $PSScriptRoot 'build-msi.ps1') -Arch $Arch -Version $v -FFmpeg $FFmpeg -OutputDir (Join-Path $work $v) `
        -Property "BeepBarUpdateTest=true", "BeepBarUpdateFeed=$base/appcast.xml", "BeepBarUpdateKey=$public"
    $msis[$v] = Join-Path $work "$v\BeepBar-$v-windows-$Arch.msi"
}
Set-Location $repo

# The release pipeline's guard must refuse these builds.
$refused = $false
try { & (Join-Path $PSScriptRoot 'check-release-app.ps1') -AppDir (Join-Path $work "$new\app") } catch { Write-Host "refused: $_"; $refused = $true }
Check $refused 'a test build is refused for release'

# Signs $File as $Version and makes it the feed. $Tamper changes one byte after signing.
# The runner is Windows Server 2022 (build 20348), older than the minimum of the real feed.
function Publish-Feed([string]$Version, [string]$File, [switch]$Tamper) {
    Get-ChildItem $feed | Remove-Item
    $served = Join-Path $feed "BeepBar-$Version-windows-$Arch.msi"
    Copy-Item $File $served
    python (Join-Path $repo 'scripts\windows_release.py') appcast --version $Version --tag test --repository test/test `
        --download-base $base --key-env BEEPBAR_UPDATE_TEST_KEY --info-plist $plist --installer-arguments /passive --minimum-windows 10.0 `
        --archive "$Arch=$served" --output (Join-Path $feed 'appcast.xml') | Out-Host
    Check ($LASTEXITCODE -eq 0) "feed offers $Version"
    if ($Tamper) {
        $bytes = [IO.File]::ReadAllBytes($served)
        $middle = [int]($bytes.Length / 2)
        $bytes[$middle] = $bytes[$middle] -bxor 1
        [IO.File]::WriteAllBytes($served, $bytes)
    }
}

# The first line of the app's report that matches, once there is one.
function Wait-Report([string]$Pattern, [int]$Seconds = 120) {
    Wait-Until { if (Test-Path $report) { Get-Content $report | Where-Object { $_ -match $Pattern } | Select-Object -First 1 } } "the app to report '$Pattern'" $Seconds
}

function Get-Installed { @(Get-Process BeepBar -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) }

function Start-Update([string]$Case, [switch]$Window) {
    Write-Host "--- $Case"
    Check ((Invoke-Msi /i $msis[$old] "$Case-install") -eq 0) "installs $old"
    Remove-Item $report -ErrorAction SilentlyContinue
    $env:BEEPBAR_TEST_UPDATE_LOG = $report
    Start-App -Window:$Window
}

# The restarted app is as the old one was: in the tray only, or with its window.
function Check-Restored([int]$ProcessId, [bool]$Window) {
    $command = (Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId").CommandLine
    if ($Window) {
        Check ($command -notmatch '--background') "restarted with a window asked for ($command)"
        $null = Wait-Until { (Get-Process -Id $ProcessId).MainWindowHandle -ne 0 } 'the window of the restarted app'
    }
    else { Check ($command -match '--background') "restarted in the background ($command)" }
}

function Stop-Update([string]$Msi) {
    Get-Installed | Stop-Process -Force
    Get-Installed | ForEach-Object { $null = $_.WaitForExit(30000) }
    Check ((Invoke-Msi /x $Msi 'update-uninstall') -eq 0) 'uninstalls'
}

# msiexec /passive reports a failure in a box that waits for OK.
function Close-InstallerErrors {
    foreach ($msiexec in Get-Process msiexec -ErrorAction SilentlyContinue) {
        $window = [IntPtr]::Zero
        while (($window = [Smoke.Win32]::FindWindowEx([IntPtr]::Zero, $window, '#32770', [NullString]::Value)) -ne [IntPtr]::Zero) {
            $owner = 0u
            $null = [Smoke.Win32]::GetWindowThreadProcessId($window, [ref]$owner)
            if ($owner -eq $msiexec.Id) { $null = [Smoke.Win32]::PostMessage($window, 0x111, 1, 0) } # WM_COMMAND, IDOK
        }
    }
}

$server = Start-Process python -ArgumentList '-m', 'http.server', $port, '--bind', '127.0.0.1', '--directory', "`"$feed`"" `
    -PassThru -RedirectStandardError (Join-Path $work 'server.log') -RedirectStandardOutput (Join-Path $work 'server.out')
try {
    $null = Wait-Until { try { $c = [Net.Sockets.TcpClient]::new('127.0.0.1', $port); $c.Dispose(); $true } catch { $false } } 'the local feed'

    Publish-Feed $new $msis[$new]
    foreach ($run in 1..$Repeat) {
        $window = $run % 2 -eq 0
        $app = Start-Update "update-$run" -Window:$window
        Check ($app.WaitForExit(120000)) 'the old version quits for the installer'
        # Written by the new version after it started: it is running, not only created.
        $line = Wait-Report "^no-update $([regex]::Escape($new)) " 180
        $id = [int]($line -split ' ')[2]
        $running = @(Get-Installed)
        Check ($running.Count -eq 1 -and $running[0].Id -eq $id) 'exactly the new version is running'
        Check-Restored $id $window
        Check ((Get-CimInstance Win32_Process -Filter "ProcessId = $id").CommandLine -notmatch '--update-failed') 'not reported as failed'
        Check-Version $new
        Stop-Update $msis[$new]
    }

    Publish-Feed $new $msis[$new] -Tamper
    $app = Start-Update 'tampered'
    $null = Wait-Report '^error '
    Check (-not (Test-Path $report) -or -not (Select-String -Path $report -Pattern '^downloaded' -Quiet)) 'a tampered download is never handed to the app'
    Check (-not $app.HasExited) 'the app keeps running'
    Check-Version $old
    Stop-Update $msis[$old]

    Publish-Feed '4.0.0' $msis[$old]
    $app = Start-Update 'older'
    $null = Wait-Report '^no-update '
    Check (-not $app.HasExited) 'an older version is not offered'
    Check-Version $old
    Stop-Update $msis[$old]

    $broken = Join-Path $work 'broken.msi'
    Set-Content $broken 'not an installer'
    Publish-Feed '5.0.0' $broken
    foreach ($window in $false, $true) {
        $app = Start-Update "failed-installer-$window" -Window:$window
        Check ($app.WaitForExit(120000)) 'the app quits for the installer'
        $back = Wait-Until {
            Close-InstallerErrors
            Get-CimInstance Win32_Process -Filter "Name = 'BeepBar.exe'" | Where-Object { $_.CommandLine -match '--update-failed' }
        } 'the old version to come back' 180
        $null = Wait-Until { Find-HostWindow ([int]$back.ProcessId) } 'the old version to be up'
        Check-Restored ([int]$back.ProcessId) $window
        Check-Version $old
        Stop-Update $msis[$old]
    }
}
finally {
    $server.Kill()
    Remove-Item Env:BEEPBAR_UPDATE_TEST_KEY, Env:BEEPBAR_TEST_UPDATE_LOG -ErrorAction SilentlyContinue
    foreach ($log in $report, (Join-Path $data 'Logs\update-install.log'), (Join-Path $work 'server.log')) {
        if (Test-Path $log) { Write-Host "--- $log"; Get-Content $log -Tail 40 }
    }
}
