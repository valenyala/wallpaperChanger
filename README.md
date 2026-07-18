# wallpaperChanger

A wallpaper engine for Windows, written in PowerShell. Point it at a folder and an
interval and it rotates a screen's wallpaper through the images in that folder —
with **true per-monitor targeting** and **shuffle-bag rotation** (every image is
shown once before any repeats). Also covers the **lock screen** and a
multi-monitor **screensaver**.

## Features

- Per-monitor control (each screen can have its own folder and its own interval)
- Shuffle-bag rotation: shuffles the folder into a playlist and shows each image
  once per cycle before rescanning and reshuffling — so nothing repeats until the
  whole folder has been shown, and never twice in a row
- Three ways to run: one-shot, a foreground loop, or a persistent scheduled task
- A matching **screensaver** that slideshows on **every monitor at once** — the
  built-in Photos screensaver only covers one
- A matching **lock screen** rotation, including advancing on every unlock
- **Per-monitor power control**: detach/reattach a single monitor from the
  desktop entirely via the CCD API, independent of Windows' own
  all-or-nothing display blanking
- A double-clickable GUI plus a full command-line interface
- State persists across runs, so the rotation survives reboots and task fires
- No dependencies, no build step — just PowerShell scripts

## Requirements

- Windows 10/11
- Windows PowerShell 5.1 or PowerShell 7+ (`pwsh`)

Every script supports `-Help` (also `-h` / `--help`) for inline usage.

## Where to look

Scripts are grouped into folders by feature, with shared engine plumbing
(`Core.psm1`) at the repo root:

| Folder | Covers | README |
| ------ | ------ | ------ |
| `UI/` | The graphical front-end — start here if you'd rather click than type | [UI/README.md](UI/README.md) |
| `Wallpaper/` | Desktop wallpaper rotation: one-shot, foreground loop, scheduled task, single or multiple screens | [Wallpaper/README.md](Wallpaper/README.md) |
| `LockScreen/` | Lock screen image rotation, including advancing on every unlock | [LockScreen/README.md](LockScreen/README.md) |
| `Screensaver/` | Multi-monitor slideshow screensaver | [Screensaver/README.md](Screensaver/README.md) |
| `Display/` | Per-monitor detach/reattach via CCD topology | [Display/README.md](Display/README.md) |

## Notes

- Monitor indexes follow the `IDesktopWallpaper` device order, which may differ
  from the display numbers in Windows Settings. Run `Wallpaper\Get-Monitors.ps1` to map them.
- Rotation state (the remaining shuffle-bag queue per monitor+folder) is stored in
  `%LOCALAPPDATA%\wallpaperChanger\state.json`.
