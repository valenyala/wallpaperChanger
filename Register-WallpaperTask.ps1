#Requires -Version 5.1
<#
.SYNOPSIS
    Registers a Windows Scheduled Task that changes the wallpaper on an interval,
    persisting across reboots without a running window.
.DESCRIPTION
    The task runs Set-Wallpaper.ps1 once per fire. Re-running with the same
    -TaskName replaces the existing task. Use -Unregister to remove it.
.EXAMPLE
    .\Register-WallpaperTask.ps1 -FolderPath 'C:\Pics' -Interval 1h
.EXAMPLE
    .\Register-WallpaperTask.ps1 -Unregister
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string] $FolderPath,
    [Parameter(Position = 1)][string] $Interval,
    [string] $Monitor = 'All',
    [string] $TaskName = 'WallpaperChanger',
    [switch] $Unregister,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Register-WallpaperTask.ps1 - rotate the wallpaper via a persistent Windows Scheduled Task.
The task survives reboots and runs with no window. It invokes Set-Wallpaper.ps1 once per fire.

USAGE
    .\Register-WallpaperTask.ps1 -FolderPath <path> -Interval <1m..> [-Monitor <All|Primary|index>] [-TaskName <name>]
    .\Register-WallpaperTask.ps1 -Unregister [-TaskName <name>]

PARAMETERS
    -FolderPath   Folder of images (.jpg .jpeg .png .bmp). Required to register.
    -Interval     30m, 2h, 1d (bare number = minutes). Task Scheduler minimum is 1 minute.
    -Monitor      All (default), Primary, or a 0-based index (see .\Get-Monitors.ps1).
    -TaskName     Scheduled-task name (default: WallpaperChanger).
    -Unregister   Remove the task instead of creating it.
    -Help, -h     Show this help.

EXAMPLES
    .\Register-WallpaperTask.ps1 -FolderPath 'C:\Pics' -Interval 1h
    .\Register-WallpaperTask.ps1 -FolderPath 'C:\Pics' -Interval 30m -Monitor 1 -TaskName Walls
    .\Register-WallpaperTask.ps1 -Unregister
'@
}

if ($Help -or ($Rest -contains '--help') -or ($FolderPath -in '--help', '-h', '-?', '/?', 'help')) { Show-Usage; return }

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force

if ($Unregister) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Removed scheduled task '$TaskName'."
    return
}

if (-not $FolderPath -or -not $Interval) {
    Write-Error 'FolderPath and Interval are required (or use -Unregister). Run with -Help for usage.'
    return
}

# Validate the interval and folder before committing a task.
$span = ConvertTo-Interval -Interval $Interval
if ($span.TotalMinutes -lt 1) { throw 'Task Scheduler requires an interval of at least 1 minute.' }
if (-not (Test-Path -LiteralPath $FolderPath -PathType Container)) { throw "Folder not found: $FolderPath" }

$setScript = Join-Path $PSScriptRoot 'Set-Wallpaper.ps1'
$psExe = (Get-Process -Id $PID).Path   # same host (powershell.exe or pwsh.exe) running this script
$arguments = @(
    '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
    '-File', "`"$setScript`"",
    '-FolderPath', "`"$FolderPath`"",
    '-Monitor', "`"$Monitor`""
) -join ' '

$action = New-ScheduledTaskAction -Execute $psExe -Argument $arguments
# No -RepetitionDuration: it repeats indefinitely. (TimeSpan]::MaxValue is
# rejected by Task Scheduler as an out-of-range XML duration.)
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval $span
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Settings $settings -Description 'Rotates the desktop wallpaper on an interval.' -Force | Out-Null

Write-Host "Registered task '$TaskName': every $span, folder '$FolderPath', monitor '$Monitor'."
Write-Host "Remove with: .\Register-WallpaperTask.ps1 -Unregister -TaskName '$TaskName'"
