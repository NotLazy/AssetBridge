# SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
param([string]$SdkRoot,[switch]$Offline)
& (Join-Path $PSScriptRoot '../build.ps1') -SdkRoot $SdkRoot -Offline:$Offline
