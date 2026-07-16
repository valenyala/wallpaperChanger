#Requires -Version 5.1
<#
.SYNOPSIS
    Changes the Windows lock screen image once.
.EXAMPLE
    .\Set-LockScreen.ps1 -FolderPath 'C:\Pics'
.EXAMPLE
    .\Set-LockScreen.ps1 -ImagePath 'C:\Pics\one.jpg'
#>
[CmdletBinding(DefaultParameterSetName = 'Folder')]
param(
    [Parameter(Position = 0, ParameterSetName = 'Folder')][string] $FolderPath,
    [Parameter(ParameterSetName = 'Image')][string] $ImagePath,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Set-LockScreen.ps1 - change the Windows lock screen image once.

USAGE
    .\Set-LockScreen.ps1 -FolderPath <path> [-Verbose]
    .\Set-LockScreen.ps1 -ImagePath <path> [-Verbose]

PARAMETERS
    -FolderPath   Folder of images (.jpg .jpeg .png .bmp). Picks the next image
                   from its own shuffle-bag cycle (independent of any monitor's
                   wallpaper rotation) - never the same image twice in a row,
                   every image takes part before the cycle repeats.
    -ImagePath    Set one specific image directly instead of picking from a
                   folder.
    -Verbose      Print which image was set.
    -Help, -h     Show this help.

NOTES
    Windows exposes no per-monitor or slideshow API for the lock screen (unlike
    desktop wallpaper) - this always sets a single static image. Must run from
    a 64-bit PowerShell host; the WinRT API is unsupported from a 32-bit host
    on a 64-bit OS.

EXAMPLES
    .\Set-LockScreen.ps1 -FolderPath 'C:\Pics'
    .\Set-LockScreen.ps1 -ImagePath 'C:\Pics\one.jpg' -Verbose
'@
}

if ($Help -or ($Rest -contains '--help') -or ($FolderPath -in '--help', '-h', '-?', '/?', 'help')) { Show-Usage; return }
if (-not $FolderPath -and -not $ImagePath) { Write-Error 'FolderPath or ImagePath is required. Run with -Help for usage.'; return }

# The WinRT LockScreen API's `[Type, Assembly, ContentType=WindowsRuntime]`
# literal is a Windows PowerShell (.NET Framework) parser feature that
# PowerShell 7 (Core) doesn't support at all - relaunch under Windows
# PowerShell there, same trick Build-WallpaperUI.ps1 uses.
if ($PSVersionTable.PSEdition -eq 'Core') {
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $inner = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($FolderPath) { $inner += '-FolderPath'; $inner += $FolderPath }
    if ($ImagePath)  { $inner += '-ImagePath';  $inner += $ImagePath }
    if ($VerbosePreference -ne 'SilentlyContinue') { $inner += '-Verbose' }
    & $psExe @inner
    return
}

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force
if ($ImagePath) {
    Set-LockScreenImage -ImagePath $ImagePath
    Write-Verbose "LockScreen -> $ImagePath"
} else {
    Update-LockScreen -FolderPath $FolderPath -Verbose:$VerbosePreference | Out-Null
}
