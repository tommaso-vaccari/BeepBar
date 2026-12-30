# The gate runs the already-built assembly (#961). The standalone Windows App workflow runs
# the solution's tests after building the solution and the Core on the same runner.
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [ValidateSet('x64', 'arm64')] [string] $Arch,
    [string] $AssemblyPath
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$bundle = Join-Path $env:RUNNER_TEMP 'windows-ci-core'
$manifest = Get-Content -Raw (Join-Path $bundle 'manifest.json') | ConvertFrom-Json -AsHashtable
if ($manifest.commit -cne (git rev-parse HEAD) -or $manifest.arch -cne $Arch) {
    throw 'The Core bundle must come from this checkout and architecture.'
}
$core = Join-Path $bundle 'dlls'
$files = @(Get-ChildItem -LiteralPath $core -File)
foreach ($required in 'BeepbarCore.dll', 'swiftCore.dll', 'sqlite3.dll') {
    if ($required -notin $files.Name) { throw "Core bundle missing $required" }
}
if ($files.Count -ne $manifest.files.Count) { throw 'Unexpected Core bundle file count.' }
foreach ($file in $files) {
    if ((Get-FileHash -LiteralPath $file.FullName).Hash -cne $manifest.files[$file.Name]) {
        throw "Core bundle checksum mismatch: $($file.Name)"
    }
}

# The real ABI tests must load Swift and SQLite only from the verified bundle, even on a runner
# that just built the Core for standalone verification.
$env:BEEPBAR_CORE_DIR = $core
$env:PATH = ($env:PATH -split ';' | Where-Object {
    $_ -and -not (Test-Path (Join-Path $_ 'swiftCore.dll')) -and -not (Test-Path (Join-Path $_ 'sqlite3.dll'))
}) -join ';'

$mb = [math]::Round(($files | Measure-Object Length -Sum).Sum / 1MB, 1)
"Core folder $Arch (DLL, Swift runtime, sqlite3): $mb MB" | Tee-Object -Append $env:GITHUB_STEP_SUMMARY
if ($AssemblyPath) {
    dotnet test $AssemblyPath -- RunConfiguration.TreatNoTestsAsError=true
} else {
    $platform = $Arch -eq 'arm64' ? 'ARM64' : 'x64'
    dotnet test windows/app/BeepBar.sln "-p:Platform=$platform" -c Release --no-build
}
