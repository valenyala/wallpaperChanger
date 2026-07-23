# UI.Screensaver.psm1
# The screensaver row's non-visual logic: building WallpaperSaver.scr on first
# use, querying whether it's the active Windows screensaver, and launching a
# preview. Enable/Disable themselves shell out to Set-Screensaver.ps1 (see
# WallpaperUI.ps1), same as the command line.

function Confirm-SaverBuilt {
    <#
        Builds WallpaperSaver.scr on first use if it doesn't exist yet (in-process:
        the UI already runs under powershell.exe 5.1 via the launcher, so
        Build-WallpaperSaver.ps1 compiles inline with no relaunch/console flash).
        Returns the .scr's path, or $null if the build failed.
    #>
    $scr = Join-Path $PSScriptRoot '..\Screensaver\WallpaperSaver.scr'
    if (-not (Test-Path -LiteralPath $scr)) {
        & (Join-Path $PSScriptRoot '..\Screensaver\Build-WallpaperSaver.ps1') | Out-Null
    }
    if (Test-Path -LiteralPath $scr) { return $scr }
    return $null
}

function Get-ScreensaverState {
    <#
        Whether WallpaperSaver.scr is the currently active Windows screensaver,
        as plain data (IsOn/Text) rather than mutating a WPF control directly.
    #>
    # Normalize to a full path before comparing: $PSScriptRoot is the UI folder,
    # so this path carries a literal '..\' segment, but Set-Screensaver.ps1
    # writes the already-resolved absolute path into the registry - a raw string
    # compare of the two never matches, which made this always report "Off" even
    # right after Enable (confirmed empirically). GetFullPath collapses the '..\'.
    $scr = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\Screensaver\WallpaperSaver.scr'))
    $desk = Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue
    $cur = if ($desk) { $desk.'SCRNSAVE.EXE' } else { $null }
    $curFull = if ($cur) { try { [System.IO.Path]::GetFullPath($cur) } catch { $cur } } else { $null }
    if ($curFull -and ($curFull -ieq $scr)) {
        $mins = [Math]::Round([int]$desk.ScreenSaveTimeOut / 60, 1)
        return [pscustomobject]@{ IsOn = $true; Text = "On (all monitors, after ${mins}m idle)" }
    } elseif ($cur) {
        return [pscustomobject]@{ IsOn = $false; Text = "Off (current: $(Split-Path $cur -Leaf))" }
    }
    return [pscustomobject]@{ IsOn = $false; Text = 'Off' }
}

function Get-ScreensaverConfig {
    <#
        Currently configured timeout (from the registry, seconds) and per-image
        interval (from saver-settings.json, seconds), for prefilling the row's
        pickers. Either field is $null if unset/unreadable.
    #>
    $cfg = [pscustomobject]@{ TimeoutSeconds = $null; IntervalSeconds = $null }
    try {
        $t = [int](Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue).ScreenSaveTimeOut
        if ($t) { $cfg.TimeoutSeconds = $t }
    } catch { }
    try {
        $settingsPath = Join-Path $env:LOCALAPPDATA 'wallpaperChanger\saver-settings.json'
        $ss = Get-Content -LiteralPath $settingsPath -Raw -ErrorAction Stop | ConvertFrom-Json
        $iv = [int]$ss.IntervalSeconds
        if ($iv -ge 1) { $cfg.IntervalSeconds = $iv }
    } catch { }
    return $cfg
}

function Start-ScreensaverPreview {
    <#
        Launches the .scr fullscreen (/s) for a live preview - CreateProcess
        directly via ProcessStartInfo (UseShellExecute=$false), since a .scr's
        ShellExecute "open" verb varies by system but it's just a renamed .exe.
    #>
    param([Parameter(Mandatory)][string] $ScrPath)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ScrPath
    $psi.Arguments = '/s'
    $psi.UseShellExecute = $false
    [void][System.Diagnostics.Process]::Start($psi)
}

Export-ModuleMember -Function Confirm-SaverBuilt, Get-ScreensaverState, Get-ScreensaverConfig, Start-ScreensaverPreview
