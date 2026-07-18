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

Four tabs:

Wallpaper tab: one card per monitor with a live wallpaper preview, a folder
picker, and an interval. Buttons:
    Set Now          set every included screen once, right now
    Start / Stop     run a live rotation loop (per-monitor intervals) in this window
    Register Tasks   create persistent background scheduled tasks (survive reboots)
    Unregister       remove those tasks
    Refresh          reload the current wallpaper previews

Screensaver tab: enable/disable WallpaperSaver.scr (slideshow on every monitor,
same per-screen folders as the Wallpaper tab's cards), set its idle timeout
and per-image seconds, or launch it immediately with Try Now.

Lock Screen tab: set the lock screen image once (Set Now), or advance it
automatically on every unlock (On Unlock / Disable - registering that task
prompts for admin rights). One shared folder; the lock screen has no
per-monitor concept.

Display tab: detach or reattach a single monitor from the desktop entirely
(like Settings > Display > disconnect) - one card per known monitor, on or
off, with a toggle button.

The window minimizes to the system tray and keeps rotating in the background;
right-click the tray icon to open it again or Exit. The close button (X) does
the same by default - check "Close button (X) exits the app" (remembered
between sessions) to make it actually quit instead.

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

# Engine modules: Core (shuffle-bag/interval parsing) + Wallpaper (COM interop,
# Get-Monitors, Update-WallpaperMap). Lock screen/screensaver are deliberately
# NOT imported here - their rows shell out to Set-LockScreen.ps1/
# Register-LockScreenTask.ps1/Set-Screensaver.ps1, same as the command line
# (elevation/WinRT-relaunch concerns those scripts handle themselves). Display
# needs neither, so its row imports Display.psm1 directly, same as Wallpaper.
Import-Module (Join-Path $PSScriptRoot '..\Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\Wallpaper\Wallpaper.psm1') -Force
# UI modules: one per feature row, plus Common for the bits they share
# (time pickers, image preview, raw ui-settings.json I/O).
Import-Module (Join-Path $PSScriptRoot 'UI.Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'UI.Wallpaper.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'UI.LockScreen.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'UI.Screensaver.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'UI.Display.psm1') -Force
# Load the interop type directly so we can read back each monitor's current wallpaper.
if (-not ('WallpaperEngine.Wallpaper' -as [type])) {
    Add-Type -TypeDefinition (Get-Module Wallpaper).Invoke({ $script:InteropSource }) -Language CSharp
}

# --- Window shell ------------------------------------------------------------

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Wallpaper Changer" Height="710" Width="920"
        WindowStartupLocation="CenterScreen" Background="#FF2B2B2B">
  <Window.Resources>
    <!-- The default TabControl/TabItem theme is light (white content area,
         system-themed headers) and doesn't pick up a plain Background
         setter for most of its chrome, so both need a full template
         override to actually match the rest of the window's dark palette. -->
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#FFB0B0B0"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="Bd" Background="#FF1E1E1E" CornerRadius="6,6,0,0" Margin="0,0,2,0">
              <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#FF2B2B2B"/>
                <Setter Property="Foreground" Value="White"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TabControl">
      <Setter Property="Background" Value="#FF2B2B2B"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabControl">
            <Grid>
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
              </Grid.RowDefinitions>
              <TabPanel Grid.Row="0" IsItemsHost="True" Background="Transparent"/>
              <Border Grid.Row="1" Background="#FF2B2B2B" CornerRadius="0,6,6,6">
                <ContentPresenter ContentSource="SelectedContent"/>
              </Border>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <DockPanel Margin="12">
    <TextBlock DockPanel.Dock="Top" Text="Wallpaper Changer" FontSize="22" FontWeight="Bold"
               Foreground="White" Margin="0,0,0,4"/>
    <TextBlock DockPanel.Dock="Top" Foreground="#FFB0B0B0" Margin="0,0,0,10"
               Text="Choose a folder and interval per screen, then set once, run a live loop, or register background tasks."/>
    <CheckBox x:Name="ChkCloseExits" DockPanel.Dock="Top" Content="Close button (X) exits the app instead of minimizing to tray"
              Foreground="#FFB0B0B0" Margin="0,0,0,10"/>
    <Border DockPanel.Dock="Bottom" Background="#FF1E1E1E" CornerRadius="4" Padding="8,5" Margin="0,10,0,0">
      <TextBlock x:Name="Status" Foreground="#FF7EC699" Text="Ready."/>
    </Border>
    <TabControl x:Name="MainTabs" Margin="0,4,0,0">
      <TabItem Header="Wallpaper">
        <DockPanel Margin="8">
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
      </TabItem>
      <TabItem Header="Screensaver">
        <StackPanel Orientation="Horizontal" Margin="8" VerticalAlignment="Top">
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
      </TabItem>
      <TabItem Header="Lock Screen">
        <StackPanel Orientation="Horizontal" Margin="8" VerticalAlignment="Top">
          <TextBlock Text="Lock Screen:" Foreground="White" FontWeight="Bold" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <TextBox x:Name="LockScreenFolder" Width="220" VerticalContentAlignment="Center" Margin="0,0,6,0"/>
          <Button x:Name="BtnLockScreenBrowse" Content="Browse..." Width="70" Height="26" Margin="0,0,10,0"/>
          <Button x:Name="BtnLockScreenSet" Content="Set Now" Width="80" Height="26" Margin="0,0,8,0"/>
          <Button x:Name="BtnLockScreenEnable" Content="On Unlock" Width="90" Height="26" Margin="0,0,8,0"/>
          <Button x:Name="BtnLockScreenDisable" Content="Disable" Width="80" Height="26"/>
          <TextBlock x:Name="LockScreenState" Foreground="#FFB0B0B0" VerticalAlignment="Center" Margin="12,0,0,0"/>
        </StackPanel>
      </TabItem>
      <TabItem Header="Display">
        <DockPanel Margin="8">
          <TextBlock DockPanel.Dock="Top" Foreground="#FFB0B0B0" Margin="0,0,0,10" TextWrapping="Wrap"
                     Text="Detach or reattach a single monitor from the desktop entirely (like Settings &gt; Display &gt; disconnect) - independent of the wallpaper rotation above."/>
          <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="BtnDisplayRefresh" Content="Refresh" Width="80" Height="30"/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <WrapPanel x:Name="DisplayCards"/>
          </ScrollViewer>
        </DockPanel>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$cards        = $window.FindName('Cards')
$status       = $window.FindName('Status')
$chkCloseExits = $window.FindName('ChkCloseExits')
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
$displayCards          = $window.FindName('DisplayCards')
$btnDisplayRefresh     = $window.FindName('BtnDisplayRefresh')

$script:rows = @()
$script:schedule = $null

# --- Helpers -----------------------------------------------------------------

function Set-Status([string] $Text, [string] $Color = '#FF7EC699') {
    $status.Text = $Text
    $status.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
}

# --- Settings persistence -----------------------------------------------------
# Remembers each screen's folder/interval/include, and the lock screen folder,
# across sessions. UI.Common.psm1 owns the raw ui-settings.json read/write;
# assembling the combined dict (each row feature contributes its own slice) is
# this shell's job, since it's the one place that knows about every row.

function Save-UISettings {
    if (-not $script:rows) { return }
    $out = Get-MonitorCardSettings -Rows $script:rows
    # 'LockScreen'/'AppSettings' are plain string keys alongside the MonitorId
    # (device-path) keys above - device paths always start with \\?\DISPLAY,
    # so neither can collide.
    $out['LockScreen'] = [pscustomobject]@{ Folder = $lockScreenFolder.Text.Trim() }
    $out['AppSettings'] = [pscustomobject]@{ CloseExits = [bool] $chkCloseExits.IsChecked }
    Save-UISettingsRaw -Settings $out
}

$script:settings = Get-UISettingsRaw

$script:rows = @(Build-MonitorCards -CardsPanel $cards -SavedSettings $script:settings -OnChange { Save-UISettings })

# --- Actions -----------------------------------------------------------------

$btnRefresh.Add_Click({
    $wasRunning = $script:timer.IsEnabled
    if ($wasRunning) { Stop-Rotation }

    # Save whatever's currently in the cards before rebuilding them.
    Save-UISettings
    $script:settings = Get-UISettingsRaw

    # Clean cache: force previews to bypass WPF's URI-keyed bitmap cache (see
    # Set-Preview) and drop the persisted shuffle-bag state, so the next pick
    # for every folder rescans from scratch instead of continuing a stale
    # cycle (queued paths for images that were since added/removed).
    Reset-WallpaperState

    # Rescan for new/removed monitors and rebuild the cards (also resets each
    # row's "folder images list" to a fresh Get-Monitors read).
    $script:rows = @(Build-MonitorCards -CardsPanel $cards -SavedSettings $script:settings -OnChange { Save-UISettings })

    Set-Status "Refreshed: $($script:rows.Count) monitor(s) found."
    if ($wasRunning) { Start-Rotation | Out-Null }
})

$btnSet.Add_Click({
    $map = Get-IncludedMap -Rows $script:rows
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
    $map = Get-IncludedMap -Rows $script:rows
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
    $map = Get-IncludedMap -Rows $script:rows
    if ($map.Count -eq 0) { Set-Status 'Pick a folder and check "Include" on at least one screen.' '#FFE0A030'; return }
    $imap = @{}
    foreach ($r in $script:rows) { if ($map.ContainsKey($r.Index)) { $imap[$r.Index] = Get-RowInterval $r } }
    try {
        & (Join-Path $PSScriptRoot '..\Wallpaper\Register-WallpapersTask.ps1') -Map $map -IntervalMap $imap | Out-Null
        Set-Status "Registered $($map.Count) background task(s) (WallpaperChanger_*)."
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnUnregister.Add_Click({
    try {
        & (Join-Path $PSScriptRoot '..\Wallpaper\Register-WallpapersTask.ps1') -Unregister | Out-Null
        Set-Status 'Removed background tasks (WallpaperChanger_*).'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

# --- Screensaver row -----------------------------------------------------------
# Enable/Disable shell out to Set-Screensaver.ps1 (same folders as the cards:
# the saver reads ui-settings.json itself); Try Now launches the .scr directly.
# UI.Screensaver.psm1 owns building/querying/launching it as plain data; this
# shell only translates that into the row's controls.

function Update-SaverState {
    $s = Get-ScreensaverState
    $saverState.Text = $s.Text
    $saverState.Foreground = if ($s.IsOn) { '#FF7EC699' } else { '#FFB0B0B0' }
}

# Populate the pickers, then prefill from what's already configured.
foreach ($n in '1', '2', '5', '10', '15', '30', '60') { [void]$saverTimeoutNum.Items.Add($n) }
foreach ($u in 'min', 'hours')                        { [void]$saverTimeoutUnit.Items.Add($u) }
foreach ($n in '5', '10', '15', '20', '30', '60')     { [void]$saverIntervalNum.Items.Add($n) }
foreach ($u in 'sec', 'min')                          { [void]$saverIntervalUnit.Items.Add($u) }
$saverTimeoutNum.Text = '10'; $saverTimeoutUnit.SelectedItem = 'min'
$saverIntervalNum.Text = '10'; $saverIntervalUnit.SelectedItem = 'sec'
$saverCfg = Get-ScreensaverConfig
if ($saverCfg.TimeoutSeconds) {
    $t = $saverCfg.TimeoutSeconds
    if ($t % 3600 -eq 0) { $saverTimeoutNum.Text = "$($t / 3600)"; $saverTimeoutUnit.SelectedItem = 'hours' }
    else { $saverTimeoutNum.Text = "$([Math]::Max(1, [Math]::Round($t / 60)))"; $saverTimeoutUnit.SelectedItem = 'min' }
}
if ($saverCfg.IntervalSeconds) {
    $iv = $saverCfg.IntervalSeconds
    if ($iv % 60 -eq 0) { $saverIntervalNum.Text = "$($iv / 60)"; $saverIntervalUnit.SelectedItem = 'min' }
    else { $saverIntervalNum.Text = "$iv"; $saverIntervalUnit.SelectedItem = 'sec' }
}

$btnSaverEnable.Add_Click({
    $secs = 0
    if (-not [int]::TryParse($saverIntervalNum.Text.Trim(), [ref]$secs) -or $secs -lt 1) {
        Set-Status 'Screensaver "image every" must be a positive number.' '#FFE0A030'; return
    }
    if ($saverIntervalUnit.SelectedItem -eq 'min') { $secs *= 60 }
    $timeoutArg = Join-Interval $saverTimeoutNum.Text $saverTimeoutUnit.SelectedItem
    try {
        Save-UISettings   # the saver reads per-monitor folders from ui-settings.json
        $scrPath = Confirm-SaverBuilt
        if (-not $scrPath) { Set-Status 'Could not build WallpaperSaver.scr.' '#FFE05050'; return }
        & (Join-Path $PSScriptRoot '..\Screensaver\Set-Screensaver.ps1') -Timeout $timeoutArg -IntervalSeconds $secs | Out-Null
        Update-SaverState
        Set-Status 'Screensaver enabled: slideshow on every monitor, same folders as the cards above.'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnSaverTest.Add_Click({
    try {
        Save-UISettings
        $scrPath = Confirm-SaverBuilt
        if (-not $scrPath) { Set-Status 'Could not build WallpaperSaver.scr.' '#FFE05050'; return }
        Start-ScreensaverPreview -ScrPath $scrPath
        Set-Status 'Screensaver launched - move the mouse to exit it.'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

$btnSaverDisable.Add_Click({
    try {
        & (Join-Path $PSScriptRoot '..\Screensaver\Set-Screensaver.ps1') -Unregister | Out-Null
        Update-SaverState
        Set-Status 'Screensaver set to (None).'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

Update-SaverState

# --- Lock screen row -----------------------------------------------------------
# Set Now / Enable(On Unlock) / Disable delegate to UI.LockScreen.psm1, which
# shells out to Set-LockScreen.ps1 / Register-LockScreenTask.ps1 - the same
# scripts available on the command line. Unlike wallpaper/screensaver, the
# lock screen has no per-monitor concept - just one folder - and registering
# the on-unlock task needs an elevated session, so Enable/Disable go through
# Invoke-ElevatedLockScreenTask (Start-Process -Verb RunAs, a UAC prompt)
# instead of running in-process like every other button here.

try {
    $lsSaved = $script:settings['LockScreen']
    if ($lsSaved -and $lsSaved.Folder) { $lockScreenFolder.Text = $lsSaved.Folder }
} catch { }

try {
    $appSaved = $script:settings['AppSettings']
    if ($appSaved -and $null -ne $appSaved.CloseExits) { $chkCloseExits.IsChecked = [bool] $appSaved.CloseExits }
} catch { }
$chkCloseExits.Add_Checked({ Save-UISettings })
$chkCloseExits.Add_Unchecked({ Save-UISettings })

function Update-LockScreenState {
    $s = Get-LockScreenTaskState
    $lockScreenState.Text = $s.Text
    $lockScreenState.Foreground = if ($s.IsOn) { '#FF7EC699' } else { '#FFB0B0B0' }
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
        Invoke-SetLockScreenNow -FolderPath $folder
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

# --- Display tab ---------------------------------------------------------------
# Detach/reattach a single monitor via CCD topology (UI.Display.psm1, on top of
# Display.psm1). No settings are persisted here - toggling is a live action.
# A successful toggle rebuilds the whole card set itself (see Build-DisplayCards),
# so Refresh is only needed to pick up a hot-plugged/unplugged monitor.

Build-DisplayCards -CardsPanel $displayCards -OnStatus { param($Text, $Color) Set-Status $Text $Color } | Out-Null

$btnDisplayRefresh.Add_Click({
    try {
        Build-DisplayCards -CardsPanel $displayCards -OnStatus { param($Text, $Color) Set-Status $Text $Color } | Out-Null
        Set-Status 'Display list refreshed.'
    } catch { Set-Status "Error: $($_.Exception.Message)" '#FFE05050' }
})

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
# The window hides to the tray on Minimize always, and on Close unless
# ChkCloseExits is checked (see Add_Closing below - "Close button (X) exits
# the app", persisted via Save-UISettings/AppSettings, default unchecked so
# the historical minimize-to-tray-on-close behavior is unchanged unless
# opted into). The tray icon's context menu "Exit" is always a real quit
# regardless of that setting. A WinForms NotifyIcon works under WPF because
# the Dispatcher pumps this thread's Win32 messages.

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
    if (-not $script:reallyExit -and -not $chkCloseExits.IsChecked) { $e.Cancel = $true; Hide-ToTray }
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
