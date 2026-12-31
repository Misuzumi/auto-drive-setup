#Requires -Version 5.1
# Shared functions. Dot-sourced by copy-files.ps1 and set-ssd-main.ps1.
Set-StrictMode -Version 2.0

$script:AppDir     = Join-Path $env:LOCALAPPDATA 'AutoDriveSetup'
$script:LogDir     = Join-Path $script:AppDir 'logs'
$script:StatePath  = Join-Path $script:AppDir 'state.json'
$script:MarkerName = '.autodrive.json'

$script:FolderIds = [ordered]@{
    Desktop   = [guid]'B4BFCC3A-DB2C-424C-B029-7FE99A87C641'
    Documents = [guid]'FDD39AD0-238F-46AF-ADB4-6C85480369C7'
    Downloads = [guid]'374DE290-123F-4565-9164-39C4925E467B'
    Pictures  = [guid]'33E28130-4E1E-4676-835A-98395C3BC3BB'
    Videos    = [guid]'18989B1D-99B5-455B-841C-AB7C74E4DDFC'
    Music     = [guid]'4BD8D571-6D19-48D3-BE97-422220080E43'
}

# The Known Folder API is the supported way to move shell folders. It keeps the
# registry consistent and works regardless of the Windows display language.
function Initialize-ShellApi {
    if ('AutoDrive.Shell' -as [type]) { return }
    Add-Type -Namespace AutoDrive -Name Shell -MemberDefinition @'
[DllImport("shell32.dll")]
public static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] System.Guid id, uint flags, System.IntPtr token, out System.IntPtr path);
[DllImport("shell32.dll", CharSet = CharSet.Unicode)]
public static extern int SHSetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] System.Guid id, uint flags, System.IntPtr token, string path);
[DllImport("shell32.dll")]
public static extern void SHChangeNotify(int eventId, uint flags, System.IntPtr a, System.IntPtr b);
'@
}

function Get-KnownFolder([string]$Name) {
    Initialize-ShellApi
    $ptr = [IntPtr]::Zero
    # 0x4000 = KF_FLAG_DONT_VERIFY: return the path even if the drive is missing.
    $hr = [AutoDrive.Shell]::SHGetKnownFolderPath($script:FolderIds[$Name], 0x4000, [IntPtr]::Zero, [ref]$ptr)
    try {
        if ($hr -ne 0) { throw ('Cannot read {0} (HRESULT 0x{1:X8})' -f $Name, $hr) }
        [Runtime.InteropServices.Marshal]::PtrToStringUni($ptr)
    } finally { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($ptr) }
}

function Set-KnownFolder([string]$Name, [string]$Path) {
    Initialize-ShellApi
    $hr = [AutoDrive.Shell]::SHSetKnownFolderPath($script:FolderIds[$Name], 0, [IntPtr]::Zero, $Path)
    if ($hr -ne 0) { throw ('Cannot move {0} (HRESULT 0x{1:X8})' -f $Name, $hr) }
    if ((Get-KnownFolder $Name).TrimEnd('\') -ne $Path.TrimEnd('\')) { throw "$Name did not change." }
}

function Send-ShellRefresh {
    Initialize-ShellApi
    [AutoDrive.Shell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
}

# True when $Child is $Parent or anything below it.
function Test-PathInside([string]$Child, [string]$Parent) {
    $c = [IO.Path]::GetFullPath($Child).TrimEnd('\') + '\'
    $p = [IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    $c.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)
}

function Test-OneDrivePath([string]$Path) {
    foreach ($root in @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial)) {
        if ($root -and (Test-PathInside $Path $root)) { return $true }
    }
    $false
}

function Get-DriveMarker([string]$Root) {
    $file = Join-Path $Root $script:MarkerName
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    try {
        $m = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($m.PSObject.Properties['Id']) { $m } else { $null }
    } catch { Write-Warning "Unreadable marker file: $file"; $null }
}

# A random ID stored on the drive survives drive-letter changes and works across PCs.
function Initialize-DriveMarker([string]$Root) {
    $m = Get-DriveMarker $Root
    if ($m) { return $m.Id }
    $id = [guid]::NewGuid().ToString()
    @{ Id = $id; Created = (Get-Date -Format s) } | ConvertTo-Json |
        Set-Content -LiteralPath (Join-Path $Root $script:MarkerName) -Encoding UTF8
    $id
}

function Get-TargetDrive {
    @([IO.DriveInfo]::GetDrives() | Where-Object {
        $_.IsReady -and ("$($_.DriveType)" -in 'Fixed', 'Removable') -and
        $_.Name -ne "$env:SystemDrive\"
    })
}

function Select-TargetDrive([switch]$Auto) {
    $drives = @(Get-TargetDrive)
    if ($drives.Count -eq 0) { throw 'No secondary drive found. Connect the SSD and run again.' }
    if ($Auto) {
        # Use the drive already marked by AutoDrive, or the only secondary drive.
        $pick = @($drives | Where-Object { Get-DriveMarker $_.Name })
        if ($pick.Count -eq 0) { $pick = $drives }
        if ($pick.Count -eq 1) {
            Write-Host "Using drive $($pick[0].Name) `"$($pick[0].VolumeLabel)`""
            if ($pick[0].DriveFormat -eq 'FAT32') { Write-Warning 'FAT32 cannot hold files over 4 GB.' }
            return $pick[0]
        }
    }
    Write-Host "`nAvailable drives (the Windows drive is hidden):"
    for ($i = 0; $i -lt $drives.Count; $i++) {
        $d = $drives[$i]
        $tag = if (Get-DriveMarker $d.Name) { '  [used by AutoDrive]' } else { '' }
        Write-Host ('  {0}. {1}  "{2}"  {3}  {4:N1} GB free of {5:N1} GB  ({6}){7}' -f
            ($i + 1), $d.Name, $d.VolumeLabel, $d.DriveFormat,
            ($d.AvailableFreeSpace / 1GB), ($d.TotalSize / 1GB), $d.DriveType, $tag)
    }
    while ($true) {
        $answer = "$(Read-Host 'Drive number (Enter to quit)')".Trim()
        if (-not $answer) { return $null }
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $drives.Count) { break }
        Write-Warning "Enter a number from 1 to $($drives.Count)."
    }
    $drive = $drives[$n - 1]
    $letter = $drive.Name.Substring(0, 1)
    $confirm = "$(Read-Host "You chose $($drive.Name) `"$($drive.VolumeLabel)`". Type the letter $letter to confirm")".Trim()
    if ($confirm -ne $letter) { Write-Host 'Not confirmed. Nothing changed.'; return $null }
    if ($drive.DriveFormat -eq 'FAT32') { Write-Warning 'FAT32 cannot hold files over 4 GB. NTFS or exFAT is better.' }
    $drive
}

# Parses "1,2,4". Returns $null if anything is invalid.
function ConvertTo-Selection([string]$Text, [int]$Max) {
    $result = @()
    foreach ($part in ($Text -split ',')) {
        $n = 0
        if (-not [int]::TryParse($part.Trim(), [ref]$n) -or $n -lt 1 -or $n -gt $Max) { return $null }
        if ($result -notcontains $n) { $result += $n }
    }
    , $result
}

# Size scan that does not follow junctions or symlinks.
function Get-FolderStats([string]$Path, [string[]]$ExcludeDir = @(), [string[]]$ExcludePath = @(), [string[]]$ExcludeFile = @()) {
    $bytes = [long]0; $cloud = 0; $repos = 0; $unreadable = 0
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        $scanErrors = @()
        $items = @(Get-ChildItem -LiteralPath $stack.Pop() -Force -ErrorAction SilentlyContinue -ErrorVariable scanErrors)
        $unreadable += @($scanErrors).Count
        foreach ($item in $items) {
            if ($item.PSIsContainer) {
                if ($item.Name -eq '.git') { $repos++ }
                if ($ExcludeDir -contains $item.Name -or $ExcludePath -contains $item.FullName) { continue }
                if ("$($item.LinkType)" -in 'Junction', 'SymbolicLink') { continue }
                $stack.Push($item.FullName)
            } else {
                if ($ExcludeFile -contains $item.Name) { continue }
                $bytes += $item.Length
                # Offline or recall-on-data-access: a cloud-only placeholder.
                if (([int]$item.Attributes -band 0x401000) -ne 0) { $cloud++ }
            }
        }
    }
    New-Object psobject -Property @{ Bytes = $bytes; CloudOnly = $cloud; GitRepos = $repos; Unreadable = $unreadable }
}

# Never uses /MIR, /PURGE or /MOVE, so nothing is deleted on either side.
# Exit codes: bit 0 = copied (or would copy), 4 = mismatches, 8 and above = failure.
function Invoke-Robocopy {
    param(
        [string]$Source, [string]$Destination, [string]$LogFile,
        [string[]]$ExcludeDir = @(), [string[]]$ExcludeFile = @(), [switch]$ListOnly, [switch]$NeverOverwrite
    )
    $a = @($Source.TrimEnd('\'), $Destination.TrimEnd('\'),
        '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:1', '/W:1', '/XJ', '/FFT', '/NP', '/NDL',
        "/UNILOG+:$LogFile", '/TEE', '/XF', 'desktop.ini', 'Thumbs.db') + $ExcludeFile
    if ($NeverOverwrite) { $a += '/XC', '/XN', '/XO' } else { $a += '/XO' }
    if (@($ExcludeDir).Count -gt 0) { $a += '/XD'; $a += $ExcludeDir }
    if ($ListOnly) { $a += '/L' }
    & robocopy.exe @a | Out-Host
    $LASTEXITCODE
}

function Start-AutoDriveLog([string]$Prefix) {
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    Start-Transcript -Path (Join-Path $script:LogDir "$Prefix-$stamp.txt") | Out-Null
    Join-Path $script:LogDir "$Prefix-$stamp-robocopy.log"
}

function Get-State {
    if (-not (Test-Path -LiteralPath $script:StatePath)) { return @() }
    # A corrupt state file must stop the run, or a later save would destroy the rollback data.
    $s = Get-Content -LiteralPath $script:StatePath -Raw | ConvertFrom-Json
    @($s.Folders)
}

function Save-State($Folders) {
    New-Item -ItemType Directory -Path $script:AppDir -Force | Out-Null
    $tmp = "$script:StatePath.tmp"
    @{ Folders = @($Folders) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $script:StatePath -Force
}
