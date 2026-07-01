#Requires -Version 5.1
<#
.SYNOPSIS
    Lists the monitors as IDesktopWallpaper sees them, so you can pick the right
    -Monitor index for the other scripts.
.EXAMPLE
    .\Get-Monitors.ps1
#>
[CmdletBinding()]
param(
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Get-Monitors.ps1 - list monitors as IDesktopWallpaper sees them.

Shows each monitor's Index (use it for -Monitor), Position, Resolution, whether it
is Primary (the monitor at position 0,0), and its current wallpaper.

USAGE
    .\Get-Monitors.ps1 [-Help]
'@
}

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) { Show-Usage; return }

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force
Get-Monitors | Format-Table Index, Position, Resolution, Primary, Wallpaper -AutoSize -Wrap
