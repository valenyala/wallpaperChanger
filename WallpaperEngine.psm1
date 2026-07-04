# WallpaperEngine.psm1
# Core logic shared by the entry-point scripts:
#   - COM interop for per-monitor wallpaper control (IDesktopWallpaper)
#   - interval string parsing ("30m" / "2h" / "1d")
#   - random, no-immediate-repeat image selection with on-disk state

$script:ImageExtensions = @('.jpg', '.jpeg', '.png', '.bmp')
$script:StateDir = Join-Path $env:LOCALAPPDATA 'wallpaperChanger'
$script:StatePath = Join-Path $script:StateDir 'state.json'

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

# --- Interval parsing --------------------------------------------------------

function ConvertTo-Interval {
    <#
        Parses "<number><unit>" into a TimeSpan.
        Units: m/min/minutes, h/hr/hours, d/day/days. A bare number = minutes.
    #>
    param([Parameter(Mandatory)][string] $Interval)

    $m = [regex]::Match($Interval.Trim(), '^(?<n>\d+(?:\.\d+)?)\s*(?<u>[a-zA-Z]*)$')
    if (-not $m.Success) {
        throw "Invalid interval '$Interval'. Use forms like '30m', '2h', '1d'."
    }
    $n = [double]$m.Groups['n'].Value
    switch -Regex ($m.Groups['u'].Value.ToLower()) {
        '^(m|min|mins|minute|minutes|)$' { return [TimeSpan]::FromMinutes($n) }
        '^(h|hr|hrs|hour|hours)$'        { return [TimeSpan]::FromHours($n) }
        '^(d|day|days)$'                 { return [TimeSpan]::FromDays($n) }
        default { throw "Unknown interval unit '$($m.Groups['u'].Value)'." }
    }
}

# --- Image selection with state ---------------------------------------------

function Get-ImageFiles {
    param([Parameter(Mandatory)][string] $FolderPath)
    if (-not (Test-Path -LiteralPath $FolderPath -PathType Container)) {
        throw "Folder not found: $FolderPath"
    }
    $files = Get-ChildItem -LiteralPath $FolderPath -File |
        Where-Object { $script:ImageExtensions -contains $_.Extension.ToLower() }
    if (-not $files) { throw "No images ($($script:ImageExtensions -join ', ')) in $FolderPath" }
    return $files.FullName
}

function Get-State {
    if (Test-Path -LiteralPath $script:StatePath) {
        # An empty or "null" file parses to $null (ConvertFrom-Json doesn't throw
        # on whitespace in PS7), so fall through to the empty-object default.
        try {
            $parsed = Get-Content -LiteralPath $script:StatePath -Raw | ConvertFrom-Json
            if ($null -ne $parsed) { return $parsed }
        } catch { }
    }
    return [pscustomobject]@{}
}

function Save-State {
    param([Parameter(Mandatory)] $State)
    if (-not (Test-Path -LiteralPath $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    $State | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:StatePath
}

function Get-NextWallpaper {
    <#
        Shuffle-bag selection: shuffles every image in the folder into a queue and
        hands out one per call until the queue empties, so each image is shown once
        per cycle. When the bag runs out it rescans the folder and reshuffles. The
        cycle boundary avoids repeating the image shown last, so nothing appears
        twice in a row. The remaining queue + last shown persist to disk per
        monitor+folder, so the cycle survives across separate scheduled-task fires.
    #>
    param(
        [Parameter(Mandatory)][string] $FolderPath,
        [Parameter(Mandatory)][string] $MonitorId
    )
    $images = @(Get-ImageFiles -FolderPath $FolderPath)
    $key = '{0}|{1}' -f $MonitorId, (Resolve-Path -LiteralPath $FolderPath).Path

    $state = Get-State
    $entry = $state.$key
    $queue = @()
    $last  = $null
    if ($entry) {
        if ($entry -is [string]) {
            $last = $entry   # back-compat: old state stored just the last path
        } else {
            $last  = $entry.Last
            $queue = @($entry.Queue)
        }
    }

    # Drop queued files that have since been deleted/renamed on disk.
    $queue = @($queue | Where-Object { $images -contains $_ })

    if ($queue.Count -eq 0) {
        # Bag empty: rescan + reshuffle. Keep the boundary from repeating $last.
        $queue = @($images | Get-Random -Count $images.Count)
        if ($queue.Count -gt 1 -and $queue[0] -eq $last) {
            $swap = Get-Random -Minimum 1 -Maximum $queue.Count
            $queue[0], $queue[$swap] = $queue[$swap], $queue[0]
        }
    }

    $choice = $queue[0]
    $rest   = @($queue | Select-Object -Skip 1)
    $state | Add-Member -NotePropertyName $key -NotePropertyValue ([pscustomobject]@{ Queue = $rest; Last = $choice }) -Force
    Save-State -State $state
    return $choice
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
    #>
    param(
        [Parameter(Mandatory)][string] $FolderPath,
        [string] $Monitor = 'All'
    )
    Initialize-Interop
    foreach ($id in (Get-MonitorId -Monitor $Monitor)) {
        $image = Get-NextWallpaper -FolderPath $FolderPath -MonitorId $id
        [WallpaperEngine.Wallpaper]::Set($id, $image)
        Write-Verbose "Monitor $id -> $image"
    }
}

function Update-WallpaperMap {
    <#
        Sets a different folder per monitor. $Map keys are monitor selectors
        (a 0-based index or 'Primary'); values are folder paths. Each targeted
        monitor gets a freshly selected image from its own folder.
    #>
    param([Parameter(Mandatory)][hashtable] $Map)

    Initialize-Interop
    foreach ($key in $Map.Keys) {
        $folder = $Map[$key]
        foreach ($id in (Get-MonitorId -Monitor "$key")) {
            $image = Get-NextWallpaper -FolderPath $folder -MonitorId $id
            [WallpaperEngine.Wallpaper]::Set($id, $image)
            Write-Verbose "Monitor $key ($id) -> $image"
        }
    }
}

# --- Scheduled-task launch (no console flash) --------------------------------

function New-HiddenLauncher {
    <#
        Writes (once) a tiny VBScript that runs a command line with a fully
        hidden window and returns its path. Scheduled tasks that call
        'powershell.exe -WindowStyle Hidden' directly still flash a console,
        because conhost.exe draws a window before PowerShell can hide it.
        Launching through wscript.exe with window style 0 creates no console
        at all, so nothing flashes on each fire.
    #>
    if (-not (Test-Path -LiteralPath $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    $vbs = Join-Path $script:StateDir 'run-hidden.vbs'
    # Re-quotes each argument so paths with spaces survive, then runs hidden.
    $content = @'
' Auto-generated by WallpaperEngine.psm1 - runs a command with no visible window.
Dim sh, cmd, i
Set sh = CreateObject("WScript.Shell")
cmd = ""
For i = 0 To WScript.Arguments.Count - 1
    If i > 0 Then cmd = cmd & " "
    cmd = cmd & """" & WScript.Arguments(i) & """"
Next
sh.Run cmd, 0, False
'@
    Set-Content -LiteralPath $vbs -Value $content -Encoding ASCII
    return $vbs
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
        [Parameter(Mandatory)][string] $Monitor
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
    $argument = ('"{0}" ' -f $vbs) + (($inner | ForEach-Object { '"{0}"' -f $_ }) -join ' ')
    return New-ScheduledTaskAction -Execute $wscript -Argument $argument
}

Export-ModuleMember -Function ConvertTo-Interval, Update-Wallpaper, Update-WallpaperMap, Get-Monitors, New-WallpaperTaskAction
