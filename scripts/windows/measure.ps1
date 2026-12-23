<#
.SYNOPSIS
Measures the Windows app and the Core against the budgets of #440 (B1 to B8). No manual step.

.DESCRIPTION
Builds the app optimized, with the Release Core, and runs it on throwaway data. It is a Debug configuration
(-p:Optimize=true) because only that one accepts a data folder: the user's own BeepBar is never touched.
Writes results.json and report.md. Stops when the machine is busy: a number taken next to a build means nothing.

  pwsh scripts/windows/measure.ps1                 # build, then measure (about 4 minutes after the build)
  pwsh scripts/windows/measure.ps1 -App <folder>   # measure a folder made by an earlier run
  pwsh scripts/windows/measure.ps1 -Engine         # also the Core benchmarks (a Release build of the tests)
#>
#Requires -Version 7.4
param(
    [string]$App,
    [string]$Out = (Join-Path $PSScriptRoot "../../PerformanceReports/windows-$(Get-Date -Format yyyyMMdd-HHmmss)"),
    [ValidateRange(3, 50)][int]$Runs = 7,
    [ValidateRange(5, 3600)][int]$IdleSeconds = 60,
    [switch]$Engine,
    [switch]$Force # measure on a busy machine: for trying the script out
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$Out = (New-Item -ItemType Directory -Force $Out).FullName
$results = [Collections.Generic.List[object]]::new()

function Add-Result([string]$Budget, [string]$What, [double[]]$Values, [string]$Unit, [double]$Limit = [double]::NaN) {
    $sorted = @($Values | Sort-Object)
    $median = $sorted[[int][math]::Floor(($sorted.Count - 1) / 2)]
    $verdict = if ([double]::IsNaN($Limit)) { '' } elseif ($median -le $Limit) { 'met' } else { 'MISSED' }
    $results.Add([pscustomobject]@{
        budget = $Budget; what = $What; unit = $Unit; median = [math]::Round($median, 2); worst = [math]::Round($sorted[-1], 2)
        samples = $sorted.Count; limit = $(if ([double]::IsNaN($Limit)) { $null } else { $Limit }); verdict = $verdict
    })
    Write-Host ('{0,-3} {1,-62} {2,9:N2} {3,-4} {4}' -f $Budget, $What, $median, $Unit, $verdict)
}

function Invoke-Native([scriptblock]$Command) {
    & $Command | Out-Host
    if ($LASTEXITCODE) { throw "Failed ($LASTEXITCODE): $Command" }
}

# --- Build --------------------------------------------------------------------------------------
if (-not $App) {
    & (Join-Path $PSScriptRoot 'env.ps1')
    $App = Join-Path $Out 'app'
    Push-Location $repo
    try {
        Invoke-Native { dotnet publish windows/app/BeepBar.App -p:Platform=x64 -c Debug -p:Optimize=true -r win-x64 -o $App -v q --nologo }
        $before = @(Get-ChildItem $App -File -Name)
        Invoke-Native { swift build -c release --product BeepbarCore }
        $core = (& swift build -c release --show-bin-path | Select-Object -Last 1).Trim()
        # The same step as the installer (build-msi.ps1): the Core with exactly the DLLs it loads.
        $folders = 'swiftCore.dll', 'sqlite3.dll' | ForEach-Object {
            $name = $_
            $env:PATH -split ';' | Where-Object { $_ -and (Test-Path (Join-Path $_ $name)) } | Select-Object -First 1
        }
        $redist = Get-ChildItem (Join-Path $env:VCToolsRedistDir 'x64') -Directory -Filter 'Microsoft.VC*.CRT' | Select-Object -First 1
        Invoke-Native { python scripts/windows_release.py stage --arch x64 --app-dir $App --build-dir $core --search $folders[0] --search $folders[1] --vc-redist $redist.FullName }
        Get-ChildItem $App -File -Filter *.dll -Name | Where-Object { $_ -notin $before } | Set-Content (Join-Path $App 'core-files.txt')
    } finally { Pop-Location }
}
$App = (Resolve-Path $App).Path
$exe = Join-Path $App 'BeepBar.exe'
if (-not (Test-Path (Join-Path $App 'BeepbarCore.dll'))) { throw "No BeepbarCore.dll in $App." }

# --- A quiet machine -----------------------------------------------------------------------------
$builders = @(Get-Process swift-build, swift-test, swift-frontend, cl, link, MSBuild, testhost -ErrorAction SilentlyContinue)
$load = (1..5 | ForEach-Object { Start-Sleep 1; (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime } | Measure-Object -Average).Average
if (($builders.Count -or $load -gt 15) -and -not $Force) { throw "The machine is busy (CPU $load %, $($builders.Count) build processes). Try again when it is quiet." }

# --- The app -------------------------------------------------------------------------------------
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class HostWindow {
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string type, string title);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr a, IntPtr b);
  [DllImport("kernel32.dll")] static extern bool QueryProcessCycleTime(IntPtr process, out ulong cycles);
  public static double Cycles(IntPtr process) { ulong cycles; if (!QueryProcessCycleTime(process, out cycles)) throw new System.ComponentModel.Win32Exception(); return cycles; }
  public static bool Post(int process, uint message, IntPtr a, IntPtr b) {
    for (IntPtr w = IntPtr.Zero; (w = FindWindowEx(IntPtr.Zero, w, "BeepBar.Host", null)) != IntPtr.Zero; ) {
      uint owner; GetWindowThreadProcessId(w, out owner);
      if (owner == process) return PostMessage(w, message, a, b);
    }
    return false;
  }
}
'@
$automation = [Windows.Automation.AutomationElement]
$clockMHz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed # the nominal clock, which the cycle counter runs at
$scratch = Join-Path ([IO.Path]::GetTempPath()) "beepbar-measure-$([guid]::NewGuid().ToString('N'))"
$running = [Collections.Generic.List[Diagnostics.Process]]::new()

function Start-App([switch]$Background, [string]$Fixture) {
    $data = (New-Item -ItemType Directory (Join-Path $scratch ([guid]::NewGuid().ToString('N')))).FullName
    $env:BEEPBAR_TEST_APP_DATA_DIR = $data
    $env:BEEPBAR_STARTUP_LOG = Join-Path $data 'startup.txt'
    $env:BEEPBAR_TEST_FIXTURE = $Fixture
    $arguments = if ($Background) { @{ ArgumentList = '--background' } } else { @{} }
    $process = Start-Process $exe @arguments -PassThru
    $null = $process.Handle # or ExitCode is lost
    $running.Add($process)
    [pscustomobject]@{ Process = $process; Log = $env:BEEPBAR_STARTUP_LOG }
}

function Read-Log($Run, [string]$What, [int]$Count = 1) {
    $end = [DateTime]::UtcNow.AddSeconds(20)
    while ([DateTime]::UtcNow -lt $end) {
        $found = @(Get-Content $Run.Log -ErrorAction SilentlyContinue | Where-Object { $_ -match "^$What (\d+) ms$" } | ForEach-Object { [double]($_ -replace "^$What (\d+) ms$", '$1') })
        if ($found.Count -ge $Count) { return $found }
        if ($Run.Process.HasExited) { break }
        Start-Sleep -Milliseconds 20
    }
    throw "The app did not report $What."
}

function Stop-App($Run) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    if (-not [HostWindow]::Post($Run.Process.Id, 0x10, 0, 0)) { throw 'The app has no host window.' }
    if (-not $Run.Process.WaitForExit(15000)) { throw 'The app did not quit.' }
    if ($Run.Process.ExitCode) { throw "The app ended with $($Run.Process.ExitCode)." }
    $clock.Elapsed.TotalMilliseconds
}

function Get-PrivateWorkingSet($Run) { (Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Filter "IDProcess=$($Run.Process.Id)").WorkingSetPrivate / 1MB }

function Measure-Idle($Run, [string]$Budget, [string]$What, [double]$CpuLimit, [double]$MemoryLimit) {
    Start-Sleep 10 # what starting leaves to do
    # Not the processor time: it moves in steps of 15.6 ms, and the budget of B2 is 30 ms in a minute.
    $before = [HostWindow]::Cycles($Run.Process.Handle)
    Start-Sleep $IdleSeconds
    if ($Run.Process.HasExited) { throw 'The app ended while it was at rest.' }
    $used = ([HostWindow]::Cycles($Run.Process.Handle) - $before) / ($clockMHz * 1000)
    Add-Result $Budget "$What, CPU over $IdleSeconds s" @(100 * $used / ($IdleSeconds * 1000)) '%' $CpuLimit
    Add-Result $Budget "$What, private working set" @(Get-PrivateWorkingSet $Run) 'MB' $MemoryLimit
}

function Find-Element($Run, [string]$Id) {
    $own = [Windows.Automation.PropertyCondition]::new($automation::ProcessIdProperty, $Run.Process.Id)
    $named = [Windows.Automation.PropertyCondition]::new($automation::AutomationIdProperty, $Id)
    $end = [DateTime]::UtcNow.AddSeconds(15)
    while ([DateTime]::UtcNow -lt $end) {
        foreach ($window in $automation::RootElement.FindAll('Children', $own)) { if ($element = $window.FindFirst('Descendants', $named)) { return $element } }
        Start-Sleep -Milliseconds 100
    }
    throw "No $Id in the window."
}

try {
    # The first start fills the disk cache and is not counted.
    $tray = @(); $quit = @()
    foreach ($i in 0..$Runs) {
        $run = Start-App -Background; $time = (Read-Log $run 'startup-to-tray')[0]
        Start-Sleep 2; $ended = Stop-App $run
        if ($i) { $tray += $time; $quit += $ended }
    }
    Add-Result 'B1' 'start in the background to the tray icon' $tray 'ms' 300
    Add-Result 'B8' 'quit at rest, from the request to the end of the process' $quit 'ms' 1000

    $window = foreach ($i in 0..$Runs) {
        $run = Start-App; $time = (Read-Log $run 'startup-to-first-activation')[0]
        Start-Sleep 2; $null = Stop-App $run
        if ($i) { $time }
    }
    Add-Result 'B1' 'start to the first window' $window 'ms' 600

    $run = Start-App -Background
    Measure-Idle $run 'B2' 'at rest, no window' 0.05 60
    $null = Stop-App $run

    $run = Start-App; $null = Read-Log $run 'startup-to-first-activation'
    Measure-Idle $run 'B3' 'at rest, window open' 0.1 200
    $own = [Windows.Automation.PropertyCondition]::new($automation::ProcessIdProperty, $run.Process.Id)
    foreach ($w in $automation::RootElement.FindAll('Children', $own)) { $w.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
    Start-Sleep 30
    Add-Result 'B3' '30 s after closing the window, private working set' @(Get-PrivateWorkingSet $run) 'MB' 60
    $null = Stop-App $run

    # On the board's data: an empty engine has no page worth timing.
    $run = Start-App -Fixture 'WinHome'; $null = Read-Log $run 'startup-to-first-activation'
    $pages = 'nav.item[2]', 'nav.item[1]', 'nav.item[0]'
    $count = @(Read-Log $run 'page-to-first-frame').Count
    foreach ($round in 0..3) {
        foreach ($page in $pages) {
            (Find-Element $run $page).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
            $count = @(Read-Log $run 'page-to-first-frame' ($count + 1)).Count
        }
    }
    $frames = Read-Log $run 'page-to-first-frame'
    Add-Result 'B6' 'page of the window to its first frame, first visits' $frames[1..$pages.Count] 'ms' 100
    Add-Result 'B6' 'page of the window to its first frame, later visits' $frames[($pages.Count + 1)..($frames.Count - 1)] 'ms' 100
    $null = Stop-App $run

    # The messages of the icon, sent to the app's own window. The pointer reaches the icon before it clicks, and the
    # app makes the panel then; from the keyboard there is no such moment.
    $first = @{ $true = @(); $false = @() }; $later = @()
    foreach ($i in 1..3) {
        foreach ($pointer in $true, $false) {
            $run = Start-App -Background; $null = Read-Log $run 'startup-to-tray'; Start-Sleep 2
            if ($pointer) { $null = [HostWindow]::Post($run.Process.Id, 0x8025, 0, 0x10200); Start-Sleep -Milliseconds 500 }
            foreach ($opening in 1..2) {
                $null = [HostWindow]::Post($run.Process.Id, 0x8025, 0, 0x10400)
                $time = (Read-Log $run 'panel-open-to-first-frame' $opening)[-1]
                if ($opening -eq 1) { $first[$pointer] += $time } else { $later += $time }
                Start-Sleep 1
                $null = [HostWindow]::Post($run.Process.Id, 0x8025, 0, 0x10400)
                Start-Sleep 1
            }
            $null = Stop-App $run
        }
    }
    Add-Result 'B6' 'panel to its first frame, first opening with the pointer' $first[$true] 'ms' 100
    Add-Result 'B6' 'panel to its first frame, first opening from the keyboard' $first[$false] 'ms' 100
    Add-Result 'B6' 'panel to its first frame, later openings' $later 'ms' 100
}
finally {
    foreach ($process in $running) { if (-not $process.HasExited) { Stop-Process -Id $process.Id } }
    Remove-Item Env:BEEPBAR_TEST_APP_DATA_DIR, Env:BEEPBAR_STARTUP_LOG, Env:BEEPBAR_TEST_FIXTURE -ErrorAction SilentlyContinue
    if (Test-Path $scratch) { Remove-Item $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- Sizes ---------------------------------------------------------------------------------------
$files = Get-Content (Join-Path $App 'core-files.txt') -ErrorAction SilentlyContinue
if ($files) {
    Add-Result 'B7' 'BeepbarCore.dll' @((Get-Item (Join-Path $App 'BeepbarCore.dll')).Length / 1MB) 'MB'
    Add-Result 'B7' "Core with the $($files.Count - 1) DLLs it loads" @(($files | ForEach-Object { (Get-Item (Join-Path $App $_)).Length } | Measure-Object -Sum).Sum / 1MB) 'MB'
}
Add-Result 'B7' 'app folder, uncompressed' @((Get-ChildItem $App -Recurse -File | Where-Object Extension -NE '.pdb' | Measure-Object Length -Sum).Sum / 1MB) 'MB'

# --- The Core ------------------------------------------------------------------------------------
$benchmarks = @(); $problem = $null
if ($Engine) {
    & (Join-Path $PSScriptRoot 'env.ps1')
    $env:BEEPBAR_READMODEL_BENCHMARK = $env:BEEPBAR_RUN_BENCHMARK = $env:BEEPBAR_COURSE_RESTORE_BENCHMARK = $env:BEEPBAR_ENGINE_PERF = '1'
    $log = Join-Path $Out 'engine.log'
    Push-Location $repo
    try {
        swift test -c release -Xswiftc -enable-testing -Xswiftc -DDEBUG --no-parallel --filter 'largestModelEncodeBenchmark|runThroughput|noChangeSyncOfTwentyCourses|restoringThirtyCoursesFromDiskTakesUnder20ms|submitAndSnapshotStayWithinBudget' 2>&1 | Tee-Object $log | Out-Null
        $failed = $LASTEXITCODE
    } finally { Pop-Location }
    $benchmarks = @(Select-String -Path $log -Pattern '^(READMODEL-|RUN-|COURSE-|BEEPBAR_ENGINE_PERF).*|recorded an issue.*|Test run with.*' | ForEach-Object { $_.Matches[0].Value })
    # The numbers of the app are worth keeping: said at the end.
    if (-not ($benchmarks -match 'BENCHMARK|B5')) { $problem = "No Core benchmark ran: see $log." }
    elseif ($failed) { $problem = "A Core benchmark missed its budget or failed: see $log." }
}

# --- Report --------------------------------------------------------------------------------------
$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$power = if ((Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1).BatteryStatus -eq 1) { 'battery' } else { 'AC power' }
$machine = "$cpu, $([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)) GB, Windows $([Environment]::OSVersion.Version), $power"
$commit = (& git -C $repo rev-parse --short HEAD).Trim()
[pscustomobject]@{ commit = $commit; machine = $machine; load = $load; runs = $Runs; idleSeconds = $IdleSeconds; results = $results; engine = $benchmarks } | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $Out 'results.json')
@("Commit $commit. $machine. CPU load before the start: $load %.", '', '| Budget | Measure | Median | Worst | Samples | Limit | |', '|---|---|---:|---:|---:|---:|---|') +
    @($results | ForEach-Object { "| $($_.budget) | $($_.what) | $($_.median) $($_.unit) | $($_.worst) | $($_.samples) | $($_.limit) | $($_.verdict) |" }) +
    @('') + $benchmarks | Set-Content (Join-Path $Out 'report.md')
Write-Host "Report: $(Join-Path $Out 'report.md')"
if ($problem) { throw $problem }
