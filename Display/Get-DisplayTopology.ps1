#Requires -Version 5.1
<#
.SYNOPSIS
    Lists active display paths as the CCD (Connecting and Configuring
    Displays) API sees them, so you can pick the right -Monitor index for
    Set-DisplayTopology.ps1 -State Off.
.EXAMPLE
    .\Get-DisplayTopology.ps1
#>
[CmdletBinding()]
param(
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Get-DisplayTopology.ps1 - list known display targets as the CCD API sees them.

Shows every real display target Windows currently knows about, on or off:
Index (use it for Set-DisplayTopology.ps1 -Monitor - the SAME index addresses
a given physical monitor whether it's on or off), Active, the GDI device name
Windows assigns it while active (\\.\DISPLAYn - blank when off), its friendly
name, and its EDID-based device path.

Note: this is a separate index space from Wallpaper\Get-Monitors.ps1's
(IDesktopWallpaper order) - the two aren't guaranteed to line up.

USAGE
    .\Get-DisplayTopology.ps1 [-Help]
'@
}

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) { Show-Usage; return }

Import-Module (Join-Path $PSScriptRoot 'Display.psm1') -Force
Get-DisplayTopology | Format-Table Index, Active, GdiDeviceName, FriendlyName, DevicePath -AutoSize -Wrap
