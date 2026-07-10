# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

A wallpaper engine implemented as PowerShell scripts. Given a **folder path**, a **time interval** (minutes / hours / days), and a target **screen**, it periodically changes that screen's wallpaper to a randomly chosen image from the folder (never the same image twice in a row per monitor).

## Architecture

All wallpaper logic lives in one module; the three top-level scripts are thin entry points over it.

- **`WallpaperEngine.psm1`** — the core. Contains:
  - **COM interop** for per-monitor control. `SystemParametersInfo` cannot target a specific monitor, so we use the `IDesktopWallpaper` COM interface (CLSID `C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD`). Two hard-won constraints, both handled inside the embedded C# (`$script:InteropSource`): (1) `IDesktopWallpaper` is IUnknown-based, so its methods are declared in **exact vtable order**; (2) PowerShell cannot cast a `__ComObject` to a custom interface *or* invoke IUnknown-only methods on it — so **every COM call is wrapped in the C# `WallpaperEngine.Wallpaper` static class** (`MonitorCount`/`MonitorId`/`Set`/`Get`) and PowerShell only ever passes strings and ints across the boundary.
  - **`ConvertTo-Interval`** — parses `"30m"`/`"2h"`/`"1d"` (bare number = minutes) into a `TimeSpan`.
  - **`Get-NextWallpaper`** — shuffle-bag selection: shuffles all images into a queue and hands out one per call until the bag empties, then rescans the folder and reshuffles (each image shown once per cycle; the cycle boundary avoids repeating the last image, so nothing shows twice in a row). State per `monitorId|folder` key is `{ Queue = <remaining paths>; Last = <last shown> }`, persisted to `%LOCALAPPDATA%\wallpaperChanger\state.json` so the in-progress cycle survives across separate scheduled-task fires. Reads legacy string-valued state (the old last-image format) for back-compat.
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

No-flash launch: running `powershell.exe -WindowStyle Hidden` from a task still flashes a console each fire, because `conhost.exe` draws a window before PowerShell can hide it. Both register scripts instead build their action via **`New-WallpaperTaskAction`** (in the module), which launches through `wscript.exe` + a generated `run-hidden.vbs` (`%LOCALAPPDATA%\wallpaperChanger\run-hidden.vbs`, written once by `New-HiddenLauncher`) with window style `0` — no console is ever created. The `.vbs` re-quotes each argument so paths with spaces survive the `wscript` → PowerShell hop.

`-Monitor` accepts `All` (default), `Primary`, or a 0-based index matching `IDesktopWallpaper`'s device-path order (which is **not** guaranteed to match Windows Settings' display numbering).

## UI

- **`WallpaperUI.ps1`** — a WPF front-end (built programmatically in PowerShell; no XAML file, no build step). One card per monitor (live wallpaper preview via `BitmapImage` with `OnLoad` caching so files aren't locked, folder `Browse…` via WinForms `FolderBrowserDialog`, interval picker). **All time inputs are number+unit picker pairs** (editable number `ComboBox` + unit `ComboBox`, built by `New-NumberBox`/`New-UnitBox`): `Split-Interval`/`Join-Interval` convert to and from the engine's canonical `"30m"`/`"2h"`/`"1d"` strings, so `ui-settings.json` and every consumer (`ConvertTo-Interval`, register scripts) are format-unchanged. ComboBox `SelectionChanged` fires before `.Text` syncs, so those saves go through `Save-UISettingsDeferred` (a `Dispatcher.BeginInvoke`). Buttons map to the same operations as the CLI: **Set Now** (`Update-WallpaperMap`), **Start/Stop Loop**, **Register/Unregister Tasks** (shells out to `Register-WallpapersTask.ps1`), **Refresh**. A **Screensaver row** (Enable / Try Now / Disable + timeout and per-image pickers; the per-image unit `sec`/`min` converts to `-IntervalSeconds`) shells out to `Set-Screensaver.ps1` and launches the `.scr` with `/s` via `ProcessStartInfo` (`UseShellExecute=$false`); its On/Off label reads `SCRNSAVE.EXE` from `HKCU:\Control Panel\Desktop`, the boxes prefill from the registry timeout + `saver-settings.json`, and Enable/Try Now call `Save-UISettings` first so the saver sees current folders. First use builds the `.scr` in-process (the UI already runs under powershell.exe 5.1, so `Build-WallpaperSaver.ps1` compiles inline with no console flash). Two constraints handled up top: (1) WPF needs an STA thread — the script relaunches itself with `-STA` if started in MTA; (2) the live loop uses a `DispatcherTimer` (1s tick, per-monitor next-fire schedule) rather than a blocking `while` loop so the window stays responsive. Reads each monitor's current wallpaper back via `[WallpaperEngine.Wallpaper]::Get` to refresh previews after a change.

- **System-tray / background app.** The UI is a tray-resident app: **Minimize and the window's X both hide it to the tray** (a WinForms `NotifyIcon`, drawn programmatically by `New-AppIcon`), the rotation `DispatcherTimer` keeps running while hidden, and the only real quit is the tray menu's **Exit**. Two hard-won constraints: (1) this required **switching from `$window.ShowDialog()` to non-modal `$window.Show()` + `[Dispatcher]::Run()`** — calling `Hide()` on a `ShowDialog` window ends the modal loop, so a tray app can't use `ShowDialog`. Exit is `reallyExit=$true` → `$window.Close()`; the `Closing` handler cancels the close and hides unless `reallyExit`, and the `Closed` handler saves settings, disposes the icon, and calls `Dispatcher.InvokeShutdown()` to end `Run()`. (2) **`Show()` alone does not reliably re-show a hidden window** — `Show-MainWindow` also sets `Visibility = Visible`, and `-Minimized` startup defers its `Hide-ToTray` via `Dispatcher.BeginInvoke` (a synchronous `Show()`+`Hide()` before the loop pumps leaves the window unable to re-show).
- **`-Minimized`** launch switch: come up hidden in the tray and auto-start the loop for every monitor with a saved folder + *Include* (uses the persisted UI settings). Meant for a Startup shortcut; `WallpaperUI.exe -Minimized` passes it through.

To smoke-test the UI headlessly, copy the script and replace the trailing `[System.Windows.Threading.Dispatcher]::Run()` with a `DispatcherTimer` that drives the window (raise `Click` events, toggle `WindowState`, call `Show-MainWindow`/`Exit-App`) — `Exit-App` ends the loop via `InvokeShutdown`. Build the copy with `Substring` on the marker string, **not** PowerShell `-replace` (the harness text contains `$`, which `-replace` treats as capture-group refs), and place the copy in the repo dir so `$PSScriptRoot` resolves the module. Run it under `powershell.exe -STA`.

- **`WallpaperUI.exe`** — a double-clickable launcher so the UI opens straight from File Explorer with no console window. It is **not** a compiled copy of the UI: it is a ~4.5 KB Windows-subsystem (no-console) C# stub that locates `WallpaperUI.ps1` **next to itself** and starts it via `powershell.exe -Sta -WindowStyle Hidden -File …` with `UseShellExecute=false` + `CreateNoWindow=true` (so no console is ever drawn) — `WallpaperUI.ps1` stays the single source of truth. Keep the `.exe` in the same folder as the scripts. It **passes a `-Minimized` argument through** to the script (`WallpaperUI.exe -Minimized`) so a Startup shortcut can launch it straight into the tray.
- **`Build-WallpaperUI.ps1`** — regenerates `WallpaperUI.exe` from the embedded C# launcher source. `Add-Type -OutputType WindowsApplication` only yields a real no-console `.exe` under **Windows PowerShell 5.1** (.NET Framework); PowerShell 7 rejects that output type, so the script relaunches itself under `powershell.exe` when run from `pwsh`. You only need to rebuild if you change the launcher stub — editing `WallpaperUI.ps1` needs no rebuild.

## Screensaver

- **`WallpaperSaver.scr`** — a multi-monitor slideshow screensaver (the built-in Photos screensaver covers only one display). A `.scr` is just a renamed Windows-subsystem `.exe` that honors the screensaver command lines: `/s` run fullscreen, `/p <hwnd>` draw the small preview inside the Screen Saver dialog (a `WS_CHILD` form `SetParent`ed onto the dialog's hwnd, polling `IsWindow` to exit when the dialog closes), `/c` config info box, no args = `/c`. On `/s` it opens one borderless topmost form per `Screen.AllScreens`, each running its own in-memory shuffle bag (same algorithm as `Get-NextWallpaper`, no on-disk state — a saver session is ephemeral) with a shared `Random` (per-instance seeds collide and sync monitors showing the same folder). Design points:
  - **Per-monitor folders come from `ui-settings.json`** (the UI's saved settings): it embeds the same `IDesktopWallpaper` interop as the module and matches each WinForms `Screen` to its monitor device path by comparing the monitor RECT's top-left corner to `Screen.Bounds` — which only lines up because `Main` first calls `SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)` (fallback `SetProcessDPIAware`) so both sides are physical pixels. The UI's `Include` flag is deliberately ignored (it means "rotate this wallpaper", not "blank this screensaver"). Fallback folder + per-image seconds live in `%LOCALAPPDATA%\wallpaperChanger\saver-settings.json` (`DefaultFolder`, `IntervalSeconds`).
  - Exit on key/click, but mouse movement only counts **> 8 px from a baseline captured on the first mouse event** — capturing the baseline at startup instead is a trap: `Cursor.Position` read before the first window exists is in a different (pre-DPI-init) coordinate space, so the first real event looked like a ~2000 px jump and killed the saver instantly. (Also why `SetProcessDpiAwarenessContext`'s **return value** must be checked, falling back to `SetProcessDPIAware` on `false`, not just on a missing entry point.) Verify both directions with `WALLPAPERSAVER_DEBUG=1` + `/s`: idle must survive, and a synthesized `[Cursor]::Position` move must exit — the debug log records every exit reason. Images load through a `MemoryStream` so files are never locked; undecodable files are skipped (up to 5 tries per tick).
  - **Crossfade between images**: `SaverForm` keeps the outgoing bitmap (`fadingOut`) alongside the new one (`current`) and a `Stopwatch`-timed 16ms (~60fps) `Timer` ramps alpha from 0→1 over `FadeMs` (400ms); `OnPaint` draws both, the outgoing one at `1-alpha` via a `ColorMatrix`/`ImageAttributes` alpha blend (`Matrix33 = opacity`), the incoming at `alpha`. The outgoing bitmap is disposed only once the fade completes, not when `Advance()` swaps `current`. First image on a screen shows instantly (no `fadingOut` to blend from). Two things had to move off the UI thread for the fade to actually look smooth instead of an instant cut with extra steps — with 3 monitors sharing one message loop, either one alone stalls `WM_PAINT`/`WM_TIMER` long enough that the fade timer's elapsed time blows past `FadeMs` before the next frame paints: (1) **decoding** (`File.ReadAllBytes` + `Image.FromStream`) happens in `System.Threading.ThreadPool.QueueUserWorkItem`, marshaled back via `BeginInvoke`/`MethodInvoker`; (2) **resampling** — `OnPaint` used to re-run `HighQualityBicubic` scaling on the full-resolution source on every fade frame (twice, for both images, on every monitor). `RenderCover` now does that scaling once, off-thread, into a `ClientSize`-sized bitmap, so each fade frame is just a cheap `DrawImage`/alpha-blit. (`Timer` is ambiguous between `System.Threading` and `System.Windows.Forms` once both are in scope — no `using System.Threading;`; call `System.Threading.ThreadPool` qualified instead.)
  - **Cover-fill, not letterbox**: `RenderCover` scales by `Math.Max(target.Width/src.Width, target.Height/src.Height)` (not `Min`) so the image always fills the whole monitor with no black bars, keeping aspect ratio (no stretch) and cropping whatever overflows past each edge — GDI+ simply doesn't render the parts of the oversized scaled image that fall outside the target-sized bitmap, so no explicit clip is needed.
  - **`/w [folder] [seconds]` windowed debug mode** (headless-testable): small non-topmost windows, no input-exit, auto-exits after ~3 image changes, and logs every pick to `%LOCALAPPDATA%\wallpaperChanger\saver-debug.log`. Launch the `.scr` via `ProcessStartInfo` with `UseShellExecute=$false` (ShellExecute's default `.scr` verb varies; CreateProcess runs any PE regardless of extension).
- **`Build-WallpaperSaver.ps1`** — regenerates `WallpaperSaver.scr` from the embedded C# source. Same PS 5.1 relaunch trick as `Build-WallpaperUI.ps1`, and the source must stay **C# 5** (CodeDom compiler — no `$""`, no `?.`). Compiles to a temp `.exe` then renames (`.scr` is byte-for-byte an `.exe`). References `System.Web.Extensions` for `JavaScriptSerializer` (JSON without dependencies on .NET Framework).
- **`Set-Screensaver.ps1`** — registers/unregisters the saver: `HKCU:\Control Panel\Desktop` values `SCRNSAVE.EXE`/`ScreenSaveActive`/`ScreenSaveTimeOut`/`ScreenSaverIsSecure`, then `SystemParametersInfo(SPI_SETSCREENSAVETIMEOUT/ACTIVE, …, 3)` because the session caches those flags and won't pick up bare registry writes until logoff. Auto-builds the `.scr` if missing; merges `saver-settings.json` (only overwrites fields actually passed); `-Test` launches `/s` immediately; `-Unregister` deletes the `SCRNSAVE.EXE` value (= screensaver "None").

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
