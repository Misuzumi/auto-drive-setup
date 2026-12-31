#Requires -Version 5.1
<#
.SYNOPSIS  Point Windows user folders at an external SSD. Per user, no admin needed.
.EXAMPLE   .\set-ssd-main.ps1 -DryRun
.EXAMPLE   .\set-ssd-main.ps1 -Status     # show folders
.EXAMPLE   .\set-ssd-main.ps1 -Repair     # drive letter changed
.EXAMPLE   .\set-ssd-main.ps1 -Restore    # put folders back
#>
param([switch]$DryRun, [switch]$Restore, [switch]$Status, [switch]$Repair)

. "$PSScriptRoot\common.ps1"
$ErrorActionPreference = 'Stop'
$logging = $false

function Find-DriveById([string]$Id) {
    Get-TargetDrive | Where-Object { $m = Get-DriveMarker $_.Name; $m -and $m.Id -eq $Id } | Select-Object -First 1
}

function Show-Status {
    $managed = @(Get-State)
    if ($managed.Count -eq 0) { Write-Host 'No folders are managed by AutoDrive.'; return }
    foreach ($f in $managed) {
        $now = Get-KnownFolder $f.Name
        $note = 'OK'
        if ($now.TrimEnd('\') -ne $f.Target.TrimEnd('\')) { $note = 'CHANGED outside AutoDrive' }
        elseif (-not (Test-Path -LiteralPath $now)) {
            $note = 'MISSING (drive unplugged?)'
            $d = Find-DriveById $f.DriveId
            if ($d) { $note = "Drive is now $($d.Name). Run -Repair." }
        }
        Write-Host ('{0,-10} {1}  [{2}]' -f $f.Name, $now, $note)
    }
}

function Repair-DriveLetter {
    $managed = @(Get-State); $changed = $false
    foreach ($f in $managed) {
        $d = Find-DriveById $f.DriveId
        if (-not $d) { Write-Warning "$($f.Name): its drive is not connected."; continue }
        $new = $d.Name + $f.Target.Substring(3)
        if ($new -eq $f.Target) { continue }
        if ((Get-KnownFolder $f.Name) -ne $f.Target) { Write-Warning "$($f.Name) was changed by hand, skipped."; continue }
        if (-not (Test-Path -LiteralPath $new)) { Write-Warning "$new does not exist, skipped."; continue }
        Write-Host "$($f.Name): $($f.Target) -> $new"
        if ($DryRun) { continue }
        Set-KnownFolder $f.Name $new
        $f.Target = $new; Save-State $managed; $changed = $true
    }
    if ($changed) { Send-ShellRefresh; Write-Host 'Sign out and back in.' }
}

function Restore-Folders([string]$RoboLog) {
    $managed = @(Get-State)
    if ($managed.Count -eq 0) { Write-Host 'Nothing to restore.'; return }
    $managed | ForEach-Object { Write-Host "$($_.Name): $(Get-KnownFolder $_.Name) -> $($_.Original)" }
    if ($DryRun) { return }
    if ((Read-Host 'Restore these folders? (y/n)') -ne 'y') { return }
    $copyBack = (Read-Host 'Also copy files back from the SSD? Newer SSD files replace older copies. (y/n)') -eq 'y'
    $left = @($managed)
    foreach ($f in $managed) {
        try {
            New-Item -ItemType Directory -Path $f.Original -Force | Out-Null
            if ($copyBack) {
                if (-not (Test-Path -LiteralPath $f.Target)) { throw 'SSD not available for copy-back. Folder left as is.' }
                $code = Invoke-Robocopy $f.Target $f.Original $RoboLog
                if ($code -ge 8) { throw "Copy-back failed (robocopy $code). Folder left as is." }
            }
            Set-KnownFolder $f.Name $f.Original
            $left = @($left | Where-Object { $_.Name -ne $f.Name })
            Save-State $left
            Write-Host "$($f.Name) restored." -ForegroundColor Green
        } catch { Write-Warning "$($f.Name): $($_.Exception.Message)" }
    }
    Send-ShellRefresh
    Write-Host 'Sign out and back in. Files on the SSD were not deleted.'
}

# Keep a local copy so restore still works after %TEMP% is cleaned.
function Install-LocalCopy {
    $dir = Join-Path $script:AppDir 'app'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    if ($PSScriptRoot -ne $dir) {
        Copy-Item -LiteralPath "$PSScriptRoot\common.ps1", "$PSScriptRoot\set-ssd-main.ps1" -Destination $dir -Force
    }
    Join-Path $dir 'set-ssd-main.ps1'
}

try {
    $robolog = Start-AutoDriveLog 'set-ssd'; $logging = $true
    if ($Status)  { Show-Status; return }
    if ($Repair)  { Repair-DriveLetter; return }
    if ($Restore) { Restore-Folders $robolog; return }

    $drive = Select-TargetDrive
    if (-not $drive) { return }
    Write-Warning 'If this SSD is unplugged, the folders you move will be unavailable until it returns.'
    if ((Read-Host 'Type YES to continue') -cne 'YES') { return }

    $options = 'Downloads', 'Documents', 'Videos', 'Pictures', 'Music', 'Chrome downloads (manual step)'
    for ($i = 0; $i -lt $options.Count; $i++) { Write-Host "  $($i + 1). $($options[$i])" }
    do {
        $text = "$(Read-Host 'Numbers separated by commas, e.g. 1,2,4 (Enter to quit)')".Trim()
        if (-not $text) { return }
        $picked = ConvertTo-Selection $text $options.Count
        if ($null -eq $picked) { Write-Warning 'Invalid choice.' }
    } while ($null -eq $picked)

    $wantChrome = $picked -contains 6
    $names = @($picked | Where-Object { $_ -ne 6 } | ForEach-Object { $options[$_ - 1] })
    $base = Join-Path $drive.Name "AutoDrive\$($env:COMPUTERNAME)_$($env:USERNAME)"

    $plan = @()
    foreach ($name in $names) {
        $current = Get-KnownFolder $name
        $target = Join-Path $base $name
        if ($current.TrimEnd('\') -eq $target.TrimEnd('\')) { Write-Host "$name is already there."; continue }
        if (Test-OneDrivePath $current) {
            Write-Warning "$name is managed by OneDrive. Turn off its backup in OneDrive settings first. Skipped."; continue
        }
        if ((Test-PathInside $target $current) -or (Test-PathInside $current $target)) {
            Write-Warning "$name source and target overlap. Skipped."; continue
        }
        $plan += New-Object psobject -Property @{ Name = $name; Current = $current; Target = $target }
    }
    $plan | ForEach-Object { Write-Host "$($_.Name): $($_.Current) -> $($_.Target)" }
    if ($plan.Count -eq 0 -and -not $wantChrome) { return }
    if ($DryRun) { Write-Host 'DRY RUN: no folders, files or settings were changed.'; return }
    if ((Read-Host 'Apply? (y/n)') -ne 'y') { return }

    $driveId = Initialize-DriveMarker $drive.Name
    $restoreScript = Install-LocalCopy
    $copyFiles = $plan.Count -gt 0 -and (Read-Host 'Copy existing files to the SSD too? Originals are kept. (y/n)') -eq 'y'

    $changed = $false
    foreach ($p in $plan) {
        try {
            New-Item -ItemType Directory -Path $p.Target -Force | Out-Null
            if ($copyFiles -and (Test-Path -LiteralPath $p.Current)) {
                $need = (Get-FolderStats $p.Current).Bytes
                $free = (New-Object IO.DriveInfo $drive.Name).AvailableFreeSpace
                if ($need * 1.05 -gt $free) { throw 'Not enough free space.' }
                # Existing files on the SSD are never overwritten.
                $code = Invoke-Robocopy $p.Current $p.Target $robolog -NeverOverwrite
                if ($code -ge 8) { throw "Copy failed (robocopy $code). Folder not moved." }
                if (($code -band 4) -ne 0) { throw 'File/folder name conflicts. Check the log. Folder not moved.' }
            }
            $managed = @(Get-State)
            $old = $managed | Where-Object { $_.Name -eq $p.Name } | Select-Object -First 1
            $original = if ($old) { $old.Original } else { $p.Current }
            $entry = New-Object psobject -Property @{ Name = $p.Name; Original = $original; Target = $p.Target; DriveId = $driveId }
            Save-State (@($managed | Where-Object { $_.Name -ne $p.Name }) + $entry)
            Set-KnownFolder $p.Name $p.Target
            $changed = $true
            Write-Host "$($p.Name) moved." -ForegroundColor Green
        } catch { Write-Warning "$($p.Name): $($_.Exception.Message)" }
    }
    if ($changed) { Send-ShellRefresh }

    if ($wantChrome) {
        $downloads = Get-KnownFolder 'Downloads'
        if (-not (Test-PathInside $downloads $drive.Name)) {
            $downloads = Join-Path $base 'Downloads'
            New-Item -ItemType Directory -Path $downloads -Force | Out-Null
        }
        Set-Clipboard -Value $downloads
        Write-Host "`nChrome: open chrome://settings/downloads, choose Change, and paste (path copied):"
        Write-Host "  $downloads"
    }

    Write-Host "`nSign out and back in. In Disk Management, give the SSD a fixed letter late in the alphabet."
    Write-Host "Undo: powershell -ExecutionPolicy RemoteSigned -File `"$restoreScript`" -Restore"
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    if ($logging) { Stop-Transcript | Out-Null }
}
