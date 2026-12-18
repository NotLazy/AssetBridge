# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([string]$SdkRoot,[switch]$Offline,[switch]$SkipBuild,[string]$GameExecutable)
& (Join-Path $PSScriptRoot '../test.ps1') -SdkRoot $SdkRoot -Offline:$Offline -SkipBuild:$SkipBuild -GameExecutable $GameExecutable
