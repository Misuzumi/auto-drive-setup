#Requires -Version 5.1
# Builds dist\autodrive.zip and payloads pinned to its SHA-256.
# Usage: .\tools\build-release.ps1 -Version v1.0.0
param(
    [Parameter(Mandatory)][ValidatePattern('^v\d+\.\d+\.\d+$')][string]$Version,
    [string]$Repo = 'Misuzumi/auto-drive-setup'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$zip = Join-Path $dist 'autodrive.zip'
Compress-Archive -Path (Join-Path $root 'src\*.ps1') -DestinationPath $zip -Force
$hash = (Get-FileHash $zip).Hash
$url = "https://github.com/$Repo/releases/download/$Version/autodrive.zip"
$template = Get-Content (Join-Path $root 'omg-payloads\template.txt') -Raw
foreach ($script in 'copy-files.ps1', 'set-ssd-main.ps1') {
    $text = $template.Replace('{{SCRIPT}}', $script).Replace('{{VERSION}}', $Version).Replace('{{URL}}', $url).Replace('{{HASH}}', $hash)
    Set-Content (Join-Path $dist ($script -replace '\.ps1$', '.payload.txt')) $text -Encoding Ascii
}
Write-Host "Upload $zip to release $Version. SHA-256: $hash"
