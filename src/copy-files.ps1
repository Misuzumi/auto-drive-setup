#Requires -Version 5.1
<#
.SYNOPSIS  Copy user folders from this PC to an external drive. Never deletes.
.EXAMPLE   .\copy-files.ps1 -DryRun
#>
param([switch]$DryRun, [switch]$IncludeGit)

. "$PSScriptRoot\common.ps1"
$ErrorActionPreference = 'Stop'
$logging = $false

try {
    $robolog = Start-AutoDriveLog 'copy'; $logging = $true
    $drive = Select-TargetDrive
    if (-not $drive) { return }

    $backupRoot = Join-Path $drive.Name "AutoDriveBackup\$($env:COMPUTERNAME)_$($env:USERNAME)"
    $exclude = @('node_modules')
    if (-not $IncludeGit) { $exclude += '.git' }

    $plan = @(); $needed = [long]0; $cloud = 0; $repos = 0
    foreach ($name in 'Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos') {
        $source = Get-KnownFolder $name
        $dest = Join-Path $backupRoot $name
        if (-not $source -or -not (Test-Path -LiteralPath $source)) { Write-Warning "$name not found, skipped."; continue }
        if ($source.TrimEnd('\') -eq [IO.Path]::GetPathRoot($source).TrimEnd('\')) {
            Write-Warning "$name points at a whole drive ($source), skipped."; continue
        }
        if ((Test-PathInside $dest $source) -or (Test-PathInside $source $drive.Name)) {
            Write-Warning "$name is already on the target drive, skipped."; continue
        }
        Write-Host "Scanning $name ($source)..."
        $s = Get-FolderStats $source $exclude
        $have = [long]0
        if (Test-Path -LiteralPath $dest) { $have = (Get-FolderStats $dest).Bytes }
        $needed += [Math]::Max([long]0, $s.Bytes - $have)
        $cloud += $s.CloudOnly; $repos += $s.GitRepos
        if ($s.Unreadable) { Write-Warning "$name has $($s.Unreadable) unreadable item(s); the size may be low." }
        $plan += New-Object psobject -Property @{ Name = $name; Source = $source; Dest = $dest; Bytes = $s.Bytes }
    }
    if ($plan.Count -eq 0) { Write-Warning 'Nothing to copy.'; return }

    $plan | Format-Table Name, Source, @{ n = 'GB'; e = { '{0:N2}' -f ($_.Bytes / 1GB) } } -AutoSize | Out-Host
    Write-Host ('About {0:N2} GB to add to {1}' -f ($needed / 1GB), $backupRoot)
    if ($needed * 1.05 -gt $drive.AvailableFreeSpace) { throw 'Not enough free space on that drive.' }
    if ($cloud) { Write-Warning "$cloud cloud-only file(s) will be downloaded from OneDrive during the copy. Stay online." }
    if ($repos -and -not $IncludeGit) {
        Write-Warning "$repos Git repo(s) found. History and unpushed commits are NOT copied. Use -IncludeGit to keep them."
    }
    Write-Host 'Close Outlook, browsers and editors so their files are not locked.'
    if ($DryRun) { Write-Host 'DRY RUN: listing only. Nothing is written to the drive.' }
    elseif ((Read-Host 'Start copying? (y/n)') -ne 'y') { return }
    else { $driveId = Initialize-DriveMarker $drive.Name }

    $results = @()
    foreach ($item in $plan) {
        Write-Host "`n=== $($item.Name) ===" -ForegroundColor Cyan
        $code = Invoke-Robocopy $item.Source $item.Dest $robolog -ExcludeDir $exclude -ListOnly:$DryRun
        $status = 'DryRun'
        if (-not $DryRun) {
            $status = 'FAILED'
            if ($code -lt 8) {
                # Second list-only pass: anything still pending means the copy is incomplete.
                $check = Invoke-Robocopy $item.Source $item.Dest $robolog -ExcludeDir $exclude -ListOnly
                if ($check -lt 8 -and ($check -band 1) -eq 0) { $status = 'OK' } else { $status = 'PENDING' }
                if (($code -band 4) -ne 0) { $status = 'MISMATCH' }
            }
        }
        $results += New-Object psobject -Property @{ Folder = $item.Name; Status = $status; ExitCode = $code }
    }

    Write-Host ''
    $results | Format-Table Folder, Status, ExitCode -AutoSize | Out-Host
    if ($DryRun) { return }

    # Manifest and installed-app list: a checklist for setting up the new PC.
    $keys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    Get-ItemProperty $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] } |
        Select-Object DisplayName -Unique | Sort-Object DisplayName |
        Export-Csv (Join-Path $backupRoot 'installed-apps.csv') -NoTypeInformation -Encoding UTF8
    @{ Computer = $env:COMPUTERNAME; User = $env:USERNAME; Date = (Get-Date -Format s)
       DriveId = $driveId; Excluded = $exclude; Results = $results } |
        ConvertTo-Json -Depth 4 | Set-Content (Join-Path $backupRoot 'manifest.json') -Encoding UTF8

    if (@($results | Where-Object { $_.Status -ne 'OK' }).Count) {
        Write-Warning "Some folders are incomplete. Do NOT wipe this PC. See $robolog"
    } else {
        Write-Host 'Copy complete (checked by size and time, not by hash).' -ForegroundColor Green
        Write-Host 'Open a few files from the drive before you wipe anything. AppData is not included.'
    }
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    if ($logging) { Stop-Transcript | Out-Null }
}
