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

$install = Join-Path $env:LOCALAPPDATA 'Programs\BeepBar'
$exe = Join-Path $install 'BeepBar.exe'
$data = Join-Path $env:LOCALAPPDATA 'BeepBar'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'BeepBar.lnk'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$uninstallKeys = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
$logs = New-Item -ItemType Directory -Force (Join-Path ($env:RUNNER_TEMP ?? $env:TEMP) 'msi-logs') | ForEach-Object FullName

Add-Type -Namespace Smoke -Name Win32 -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
'@

function Check([bool]$Condition, [string]$What) {
    if (-not $Condition) { throw "FAILED: $What" }
    Write-Host "ok: $What"
}

function Wait-Until([scriptblock]$Condition, [string]$What, [int]$Seconds = 60) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    while (-not ($result = & $Condition)) {
        if ([DateTime]::UtcNow -gt $deadline) { throw "FAILED: timed out waiting for $What" }
        [Threading.Thread]::Sleep(50)
    }
    $result
}

# Returns the exit code; the elapsed time goes to $script:elapsed.
function Invoke-Msi([string]$Action, [string]$Target, [string]$Log, [string[]]$Properties = @()) {
    $arguments = @($Action, "`"$Target`"", '/qn', '/norestart', '/l*v', "`"$logs\$Log.log`"") + $Properties
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $process = Start-Process msiexec.exe -ArgumentList $arguments -PassThru
    $null = $process.Handle # without it ExitCode is empty once the process is gone
    if (-not $process.WaitForExit(300000)) { $process.Kill(); throw "FAILED: msiexec $Log did not finish" }
    $script:elapsed = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    $process.ExitCode
}

# The hidden window BeepBar creates once the Core has loaded and passed the ABI check.
function Find-HostWindow([int]$ProcessId) {
    $window = [IntPtr]::Zero
    while (($window = [Smoke.Win32]::FindWindowEx([IntPtr]::Zero, $window, 'BeepBar.Host', [NullString]::Value)) -ne [IntPtr]::Zero) {
        $owner = 0u
        $null = [Smoke.Win32]::GetWindowThreadProcessId($window, [ref]$owner)
        if ($owner -eq $ProcessId) { return $window }
    }
}

# Starts the installed app with only Windows on PATH and waits until it is up.
function Start-App {
    $path = $env:PATH
    $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
    try { $app = Start-Process $exe -ArgumentList '--background' -WorkingDirectory $install -PassThru }
    finally { $env:PATH = $path }
    $null = $app.Handle
    $null = Wait-Until { if ($app.HasExited) { throw "FAILED: BeepBar ended at start ($($app.ExitCode))" }; Find-HostWindow $app.Id } 'BeepBar to start'
    $app
}

function Get-Entry([string]$Hive) {
    @(Get-ItemProperty "${Hive}:\$uninstallKeys" -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq 'BeepBar' })
}

function Check-Version([string]$Expected) {
    $entries = @(Get-Entry HKCU)
    if ($entries.Count -ne 1 -or $entries[0].DisplayVersion -ne $Expected) {
        # Say where Windows did register it.
        Get-ItemProperty "HKCU:\$uninstallKeys", "HKLM:\$uninstallKeys", 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -like '*BeepBar*' } |
            ForEach-Object { Write-Host "  found: $($_.PSPath) $($_.DisplayVersion)" }
        Get-Content "$logs\install.log" | Select-String 'ALLUSERS|MSIINSTALLPERUSER|Product Context|Running product|ARPSYSTEMCOMPONENT|PublishProduct|RegisterProduct' |
            Select-Object -First 30 | ForEach-Object { Write-Host "  log: $($_.Line)" }
    }
    Check ($entries.Count -eq 1 -and $entries[0].DisplayVersion -eq $Expected) "one per-user entry, version $Expected"
    Check (@(Get-Entry HKLM).Count -eq 0) 'nothing registered for the whole machine'
}

# Every staged file is installed, byte for byte, and nothing else is.
function Check-Files {
    $hashes = { param($root) Get-ChildItem $root -Recurse -File | ForEach-Object { "$([IO.Path]::GetRelativePath($root, $_.FullName)) $((Get-FileHash $_.FullName).Hash)" } | Sort-Object }
    $difference = @(Compare-Object (& $hashes $Payload) (& $hashes $install))
    $difference | ForEach-Object { Write-Host "  $($_.SideIndicator) $($_.InputObject)" }
    Check ($difference.Count -eq 0) 'installed files match the staged folder'
}

Check (-not (Test-Path $install) -and @(Get-Entry HKCU).Count -eq 0) 'no BeepBar installed before the test'

# Stand-ins for the user's data and courses: nothing may touch them.
$course = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'BeepBar smoke course'
$sentinels = @((Join-Path $data 'smoke-sentinel.txt'), (Join-Path $course 'notes.txt'))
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

Write-Host "--- upgrade to $version over the running app, with RELAUNCH=1"
Check ((Invoke-Msi /i $Msi 'upgrade' @('RELAUNCH=1')) -eq 0) 'upgrade exits 0 (3010 would mean files left for a reboot)'
$upgradeSeconds = $elapsed
Check ($app.WaitForExit(30000)) 'the old instance was closed'
Check-Version $version
Check-Files
$relaunched = Wait-Until { Get-Process BeepBar -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $app.Id -and (Find-HostWindow $_.Id) } | Select-Object -First 1 } 'the relaunched app'
Check ($relaunched.Path -eq $exe) 'RELAUNCH=1 started the installed app'

Write-Host "--- downgrade to $lower"
Check ((Invoke-Msi /i $LowerMsi 'downgrade') -eq 1603) 'downgrade is refused'
Check ([bool](Select-String -Path "$logs\downgrade.log" -Pattern 'A newer version of BeepBar' -Quiet)) 'downgrade says why'
Check-Version $version
Check-Files
Check (-not $relaunched.HasExited) 'a refused downgrade leaves the app running'

Write-Host '--- uninstall over the running app'
Check ((Invoke-Msi /x $Msi 'uninstall') -eq 0) 'uninstall exits 0'
Check ($relaunched.WaitForExit(30000)) 'the running instance was closed'
if (Test-Path $install) { Get-ChildItem $install -Recurse -Force | ForEach-Object { Write-Host "  left: $($_.FullName)" } }
Check (-not (Test-Path $install)) 'install folder removed'
Check (-not (Test-Path $shortcut)) 'Start menu shortcut removed'
Check (@(Get-Entry HKCU).Count -eq 0) 'uninstall entry removed'
Check ((Get-Item $runKey).Property -notcontains 'BeepBar') 'open-at-login item removed'
Check (-not (Test-Path 'HKCU:\Software\BeepBar\Installer')) 'installer registry key removed'
foreach ($file in $sentinels) { Check ((Get-Content $file -ErrorAction SilentlyContinue) -eq 'mine') "kept $file" }

$left = Test-Path 'HKCU:\Software\BeepBar' ? ((Get-Item 'HKCU:\Software\BeepBar').Property -join ', ') : ''
$size = [math]::Round((Get-Item $Msi).Length / 1MB, 1)
$installed = [math]::Round((Get-ChildItem $Payload -Recurse -File | Measure-Object Length -Sum).Sum / 1MB, 1)
@"
### MSI smoke ($(Split-Path -Leaf $Msi))
- MSI size: $size MB (B7: at most 150 MB); installed: $installed MB
- Install: $installSeconds s, upgrade: $upgradeSeconds s (B7: 30 s on the reference machine; this is a CI runner)
- Left after uninstall: user data in %LOCALAPPDATA%\BeepBar; HKCU\Software\BeepBar values: $(if ($left) { $left } else { 'none' })
"@ | Tee-Object -Append -FilePath ($env:GITHUB_STEP_SUMMARY ?? "$logs\summary.md")
Check ($size -le 150) 'B7 size budget'
