#Requires -Version 5.1
<#
.SYNOPSIS
    Changes wallpapers on multiple screens at once, a different folder per screen.
.EXAMPLE
    .\Set-Wallpapers.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' }
.EXAMPLE
    .\Set-Wallpapers.ps1 -Map @{ Primary = 'C:\Wide'; 2 = 'C:\Portrait' } -Verbose
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][hashtable] $Map,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Set-Wallpapers.ps1 - set several screens at once, a different folder per screen.

USAGE
    .\Set-Wallpapers.ps1 -Map @{ <monitor> = '<folder>'; ... } [-Verbose]

PARAMETERS
    -Map          Hashtable of monitor -> folder. Keys are a 0-based index or
                  'Primary' (see .\Get-Monitors.ps1); values are image folders. Required.
    -Verbose      Print which image is set on each monitor.
    -Help, -h     Show this help.

EXAMPLES
    .\Set-Wallpapers.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' }
    .\Set-Wallpapers.ps1 -Map @{ Primary = 'C:\Wide'; 2 = 'C:\Portrait' } -Verbose
'@
}

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) { Show-Usage; return }
if (-not $Map -or $Map.Count -eq 0) { Write-Error 'A non-empty -Map of monitor -> folder is required. Run with -Help for usage.'; return }

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force
Update-WallpaperMap -Map $Map -Verbose:$VerbosePreference
