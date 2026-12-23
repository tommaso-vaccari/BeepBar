<#
.SYNOPSIS
  Builds the minimal LGPL ffmpeg.exe that Windows lecture-audio enhancement runs (issue #491).

.DESCRIPTION
  Version, source SHA-256 and configure flags are read from scripts/build-ffmpeg.sh, the macOS
  build, so both platforms ship the same FFmpeg with the same components. Only the platform
  flags differ: MSVC, static C runtime (no redistributable needed next to the exe).

  Needs Visual Studio with the C++ tools and MSYS2 with `make`, `diffutils` and, for x64,
  `nasm`. arm64 is cross-compiled from x64 and needs no extra package (gas-preprocessor is
  downloaded here, pinned by commit and SHA-256).

  Outputs in -Output: ffmpeg.exe, COPYING.LGPLv2.1, NOTICE.txt, ffmpeg-source.tar.gz (source
  archive and build scripts), SHA256SUMS.

.EXAMPLE
  ./scripts/build-ffmpeg.ps1 -Arch x64 -Output out/ffmpeg-x64
#>
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [string] $Output,
    [ValidateSet('x64', 'arm64')] [string] $Arch = 'x64',
    # A local ffmpeg-<version>.tar.xz instead of the download; its SHA-256 is checked all the same.
    [string] $Archive,
    [string] $Msys2Root = $(if ($env:MSYS2_ROOT) { $env:MSYS2_ROOT } else { 'C:\msys64' })
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$gasCommit = 'ac1836309c2e77023c228b7184485597286289d3'
$gasSha256 = '7124d70cdecba7c5612f9a71fbf3f28514dd9c2ca3022f58ad793f88bb925fcf'

function Assert-Sha256([string] $Path, [string] $Expected) {
    $actual = (Get-FileHash -Algorithm SHA256 $Path).Hash
    if ($actual -ne $Expected) { throw "SHA-256 mismatch for $Path`: $actual, expected $Expected" }
}

# --- Version and flags, from the macOS script -------------------------------------------------
$macScript = Join-Path $PSScriptRoot 'build-ffmpeg.sh'
$text = (Get-Content -Raw $macScript) -replace "`r", ''
if ($text -notmatch '(?m)^version=(\S+)$') { throw "No version= in $macScript" }
$version = $Matches[1]
if ($text -notmatch '(?m)^sha256=([0-9a-f]{64})$') { throw "No sha256= in $macScript" }
$sha256 = $Matches[1]
if ($text -notmatch '(?ms)^\./configure \\\n(.*?)\n(?=make )') { throw "No ./configure block in $macScript" }
$flags = @($Matches[1] -split '[\s\\]+' | Where-Object { $_ -match '^--(enable|disable)-' })
foreach ($required in '--disable-everything', '--disable-network', '--enable-ffmpeg') {
    if ($flags -notcontains $required) { throw "$required not read from $macScript" }
}
if (-not ($flags -like '--enable-filter=*')) { throw "No --enable-filter read from $macScript" }
if ($flags -match '--enable-(gpl|nonfree|version3)') { throw 'The build must stay LGPL 2.1' }

# --- MSVC environment -------------------------------------------------------------------------
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -property installationPath
if (-not $vs) { throw 'Visual Studio with the C++ tools is required' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvarsall.bat'
$target = if ($Arch -eq 'arm64') { 'x64_arm64' } else { 'x64' }
$environment = cmd /c "`"$vcvars`" $target >nul && set"
if ($LASTEXITCODE -ne 0) { throw "vcvarsall $target failed" }
foreach ($line in $environment) {
    $name, $value = $line -split '=', 2
    if ($name -and $null -ne $value) { Set-Item -Path "env:$name" -Value $value }
}

$bash = Join-Path $Msys2Root 'usr\bin\bash.exe'
if (-not (Test-Path $bash)) { throw "MSYS2 not found at $Msys2Root (set MSYS2_ROOT)" }

# --- Source ------------------------------------------------------------------------------------
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$work = Join-Path ([IO.Path]::GetTempPath()) "beepbar-ffmpeg-$Arch-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory $work | Out-Null
try {
    $sourceArchive = Join-Path $work "ffmpeg-$version.tar.xz"
    if ($Archive) { Copy-Item $Archive $sourceArchive }
    else { Invoke-WebRequest "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz" -OutFile $sourceArchive -MaximumRetryCount 3 -RetryIntervalSec 10 }
    Assert-Sha256 $sourceArchive $sha256

    $configure = @($flags) + @('--toolchain=msvc', '--extra-cflags=-MT', '--enable-w32threads')
    if ($Arch -eq 'arm64') {
        $gas = Join-Path $work 'bin\gas-preprocessor.pl'
        New-Item -ItemType Directory (Split-Path $gas) | Out-Null
        Invoke-WebRequest "https://raw.githubusercontent.com/FFmpeg/gas-preprocessor/$gasCommit/gas-preprocessor.pl" -OutFile $gas -MaximumRetryCount 3 -RetryIntervalSec 10
        Assert-Sha256 $gas $gasSha256
        $configure += '--arch=arm64', '--target-os=win32', '--enable-cross-compile'
    } else {
        $configure += '--arch=x86_64', '--target-os=win64'
    }

    # MSYS2 ships its own `link`, which would shadow MSVC's: cl's folder goes first. The inherited
    # Windows PATH carries the MSVC tools vcvarsall just set.
    $quoted = ($configure | ForEach-Object { "'$_'" }) -join ' '
    $build = @"
set -euo pipefail
export PATH="`$(dirname "`$(command -v cl)"):`$PATH"
work="`$(cygpath -u '$work')"
export PATH="`$PATH:`$work/bin"
[ -f "`$work/bin/gas-preprocessor.pl" ] && chmod +x "`$work/bin/gas-preprocessor.pl"
cd "`$work"
tar -xJf 'ffmpeg-$version.tar.xz'
cd 'ffmpeg-$version'
./configure $quoted || { tail -n 80 ffbuild/config.log; exit 1; }
make -j"`$(nproc)" ffmpeg.exe
"@
    $buildScript = Join-Path $work 'build.sh'
    [IO.File]::WriteAllText($buildScript, $build.Replace("`r", ''))
    $env:MSYS2_PATH_TYPE = 'inherit'
    $env:CHERE_INVOKING = '1'
    & $bash -lc "bash `"`$(cygpath -u '$buildScript')`""
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg build failed with exit code $LASTEXITCODE" }

    $tree = Join-Path $work "ffmpeg-$version"
    $exe = Join-Path $tree 'ffmpeg.exe'

    # Only DLLs that are part of Windows: nothing to redistribute next to the helper.
    $imports = @(& dumpbin /nologo /dependents $exe | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '\.dll$' })
    if ($LASTEXITCODE -ne 0 -or -not $imports) { throw 'dumpbin /dependents failed' }
    $foreign = @($imports | Where-Object { $_ -notmatch '^(kernel32|advapi32|bcrypt|user32|shell32|ole32|psapi|secur32|ws2_32)\.dll$' })
    if ($foreign) { throw "ffmpeg.exe imports unexpected DLLs: $($foreign -join ', ')" }

    Copy-Item $exe (Join-Path $Output 'ffmpeg.exe')
    Copy-Item (Join-Path $tree 'COPYING.LGPLv2.1') $Output
    Copy-Item (Join-Path $PSScriptRoot '..\windows\ffmpeg\NOTICE.txt') $Output

    $source = Join-Path $work 'source'
    New-Item -ItemType Directory $source | Out-Null
    Copy-Item $sourceArchive, $macScript, $PSCommandPath $source
    # Windows' own bsdtar, not a GNU tar that may be first on PATH (it reads `C:` as a host).
    & (Join-Path $env:SystemRoot 'System32\tar.exe') -czf (Join-Path $Output 'ffmpeg-source.tar.gz') -C $source .
    if ($LASTEXITCODE -ne 0) { throw 'Could not archive the corresponding source' }

    Get-ChildItem $Output -File | Where-Object Name -ne 'SHA256SUMS' | Sort-Object Name | ForEach-Object {
        "$((Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLowerInvariant())  $($_.Name)"
    } | Set-Content (Join-Path $Output 'SHA256SUMS')
    Write-Host ("ffmpeg.exe {0} {1}: {2:N0} bytes" -f $version, $Arch, (Get-Item $exe).Length)
}
finally {
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
