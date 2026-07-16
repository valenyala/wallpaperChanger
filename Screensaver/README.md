# Screensaver: slideshow on every monitor

Windows' built-in Photos screensaver only plays on one display and leaves the
rest black. `WallpaperSaver.scr` opens a fullscreen slideshow on **every**
monitor, and each monitor uses the folder you saved for it in the Wallpaper UI
(so your wallpaper folders and screensaver folders stay in sync automatically).

[← Main README](../README.md) · See also: [GUI](../UI/README.md)

## Usage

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

## Scripts

| File | Purpose |
| ---- | ------- |
| `WallpaperSaver.scr` | Screensaver: fullscreen slideshow on every monitor |
| `Set-Screensaver.ps1` | Register/remove `WallpaperSaver.scr` as the Windows screensaver |
| `Build-WallpaperSaver.ps1` | Rebuild `WallpaperSaver.scr` from its C# source (only needed if you change the source) |

## Options

| Parameter | Values |
| --------- | ------ |
| `-Timeout` | Idle time before it starts: `10m`, `1h`... (min 1 minute). Omit to keep the current Windows setting. |
| `-IntervalSeconds` | Seconds each image stays on screen |
| `-DefaultFolder` | Fallback image folder for monitors with no folder saved in the UI |
| `-RequirePassword` | Show the logon screen on resume |
| `-Test` | Launch the screensaver immediately after registering |
| `-Unregister` | Set the Windows screensaver back to (None) |
| `-Help` | Show usage (`-h` / `--help` also work) |
