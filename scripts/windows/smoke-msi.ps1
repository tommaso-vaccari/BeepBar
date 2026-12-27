# Installs, launches, upgrades and uninstalls the MSI for real (#474). Disposable machines only: it refuses to
# run over an existing BeepBar. No fixed sleeps: it waits on processes, and polls with a deadline for what
# Windows cannot signal (a window of another process, a registry value).
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [string]$Msi,
    [Parameter(Mandatory)] [string]$LowerMsi,
    [Parameter(Mandatory)] [string]$Payload
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Msi = (Resolve-Path $Msi).Path
$LowerMsi = (Resolve-Path $LowerMsi).Path
$Payload = (Resolve-Path $Payload).Path
$version = [regex]::Match((Split-Path -Leaf $Msi), '\d+\.\d+\.\d+').Value
$lower = [regex]::Match((Split-Path -Leaf $LowerMsi), '\d+\.\d+\.\d+').Value

. (Join-Path $PSScriptRoot 'msi-common.ps1')

# Every staged file is installed, byte for byte, and nothing else is.
function Check-Files {
    $hashes = { param($root) Get-ChildItem $root -Recurse -File | ForEach-Object { "$([IO.Path]::GetRelativePath($root, $_.FullName)) $((Get-FileHash $_.FullName).Hash)" } | Sort-Object }
    $difference = @(Compare-Object (& $hashes $Payload) (& $hashes $install))
    $difference | ForEach-Object { Write-Host "  $($_.SideIndicator) $($_.InputObject)" }
    Check ($difference.Count -eq 0) 'installed files match the staged folder'
}

Check (-not (Test-Path $install) -and @(Get-Entry).Count -eq 0) 'no BeepBar installed before the test'

# Stand-ins for the user's data and courses: nothing may touch them.
$course = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'BeepBar smoke course'
$sentinels = @((Join-Path $data 'smoke-sentinel.txt'), (Join-Path $data 'credential.dpapi.txt'), (Join-Path $data 'recordings-session.dpapi.txt'), (Join-Path $course 'notes.txt'))
foreach ($file in $sentinels) {
    $null = New-Item -ItemType Directory -Force (Split-Path $file)
    Set-Content $file 'mine'
}

Write-Host "--- install $lower"
Check ((Invoke-Msi /i $LowerMsi 'install') -eq 0) 'silent install exits 0'
$installSeconds = $elapsed
Check-Version $lower
Check-Files
Check (Test-Path $shortcut) 'Start menu shortcut'
$item = (New-Object -ComObject Shell.Application).Namespace((Split-Path $shortcut)).ParseName('BeepBar.lnk')
Check ($item.ExtendedProperty('System.AppUserModel.ID') -eq 'BeepBar.App') 'shortcut carries the AUMID'

Write-Host '--- launch'
$app = Start-App
foreach ($module in 'BeepbarCore.dll', 'swiftCore.dll') {
    $loaded = $app.Modules | Where-Object ModuleName -eq $module | Select-Object -First 1
    Check ($loaded -and $loaded.FileName -eq (Join-Path $install $module)) "$module is loaded from the install folder"
}
$null = Wait-Until { (Get-Item $runKey).Property -contains 'BeepBar' } 'the open-at-login item'
# It runs on this machine, whatever its architecture: enhanced audio starts it from here.
# Several lines come back as an array, and -match on an array is no Boolean: one string.
Check ("$(& (Join-Path $install 'ffmpeg.exe') -version)" -match '^ffmpeg version') 'ffmpeg.exe runs from the install folder'
# Agents are not allowed, and BeepBar itself says so: the command crosses the pipe, the app and the Core.
$answer = ''
$null = Wait-Until { $script:answer = (& (Join-Path $install 'beepbar-cli.exe') operations) -join ''; $LASTEXITCODE -eq 1 -and $script:answer -match '"agent_access_disabled"' } 'the CLI to be answered'

# Stand-ins for the saved sign-ins (WeBeep and recordings), written while BeepBar runs: it reads the files only when it starts.
$signIn = 'credential.dpapi', '.credential-smoke.tmp', 'recordings-session.dpapi', '.recordings-session-smoke.tmp' | ForEach-Object { Join-Path $data $_ }
foreach ($file in $signIn) { Set-Content $file 'mine' }

Write-Host "--- upgrade to $version over the running app"
Check ((Invoke-Msi /i $Msi 'upgrade') -eq 0) 'upgrade exits 0 (3010 would mean files left for a reboot)'
$upgradeSeconds = $elapsed
Check ($app.WaitForExit(30000)) 'the old instance was closed'
Check-Version $version
Check-Files
foreach ($file in $signIn) { Check ((Get-Content $file -ErrorAction SilentlyContinue) -eq 'mine') "an upgrade kept $file" }

# WinUI ended the process with 0xC000027B when the quit came while the panel was on screen.
Write-Host '--- quit with the tray panel open'
# The taskbar of GitHub's arm64 runner refuses the icon of any program (E_FAIL), so there is no panel to open.
$icons = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'Arm64'
if (-not $icons) { Write-Host 'NOT CHECKED: the taskbar of this runner takes no icons' }
foreach ($i in $icons ? 1..3 : @()) {
    $env:BEEPBAR_STARTUP_LOG = Join-Path $logs "panel-$i.txt"
    Remove-Item $env:BEEPBAR_STARTUP_LOG -ErrorAction SilentlyContinue # BeepBar appends to it
    $quitting = Start-App
    $null = Wait-Until { (Get-Content $env:BEEPBAR_STARTUP_LOG -ErrorAction SilentlyContinue) -match '^startup-to-tray' } 'the icon'
    $null = [Smoke.Win32]::PostMessage((Find-HostWindow $quitting.Id), 0x8025, 0, 0x10400) # the icon, chosen with the keyboard
    $null = Wait-Until { (Get-Content $env:BEEPBAR_STARTUP_LOG -ErrorAction SilentlyContinue) -match '^panel-open-to-first-frame' } 'the panel'
    $null = [Smoke.Win32]::PostMessage((Find-HostWindow $quitting.Id), 0x0010, 0, 0) # WM_CLOSE: BeepBar quits
    Check ($quitting.WaitForExit(30000)) 'BeepBar quits'
    Check ($quitting.ExitCode -eq 0) ('it ends by itself (0x{0:X8})' -f $quitting.ExitCode)
}
$env:BEEPBAR_STARTUP_LOG = $null
$upgraded = Start-App

Write-Host "--- downgrade to $lower"
Check ((Invoke-Msi /i $LowerMsi 'downgrade') -eq 1603) 'downgrade is refused'
Check ([bool](Select-String -Path "$logs\downgrade.log" -Pattern 'A newer version of BeepBar' -Quiet)) 'downgrade says why'
Check-Version $version
Check-Files
Check (-not $upgraded.HasExited) 'a refused downgrade leaves the app running'

# Again: the BeepBar just started may have dropped a sign-in it cannot read.
foreach ($file in $signIn) { Set-Content $file 'mine' }
Write-Host '--- uninstall over the running app'
Check ((Invoke-Msi /x $Msi 'uninstall') -eq 0) 'uninstall exits 0'
Check ($upgraded.WaitForExit(30000)) 'the running instance was closed'
if (Test-Path $install) { Get-ChildItem $install -Recurse -Force | ForEach-Object { Write-Host "  left: $($_.FullName)" } }
Check (-not (Test-Path $install)) 'install folder removed'
Check (-not (Test-Path $shortcut)) 'Start menu shortcut removed'
Check (@(Get-Entry).Count -eq 0) 'uninstall entry removed'
Check ((Get-Item $runKey).Property -notcontains 'BeepBar') 'open-at-login item removed'
Check (-not (Test-Path 'HKCU:\Software\BeepBar\Installer')) 'installer registry key removed'
foreach ($file in $signIn) { Check (-not (Test-Path $file)) "deleted $file" }
foreach ($file in $sentinels) { Check ((Get-Content $file -ErrorAction SilentlyContinue) -eq 'mine') "kept $file" }

$left = (Test-Path 'HKCU:\Software\BeepBar') ? ((Get-Item 'HKCU:\Software\BeepBar').Property -join ', ') : ''
$size = [math]::Round((Get-Item $Msi).Length / 1MB, 1)
$installed = [math]::Round((Get-ChildItem $Payload -Recurse -File | Measure-Object Length -Sum).Sum / 1MB, 1)
@"
### MSI smoke ($(Split-Path -Leaf $Msi))
- MSI size: $size MB (B7: at most 150 MB); installed: $installed MB
- Install: $installSeconds s, upgrade: $upgradeSeconds s (B7: 30 s on the reference machine; this is a CI runner)
- Left after uninstall: user data in %LOCALAPPDATA%\BeepBar, without the sign-in; HKCU\Software\BeepBar values: $(if ($left) { $left } else { 'none' })
"@ | Tee-Object -Append -FilePath ($env:GITHUB_STEP_SUMMARY ?? "$logs\summary.md")
Check ($size -le 150) 'B7 size budget'
# A failed check throws. Without this the step ends with the last program's code: 1, of the command that BeepBar refused.
exit 0
