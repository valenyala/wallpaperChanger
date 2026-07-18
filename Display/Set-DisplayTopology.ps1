#Requires -Version 5.1
<#
.SYNOPSIS
    Detaches or reattaches a monitor from the Windows desktop via the CCD API
    - the same mechanism as Settings > Display > disconnect. Reversible in
    software once Windows has negotiated the reduced topology at least once
    (see the first-time caveat in -Help), and restores the monitor's desktop
    position on reattach once a correct position has been captured.
.EXAMPLE
    .\Set-DisplayTopology.ps1 -Monitor 1 -State Off
.EXAMPLE
    .\Set-DisplayTopology.ps1 -Monitor 1 -State On
#>
[CmdletBinding()]
param(
    [ValidateSet('On', 'Off')][string] $State,
    [int] $Monitor,
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

function Show-Usage {
    @'
Set-DisplayTopology.ps1 - detach/reattach a monitor via the CCD API.

Detaches (or reattaches) a monitor from the Windows desktop entirely - the same
thing Settings > Display > "Show only on..."/disconnect does. Reversible in
software PROVIDED this exact reduced set of monitors has been negotiated by
Windows at least once before (see the first-time caveat below).

-Monitor (required for both directions - a 0-based index from
.\Get-DisplayTopology.ps1; the same index addresses a monitor whether it's
currently on or off) names which display to detach or reattach.

Detaching rearranges your desktop like unplugging would (other monitors may
shift, windows on the detached one move off it) - the monitor's own backlight
may or may not turn off; that's up to the monitor once it sees no signal. Its
desktop position is captured (keyed by its EDID device path) in
%LOCALAPPDATA%\wallpaperChanger\display-positions.json, so reattaching
restores the same placement - PROVIDED it was already correctly positioned
the last time it was detached. If no position has been captured yet (e.g. the
very first run), Windows picks its own placement instead - check
Settings > Display afterward if that lands in the wrong spot, then detach and
reattach once more to (re)capture the corrected position.

FIRST-TIME CAVEAT (confirmed empirically): the first time you detach a given
monitor, some drivers reject -State Off with an error because Windows has
never negotiated that specific reduced-monitor topology before. If that
happens, detach the same monitor once via Settings > Display (or Win+P), then
reattach it - -State Off/On then keeps working for that monitor going
forward, since Windows has since cached a valid mode solution for it.

USAGE
    .\Set-DisplayTopology.ps1 -Monitor <index> -State Off
    .\Set-DisplayTopology.ps1 -Monitor <index> -State On
'@
}

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h') -or ($Rest -contains 'help')) { Show-Usage; return }
if (-not $State) { Show-Usage; throw '-State is required.' }
if (-not $PSBoundParameters.ContainsKey('Monitor')) { Show-Usage; throw '-Monitor is required.' }

Import-Module (Join-Path $PSScriptRoot 'Display.psm1') -Force
Set-DisplayTopology -State $State -Monitor $Monitor -Verbose
