#Requires -Version 5.1
<#
.SYNOPSIS
    Registers a Windows Scheduled Task that advances the lock screen image to the
    next one in a folder every time the workstation is unlocked.
.DESCRIPTION
    The task fires on a SessionStateChange trigger (StateChange = SessionUnlock,
    the same trigger `schtasks /sc ONUNLOCK` creates) and runs
    Set-LockScreen.ps1 -FolderPath once per unlock. Re-running with the same
    -TaskName replaces the existing task. Use -Unregister to remove it.
.EXAMPLE
    .\Register-LockScreenTask.ps1 -FolderPath 'C:\Pics'
.EXAMPLE
    .\Register-LockScreenTask.ps1 -Unregister
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string] $FolderPath,
    [string] $TaskName = 'WallpaperChangerLockScreen',
    [switch] $Unregister,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Register-LockScreenTask.ps1 - advance the lock screen image on every unlock via
a persistent Windows Scheduled Task. The task survives reboots and runs with no
window. It invokes Set-LockScreen.ps1 -FolderPath once per unlock.

USAGE
    .\Register-LockScreenTask.ps1 -FolderPath <path> [-TaskName <name>]
    .\Register-LockScreenTask.ps1 -Unregister [-TaskName <name>]

PARAMETERS
    -FolderPath   Folder of images (.jpg .jpeg .png .bmp). Required to register.
    -TaskName     Scheduled-task name (default: WallpaperChangerLockScreen).
    -Unregister   Remove the task instead of creating it.
    -Help, -h     Show this help.

NOTES
    The lock screen has no per-monitor or slideshow concept (unlike desktop
    wallpaper) - one image is set, full stop. The task always runs via Windows
    PowerShell 5.1 (powershell.exe), regardless of which host registers it,
    since the WinRT lock-screen API requires it.

    Registering (or unregistering) an on-unlock trigger needs an elevated
    (Administrator) session - unlike Register-WallpaperTask.ps1's interval
    trigger, Task Scheduler rejects SessionStateChange triggers from a
    non-elevated caller with a bare "Access is denied."

EXAMPLES
    .\Register-LockScreenTask.ps1 -FolderPath 'C:\Pics'
    .\Register-LockScreenTask.ps1 -Unregister
'@
}

if ($Help -or ($Rest -contains '--help') -or ($FolderPath -in '--help', '-h', '-?', '/?', 'help')) { Show-Usage; return }

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force

# Unlike the interval trigger in Register-WallpaperTask.ps1, Task Scheduler
# rejects a SessionStateChange trigger from a non-elevated caller outright
# (bare "Access is denied", no partial task left behind) - check up front so
# the error is actionable instead of a raw HRESULT.
# This is invoked both interactively and (from the UI) as a fire-and-forget
# elevated child process whose only feedback channel is its exit code - so
# every failure path here must `exit 1`, not just `return`, or a caller
# reading the process exit code would see a false success.
$isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isElevated) {
    Write-Error 'Registering (or unregistering) an on-unlock lock-screen task requires an elevated (Administrator) PowerShell session. Re-run this script as Administrator.'
    exit 1
}

if ($Unregister) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
    Write-Host "Removed scheduled task '$TaskName'."
    return
}

if (-not $FolderPath) {
    Write-Error 'FolderPath is required (or use -Unregister). Run with -Help for usage.'
    exit 1
}
if (-not (Test-Path -LiteralPath $FolderPath -PathType Container)) { throw "Folder not found: $FolderPath" }

$setScript = Join-Path $PSScriptRoot 'Set-LockScreen.ps1'
$action = New-LockScreenTaskAction -Script $setScript -FolderPath $FolderPath

$triggerClass = Get-CimClass -Namespace root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskSessionStateChangeTrigger
$trigger = New-CimInstance -CimClass $triggerClass -ClientOnly -Property @{
    StateChange = 8   # TASK_SESSION_UNLOCK (taskschd.h TASK_SESSION_STATE_CHANGE_TYPE)
    Enabled     = $true
}
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

# -ErrorAction Stop: Register-ScheduledTask's CIM errors (e.g. Access is
# denied) are non-terminating by default, which would otherwise fall through
# to the "Registered" message below despite no task actually being created.
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Settings $settings -Description 'Advances the lock screen image on every workstation unlock.' `
    -Force -ErrorAction Stop | Out-Null

Write-Host "Registered task '$TaskName': on unlock, folder '$FolderPath'."
Write-Host "Remove with: .\Register-LockScreenTask.ps1 -Unregister -TaskName '$TaskName'"
