# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([string]$SdkRoot, [switch]$Offline)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
. (Join-Path $PSScriptRoot 'tools/msvc.ps1')
Initialize-AssetBridgeBuildTools
$repository = $PSScriptRoot
$out = Get-AssetBridgeOutDirectory -RepositoryRoot $repository
$native = Join-Path $out 'ue4ss/release'
$target = Join-Path $out 'cargo/ue4ss'
$manifest = Join-Path $repository 'package-reader/Cargo.toml'
$version = Get-AssetBridgeVersion -ManifestPath $manifest
New-Item -ItemType Directory -Force -Path $native | Out-Null
$sdk = & (Join-Path $repository 'tools/bootstrap-ue4ss-sdk.ps1') -RepositoryRoot $repository -SdkRoot $SdkRoot -Offline:$Offline
$library = Join-Path $target 'x86_64-pc-windows-msvc/release/assetbridge_package_reader.lib'
Invoke-AssetBridgeNative -FilePath 'python' -Arguments @((Join-Path $repository 'tools/prepare_ue4ss_sdk.py'),
    '--repository-root',$repository,'--sdk-root',$sdk.Root,'--dll-path',$sdk.DllPath,'--out-dir',$native,'--rust-library',$library)
$oldFlags,$oldTarget=$env:RUSTFLAGS,$env:CARGO_TARGET_DIR
try {
    $env:RUSTFLAGS='-C target-feature=-crt-static'
    $env:CARGO_TARGET_DIR=$target
    $cargoArgs=@('build','--locked','--release','--target','x86_64-pc-windows-msvc','--manifest-path',$manifest)
    if ($Offline) { $cargoArgs+='--offline' }
    Invoke-AssetBridgeNative -FilePath 'cargo.exe' -Arguments $cargoArgs
    Push-Location $native
    try {
        Invoke-AssetBridgeNative -FilePath 'rc.exe' -Arguments @('/nologo','/fomain.res',(Join-Path $repository 'ue4ss-version.rc'))
        Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments @('/nologo','/TC','/c','/O2','/MD','/W0',
            '/DMINIZ_NO_ARCHIVE_APIS','/DMINIZ_NO_DEFLATE_APIS','/DMINIZ_NO_STDIO','/DMINIZ_NO_TIME',
            (Join-Path $repository 'vendor/miniz/miniz_tinfl.c'),'/Fominiz_tinfl.obj')
        Invoke-AssetBridgeNative -FilePath 'lib.exe' -Arguments @('/nologo','/machine:x64','/def:UE4SS.def','/out:UE4SS.lib')
        Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments @("@$native/compile.rsp")
    } finally { Pop-Location }
    if ((Get-Item -LiteralPath (Join-Path $native 'main.dll')).VersionInfo.ProductVersion -ne $version) {
        throw 'UE4SS DLL resource version does not match package-reader/Cargo.toml'
    }
    Write-Host "Built AssetBridge ${version} UE4SS: $(Join-Path $native 'main.dll')"
} finally { $env:RUSTFLAGS,$env:CARGO_TARGET_DIR=$oldFlags,$oldTarget }
} finally { Pop-Location }
