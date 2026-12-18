# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
$ErrorActionPreference = 'Stop'
Push-Location -LiteralPath $PSScriptRoot
try {
. (Join-Path $PSScriptRoot 'tools/msvc.ps1')

# Packaging always builds and runs the public synthetic tests first.
& (Join-Path $PSScriptRoot 'test.ps1')
$out = Get-AssetBridgeOutDirectory -RepositoryRoot $PSScriptRoot
$manifest = Join-Path $PSScriptRoot 'bootstrap/Cargo.toml'
$version = Get-AssetBridgeVersion -ManifestPath $manifest
$dll = Join-Path $out 'standalone/release/version.dll'
if ((Get-Item -LiteralPath $dll).VersionInfo.ProductVersion -ne $version) {
    throw 'The DLL resource version does not match Cargo.toml.'
}

$bytes = [IO.File]::ReadAllBytes($dll)
if ($bytes.Length -lt 64 -or [BitConverter]::ToUInt16($bytes, 0) -ne 0x5a4d) { throw 'Invalid PE DOS header.' }
$offset = [BitConverter]::ToInt32($bytes, 0x3c)
if ($offset -lt 0 -or $offset -gt $bytes.Length - 6 -or [BitConverter]::ToUInt32($bytes, $offset) -ne 0x4550 -or
    [BitConverter]::ToUInt16($bytes, $offset + 4) -ne 0x8664) { throw 'The release DLL is not a Windows x64 PE file.' }
$exportsText = @(Invoke-AssetBridgeNative -FilePath 'dumpbin.exe' -Arguments @('/nologo', '/exports', $dll))
$exports = @($exportsText | ForEach-Object {
    if ($_ -match '^\s+\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(\w+)') { $Matches[1] }
})
$expected = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'bootstrap/version.def') | ForEach-Object {
    if ($_ -match '^(\w+)=') { $Matches[1] }
})
if ($exports.Count -ne 17 -or @(Compare-Object ($expected | Sort-Object) ($exports | Sort-Object)).Count -ne 0) {
    throw 'The release DLL does not expose the expected 17 Windows version exports.'
}
$dependenciesText = @(Invoke-AssetBridgeNative -FilePath 'dumpbin.exe' -Arguments @('/nologo', '/dependents', $dll))
$dependencies = @($dependenciesText | ForEach-Object {
    if ($_ -match '^\s+([\w.-]+\.dll)\s*$') { $Matches[1].ToLowerInvariant() }
})
$allowed = @('kernel32.dll','user32.dll','ntdll.dll','api-ms-win-core-synch-l1-2-0.dll','bcryptprimitives.dll')
foreach ($dependency in $dependencies) {
    if ($dependency -notin $allowed) { throw "Unexpected runtime dependency: $dependency" }
}
if ($dependencies.Count -eq 0) { throw 'dumpbin did not report the DLL dependencies.' }

$stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-fffffff')
$release = Join-Path $out "packages/AssetBridge-$version-$stamp"
New-Item -ItemType Directory -Path $release -Force | Out-Null
Copy-Item -LiteralPath $dll -Destination (Join-Path $release 'version.dll')
foreach ($name in @('README.md', 'LICENSE.txt')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $release $name)
}
Invoke-AssetBridgeNative -FilePath 'python.exe' -Arguments @((Join-Path $PSScriptRoot 'tools/third_party_notices.py'),
    '--manifest', $manifest, '--output', (Join-Path $release 'THIRD-PARTY-NOTICES.txt'))
$files = [ordered]@{}
foreach ($file in @(Get-ChildItem -LiteralPath $release -File | Sort-Object Name)) {
    $files[$file.Name] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
}
$archive = Join-Path $out "AssetBridge-$version.zip"
if (Test-Path -LiteralPath $archive) {
    $history = Join-Path $out "archive/$stamp"
    New-Item -ItemType Directory -Path $history -Force | Out-Null
    Move-Item -LiteralPath $archive -Destination (Join-Path $history (Split-Path -Leaf $archive))
}
Compress-Archive -LiteralPath @((Get-ChildItem -LiteralPath $release -File).FullName) -DestinationPath $archive -CompressionLevel Optimal
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    if ($zip.Entries.Count -ne $files.Count) { throw 'The release ZIP has an unexpected file count.' }
    $seen = @{}
    foreach ($entry in $zip.Entries) {
        if (-not $files.Contains($entry.FullName) -or $seen.ContainsKey($entry.FullName)) {
            throw "Unexpected or duplicate release ZIP entry: $($entry.FullName)"
        }
        $seen[$entry.FullName] = $true
        $stream = $entry.Open()
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $actual = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose(); $stream.Dispose() }
        if ($actual -ne $files[$entry.FullName]) { throw "Release ZIP content differs: $($entry.FullName)" }
    }
} finally { $zip.Dispose() }
[ordered]@{
    version = $version
    created_utc = [DateTime]::UtcNow.ToString('o')
    architecture = 'x86_64'
    runtime_dependencies = $dependencies
    automated_tests = 'passed; synthetic inputs only; gameplay unverified'
    files = $files
    archive_sha256 = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $release 'verification.json') -Encoding UTF8
Write-Host "Packaged AssetBridge ${version}: $archive"
} finally {
    Pop-Location
}
