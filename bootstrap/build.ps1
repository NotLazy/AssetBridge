# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([switch]$DebugBuild)
$ErrorActionPreference = 'Stop'
& (Join-Path (Split-Path -Parent $PSScriptRoot) 'build.ps1') -DebugBuild:$DebugBuild
