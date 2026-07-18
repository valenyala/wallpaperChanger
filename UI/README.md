# GUI

A graphical front-end (WPF) covering everything the command line can do —
[wallpaper](../Wallpaper/README.md) rotation, the [lock screen](../LockScreen/README.md),
the [screensaver](../Screensaver/README.md), and per-monitor
[display](../Display/README.md) control — in one window, across four tabs.

[← Main README](../README.md)

**Double-click `WallpaperUI.exe`** in File Explorer to open the UI — no
console window, nothing to type. (Or run `.\WallpaperUI.ps1` from a shell.)

- **Wallpaper tab** — one card per monitor with a live wallpaper preview, a
  **Browse** folder picker, and an interval you set entirely with the mouse
  (a number dropdown plus a min/hours/days dropdown; the number can also be
  typed).
  - **Set Now** — set every included screen once.
  - **Start / Stop Loop** — rotate live in the window, each screen on its own interval.
  - **Register Tasks / Unregister** — create or remove persistent background tasks.
  - **Refresh** — reload the previews.
- **Screensaver tab** — enable/disable the multi-monitor screensaver (same
  per-screen folders as the Wallpaper tab's cards), set its idle timeout and
  per-image seconds, or **Try Now** to launch it instantly.
- **Lock Screen tab** — one shared folder (no per-monitor concept), **Set Now**
  to change it once, or **On Unlock** to advance it every time you unlock
  (prompts for admin rights) / **Disable** to remove that task.
- **Display tab** — one card per known monitor (on or off), each with a
  toggle button to detach or reattach it from the desktop entirely (the same
  thing Settings → Display → disconnect does). **Refresh** picks up a
  hot-plugged/unplugged monitor.

Each monitor's folder, interval, and *Include* choice (Wallpaper tab) are
remembered between sessions. Everything the GUI does is also available on
the command line — see the folder READMEs linked above.

## Runs in the system tray

The window **minimizes (and, by default, closes) to the system tray** and keeps
rotating in the background — the loop doesn't stop just because the window is
out of sight. Right-click the tray icon to **Open**, **Start / Stop Loop**, or
**Exit** (Exit always actually quits), or double-click it to open the window.

Check **"Close button (X) exits the app instead of minimizing to tray"**
(below the subtitle) to make the window's close button quit the app outright
instead — minimizing still always goes to the tray either way. Remembered
between sessions.

## Start it with Windows (optional)

Launch straight into the tray and auto-start rotation (for every screen with a
saved folder and *Include* checked):

```powershell
.\WallpaperUI.exe -Minimized      # or:  .\WallpaperUI.ps1 -Minimized
```

To run it at login, press <kbd>Win</kbd>+<kbd>R</kbd>, type `shell:startup`, and drop
a shortcut to `WallpaperUI.exe` there with `-Minimized` added to the target.

`WallpaperUI.exe` is a tiny launcher that just runs `WallpaperUI.ps1` from the same
folder — keep them together. Rebuild it with `.\Build-WallpaperUI.ps1` only if you
change the launcher itself; editing the UI script needs no rebuild.

## Scripts

| File | Purpose |
| ---- | ------- |
| `WallpaperUI.ps1` | Graphical front-end (WPF) for everything above |
| `WallpaperUI.exe` | Double-clickable, no-console launcher for `WallpaperUI.ps1` |
| `Build-WallpaperUI.ps1` | Rebuild `WallpaperUI.exe` (only if the launcher changes) |
| `UI.Common.psm1` | UI helpers shared by every row: time pickers, image preview, settings I/O |
| `UI.Wallpaper.psm1` | UI logic for the Wallpaper tab's monitor-cards grid |
| `UI.LockScreen.psm1` | UI logic for the Lock Screen tab |
| `UI.Screensaver.psm1` | UI logic for the Screensaver tab |
| `UI.Display.psm1` | UI logic for the Display tab |
