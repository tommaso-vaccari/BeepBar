# Fails unless the published app updates from the feed of its channel with the key the Mac app trusts, and is not a build
# of the update test (#475). Reads the assembly metadata of BeepBar.dll, so it checks what would be packaged.
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [string]$AppDir,
    # `dev`: a test build from dev, which reads the dev feed.
    [ValidateSet('stable', 'dev')] [string]$Channel = 'stable'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$release = $Channel -eq 'dev' ? 'windows-dev-feed' : 'windows-feed'
$feed = "https://github.com/tommaso-vaccari/BeepBar/releases/download/$release/appcast-windows.xml"
$plist = [xml](Get-Content -Raw (Join-Path $PSScriptRoot '..\..\App\Info.plist'))
$key = $plist.SelectSingleNode('//key[.="SUPublicEDKey"]/following-sibling::*[1]').InnerText

$metadata = @{}
foreach ($attribute in [Reflection.Assembly]::LoadFile((Resolve-Path (Join-Path $AppDir 'BeepBar.dll')).Path).GetCustomAttributesData()) {
    if ($attribute.AttributeType.Name -eq 'AssemblyMetadataAttribute') {
        $metadata[[string]$attribute.ConstructorArguments[0].Value] = [string]$attribute.ConstructorArguments[1].Value
    }
}

if ($metadata.ContainsKey('BeepBarUpdateTest')) { throw 'this is an update-test build' }
if ($metadata['BeepBarUpdateFeed'] -cne $feed) { throw "update feed is '$($metadata['BeepBarUpdateFeed'])', expected '$feed'" }
if ($metadata['BeepBarUpdateKey'] -cne $key) { throw 'update key is not SUPublicEDKey of App/Info.plist' }
Write-Host "ok: the app updates from the $Channel feed with the shipped key"
