# wallpaperChanger

A wallpaper engine for Windows, written in PowerShell. Point it at a folder and an
interval and it rotates a screen's wallpaper through the images in that folder —
with **true per-monitor targeting** and **shuffle-bag rotation** (every image is
shown once before any repeats).

## Features

- Per-monitor control (each screen can have its own folder and its own interval)
- Shuffle-bag rotation: shuffles the folder into a playlist and shows each image
  once per cycle before rescanning and reshuffling — so nothing repeats until the
  whole folder has been shown, and never twice in a row
- Three ways to run: one-shot, a foreground loop, or a persistent scheduled task
- A matching **screensaver** (`WallpaperSaver.scr`) that slideshows on **every
  monitor at once** — the built-in Photos screensaver only covers one
- A double-clickable GUI (`WallpaperUI.exe`) plus a full command-line interface
- State persists across runs, so the rotation survives reboots and task fires
- No dependencies, no build step — just PowerShell scripts

## Requirements

- Windows 10/11
- Windows PowerShell 5.1 or PowerShell 7+ (`pwsh`)

Every script supports `-Help` (also `-h` / `--help`) for inline usage.

Scripts are grouped into folders by feature — `Wallpaper/`, `LockScreen/`,
`Screensaver/`, `UI/` — with shared engine plumbing (`Core.psm1`) at the repo
root. Run each command from inside its folder (`cd Wallpaper`, etc.), or
prefix the path from the repo root as shown below.

## GUI

**Double-click `UI\WallpaperUI.exe`** in File Explorer to open the UI — no
console window, nothing to type. (Or run `.\UI\WallpaperUI.ps1` from a shell.)

Opens a window with one card per monitor — a live wallpaper preview, a **Browse**
folder picker, and an interval you set entirely with the mouse (a number dropdown
plus a min/hours/days dropdown; the number can also be typed). From there:

- **Set Now** — set every included screen once.
- **Start / Stop Loop** — rotate live in the window, each screen on its own interval.
- **Register Tasks / Unregister** — create or remove persistent background tasks.
- **Refresh** — reload the previews.
- **Screensaver row** — enable/disable the multi-monitor screensaver (same
  per-screen folders as the cards), set its idle timeout and per-image seconds,
  or **Try Now** to launch it instantly.
- **Lock Screen row** — one shared folder (no per-monitor concept), **Set Now**
  to change it once, or **On Unlock** to advance it every time you unlock
  (prompts for admin rights) / **Disable** to remove that task.

Each monitor's folder, interval, and *Include* choice are remembered between
sessions. Everything the GUI does is also available on the command line, below.

### Runs in the system tray

The window **minimizes (and closes) to the system tray** and keeps rotating in the
background — the loop doesn't stop just because the window is out of sight.
Right-click the tray icon to **Open**, **Start / Stop Loop**, or **Exit** (Exit is
the only thing that actually quits), or double-click it to open the window.

### Start it with Windows (optional)

Launch straight into the tray and auto-start rotation (for every screen with a
saved folder and *Include* checked):

```powershell
.\UI\WallpaperUI.exe -Minimized      # or:  .\UI\WallpaperUI.ps1 -Minimized
```

To run it at login, press <kbd>Win</kbd>+<kbd>R</kbd>, type `shell:startup`, and drop
a shortcut to `WallpaperUI.exe` there with `-Minimized` added to the target.

`WallpaperUI.exe` is a tiny launcher that just runs `WallpaperUI.ps1` from the same
folder — keep them together. Rebuild it with `.\UI\Build-WallpaperUI.ps1` only if you
change the launcher itself; editing the UI script needs no rebuild.

## Quick start

All examples below assume you're in the `Wallpaper/` folder (`cd Wallpaper`);
otherwise prefix each script with `Wallpaper\`.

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
0-based index or `Primary`. (Still from `Wallpaper/`.)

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

## Screensaver: slideshow on every monitor

Windows' built-in Photos screensaver only plays on one display and leaves the
rest black. `WallpaperSaver.scr` opens a fullscreen slideshow on **every**
monitor, and each monitor uses the folder you saved for it in the Wallpaper UI
(so your wallpaper folders and screensaver folders stay in sync automatically).

From the `Screensaver/` folder:

```powershell
# Build it and make it the active Windows screensaver
.\Set-Screensaver.ps1 -Timeout 10m -IntervalSeconds 15

# Try it immediately (move the mouse to exit)
.\Set-Screensaver.ps1 -Test

# Back to no screensaver
.\Set-Screensaver.ps1 -Unregister
```

- `-Timeout` — idle time before it starts (`10m`, `1h`; omit to keep the current
  Windows setting). `-IntervalSeconds` — how long each image stays up.
- `-DefaultFolder <path>` — fallback for monitors with no folder saved in the UI.
- `-RequirePassword` — show the logon screen on resume.
- Shuffle-bag order, same as the wallpaper engine: everything shows once before
  anything repeats, never the same image twice in a row.
- Images crossfade smoothly into each other instead of cutting instantly.
- It's a normal Windows screensaver: you can also pick "WallpaperSaver" in
  Settings > Personalization > Lock screen > Screen saver.

## Lock screen

Windows exposes no per-monitor or slideshow API for the lock screen (unlike
desktop wallpaper) — only ever one static image. `Set-LockScreen.ps1` sets it,
picking the next image from a folder via the same shuffle-bag rotation as the
wallpaper engine (its own independent cycle).

From the `LockScreen/` folder:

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

Grouped by folder — each folder's scripts resolve their imports relative to
themselves and to `Core.psm1` at the repo root, so keep the folder layout intact.

| Folder | File | Purpose |
| ------ | ---- | ------- |
| *(root)* | `Core.psm1` | Shared engine plumbing: interval parsing, shuffle-bag rotation, state |
| `Wallpaper/` | `Wallpaper.psm1` | Desktop wallpaper engine: COM interop, `Get-Monitors`, `Update-Wallpaper*` |
| `Wallpaper/` | `Set-Wallpaper.ps1` | Change one screen (or all) once |
| `Wallpaper/` | `Set-Wallpapers.ps1` | Change several screens once, a folder each (`-Map`) |
| `Wallpaper/` | `Start-WallpaperLoop.ps1` | Foreground rotation loop for one folder |
| `Wallpaper/` | `Start-WallpapersLoop.ps1` | Foreground multi-screen loop, per-screen intervals |
| `Wallpaper/` | `Register-WallpaperTask.ps1` | Register/remove a single background scheduled task |
| `Wallpaper/` | `Register-WallpapersTask.ps1` | Register/remove one background task per screen |
| `Wallpaper/` | `Get-Monitors.ps1` | List monitors and their indexes |
| `LockScreen/` | `LockScreen.psm1` | Lock screen engine: WinRT interop, `Set-LockScreenImage`, `Update-LockScreen` |
| `LockScreen/` | `Set-LockScreen.ps1` | Change the lock screen image once |
| `LockScreen/` | `Register-LockScreenTask.ps1` | Register/remove a background task that advances it on every unlock |
| `Screensaver/` | `WallpaperSaver.scr` | Screensaver: fullscreen slideshow on every monitor |
| `Screensaver/` | `Set-Screensaver.ps1` | Register/remove `WallpaperSaver.scr` as the Windows screensaver |
| `Screensaver/` | `Build-WallpaperSaver.ps1` | Rebuild `WallpaperSaver.scr` from its C# source |
| `UI/` | `WallpaperUI.ps1` | Graphical front-end (WPF) for everything above |
| `UI/` | `WallpaperUI.exe` | Double-clickable, no-console launcher for `WallpaperUI.ps1` |
| `UI/` | `Build-WallpaperUI.ps1` | Rebuild `WallpaperUI.exe` (only if the launcher changes) |
| `UI/` | `UI.Common.psm1` | UI helpers shared by every row: time pickers, image preview, settings I/O |
| `UI/` | `UI.Wallpaper.psm1` | UI logic for the monitor-cards grid |
| `UI/` | `UI.LockScreen.psm1` | UI logic for the Lock Screen row |
| `UI/` | `UI.Screensaver.psm1` | UI logic for the Screensaver row |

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
  from the display numbers in Windows Settings. Run `.\Wallpaper\Get-Monitors.ps1` to map them.
- Rotation state (the remaining shuffle-bag queue per monitor+folder) is stored in
  `%LOCALAPPDATA%\wallpaperChanger\state.json`.
