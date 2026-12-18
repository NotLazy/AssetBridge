# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([string]$SdkRoot, [switch]$Offline, [switch]$SkipBuild, [string]$GameExecutable)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
. (Join-Path $PSScriptRoot 'tools/msvc.ps1')
Initialize-AssetBridgeBuildTools
$repository=$PSScriptRoot
if (-not $SkipBuild) { & (Join-Path $repository 'build.ps1') -SdkRoot $SdkRoot -Offline:$Offline }
$out=Get-AssetBridgeOutDirectory -RepositoryRoot $repository
$sdk=& (Join-Path $repository 'tools/bootstrap-ue4ss-sdk.ps1') -RepositoryRoot $repository -SdkRoot $SdkRoot -Offline:$Offline
$testOutput=Join-Path $out ('tests/ue4ss-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-fffffff'))
New-Item -ItemType Directory -Force -Path $testOutput | Out-Null
$luaRoot=Join-Path $sdk.SourceRoot 'deps/first/LuaRaw'
$luaSources=@(Get-ChildItem -LiteralPath (Join-Path $luaRoot 'src') -Filter '*.c' | Where-Object Name -ne 'luac.c' | ForEach-Object FullName)
Push-Location $testOutput
try {
    $luaCompile=@('/nologo','/TC','/c','/O2','/MD',"/I$luaRoot/include","/I$luaRoot/src")+$luaSources
    Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments $luaCompile
    $objects=@(Get-ChildItem -LiteralPath $testOutput -Filter '*.obj' | ForEach-Object FullName)
    Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments ($objects+@('/Fe:lua.exe'))
    foreach ($suite in @('conflicts','optional','discovery')) {
        Invoke-AssetBridgeNative -FilePath (Join-Path $testOutput 'lua.exe') -Arguments @((Join-Path $repository 'test_frontend.lua'),$repository,$suite)
    }
    Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments @('/nologo','/TC','/c','/O2','/MD','/W0',
        '/DMINIZ_NO_ARCHIVE_APIS','/DMINIZ_NO_DEFLATE_APIS','/DMINIZ_NO_STDIO','/DMINIZ_NO_TIME',
        (Join-Path $repository 'vendor/miniz/miniz_tinfl.c'),'/Fominiz_tinfl.obj')
    $runtimeObjects=@($objects | Where-Object { [IO.Path]::GetFileName($_) -ne 'lua.obj' })
    $readerCompile=@('/nologo','/O2','/MD','/EHsc','/std:c++20','/W4','/WX',"/I$luaRoot/include",
        (Join-Path $repository 'test_discovery.cpp'))+$runtimeObjects+@('miniz_tinfl.obj','bcrypt.lib','/Fe:test_reader.exe','/Fo:test_reader.obj')
    Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments $readerCompile
    Invoke-AssetBridgeNative -FilePath 'python' -Arguments @((Join-Path $repository 'tests/synthetic_fixtures.py'),(Join-Path $testOutput 'fixtures'))
    Invoke-AssetBridgeNative -FilePath (Join-Path $testOutput 'test_reader.exe') -Arguments @((Join-Path $repository 'tests/reader_synthetic.lua'),$repository,(Join-Path $testOutput 'fixtures/fixtures.json'))
    Invoke-AssetBridgeNative -FilePath 'cl.exe' -Arguments @('/nologo','/O2','/MD','/EHsc','/std:c++20','/W4','/WX',
        (Join-Path $repository 'test_capabilities.cpp'),'/Fe:test_capabilities.exe','/Fo:test_capabilities.obj')
    $capabilityArguments=@()
    if ($GameExecutable) {
        $GameExecutable=[IO.Path]::GetFullPath($GameExecutable)
        if (-not (Test-Path -LiteralPath $GameExecutable -PathType Leaf)) { throw 'Optional game executable does not exist' }
        $capabilityArguments+= $GameExecutable
    }
    Invoke-AssetBridgeNative -FilePath (Join-Path $testOutput 'test_capabilities.exe') -Arguments $capabilityArguments
} finally { Pop-Location }
$oldFlags,$oldTarget=$env:RUSTFLAGS,$env:CARGO_TARGET_DIR
try {
    $env:RUSTFLAGS='-C target-feature=-crt-static'
    $env:CARGO_TARGET_DIR=Join-Path $out 'cargo/ue4ss'
    $cargoArgs=@('test','--locked','--target','x86_64-pc-windows-msvc','--manifest-path',(Join-Path $repository 'package-reader/Cargo.toml'))
    if ($Offline) { $cargoArgs+='--offline' }
    Invoke-AssetBridgeNative -FilePath 'cargo.exe' -Arguments $cargoArgs
    $templateArgs=@('run','--locked','--release','--target','x86_64-pc-windows-msvc','--manifest-path',
        (Join-Path $repository 'package-reader/Cargo.toml'),'--bin','template-generator')
    if ($Offline) { $templateArgs+='--offline' }
    $templateArgs+=@('--','--check',(Join-Path $repository 'common/templates/feature.zen'))
    Invoke-AssetBridgeNative -FilePath 'cargo.exe' -Arguments $templateArgs
} finally { $env:RUSTFLAGS,$env:CARGO_TARGET_DIR=$oldFlags,$oldTarget }
Write-Host "UE4SS synthetic tests passed. Outputs: $testOutput"
} finally { Pop-Location }
