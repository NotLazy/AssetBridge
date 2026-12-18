# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
# Shared build helpers for both public AssetBridge branches.
Set-StrictMode -Version 2.0

function Invoke-AssetBridgeNative {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @()
    )
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath failed with exit code $LASTEXITCODE."
    }
}

function Get-AssetBridgeVersion {
    param([Parameter(Mandatory = $true)][string]$ManifestPath)
    $manifest = Get-Content -LiteralPath $ManifestPath -Raw
    $match = [regex]::Match($manifest, '(?m)^version\s*=\s*"([^"]+)"\s*$')
    if (-not $match.Success -or $match.Groups[1].Value -notmatch '^\d+\.\d+\.\d+(-beta)?$') {
        throw "Expected an explicit major.minor.patch version in $ManifestPath."
    }
    return $match.Groups[1].Value
}

function Get-AssetBridgeOutDirectory {
    param([Parameter(Mandatory = $true)][string]$RepositoryRoot)
    $root = [IO.Path]::GetFullPath($RepositoryRoot)
    $out = [IO.Path]::GetFullPath((Join-Path $root 'out'))
    if ([IO.Path]::GetDirectoryName($out) -ne $root.TrimEnd('\', '/')) {
        throw 'Build output must remain inside this repository.'
    }
    New-Item -ItemType Directory -Path $out -Force | Out-Null
    return $out
}

function Initialize-AssetBridgeBuildTools {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'The AssetBridge Windows DLL requires Windows and the x64 MSVC toolchain.'
    }
    if (-not [Environment]::Is64BitProcess) {
        throw 'Run this script from a 64-bit PowerShell session.'
    }

    # Respect an existing x64 Developer PowerShell/Command Prompt session.
    $ready = $env:VSCMD_ARG_TGT_ARCH -eq 'x64'
    foreach ($tool in @('cl.exe', 'ml64.exe', 'rc.exe', 'link.exe', 'lib.exe', 'dumpbin.exe')) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { $ready = $false }
    }
    if (-not $ready) {
        $vswhereCommand = Get-Command 'vswhere.exe' -ErrorAction SilentlyContinue
        $vswhere = if ($vswhereCommand) { $vswhereCommand.Source } else { $null }
        if (-not $vswhere) {
            $installer = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFilesX86)
            $candidate = Join-Path $installer 'Microsoft Visual Studio/Installer/vswhere.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { $vswhere = $candidate }
        }
        if (-not $vswhere) {
            throw 'Install Visual Studio Build Tools with Desktop development with C++ and a Windows SDK, or open its x64 Developer PowerShell.'
        }
        $installations = @(& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath)
        if ($LASTEXITCODE -ne 0 -or $installations.Count -ne 1) {
            throw 'vswhere could not find Visual Studio with the x64 C++ build tools.'
        }
        $installation = $installations[0].Trim()
        $devShell = Join-Path $installation 'Common7/Tools/Launch-VsDevShell.ps1'
        if (Test-Path -LiteralPath $devShell -PathType Leaf) {
            & $devShell -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
        } else {
            $devCmd = Join-Path $installation 'Common7/Tools/VsDevCmd.bat'
            if (-not (Test-Path -LiteralPath $devCmd -PathType Leaf)) {
                throw "No Developer Shell entry point was found in $installation."
            }
            # Import only the environment produced by the official developer
            # shell. No filesystem operations are delegated to cmd.exe.
            $command = '""{0}" -no_logo -arch=x64 -host_arch=x64 >nul && set"' -f $devCmd
            $environmentLines = @(& $env:ComSpec /d /s /c $command)
            if ($LASTEXITCODE -ne 0) { throw 'VsDevCmd failed to initialize the compiler environment.' }
            foreach ($line in $environmentLines) {
                if ($line -match '^([^=]+)=(.*)$') {
                    [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
                }
            }
        }
    }
    foreach ($tool in @('cl.exe', 'ml64.exe', 'rc.exe', 'link.exe', 'lib.exe', 'dumpbin.exe', 'cargo.exe', 'rustc.exe')) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
            throw "Required build tool $tool was not found. Install the x64 MSVC C++ tools, Windows SDK, and Rust MSVC toolchain."
        }
    }
    if ($env:VSCMD_ARG_TGT_ARCH -ne 'x64') {
        throw 'The active Visual Studio target architecture must be x64.'
    }
    $rustVersion = @(& rustc.exe -vV)
    if ($LASTEXITCODE -ne 0 -or -not ($rustVersion -match '^host: x86_64-pc-windows-msvc$')) {
        throw 'Select the Rust x86_64-pc-windows-msvc toolchain before building AssetBridge.'
    }
}
