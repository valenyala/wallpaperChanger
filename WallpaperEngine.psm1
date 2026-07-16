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

function Reset-WallpaperState {
    <#
        Clears persisted shuffle-bag state (the on-disk queue + last-shown image
        per monitor+folder) so the next Get-NextWallpaper call for that key
        rescans and reshuffles from scratch instead of continuing a stale cycle -
        e.g. one that still queues paths for images since deleted, or hasn't
        picked up ones since added. With no filter, clears every monitor's state;
        -MonitorId restricts the reset to specific monitor ids.
    #>
    param([string[]] $MonitorId)

    if (-not $MonitorId) {
        Save-State -State ([pscustomobject]@{})
        return
    }
    $state = Get-State
    $kept = [pscustomobject]@{}
    foreach ($prop in $state.PSObject.Properties) {
        $ownerId = $prop.Name.Split('|')[0]
        if ($MonitorId -notcontains $ownerId) {
            $kept | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
        }
    }
    Save-State -State $kept
}

function Get-StableHash {
    <#
        A tiny FNV-1a string hash, used only to seed Get-GroupImages' shuffle.
        [string]::GetHashCode() is randomized per process on modern .NET (a DoS
        mitigation), so it can't be used to get separate scheduled-task processes
        to agree on the same "random" split - this hash is deliberately stable.
    #>
    param([Parameter(Mandatory)][string] $Text)
    # 0xFFFFFFFF is parsed as Int32 -1 by PowerShell's literal-type inference, so
    # [uint32]0xFFFFFFFF throws an overflow - use [uint32]::MaxValue instead.
    $hash = [uint32]2166136261
    foreach ($ch in $Text.ToCharArray()) {
        $hash = ($hash -bxor [uint32][int]$ch)
        $hash = ($hash * [uint32]16777619) -band [uint32]::MaxValue
    }
    return $hash
}

function Get-GroupImages {
    <#
        When two or more monitors share the same folder, each independently
        drawing from the full image set means they can show duplicates and the
        rotation feels less varied than the folder actually offers. This splits
        the full (never truncated) image list into as many slices as there are
        monitors in the group and returns just this monitor's slice.

        The split is seeded from the folder path (via Get-StableHash) rather than
        process randomness, so every caller - including a separate scheduled-task
        process per monitor - computes the identical partition without needing to
        coordinate live. Falls back to the full image list if this monitor isn't
        in the group or there aren't enough images to give everyone a slice.
    #>
    param(
        [Parameter(Mandatory)][string[]] $Images,
        [Parameter(Mandatory)][string] $FolderPath,
        [Parameter(Mandatory)][string[]] $GroupMonitorIds,
        [Parameter(Mandatory)][string] $MonitorId
    )
    $ids = @($GroupMonitorIds | Sort-Object -Unique)
    if ($ids.Count -le 1 -or $Images.Count -lt $ids.Count) { return $Images }
    $myIndex = [array]::IndexOf($ids, $MonitorId)
    if ($myIndex -lt 0) { return $Images }

    $seedText = (Resolve-Path -LiteralPath $FolderPath).Path.ToLowerInvariant()
    # Get-StableHash's range exceeds Int32.MaxValue about half the time; fold it
    # down before the [int] cast System.Random's constructor requires.
    $seed = (Get-StableHash -Text $seedText) % [uint32]2147483647
    $rng = [System.Random]::new([int]$seed)
    $shuffled = [System.Collections.Generic.List[string]]::new([string[]]$Images)
    for ($i = $shuffled.Count - 1; $i -gt 0; $i--) {
        $j = $rng.Next($i + 1)
        $tmp = $shuffled[$i]; $shuffled[$i] = $shuffled[$j]; $shuffled[$j] = $tmp
    }

    $groupSize = $ids.Count
    $mine = for ($i = 0; $i -lt $shuffled.Count; $i++) {
        if (($i % $groupSize) -eq $myIndex) { $shuffled[$i] }
    }
    return @($mine)
}

function Get-NextWallpaper {
    <#
        Shuffle-bag selection: shuffles every image in the folder (or, when -Images
        is given, that pre-split slice of it) into a queue and hands out one per
        call until the queue empties, so each image is shown once per cycle. When
        the bag runs out it rescans/reshuffles. The cycle boundary avoids repeating
        the image shown last, so nothing appears twice in a row. The remaining
        queue + last shown persist to disk per monitor+folder, so the cycle
        survives across separate scheduled-task fires.
    #>
    param(
        [Parameter(Mandatory)][string] $FolderPath,
        [Parameter(Mandatory)][string] $MonitorId,
        [string[]] $Images
    )
    $images = if ($PSBoundParameters.ContainsKey('Images')) { @($Images) } else { @(Get-ImageFiles -FolderPath $FolderPath) }
    if (-not $images) { throw "No images ($($script:ImageExtensions -join ', ')) in $FolderPath" }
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

# --- Lock screen --------------------------------------------------------------

# Windows.System.UserProfile.LockScreen.SetImageFileAsync is a WinRT API, but -
# unlike most WinRT surfaces - it's part of the "Desktop Extension SDK" and is
# explicitly callable from a plain classic-desktop process: no package identity,
# manifest, or capability declaration needed, and no admin/SYSTEM privilege
# either (it runs as whatever the interactive user is). It IS documented as
# unsupported from a 32-bit host on a 64-bit OS, so that combination is rejected
# up front with a clear error instead of a cryptic COM failure. There's no
# per-monitor or slideshow API for the lock screen - only ever one static image
# - so this reuses Get-NextWallpaper's shuffle-bag under the fixed pseudo
# monitor id 'LockScreen', giving it its own persisted cycle independent of any
# monitor's wallpaper rotation.
function Initialize-LockScreenInterop {
    if ($script:LockScreenInteropReady) { return }
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        throw 'Setting the lock screen image is not supported from a 32-bit PowerShell host on a 64-bit OS. Run this from 64-bit powershell.exe.'
    }
    if ($PSVersionTable.PSEdition -eq 'Core') {
        # The `[Type, Assembly, ContentType=WindowsRuntime]` literal below is a
        # Windows PowerShell (.NET Framework) parser feature; PowerShell 7 (Core)
        # doesn't support it at all ("Unable to find type"), not just at runtime.
        throw 'Setting the lock screen image requires Windows PowerShell 5.1 (not PowerShell 7/Core). Run Set-LockScreen.ps1, which relaunches itself under powershell.exe automatically.'
    }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
    [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime] | Out-Null
    # PowerShell can't `await` a WinRT IAsyncOperation/IAsyncAction directly;
    # WindowsRuntimeSystemExtensions.AsTask(...) projects it to a .NET Task we
    # can Wait() on. Reflection is needed only to pick the right overload/close
    # the generic - the call itself is a normal (blocking) Task.Wait().
    $script:LockScreenAsTaskOfT = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    $script:LockScreenAsTaskAction = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction'
    })[0]
    $script:LockScreenInteropReady = $true
}

function Wait-WinRtOperation {
    param($Operation, [Parameter(Mandatory)][type] $ResultType)
    $task = $script:LockScreenAsTaskOfT.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    $task.Wait(-1) | Out-Null
    return $task.Result
}

function Wait-WinRtAction {
    param($Action)
    $task = $script:LockScreenAsTaskAction.Invoke($null, @($Action))
    $task.Wait(-1) | Out-Null
}

function Set-LockScreenImage {
    <#
        Sets the Windows lock screen background to a single image.
    #>
    param([Parameter(Mandatory)][string] $ImagePath)
    Initialize-LockScreenInterop
    $full = (Resolve-Path -LiteralPath $ImagePath).Path
    $file = Wait-WinRtOperation -Operation ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) -ResultType ([Windows.Storage.StorageFile])
    Wait-WinRtAction -Action ([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($file))
}

function Update-LockScreen {
    <#
        Picks the next image from FolderPath via the same shuffle-bag cycle
        Get-NextWallpaper uses for monitor wallpaper (under the fixed pseudo
        monitor id 'LockScreen', so it never repeats an image back-to-back and
        cycles through every image before repeating, independent of any
        monitor's own rotation) and sets it as the lock screen image.
    #>
    param([Parameter(Mandatory)][string] $FolderPath)
    $image = Get-NextWallpaper -FolderPath $FolderPath -MonitorId 'LockScreen'
    Set-LockScreenImage -ImagePath $image
    Write-Verbose "LockScreen -> $image"
    return $image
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

function New-LockScreenTaskAction {
    <#
        Builds a ScheduledTaskAction that runs Set-LockScreen.ps1 for one folder
        via the hidden VBScript launcher, so recurring fires never flash a window.
        Always targets Windows PowerShell 5.1 (System32\WindowsPowerShell\v1.0)
        directly, regardless of which host registers the task, since the WinRT
        LockScreen API requires it - see Initialize-LockScreenInterop. This skips
        Set-LockScreen.ps1's own pwsh-relaunch hop on every single unlock fire.
    #>
    param(
        [Parameter(Mandatory)][string] $Script,
        [Parameter(Mandatory)][string] $FolderPath
    )
    $vbs     = New-HiddenLauncher
    $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
    $psExe   = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $inner = @(
        $psExe,
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', $Script,
        '-FolderPath', $FolderPath
    )
    $argument = ('"{0}" ' -f $vbs) + (($inner | ForEach-Object { '"{0}"' -f $_ }) -join ' ')
    return New-ScheduledTaskAction -Execute $wscript -Argument $argument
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

Export-ModuleMember -Function ConvertTo-Interval, Update-Wallpaper, Update-WallpaperMap, Get-Monitors, New-WallpaperTaskAction, Reset-WallpaperState, Set-LockScreenImage, Update-LockScreen, New-LockScreenTaskAction
