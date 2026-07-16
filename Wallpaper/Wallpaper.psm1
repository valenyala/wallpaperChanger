# Wallpaper.psm1
# Desktop wallpaper feature: per-monitor COM interop (IDesktopWallpaper) and the
# monitor-targeting/rotation logic built on top of it. Shuffle-bag selection,
# interval parsing, and the hidden-launcher trick live in Core.psm1, which both
# this module and LockScreen.psm1 depend on.

# No -Force here: if a caller already imported Core.psm1 itself (e.g. also for
# ConvertTo-Interval), -Force would tear down that shared module instance's
# global bindings out from under it - a plain Import-Module is idempotent
# against an already-loaded module and still binds Core's exports into this
# module's own scope for Update-Wallpaper etc. to call.
Import-Module (Join-Path $PSScriptRoot '..\Core.psm1')

# --- COM interop -------------------------------------------------------------

# IDesktopWallpaper is IUnknown-based, so methods MUST be declared in exact
# vtable order. We declare only the first four (through the ones we call).
$script:InteropSource = @'
using System;
using System.Runtime.InteropServices;

namespace WallpaperEngine {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IDesktopWallpaper {
        void SetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorID,
                          [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);
        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorID);
        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetMonitorDevicePathAt(uint monitorIndex);
        uint GetMonitorDevicePathCount();
        RECT GetMonitorRECT([MarshalAs(UnmanagedType.LPWStr)] string monitorID);
    }

    // All COM calls are wrapped in C#: PowerShell cannot cast a generic
    // __ComObject to a custom interface, nor invoke IUnknown-only methods on it.
    public static class Wallpaper {
        private static IDesktopWallpaper _com;
        private static IDesktopWallpaper Com {
            get {
                if (_com == null) {
                    Type t = Type.GetTypeFromCLSID(new Guid("C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD"));
                    _com = (IDesktopWallpaper)Activator.CreateInstance(t);
                }
                return _com;
            }
        }
        public static uint MonitorCount() { return Com.GetMonitorDevicePathCount(); }
        public static string MonitorId(uint index) { return Com.GetMonitorDevicePathAt(index); }
        public static void Set(string monitorId, string path) { Com.SetWallpaper(monitorId, path); }
        public static string Get(string monitorId) { return Com.GetWallpaper(monitorId); }
        // Returns { Left, Top, Right, Bottom } in virtual-desktop coordinates.
        public static int[] Rect(string monitorId) {
            RECT r = Com.GetMonitorRECT(monitorId);
            return new int[] { r.Left, r.Top, r.Right, r.Bottom };
        }
    }
}
'@

function Initialize-Interop {
    if (-not ('WallpaperEngine.Wallpaper' -as [type])) {
        Add-Type -TypeDefinition $script:InteropSource -Language CSharp
    }
}

function Get-MonitorId {
    <#
        Resolves a -Monitor value to concrete monitor device-path IDs.
        Accepts "All" (default), "Primary" (index 0), or a 0-based integer index.
        Returns an array of monitor ID strings.
    #>
    param([string] $Monitor = 'All')

    $count = [WallpaperEngine.Wallpaper]::MonitorCount()
    if ($count -eq 0) { throw 'No monitors reported by IDesktopWallpaper.' }

    if ($Monitor -eq 'All') {
        return 0..($count - 1) | ForEach-Object { [WallpaperEngine.Wallpaper]::MonitorId([uint32]$_) }
    }

    $index = if ($Monitor -eq 'Primary') { 0 } else { [int]$Monitor }
    if ($index -lt 0 -or $index -ge $count) {
        throw "Monitor index $index out of range (0..$($count - 1)); $count monitor(s) detected."
    }
    return , [WallpaperEngine.Wallpaper]::MonitorId([uint32]$index)
}

# --- Public entry point ------------------------------------------------------

function Get-Monitors {
    <#
        Lists monitors as seen by IDesktopWallpaper: index (for -Monitor),
        position, resolution, and current wallpaper. The monitor at position
        0,0 is the primary display.
    #>
    Initialize-Interop
    $count = [WallpaperEngine.Wallpaper]::MonitorCount()
    if ($count -eq 0) { throw 'No monitors reported by IDesktopWallpaper.' }
    for ($i = 0; $i -lt $count; $i++) {
        $id = [WallpaperEngine.Wallpaper]::MonitorId([uint32]$i)
        # GetMonitorDevicePathCount counts detached monitors too, but GetMonitorRECT
        # fails for any monitor not part of the current desktop; skip those.
        try   { $r = [WallpaperEngine.Wallpaper]::Rect($id) }
        catch { continue }
        [pscustomobject]@{
            Index      = $i
            Position   = '{0},{1}' -f $r[0], $r[1]
            Resolution = '{0}x{1}' -f ($r[2] - $r[0]), ($r[3] - $r[1])
            Primary    = ($r[0] -eq 0 -and $r[1] -eq 0)
            Wallpaper  = [WallpaperEngine.Wallpaper]::Get($id)
            MonitorId  = $id
        }
    }
}

function Update-Wallpaper {
    <#
        Changes the wallpaper for the target monitor(s) to a freshly selected image.
        When more than one targeted monitor is involved, they split the folder's
        (full, unrestricted) image list instead of each drawing from the whole
        pool - see Get-GroupImages. -GroupMonitors lets a caller that only updates
        one monitor per invocation (e.g. a scheduled task, one process per fire)
        still declare its siblings so the split stays correct; it defaults to
        -Monitor itself, which covers the common single-call case.
    #>
    param(
        [Parameter(Mandatory)][string] $FolderPath,
        [string] $Monitor = 'All',
        [string[]] $GroupMonitors
    )
    Initialize-Interop
    $ids = @(Get-MonitorId -Monitor $Monitor)
    $selectors = if ($GroupMonitors) { @($GroupMonitors) } else { @($Monitor) }
    $siblingIds = @($selectors | ForEach-Object { Get-MonitorId -Monitor $_ } | Select-Object -Unique)
    $images = @(Get-ImageFiles -FolderPath $FolderPath)
    foreach ($id in $ids) {
        $pool = if ($siblingIds.Count -gt 1) {
            Get-GroupImages -Images $images -FolderPath $FolderPath -GroupMonitorIds $siblingIds -MonitorId $id
        } else { $images }
        $image = Get-NextWallpaper -FolderPath $FolderPath -MonitorId $id -Images $pool
        [WallpaperEngine.Wallpaper]::Set($id, $image)
        Write-Verbose "Monitor $id -> $image"
    }
}

function Update-WallpaperMap {
    <#
        Sets a different folder per monitor. $Map keys are monitor selectors
        (a 0-based index or 'Primary'); values are folder paths. Each targeted
        monitor gets a freshly selected image from its own folder; monitors that
        share a folder split its (full) image list instead of each drawing from
        the whole pool - see Get-GroupImages.

        -GroupContext is the full current monitor->folder assignment, used only to
        detect sharing; it defaults to $Map. Pass it explicitly when a caller
        updates one monitor at a time (e.g. independent per-monitor intervals in a
        long-running loop) so folder-sharing is still detected across those calls.
    #>
    param(
        [Parameter(Mandatory)][hashtable] $Map,
        [hashtable] $GroupContext = $Map
    )

    Initialize-Interop
    # Monitor id -> resolved folder, across every selector GroupContext knows
    # about (not just the ones $Map is updating this call).
    $groups = @{}
    foreach ($key in $GroupContext.Keys) {
        $folder = $GroupContext[$key]
        try { $full = (Resolve-Path -LiteralPath $folder).Path } catch { $full = $folder }
        foreach ($id in (Get-MonitorId -Monitor "$key")) {
            if (-not $groups.ContainsKey($full)) { $groups[$full] = [System.Collections.Generic.List[string]]::new() }
            if (-not $groups[$full].Contains($id)) { $groups[$full].Add($id) }
        }
    }

    foreach ($key in $Map.Keys) {
        $folder = $Map[$key]
        try { $full = (Resolve-Path -LiteralPath $folder).Path } catch { $full = $folder }
        $siblingIds = if ($groups.ContainsKey($full)) { @($groups[$full]) } else { @() }
        $images = @(Get-ImageFiles -FolderPath $folder)
        foreach ($id in (Get-MonitorId -Monitor "$key")) {
            $pool = if ($siblingIds.Count -gt 1) {
                Get-GroupImages -Images $images -FolderPath $folder -GroupMonitorIds $siblingIds -MonitorId $id
            } else { $images }
            $image = Get-NextWallpaper -FolderPath $folder -MonitorId $id -Images $pool
            [WallpaperEngine.Wallpaper]::Set($id, $image)
            Write-Verbose "Monitor $key ($id) -> $image"
        }
    }
}

function New-WallpaperTaskAction {
    <#
        Builds a ScheduledTaskAction that runs Set-Wallpaper.ps1 for one target
        via the hidden VBScript launcher, so recurring fires never flash a window.
    #>
    param(
        [Parameter(Mandatory)][string] $PsExe,
        [Parameter(Mandatory)][string] $Script,
        [Parameter(Mandatory)][string] $FolderPath,
        [Parameter(Mandatory)][string] $Monitor,
        [string[]] $GroupMonitors
    )
    $vbs     = New-HiddenLauncher
    $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
    # Everything after the .vbs becomes WScript.Arguments; the launcher re-quotes
    # each item, so we pass the psExe and every flag/value as separate tokens.
    $inner = @(
        $PsExe,
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', $Script,
        '-FolderPath', $FolderPath,
        '-Monitor', $Monitor
    )
    if ($GroupMonitors) { $inner += '-GroupMonitors'; $inner += ($GroupMonitors -join ',') }
    $argument = ('"{0}" ' -f $vbs) + (($inner | ForEach-Object { '"{0}"' -f $_ }) -join ' ')
    return New-ScheduledTaskAction -Execute $wscript -Argument $argument
}

Export-ModuleMember -Function Get-Monitors, Update-Wallpaper, Update-WallpaperMap, New-WallpaperTaskAction
