# Core.psm1
# Shared plumbing used by both the wallpaper and lock screen features:
#   - interval string parsing ("30m" / "2h" / "1d")
#   - image folder scanning
#   - random, no-immediate-repeat shuffle-bag selection with on-disk state
#   - the hidden-launcher trick scheduled tasks use to avoid a console flash
# Has no COM/WinRT dependency of its own - Wallpaper.psm1 and LockScreen.psm1
# each import this and layer their own interop on top.

$script:ImageExtensions = @('.jpg', '.jpeg', '.png', '.bmp')
$script:StateDir = Join-Path $env:LOCALAPPDATA 'wallpaperChanger'
$script:StatePath = Join-Path $script:StateDir 'state.json'

# --- Interval parsing --------------------------------------------------------

function ConvertTo-Interval {
    <#
        Parses "<number><unit>" into a TimeSpan.
        Units: m/min/minutes, h/hr/hours, d/day/days. A bare number = minutes.
    #>
    param([Parameter(Mandatory)][string] $Interval)

    $m = [regex]::Match($Interval.Trim(), '^(?<n>\d+(?:\.\d+)?)\s*(?<u>[a-zA-Z]*)$')
    if (-not $m.Success) {
        throw "Invalid interval '$Interval'. Use forms like '30m', '2h', '1d'."
    }
    $n = [double]$m.Groups['n'].Value
    switch -Regex ($m.Groups['u'].Value.ToLower()) {
        '^(m|min|mins|minute|minutes|)$' { return [TimeSpan]::FromMinutes($n) }
        '^(h|hr|hrs|hour|hours)$'        { return [TimeSpan]::FromHours($n) }
        '^(d|day|days)$'                 { return [TimeSpan]::FromDays($n) }
        default { throw "Unknown interval unit '$($m.Groups['u'].Value)'." }
    }
}

# --- Image selection with state ---------------------------------------------

function Get-ImageFiles {
    param([Parameter(Mandatory)][string] $FolderPath)
    if (-not (Test-Path -LiteralPath $FolderPath -PathType Container)) {
        throw "Folder not found: $FolderPath"
    }
    $files = Get-ChildItem -LiteralPath $FolderPath -File |
        Where-Object { $script:ImageExtensions -contains $_.Extension.ToLower() }
    if (-not $files) { throw "No images ($($script:ImageExtensions -join ', ')) in $FolderPath" }
    return $files.FullName
}

function Get-State {
    if (Test-Path -LiteralPath $script:StatePath) {
        # An empty or "null" file parses to $null (ConvertFrom-Json doesn't throw
        # on whitespace in PS7), so fall through to the empty-object default.
        try {
            $parsed = Get-Content -LiteralPath $script:StatePath -Raw | ConvertFrom-Json
            if ($null -ne $parsed) { return $parsed }
        } catch { }
    }
    return [pscustomobject]@{}
}

function Save-State {
    param([Parameter(Mandatory)] $State)
    if (-not (Test-Path -LiteralPath $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    $State | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:StatePath
}

function Reset-WallpaperState {
    <#
        Clears persisted shuffle-bag state (the on-disk queue + last-shown image
        per monitor+folder) so the next Get-NextWallpaper call for that key
        rescans and reshuffles from scratch instead of continuing a stale cycle -
        e.g. one that still queues paths for images since deleted, or hasn't
        picked up ones since added. With no filter, clears every monitor's state;
        -MonitorId restricts the reset to specific monitor ids.
    #>
    param([string[]] $MonitorId)

    if (-not $MonitorId) {
        Save-State -State ([pscustomobject]@{})
        return
    }
    $state = Get-State
    $kept = [pscustomobject]@{}
    foreach ($prop in $state.PSObject.Properties) {
        $ownerId = $prop.Name.Split('|')[0]
        if ($MonitorId -notcontains $ownerId) {
            $kept | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
        }
    }
    Save-State -State $kept
}

function Get-StableHash {
    <#
        A tiny FNV-1a string hash, used only to seed Get-GroupImages' shuffle.
        [string]::GetHashCode() is randomized per process on modern .NET (a DoS
        mitigation), so it can't be used to get separate scheduled-task processes
        to agree on the same "random" split - this hash is deliberately stable.
    #>
    param([Parameter(Mandatory)][string] $Text)
    # 0xFFFFFFFF is parsed as Int32 -1 by PowerShell's literal-type inference, so
    # [uint32]0xFFFFFFFF throws an overflow - use [uint32]::MaxValue instead.
    $hash = [uint32]2166136261
    foreach ($ch in $Text.ToCharArray()) {
        $hash = ($hash -bxor [uint32][int]$ch)
        $hash = ($hash * [uint32]16777619) -band [uint32]::MaxValue
    }
    return $hash
}

function Get-GroupImages {
    <#
        When two or more monitors share the same folder, each independently
        drawing from the full image set means they can show duplicates and the
        rotation feels less varied than the folder actually offers. This splits
        the full (never truncated) image list into as many slices as there are
        monitors in the group and returns just this monitor's slice.

        The split is seeded from the folder path (via Get-StableHash) rather than
        process randomness, so every caller - including a separate scheduled-task
        process per monitor - computes the identical partition without needing to
        coordinate live. Falls back to the full image list if this monitor isn't
        in the group or there aren't enough images to give everyone a slice.
    #>
    param(
        [Parameter(Mandatory)][string[]] $Images,
        [Parameter(Mandatory)][string] $FolderPath,
        [Parameter(Mandatory)][string[]] $GroupMonitorIds,
        [Parameter(Mandatory)][string] $MonitorId
    )
    $ids = @($GroupMonitorIds | Sort-Object -Unique)
    if ($ids.Count -le 1 -or $Images.Count -lt $ids.Count) { return $Images }
    $myIndex = [array]::IndexOf($ids, $MonitorId)
    if ($myIndex -lt 0) { return $Images }

    $seedText = (Resolve-Path -LiteralPath $FolderPath).Path.ToLowerInvariant()
    # Get-StableHash's range exceeds Int32.MaxValue about half the time; fold it
    # down before the [int] cast System.Random's constructor requires.
    $seed = (Get-StableHash -Text $seedText) % [uint32]2147483647
    $rng = [System.Random]::new([int]$seed)
    $shuffled = [System.Collections.Generic.List[string]]::new([string[]]$Images)
    for ($i = $shuffled.Count - 1; $i -gt 0; $i--) {
        $j = $rng.Next($i + 1)
        $tmp = $shuffled[$i]; $shuffled[$i] = $shuffled[$j]; $shuffled[$j] = $tmp
    }

    $groupSize = $ids.Count
    $mine = for ($i = 0; $i -lt $shuffled.Count; $i++) {
        if (($i % $groupSize) -eq $myIndex) { $shuffled[$i] }
    }
    return @($mine)
}

function Get-NextWallpaper {
    <#
        Shuffle-bag selection: shuffles every image in the folder (or, when -Images
        is given, that pre-split slice of it) into a queue and hands out one per
        call until the queue empties, so each image is shown once per cycle. When
        the bag runs out it rescans/reshuffles. The cycle boundary avoids repeating
        the image shown last, so nothing appears twice in a row. The remaining
        queue + last shown persist to disk per monitor+folder, so the cycle
        survives across separate scheduled-task fires. The caller's MonitorId is
        just a state-partition key - the lock screen feature reuses this same
        function under the fixed pseudo id 'LockScreen'.
    #>
    param(
        [Parameter(Mandatory)][string] $FolderPath,
        [Parameter(Mandatory)][string] $MonitorId,
        [string[]] $Images
    )
    $images = if ($PSBoundParameters.ContainsKey('Images')) { @($Images) } else { @(Get-ImageFiles -FolderPath $FolderPath) }
    if (-not $images) { throw "No images ($($script:ImageExtensions -join ', ')) in $FolderPath" }
    $key = '{0}|{1}' -f $MonitorId, (Resolve-Path -LiteralPath $FolderPath).Path

    $state = Get-State
    $entry = $state.$key
    $queue = @()
    $last  = $null
    if ($entry) {
        if ($entry -is [string]) {
            $last = $entry   # back-compat: old state stored just the last path
        } else {
            $last  = $entry.Last
            $queue = @($entry.Queue)
        }
    }

    # Drop queued files that have since been deleted/renamed on disk.
    $queue = @($queue | Where-Object { $images -contains $_ })

    if ($queue.Count -eq 0) {
        # Bag empty: rescan + reshuffle. Keep the boundary from repeating $last.
        $queue = @($images | Get-Random -Count $images.Count)
        if ($queue.Count -gt 1 -and $queue[0] -eq $last) {
            $swap = Get-Random -Minimum 1 -Maximum $queue.Count
            $queue[0], $queue[$swap] = $queue[$swap], $queue[0]
        }
    }

    $choice = $queue[0]
    $rest   = @($queue | Select-Object -Skip 1)
    $state | Add-Member -NotePropertyName $key -NotePropertyValue ([pscustomobject]@{ Queue = $rest; Last = $choice }) -Force
    Save-State -State $state
    return $choice
}

# --- Scheduled-task launch (no console flash) --------------------------------

function New-HiddenLauncher {
    <#
        Writes (once) a tiny VBScript that runs a command line with a fully
        hidden window and returns its path. Scheduled tasks that call
        'powershell.exe -WindowStyle Hidden' directly still flash a console,
        because conhost.exe draws a window before PowerShell can hide it.
        Launching through wscript.exe with window style 0 creates no console
        at all, so nothing flashes on each fire.
    #>
    if (-not (Test-Path -LiteralPath $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    $vbs = Join-Path $script:StateDir 'run-hidden.vbs'
    # Re-quotes each argument so paths with spaces survive, then runs hidden.
    $content = @'
' Auto-generated by Core.psm1 - runs a command with no visible window.
Dim sh, cmd, i
Set sh = CreateObject("WScript.Shell")
cmd = ""
For i = 0 To WScript.Arguments.Count - 1
    If i > 0 Then cmd = cmd & " "
    cmd = cmd & """" & WScript.Arguments(i) & """"
Next
sh.Run cmd, 0, False
'@
    Set-Content -LiteralPath $vbs -Value $content -Encoding ASCII
    return $vbs
}

Export-ModuleMember -Function ConvertTo-Interval, Get-ImageFiles, Get-GroupImages, Get-NextWallpaper, Reset-WallpaperState, New-HiddenLauncher
