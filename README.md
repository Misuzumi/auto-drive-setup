# auto-drive-setup

PowerShell tools for moving to a new Windows PC, launched by hand or from an O.MG Plug Elite.

**Status:** not yet tested on Windows. Try it in a VM first.

| Script | Run on | What it does |
| --- | --- | --- |
| `src/copy-files.ps1` | Old PC | Copies Desktop, Documents, Downloads, Pictures and Videos to an external drive |
| `src/set-ssd-main.ps1` | New PC | Points Downloads, Documents, Videos, Pictures or Music at an external SSD |

Requires Windows 10 or 11 and Windows PowerShell 5.1. No admin rights or extra modules.

## Run from a clone

```powershell
Set-ExecutionPolicy -Scope Process RemoteSigned
.\src\copy-files.ps1 -DryRun
.\src\set-ssd-main.ps1 -DryRun
```

Remove `-DryRun` to make changes. If you downloaded the ZIP with a browser, first run
`Get-ChildItem -Recurse -Filter *.ps1 | Unblock-File`.

## Options

| Option | Script | Effect |
| --- | --- | --- |
| `-DryRun` | both | Previews without changing the drive or your folders (logs are still written) |
| `-IncludeGit` | copy-files | Also copies `.git` folders, which are skipped by default |
| `-Status` | set-ssd-main | Shows the moved folders |
| `-Repair` | set-ssd-main | Fixes paths after the SSD's drive letter changes |
| `-Restore` | set-ssd-main | Puts folders back |

## O.MG Plug payloads

1. Run `.\tools\build-release.ps1 -Version v1.0.0`.
2. Upload `dist\autodrive.zip` to a GitHub release with the same tag.
3. Load `dist\copy-files.payload.txt` or `dist\set-ssd-main.payload.txt` onto the plug.

`omg-payloads/template.txt` is only a template. Set `DUCKY_LANG` to the target PC's keyboard layout.
Each rebuild changes the hash, so reload the payloads after uploading a new zip.

## Before you rely on it

- Folders moved to an external SSD are unavailable while it is unplugged.
- OneDrive-managed folders are not redirected.
- The backup skips `node_modules`, `.git` and AppData. Open some copied files before wiping the old PC.
- Logs are saved in `%LOCALAPPDATA%\AutoDriveSetup\logs` and contain file names.

## Tests

Requires Pester 5: `Invoke-Pester .\tests`
