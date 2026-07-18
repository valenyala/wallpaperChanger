# UI.Display.psm1
# The Display tab: one card per known display target (Get-DisplayTopology -
# active or not) with a toggle button, via Display.psm1's CCD topology
# control. No settings are persisted for this row (unlike the monitor cards'
# folder/interval/include) - toggling is a live action, not a preference.

Import-Module (Join-Path $PSScriptRoot '..\Display\Display.psm1')

function Build-DisplayCards {
    <#
        Clears CardsPanel and rebuilds one card per known display target,
        each showing its friendly name, On/Off state, and a toggle button
        that calls Set-DisplayTopology. A successful toggle rebuilds the
        whole panel (rather than patching just the one row) since indices
        and available targets can shift, same reasoning as the Wallpaper
        row's Refresh. OnStatus is invoked as `& $OnStatus $Text $Color`
        after every action, so this module stays ignorant of any particular
        status-label control - the caller passes e.g.
        { param($Text, $Color) Set-Status $Text $Color }.

        Returns the constructed row objects.
    #>
    param(
        [Parameter(Mandatory)] $CardsPanel,
        [Parameter(Mandatory)][scriptblock] $OnStatus
    )
    $CardsPanel.Children.Clear()
    $rows = @()

    foreach ($mon in (Get-DisplayTopology)) {
        $border = New-Object System.Windows.Controls.Border
        $border.Background = '#FF3C3C3C'; $border.CornerRadius = 6
        $border.Margin = '0,0,12,12'; $border.Padding = 10; $border.Width = 220

        $panel = New-Object System.Windows.Controls.StackPanel

        $header = New-Object System.Windows.Controls.TextBlock
        $header.Text = "Monitor $($mon.Index)"
        $header.Foreground = 'White'; $header.FontWeight = 'Bold'; $header.Margin = '0,0,0,4'
        $panel.Children.Add($header) | Out-Null

        $name = New-Object System.Windows.Controls.TextBlock
        $name.Text = $mon.FriendlyName
        $name.Foreground = '#FFB0B0B0'; $name.Margin = '0,0,0,6'
        $name.TextTrimming = 'CharacterEllipsis'
        $panel.Children.Add($name) | Out-Null

        $state = New-Object System.Windows.Controls.TextBlock
        $state.Text = if ($mon.Active) { 'On' } else { 'Off' }
        $state.Foreground = if ($mon.Active) { '#FF7EC699' } else { '#FFB0B0B0' }
        $state.FontWeight = 'Bold'; $state.Margin = '0,0,0,8'
        $panel.Children.Add($state) | Out-Null

        $toggle = New-Object System.Windows.Controls.Button
        $toggle.Content = if ($mon.Active) { 'Turn Off' } else { 'Turn On' }
        $toggle.Height = 28
        $panel.Children.Add($toggle) | Out-Null

        $border.Child = $panel
        $CardsPanel.Children.Add($border) | Out-Null

        $row = [pscustomobject]@{ Index = $mon.Index; Active = $mon.Active }

        # $CardsPanel/$OnStatus are the function's own parameters, not loop
        # variables, so the closure over them below is safe as-is (unlike a
        # loop-local control, which would need $this - see UI.Wallpaper.psm1).
        $toggle.Tag = $row
        $toggle.Add_Click({
            $r = $this.Tag
            $newState = if ($r.Active) { 'Off' } else { 'On' }
            $this.IsEnabled = $false
            try {
                Set-DisplayTopology -Monitor $r.Index -State $newState
                & $OnStatus "Monitor $($r.Index) turned $newState." '#FF7EC699'
                Build-DisplayCards -CardsPanel $CardsPanel -OnStatus $OnStatus | Out-Null
            } catch {
                & $OnStatus "Monitor $($r.Index): $($_.Exception.Message)" '#FFE05050'
                $this.IsEnabled = $true
            }
        })

        $rows += $row
    }
    return $rows
}

Export-ModuleMember -Function Build-DisplayCards
