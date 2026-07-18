# Display

Per-monitor control: detach or reattach a single external monitor without
affecting the others.

[← Main README](../README.md)

Windows' own `SC_MONITORPOWER` message (what turns displays off after the
power-timeout) is a broadcast: it blanks every monitor at once, with no way
to target just one. This instead goes over the **CCD (Connecting and
Configuring Displays) API** — the same mechanism Settings → Display →
disconnect uses — to detach a monitor from the desktop entirely rather than
touching its hardware power state directly. It stops sending the monitor a
signal; whether the monitor's own backlight then turns off is up to the
monitor.

## Requirements

- **External monitors only** — a laptop's built-in panel isn't addressed by
  this mechanism.

## Quick start

```powershell
# Which monitor is which (works whether it's currently on or off)?
.\Get-DisplayTopology.ps1

# Detach monitor 1 from the desktop
.\Set-DisplayTopology.ps1 -Monitor 1 -State Off

# Reattach it - restores its previous position if one was captured
.\Set-DisplayTopology.ps1 -Monitor 1 -State On
```

Detaching rearranges the desktop like unplugging would (other monitors may
shift, windows on the detached one move off it). Its desktop position is
captured — keyed by its EDID device path — in
`%LOCALAPPDATA%\wallpaperChanger\display-positions.json` when detached, so
reattaching restores the same placement, provided it was correctly
positioned the last time it was detached (see Notes for the first-run case).

## Scripts

| File | Purpose |
| ---- | ------- |
| `Display.psm1` | CCD topology interop, `Get-DisplayTopology`, `Set-DisplayTopology` |
| `Get-DisplayTopology.ps1` | List known display targets (active or not) and their index |
| `Set-DisplayTopology.ps1` | Detach/reattach a monitor |

## Options

| Parameter | Values |
| --------- | ------ |
| `-Monitor` | Required for both directions — a 0-based index (no `All`, to avoid blacking out every display in one call) |
| `-State` | `On`, `Off` |
| `-Help` | Show usage (`-h` / `--help` also work) |

## Notes

- Monitor indexes here follow the CCD API's own target order — a **separate
  index space** from `Wallpaper\Get-Monitors.ps1`'s `IDesktopWallpaper`
  device-path order. The two aren't guaranteed to line up; always check
  `.\Get-DisplayTopology.ps1` before targeting a `-Monitor` index here.
- **First-time caveat, confirmed empirically:** the first time you detach a
  given monitor, some drivers reject `-State Off` with
  `ERROR_INVALID_PARAMETER` because Windows has never negotiated that
  specific reduced-monitor topology before. If that happens, detach the same
  monitor once via Settings → Display (or Win+P), then reattach it —
  `Set-DisplayTopology.ps1` then keeps working for that monitor going
  forward, since Windows has since cached a valid mode solution for it.
- **Position capture only helps once it's been captured correctly.** The
  very first detach (or one after the monitor was ever mispositioned) has
  nothing good to restore from — Windows picks its own placement, which may
  put the monitor in the wrong spot or even clone it onto another monitor's
  source. Fix the arrangement via Settings → Display, then detach and
  reattach once more; the corrected position is what gets captured and
  reused from then on.
