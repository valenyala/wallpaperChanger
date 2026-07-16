# UI.LockScreen.psm1
# The lock screen row's non-visual logic: launching the on-unlock task
# registration as an elevated child process, querying whether it's currently
# registered, and setting the image once. Has no direct dependency on
# LockScreen.psm1 - it shells out to Set-LockScreen.ps1/
# Register-LockScreenTask.ps1, same as the command line, rather than calling
# the engine module in-process (see WallpaperUI.ps1 for why: those scripts
# handle the WinRT/pwsh relaunch and elevation concerns themselves).

function Invoke-SetLockScreenNow {
    <#
        Runs Set-LockScreen.ps1 -FolderPath in-process (or via its own
        pwsh-relaunch if this host is PowerShell 7/Core - see Set-LockScreen.ps1).
    #>
    param([Parameter(Mandatory)][string] $FolderPath)
    & (Join-Path $PSScriptRoot '..\LockScreen\Set-LockScreen.ps1') -FolderPath $FolderPath | Out-Null
}

function Invoke-ElevatedLockScreenTask {
    <#
        Runs Register-LockScreenTask.ps1 as a separate elevated process (a UAC
        prompt) since registering its SessionStateChange trigger needs
        Administrator rights this UI process doesn't have. Register-LockScreenTask.ps1
        exits non-zero on every failure path (including a declined UAC prompt
        raising an exception here before a process even starts), so the result
        is read back from the exit code - a hidden elevated child has no
        console to report failure through otherwise. Returns the exit code
        (0 = success).
    #>
    param([Parameter(Mandatory)][string[]] $ScriptArgs)
    $script = Join-Path $PSScriptRoot '..\LockScreen\Register-LockScreenTask.ps1'
    $psExe  = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"") + $ScriptArgs
    $p = Start-Process -FilePath $psExe -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ArgumentList $argList
    return $p.ExitCode
}

function Get-LockScreenTaskState {
    <#
        Whether the on-unlock scheduled task is currently registered, as plain
        data (Text/IsOn) rather than mutating a WPF control directly, so this
        module stays independent of any particular status-label control.
    #>
    param([string] $TaskName = 'WallpaperChangerLockScreen')
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($t) {
        return [pscustomobject]@{ IsOn = $true; Text = 'On (advances every unlock)' }
    }
    return [pscustomobject]@{ IsOn = $false; Text = 'Off' }
}

Export-ModuleMember -Function Invoke-SetLockScreenNow, Invoke-ElevatedLockScreenTask, Get-LockScreenTaskState
