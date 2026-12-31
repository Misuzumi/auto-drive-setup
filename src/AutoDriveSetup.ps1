<#
.SYNOPSIS
    Automates Windows storage migration and default user folder redirection.
.DESCRIPTION
    Detects secondary drives (SSDs/HDDs), backs up current Registry paths, migrates
    existing user data (Downloads, Documents, Pictures, Videos, Music, Desktop) via
    Robocopy, and updates Windows User Shell Folders so future files save directly
    to the target drive. Supports both interactive menus and silent CLI flags.
.EXAMPLE
    .\AutoDriveSetup.ps1
    Launches the interactive setup menu.
.EXAMPLE
    .\AutoDriveSetup.ps1 -Mode 1 -Silent
    Automatically selects the largest secondary drive, copies existing folders, and redirects defaults.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $false)]
    [ValidatePattern('^[A-Za-z]$')]
    [string]$Drive,

    [Parameter(Mandatory = $false)]
    [ValidateSet(1, 2, 3)]
    [int]$Mode,

    [Parameter(Mandatory = $false)]
    [string[]]$IncludeFolders = @("Downloads", "Documents", "Pictures", "Videos", "Music"),

    [Parameter(Mandatory = $false)]
    [switch]$Silent
)

# 1. Enforce Administrator privileges and preserve CLI arguments
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "Administrator privileges are required. Requesting elevation..."
    $ArgList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if ($Drive)  { $ArgList += " -Drive $Drive" }
    if ($Mode)   { $ArgList += " -Mode $Mode" }
    if ($Silent) { $ArgList += " -Silent" }
    Start-Process powershell.exe -ArgumentList $ArgList -Verb RunAs
    Exit
}

if (-not $Silent) {
    Clear-Host
    Write-Host "=========================================================" -ForegroundColor Cyan
    Write-Host "              Auto Drive Setup & Migrator                " -ForegroundColor Cyan
    Write-Host "=========================================================" -ForegroundColor Cyan
    Write-Host ""
}

# 2. Detect available non-system drives (Fixed SSDs/HDDs, excluding C:)
$Drives = Get-Volume | Where-Object {
    $_.DriveLetter -and
    $_.DriveLetter -ne 'C' -and
    $_.DriveType -eq 'Fixed' -and
    $_.FileSystem -in @('NTFS', 'ReFS', 'exFAT')
} | Sort-Object DriveLetter

if (-not $Drives) {
    Write-Host "[!] No formatted secondary internal SSDs/HDDs detected." -ForegroundColor Red
    Write-Host "    Initialize and format your secondary drive in Disk Management first." -ForegroundColor Yellow
    if (-not $Silent) { Pause }
    Exit 1
}

# 3. Resolve Target Drive (-Drive flag -> Silent auto-pick largest -> Interactive menu)
$TargetLetter = $null

if ($Drive) {
    $Drive = $Drive.ToUpper()
    if ($Drives.DriveLetter -contains $Drive) {
        $TargetLetter = $Drive
    } else {
        Write-Host "[!] Specified drive '${Drive}:' was not found or is not a valid secondary drive." -ForegroundColor Red
        Exit 1
    }
} elseif ($Silent) {
    # Automatically select the secondary drive with the most available free space
    $BestDrive = $Drives | Sort-Object SizeRemaining -Descending | Select-Object -First 1
    $TargetLetter = $BestDrive.DriveLetter
    Write-Host "[*] Silent mode auto-selected largest secondary drive: ${TargetLetter}:" -ForegroundColor Cyan
} else {
    Write-Host "Detected Secondary Drives:" -ForegroundColor Green
    $DriveList = @()
    $Index = 1
    foreach ($D in $Drives) {
        $FreeGB  = [math]::Round($D.SizeRemaining / 1GB, 2)
        $TotalGB = [math]::Round($D.Size / 1GB, 2)
        $Label   = if ($D.FileSystemLabel) { $D.FileSystemLabel } else { "Local Disk" }
        Write-Host "  [$Index] $($D.DriveLetter):\ ($Label) - $FreeGB GB free / $TotalGB GB total"
        $DriveList += $D.DriveLetter
        $Index++
    }

    Write-Host ""
    $Selection = Read-Host "Select the target drive number (1-$($DriveList.Count))"
    if ($Selection -notmatch '^\d+$' -or [int]$Selection -lt 1 -or [int]$Selection -gt $DriveList.Count) {
        Write-Host "[!] Invalid selection. Exiting." -ForegroundColor Red
        Exit 1
    }
    $TargetLetter = $DriveList[[int]$Selection - 1]
}

$TargetRoot = "${TargetLetter}:"
Write-Host "`n[+] Target Drive Locked: $TargetRoot\" -ForegroundColor Cyan

# 4. Resolve Migration Mode (defaults to Mode 1 if -Silent is passed without -Mode)
if (-not $Mode) {
    if ($Silent) {
        $Mode = 1
    } else {
        Write-Host "`nSelect Operation Mode:" -ForegroundColor Green
        Write-Host "  [1] Copy & Redirect (Recommended) - Copies files to $TargetRoot\ and sets as default"
        Write-Host "  [2] Move & Redirect               - Copies files, deletes originals from C:, and sets as default"
        Write-Host "  [3] Redirect Only                 - Skips file transfer; routes all future saves to $TargetRoot\"
        $ModeInput = Read-Host "Enter choice (1, 2, or 3)"
        if ($ModeInput -notin @("1", "2", "3")) {
            Write-Host "[!] Invalid mode selected. Exiting." -ForegroundColor Red
            Exit 1
        }
        $Mode = [int]$ModeInput
    }
}

# 5. Backup current Windows User Shell Folders Registry keys
$RegPath   = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
$RegExport = "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
$Timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$BackupFile = "$env:USERPROFILE\Desktop\UserShellFolders_Backup_$Timestamp.reg"

Write-Host "`n[*] Backing up current folder Registry settings to Desktop..." -ForegroundColor Yellow
reg export "$RegExport" "$BackupFile" /y | Out-Null
if (Test-Path $BackupFile) {
    Write-Host "[+] Backup saved: $BackupFile" -ForegroundColor Green
}

# 6. Folder Mapping Table
$FolderMap = @{
    "Downloads" = "{374DE290-123F-4565-9164-39C4925E467B}"
    "Documents" = "Personal"
    "Pictures"  = "My Pictures"
    "Videos"    = "My Video"
    "Music"     = "My Music"
    "Desktop"   = "Desktop"
}

# 7. Execute Migration & Registry Redirection
$ErrorsOccurred = $false

foreach ($FolderName in $IncludeFolders) {
    if (-not $FolderMap.ContainsKey($FolderName)) {
        Write-Warning "Skipping unknown folder name: $FolderName"
        continue
    }

    $RegKey = $FolderMap[$FolderName]
    $RawSource = (Get-ItemProperty -Path $RegPath -Name $RegKey -ErrorAction SilentlyContinue).$RegKey
    $SourcePath = [Environment]::ExpandEnvironmentVariables($RawSource)
    $DestPath   = "$TargetRoot\$FolderName"

    if (-not (Test-Path $DestPath)) {
        New-Item -ItemType Directory -Path $DestPath -Force | Out-Null
    }

    if ($Mode -in @(1, 2) -and (Test-Path $SourcePath) -and ($SourcePath -ne $DestPath)) {
        Write-Host "`n[*] Transferring $FolderName ($SourcePath -> $DestPath)..." -ForegroundColor Yellow

        $RoboArgs = @("`"$SourcePath`"", "`"$DestPath`"", "/E", "/COPY:DAT", "/MT:16", "/R:2", "/W:3", "/XJ", "/NP", "/NFL", "/NDL")
        $Process = Start-Process -FilePath "robocopy.exe" -ArgumentList $RoboArgs -Wait -PassThru -NoNewWindow

        if ($Process.ExitCode -ge 8) {
            Write-Host "[!] Robocopy reported errors transferring $FolderName (Exit Code: $($Process.ExitCode)). Skipping deletion/redirection for safety." -ForegroundColor Red
            $ErrorsOccurred = $true
            continue
        }

        if ($Mode -eq 2) {
            Write-Host "[*] Cleaning up original files in $SourcePath..." -ForegroundColor Yellow
            Get-ChildItem -Path $SourcePath -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Set-ItemProperty -Path $RegPath -Name $RegKey -Value $DestPath
    Write-Host "[+] Default '$FolderName' path set to -> $DestPath" -ForegroundColor Green
}

# 8. Restart Windows Explorer to apply shell changes immediately
Write-Host "`n[*] Restarting Windows Explorer to apply new paths..." -ForegroundColor Cyan
Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
Start-Process explorer.exe

Write-Host ""
if ($ErrorsOccurred) {
    Write-Host "[!] Completed with some warnings. Check output above." -ForegroundColor Yellow
} else {
    Write-Host "[SUCCESS] Storage setup complete! Default folders now route to $TargetRoot\." -ForegroundColor Green
}

if (-not $Silent) {
    Pause
}
