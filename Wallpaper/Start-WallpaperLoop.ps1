#Requires -Version 5.1
<#
.SYNOPSIS
    Runs in the foreground, changing the wallpaper every interval until stopped (Ctrl+C).
.EXAMPLE
    .\Start-WallpaperLoop.ps1 -FolderPath 'C:\Pics' -Interval 30m
.EXAMPLE
    .\Start-WallpaperLoop.ps1 -FolderPath 'C:\Pics' -Interval 2h -Monitor 0
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string] $FolderPath,
    [Parameter(Position = 1)][string] $Interval,
    [string] $Monitor = 'All',
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Start-WallpaperLoop.ps1 - rotate the wallpaper on an interval in the foreground.
Runs until you press Ctrl+C. For a background/persistent version use Register-WallpaperTask.ps1.

USAGE
    .\Start-WallpaperLoop.ps1 -FolderPath <path> -Interval <30m|2h|1d> [-Monitor <All|Primary|index>] [-Verbose]

PARAMETERS
    -FolderPath   Folder of images (.jpg .jpeg .png .bmp). Required.
    -Interval     30m, 2h, 1d (a bare number means minutes). Required.
    -Monitor      All (default), Primary, or a 0-based index (see .\Get-Monitors.ps1).
    -Verbose      Print which image is set on each monitor.
    -Help, -h     Show this help.

EXAMPLES
    .\Start-WallpaperLoop.ps1 -FolderPath 'C:\Pics' -Interval 30m
    .\Start-WallpaperLoop.ps1 -FolderPath 'C:\Pics' -Interval 2h -Monitor 0
'@
}

if ($Help -or ($Rest -contains '--help') -or ($FolderPath -in '--help', '-h', '-?', '/?', 'help')) { Show-Usage; return }
if (-not $FolderPath -or -not $Interval) { Write-Error 'FolderPath and Interval are required. Run with -Help for usage.'; return }

Import-Module (Join-Path $PSScriptRoot '..\Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Wallpaper.psm1') -Force

$span = ConvertTo-Interval -Interval $Interval
Write-Host "Changing wallpaper every $span (monitor: $Monitor). Press Ctrl+C to stop."

while ($true) {
    try {
        Update-Wallpaper -FolderPath $FolderPath -Monitor $Monitor -Verbose:$VerbosePreference
    } catch {
        Write-Warning "Wallpaper change failed: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds $span.TotalSeconds
}
