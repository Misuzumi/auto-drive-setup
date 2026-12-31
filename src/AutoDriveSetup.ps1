<#
.SYNOPSIS
    Automates Windows storage migration and default user folder redirection.
.DESCRIPTION
    Detects non-system drives (SSDs/HDDs), copies existing user data (Downloads, Documents,
    Pictures, Videos, Music) using Robocopy, and updates the Windows Registry so new
    files save directly to the selected target drive.
#>

# Ensure script runs as Administrator
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "Please run PowerShell as Administrator."
    Pause
    Exit
}

Clear-Host
Write-Host "=========================================" -ForegroundColor Cyan
Write-Host "        Auto Drive Setup & Migrator      " -ForegroundColor Cyan
Write-Host "=========================================" -ForegroundColor Cyan
Write-Host ""

# 1. Detect available secondary drives (exclude C: and non-fixed drives without letters)
$Drives = Get-Volume | Where-Object { 
    $_.DriveLetter -and 
    $_.DriveLetter -ne 'C' -and 
    $_.DriveType -eq 'Fixed' 
}

if (-not $Drives) {
    Write-Host "[!] No secondary internal SSDs/HDDs detected." -ForegroundColor Red
    Write-Host "Connect or format a secondary drive in Disk Management first." -ForegroundColor Yellow
    Pause
    Exit
}

Write-Host "Available Target Drives:" -ForegroundColor Green
$DriveList = @()
$Index = 1
foreach ($D in $Drives) {
    $FreeGB = [math]::Round($D.SizeRemaining / 1GB, 2)
    $TotalGB = [math]::Round($D.Size / 1GB, 2)
    $Label = if ($D.FileSystemLabel) { $D.FileSystemLabel } else { "Local Disk" }
    Write-Host "  [$Index] $($D.DriveLetter):\ ($Label) - $FreeGB GB free / $TotalGB GB total"
    $DriveList += $D.DriveLetter
    $Index++
}

Write-Host ""
$Selection = Read-Host "Select the target drive number (e.g., 1)"
if ($Selection -notmatch '^\d+$' -or [int]$Selection -lt 1 -or [int]$Selection -gt $DriveList.Count) {
    Write-Host "[!] Invalid selection. Exiting." -ForegroundColor Red
    Exit
}

$TargetLetter = $DriveList[[int]$Selection - 1]
$TargetRoot = "${TargetLetter}:"
Write-Host "`n[+] Selected Target Drive: $TargetRoot\" -ForegroundColor Cyan

# 2. Define standard Windows User Shell Folders and their Registry GUIDs
$Folders = @(
    @{ Name = "Downloads"; RegName = "{374DE290-123F-4565-9164-39C4925E467B}" },
    @{ Name = "Documents"; RegName = "Personal" },
    @{ Name = "Pictures";  RegName = "My Pictures" },
    @{ Name = "Videos";    RegName = "My Video" },
    @{ Name = "Music";     RegName = "My Music" }
)

$UserShellPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"

Write-Host "`nChoose Action:" -ForegroundColor Green
Write-Host "  [1] Copy existing files to $TargetRoot\ AND redirect default folders (Recommended)"
Write-Host "  [2] Only redirect default folders to $TargetRoot\ (Skip copying old files)"
$Mode = Read-Host "Enter choice (1 or 2)"

# 3. Migrate Data & Update Registry
foreach ($Folder in $Folders) {
    $FolderName = $Folder.Name
    $RegKey = $Folder.RegName
    $SourcePath = (Get-ItemProperty -Path $UserShellPath -Name $RegKey).$RegKey
    $DestPath = "$TargetRoot\$FolderName"

    # Create destination directory if missing
    if (-not (Test-Path $DestPath)) {
        New-Item -ItemType Directory -Path $DestPath -Force | Out-Null
    }

    # Copy existing data if Mode 1 is selected
    if ($Mode -eq "1" -and (Test-Path $SourcePath) -and ($SourcePath -ne $DestPath)) {
        Write-Host "`n[*] Copying $FolderName from $SourcePath to $DestPath..." -ForegroundColor Yellow
        # /E = copy subdirectories, /COPY:DAT = data/attributes/timestamps, /MT:8 = multithreaded, /R:1 /W:2 = fast retry
        robocopy "$SourcePath" "$DestPath" /E /COPY:DAT /MT:8 /R:1 /W:2 /NP /NFL /NDL | Out-Null
    }

    # Update Windows Registry to point default save location to the new drive
    Set-ItemProperty -Path $UserShellPath -Name $RegKey -Value $DestPath
    Write-Host "[+] Redirected $FolderName -> $DestPath" -ForegroundColor Green
}

# 4. Restart Windows Explorer to apply the new folder locations immediately
Write-Host "`n[*] Restarting Windows Explorer to apply changes..." -ForegroundColor Cyan
Stop-Process -Name explorer -Force
Start-Process explorer

Write-Host "`n[SUCCESS] Default folders are now mapped to $TargetRoot\!" -ForegroundColor Green
Pause
