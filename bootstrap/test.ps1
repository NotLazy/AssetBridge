# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
& (Join-Path (Split-Path -Parent $PSScriptRoot) 'test.ps1') -SkipBuild:$SkipBuild
