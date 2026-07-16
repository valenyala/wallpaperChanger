# Lock screen

Windows exposes no per-monitor or slideshow API for the lock screen (unlike
desktop wallpaper) — only ever one static image. `Set-LockScreen.ps1` sets it,
picking the next image from a folder via the same shuffle-bag rotation as the
wallpaper engine (its own independent cycle, so it doesn't interfere with any
monitor's rotation).

[← Main README](../README.md) · See also: [GUI](../UI/README.md)

## Usage

```powershell
# Set it once, picking the next image from the folder
.\Set-LockScreen.ps1 -FolderPath 'C:\Pictures\Walls'

# Or set one specific image directly
.\Set-LockScreen.ps1 -ImagePath 'C:\Pictures\Walls\one.jpg'

# Advance to the next image on every unlock (persistent, survives reboots)
.\Register-LockScreenTask.ps1 -FolderPath 'C:\Pictures\Walls'
.\Register-LockScreenTask.ps1 -Unregister
```

`Register-LockScreenTask.ps1` needs an **elevated (Administrator)** session —
Task Scheduler rejects its on-unlock trigger from a non-elevated caller,
unlike the interval-based wallpaper tasks. In the GUI, the **Lock Screen row**
(folder + Set Now / On Unlock / Disable) does the same thing — enabling or
disabling the on-unlock task prompts for admin rights (UAC).

## Scripts

| File | Purpose |
| ---- | ------- |
| `LockScreen.psm1` | Lock screen engine: WinRT interop, `Set-LockScreenImage`, `Update-LockScreen` (imports `..\Core.psm1`) |
| `Set-LockScreen.ps1` | Change the lock screen image once |
| `Register-LockScreenTask.ps1` | Register/remove a background task that advances it on every unlock |

## Options

| Parameter | Values |
| --------- | ------ |
| `-FolderPath` | Folder of images (`.jpg .jpeg .png .bmp`); picks the next one via the shuffle-bag |
| `-ImagePath` | Set one specific image directly (`Set-LockScreen.ps1` only) |
| `-Help` | Show usage for either script (`-h` / `--help` also work) |
