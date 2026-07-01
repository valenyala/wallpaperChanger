# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

A wallpaper engine implemented as PowerShell scripts. Given a **folder path**, a **time interval** (minutes / hours / days), and a target **screen**, it periodically changes that screen's wallpaper to a randomly chosen image from the folder (never the same image twice in a row per monitor).

## Architecture

All wallpaper logic lives in one module; the three top-level scripts are thin entry points over it.

- **`WallpaperEngine.psm1`** — the core. Contains:
  - **COM interop** for per-monitor control. `SystemParametersInfo` cannot target a specific monitor, so we use the `IDesktopWallpaper` COM interface (CLSID `C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD`). Two hard-won constraints, both handled inside the embedded C# (`$script:InteropSource`): (1) `IDesktopWallpaper` is IUnknown-based, so its methods are declared in **exact vtable order**; (2) PowerShell cannot cast a `__ComObject` to a custom interface *or* invoke IUnknown-only methods on it — so **every COM call is wrapped in the C# `WallpaperEngine.Wallpaper` static class** (`MonitorCount`/`MonitorId`/`Set`/`Get`) and PowerShell only ever passes strings and ints across the boundary.
  - **`ConvertTo-Interval`** — parses `"30m"`/`"2h"`/`"1d"` (bare number = minutes) into a `TimeSpan`.
  - **`Get-NextWallpaper`** — random, no-immediate-repeat selection. State (last image per `monitorId|folder` key) persists to `%LOCALAPPDATA%\wallpaperChanger\state.json` so the no-repeat rule survives across separate scheduled-task fires.
  - **`Update-Wallpaper`** — the one public action for a single folder: resolve monitors → pick image → set.
  - **`Update-WallpaperMap`** — multi-screen variant: takes a `monitor -> folder` hashtable (keys are index/`Primary`) and sets each targeted monitor from its own folder.
  - **`Get-Monitors`** — enumerates monitors (index, position, resolution, primary flag, current wallpaper) using `GetMonitorRECT`. Exported functions: `ConvertTo-Interval`, `Update-Wallpaper`, `Update-WallpaperMap`, `Get-Monitors`.
- **`Set-Wallpaper.ps1`** — changes the wallpaper once (used directly, and as the payload the scheduled task invokes).
- **`Set-Wallpapers.ps1`** — one-shot multi-screen: a different folder per screen via `-Map`.
- **`Get-Monitors.ps1`** — prints the monitor table so users can find the right `-Monitor` index.
- **`Start-WallpaperLoop.ps1`** — foreground `while` + `Start-Sleep` loop for one folder; lives only while the process runs.
- **`Start-WallpapersLoop.ps1`** — foreground multi-screen loop with independent per-monitor intervals (`-Map` + `-Interval`/`-IntervalMap`); maintains a per-monitor next-fire schedule and sleeps to the soonest (capped at 60s for Ctrl+C responsiveness).
- **`Register-WallpaperTask.ps1`** — registers/removes a single Windows Scheduled Task (persists across reboots, no window). The task shells out to `Set-Wallpaper.ps1` once per fire.
- **`Register-WallpapersTask.ps1`** — multi-screen persistence: registers one task per `-Map` entry, named `<TaskPrefix>_<monitor>`, each with its own interval (`-Interval`/`-IntervalMap`); `-Unregister` removes every `<TaskPrefix>_*` task.

Scheduled-task gotcha: `RepetitionDuration` of `[TimeSpan]::MaxValue` is rejected by Task Scheduler ("value out of range" XML error). Both register scripts omit `-RepetitionDuration` entirely, which repeats indefinitely.

`-Monitor` accepts `All` (default), `Primary`, or a 0-based index matching `IDesktopWallpaper`'s device-path order (which is **not** guaranteed to match Windows Settings' display numbering).

## UI

- **`WallpaperUI.ps1`** — a WPF front-end (built programmatically in PowerShell; no XAML file, no build step). One card per monitor (live wallpaper preview via `BitmapImage` with `OnLoad` caching so files aren't locked, folder `Browse…` via WinForms `FolderBrowserDialog`, interval box). Buttons map to the same operations as the CLI: **Set Now** (`Update-WallpaperMap`), **Start/Stop Loop**, **Register/Unregister Tasks** (shells out to `Register-WallpapersTask.ps1`), **Refresh**. Two constraints handled up top: (1) WPF needs an STA thread — the script relaunches itself with `-STA` if started in MTA; (2) the live loop uses a `DispatcherTimer` (1s tick, per-monitor next-fire schedule) rather than a blocking `while` loop so the window stays responsive. Reads each monitor's current wallpaper back via `[WallpaperEngine.Wallpaper]::Get` to refresh previews after a change.

To smoke-test the UI headlessly, copy the script and replace the trailing `$window.ShowDialog()` with a short `DispatcherTimer` that raises button `Click` events and then calls `$window.Close()`. Build the copy with `Substring` on the marker string, **not** PowerShell `-replace` (the harness text contains `$`, which `-replace` treats as capture-group refs), and place the copy in the repo dir so `$PSScriptRoot` resolves the module.

## Running / manual testing

```powershell
# One-shot
.\Set-Wallpaper.ps1 -FolderPath 'C:\Pics' -Monitor All -Verbose

# Foreground loop (Ctrl+C to stop)
.\Start-WallpaperLoop.ps1 -FolderPath 'C:\Pics' -Interval 30m -Monitor 0

# Persistent scheduled task (min interval 1 minute)
.\Register-WallpaperTask.ps1 -FolderPath 'C:\Pics' -Interval 1h
.\Register-WallpaperTask.ps1 -Unregister
```

There is no build step and no test framework. When verifying interop changes, **back up and restore** the real wallpaper so testing isn't destructive:

```powershell
Import-Module .\WallpaperEngine.psm1 -Force
Add-Type -TypeDefinition (Get-Module WallpaperEngine).Invoke({ $script:InteropSource }) -Language CSharp
$m0   = [WallpaperEngine.Wallpaper]::MonitorId(0)
$orig = [WallpaperEngine.Wallpaper]::Get($m0)   # ... run test ...
[WallpaperEngine.Wallpaper]::Set($m0, $orig)     # restore
```

## Conventions

- Target Windows PowerShell 5.1+ and PowerShell 7+ (`pwsh`); scripts declare `#Requires -Version 5.1`. Verify any interop change under both hosts.
- Supported image extensions are the `$script:ImageExtensions` allow-list in the module (`.jpg/.jpeg/.png/.bmp`) — extend there, in one place.
