#Requires -Version 5.1
<#
.SYNOPSIS
    Registers one persistent Windows Scheduled Task per screen (a different folder,
    and optionally a different interval, each), in a single call.
.DESCRIPTION
    Creates a task named "<TaskPrefix>_<monitor>" per entry in -Map, each invoking
    Set-Wallpaper.ps1 for that monitor on its interval. Re-running replaces them.
    -Unregister removes every task matching "<TaskPrefix>_*".
.EXAMPLE
    .\Register-WallpapersTask.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -Interval 1h
.EXAMPLE
    .\Register-WallpapersTask.ps1 -Map @{ 0 = 'C:\Nature'; 1 = 'C:\Space' } -IntervalMap @{ 0='30m'; 1='2h' }
.EXAMPLE
    .\Register-WallpapersTask.ps1 -Unregister
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][hashtable] $Map,
    [Parameter(Position = 1)][string] $Interval,
    [hashtable] $IntervalMap,
    [string] $TaskPrefix = 'WallpaperChanger',
    [switch] $Unregister,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Register-WallpapersTask.ps1 - one persistent Scheduled Task per screen, in one call.
Each task survives reboots, runs with no window, and invokes Set-Wallpaper.ps1 for its
monitor. Tasks are named "<TaskPrefix>_<monitor>".

USAGE
    .\Register-WallpapersTask.ps1 -Map @{ <mon>='<folder>'; ... } -Interval <1m..> [-TaskPrefix <name>]
    .\Register-WallpapersTask.ps1 -Map @{ <mon>='<folder>'; ... } -IntervalMap @{ <mon>='<interval>'; ... }
    .\Register-WallpapersTask.ps1 -Unregister [-TaskPrefix <name>]

PARAMETERS
    -Map          Hashtable of monitor -> folder. Keys are a 0-based index or
                  'Primary' (see .\Get-Monitors.ps1); values are image folders.
    -Interval     Shared interval for every screen: 30m, 2h, 1d (bare number = minutes).
                  Task Scheduler minimum is 1 minute.
    -IntervalMap  Per-monitor intervals, keyed like -Map. Screens missing here fall
                  back to -Interval. At least one of -Interval / -IntervalMap is required.
    -TaskPrefix   Base task name (default: WallpaperChanger). Tasks are "<prefix>_<mon>".
    -Unregister   Remove every task named "<TaskPrefix>_*".
    -Help, -h     Show this help.

EXAMPLES
    .\Register-WallpapersTask.ps1 -Map @{ 0='C:\Nature'; 1='C:\Space' } -Interval 1h
    .\Register-WallpapersTask.ps1 -Map @{ 0='C:\Nature'; 1='C:\Space' } -IntervalMap @{ 0='30m'; 1='2h' }
    .\Register-WallpapersTask.ps1 -Unregister
'@
}

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) { Show-Usage; return }

Import-Module (Join-Path $PSScriptRoot '..\Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Wallpaper.psm1') -Force

if ($Unregister) {
    $tasks = Get-ScheduledTask -TaskName "$TaskPrefix`_*" -ErrorAction SilentlyContinue
    if (-not $tasks) { Write-Host "No tasks matching '$TaskPrefix`_*'."; return }
    foreach ($t in $tasks) {
        Unregister-ScheduledTask -TaskName $t.TaskName -Confirm:$false
        Write-Host "Removed scheduled task '$($t.TaskName)'."
    }
    return
}

if (-not $Map -or $Map.Count -eq 0) { Write-Error 'A non-empty -Map of monitor -> folder is required (or use -Unregister). Run with -Help for usage.'; return }
if (-not $Interval -and (-not $IntervalMap -or $IntervalMap.Count -eq 0)) {
    Write-Error 'Provide -Interval (shared) and/or -IntervalMap (per-monitor). Run with -Help for usage.'
    return
}

$setScript = Join-Path $PSScriptRoot 'Set-Wallpaper.ps1'
$psExe = (Get-Process -Id $PID).Path   # same host (powershell.exe or pwsh.exe) running this script

# Validate everything up front so we don't register a partial set.
$plan = foreach ($key in $Map.Keys) {
    $folder = $Map[$key]
    $raw = if ($IntervalMap -and $IntervalMap.ContainsKey($key)) { $IntervalMap[$key] } else { $Interval }
    if (-not $raw) { throw "No interval for monitor '$key'. Add it to -IntervalMap or set a shared -Interval." }
    $span = ConvertTo-Interval -Interval $raw
    if ($span.TotalMinutes -lt 1) { throw "Monitor '$key': Task Scheduler requires an interval of at least 1 minute." }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { throw "Monitor '$key': folder not found: $folder" }
    [pscustomobject]@{ Key = $key; Folder = $folder; Span = $span; TaskName = "$TaskPrefix`_$key" }
}

# Each monitor gets its own independent scheduled task/process/interval, so a
# monitor can't see at fire time which other monitors share its folder. Work
# that out once, here, from the full -Map, and bake the sibling selector list
# into each task's command line (-GroupMonitors) so Set-Wallpaper.ps1 can still
# split the shared folder's images disjointly per monitor.
$siblingsByFolder = @{}
foreach ($group in ($plan | Group-Object { (Resolve-Path -LiteralPath $_.Folder).Path })) {
    $siblingsByFolder[$group.Name] = @($group.Group.Key)
}

foreach ($p in $plan) {
    $folderKey = (Resolve-Path -LiteralPath $p.Folder).Path
    $siblings = $siblingsByFolder[$folderKey]
    $groupMonitors = if ($siblings.Count -gt 1) { $siblings } else { $null }

    # Launch via the hidden VBScript wrapper so recurring fires never flash a window.
    $action = New-WallpaperTaskAction -PsExe $psExe -Script $setScript -FolderPath $p.Folder -Monitor "$($p.Key)" -GroupMonitors $groupMonitors
    # No -RepetitionDuration: it repeats indefinitely. ([TimeSpan]::MaxValue is
    # rejected by Task Scheduler as an out-of-range XML duration.)
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval $p.Span
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

    Register-ScheduledTask -TaskName $p.TaskName -Action $action -Trigger $trigger `
        -Settings $settings -Description "Rotates monitor $($p.Key)'s wallpaper on an interval." -Force | Out-Null

    Write-Host "Registered '$($p.TaskName)': every $($p.Span), monitor $($p.Key) <- $($p.Folder)"
}

Write-Host "Remove all with: .\Register-WallpapersTask.ps1 -Unregister -TaskPrefix '$TaskPrefix'"
