# Display.psm1
# CCD (Connecting and Configuring Displays) topology control: detaches or
# reattaches a monitor from the Windows desktop entirely (same mechanism as
# Settings > Display > disconnect). No dependency on Core.psm1 - no folder
# scanning or shuffle-bag state involved here.

# --- Interop -------------------------------------------------------------

$script:InteropSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace DisplayPower {
    // Structurally opaque where we can get away with it (DISPLAYCONFIG_MODE_INFO's
    // union is copied through as raw bytes, only decoded where actually needed -
    // see Topology.SetOff/SetOn) to minimize how much hand-marshaled Windows
    // struct layout has to be exactly right.
    [StructLayout(LayoutKind.Sequential)]
    public struct LUID { public uint LowPart; public int HighPart; }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_RATIONAL { public uint Numerator; public uint Denominator; }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_PATH_SOURCE_INFO {
        public LUID adapterId;
        public uint id;
        public uint modeInfoIdx;
        public uint statusFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_PATH_TARGET_INFO {
        public LUID adapterId;
        public uint id;
        public uint modeInfoIdx;
        public int outputTechnology;
        public int rotation;
        public int scaling;
        public DISPLAYCONFIG_RATIONAL refreshRate;
        public int scanLineOrdering;
        public int targetAvailable;
        public uint statusFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_PATH_INFO {
        public DISPLAYCONFIG_PATH_SOURCE_INFO sourceInfo;
        public DISPLAYCONFIG_PATH_TARGET_INFO targetInfo;
        public uint flags;
    }

    // infoType/id/adapterId are the only fields we ever read; the rest (the
    // native struct's union of target/source-mode/desktop-image data, 48
    // bytes) is passed through unexamined via u0..u5.
    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_MODE_INFO {
        public uint infoType;
        public uint id;
        public LUID adapterId;
        public ulong u0, u1, u2, u3, u4, u5;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_DEVICE_INFO_HEADER {
        public uint type;
        public uint size;
        public LUID adapterId;
        public uint id;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAYCONFIG_TARGET_DEVICE_NAME {
        public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
        public uint flags;
        public int outputTechnology;
        public ushort edidManufactureId;
        public ushort edidProductCodeId;
        public uint connectorInstance;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string monitorFriendlyDeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string monitorDevicePath;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAYCONFIG_SOURCE_DEVICE_NAME {
        public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string viewGdiDeviceName;
    }

    // The trailing DISPLAYCONFIG_TARGET_MODE (video signal/timing info, 48
    // bytes) is opaque here - only width/height are ever read.
    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_TARGET_PREFERRED_MODE {
        public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
        public uint width;
        public uint height;
        public ulong tm0, tm1, tm2, tm3, tm4, tm5;
    }

    public struct DisplayPath {
        public int Index;
        public uint TargetId;
        public bool Active;
        public string GdiDeviceName;
        public string FriendlyName;
        public string DevicePath;
    }

    public static class Topology {
        private const uint QDC_ALL_PATHS = 0x00000001;
        private const uint QDC_ONLY_ACTIVE_PATHS = 0x00000002;
        private const uint SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x00000020;
        private const uint SDC_APPLY = 0x00000080;
        private const uint SDC_ALLOW_CHANGES = 0x00000400;
        private const uint DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME = 1;
        private const uint DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME = 2;
        private const uint DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_PREFERRED_MODE = 3;
        private const uint DISPLAYCONFIG_PATH_ACTIVE = 0x00000001;
        private const uint INVALID_MODE_IDX = 0xFFFFFFFF;

        [DllImport("user32.dll")]
        private static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPathArrayElements, out uint numModeInfoArrayElements);

        [DllImport("user32.dll")]
        private static extern int QueryDisplayConfig(uint flags, ref uint numPathArrayElements, [In, Out] DISPLAYCONFIG_PATH_INFO[] pathArray, ref uint numModeInfoArrayElements, [In, Out] DISPLAYCONFIG_MODE_INFO[] modeInfoArray, IntPtr currentTopologyId);

        [DllImport("user32.dll")]
        private static extern int SetDisplayConfig(uint numPathArrayElements, DISPLAYCONFIG_PATH_INFO[] pathArray, uint numModeInfoArrayElements, DISPLAYCONFIG_MODE_INFO[] modeInfoArray, uint flags);

        [DllImport("user32.dll", EntryPoint = "DisplayConfigGetDeviceInfo")]
        private static extern int DisplayConfigGetDeviceInfoTarget(ref DISPLAYCONFIG_TARGET_DEVICE_NAME requestPacket);

        [DllImport("user32.dll", EntryPoint = "DisplayConfigGetDeviceInfo")]
        private static extern int DisplayConfigGetDeviceInfoSource(ref DISPLAYCONFIG_SOURCE_DEVICE_NAME requestPacket);

        [DllImport("user32.dll", EntryPoint = "DisplayConfigGetDeviceInfo")]
        private static extern int DisplayConfigGetDeviceInfoPreferredMode(ref DISPLAYCONFIG_TARGET_PREFERRED_MODE requestPacket);

        private static void QueryActive(out DISPLAYCONFIG_PATH_INFO[] paths, out DISPLAYCONFIG_MODE_INFO[] modes) {
            uint pathCount, modeCount;
            int err = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out pathCount, out modeCount);
            if (err != 0) throw new InvalidOperationException("GetDisplayConfigBufferSizes failed (error " + err + ").");
            paths = new DISPLAYCONFIG_PATH_INFO[pathCount];
            modes = new DISPLAYCONFIG_MODE_INFO[modeCount];
            err = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
            if (err != 0) throw new InvalidOperationException("QueryDisplayConfig failed (error " + err + ").");
            if (paths.Length != pathCount) Array.Resize(ref paths, (int)pathCount);
            if (modes.Length != modeCount) Array.Resize(ref modes, (int)modeCount);
        }

        private static bool TryGetTargetName(DISPLAYCONFIG_PATH_TARGET_INFO targetInfo, out string friendly, out string devicePath) {
            DISPLAYCONFIG_TARGET_DEVICE_NAME tgt = new DISPLAYCONFIG_TARGET_DEVICE_NAME();
            tgt.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
            tgt.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_TARGET_DEVICE_NAME));
            tgt.header.adapterId = targetInfo.adapterId;
            tgt.header.id = targetInfo.id;
            friendly = "(unknown)";
            devicePath = "";
            if (DisplayConfigGetDeviceInfoTarget(ref tgt) != 0) return false;
            if (!string.IsNullOrEmpty(tgt.monitorFriendlyDeviceName)) friendly = tgt.monitorFriendlyDeviceName;
            devicePath = tgt.monitorDevicePath;
            return !string.IsNullOrEmpty(devicePath);
        }

        private static string GetSourceGdiName(DISPLAYCONFIG_PATH_SOURCE_INFO sourceInfo) {
            DISPLAYCONFIG_SOURCE_DEVICE_NAME src = new DISPLAYCONFIG_SOURCE_DEVICE_NAME();
            src.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
            src.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_SOURCE_DEVICE_NAME));
            src.header.adapterId = sourceInfo.adapterId;
            src.header.id = sourceInfo.id;
            if (DisplayConfigGetDeviceInfoSource(ref src) != 0) return "";
            return src.viewGdiDeviceName;
        }

        // Every real, currently-negotiable display target regardless of
        // active state - QDC_ALL_PATHS also returns a large combinatorial set
        // of phantom source/target slot pairings a driver could theoretically
        // use (seen in practice: 272 rows for 3 real monitors), which are
        // filtered out here via targetAvailable plus a real EDID device path
        // (phantom slots have neither). One representative row per distinct
        // target id is kept, preferring the active one if there is one, so
        // -Monitor addresses the same physical display whether it's currently
        // on or off.
        public static DisplayPath[] EnumerateKnown() {
            uint pathCount, modeCount;
            int err = GetDisplayConfigBufferSizes(QDC_ALL_PATHS, out pathCount, out modeCount);
            if (err != 0) throw new InvalidOperationException("GetDisplayConfigBufferSizes failed (error " + err + ").");
            DISPLAYCONFIG_PATH_INFO[] paths = new DISPLAYCONFIG_PATH_INFO[pathCount];
            DISPLAYCONFIG_MODE_INFO[] modes = new DISPLAYCONFIG_MODE_INFO[modeCount];
            err = QueryDisplayConfig(QDC_ALL_PATHS, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
            if (err != 0) throw new InvalidOperationException("QueryDisplayConfig failed (error " + err + ").");
            if (paths.Length != pathCount) Array.Resize(ref paths, (int)pathCount);

            Dictionary<uint, DISPLAYCONFIG_PATH_INFO> byTarget = new Dictionary<uint, DISPLAYCONFIG_PATH_INFO>();
            for (int i = 0; i < paths.Length; i++) {
                DISPLAYCONFIG_PATH_INFO p = paths[i];
                if (p.targetInfo.targetAvailable == 0) continue;
                uint tid = p.targetInfo.id;
                bool active = (p.flags & DISPLAYCONFIG_PATH_ACTIVE) != 0;
                bool haveActive = byTarget.ContainsKey(tid) && (byTarget[tid].flags & DISPLAYCONFIG_PATH_ACTIVE) != 0;
                if (!byTarget.ContainsKey(tid) || (active && !haveActive)) byTarget[tid] = p;
            }

            List<uint> ids = new List<uint>(byTarget.Keys);
            ids.Sort();

            List<DisplayPath> results = new List<DisplayPath>();
            for (int i = 0; i < ids.Count; i++) {
                DISPLAYCONFIG_PATH_INFO p = byTarget[ids[i]];
                string friendly, devicePath;
                if (!TryGetTargetName(p.targetInfo, out friendly, out devicePath)) continue;

                bool active = (p.flags & DISPLAYCONFIG_PATH_ACTIVE) != 0;
                DisplayPath dp = new DisplayPath();
                dp.Index = results.Count;
                dp.TargetId = ids[i];
                dp.Active = active;
                dp.GdiDeviceName = active ? GetSourceGdiName(p.sourceInfo) : "";
                dp.FriendlyName = friendly;
                dp.DevicePath = devicePath;
                results.Add(dp);
            }
            return results.ToArray();
        }

        // Detaches exactly the targeted active path, leaving every other
        // active path untouched, via SDC_USE_SUPPLIED_DISPLAY_CONFIG with that
        // one path removed from the array (keeping the rest of the active
        // array, and its real mode data, otherwise untouched). Returns the
        // departing path's desktop position (decoded from its source mode)
        // via posX/posY so the caller can persist it and hand it back to
        // SetOn later to restore the same placement.
        //
        // First-time caveat, confirmed empirically: on at least one driver,
        // this fails with ERROR_INVALID_PARAMETER the very first time a given
        // reduced topology (this exact set of monitors, minus this one) is
        // requested from cold - it only starts succeeding after Windows has
        // negotiated that same reduced topology at least once through its own
        // path (Settings > Display, or Win+P). There is no known software-only
        // workaround for that first activation; once it has happened once
        // (by any means), this keeps working for that combination going
        // forward.
        public static bool SetOff(uint targetId, out int posX, out int posY) {
            DISPLAYCONFIG_PATH_INFO[] paths; DISPLAYCONFIG_MODE_INFO[] modes;
            QueryActive(out paths, out modes);
            int dropIdx = -1;
            for (int i = 0; i < paths.Length; i++) {
                if (paths[i].targetInfo.id == targetId) { dropIdx = i; break; }
            }
            if (dropIdx < 0) throw new InvalidOperationException("Target " + targetId + " is not currently active.");

            posX = 0; posY = 0;
            bool havePos = false;
            uint srcModeIdx = paths[dropIdx].sourceInfo.modeInfoIdx;
            if (srcModeIdx != INVALID_MODE_IDX && srcModeIdx < modes.Length) {
                // DISPLAYCONFIG_SOURCE_MODE packed into u0..u2: width|height<<32,
                // pixelFormat|(x<<32), y (see u0/u1/u2 comment on SetOn).
                posX = (int)(modes[srcModeIdx].u1 >> 32);
                posY = (int)(modes[srcModeIdx].u2 & 0xFFFFFFFF);
                havePos = true;
            }

            DISPLAYCONFIG_PATH_INFO[] newPaths = new DISPLAYCONFIG_PATH_INFO[paths.Length - 1];
            int w = 0;
            for (int i = 0; i < paths.Length; i++) {
                if (i == dropIdx) continue;
                newPaths[w++] = paths[i];
            }
            int err = SetDisplayConfig((uint)newPaths.Length, newPaths, (uint)modes.Length, modes, SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            if (err != 0) {
                throw new InvalidOperationException("SetDisplayConfig (detach) failed (error " + err + "). If this exact combination of monitors has never been set before (by this tool or Windows Settings), try detaching this monitor once via Settings > Display first - some drivers require Windows to negotiate a reduced topology once before accepting it from software.");
            }
            return havePos;
        }

        // Reattaches a target by adding it back to the current active path
        // set. Everything is drawn from a SINGLE QDC_ALL_PATHS query so every
        // path's modeInfoIdx refers to the same modeInfoArray instance -
        // mixing indices from two separate QueryDisplayConfig calls (as an
        // earlier version of this method did, combining QDC_ONLY_ACTIVE_PATHS
        // with a second QDC_ALL_PATHS query) is invalid, since each call's
        // mode array is independently indexed.
        //
        // QDC_ALL_PATHS offers several inactive candidate rows per target,
        // one per plausible source assignment. Confirmed empirically: picking
        // the first one blindly can pick a source id that's already driving
        // another active target, which SetDisplayConfig accepts by making
        // this monitor CLONE that other one instead of extending - so
        // candidates are ranked to prefer a source id no active path is
        // already using, and, among those, one whose mode indices are still
        // valid (real historical mode/position data) as a tiebreaker.
        //
        // havePosition/posX/posY (typically SetOff's own output, persisted by
        // the caller across the time the monitor was off) let the caller
        // request an exact desktop position instead of leaving placement to
        // best-mode logic, which picks its own (confirmed empirically: it
        // does not reproduce the monitor's previous position, and can even
        // reuse another active source's coordinates). Width/height/pixel
        // format for the constructed source mode come from the target's own
        // still-valid native mode entry (DISPLAYCONFIG_MODE_INFO_TYPE_TARGET,
        // decoded from its activeSize field) - the target/timing side of a
        // never-before-active candidate row stays valid even when its source
        // side doesn't (confirmed empirically), so this never needs to query
        // DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_PREFERRED_MODE.
        public static void SetOn(uint targetId, bool havePosition, int posX, int posY) {
            uint pathCount, modeCount;
            int err = GetDisplayConfigBufferSizes(QDC_ALL_PATHS, out pathCount, out modeCount);
            if (err != 0) throw new InvalidOperationException("GetDisplayConfigBufferSizes failed (error " + err + ").");
            DISPLAYCONFIG_PATH_INFO[] allPaths = new DISPLAYCONFIG_PATH_INFO[pathCount];
            DISPLAYCONFIG_MODE_INFO[] allModes = new DISPLAYCONFIG_MODE_INFO[modeCount];
            err = QueryDisplayConfig(QDC_ALL_PATHS, ref pathCount, allPaths, ref modeCount, allModes, IntPtr.Zero);
            if (err != 0) throw new InvalidOperationException("QueryDisplayConfig failed (error " + err + ").");
            if (allPaths.Length != pathCount) Array.Resize(ref allPaths, (int)pathCount);

            List<DISPLAYCONFIG_PATH_INFO> activePaths = new List<DISPLAYCONFIG_PATH_INFO>();
            HashSet<uint> activeSources = new HashSet<uint>();
            for (int i = 0; i < allPaths.Length; i++) {
                if ((allPaths[i].flags & DISPLAYCONFIG_PATH_ACTIVE) == 0) continue;
                if (allPaths[i].targetInfo.id == targetId) throw new InvalidOperationException("Target " + targetId + " is already active.");
                activePaths.Add(allPaths[i]);
                activeSources.Add(allPaths[i].sourceInfo.id);
            }

            int best = -1;
            int bestRank = -1;
            for (int i = 0; i < allPaths.Length; i++) {
                DISPLAYCONFIG_PATH_INFO p = allPaths[i];
                if (p.targetInfo.id != targetId || p.targetInfo.targetAvailable == 0) continue;
                bool sourceFree = !activeSources.Contains(p.sourceInfo.id);
                bool hasRealModes = p.sourceInfo.modeInfoIdx != INVALID_MODE_IDX && p.targetInfo.modeInfoIdx != INVALID_MODE_IDX;
                int rank = (sourceFree ? 2 : 0) + (hasRealModes ? 1 : 0);
                if (rank > bestRank) { bestRank = rank; best = i; }
            }
            if (best < 0) throw new InvalidOperationException("Target " + targetId + " was not found among currently available displays (is it still connected?).");

            DISPLAYCONFIG_PATH_INFO newPath = allPaths[best];
            newPath.flags |= DISPLAYCONFIG_PATH_ACTIVE;

            List<DISPLAYCONFIG_MODE_INFO> modesList = new List<DISPLAYCONFIG_MODE_INFO>(allModes);

            if (havePosition) {
                uint width = 0, height = 0;
                if (newPath.targetInfo.modeInfoIdx != INVALID_MODE_IDX && newPath.targetInfo.modeInfoIdx < modesList.Count) {
                    ulong activeSizePacked = modesList[(int)newPath.targetInfo.modeInfoIdx].u3;
                    width = (uint)(activeSizePacked & 0xFFFFFFFF);
                    height = (uint)(activeSizePacked >> 32);
                }
                if (width == 0 || height == 0) {
                    // No candidate row had a usable target mode - ask the
                    // target directly for its native/preferred resolution.
                    DISPLAYCONFIG_TARGET_PREFERRED_MODE pref = new DISPLAYCONFIG_TARGET_PREFERRED_MODE();
                    pref.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_PREFERRED_MODE;
                    pref.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_TARGET_PREFERRED_MODE));
                    pref.header.adapterId = newPath.targetInfo.adapterId;
                    pref.header.id = newPath.targetInfo.id;
                    if (DisplayConfigGetDeviceInfoPreferredMode(ref pref) == 0) {
                        width = pref.width;
                        height = pref.height;
                    }
                }
                if (width == 0 || height == 0) {
                    throw new InvalidOperationException("Target " + targetId + " has no known native resolution to build a source mode from - cannot restore its position automatically.");
                }

                DISPLAYCONFIG_MODE_INFO newSourceMode = new DISPLAYCONFIG_MODE_INFO();
                newSourceMode.infoType = 1; // DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
                newSourceMode.id = newPath.sourceInfo.id;
                newSourceMode.adapterId = newPath.sourceInfo.adapterId;
                const uint DISPLAYCONFIG_PIXELFORMAT_32BPP = 4;
                newSourceMode.u0 = (ulong)width | ((ulong)height << 32);
                newSourceMode.u1 = (ulong)DISPLAYCONFIG_PIXELFORMAT_32BPP | ((ulong)(uint)posX << 32);
                newSourceMode.u2 = (ulong)(uint)posY;

                modesList.Add(newSourceMode);
                newPath.sourceInfo.modeInfoIdx = (uint)(modesList.Count - 1);
                // targetInfo.modeInfoIdx is left as-is - still valid, reused as-is.
            } else if (activeSources.Contains(newPath.sourceInfo.id)) {
                // No independent source was available and no position was
                // requested - falling back to whatever candidate ranked
                // highest means cloning is the only option this driver
                // offers right now.
                newPath.sourceInfo.modeInfoIdx = INVALID_MODE_IDX;
                newPath.targetInfo.modeInfoIdx = INVALID_MODE_IDX;
            }

            DISPLAYCONFIG_PATH_INFO[] newPaths = new DISPLAYCONFIG_PATH_INFO[activePaths.Count + 1];
            for (int i = 0; i < activePaths.Count; i++) newPaths[i] = activePaths[i];
            newPaths[activePaths.Count] = newPath;

            DISPLAYCONFIG_MODE_INFO[] finalModes = modesList.ToArray();
            err = SetDisplayConfig((uint)newPaths.Length, newPaths, (uint)finalModes.Length, finalModes, SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            if (err != 0) throw new InvalidOperationException("SetDisplayConfig (reattach) failed (error " + err + ").");
        }
    }
}
'@

function Initialize-Interop {
    if (-not ('DisplayPower.Topology' -as [type])) {
        Add-Type -TypeDefinition $script:InteropSource -Language CSharp
    }
}

# --- Public entry points ------------------------------------------------

function Get-DisplayTopology {
    <#
        Lists every real, currently-known display target as the CCD
        (Connecting and Configuring Displays) API sees them, active or not:
        Index (use it for Set-DisplayTopology.ps1 -Monitor - the SAME index
        addresses a given physical monitor whether it's currently on or off),
        Active, the GDI device name Windows assigns it while active
        (\\.\DISPLAYn - blank when inactive), its friendly name, and its
        EDID-based device path.

        This is a separate index space from Wallpaper\Get-Monitors.ps1's
        (IDesktopWallpaper order) - the two aren't guaranteed to line up.
    #>
    Initialize-Interop
    $paths = [DisplayPower.Topology]::EnumerateKnown()
    if ($paths.Count -eq 0) { throw 'No display targets reported by QueryDisplayConfig.' }
    foreach ($p in $paths) {
        [pscustomobject]@{
            Index         = $p.Index
            Active        = $p.Active
            GdiDeviceName = $p.GdiDeviceName
            FriendlyName  = $p.FriendlyName
            DevicePath    = $p.DevicePath
        }
    }
}

$script:PositionStatePath = Join-Path $env:LOCALAPPDATA 'wallpaperChanger\display-positions.json'

function Get-DisplayPositions {
    if (-not (Test-Path -LiteralPath $script:PositionStatePath)) { return @{} }
    try {
        $raw = Get-Content -LiteralPath $script:PositionStatePath -Raw | ConvertFrom-Json
        $map = @{}
        foreach ($prop in $raw.PSObject.Properties) { $map[$prop.Name] = $prop.Value }
        return $map
    } catch { return @{} }
}

function Save-DisplayPosition {
    param([Parameter(Mandatory)][string] $DevicePath, [Parameter(Mandatory)][int] $X, [Parameter(Mandatory)][int] $Y)
    $map = Get-DisplayPositions
    $map[$DevicePath] = @{ X = $X; Y = $Y }
    $dir = Split-Path -Parent $script:PositionStatePath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    ($map | ConvertTo-Json) | Set-Content -LiteralPath $script:PositionStatePath
}

function Set-DisplayTopology {
    <#
        Detaches or reattaches a monitor from the Windows desktop entirely
        (the same mechanism as Settings > Display > "Show only on..." /
        disconnect). This is reversible in software PROVIDED this exact
        reduced set of monitors has been negotiated by Windows at least once
        before (see the first-time caveat below).

        -Monitor (a 0-based index from Get-DisplayTopology.ps1 - the same
        index addresses a monitor whether it's currently on or off) is
        required for both -State On and -State Off.

        Detaching rearranges the desktop like unplugging would (other
        monitors may shift, windows on the detached one move off it) - it
        stops sending the monitor a signal, it does not turn its backlight
        off; whether it then sleeps on its own is up to the monitor. Its
        desktop position is captured (keyed by its EDID device path) in
        %LOCALAPPDATA%\wallpaperChanger\display-positions.json so -State On
        can restore the same placement later; if no position was captured yet
        (e.g. the very first time), Windows picks its own placement instead -
        check Settings > Display afterward if that lands in the wrong spot.

        First-time caveat, confirmed empirically: the first time you detach a
        given monitor, some drivers reject -State Off with an error because
        Windows has never negotiated that specific reduced-monitor topology
        before. If that happens, detach the same monitor once via
        Settings > Display (or Win+P), then reattach it - this tool's -State
        Off/On then keeps working for that monitor going forward, since
        Windows has since cached a valid mode solution for it.
    #>
    param(
        [ValidateSet('On', 'Off')][Parameter(Mandatory)][string] $State,
        [Parameter(Mandatory)][int] $Monitor
    )
    Initialize-Interop
    $known = [DisplayPower.Topology]::EnumerateKnown()
    if ($Monitor -lt 0 -or $Monitor -ge $known.Count) {
        throw "Monitor index $Monitor out of range (0..$($known.Count - 1)); $($known.Count) known display target(s)."
    }
    $targetId = $known[$Monitor].TargetId
    $devicePath = $known[$Monitor].DevicePath
    if ($State -eq 'Off') {
        $posX = 0; $posY = 0
        $havePos = [DisplayPower.Topology]::SetOff($targetId, [ref] $posX, [ref] $posY)
        if ($havePos -and $devicePath) {
            Save-DisplayPosition -DevicePath $devicePath -X $posX -Y $posY
            Write-Verbose "Detached monitor $Monitor (target $targetId); saved position $posX,$posY"
        } else {
            Write-Verbose "Detached monitor $Monitor (target $targetId); no position captured"
        }
    } else {
        $positions = Get-DisplayPositions
        if ($devicePath -and $positions.ContainsKey($devicePath)) {
            $saved = $positions[$devicePath]
            [DisplayPower.Topology]::SetOn($targetId, $true, [int]$saved.X, [int]$saved.Y)
            Write-Verbose "Reattached monitor $Monitor (target $targetId) at saved position $($saved.X),$($saved.Y)"
        } else {
            [DisplayPower.Topology]::SetOn($targetId, $false, 0, 0)
            Write-Verbose "Reattached monitor $Monitor (target $targetId); no saved position - check Settings > Display"
        }
    }
}

Export-ModuleMember -Function Get-DisplayTopology, Set-DisplayTopology
