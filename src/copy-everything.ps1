#Requires -Version 5.1
# Copy whole drives, minus Windows, installed programs and AppData. Never deletes.
param([switch]$DryRun)

. "$PSScriptRoot\common.ps1"
$ErrorActionPreference = 'Stop'
$logging = $false

try {
    $robolog = Start-AutoDriveLog 'everything'; $logging = $true
    $target = Select-TargetDrive -Auto
    if (-not $target) { return }
    $destRoot = Join-Path $target.Name "AutoDriveEverything\$($env:COMPUTERNAME)_$($env:USERNAME)"

    $names = @('$RECYCLE.BIN', 'System Volume Information', 'AppData', 'node_modules',
        'AutoDriveEverything', 'WindowsApps')
    $files = @('pagefile.sys', 'hiberfil.sys', 'swapfile.sys', 'DumpStack.log.tmp')
    $sys = "$env:SystemDrive\"
    $paths = @($env:windir, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData,
        "${sys}Recovery", "${sys}PerfLogs", "${sys}`$WinREAgent", "${sys}`$Windows.~BT", "${sys}Windows.old")
    # Other people's profiles are left alone.
    $paths += @(Get-ChildItem "${sys}Users" -Directory -Force | Where-Object {
        $_.FullName -ne $env:USERPROFILE -and $_.Name -ne 'Public' } | ForEach-Object { $_.FullName })

    $sources = @([IO.DriveInfo]::GetDrives() | Where-Object {
        $_.IsReady -and "$($_.DriveType)" -in 'Fixed', 'Removable' -and $_.Name -ne $target.Name })
    Write-Host "`nMeasuring your drives. This can take several minutes..."
    $list = @()
    foreach ($d in $sources) {
        Write-Host "  $($d.Name)"
        $s = Get-FolderStats $d.Name $names $paths $files
        $list += New-Object psobject -Property @{ Root = $d.Name; Bytes = $s.Bytes; Cloud = $s.CloudOnly }
    }
    for ($i = 0; $i -lt $list.Count; $i++) {
        Write-Host ('  {0}. {1}  {2:N1} GB' -f ($i + 1), $list[$i].Root, ($list[$i].Bytes / 1GB))
    }
    $free = (New-Object IO.DriveInfo $target.Name).AvailableFreeSpace
    Write-Host ('Free on {0}: {1:N1} GB' -f $target.Name, ($free / 1GB))
    if ($DryRun) { Write-Host 'PREVIEW ONLY: nothing was copied.'; return }

    while ($true) {
        $text = "$(Read-Host 'Which drives to copy? e.g. 1,2 (Enter to quit)')".Trim()
        if (-not $text) { return }
        $picked = ConvertTo-Selection $text $list.Count
        if ($null -eq $picked) { Write-Warning 'Invalid choice.'; continue }
        $chosen = @($picked | ForEach-Object { $list[$_ - 1] })
        $need = [long]0
        foreach ($item in $chosen) {
            $have = [long]0
            $dest = Join-Path $destRoot $item.Root.Substring(0, 1)
            if (Test-Path -LiteralPath $dest) { $have = (Get-FolderStats $dest).Bytes }
            $need += [Math]::Max([long]0, $item.Bytes - $have)
        }
        if ($need * 1.05 -lt $free) { break }
        Write-Warning ('Does not fit: {0:N1} GB needed, {1:N1} GB free. Pick fewer or use a bigger drive.' -f ($need / 1GB), ($free / 1GB))
    }
    if (@($chosen | Where-Object { $_.Cloud }).Count) { Write-Warning 'Cloud-only OneDrive files will be downloaded.' }
    if ((Read-Host "Copy to $destRoot ? (y/n)") -ne 'y') { return }
    Initialize-DriveMarker $target.Name | Out-Null

    $results = @()
    foreach ($item in $chosen) {
        $dest = Join-Path $destRoot $item.Root.Substring(0, 1)
        # "C:\." is the drive root in a form robocopy reads correctly.
        $code = Invoke-Robocopy "$($item.Root)." $dest $robolog -ExcludeDir ($names + $paths) -ExcludeFile $files
        # Copying a drive root can leave the destination folder hidden.
        if (Test-Path -LiteralPath $dest) { & attrib.exe -h -s $dest }
        $status = if ($code -lt 8) { 'OK' } else { 'INCOMPLETE' }
        $results += New-Object psobject -Property @{ Drive = $item.Root; Status = $status; ExitCode = $code }
    }
    $results | Format-Table Drive, Status, ExitCode -AutoSize | Out-Host
    Write-Host "Log: $robolog"
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    if ($logging) { Stop-Transcript | Out-Null }
}
