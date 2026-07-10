#Requires -Version 5.1
<#
.SYNOPSIS
    Changes the wallpaper once, picking a random image from a folder.
.EXAMPLE
    .\Set-Wallpaper.ps1 -FolderPath 'C:\Pics' -Monitor All
.EXAMPLE
    .\Set-Wallpaper.ps1 -FolderPath 'C:\Pics' -Monitor 1
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string] $FolderPath,
    [string] $Monitor = 'All',
    [string] $GroupMonitors,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Set-Wallpaper.ps1 - change the wallpaper once to a random image from a folder.

USAGE
    .\Set-Wallpaper.ps1 -FolderPath <path> [-Monitor <All|Primary|index>] [-Verbose]

PARAMETERS
    -FolderPath      Folder of images (.jpg .jpeg .png .bmp). Required.
    -Monitor         All (default), Primary, or a 0-based index (see .\Get-Monitors.ps1).
    -GroupMonitors   Other monitor selectors (comma-separated) that also rotate this
                      same folder, so this monitor's slice of the image list stays
                      disjoint from theirs even though each fires independently
                      (used internally by Register-WallpapersTask.ps1).
    -Verbose         Print which image is set on each monitor.
    -Help, -h        Show this help.

EXAMPLES
    .\Set-Wallpaper.ps1 -FolderPath 'C:\Pics'
    .\Set-Wallpaper.ps1 -FolderPath 'C:\Pics' -Monitor 1 -Verbose
'@
}

if ($Help -or ($Rest -contains '--help') -or ($FolderPath -in '--help', '-h', '-?', '/?', 'help')) { Show-Usage; return }
if (-not $FolderPath) { Write-Error 'FolderPath is required. Run with -Help for usage.'; return }

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force
$groupArgs = if ($GroupMonitors) { @{ GroupMonitors = @($GroupMonitors -split ',') } } else { @{} }
Update-Wallpaper -FolderPath $FolderPath -Monitor $Monitor -Verbose:$VerbosePreference @groupArgs
