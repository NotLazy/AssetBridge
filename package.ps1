# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([string]$SdkRoot, [switch]$Offline)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
. (Join-Path $PSScriptRoot 'tools/msvc.ps1')
& (Join-Path $PSScriptRoot 'test.ps1') -SdkRoot $SdkRoot -Offline:$Offline
$repository=$PSScriptRoot
$out=Get-AssetBridgeOutDirectory -RepositoryRoot $repository
$version=Get-AssetBridgeVersion -ManifestPath (Join-Path $repository 'package-reader/Cargo.toml')
$sdk=& (Join-Path $repository 'tools/bootstrap-ue4ss-sdk.ps1') -RepositoryRoot $repository -SdkRoot $SdkRoot -Offline:$Offline
$dll=Join-Path $out 'ue4ss/release/main.dll'
if ((Get-Item -LiteralPath $dll).VersionInfo.ProductVersion -ne $version) { throw 'Package DLL version resource differs from Cargo version' }
$exports=@(& dumpbin.exe /nologo /exports $dll)
$exportNames=@(foreach ($line in $exports) {
    if ($line -match '^\s+\d+\s+[0-9a-f]+\s+[0-9a-f]+\s+(\S+)') { $Matches[1] }
})
if ($LASTEXITCODE -ne 0 -or $exportNames.Count -ne 2 -or 'start_mod' -notin $exportNames -or 'uninstall_mod' -notin $exportNames) {
    throw 'UE4SS DLL must expose start_mod and uninstall_mod'
}
$stage=Join-Path $out ('ue4ss/package-'+[Guid]::NewGuid().ToString('N'))
$mod=Join-Path $stage 'ue4ss/Mods/TLCAddonRegistrar'
New-Item -ItemType Directory -Force -Path (Join-Path $mod 'dlls') | Out-Null
Copy-Item -LiteralPath $dll -Destination (Join-Path $mod 'dlls/main.dll')
Copy-Item -LiteralPath (Join-Path $repository 'Scripts') -Destination (Join-Path $mod 'Scripts') -Recurse
[IO.File]::WriteAllText((Join-Path $mod 'enabled.txt'),'')
Copy-Item -LiteralPath (Join-Path $repository 'README.md') -Destination (Join-Path $stage 'README.md')
$license=Join-Path $repository 'LICENSE'
if (-not (Test-Path -LiteralPath $license)) { $license=Join-Path $repository 'LICENSE.txt' }
Copy-Item -LiteralPath $license -Destination (Join-Path $stage ([IO.Path]::GetFileName($license)))
Invoke-AssetBridgeNative -FilePath 'python' -Arguments @((Join-Path $repository 'tools/third_party_notices.py'),
    '--manifest',(Join-Path $repository 'package-reader/Cargo.toml'),'--output',(Join-Path $stage 'THIRD-PARTY-NOTICES.txt'),'--sdk-root',$sdk.Root)
$archive=Join-Path $out "AssetBridge_UE4SS-$version.zip"
if (Test-Path -LiteralPath $archive) {
    $retired=Join-Path $out ('archive/'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-fffffff'))
    New-Item -ItemType Directory -Force -Path $retired | Out-Null
    Move-Item -LiteralPath $archive -Destination (Join-Path $retired ([IO.Path]::GetFileName($archive)))
}
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -CompressionLevel Optimal
Add-Type -AssemblyName System.IO.Compression.FileSystem
$expected=@{}
Get-ChildItem -LiteralPath $stage -File -Recurse | ForEach-Object {
    $relative=$_.FullName.Substring($stage.Length+1).Replace('\','/')
    $expected[$relative]=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
}
$zip=[IO.Compression.ZipFile]::OpenRead($archive)
try {
    $seen=@{}
    foreach ($entry in $zip.Entries) {
        if ($entry.FullName.EndsWith('/')) { continue }
        if (-not $expected.ContainsKey($entry.FullName) -or $seen.ContainsKey($entry.FullName)) {
            throw "Unexpected or duplicate ZIP entry: $($entry.FullName)"
        }
        $seen[$entry.FullName]=$true
        $stream=$entry.Open();$sha=[Security.Cryptography.SHA256]::Create()
        try { $actual=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose();$stream.Dispose() }
        if ($actual -ne $expected[$entry.FullName]) { throw "ZIP content differs: $($entry.FullName)" }
    }
    if ($seen.Count -ne $expected.Count) { throw 'The ZIP is missing staged files' }
} finally { $zip.Dispose() }
$files=Get-ChildItem -LiteralPath $stage -File -Recurse | ForEach-Object {
    [PSCustomObject]@{path=$_.FullName.Substring($stage.Length+1).Replace('\','/');sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
}
[PSCustomObject]@{version=$version;requires_ue4ss=$true;files=@($files);zip_sha256=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()} |
    ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $out 'ue4ss-package-verification.json') -Encoding UTF8
Write-Host "Packaged $archive"
} finally { Pop-Location }
