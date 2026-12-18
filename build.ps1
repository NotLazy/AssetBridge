# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([switch]$DebugBuild)
$ErrorActionPreference = 'Stop'
Push-Location -LiteralPath $PSScriptRoot
try {
. (Join-Path $PSScriptRoot 'tools/msvc.ps1')
Initialize-AssetBridgeBuildTools

$repository = $PSScriptRoot
$bootstrap = Join-Path $repository 'bootstrap'
$manifest = Join-Path $bootstrap 'Cargo.toml'
$version = Get-AssetBridgeVersion -ManifestPath $manifest
$numericVersion = (($version -replace '-beta$', '') -split '\.') -join ','
$numericVersion += ',0'
$out = Get-AssetBridgeOutDirectory -RepositoryRoot $repository
$profile = if ($DebugBuild) { 'debug' } else { 'release' }
$native = Join-Path $out "standalone/$profile"
$target = Join-Path $out 'cargo/standalone'
New-Item -ItemType Directory -Path $native -Force | Out-Null
$oldFlags, $oldTarget, $oldVersion = $env:RUSTFLAGS, $env:CARGO_TARGET_DIR, $env:ASSETBRIDGE_VERSION
try {
    $env:RUSTFLAGS = '-C target-feature=+crt-static'
    $env:CARGO_TARGET_DIR = $target
    $env:ASSETBRIDGE_VERSION = $version
    $cargoArgs = @('build', '--locked', '--manifest-path', $manifest, '--message-format=json-render-diagnostics')
    if (-not $DebugBuild) { $cargoArgs += '--release' }
    $messages = @(& cargo.exe @cargoArgs)
    $cargoExit = $LASTEXITCODE
    $luaLibraries = @()
    foreach ($line in $messages) {
        try { $message = $line | ConvertFrom-Json } catch { Write-Host $line; continue }
        if ($message.reason -eq 'compiler-message') { Write-Host $message.message.rendered }
        if ($message.reason -eq 'build-script-executed') {
            foreach ($linkedPath in @($message.linked_paths)) {
                $candidate = Join-Path ($linkedPath -replace '^native=', '') 'lua5.4.lib'
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { $luaLibraries += $candidate }
            }
        }
    }
    if ($cargoExit -ne 0) { throw "Cargo build failed with exit code $cargoExit." }
    $luaLibraries = @($luaLibraries | Select-Object -Unique)
    if ($luaLibraries.Count -ne 1) {
        throw 'Cargo did not report exactly one embedded Lua 5.4 library for this build.'
    }
    $resource = Join-Path $native 'version.rc'
    @"
#include <windows.h>
1 VERSIONINFO
FILEVERSION $numericVersion
PRODUCTVERSION $numericVersion
FILEOS VOS_NT_WINDOWS32
FILETYPE VFT_DLL
BEGIN
 BLOCK "StringFileInfo"
 BEGIN
  BLOCK "040904b0"
  BEGIN
   VALUE "FileDescription", "AssetBridge native Game Features compatibility"
   VALUE "FileVersion", "$version"
   VALUE "ProductName", "AssetBridge"
   VALUE "ProductVersion", "$version"
   VALUE "OriginalFilename", "version.dll"
  END
 END
 BLOCK "VarFileInfo"
 BEGIN
  VALUE "Translation", 0x409, 1200
 END
END
"@ | Set-Content -LiteralPath $resource -Encoding ASCII
    Push-Location $native
    try {
        Invoke-AssetBridgeNative -FilePath 'ml64.exe' -Arguments @('/nologo', '/c', '/Foforward.obj', (Join-Path $bootstrap 'forward.asm'))
        Invoke-AssetBridgeNative -FilePath 'rc.exe' -Arguments @('/nologo', '/foversion.res', $resource)
        $libraries = @('kernel32.lib','user32.lib','advapi32.lib','bcrypt.lib','ntdll.lib','userenv.lib','ws2_32.lib','crypt32.lib','secur32.lib','shell32.lib','ole32.lib')
        $compile = @('/nologo','/std:c++17','/EHsc','/W4','/WX','/O2','/MT','/LD', (Join-Path $bootstrap 'proxy.cpp'),
            'forward.obj','version.res', (Join-Path $target "$profile/assetbridge_runtime.lib"), $luaLibraries[0],
            '/link', "/DEF:$(Join-Path $bootstrap 'version.def')", '/OUT:version.dll') + $libraries
        Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments $compile
        Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments @('/nologo','/std:c++17','/EHsc','/W4','/WX','/O2','/MT',
            (Join-Path $bootstrap 'proxy_smoke.cpp'), '/Fe:proxy_smoke.exe', '/link', 'version.lib')
    } finally { Pop-Location }
    Write-Host "Built AssetBridge ${version}: $(Join-Path $native 'version.dll')"
} finally {
    $env:RUSTFLAGS, $env:CARGO_TARGET_DIR, $env:ASSETBRIDGE_VERSION = $oldFlags, $oldTarget, $oldVersion
}
} finally {
    Pop-Location
}
