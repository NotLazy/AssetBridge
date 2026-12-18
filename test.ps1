# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
Push-Location -LiteralPath $PSScriptRoot
try {
. (Join-Path $PSScriptRoot 'tools/msvc.ps1')
Initialize-AssetBridgeBuildTools
if (-not $SkipBuild) { & (Join-Path $PSScriptRoot 'build.ps1') }

$out = Get-AssetBridgeOutDirectory -RepositoryRoot $PSScriptRoot
$manifest = Join-Path $PSScriptRoot 'bootstrap/Cargo.toml'
$version = Get-AssetBridgeVersion -ManifestPath $manifest
$native = Join-Path $out 'standalone/release'
$stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-fffffff')
$testRoot = Join-Path $out "tests/$stamp"
$temporary = Join-Path $testRoot 'temporary'
New-Item -ItemType Directory -Path $temporary -Force | Out-Null
$oldFlags, $oldTarget, $oldVersion = $env:RUSTFLAGS, $env:CARGO_TARGET_DIR, $env:ASSETBRIDGE_VERSION
$oldTemp, $oldTmp = $env:TEMP, $env:TMP
try {
    $env:RUSTFLAGS = '-C target-feature=+crt-static'
    $env:CARGO_TARGET_DIR = Join-Path $out 'cargo/standalone'
    $env:ASSETBRIDGE_VERSION = $version
    $env:TEMP, $env:TMP = $temporary, $temporary
    # All Rust tests construct synthetic pak/registry/Zen inputs. No installed
    # game, private mod releases, extraction tools, Python or .NET SDK is needed.
    Invoke-AssetBridgeNative -FilePath 'cargo.exe' -Arguments @('test','--locked','--release','--manifest-path',$manifest,'--lib')
    Invoke-AssetBridgeNative -FilePath 'cargo.exe' -Arguments @('run','--locked','--release','--manifest-path',$manifest,
        '--bin','template-generator','--','--check',(Join-Path $PSScriptRoot 'common/templates/feature.zen'))

    $voyage = Join-Path $testRoot 'Voyage'
    $binary = Join-Path $voyage 'Binaries/Win64'
    $mods = Join-Path $voyage 'Content/Paks/~mods'
    New-Item -ItemType Directory -Path $binary, $mods -Force | Out-Null
    foreach ($name in @('version.dll', 'proxy_smoke.exe')) {
        $source = Join-Path $native $name
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw "Missing $source. Run build.ps1 before test.ps1 -SkipBuild."
        }
        Copy-Item -LiteralPath $source -Destination (Join-Path $binary $name)
    }
    Invoke-AssetBridgeNative -FilePath (Join-Path $binary 'proxy_smoke.exe') -Arguments @((Join-Path (Split-Path -Parent $mods) '*'))
    if (Test-Path -LiteralPath (Join-Path $binary 'AssetBridge.lock')) {
        throw 'The proxy smoke test left its lifetime lock behind.'
    }
    $log = Get-Content -LiteralPath (Join-Path $voyage 'Saved/AssetBridge/AssetBridge.log') -Raw
    if (-not $log.Contains("AssetBridge $version") -or -not $log.Contains('No supported addon primary assets')) {
        throw 'The proxy smoke test did not run the expected empty-install generation.'
    }
    [ordered]@{
        version = $version
        completed_utc = [DateTime]::UtcNow.ToString('o')
        rust_synthetic_tests = 'passed'
        windows_proxy_forwarding_and_concurrent_startup = 'passed'
        lifetime_lock_cleanup = 'passed'
        requires_game_files = $false
        fixture_directory = $testRoot
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $testRoot 'results.json') -Encoding UTF8
    Write-Host "All self-contained AssetBridge tests passed. Results: $testRoot"
} finally {
    $env:RUSTFLAGS, $env:CARGO_TARGET_DIR, $env:ASSETBRIDGE_VERSION = $oldFlags, $oldTarget, $oldVersion
    $env:TEMP, $env:TMP = $oldTemp, $oldTmp
}
} finally {
    Pop-Location
}
