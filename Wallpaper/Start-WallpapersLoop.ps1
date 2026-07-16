#Requires -Version 5.1
<#
.SYNOPSIS
    Rotates wallpapers on multiple screens in the foreground, a different folder per
    screen and (optionally) a different interval per screen. Stop with Ctrl+C.
.EXAMPLE
    .\Start-WallpapersLoop.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -Interval 30m
.EXAMPLE
    .\Start-WallpapersLoop.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -IntervalMap @{ 0 = '10m'; 1 = '1h' }
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][hashtable] $Map,
    [Parameter(Position = 1)][string] $Interval,
    [hashtable] $IntervalMap,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Start-WallpapersLoop.ps1 - rotate several screens in the foreground, each from its
own folder and (optionally) on its own interval. Runs until you press Ctrl+C.
For a background/persistent version, register one scheduled task per screen with
Register-WallpaperTask.ps1 (-Monitor <index>).

USAGE
    .\Start-WallpapersLoop.ps1 -Map @{ <mon> = '<folder>'; ... } -Interval <30m|2h|1d> [-Verbose]
    .\Start-WallpapersLoop.ps1 -Map @{ <mon> = '<folder>'; ... } -IntervalMap @{ <mon> = '<interval>'; ... } [-Verbose]

PARAMETERS
    -Map          Hashtable of monitor -> folder. Keys are a 0-based index or
                  'Primary' (see .\Get-Monitors.ps1); values are image folders. Required.
    -Interval     Shared interval for every screen: 30m, 2h, 1d (bare number = minutes).
    -IntervalMap  Per-monitor intervals, keyed like -Map. Screens missing here fall
                  back to -Interval. At least one of -Interval / -IntervalMap is required.
    -Verbose      Print which image is set on each monitor.
    -Help, -h     Show this help.

EXAMPLES
    .\Start-WallpapersLoop.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -Interval 30m
    .\Start-WallpapersLoop.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -IntervalMap @{ 0 = '10m'; 1 = '1h' }
'@
}

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) { Show-Usage; return }
if (-not $Map -or $Map.Count -eq 0) { Write-Error 'A non-empty -Map of monitor -> folder is required. Run with -Help for usage.'; return }
if (-not $Interval -and (-not $IntervalMap -or $IntervalMap.Count -eq 0)) {
    Write-Error 'Provide -Interval (shared) and/or -IntervalMap (per-monitor). Run with -Help for usage.'
    return
}

Import-Module (Join-Path $PSScriptRoot '..\Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Wallpaper.psm1') -Force

# Resolve a per-monitor schedule: each key gets its interval (IntervalMap wins,
# else the shared -Interval) and an independent next-fire time.
$sharedSpan = if ($Interval) { ConvertTo-Interval -Interval $Interval } else { $null }
$now = Get-Date
$schedule = @{}
foreach ($key in $Map.Keys) {
    $raw = if ($IntervalMap -and $IntervalMap.ContainsKey($key)) { $IntervalMap[$key] } else { $Interval }
    if (-not $raw) { throw "No interval for monitor '$key'. Add it to -IntervalMap or set a shared -Interval." }
    $schedule[$key] = [pscustomobject]@{
        Folder   = $Map[$key]
        Span     = ConvertTo-Interval -Interval $raw
        NextFire = $now   # fire every screen once at startup
    }
}

$summary = ($schedule.Keys | ForEach-Object { "monitor $_ every $($schedule[$_].Span) <- $($schedule[$_].Folder)" }) -join '; '
Write-Host "Rotating: $summary. Press Ctrl+C to stop."

while ($true) {
    $now = Get-Date
    foreach ($key in $schedule.Keys) {
        $item = $schedule[$key]
        if ($now -ge $item.NextFire) {
            try {
                # -GroupContext carries the full -Map so a monitor sharing a folder
                # with another monitor still splits that folder's images disjointly,
                # even though each monitor fires on its own independent interval.
                Update-WallpaperMap -Map @{ $key = $item.Folder } -GroupContext $Map -Verbose:$VerbosePreference
            } catch {
                Write-Warning "Monitor ${key}: $($_.Exception.Message)"
            }
            $item.NextFire = $now.Add($item.Span)
        }
    }
    # Sleep until the soonest upcoming fire (cap so Ctrl+C stays responsive).
    $nextWake = ($schedule.Values | ForEach-Object { $_.NextFire } | Sort-Object | Select-Object -First 1)
    $sleep = [Math]::Max(1, [Math]::Min(60, ($nextWake - (Get-Date)).TotalSeconds))
    Start-Sleep -Seconds $sleep
}
