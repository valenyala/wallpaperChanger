# UI.Common.psm1
# WPF helpers shared across WallpaperUI.ps1's feature rows (monitor cards,
# screensaver row, lock screen row): the number+unit time pickers, image
# preview loading, and the raw ui-settings.json read/write. Deliberately has
# no knowledge of any one feature's settings shape - callers pass/receive
# plain hashtables and assemble the feature-specific pieces themselves.

# --- Number + unit time pickers -----------------------------------------------
# Every time input in the UI is an editable number ComboBox plus a unit
# ComboBox, both mouse-selectable. Split-Interval/Join-Interval convert to and
# from the engine's canonical "30m"/"2h"/"1d" strings, so ui-settings.json and
# everything downstream (ConvertTo-Interval, register scripts) stay unchanged.

function New-NumberBox {
    param([string[]] $Presets, [string] $Text, [int] $Width = 48)
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.IsEditable = $true; $cb.Width = $Width; $cb.VerticalContentAlignment = 'Center'
    foreach ($p in $Presets) { [void]$cb.Items.Add($p) }
    $cb.Text = $Text
    return $cb
}

function New-UnitBox {
    param([string[]] $Units, [string] $Selected, [int] $Width = 62)
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Width = $Width; $cb.VerticalContentAlignment = 'Center'
    foreach ($u in $Units) { [void]$cb.Items.Add($u) }
    $cb.SelectedItem = $Selected
    return $cb
}

function Split-Interval {
    # "30m" / "2h" / "1d" (bare number = minutes) -> { Num; Unit } for the pickers.
    param([string] $Text)
    $m = [regex]::Match("$Text".Trim(), '^(?<n>\d+(?:\.\d+)?)\s*(?<u>[a-zA-Z]*)$')
    if (-not $m.Success) { return $null }
    $unit = switch -Regex ($m.Groups['u'].Value.ToLower()) {
        '^(h|hr|hrs|hour|hours)$' { 'hours' }
        '^(d|day|days)$'          { 'days' }
        default                   { 'min' }
    }
    return [pscustomobject]@{ Num = $m.Groups['n'].Value; Unit = $unit }
}

function Join-Interval {
    param([string] $Num, [string] $Unit)
    $suffix = switch ($Unit) { 'hours' { 'h' } 'days' { 'd' } default { 'm' } }
    return "$($Num.Trim())$suffix"
}

# --- Image preview -------------------------------------------------------------

function Set-Preview {
    <#
        Loads Path into a WPF Image control without locking the file or showing
        a stale cached decode of a since-changed file at the same path.
    #>
    param($ImageCtrl, [string] $Path)
    if ($Path -and (Test-Path -LiteralPath $Path)) {
        try {
            $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
            $bmp.BeginInit()
            $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad  # don't lock the file
            # WPF also keeps its own process-wide cache keyed by UriSource, so
            # reloading the same path after the file on disk changed (e.g. a
            # folder was edited, or Refresh reset the rotation) would otherwise
            # silently show the stale decoded bitmap instead of the new one.
            $bmp.CreateOptions = [System.Windows.Media.Imaging.BitmapCreateOptions]::IgnoreImageCache
            $bmp.DecodePixelWidth = 300
            $bmp.UriSource = [Uri]::new($Path)
            $bmp.EndInit()
            $ImageCtrl.Source = $bmp
            return
        } catch { }
    }
    $ImageCtrl.Source = $null
}

# --- Raw settings I/O -----------------------------------------------------------
# ui-settings.json is one flat dict shared by every row: monitor-card entries
# keyed by MonitorId (a \\?\DISPLAY... device path) plus a 'LockScreen' entry
# (a plain string key, so it can never collide with a device path). This module
# only reads/writes that dict; assembling it from each row's live UI state is
# each feature module/the composition shell's job.

$script:SettingsDir  = Join-Path $env:LOCALAPPDATA 'wallpaperChanger'
$script:SettingsPath = Join-Path $script:SettingsDir 'ui-settings.json'

function Get-UISettingsRaw {
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $saved = @{}
            (Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json).PSObject.Properties |
                ForEach-Object { $saved[$_.Name] = $_.Value }
            return $saved
        } catch { }
    }
    return @{}
}

function Save-UISettingsRaw {
    param([Parameter(Mandatory)][hashtable] $Settings)
    try {
        if (-not (Test-Path -LiteralPath $script:SettingsDir)) {
            New-Item -ItemType Directory -Path $script:SettingsDir -Force | Out-Null
        }
        $Settings | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:SettingsPath
    } catch { }
}

Export-ModuleMember -Function New-NumberBox, New-UnitBox, Split-Interval, Join-Interval, Set-Preview, Get-UISettingsRaw, Save-UISettingsRaw
