#Requires -Version 5.1
<#
.SYNOPSIS
    Registers WallpaperSaver.scr (multi-monitor slideshow) as the active
    Windows screensaver, or removes it.
.DESCRIPTION
    Points HKCU:\Control Panel\Desktop\SCRNSAVE.EXE at the .scr (building it
    first if needed), sets the idle timeout, and writes the saver's fallback
    config (%LOCALAPPDATA%\wallpaperChanger\saver-settings.json). Per-monitor
    folders come from the Wallpaper UI's saved settings automatically; the
    -DefaultFolder here is only the fallback for monitors without one.
.EXAMPLE
    .\Set-Screensaver.ps1 -Timeout 10m -IntervalSeconds 15
.EXAMPLE
    .\Set-Screensaver.ps1 -DefaultFolder 'C:\Pics' -Test
.EXAMPLE
    .\Set-Screensaver.ps1 -Unregister
#>
[CmdletBinding()]
param(
    [string] $DefaultFolder,
    [int]    $IntervalSeconds,
    [string] $Timeout,
    [switch] $RequirePassword,
    [switch] $Test,
    [switch] $Unregister,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Set-Screensaver.ps1 - make WallpaperSaver.scr (slideshow on EVERY monitor) the active screensaver.

Each monitor uses the folder saved for it in the Wallpaper UI; -DefaultFolder is the
fallback for monitors without one. Builds the .scr first if it does not exist yet.

USAGE
    .\Set-Screensaver.ps1 [-Timeout <5m..>] [-IntervalSeconds <n>] [-DefaultFolder <path>]
                          [-RequirePassword] [-Test]
    .\Set-Screensaver.ps1 -Unregister

PARAMETERS
    -Timeout          Idle time before the saver starts: 10m, 1h... (min 1 minute).
                      Default: keep the current Windows setting (or 10m if unset).
    -IntervalSeconds  Seconds each image stays on screen (default 10; kept if already set).
    -DefaultFolder    Fallback image folder for monitors with no saved UI folder.
    -RequirePassword  Show the logon screen on resume.
    -Test             Launch the screensaver immediately after registering (move mouse to exit).
    -Unregister       Set the Windows screensaver back to (None).
    -Help, -h         Show this help.

EXAMPLES
    .\Set-Screensaver.ps1 -Timeout 10m
    .\Set-Screensaver.ps1 -DefaultFolder 'C:\Pics' -IntervalSeconds 20 -Test
    .\Set-Screensaver.ps1 -Unregister
'@
}

if ($Help -or ($Rest -contains '--help') -or ($DefaultFolder -in '--help', '-h', '-?', '/?', 'help')) { Show-Usage; return }

$desktopKey   = 'HKCU:\Control Panel\Desktop'
$settingsDir  = Join-Path $env:LOCALAPPDATA 'wallpaperChanger'
$settingsPath = Join-Path $settingsDir 'saver-settings.json'

if ($Unregister) {
    if ((Get-ItemProperty -Path $desktopKey).PSObject.Properties['SCRNSAVE.EXE']) {
        Remove-ItemProperty -Path $desktopKey -Name 'SCRNSAVE.EXE'
    }
    Write-Host 'Screensaver set to (None). Pick another in Settings > Personalization > Lock screen.'
    return
}

Import-Module (Join-Path $PSScriptRoot 'WallpaperEngine.psm1') -Force

$scr = Join-Path $PSScriptRoot 'WallpaperSaver.scr'
if (-not (Test-Path -LiteralPath $scr)) {
    & (Join-Path $PSScriptRoot 'Build-WallpaperSaver.ps1')
    if (-not (Test-Path -LiteralPath $scr)) { throw "Build failed: $scr not found." }
}

if ($DefaultFolder -and -not (Test-Path -LiteralPath $DefaultFolder -PathType Container)) {
    throw "Folder not found: $DefaultFolder"
}

# Idle timeout: use -Timeout if given, else keep the current Windows value.
if ($Timeout) {
    $span = ConvertTo-Interval -Interval $Timeout
    if ($span.TotalSeconds -lt 60) { throw 'Windows requires a screensaver timeout of at least 1 minute.' }
    $timeoutSecs = [int]$span.TotalSeconds
} else {
    $current = (Get-ItemProperty -Path $desktopKey).ScreenSaveTimeOut
    $timeoutSecs = if ($current) { [int]$current } else { 600 }
}

# Merge saver-settings.json: only overwrite fields that were passed.
$cfg = @{ IntervalSeconds = 10 }
if (Test-Path -LiteralPath $settingsPath) {
    try {
        (Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json).PSObject.Properties |
            ForEach-Object { $cfg[$_.Name] = $_.Value }
    } catch { }
}
if ($PSBoundParameters.ContainsKey('IntervalSeconds')) { $cfg.IntervalSeconds = $IntervalSeconds }
if ($PSBoundParameters.ContainsKey('DefaultFolder'))   { $cfg.DefaultFolder   = $DefaultFolder }
if (-not (Test-Path -LiteralPath $settingsDir)) {
    New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null
}
$cfg | ConvertTo-Json | Set-Content -LiteralPath $settingsPath

Set-ItemProperty -Path $desktopKey -Name 'SCRNSAVE.EXE' -Value $scr
Set-ItemProperty -Path $desktopKey -Name 'ScreenSaveActive' -Value '1'
Set-ItemProperty -Path $desktopKey -Name 'ScreenSaveTimeOut' -Value "$timeoutSecs"
Set-ItemProperty -Path $desktopKey -Name 'ScreenSaverIsSecure' -Value $(if ($RequirePassword) { '1' } else { '0' })

# The session caches the timeout/active flags; SystemParametersInfo applies them
# now without a logoff (SPIF_UPDATEINIFILE | SPIF_SENDWININICHANGE = 3).
if (-not ('WallpaperSaver.Spi' -as [type])) {
    Add-Type -Namespace WallpaperSaver -Name Spi -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)]
public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, IntPtr pvParam, uint fWinIni);
'@
}
[void][WallpaperSaver.Spi]::SystemParametersInfo(0x000F, $timeoutSecs, [IntPtr]::Zero, 3)  # SPI_SETSCREENSAVETIMEOUT
[void][WallpaperSaver.Spi]::SystemParametersInfo(0x0011, 1, [IntPtr]::Zero, 3)             # SPI_SETSCREENSAVEACTIVE

$mins = [Math]::Round($timeoutSecs / 60, 1)
Write-Host "Registered WallpaperSaver.scr: fires after $mins min idle, $($cfg.IntervalSeconds)s per image."
Write-Host "Per-monitor folders come from the Wallpaper UI settings$(if ($cfg.DefaultFolder) { "; fallback: $($cfg.DefaultFolder)" })."
Write-Host 'Remove with: .\Set-Screensaver.ps1 -Unregister'

if ($Test) {
    # CreateProcess directly (no ShellExecute): the .scr "open" verb varies by system.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $scr
    $psi.Arguments = '/s'
    $psi.UseShellExecute = $false
    [void][System.Diagnostics.Process]::Start($psi)
    Write-Host 'Screensaver launched for testing - move the mouse to exit.'
}
