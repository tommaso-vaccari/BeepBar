# Stage a built BeepbarCore.dll for RealCoreAbiVersionMatches (#961). Call in the environment
# configured by env.ps1 so we copy the same Swift runtime and SQLite the build used.
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [ValidateSet('x64', 'arm64')] [string] $Arch,
    [Parameter(Mandatory)] [string] $Bundle
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$core = Join-Path $Bundle 'dlls'
New-Item -ItemType Directory -Path $core | Out-Null
Copy-Item -LiteralPath (Join-Path (swift build --show-bin-path) 'BeepbarCore.dll') -Destination $core
$runtime = $env:PATH -split ';' |
    Where-Object { $_ -and (Test-Path (Join-Path $_ 'swiftCore.dll')) } |
    Select-Object -First 1
if (-not $runtime) { throw 'swiftCore.dll not found on PATH' }
Copy-Item (Join-Path $runtime '*.dll') -Destination $core
# The VS developer shell may overwrite VCPKG_ROOT. The hosted runner's installation root stays fixed.
Copy-Item -LiteralPath (Join-Path $env:VCPKG_INSTALLATION_ROOT "installed\$Arch-windows\bin\sqlite3.dll") -Destination $core

$files = @{}
foreach ($file in Get-ChildItem -LiteralPath $core -File) {
    $files[$file.Name] = (Get-FileHash -LiteralPath $file.FullName).Hash
}
@{
    arch = $Arch
    commit = git rev-parse HEAD
    files = $files
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Bundle 'manifest.json')
