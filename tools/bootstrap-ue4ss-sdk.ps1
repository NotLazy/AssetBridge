param(
    [string]$RepositoryRoot = (Split-Path -Parent $PSScriptRoot),
    [string]$SdkRoot,
    [switch]$Offline
)
$ErrorActionPreference = 'Stop'
$RepositoryRoot = [IO.Path]::GetFullPath($RepositoryRoot)
if (-not $SdkRoot) { $SdkRoot = Join-Path $RepositoryRoot 'out/sdk' }
$SdkRoot = [IO.Path]::GetFullPath($SdkRoot)
$taskLock = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ue4ss-sdk.lock.json') -Raw | ConvertFrom-Json
function Invoke-LockedGit([string[]]$GitArguments) {
    & git @GitArguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw ('git failed: ' + ($GitArguments -join ' ')) }
}
function Get-LockedRepository([string]$Path, [string]$Url, [string]$Commit) {
    $taskNewRepository = $false
    if (-not (Test-Path -LiteralPath (Join-Path $Path '.git'))) {
        if ($Offline) { throw "Pinned SDK source is missing in offline mode: $Path" }
        if ((Test-Path -LiteralPath $Path) -and (Get-ChildItem -LiteralPath $Path -Force | Select-Object -First 1)) {
            throw "SDK destination is nonempty and is not a Git checkout: $Path"
        }
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
        Invoke-LockedGit -GitArguments @('init', '--quiet', $Path)
        Invoke-LockedGit -GitArguments @('-C', $Path, 'remote', 'add', 'origin', $Url)
        $taskNewRepository = $true
    }
    $taskHead = ''
    if (-not $taskNewRepository) {
        $taskHead = (& git -C $Path rev-parse HEAD | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { throw "SDK cache does not contain a valid Git HEAD: $Path" }
    }
    if ($taskHead -ne $Commit) {
        if ($Offline) { throw "SDK commit differs from its lock in offline mode: $Path" }
        $taskChanges = (& git -C $Path status --porcelain --untracked-files=no | Out-String).Trim()
        if ($taskChanges) { throw "Refusing to overwrite modified SDK source: $Path" }
        Invoke-LockedGit -GitArguments @('-C', $Path, 'fetch', '--depth', '1', $Url, $Commit)
        Invoke-LockedGit -GitArguments @('-C', $Path, 'checkout', '--detach', $Commit)
    }
    $taskHead = (& git -C $Path rev-parse HEAD | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $taskHead -ne $Commit) { throw "SDK commit verification failed: $Path" }
    $taskChanges = (& git -C $Path status --porcelain --untracked-files=no | Out-String).Trim()
    if ($taskChanges) { throw "Pinned SDK source contains tracked modifications: $Path" }
}
function Assert-Sha256([string]$Path, [string]$Expected) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected) {
        throw "SDK SHA-256 verification failed: $Path"
    }
}
Get-Command git -ErrorAction Stop | Out-Null
New-Item -ItemType Directory -Force -Path $SdkRoot | Out-Null
$taskSource = Join-Path $SdkRoot 'source'
$taskFmt = Join-Path $SdkRoot 'fmt'
# Only public tracked headers are needed. Do not initialize the private
# Unreal/UEPseudo submodule, patternsleuth, or any recursive submodules.
Get-LockedRepository $taskSource $taskLock.source_repository $taskLock.source_commit
Get-LockedRepository $taskFmt $taskLock.fmt_repository $taskLock.fmt_commit
$taskDll = Join-Path $SdkRoot 'ue4ss/UE4SS.dll'
if (-not (Test-Path -LiteralPath $taskDll)) {
    $taskLegacyDll = Join-Path $SdkRoot 'extracted/ue4ss/UE4SS.dll'
    if (Test-Path -LiteralPath $taskLegacyDll) { $taskDll = $taskLegacyDll }
}
if (-not (Test-Path -LiteralPath $taskDll)) {
    $taskArchive = Join-Path $SdkRoot 'zDEV-UE4SS_v3.0.1-1142-g8f7b2ca3.zip'
    if (-not (Test-Path -LiteralPath $taskArchive)) {
        if ($Offline) { throw "Pinned public UE4SS archive is missing in offline mode: $taskArchive" }
        $taskDownload = $taskArchive + '.download-' + [Guid]::NewGuid().ToString('N')
        Write-Host 'Downloading pinned public UE4SS build dependency (not a game binary).'
        Invoke-WebRequest -Uri $taskLock.archive_url -OutFile $taskDownload -Headers @{'User-Agent'='AssetBridge-source-build'}
        Assert-Sha256 $taskDownload $taskLock.archive_sha256
        Move-Item -LiteralPath $taskDownload -Destination $taskArchive
    }
    Assert-Sha256 $taskArchive $taskLock.archive_sha256
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $taskZip = [IO.Compression.ZipFile]::OpenRead($taskArchive)
    try {
        $taskEntry = $taskZip.GetEntry($taskLock.dll_entry)
        if (-not $taskEntry) { throw 'Pinned UE4SS archive does not contain the expected DLL entry' }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $taskDll) | Out-Null
        # Extract only the one pinned public build dependency, never the archive's
        # executable tools, mods, configuration, or arbitrary destination paths.
        [IO.Compression.ZipFileExtensions]::ExtractToFile($taskEntry, $taskDll, $false)
    } finally { $taskZip.Dispose() }
}
Assert-Sha256 $taskDll $taskLock.dll_sha256
Write-Host 'Pinned public UE4SS SDK, fmt headers and DLL verified.'
[PSCustomObject]@{Root=$SdkRoot; SourceRoot=$taskSource; FmtRoot=$taskFmt; DllPath=$taskDll}
