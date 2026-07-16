# UI.Wallpaper.psm1
# The monitor-cards row/grid: building the cards, reading which screens are
# included, and translating a row's live controls to/from ui-settings.json.
# Depends on Wallpaper.psm1 (Get-Monitors, the IDesktopWallpaper interop type)
# and UI.Common.psm1 (time pickers, image preview).

Import-Module (Join-Path $PSScriptRoot '..\Wallpaper\Wallpaper.psm1')
Import-Module (Join-Path $PSScriptRoot 'UI.Common.psm1')

function Get-RowInterval {
    param($Row)
    return Join-Interval $Row.IntervalNum.Text $Row.IntervalUnit.SelectedItem
}

function Update-RowPreview {
    param($Row)
    $current = [WallpaperEngine.Wallpaper]::Get($Row.MonitorId)
    Set-Preview $Row.Image $current
    $Row.Current.Text = if ($current) { "Now: " + (Split-Path $current -Leaf) } else { "Now: (none)" }
}

function Get-IncludedMap {
    <#
        Monitor Index -> Folder for every row with Include checked and a
        non-empty folder - the map every Set/Start/Register action targets.
    #>
    param([Parameter(Mandatory)][object[]] $Rows)
    $map = @{}
    foreach ($r in $Rows) {
        if ($r.Include.IsChecked -and $r.Folder.Text.Trim()) { $map[$r.Index] = $r.Folder.Text.Trim() }
    }
    return $map
}

function Get-MonitorCardSettings {
    <#
        Rows -> the MonitorId-keyed slice of ui-settings.json this feature owns.
        The composition shell merges this with other rows' slices (e.g. the lock
        screen folder) before writing the combined dict via Save-UISettingsRaw.
    #>
    param([Parameter(Mandatory)][object[]] $Rows)
    $out = @{}
    foreach ($r in $Rows) {
        $out[$r.MonitorId] = [pscustomobject]@{
            Folder   = $r.Folder.Text.Trim()
            Interval = (Get-RowInterval $r)
            Include  = [bool] $r.Include.IsChecked
        }
    }
    return $out
}

function Build-MonitorCards {
    <#
        Clears CardsPanel and rebuilds one card per currently-connected monitor
        (a function, not just a startup loop, specifically so Refresh can rescan
        after a monitor is plugged/unplugged without restarting the app).
        SavedSettings is the MonitorId-keyed slice of ui-settings.json to restore
        folder/interval/include from, if present. OnChange is invoked (no args)
        whenever a row's folder/interval/include changes, so the caller can
        persist - this module knows nothing about ui-settings.json's on-disk
        shape beyond what Get-MonitorCardSettings returns.

        Returns the constructed row objects.
    #>
    param(
        [Parameter(Mandatory)] $CardsPanel,
        [hashtable] $SavedSettings = @{},
        [Parameter(Mandatory)][scriptblock] $OnChange
    )
    $CardsPanel.Children.Clear()
    $rows = @()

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
        $CardsPanel.Children.Add($border) | Out-Null

        # Restore this monitor's saved folder/interval/include, if any.
        $saved = $SavedSettings[$mon.MonitorId]
        if ($saved) {
            if ($saved.Folder)             { $folder.Text = $saved.Folder }
            $parsed = Split-Interval $saved.Interval
            if ($parsed) { $ivNum.Text = $parsed.Num; $ivUnit.SelectedItem = $parsed.Unit }
            if ($null -ne $saved.Include)  { $include.IsChecked = [bool] $saved.Include }
        }

        $row = [pscustomobject]@{
            Index = $mon.Index; MonitorId = $mon.MonitorId
            Folder = $folder; IntervalNum = $ivNum; IntervalUnit = $ivUnit; Include = $include
            Image = $img; Current = $current
        }
        # Every handler below fires later, after this loop (and Build-MonitorCards
        # itself) has returned; $OnChange is one unchanging parameter so it needs
        # no closure protection, but $ivNum/$ivUnit are loop variables reassigned
        # every iteration - their own handlers use $this (the actual sender,
        # rebound correctly per event) rather than naming the loop variable, or
        # every card's picker would end up referencing only the last card's.
        $browse.Tag = $folder
        $browse.Add_Click({
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            if ($this.Tag.Text.Trim()) { $dlg.SelectedPath = $this.Tag.Text.Trim() }
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $this.Tag.Text = $dlg.SelectedPath; & $OnChange }
        })
        # Persist edits as they happen so nothing is lost even without a clean close.
        $folder.Add_LostFocus({ & $OnChange })
        $ivNum.Add_LostFocus({ & $OnChange })
        # ComboBox SelectionChanged fires before .Text syncs; save after the
        # event settles, via the sender's own Dispatcher (no $window needed).
        $ivNum.Add_SelectionChanged({ $this.Dispatcher.BeginInvoke([action]{ & $OnChange }) | Out-Null })
        $ivUnit.Add_SelectionChanged({ $this.Dispatcher.BeginInvoke([action]{ & $OnChange }) | Out-Null })
        $include.Add_Checked({ & $OnChange })
        $include.Add_Unchecked({ & $OnChange })

        Update-RowPreview $row
        $rows += $row
    }
    return $rows
}

Export-ModuleMember -Function Build-MonitorCards, Get-IncludedMap, Get-MonitorCardSettings, Update-RowPreview, Get-RowInterval
