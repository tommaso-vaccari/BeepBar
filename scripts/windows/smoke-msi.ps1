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
[DllImport("msi.dll", CharSet = CharSet.Unicode)] public static extern uint MsiEnumProductsEx(string productCode, string userSid, uint contexts, uint index, System.Text.StringBuilder installed, out uint context, IntPtr sid, IntPtr sidLength);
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

# The uninstall entries Windows lists, in whichever hive Windows Installer put them.
function Get-Entry {
    @(Get-ItemProperty "HKCU:\$uninstallKeys", "HKLM:\$uninstallKeys" -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq 'BeepBar' })
}

# Windows Installer's own answer: 1 per user (managed), 2 per user, 4 for the whole machine.
function Get-Context([string]$ProductCode) {
    $code = [Text.StringBuilder]::new(39)
    $context = 0u
    $status = [Smoke.Win32]::MsiEnumProductsEx($ProductCode, [NullString]::Value, 7, 0, $code, [ref]$context, [IntPtr]::Zero, [IntPtr]::Zero)
    if ($status -ne 0) { throw "FAILED: MsiEnumProductsEx($ProductCode) returned $status" }
    $context
}

function Check-Version([string]$Expected) {
    $entries = @(Get-Entry)
    Check ($entries.Count -eq 1 -and $entries[0].DisplayVersion -eq $Expected) "one uninstall entry, version $Expected"
    $context = Get-Context $entries[0].PSChildName
    Check ($context -eq 2) "installed for this user only (context $context)"
}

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
# The .NET host of the relaunched app writes what it resolved, if the installer service hands it these.
$hostTrace = "$logs\corehost.log"
foreach ($scope in 'Process', 'User') {
    [Environment]::SetEnvironmentVariable('COREHOST_TRACE', '1', $scope)
    [Environment]::SetEnvironmentVariable('COREHOST_TRACEFILE', $hostTrace, $scope)
}
Check ((Invoke-Msi /i $Msi 'upgrade' @('RELAUNCH=1')) -eq 0) 'upgrade exits 0 (3010 would mean files left for a reboot)'
$upgradeSeconds = $elapsed
Check ($app.WaitForExit(30000)) 'the old instance was closed'
Check-Version $version
Check-Files
try {
    $relaunched = Wait-Until { Get-Process BeepBar -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $app.Id -and (Find-HostWindow $_.Id) } | Select-Object -First 1 } 'the relaunched app'
} catch {
    # Say whether the action ran and what became of the process.
    Get-Content "$logs\upgrade.log" | Select-String 'Relaunch|RemoveExistingProducts|InstallFiles|InstallFinalize' | Select-Object -First 60 | ForEach-Object { Write-Host "  log: $($_.Line)" }
    Get-Process BeepBar -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  process $($_.Id) started $($_.StartTime) window '$($_.MainWindowTitle)' modules $(@($_.Modules).Count)" }
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-5) } -ErrorAction SilentlyContinue |
        Where-Object Message -like '*BeepBar*' | Where-Object ProviderName -ne 'MsiInstaller' | Select-Object -First 8 |
        ForEach-Object { Write-Host "  event $($_.TimeCreated.ToString('HH:mm:ss.fff')) pid $($_.ProcessId) $($_.ProviderName) $($_.Id): $($_.Message)" }
    Get-Item "$install\BeepBar.exe", "$install\BeepBar.deps.json", "$install\Microsoft.WinUI.dll" -ErrorAction SilentlyContinue |
        ForEach-Object { Write-Host "  file $($_.Name) on disk since $($_.CreationTime.ToString('HH:mm:ss.fff'))" }
    Get-Content "$logs\upgrade.log" | Select-String 'in use|PendingFileRename|replaced on reboot|Commit|MainEngineThread' | Select-Object -First 20 | ForEach-Object { Write-Host "  log: $($_.Line)" }
    if (Test-Path $hostTrace) {
        Get-Content $hostTrace | Select-String 'Invoked|WinUI|app base|App base|did not exist|does not exist|not found|[Ee]rror' | Select-Object -First 60 | ForEach-Object { Write-Host "  host: $($_.Line)" }
    } else { Write-Host '  host: no trace (the installer service did not pass the variables on)' }
    throw
}
foreach ($scope in 'Process', 'User') {
    [Environment]::SetEnvironmentVariable('COREHOST_TRACE', $null, $scope)
    [Environment]::SetEnvironmentVariable('COREHOST_TRACEFILE', $null, $scope)
}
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
Check (@(Get-Entry).Count -eq 0) 'uninstall entry removed'
Check ((Get-Item $runKey).Property -notcontains 'BeepBar') 'open-at-login item removed'
Check (-not (Test-Path 'HKCU:\Software\BeepBar\Installer')) 'installer registry key removed'
foreach ($file in $sentinels) { Check ((Get-Content $file -ErrorAction SilentlyContinue) -eq 'mine') "kept $file" }

$left = (Test-Path 'HKCU:\Software\BeepBar') ? ((Get-Item 'HKCU:\Software\BeepBar').Property -join ', ') : ''
$size = [math]::Round((Get-Item $Msi).Length / 1MB, 1)
$installed = [math]::Round((Get-ChildItem $Payload -Recurse -File | Measure-Object Length -Sum).Sum / 1MB, 1)
@"
### MSI smoke ($(Split-Path -Leaf $Msi))
- MSI size: $size MB (B7: at most 150 MB); installed: $installed MB
- Install: $installSeconds s, upgrade: $upgradeSeconds s (B7: 30 s on the reference machine; this is a CI runner)
- Left after uninstall: user data in %LOCALAPPDATA%\BeepBar; HKCU\Software\BeepBar values: $(if ($left) { $left } else { 'none' })
"@ | Tee-Object -Append -FilePath ($env:GITHUB_STEP_SUMMARY ?? "$logs\summary.md")
Check ($size -le 150) 'B7 size budget'
