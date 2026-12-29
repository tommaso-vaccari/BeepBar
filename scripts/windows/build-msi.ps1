# Builds the per-user MSI (windows/installer/README.md): Core DLL, published app, app-local runtime, then WiX.
# The first -Version is the one stamped on the app; each version yields one MSI of the same payload.
#   ./scripts/windows/build-msi.ps1 -Arch x64 -Version 4.1.0 -FFmpeg out/ffmpeg -OutputDir out
#Requires -Version 7.4
param(
    [ValidateSet('x64', 'arm64')] [string]$Arch = 'x64',
    [Parameter(Mandatory)] [string[]]$Version,
    [Parameter(Mandatory)] [string]$OutputDir,
    # The folder that scripts/build-ffmpeg.ps1 made for the same -Arch.
    [Parameter(Mandatory)] [string]$FFmpeg,
    # Extra MSBuild properties of the app, "Name=value": the update test's feed and key.
    [string[]]$Property = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

foreach ($v in $Version) { if ($v -notmatch '^\d+\.\d+\.\d+$') { throw "invalid version '$v': expected MAJOR.MINOR.PATCH" } }
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$FFmpeg = (Resolve-Path $FFmpeg).Path
$out = New-Item -ItemType Directory -Force $OutputDir | ForEach-Object FullName
$payload = Join-Path $out 'app'
if (Test-Path $payload) { Remove-Item -Recurse -Force $payload }

& (Join-Path $PSScriptRoot 'env.ps1') -Arch $Arch
Set-Location $repo

# arm64 has no VS 2022: the STL version gate is lifted, as in windows-release.yml.
$swiftFlags = $Arch -eq 'arm64' ? @('-Xcxx', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH', '-Xcc', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH') : @()
swift build -c release --product BeepbarCore @swiftFlags
$core = swift build -c release --show-bin-path @swiftFlags

$platform = $Arch -eq 'arm64' ? 'ARM64' : 'x64'
dotnet publish windows/app/BeepBar.App -p:Platform=$platform -c Release -r "win-$Arch" -p:Version=$($Version[0]) @($Property | ForEach-Object { "-p:$_" }) -o $payload
# BeepBar.App.csproj leaves them out by name (#972): a .NET update that renames them would bring them back unseen.
$debugging = @(Get-ChildItem $payload -File | Where-Object Name -match '^(mscordaccore|mscordbi|createdump|Microsoft\.DiaSymReader)')
if ($debugging) { throw "debugging files in the app: $($debugging.Name -join ', ')" }
# The agent CLI (#595): one native file beside the app, which is the only BeepBar.exe it starts.
dotnet publish windows/app/BeepBar.Cli -p:Platform=$platform -c Release -r "win-$Arch" -p:Version=$($Version[0]) -p:PublishAot=true -o $payload

# Restarts BeepBar after an update (#475). Static CRT: it runs from a folder with nothing else in it.
$helperObjects = New-Item -ItemType Directory -Force (Join-Path $out 'helper-obj') | ForEach-Object FullName
cl /nologo /O1 /W4 /WX /MT /DUNICODE /D_UNICODE windows/installer/update-helper/main.c "/Fo$helperObjects\" "/Fe$(Join-Path $payload 'BeepBarUpdate.exe')" /link /MANIFEST:EMBED /SUBSYSTEM:WINDOWS /ENTRY:wmainCRTStartup shell32.lib ole32.lib
# The linker's manifest says asInvoker. Without one Windows can take a program with "Update" in its name for an installer
# and refuse to start it without elevation (error 740, seen on Arm64): the update then never runs.
if (-not (Select-String -LiteralPath (Join-Path $payload 'BeepBarUpdate.exe') -SimpleMatch 'asInvoker' -Quiet)) { throw 'BeepBarUpdate.exe has no asInvoker manifest' }

if (-not (Test-Path (Join-Path $payload 'WinSparkle.dll'))) { throw 'WinSparkle.dll was not published with the app' }

# env.ps1 put both on PATH. Not $env:VCPKG_ROOT: the VS developer shell points it at its own vcpkg.
$dlls = 'swiftCore.dll', 'sqlite3.dll' | ForEach-Object {
    $name = $_
    $folder = $env:PATH -split ';' | Where-Object { $_ -and (Test-Path (Join-Path $_ $name)) } | Select-Object -First 1
    if (-not $folder) { throw "$name not found on PATH" }
    $folder
}
$redist = Get-ChildItem (Join-Path $env:VCToolsRedistDir $Arch) -Directory -Filter 'Microsoft.VC*.CRT' | Select-Object -First 1
if (-not $redist) { throw "MSVC runtime redist folder not found under $env:VCToolsRedistDir" }
python scripts/windows_release.py stage --arch $Arch --app-dir $payload --build-dir $core `
    --search $dlls[0] --search $dlls[1] --vc-redist $redist.FullName

Get-ChildItem $payload -Recurse -Filter *.pdb | Remove-Item
# The Windows App SDK ships its control texts in some eighty languages; BeepBar speaks Italian and English, and any
# other Windows language falls back to en-US. Several of the others also carry language ids Windows Installer rejects.
$dropped = @(Get-ChildItem $payload -Directory | Where-Object {
    $_.Name -notin 'en-US', 'it-IT' -and -not (Get-ChildItem $_.FullName -Recurse -File | Where-Object Extension -ne '.mui')
})
$dropped | Remove-Item -Recurse
Write-Host "Removed $($dropped.Count) unused language folders: $($dropped.Name -join ', ')"
Copy-Item LICENSE (Join-Path $payload 'LICENSE.txt')
# Enhanced audio (#491) looks for it only here. The LGPL text goes with it, and its source with the release.
Copy-Item (Join-Path $FFmpeg 'ffmpeg.exe'), (Join-Path $FFmpeg 'COPYING.LGPLv2.1') $payload
Get-Content windows/release/THIRD_PARTY_NOTICES.txt, windows/installer/THIRD_PARTY_NOTICES.txt, (Join-Path $FFmpeg 'NOTICE.txt') |
    Set-Content (Join-Path $payload 'THIRD_PARTY_NOTICES.txt')

# Microsoft's small "Evergreen Bootstrapper". It has no versioned URL, so the signature is the check.
$webview = Join-Path $out 'MicrosoftEdgeWebview2Setup.exe'
Invoke-WebRequest 'https://go.microsoft.com/fwlink/p/?LinkId=2124703' -OutFile $webview
$signature = Get-AuthenticodeSignature $webview
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
    throw "WebView2 bootstrapper is not signed by Microsoft ($($signature.Status))"
}

foreach ($v in $Version) {
    dotnet build windows/installer/BeepBar.Installer.wixproj -c Release --no-incremental -p:Platform=$platform `
        -p:ProductVersion=$v -p:AppDir=$payload -p:WebView2Setup=$webview
    $msi = Get-ChildItem windows/installer/bin -Recurse -Filter "BeepBar-$v-windows-$Arch.msi" | Select-Object -First 1
    if (-not $msi) { throw "BeepBar-$v-windows-$Arch.msi was not produced" }
    Move-Item -Force $msi.FullName $out
}
