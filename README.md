# wallpaperChanger

A wallpaper engine for Windows, written in PowerShell. Point it at a folder and an
interval and it rotates a screen's wallpaper to a random image from that folder —
with **true per-monitor targeting** and **no immediate repeats**.

## Features

- Per-monitor control (each screen can have its own folder and its own interval)
- Random selection that never repeats the same image twice in a row per screen
- Three ways to run: one-shot, a foreground loop, or a persistent scheduled task
- State persists across runs, so the no-repeat rule survives reboots and task fires
- No dependencies, no build step — just PowerShell scripts

## Requirements

- Windows 10/11
- Windows PowerShell 5.1 or PowerShell 7+ (`pwsh`)

Every script supports `-Help` (also `-h` / `--help`) for inline usage.

## GUI

```powershell
.\WallpaperUI.ps1
```

Opens a window with one card per monitor — a live wallpaper preview, a **Browse**
folder picker, and an interval. From there:

- **Set Now** — set every included screen once.
- **Start / Stop Loop** — rotate live in the window, each screen on its own interval.
- **Register Tasks / Unregister** — create or remove persistent background tasks.
- **Refresh** — reload the previews.

Everything the GUI does is also available on the command line, below.

## Quick start

```powershell
# Change the wallpaper once, all monitors
.\Set-Wallpaper.ps1 -FolderPath 'C:\Pictures\Walls'

# Just the second monitor (0-based index)
.\Set-Wallpaper.ps1 -FolderPath 'C:\Pictures\Walls' -Monitor 1
```

### Which monitor is which?

```powershell
.\Get-Monitors.ps1
```

Lists each monitor's index, position, resolution, primary flag, and current
wallpaper. The monitor at position `0,0` is your primary; use the `Index` value
for `-Monitor`.

### Keep it rotating

**Foreground loop** — runs while the window is open, stop with `Ctrl+C`:

```powershell
.\Start-WallpaperLoop.ps1 -FolderPath 'C:\Pictures\Walls' -Interval 30m
```

**Scheduled task** — runs in the background, survives reboots:

```powershell
.\Register-WallpaperTask.ps1 -FolderPath 'C:\Pictures\Walls' -Interval 1h
# remove it later
.\Register-WallpaperTask.ps1 -Unregister
```

## Multiple screens, a different folder each

`-Monitor All` already covers "same folder on every screen." For a **different
folder per screen**, use a `monitor -> folder` hashtable (`-Map`). Keys are a
0-based index or `Primary`.

```powershell
# One-shot
.\Set-Wallpapers.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' }

# Foreground loop, shared interval
.\Start-WallpapersLoop.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -Interval 30m

# Foreground loop, a different interval per screen
.\Start-WallpapersLoop.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -IntervalMap @{ 0 = '10m'; 1 = '1h' }

# Persistent background: one scheduled task per screen, in one call
.\Register-WallpapersTask.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -IntervalMap @{ 0 = '30m'; 1 = '2h' }
.\Register-WallpapersTask.ps1 -Unregister
```

`Register-WallpapersTask.ps1` creates one task named `<TaskPrefix>_<monitor>` per
screen (default prefix `WallpaperChanger`), so each screen rotates on its own
interval even across reboots.

## Scripts

| Script | Purpose |
| ------ | ------- |
| `Set-Wallpaper.ps1` | Change one screen (or all) once |
| `Set-Wallpapers.ps1` | Change several screens once, a folder each (`-Map`) |
| `Start-WallpaperLoop.ps1` | Foreground rotation loop for one folder |
| `Start-WallpapersLoop.ps1` | Foreground multi-screen loop, per-screen intervals |
| `Register-WallpaperTask.ps1` | Register/remove a single background scheduled task |
| `Register-WallpapersTask.ps1` | Register/remove one background task per screen |
| `Get-Monitors.ps1` | List monitors and their indexes |
| `WallpaperEngine.psm1` | Shared module (all the logic lives here) |

## Options

| Parameter | Values |
| --------- | ------ |
| `-FolderPath` | Folder of images (`.jpg .jpeg .png .bmp`) |
| `-Interval` | `30m`, `2h`, `1d` (a bare number means minutes). Task mode requires ≥ 1 minute. |
| `-Monitor` | `All` (default), `Primary`, or a 0-based index |
| `-Map` | Hashtable of `monitor -> folder` (keys: index or `Primary`) |
| `-IntervalMap` | Hashtable of `monitor -> interval` for per-screen timing |
| `-Help` | Show usage for any script (`-h` / `--help` also work) |

## Notes

- Monitor indexes follow the `IDesktopWallpaper` device order, which may differ
  from the display numbers in Windows Settings. Run `.\Get-Monitors.ps1` to map them.
- Last-shown state is stored in `%LOCALAPPDATA%\wallpaperChanger\state.json`.
