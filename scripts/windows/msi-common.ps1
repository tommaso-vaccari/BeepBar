# Shared by smoke-msi.ps1, smoke-update.ps1 and smoke-upgrade.ps1: paths, waits on real conditions, msiexec and what Windows reports.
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
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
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
function Invoke-Msi([string]$Action, [string]$Target, [string]$Log) {
    $arguments = @($Action, "`"$Target`"", '/qn', '/norestart', '/l*v', "`"$logs\$Log.log`"")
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
function Start-App([switch]$Window) {
    $path = $env:PATH
    $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
    try { $app = Start-Process $exe -ArgumentList ($Window ? '--window' : '--background') -WorkingDirectory $install -PassThru }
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

# Every staged file of the caller's $Payload is installed, byte for byte, and nothing else is.
function Check-Files {
    $hashes = { param($root) Get-ChildItem $root -Recurse -File | ForEach-Object { "$([IO.Path]::GetRelativePath($root, $_.FullName)) $((Get-FileHash $_.FullName).Hash)" } | Sort-Object }
    $difference = @(Compare-Object (& $hashes $Payload) (& $hashes $install))
    $difference | ForEach-Object { Write-Host "  $($_.SideIndicator) $($_.InputObject)" }
    Check ($difference.Count -eq 0) 'installed files match the staged folder'
}

function Check-Version([string]$Expected) {
    $entries = @(Get-Entry)
    Check ($entries.Count -eq 1 -and $entries[0].DisplayVersion -eq $Expected) "one uninstall entry, version $Expected"
    $context = Get-Context $entries[0].PSChildName
    Check ($context -eq 2) "installed for this user only (context $context)"
}
