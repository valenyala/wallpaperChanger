#Requires -Version 5.1
<#
.SYNOPSIS
    WPF front-end for the wallpaper engine: pick a folder and interval per monitor,
    set once, run a live rotation loop, or register/remove background scheduled tasks.
.EXAMPLE
    .\WallpaperUI.ps1
#>
[CmdletBinding()]
param(
    [switch] $Minimized,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) {
    @'
WallpaperUI.ps1 - graphical front-end for the wallpaper engine.

Shows one card per monitor with a live wallpaper preview, a folder picker, and an
interval. Buttons:
    Set Now          set every included screen once, right now
    Start / Stop     run a live rotation loop (per-monitor intervals) in this window
    Register Tasks   create persistent background scheduled tasks (survive reboots)
    Unregister       remove those tasks
    Refresh          reload the current wallpaper previews

Screensaver row: enable/disable WallpaperSaver.scr (slideshow on every monitor,
same per-screen folders as the cards), set its idle timeout and per-image
seconds, or launch it immediately with Try Now.

Lock Screen row: set the lock screen image once (Set Now), or advance it
automatically on every unlock (On Unlock / Disable - registering that task
prompts for admin rights). One shared folder; the lock screen has no
per-monitor concept.

The window minimizes (and closes) to the system tray and keeps rotating in the
background; right-click the tray icon to open it again or Exit.

USAGE
    .\WallpaperUI.ps1
    .\WallpaperUI.ps1 -Minimized   # start hidden in the tray and auto-run the loop
                                    # (for any screen with a saved folder + Include)
'@
    return
}

# WPF needs an STA thread; relaunch in STA if we were started in MTA.
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    $exe = (Get-Process -Id $PID).Path
    Start-Process $exe -ArgumentList @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force
# Load the interop type directly so we can read back each monitor's current wallpaper.
if (-not ('WallpaperEngine.Wallpaper' -as [type])) {
    Add-Type -TypeDefinition (Get-Module WallpaperEngine).Invoke({ $script:InteropSource }) -Language CSharp
}

# --- Window shell ------------------------------------------------------------

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Wallpaper Changer" Height="710" Width="920"
        WindowStartupLocation="CenterScreen" Background="#FF2B2B2B">
  <DockPanel Margin="12">
    <TextBlock DockPanel.Dock="Top" Text="Wallpaper Changer" FontSize="22" FontWeight="Bold"
               Foreground="White" Margin="0,0,0,4"/>
    <TextBlock DockPanel.Dock="Top" Foreground="#FFB0B0B0" Margin="0,0,0,10"
               Text="Choose a folder and interval per screen, then set once, run a live loop, or register background tasks."/>
    <Border DockPanel.Dock="Bottom" Background="#FF1E1E1E" CornerRadius="4" Padding="8,5" Margin="0,10,0,0">
      <TextBlock x:Name="Status" Foreground="#FF7EC699" Text="Ready."/>
    </Border>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,8,0,0">
      <TextBlock Text="Screensaver:" Foreground="White" FontWeight="Bold" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <TextBlock Text="start after" Foreground="#FFB0B0B0" VerticalAlignment="Center" Margin="0,0,4,0"/>
      <ComboBox x:Name="SaverTimeoutNum" IsEditable="True" Width="48" VerticalContentAlignment="Center"/>
      <ComboBox x:Name="SaverTimeoutUnit" Width="62" Margin="4,0,0,0" VerticalContentAlignment="Center"/>
      <TextBlock Text="idle, image every" Foreground="#FFB0B0B0" VerticalAlignment="Center" Margin="6,0,4,0"/>
      <ComboBox x:Name="SaverIntervalNum" IsEditable="True" Width="48" VerticalContentAlignment="Center"/>
      <ComboBox x:Name="SaverIntervalUnit" Width="58" Margin="4,0,10,0" VerticalContentAlignment="Center"/>
      <Button x:Name="BtnSaverEnable" Content="Enable" Width="80" Height="26" Margin="0,0,8,0"/>
      <Button x:Name="BtnSaverTest" Content="Try Now" Width="80" Height="26" Margin="0,0,8,0"/>
      <Button x:Name="BtnSaverDisable" Content="Disable" Width="80" Height="26"/>
      <TextBlock x:Name="SaverState" Foreground="#FFB0B0B0" VerticalAlignment="Center" Margin="12,0,0,0"/>
    </StackPanel>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,8,0,0">
      <TextBlock Text="Lock Screen:" Foreground="White" FontWeight="Bold" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <TextBox x:Name="LockScreenFolder" Width="220" VerticalContentAlignment="Center" Margin="0,0,6,0"/>
      <Button x:Name="BtnLockScreenBrowse" Content="Browse..." Width="70" Height="26" Margin="0,0,10,0"/>
      <Button x:Name="BtnLockScreenSet" Content="Set Now" Width="80" Height="26" Margin="0,0,8,0"/>
      <Button x:Name="BtnLockScreenEnable" Content="On Unlock" Width="90" Height="26" Margin="0,0,8,0"/>
      <Button x:Name="BtnLockScreenDisable" Content="Disable" Width="80" Height="26"/>
      <TextBlock x:Name="LockScreenState" Foreground="#FFB0B0B0" VerticalAlignment="Center" Margin="12,0,0,0"/>
    </StackPanel>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0">
      <Button x:Name="BtnSet" Content="Set Now" Width="90" Height="30" Margin="0,0,8,0"/>
      <Button x:Name="BtnStart" Content="Start Loop" Width="90" Height="30" Margin="0,0,8,0"/>
      <Button x:Name="BtnStop" Content="Stop Loop" Width="90" Height="30" Margin="0,0,8,0" IsEnabled="False"/>
      <Border Width="1" Background="#FF555555" Margin="6,2"/>
      <Button x:Name="BtnRegister" Content="Register Tasks" Width="110" Height="30" Margin="8,0,8,0"/>
      <Button x:Name="BtnUnregister" Content="Unregister" Width="90" Height="30" Margin="0,0,8,0"/>
      <Border Width="1" Background="#FF555555" Margin="6,2"/>
      <Button x:Name="BtnRefresh" Content="Refresh" Width="80" Height="30" Margin="8,0,0,0"/>
    </StackPanel>
    <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
      <WrapPanel x:Name="Cards"/>
    </ScrollViewer>
  </DockPanel>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$cards        = $window.FindName('Cards')
$status       = $window.FindName('Status')
$btnSet       = $window.FindName('BtnSet')
$btnStart     = $window.FindName('BtnStart')
$btnStop      = $window.FindName('BtnStop')
$btnRegister  = $window.FindName('BtnRegister')
$btnUnregister= $window.FindName('BtnUnregister')
$btnRefresh   = $window.FindName('BtnRefresh')
$saverTimeoutNum  = $window.FindName('SaverTimeoutNum')
$saverTimeoutUnit = $window.FindName('SaverTimeoutUnit')
$saverIntervalNum = $window.FindName('SaverIntervalNum')
$saverIntervalUnit= $window.FindName('SaverIntervalUnit')
$btnSaverEnable  = $window.FindName('BtnSaverEnable')
$btnSaverTest    = $window.FindName('BtnSaverTest')
$btnSaverDisable = $window.FindName('BtnSaverDisable')
$saverState      = $window.FindName('SaverState')
$lockScreenFolder      = $window.FindName('LockScreenFolder')
$btnLockScreenBrowse   = $window.FindName('BtnLockScreenBrowse')
$btnLockScreenSet      = $window.FindName('BtnLockScreenSet')
$btnLockScreenEnable   = $window.FindName('BtnLockScreenEnable')
$btnLockScreenDisable  = $window.FindName('BtnLockScreenDisable')
$lockScreenState       = $window.FindName('LockScreenState')

$script:rows = @()
$script:schedule = $null

# --- Helpers -----------------------------------------------------------------

function Set-Status([string] $Text, [string] $Color = '#FF7EC699') {
    $status.Text = $Text
    $status.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
}

function Set-Preview($ImageCtrl, [string] $Path) {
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

function Update-RowPreview($Row) {
    $current = [WallpaperEngine.Wallpaper]::Get($Row.MonitorId)
    Set-Preview $Row.Image $current
    $Row.Current.Text = if ($current) { "Now: " + (Split-Path $current -Leaf) } else { "Now: (none)" }
}

function Get-IncludedMap {
    $map = @{}
    foreach ($r in $script:rows) {
        if ($r.Include.IsChecked -and $r.Folder.Text.Trim()) { $map[$r.Index] = $r.Folder.Text.Trim() }
    }
    return $map
}

# --- Number + unit time pickers -----------------------------------------------
# Every time input is an editable number ComboBox plus a unit ComboBox, both
# mouse-selectable. They serialize back to the engine's canonical "30m"/"2h"/"1d"
# strings, so ui-settings.json and everything downstream stay unchanged.

function New-NumberBox([string[]] $Presets, [string] $Text, [int] $Width = 48) {
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.IsEditable = $true; $cb.Width = $Width; $cb.VerticalContentAlignment = 'Center'
    foreach ($p in $Presets) { [void]$cb.Items.Add($p) }
    $cb.Text = $Text
    return $cb
}

function New-UnitBox([string[]] $Units, [string] $Selected, [int] $Width = 62) {
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Width = $Width; $cb.VerticalContentAlignment = 'Center'
    foreach ($u in $Units) { [void]$cb.Items.Add($u) }
    $cb.SelectedItem = $Selected
    return $cb
}

function Split-Interval([string] $Text) {
    # "30m" / "2h" / "1d" (bare number = minutes) -> { Num; Unit } for the pickers.
    $m = [regex]::Match("$Text".Trim(), '^(?<n>\d+(?:\.\d+)?)\s*(?<u>[a-zA-Z]*)$')
    if (-not $m.Success) { return $null }
    $unit = switch -Regex ($m.Groups['u'].Value.ToLower()) {
        '^(h|hr|hrs|hour|hours)$' { 'hours' }
        '^(d|day|days)$'          { 'days' }
        default                   { 'min' }
    }
    return [pscustomobject]@{ Num = $m.Groups['n'].Value; Unit = $unit }
}

function Join-Interval([string] $Num, [string] $Unit) {
    $suffix = switch ($Unit) { 'hours' { 'h' } 'days' { 'd' } default { 'm' } }
    return "$($Num.Trim())$suffix"
}

function Get-RowInterval($Row) {
    return Join-Interval $Row.IntervalNum.Text $Row.IntervalUnit.SelectedItem
}

function Save-UISettingsDeferred {
    # ComboBox SelectionChanged fires before .Text syncs; save after the event settles.
    $window.Dispatcher.BeginInvoke([action]{ Save-UISettings }) | Out-Null
}

# --- Per-monitor settings persistence ----------------------------------------
# Remembers each screen's folder/interval/include across sessions, keyed by the
# stable MonitorId (device path) rather than index, which can shift.

$script:SettingsDir  = Join-Path $env:LOCALAPPDATA 'wallpaperChanger'
$script:SettingsPath = Join-Path $script:SettingsDir 'ui-settings.json'

function Get-UISettings {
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

function Save-UISettings {
    if (-not $script:rows) { return }
    $out = @{}
    foreach ($r in $script:rows) {
        $out[$r.MonitorId] = [pscustomobject]@{
            Folder   = $r.Folder.Text.Trim()
            Interval = (Get-RowInterval $r)
            Include  = [bool] $r.Include.IsChecked
        }
    }
    # 'LockScreen' is a plain string key alongside the MonitorId (device-path)
    # keys above - device paths always start with \\?\DISPLAY, so it can't collide.
    $out['LockScreen'] = [pscustomobject]@{ Folder = $lockScreenFolder.Text.Trim() }
    try {
        if (-not (Test-Path -LiteralPath $script:SettingsDir)) {
            New-Item -ItemType Directory -Path $script:SettingsDir -Force | Out-Null
        }
        $out | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:SettingsPath
    } catch { }
}

$script:settings = Get-UISettings

# --- Build one card per monitor ---------------------------------------------
# A function (not just a startup loop) so Refresh can rescan and rebuild it
# after monitors are plugged/unplugged, not just at launch.

function Build-MonitorCards {
    $cards.Children.Clear()
    $script:rows = @()

    foreach ($mon in (Get-Monitors)) {
        $border = New-Object System.Windows.Controls.Border
        $border.Background = '#FF3C3C3C'; $border.CornerRadius = 6
        $border.Margin = '0,0,12,12'; $border.Padding = 10; $border.Width = 288

        $panel = New-Object System.Windows.Controls.StackPanel

        $header = New-Object System.Windows.Controls.TextBlock
        $header.Text = "Monitor $($mon.Index)  -  $($mon.Resolution)$(if ($mon.Primary) { '  (Primary)' })"
        $header.Foreground = 'White'; $header.FontWeight = 'Bold'; $header.Margin = '0,0,0,6'
        $panel.Children.Add($header) | Out-Null

        $imgBorder = New-Object System.Windows.Controls.Border
        $imgBorder.Height = 150; $imgBorder.Background = '#FF1E1E1E'; $imgBorder.CornerRadius = 4
        $img = New-Object System.Windows.Controls.Image
        $img.Stretch = 'Uniform'; $img.Margin = 2
        $imgBorder.Child = $img
        $panel.Children.Add($imgBorder) | Out-Null

        $current = New-Object System.Windows.Controls.TextBlock
        $current.Foreground = '#FFB0B0B0'; $current.FontSize = 11; $current.Margin = '0,4,0,6'
        $current.TextTrimming = 'CharacterEllipsis'
        $panel.Children.Add($current) | Out-Null

        # folder row
        $folderRow = New-Object System.Windows.Controls.DockPanel
        $folderRow.Margin = '0,0,0,6'; $folderRow.LastChildFill = $true
        $browse = New-Object System.Windows.Controls.Button
        $browse.Content = 'Browse...'; $browse.Width = 70; $browse.Margin = '6,0,0,0'
        [System.Windows.Controls.DockPanel]::SetDock($browse, 'Right')
        $folder = New-Object System.Windows.Controls.TextBox
        $folder.VerticalContentAlignment = 'Center'
        $folderRow.Children.Add($browse) | Out-Null
        $folderRow.Children.Add($folder) | Out-Null
        $panel.Children.Add($folderRow) | Out-Null

        # interval + include row
        $optRow = New-Object System.Windows.Controls.DockPanel
        $optRow.LastChildFill = $false
        $include = New-Object System.Windows.Controls.CheckBox
        $include.Content = 'Include'; $include.Foreground = 'White'; $include.IsChecked = $true
        $include.VerticalAlignment = 'Center'
        [System.Windows.Controls.DockPanel]::SetDock($include, 'Left')
        $ivLabel = New-Object System.Windows.Controls.TextBlock
        $ivLabel.Text = 'Interval:'; $ivLabel.Foreground = 'White'; $ivLabel.VerticalAlignment = 'Center'
        $ivLabel.Margin = '0,0,6,0'
        [System.Windows.Controls.DockPanel]::SetDock($ivLabel, 'Right')
        $ivUnit = New-UnitBox @('min', 'hours', 'days') 'min'
        [System.Windows.Controls.DockPanel]::SetDock($ivUnit, 'Right')
        $ivNum = New-NumberBox @('1', '5', '10', '15', '30', '45', '60') '30'
        $ivNum.Margin = '0,0,4,0'
        [System.Windows.Controls.DockPanel]::SetDock($ivNum, 'Right')
        $optRow.Children.Add($include) | Out-Null
        $optRow.Children.Add($ivUnit) | Out-Null   # docked right-most
        $optRow.Children.Add($ivNum) | Out-Null
        $optRow.Children.Add($ivLabel) | Out-Null
        $panel.Children.Add($optRow) | Out-Null

        $border.Child = $panel
        $cards.Children.Add($border) | Out-Null

        # Restore this monitor's saved folder/interval/include, if any.
        $saved = $script:settings[$mon.MonitorId]
        if ($saved) {
            if ($saved.Folder)                   { $folder.Text = $saved.Folder }
            $parsed = Split-Interval $saved.Interval
            if ($parsed) { $ivNum.Text = $parsed.Num; $ivUnit.SelectedItem = $parsed.Unit }
            if ($null -ne $saved.Include)        { $include.IsChecked = [bool] $saved.Include }
        }

        $row = [pscustomobject]@{
            Index = $mon.Index; MonitorId = $mon.MonitorId
            Folder = $folder; IntervalNum = $ivNum; IntervalUnit = $ivUnit; Include = $include
            Image = $img; Current = $current
        }
        $browse.Tag = $folder
        $browse.Add_Click({
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            if ($this.Tag.Text.Trim()) { $dlg.SelectedPath = $this.Tag.Text.Trim() }
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $this.Tag.Text = $dlg.SelectedPath; Save-UISettings }
        })
        # Persist edits as they happen so nothing is lost even without a clean close.
        $folder.Add_LostFocus({ Save-UISettings })
        $ivNum.Add_LostFocus({ Save-UISettings })
        $ivNum.Add_SelectionChanged({ Save-UISettingsDeferred })
        $ivUnit.Add_SelectionChanged({ Save-UISettingsDeferred })
        $include.Add_Checked({ Save-UISettings })
        $include.Add_Unchecked({ Save-UISettings })

        Update-RowPreview $row
        $script:rows += $row
    }
}

Build-MonitorCards

# --- Actions -----------------------------------------------------------------

$btnRefresh.Add_Click({
    $wasRunning = $script:timer.IsEnabled
    if ($wasRunning) { Stop-Rotation }

    # Save whatever's currently in the cards before rebuilding them.
    Save-UISettings
    $script:settings = Get-UISettings

    # Clean cache: force previews to bypass WPF's URI-keyed bitmap cache (see
    # Set-Preview) and drop the persisted shuffle-bag state, so the next pick
    # for every folder rescans from scratch instead of continuing a stale
    # cycle (queued paths for images that were since added/removed).
    Reset-WallpaperState

    # Rescan for new/removed monitors and rebuild the cards (also resets each
    # row's "folder images list" to a fresh Get-Monitors read).
    Build-MonitorCards

    Set-Status "Refreshed: $($script:rows.Count) monitor(s) found."
    if ($wasRunning) { Start-Rotation | Out-Null }
})

$btnSet.Add_Click({
    $map = Get-IncludedMap
    if ($map.Count -eq 0) { Set-Status 'Pick a folder and check "Include" on at least one screen.' '#FFE0A030'; return }
    try {
        Update-WallpaperMap -Map $map
        foreach ($r in $script:rows) { if ($map.ContainsKey($r.Index)) { Update-RowPreview $r } }
        Set-Status "Set $($map.Count) screen(s) at $((Get-Date).ToString('HH:mm:ss'))."
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

function Start-Rotation {
    # Build the per-monitor schedule and start the tick timer. Shared by the
    # Start button, the tray menu, and -Minimized startup. Returns $true if the
    # loop actually started.
    $map = Get-IncludedMap
    if ($map.Count -eq 0) { Set-Status 'Pick a folder and check "Include" on at least one screen.' '#FFE0A030'; return $false }
    try {
        $now = Get-Date
        $script:schedule = @{}
        foreach ($r in $script:rows) {
            if (-not $map.ContainsKey($r.Index)) { continue }
            $span = ConvertTo-Interval -Interval (Get-RowInterval $r)
            $script:schedule[$r.Index] = [pscustomobject]@{ Folder = $map[$r.Index]; Span = $span; NextFire = $now }
        }
    } catch { Set-Status "Bad interval: $($_.Exception.Message)" '#FFE05050'; return $false }

    $script:timer.Start()
    $btnStart.IsEnabled = $false; $btnStop.IsEnabled = $true
    $btnSet.IsEnabled = $false; $btnRegister.IsEnabled = $false
    Sync-TrayMenu
    $summary = ($script:schedule.Keys | Sort-Object | ForEach-Object { "mon $_ /$($script:schedule[$_].Span)" }) -join ', '
    Set-Status "Loop running: $summary. First change on next tick."
    return $true
}

function Stop-Rotation {
    $script:timer.Stop()
    $btnStart.IsEnabled = $true; $btnStop.IsEnabled = $false
    $btnSet.IsEnabled = $true; $btnRegister.IsEnabled = $true
    Sync-TrayMenu
    Set-Status 'Loop stopped.'
}

$btnStart.Add_Click({ Start-Rotation | Out-Null })
$btnStop.Add_Click({ Stop-Rotation })

$btnRegister.Add_Click({
    $map = Get-IncludedMap
    if ($map.Count -eq 0) { Set-Status 'Pick a folder and check "Include" on at least one screen.' '#FFE0A030'; return }
    $imap = @{}
    foreach ($r in $script:rows) { if ($map.ContainsKey($r.Index)) { $imap[$r.Index] = Get-RowInterval $r } }
    try {
        & (Join-Path $PSScriptRoot 'Register-WallpapersTask.ps1') -Map $map -IntervalMap $imap | Out-Null
        Set-Status "Registered $($map.Count) background task(s) (WallpaperChanger_*)."
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnUnregister.Add_Click({
    try {
        & (Join-Path $PSScriptRoot 'Register-WallpapersTask.ps1') -Unregister | Out-Null
        Set-Status 'Removed background tasks (WallpaperChanger_*).'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

# --- Screensaver row -----------------------------------------------------------
# Enable/Disable shell out to Set-Screensaver.ps1 (same folders as the cards:
# the saver reads ui-settings.json itself); Try Now launches the .scr directly.

$script:saverScr = Join-Path $PSScriptRoot 'WallpaperSaver.scr'

function Confirm-SaverBuilt {
    # Build the .scr on first use. In-process: the UI already runs under
    # powershell.exe 5.1 via the launcher, so the build script compiles inline
    # (no relaunch, no console flash).
    if (-not (Test-Path -LiteralPath $script:saverScr)) {
        Set-Status 'Building WallpaperSaver.scr...'
        & (Join-Path $PSScriptRoot 'Build-WallpaperSaver.ps1') | Out-Null
    }
    return (Test-Path -LiteralPath $script:saverScr)
}

function Update-SaverState {
    $desk = Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue
    $cur = if ($desk) { $desk.'SCRNSAVE.EXE' } else { $null }
    if ($cur -and ($cur -ieq $script:saverScr)) {
        $mins = [Math]::Round([int]$desk.ScreenSaveTimeOut / 60, 1)
        $saverState.Text = "On (all monitors, after ${mins}m idle)"
        $saverState.Foreground = '#FF7EC699'
    } elseif ($cur) {
        $saverState.Text = "Off (current: $(Split-Path $cur -Leaf))"
        $saverState.Foreground = '#FFB0B0B0'
    } else {
        $saverState.Text = 'Off'
        $saverState.Foreground = '#FFB0B0B0'
    }
}

# Populate the pickers, then prefill from what's already configured.
foreach ($n in '1', '2', '5', '10', '15', '30', '60') { [void]$saverTimeoutNum.Items.Add($n) }
foreach ($u in 'min', 'hours')                        { [void]$saverTimeoutUnit.Items.Add($u) }
foreach ($n in '5', '10', '15', '20', '30', '60')     { [void]$saverIntervalNum.Items.Add($n) }
foreach ($u in 'sec', 'min')                          { [void]$saverIntervalUnit.Items.Add($u) }
$saverTimeoutNum.Text = '10'; $saverTimeoutUnit.SelectedItem = 'min'
$saverIntervalNum.Text = '10'; $saverIntervalUnit.SelectedItem = 'sec'
try {
    $t = [int](Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue).ScreenSaveTimeOut
    if ($t) {
        if ($t % 3600 -eq 0) { $saverTimeoutNum.Text = "$($t / 3600)"; $saverTimeoutUnit.SelectedItem = 'hours' }
        else { $saverTimeoutNum.Text = "$([Math]::Max(1, [Math]::Round($t / 60)))"; $saverTimeoutUnit.SelectedItem = 'min' }
    }
} catch { }
try {
    $ss = Get-Content -LiteralPath (Join-Path $script:SettingsDir 'saver-settings.json') -Raw -ErrorAction Stop | ConvertFrom-Json
    $iv = [int]$ss.IntervalSeconds
    if ($iv -ge 1) {
        if ($iv % 60 -eq 0) { $saverIntervalNum.Text = "$($iv / 60)"; $saverIntervalUnit.SelectedItem = 'min' }
        else { $saverIntervalNum.Text = "$iv"; $saverIntervalUnit.SelectedItem = 'sec' }
    }
} catch { }

$btnSaverEnable.Add_Click({
    $secs = 0
    if (-not [int]::TryParse($saverIntervalNum.Text.Trim(), [ref]$secs) -or $secs -lt 1) {
        Set-Status 'Screensaver "image every" must be a positive number.' '#FFE0A030'; return
    }
    if ($saverIntervalUnit.SelectedItem -eq 'min') { $secs *= 60 }
    $timeoutArg = Join-Interval $saverTimeoutNum.Text $saverTimeoutUnit.SelectedItem
    try {
        Save-UISettings   # the saver reads per-monitor folders from ui-settings.json
        if (-not (Confirm-SaverBuilt)) { Set-Status 'Could not build WallpaperSaver.scr.' '#FFE05050'; return }
        & (Join-Path $PSScriptRoot 'Set-Screensaver.ps1') -Timeout $timeoutArg -IntervalSeconds $secs | Out-Null
        Update-SaverState
        Set-Status 'Screensaver enabled: slideshow on every monitor, same folders as the cards above.'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnSaverTest.Add_Click({
    try {
        Save-UISettings
        if (-not (Confirm-SaverBuilt)) { Set-Status 'Could not build WallpaperSaver.scr.' '#FFE05050'; return }
        # CreateProcess directly (no ShellExecute): the .scr "open" verb varies by system.
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:saverScr
        $psi.Arguments = '/s'
        $psi.UseShellExecute = $false
        [void][System.Diagnostics.Process]::Start($psi)
        Set-Status 'Screensaver launched - move the mouse to exit it.'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnSaverDisable.Add_Click({
    try {
        & (Join-Path $PSScriptRoot 'Set-Screensaver.ps1') -Unregister | Out-Null
        Update-SaverState
        Set-Status 'Screensaver set to (None).'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

Update-SaverState

# --- Lock screen row -----------------------------------------------------------
# Set Now / Enable(On Unlock) / Disable shell out to Set-LockScreen.ps1 /
# Register-LockScreenTask.ps1, the same scripts available on the command line.
# Unlike wallpaper/screensaver, the lock screen has no per-monitor concept -
# just one folder - and registering the on-unlock task needs an elevated
# session, so Enable/Disable launch it via Start-Process -Verb RunAs (a UAC
# prompt) instead of running in-process like every other button here.

try {
    $lsSaved = $script:settings['LockScreen']
    if ($lsSaved -and $lsSaved.Folder) { $lockScreenFolder.Text = $lsSaved.Folder }
} catch { }

function Invoke-ElevatedLockScreenTask([string[]] $ScriptArgs) {
    # Register-LockScreenTask.ps1 exits non-zero on every failure path
    # (including a declined UAC prompt raising an exception here before a
    # process even starts), so the caller can tell success from failure
    # without parsing output from a window it can't see.
    $script = Join-Path $PSScriptRoot 'Register-LockScreenTask.ps1'
    $psExe  = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"") + $ScriptArgs
    $p = Start-Process -FilePath $psExe -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ArgumentList $argList
    return $p.ExitCode
}

function Update-LockScreenState {
    $t = Get-ScheduledTask -TaskName 'WallpaperChangerLockScreen' -ErrorAction SilentlyContinue
    if ($t) {
        $lockScreenState.Text = 'On (advances every unlock)'
        $lockScreenState.Foreground = '#FF7EC699'
    } else {
        $lockScreenState.Text = 'Off'
        $lockScreenState.Foreground = '#FFB0B0B0'
    }
}

$btnLockScreenBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($lockScreenFolder.Text.Trim()) { $dlg.SelectedPath = $lockScreenFolder.Text.Trim() }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $lockScreenFolder.Text = $dlg.SelectedPath; Save-UISettings }
})
$lockScreenFolder.Add_LostFocus({ Save-UISettings })

$btnLockScreenSet.Add_Click({
    $folder = $lockScreenFolder.Text.Trim()
    if (-not $folder) { Set-Status 'Pick a lock screen folder first.' '#FFE0A030'; return }
    try {
        Save-UISettings
        & (Join-Path $PSScriptRoot 'Set-LockScreen.ps1') -FolderPath $folder | Out-Null
        Set-Status 'Lock screen image set.'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnLockScreenEnable.Add_Click({
    $folder = $lockScreenFolder.Text.Trim()
    if (-not $folder) { Set-Status 'Pick a lock screen folder first.' '#FFE0A030'; return }
    try {
        Save-UISettings
        Set-Status 'Requesting admin rights to register the on-unlock task...'
        $code = Invoke-ElevatedLockScreenTask -ScriptArgs @('-FolderPath', "`"$folder`"")
        if ($code -eq 0) { Set-Status 'Lock screen will advance on every unlock.' }
        else { Set-Status 'Lock screen task registration failed (see the UAC prompt / re-check folder).' '#FFE05050' }
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
    Update-LockScreenState
})

$btnLockScreenDisable.Add_Click({
    try {
        $code = Invoke-ElevatedLockScreenTask -ScriptArgs @('-Unregister')
        if ($code -eq 0) { Set-Status 'Removed the on-unlock lock screen task.' }
        else { Set-Status 'Failed to remove the on-unlock task.' '#FFE05050' }
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
    Update-LockScreenState
})

Update-LockScreenState

# --- Loop timer (keeps the UI responsive) ------------------------------------

$script:timer = New-Object System.Windows.Threading.DispatcherTimer
$script:timer.Interval = [TimeSpan]::FromSeconds(1)
$script:timer.Add_Tick({
    if (-not $script:schedule) { return }
    $now = Get-Date
    # -GroupContext carries every scheduled monitor's folder so a monitor sharing
    # a folder with another monitor still splits that folder's images disjointly,
    # even though each monitor fires on its own independent interval.
    $fullMap = @{}
    foreach ($k in $script:schedule.Keys) { $fullMap[$k] = $script:schedule[$k].Folder }
    foreach ($key in @($script:schedule.Keys)) {
        $item = $script:schedule[$key]
        if ($now -ge $item.NextFire) {
            try {
                Update-WallpaperMap -Map @{ $key = $item.Folder } -GroupContext $fullMap
                $r = $script:rows | Where-Object { $_.Index -eq $key }
                if ($r) { Update-RowPreview $r }
            } catch { Set-Status "Monitor ${key}: $($_.Exception.Message)" '#FFE05050' }
            $item.NextFire = $now.Add($item.Span)
        }
    }
})

# --- System-tray integration -------------------------------------------------
# The window hides to the tray (on Minimize and on Close) and keeps rotating in
# the background via the DispatcherTimer; the process stays alive because the
# tray icon's context menu "Exit" is the only real quit. A WinForms NotifyIcon
# works under WPF because the Dispatcher pumps this thread's Win32 messages.

function New-AppIcon {
    # Draw a small "photo" glyph so the tray icon looks intentional (no asset file).
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $bg = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 42, 130, 180))
    $g.FillRectangle($bg, 2, 2, 28, 28)
    $white = [System.Drawing.Brushes]::White
    $g.FillEllipse($white, 20, 6, 5, 5)                          # sun
    $pts = @(
        (New-Object System.Drawing.Point 6, 25),
        (New-Object System.Drawing.Point 14, 14),
        (New-Object System.Drawing.Point 19, 19),
        (New-Object System.Drawing.Point 26, 25)
    )
    $g.FillPolygon($white, $pts)                                 # mountain
    $g.Dispose(); $bg.Dispose()
    $icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    $bmp.Dispose()
    return $icon
}

function Show-MainWindow {
    $window.Show()
    $window.Visibility = [System.Windows.Visibility]::Visible   # Show() alone doesn't re-show a hidden window reliably
    if ($window.WindowState -eq [System.Windows.WindowState]::Minimized) {
        $window.WindowState = [System.Windows.WindowState]::Normal
    }
    $window.ShowInTaskbar = $true
    $window.Activate() | Out-Null
}

function Hide-ToTray {
    $window.Hide()
    $window.ShowInTaskbar = $false
    if (-not $script:trayHintShown) {
        $script:notify.ShowBalloonTip(2500, 'Wallpaper Changer',
            'Still running here. Right-click for options, or double-click to open.',
            [System.Windows.Forms.ToolTipIcon]::Info)
        $script:trayHintShown = $true
    }
}

function Sync-TrayMenu {
    if ($script:miStart) { $script:miStart.Enabled = -not $script:timer.IsEnabled }
    if ($script:miStop)  { $script:miStop.Enabled  = [bool] $script:timer.IsEnabled }
}

function Exit-App {
    # Real quit: let the (non-cancelled) Closed handler tear everything down.
    $script:reallyExit = $true
    $window.Close()
}

$script:reallyExit   = $false
$script:trayHintShown = $false
$script:notify = New-Object System.Windows.Forms.NotifyIcon
$script:notify.Icon = New-AppIcon
$script:notify.Text = 'Wallpaper Changer'
$script:notify.Visible = $true

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $trayMenu.Items.Add('Open')
$null = $trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$script:miStart = $trayMenu.Items.Add('Start Loop')
$script:miStop  = $trayMenu.Items.Add('Stop Loop')
$null = $trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miExit = $trayMenu.Items.Add('Exit')
$script:notify.ContextMenuStrip = $trayMenu

$miOpen.Add_Click({ Show-MainWindow })
$script:miStart.Add_Click({ Start-Rotation | Out-Null })
$script:miStop.Add_Click({ Stop-Rotation })
$miExit.Add_Click({ Exit-App })
$script:notify.Add_MouseDoubleClick({ Show-MainWindow })
Sync-TrayMenu

# Minimize -> tray; the X button -> tray (unless we're really exiting).
$window.Add_StateChanged({
    if ($window.WindowState -eq [System.Windows.WindowState]::Minimized) { Hide-ToTray }
})
$window.Add_Closing({
    param($s, $e)
    if (-not $script:reallyExit) { $e.Cancel = $true; Hide-ToTray }
})
$window.Add_Closed({
    if ($script:timer)  { $script:timer.Stop() }
    Save-UISettings
    if ($script:notify) { $script:notify.Visible = $false; $script:notify.Dispose() }
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
})

# --- Show and run ------------------------------------------------------------
# Non-modal Show() + a Dispatcher message loop (not ShowDialog) so the window can
# hide to the tray while the process keeps running.
$window.Show()
if ($Minimized) {
    # Defer the hide until the dispatcher is pumping: a synchronous Show()+Hide()
    # leaves the window unable to re-show from the tray. Minimize first so the
    # brief pre-hide flash is just a taskbar button, not a centered window.
    $window.WindowState = [System.Windows.WindowState]::Minimized
    $window.Dispatcher.BeginInvoke(
        [System.Windows.Threading.DispatcherPriority]::Background,
        [action]{ Hide-ToTray; Start-Rotation | Out-Null }) | Out-Null
}
[System.Windows.Threading.Dispatcher]::Run()
