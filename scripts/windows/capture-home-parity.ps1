#Requires -Version 7.4
<#
.SYNOPSIS
Captures the app's screens next to their mockups and writes the comparison report (#477).
.DESCRIPTION
One command for one board (-Boards WinTray) or for every board the app can show (no -Boards; the list is
parity-app-boards.txt). The app must be a Debug build. HomeWeek, HomeMosaic and HomeSemester have no mockup: they
are only clicked through. An unknown board fails; a low score does not: people judge
the side-by-side in <RunDirectory>/report/report.html.
-SelfTest checks the harness instead: the app draws a page of known colours and positions, and any difference fails.
#>
[CmdletBinding(DefaultParameterSetName = 'Compare')]
param(
    [Parameter(Mandatory)] [string]$Executable,
    [Parameter(Mandatory)] [string]$RunDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Compare')] [string]$ReferenceDirectory,
    [Parameter(ParameterSetName = 'Compare')] [string[]]$Boards,
    [Parameter(Mandatory, ParameterSetName = 'SelfTest')] [switch]$SelfTest,
    [string]$Python = 'python',
    [ValidateRange(1, 8)] [int]$Parallel = 3
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$app = (Resolve-Path -LiteralPath $Executable).Path
$run = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunDirectory)
$captures = Join-Path $run 'app'
[IO.Directory]::CreateDirectory($captures) | Out-Null

$unpaired = @('HomeWeek', 'HomeMosaic', 'HomeSemester', 'HomeFileMenu', 'HomeFileRename', 'WinSidebarWide', 'CourseExcludedUpdates', 'SettingsExpired', 'WinTrayTimerChoice', 'WinTrayTimerChoiceDark',
    'WinTrayTimerStopwatchChoice', 'WinTrayTimerPomodoroChoice', 'WinTrayTimerPomodoroChoiceDark', 'HomeTimer', 'HomeTimerDark',
    'HomeTimerFlyout', 'HomeTimerFlyoutDark') + @(foreach ($state in 'Countdown', 'Stopwatch', 'Study', 'Break', 'Waiting') { "WinTrayTimer$state"; "WinTrayTimer${state}Dark" }) # no mockup to compare them with
if ($SelfTest) { $Boards = @('SelfTest') }
else {
    $reference = (Resolve-Path -LiteralPath $ReferenceDirectory).Path
    $supported = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'parity-app-boards.txt') | Where-Object { $_ -and $_ -notlike '#*' }) + $unpaired
    if (-not $Boards) { $Boards = $supported }
    $unknown = @($Boards | Where-Object { $_ -cnotin $supported })
    if ($unknown) { throw "The app has no screen for: $($unknown -join ', '). See scripts/windows/parity-app-boards.txt." }
}

$capture = {
    $board = $_
    $process = $null
    try {
        $snapshot = Join-Path $using:captures "$board.png"
        $bounds = [IO.Path]::ChangeExtension($snapshot, '.boxes.json')
        # A capture left by an earlier run must never pass for this one.
        Remove-Item -LiteralPath $snapshot, $bounds -ErrorAction Ignore
        $start = [Diagnostics.ProcessStartInfo]::new($using:app)
        $start.WorkingDirectory = Split-Path -Parent $using:app
        $start.UseShellExecute = $false
        $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        $start.RedirectStandardError = $true
        foreach ($argument in '--parity', $board, '--snapshot', $snapshot) { $start.ArgumentList.Add($argument) }
        if ($board -cin $using:interactive) { $start.ArgumentList.Add('--check-preview') }

        $process = [Diagnostics.Process]::Start($start)
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            $process.Kill()
            throw 'timed out'
        }
        if ($process.ExitCode -lt 0) {
            # A crash says nothing on stderr. Windows writes the module down, sometimes a moment later.
            $fault = 1..10 | ForEach-Object {
                Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $process.StartTime } -ErrorAction Ignore |
                    Where-Object { $_.Message -match ('0x0*{0:x}\b' -f $process.Id) } | Select-Object -First 1 -ExpandProperty Message
                Start-Sleep -Milliseconds 500
            } | Select-Object -First 1
            throw "exit $($process.ExitCode). $fault $($stderr.GetAwaiter().GetResult())"
        }
        if ($process.ExitCode -ne 0) { throw "exit $($process.ExitCode). $($stderr.GetAwaiter().GetResult())" }
        foreach ($artifact in $snapshot, $bounds) {
            if (-not (Test-Path -LiteralPath $artifact) -or (Get-Item -LiteralPath $artifact).Length -eq 0) { throw "no $artifact" }
        }
        $geometry = Get-Content -LiteralPath $bounds -Raw | ConvertFrom-Json
        $surface = if ($board.StartsWith('WinTray')) { 'tray.panel' }
            elseif ($board.StartsWith('WinOnboarding')) { 'onboarding' }
            else { 'window' }
        if ($geometry.scale -le 0 -or $geometry.elements.Count -le 1 -or @($geometry.elements | Where-Object name -eq $surface).Count -ne 1) {
            throw "no bounds for '$surface' and its elements"
        }
    } catch { "${board}: $($_.Exception.Message)" }
    finally { if ($process) { $process.Dispose() } }
}
# These also click through the page. Another window that opens meanwhile takes the focus and closes their flyouts.
$interactive = 'WinHome', 'WinSettings', 'WinCourse', 'WinOnboarding1', 'WinShortcuts', 'WinNews', 'WinSheetOrganize', 'WinTray', 'WinLecture', 'WinWatchlist', 'HomeWeek', 'HomeMosaic', 'HomeSemester'
$failures = @($Boards | Where-Object { $_ -cin $interactive } | ForEach-Object -ThrottleLimit 1 -Parallel $capture)
$failures += @($Boards | Where-Object { $_ -cnotin $interactive } | ForEach-Object -ThrottleLimit $Parallel -Parallel $capture)

# The boards that worked get their report also when another one failed.
if ($SelfTest) { if (-not $failures) { & $Python (Join-Path $PSScriptRoot 'parity.py') --run $run --self-test } }
elseif (($compared = @($Boards | Where-Object { $_ -cnotin $unpaired })) -and $failures.Count -lt $Boards.Count) { & $Python (Join-Path $PSScriptRoot 'parity.py') --run $run --boards ($compared -join ',') --ref $reference }
$comparison = Get-Variable LASTEXITCODE -ValueOnly -ErrorAction Ignore
if ($failures) { throw "Capture failed for $($failures.Count) of $($Boards.Count) boards:`n$($failures -join "`n")" }
if ($comparison) { throw "The comparison failed (exit $comparison)." }
