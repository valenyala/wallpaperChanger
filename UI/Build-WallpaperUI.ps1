#Requires -Version 5.1
<#
.SYNOPSIS
    Builds WallpaperUI.exe - a tiny double-clickable launcher for the WPF UI.
.DESCRIPTION
    The .exe does not contain the UI; it is a thin, no-console launcher that
    finds WallpaperUI.ps1 sitting next to it and runs it hidden (so there is no
    PowerShell console window). Keep the .exe in the same folder as the scripts.
    Re-run this any time to regenerate the .exe; WallpaperUI.ps1 stays the source
    of truth.
.EXAMPLE
    .\Build-WallpaperUI.ps1
#>
[CmdletBinding()]
param(
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h')) {
    @'
Build-WallpaperUI.ps1 - compile WallpaperUI.exe, a no-console launcher for the UI.

The .exe launches WallpaperUI.ps1 from the same folder with no console window, so
you can double-click it in File Explorer. It embeds no UI code - the script stays
authoritative; just keep the .exe beside the scripts and rebuild after changes if
you like (only the launcher needs rebuilding, not for UI edits).

USAGE
    .\Build-WallpaperUI.ps1
'@
    return
}

# The launcher: a Windows-subsystem (no console) C# program that locates
# WallpaperUI.ps1 next to itself and starts it hidden. UseShellExecute=false +
# CreateNoWindow=true means the hosting powershell.exe never draws a console;
# -Sta keeps it on an STA thread so the script doesn't relaunch itself.
$launcherSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

static class WallpaperUiLauncher
{
    [STAThread]
    static void Main(string[] args)
    {
        try
        {
            string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
            string script = Path.Combine(dir, "WallpaperUI.ps1");
            if (!File.Exists(script))
            {
                MessageBox.Show(
                    "Cannot find WallpaperUI.ps1 next to this executable.\n\nExpected:\n" + script,
                    "Wallpaper Changer", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            // Pass -Minimized through to the script (e.g. WallpaperUI.exe -Minimized
            // in a startup shortcut) so it starts hidden in the tray.
            string extra = "";
            foreach (string a in args)
            {
                if (a.Equals("-Minimized", StringComparison.OrdinalIgnoreCase) ||
                    a.Equals("--minimized", StringComparison.OrdinalIgnoreCase) ||
                    a.Equals("/minimized", StringComparison.OrdinalIgnoreCase))
                {
                    extra = " -Minimized";
                }
            }
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = "-NoProfile -ExecutionPolicy Bypass -Sta -WindowStyle Hidden -File \"" + script + "\"" + extra,
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = dir
            };
            Process.Start(psi);
        }
        catch (Exception ex)
        {
            MessageBox.Show(ex.Message, "Wallpaper Changer",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
'@

$exePath = Join-Path $PSScriptRoot 'WallpaperUI.exe'

# Add-Type -OutputType WindowsApplication only produces a real Windows-subsystem
# (no-console) .exe under Windows PowerShell (.NET Framework). PowerShell 7 (Core)
# rejects that output type, so relaunch this script under powershell.exe there.
if ($PSVersionTable.PSEdition -eq 'Core') {
    Write-Host 'Building under Windows PowerShell (5.1) for a no-console .exe...'
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath
    return
}

Add-Type -TypeDefinition $launcherSource -Language CSharp `
    -OutputAssembly $exePath -OutputType WindowsApplication `
    -ReferencedAssemblies 'System.Windows.Forms'

Write-Host "Built $exePath"
Write-Host 'Double-click WallpaperUI.exe in File Explorer to open the UI (no console window).'
