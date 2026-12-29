<#
.SYNOPSIS
  Runs the whole Windows Core suite in two passes, as scripts/verify.sh does on macOS: everything that
  tolerates load in parallel, then the few suites that cannot overlap, one test at a time.
  ci-local.ps1 and windows-release.yml call it, so there is one definition. Run scripts/windows/env.ps1
  first. Arguments are passed to every `swift` call (arm64 needs -Xcxx/-Xcc flags).

.EXAMPLE
  ./scripts/windows/test.ps1
#>
#Requires -Version 7.4
$ErrorActionPreference = 'Stop'
$flags = $args
# CI builds in its own step, to save the build cache before the tests (#958).
$skipBuild = $env:BEEPBAR_SKIP_BUILD -eq '1'

Set-Location (Join-Path $PSScriptRoot '../..')

# The parallel pass runs one test target at a time: the engine suites have time limits, and next to the
# disk-heavy Core suites on a 4-core runner their tests waited minutes for a thread and ran past them.
# The serial pass. A suite goes here only if it cannot overlap with others, with the reason:
#  - BoundedScriptCallTests checks real time bounds (tens to hundreds of ms); in parallel, the
#    4-core runners starve them and a 10-second "never reached" timeout fires first (arm64).
$serial = '^BeepbarCoreTests\.BoundedScriptCallTests/'

function Invoke-Swift {
    & swift @args @flags
    if ($LASTEXITCODE -ne 0) { throw "swift $($args[0]) failed with exit code $LASTEXITCODE" }
}

# A test process that ends early can still exit 0, so each pass must print its summary, and the two
# passes together must run every test `swift test list` knows: the filter cannot lose one.
function Invoke-Pass([string] $Name, [string[]] $Arguments) {
    Write-Host "== $Name pass"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Invoke-Swift test --skip-build @Arguments | Tee-Object -Variable output | Out-Host
    $summary = @($output | Select-String 'Test run with (\d+) tests? .*passed')
    if ($summary.Count -eq 0) { throw "The $Name pass printed no passing summary" }
    $count = ($summary | ForEach-Object { [int] $_.Matches[0].Groups[1].Value } | Measure-Object -Sum).Sum
    Write-Host ("== $Name pass: $count tests in {0:n0} s" -f $clock.Elapsed.TotalSeconds)
    $count
}

if (-not $skipBuild) { Invoke-Swift build --build-tests }
$names = @(Invoke-Swift test list --skip-build | Where-Object { $_ -match '^Beepbar\w+Tests\.' })
$listed = $names.Count
$targets = @($names | ForEach-Object { $_.Split('.')[0] } | Sort-Object -Unique)
$parallel = 0
foreach ($target in $targets) {
    if ($target -ne 'BeepbarEngineTests') { $parallel += Invoke-Pass "parallel $target" @('--filter', "^$target\.", '--skip', $serial); continue }
    # Every test of a pass starts at once and shares the cores until the end, while its time limit runs: with 973 engine
    # tests the 4-core arm64 runner finished most of them at 60 s, the limit of one, and with 428 a slow x64 runner at 84 s
    # (53 s on the others). So many tests at a time, by name and not by suite: one suite of recordings tests grew past what
    # a pass can hold (278 tests with its neighbours ran past 60 s on x64, #780). 150 names stay well under the 32k
    # characters of a Windows command line. The names are dealt out like cards: in a row, 150 recordings tests, which wait
    # for the disk, made one pass of 41 to 64 s next to others of 3 s (#830).
    $tests = @($names | Where-Object { $_.StartsWith("$target.") -and $_ -notmatch $serial })
    $passes = [Math]::Ceiling($tests.Count / 150)
    for ($pass = 0; $pass -lt $passes; $pass++) {
        $group = @(for ($i = $pass; $i -lt $tests.Count; $i += $passes) { $tests[$i] })
        $filter = ($group | ForEach-Object { [regex]::Escape($_.Substring($target.Length + 1)) }) -join '|'
        $parallel += Invoke-Pass "parallel $target ($($group.Count))" @('--filter', "^$target\.($filter)(/|`$)")
    }
}
$alone = Invoke-Pass 'serial' @('--no-parallel', '--filter', $serial)
if ($alone -eq 0 -or $parallel + $alone -ne $listed) {
    throw "Ran $parallel parallel + $alone serial tests, but the package lists $listed"
}
Write-Host "== $listed tests: $parallel in parallel, $alone in serial"
