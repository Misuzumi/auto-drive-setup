#Requires -Version 5.1
<#
.SYNOPSIS  Zip chosen folders or files, then copy the zip with robocopy. Never deletes your files.
.EXAMPLE   .\zip-copy.ps1 -Source 'B:\Projects','M:\Photos' -Destination 'S:\Backups'
#>
param([string[]]$Source, [string]$Destination, [switch]$DryRun)

. "$PSScriptRoot\common.ps1"
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$logging = $false

try {
    $robolog = Start-AutoDriveLog 'zip'; $logging = $true
    if (-not $Source) { $Source = "$(Read-Host 'What to copy? Folder or file paths, separated by ;')" -split ';' }
    $Source = @($Source | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ })
    if ($Source.Count -eq 0) { return }
    if (-not $Destination) { $Destination = "$(Read-Host 'Copy to where? e.g. S:\Backups')".Trim().Trim('"') }
    if (-not $Destination) { return }
    if ($Destination -match '^[A-Za-z]:$') { $Destination += '\' }
    if (-not [IO.Path]::IsPathRooted($Destination)) { throw 'Give a full destination path, such as S:\Backups.' }

    Write-Host 'Listing files...'
    $files = New-Object System.Collections.Generic.List[object]
    $failed = New-Object System.Collections.Generic.List[string]
    $used = @{}; $total = [long]0; $roots = @()
    foreach ($path in $Source) {
        $item = Get-Item -LiteralPath $path -Force
        $full = $item.FullName
        if ($item.PSIsContainer -and (Test-PathInside $Destination $full)) { throw "The destination is inside $full." }
        $roots += $full
        $name = $item.Name
        if ($full -eq [IO.Path]::GetPathRoot($full)) { $name = $full.Substring(0, 1) }
        $base = $name; $n = 2
        while ($used[$name]) { $name = "$base-$n"; $n++ }
        $used[$name] = $true

        $stack = New-Object System.Collections.Stack
        $stack.Push(@($item, $name))
        while ($stack.Count -gt 0) {
            $current, $entry = $stack.Pop()
            if (-not $current.PSIsContainer) {
                $files.Add(@($current.FullName, $entry)); $total += $current.Length
                continue
            }
            $scanErrors = @()
            $children = @(Get-ChildItem -LiteralPath $current.FullName -Force -ErrorAction SilentlyContinue -ErrorVariable scanErrors)
            if (@($scanErrors).Count) { $failed.Add("Could not read folder: $($current.FullName)") }
            foreach ($child in $children) {
                if ("$($child.LinkType)" -in 'Junction', 'SymbolicLink') { continue }
                if ($child.Name -in '$RECYCLE.BIN', 'System Volume Information') { continue }
                $stack.Push(@($child, "$entry/$($child.Name)"))
            }
        }
    }

    $outDir = Join-Path $Destination 'AutoDriveZips'
    $zipName = '{0}-{1}.zip' -f [Environment]::MachineName, (Get-Date -Format 'yyyyMMdd-HHmmss')
    Write-Host ('{0} files, {1:N2} GB -> {2}' -f $files.Count, ($total / 1GB), (Join-Path $outDir $zipName))
    if ($files.Count -eq 0) { Write-Warning 'Nothing to copy.'; return }
    if ($DryRun) { Write-Host 'PREVIEW ONLY: nothing was written to the destination.'; return }
    if ((Read-Host 'Zip and copy? (y/n)') -ne 'y') { return }

    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $destDrive = $null
    if ($outDir -match '^[A-Za-z]:') {
        $destDrive = New-Object IO.DriveInfo $outDir.Substring(0, 1)
        if ($total * 1.05 -gt $destDrive.AvailableFreeSpace) { throw 'The destination may not have enough free space.' }
        if ($destDrive.DriveFormat -eq 'FAT32' -and $total -gt 4GB) { throw 'FAT32 cannot hold a zip over 4 GB.' }
    }

    # Build the zip on the Windows drive if it fits there, otherwise straight on the destination.
    $temp = [IO.Path]::GetTempPath()
    $stage = Join-Path $temp 'autodrive-staging'
    $tempFree = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($temp))).AvailableFreeSpace
    $staged = $total * 1.05 -lt $tempFree -and -not @($roots | Where-Object { Test-PathInside $stage $_ }).Count
    $zipDir = if ($staged) { $stage } else { $outDir }
    New-Item -ItemType Directory -Path $zipDir -Force | Out-Null
    $zipPath = Join-Path $zipDir $zipName

    # These are compressed already, so squeezing them again only wastes time.
    $packed = '.zip', '.7z', '.rar', '.jpg', '.jpeg', '.png', '.mp3', '.mp4', '.mkv', '.mov', '.avi'
    Write-Host 'Zipping...'
    $done = 0; $complete = $false
    $zip = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in $files) {
            $level = [IO.Compression.CompressionLevel]::Fastest
            if ($packed -contains [IO.Path]::GetExtension($f[0])) { $level = [IO.Compression.CompressionLevel]::NoCompression }
            try {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f[0], $f[1], $level)
            } catch {
                # A full disk must stop the run. A locked or protected file is only skipped.
                if ($destDrive -and -not $staged -and $destDrive.AvailableFreeSpace -lt 100MB) { throw }
                $failed.Add("$($f[0]) : $($_.Exception.Message)")
            }
            $done++
            if ($done % 500 -eq 0) { Write-Host "  $done of $($files.Count)" }
        }
        $complete = $true
    } finally {
        $zip.Dispose()
        # Do not leave a half-made zip behind.
        if (-not $complete) { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue }
    }

    $final = Join-Path $outDir $zipName
    if ($staged) {
        & robocopy.exe $zipDir $outDir $zipName /J /R:2 /W:5 "/UNILOG+:$robolog" /TEE
        if ($LASTEXITCODE -ge 8) { throw "Copy failed (robocopy $LASTEXITCODE). The zip is still at $zipPath" }
        Write-Host 'Checking the copy...'
        if ((Get-FileHash -LiteralPath $zipPath).Hash -ne (Get-FileHash -LiteralPath $final).Hash) {
            throw "The copy does not match. The good zip is still at $zipPath"
        }
        Remove-Item -LiteralPath $zipPath -Force
    }

    if ($failed.Count) {
        $failed | Set-Content -LiteralPath "$final.skipped.txt" -Encoding UTF8
        Write-Warning "INCOMPLETE: $($failed.Count) item(s) skipped. See $final.skipped.txt"
    } else {
        Write-Host "Done: $final" -ForegroundColor Green
    }
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    if ($logging) { Stop-Transcript | Out-Null }
}
