# LockScreen.psm1
# Lock screen feature: WinRT interop (Windows.System.UserProfile.LockScreen) and
# the folder-rotation logic built on top of it. Shuffle-bag selection and the
# hidden-launcher trick live in Core.psm1, shared with Wallpaper.psm1.

# No -Force: see the matching comment in Wallpaper.psm1.
Import-Module (Join-Path $PSScriptRoot '..\Core.psm1')

# Windows.System.UserProfile.LockScreen.SetImageFileAsync is a WinRT API, but -
# unlike most WinRT surfaces - it's part of the "Desktop Extension SDK" and is
# explicitly callable from a plain classic-desktop process: no package identity,
# manifest, or capability declaration needed, and no admin/SYSTEM privilege
# either (it runs as whatever the interactive user is). It IS documented as
# unsupported from a 32-bit host on a 64-bit OS, so that combination is rejected
# up front with a clear error instead of a cryptic COM failure. There's no
# per-monitor or slideshow API for the lock screen - only ever one static image
# - so this reuses Get-NextWallpaper's shuffle-bag under the fixed pseudo
# monitor id 'LockScreen', giving it its own persisted cycle independent of any
# monitor's wallpaper rotation.
function Initialize-LockScreenInterop {
    if ($script:LockScreenInteropReady) { return }
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        throw 'Setting the lock screen image is not supported from a 32-bit PowerShell host on a 64-bit OS. Run this from 64-bit powershell.exe.'
    }
    if ($PSVersionTable.PSEdition -eq 'Core') {
        # The `[Type, Assembly, ContentType=WindowsRuntime]` literal below is a
        # Windows PowerShell (.NET Framework) parser feature; PowerShell 7 (Core)
        # doesn't support it at all ("Unable to find type"), not just at runtime.
        throw 'Setting the lock screen image requires Windows PowerShell 5.1 (not PowerShell 7/Core). Run Set-LockScreen.ps1, which relaunches itself under powershell.exe automatically.'
    }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
    [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime] | Out-Null
    # PowerShell can't `await` a WinRT IAsyncOperation/IAsyncAction directly;
    # WindowsRuntimeSystemExtensions.AsTask(...) projects it to a .NET Task we
    # can Wait() on. Reflection is needed only to pick the right overload/close
    # the generic - the call itself is a normal (blocking) Task.Wait().
    $script:LockScreenAsTaskOfT = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    $script:LockScreenAsTaskAction = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction'
    })[0]
    $script:LockScreenInteropReady = $true
}

function Wait-WinRtOperation {
    param($Operation, [Parameter(Mandatory)][type] $ResultType)
    $task = $script:LockScreenAsTaskOfT.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    $task.Wait(-1) | Out-Null
    return $task.Result
}

function Wait-WinRtAction {
    param($Action)
    $task = $script:LockScreenAsTaskAction.Invoke($null, @($Action))
    $task.Wait(-1) | Out-Null
}

function Set-LockScreenImage {
    <#
        Sets the Windows lock screen background to a single image.
    #>
    param([Parameter(Mandatory)][string] $ImagePath)
    Initialize-LockScreenInterop
    $full = (Resolve-Path -LiteralPath $ImagePath).Path
    $file = Wait-WinRtOperation -Operation ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) -ResultType ([Windows.Storage.StorageFile])
    Wait-WinRtAction -Action ([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($file))
}

function Update-LockScreen {
    <#
        Picks the next image from FolderPath via the same shuffle-bag cycle
        Get-NextWallpaper uses for monitor wallpaper (under the fixed pseudo
        monitor id 'LockScreen', so it never repeats an image back-to-back and
        cycles through every image before repeating, independent of any
        monitor's own rotation) and sets it as the lock screen image.
    #>
    param([Parameter(Mandatory)][string] $FolderPath)
    $image = Get-NextWallpaper -FolderPath $FolderPath -MonitorId 'LockScreen'
    Set-LockScreenImage -ImagePath $image
    Write-Verbose "LockScreen -> $image"
    return $image
}

function New-LockScreenTaskAction {
    <#
        Builds a ScheduledTaskAction that runs Set-LockScreen.ps1 for one folder
        via the hidden VBScript launcher, so recurring fires never flash a window.
        Always targets Windows PowerShell 5.1 (System32\WindowsPowerShell\v1.0)
        directly, regardless of which host registers the task, since the WinRT
        LockScreen API requires it - see Initialize-LockScreenInterop. This skips
        Set-LockScreen.ps1's own pwsh-relaunch hop on every single unlock fire.
    #>
    param(
        [Parameter(Mandatory)][string] $Script,
        [Parameter(Mandatory)][string] $FolderPath
    )
    $vbs     = New-HiddenLauncher
    $wscript = Join-Path $env:WINDIR 'System32\wscript.exe'
    $psExe   = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $inner = @(
        $psExe,
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', $Script,
        '-FolderPath', $FolderPath
    )
    $argument = ('"{0}" ' -f $vbs) + (($inner | ForEach-Object { '"{0}"' -f $_ }) -join ' ')
    return New-ScheduledTaskAction -Execute $wscript -Argument $argument
}

Export-ModuleMember -Function Set-LockScreenImage, Update-LockScreen, New-LockScreenTaskAction
