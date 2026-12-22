#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$Executable,
    [Parameter(Mandatory)] [string]$RunDirectory,
    [Parameter(Mandatory)] [string]$ReferenceDirectory,
    [string]$Python = 'python',
    [ValidateSet('WinHome', 'WinHomeDark', 'WinHomeStriscia', 'WinHomeStrisciaDark', 'WinHomeRighe', 'WinHomeGriglia', 'WinWatchlist', 'WinWatchlistDark', 'WinNews', 'WinNewsDark', 'WinTray', 'WinTrayDark', 'WinTrayExpanded', 'WinTrayExpandedDark', 'WinTrayGrid', 'WinTrayGridDark', 'WinTrayGridOpen', 'WinTraySyncing', 'WinTrayOffline', 'WinTraySaver', 'WinCourse', 'WinCourseDark', 'WinSettings', 'WinSettingsDark', 'WinSettingsAspetto', 'WinLecture', 'WinLectureDark', 'WinPlayer', 'WinOnboarding1', 'WinOnboarding2', 'WinOnboarding3', 'WinOnboardingDark', 'WinCourseExcluded', 'WinCourseRename', 'WinCourseTrash', 'WinCourseMenu', 'WinCourseCtx', 'WinCourseDrag', 'WinCourseOrganized', 'WinCourseOrganizedDark', 'WinSheetOrganize', 'WinOrganize2', 'WinOrganize3', 'WinOrganize4', 'WinQuickLook', 'WinQuickLookDark')]
    [string[]]$Boards = @('WinHome', 'WinHomeDark')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$app = (Resolve-Path -LiteralPath $Executable).Path
$reference = (Resolve-Path -LiteralPath $ReferenceDirectory).Path
$run = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunDirectory)
$captures = Join-Path $run 'app'
[IO.Directory]::CreateDirectory($captures) | Out-Null

foreach ($board in $Boards) {
    $snapshot = Join-Path $captures "$board.png"
    $bounds = [IO.Path]::ChangeExtension($snapshot, '.boxes.json')
    $startedAt = [DateTime]::UtcNow
    $start = [Diagnostics.ProcessStartInfo]::new($app)
    $start.WorkingDirectory = Split-Path -Parent $app
    $start.UseShellExecute = $false
    $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $start.RedirectStandardError = $true
    foreach ($argument in '--parity', $board, '--snapshot', $snapshot) {
        $start.ArgumentList.Add($argument)
    }
    if ($board -in @('WinHome', 'WinOnboarding1')) { $start.ArgumentList.Add('--check-preview') }

    $process = [Diagnostics.Process]::Start($start)
    try {
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            $process.Kill()
            throw "Capture timed out for $board."
        }
        $message = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw "Capture failed for $board (exit $($process.ExitCode)). $message"
        }
    } finally {
        $process.Dispose()
    }

    foreach ($artifact in $snapshot, $bounds) {
        $file = Get-Item -LiteralPath $artifact
        if ($file.Length -eq 0 -or $file.LastWriteTimeUtc -lt $startedAt) {
            throw "Capture did not write a fresh artifact: $artifact"
        }
    }
    $geometry = Get-Content -LiteralPath $bounds -Raw | ConvertFrom-Json
    $surface = if ($board.StartsWith('WinTray')) { 'tray.panel' }
        elseif ($board.StartsWith('WinOnboarding')) { 'onboarding' }
        else { 'window' }
    $window = @($geometry.elements | Where-Object name -eq $surface)
    if ($geometry.scale -le 0 -or $window.Count -ne 1 -or $geometry.elements.Count -le 1) {
        throw "Capture did not produce window and element bounds for $board."
    }
}

& $Python (Join-Path $PSScriptRoot 'parity.py') --run $run --boards ($Boards -join ',') --ref $reference
if ($LASTEXITCODE -ne 0) { throw "The comparison script failed (exit $LASTEXITCODE)." }
