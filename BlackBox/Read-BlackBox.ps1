# Read-BlackBox.ps1 v0.1
<#
Read-BlackBox.ps1 v0.1
Guam SDA Clinic - reads BlackBox logs and shows what a PC was doing before each unexpected restart.
READ-ONLY. It never changes a log.

WHERE THE LOGS ARE
  On each PC:        C:\ProgramData\BlackBox\Logs\BlackBox_yyyyMMdd.log     (read over the admin share: \\PC\C$\...)
  On the upload share (as a domain admin):
      Black-Box_<PC>_last.txt        the last 8 KB of log lines, rewritten every 15 s from memory
      Black-Box_<PC>.txt             the last 2 hours of log lines, rewritten every 5 minutes
      Black-Box_<PC>_incident_*.txt  one file per unexpected restart, with Windows' own evidence
  Use -Path to read any of these.

WHAT IT SHOWS
  For every UNCLEAN-RESTART line in the logs: the last heartbeat, then the samples before it (the last -Minutes
  minutes), with anything out of the ordinary marked "!" (disk latency 100 ms or more, disk queue 4 or more,
  a log flush of 1 second or more, free memory under 500 MB, commit 90% or more, CPU 90% or more, gateway or DNS
  failure or slow). Then the Critical/Error/Warning events in the same window and Windows' evidence after the restart.
  Without any restart it shows an overview of the odd samples in the whole range.

SWITCHES
  -Computer <name>   read \\<name>\C$\ProgramData\BlackBox\Logs
  -Path <paths>      read these files or folders instead (the share files, or copies)
  -Days <n>          how many days of logs to read (default 3, from the log file names)
  -Minutes <n>       minutes before the last heartbeat to show for each restart (default 30)
  -At "<date time>"  show the window around this time instead of looking for restarts
  -ShowAll           print every sample in the window, not only the last 24
  -LogDir <folder>   where the report is saved (default: a Logs folder beside this script)

Exit code: 0 done, 3 could not run.
v0.1: first build. Not run before delivery.
#>
[CmdletBinding()]
param(
    [string]$Computer,
    [string[]]$Path,
    [int]$Days = 3,
    [int]$Minutes = 30,
    [datetime]$At,
    [switch]$ShowAll,
    [string]$LogDir
)
if ($PSVersionTable.PSVersion.Major -lt 7) { Write-Host 'Read-BlackBox needs PowerShell 7.' -ForegroundColor Red; exit 3 }
$ErrorActionPreference = 'Continue'
$script:Version = '0.1'
$haveAt = $PSBoundParameters.ContainsKey('At')
if ($Days -lt 1) { $Days = 1 }
if ($Minutes -lt 1) { $Minutes = 1 }
$script:Here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Here)) { $script:Here = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $script:Here 'Logs' }
$script:LogFile = ''
$script:LogOk = $false
try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null }
    $script:LogFile = Join-Path $LogDir ('Read-BlackBox_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Set-Content -LiteralPath $script:LogFile -Value ('Read-BlackBox v{0}  {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII -ErrorAction Stop
    $script:LogOk = $true
}
catch { Write-Host 'WARNING: the report cannot be saved; it is shown on screen only.' -ForegroundColor Yellow }

function Say {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    if ($script:LogOk) { try { Add-Content -LiteralPath $script:LogFile -Value $Text -Encoding ASCII -ErrorAction Stop } catch { $script:LogOk = $false } }
}
function Head {
    param([string]$Text)
    Say ''
    Say ('=' * 110) 'DarkCyan'
    Say $Text 'Cyan'
    Say ('=' * 110) 'DarkCyan'
}
function Pad {
    param([string]$S, [int]$W)
    if ($null -eq $S) { $S = '' }
    if ($S.Length -gt $W) { return $S.Substring(0, $W - 1) + '~' }
    return $S.PadRight($W)
}
function Read-Shared {
    param([string]$File)
    $res = [System.Collections.Generic.List[string]]::new()
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($File, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
        $sr = [System.IO.StreamReader]::new($fs, [System.Text.Encoding]::ASCII)
        while ($null -ne ($l = $sr.ReadLine())) { if ($l.Length -gt 0) { $res.Add($l) } }
    }
    catch { Say ('  Cannot read {0}: {1}' -f $File, (([string]$_.Exception.Message) -replace '\s+', ' ')) 'Yellow' }
    finally { if ($fs) { $fs.Dispose() } }
    return $res
}
function Get-Kv {
    param([string]$Text)
    $h = @{}
    foreach ($m in [regex]::Matches($Text, '(\w+)=(\S+)')) { $h[$m.Groups[1].Value] = $m.Groups[2].Value }
    return $h
}
function Get-Num {
    param($H, [string]$K)
    if (-not $H.ContainsKey($K)) { return $null }
    $o = 0.0
    if ([double]::TryParse([string]$H[$K], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$o)) { return $o }
    return $null
}
function Get-Median {
    param([double[]]$V)
    $a = @($V | Sort-Object)
    if ($a.Count -eq 0) { return $null }
    $m = [int][math]::Floor($a.Count / 2)
    if ($a.Count % 2 -eq 1) { return $a[$m] }
    return (($a[$m - 1] + $a[$m]) / 2)
}
function Get-Marks {
    param($H)
    $m = [System.Collections.Generic.List[string]]::new()
    $dr = Get-Num $H 'dskr'; if ($null -ne $dr -and $dr -ge 100) { $m.Add('disk read ' + $dr + ' ms') }
    $dw = Get-Num $H 'dskw'; if ($null -ne $dw -and $dw -ge 100) { $m.Add('disk write ' + $dw + ' ms') }
    $dq = Get-Num $H 'dskq'; if ($null -ne $dq -and $dq -ge 4) { $m.Add('disk queue ' + $dq) }
    $fl = Get-Num $H 'flush'; if ($null -ne $fl -and $fl -ge 1000) { $m.Add('log flush ' + $fl + ' ms') }
    $mf = Get-Num $H 'memfree'; if ($null -ne $mf -and $mf -lt 500) { $m.Add('free memory ' + $mf + ' MB') }
    $cm = Get-Num $H 'commit'; if ($null -ne $cm -and $cm -ge 90) { $m.Add('commit ' + $cm + '%') }
    $cp = Get-Num $H 'cpu'; if ($null -ne $cp -and $cp -ge 90) { $m.Add('cpu ' + $cp + '%') }
    if ($H.ContainsKey('gw')) { if ($H['gw'] -eq 'fail') { $m.Add('gateway ping failed') } else { $g = Get-Num $H 'gw'; if ($null -ne $g -and $g -ge 100) { $m.Add('gateway ' + $g + ' ms') } } }
    if ($H.ContainsKey('dns')) { if ($H['dns'] -eq 'fail') { $m.Add('DNS failed') } else { $d = Get-Num $H 'dns'; if ($null -ne $d -and $d -ge 500) { $m.Add('DNS ' + $d + ' ms') } } }
    return $m
}

Head ('Read-BlackBox v{0}  -  {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
$files = [System.Collections.Generic.List[string]]::new()
if ($Path -and @($Path).Count -gt 0) {
    foreach ($p in @($Path)) {
        if (Test-Path -LiteralPath $p -PathType Container) { foreach ($f in @(Get-ChildItem -LiteralPath $p -File | Where-Object { $_.Extension -in '.log', '.txt' })) { $files.Add($f.FullName) } }
        elseif (Test-Path -LiteralPath $p) { $files.Add((Resolve-Path -LiteralPath $p).Path) }
        else { Say ('  Not found: {0}' -f $p) 'Yellow' }
    }
}
elseif ($Computer) {
    $dir = '\\{0}\C$\ProgramData\BlackBox\Logs' -f $Computer
    if (-not (Test-Path -LiteralPath $dir)) { Say ('  Cannot reach {0} (PC off, no rights, or BlackBox not installed).' -f $dir) 'Red'; exit 3 }
    $limit = (Get-Date).Date.AddDays(-($Days - 1))
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter 'BlackBox_*.log' | Sort-Object Name)) {
        $d = [datetime]::MinValue
        if ($f.BaseName.Length -ge 17 -and [datetime]::TryParseExact($f.BaseName.Substring(9, 8), 'yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$d)) { if ($d -ge $limit) { $files.Add($f.FullName) } }
    }
}
else { Say '  Give -Computer <name> or -Path <files or folders>.' 'Red'; exit 3 }
if ($files.Count -eq 0) { Say '  No log files to read.' 'Red'; exit 3 }
Say ('  Reading {0} file(s):' -f $files.Count)
foreach ($f in $files) { Say ('    ' + $f) 'DarkGray' }

$rx = '^(?<t>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) (?<k>[SEN]) ?(?<rest>.*)$'
$recs = [System.Collections.Generic.List[object]]::new()
foreach ($f in $files) {
    foreach ($l in (Read-Shared $f)) {
        $m = [regex]::Match($l, $rx)
        if (-not $m.Success) { continue }
        $t = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($m.Groups['t'].Value, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$t)) { continue }
        $recs.Add([pscustomobject]@{ Time = $t; Kind = $m.Groups['k'].Value; Text = $m.Groups['rest'].Value })
    }
}
$recs = [System.Collections.Generic.List[object]]@($recs | Sort-Object Time)
$samples = @($recs | Where-Object { $_.Kind -eq 'S' })
Say ('  {0} line(s): {1} samples, {2} events, {3} notes, from {4} to {5}' -f $recs.Count, $samples.Count, @($recs | Where-Object { $_.Kind -eq 'E' }).Count, @($recs | Where-Object { $_.Kind -eq 'N' }).Count, $(if ($recs.Count) { $recs[0].Time.ToString('yyyy-MM-dd HH:mm') } else { '-' }), $(if ($recs.Count) { $recs[$recs.Count - 1].Time.ToString('yyyy-MM-dd HH:mm') } else { '-' }))
if ($recs.Count -eq 0) { exit 3 }

function Show-Window {
    param([datetime]$Beat, [datetime]$Start, [datetime]$End, [string]$Title)
    Head $Title
    $win = @($samples | Where-Object { $_.Time -ge $Start -and $_.Time -le $End })
    if ($win.Count -eq 0) { Say '  No samples in this window (the service was not running, or the logs were pruned).' 'Yellow'; return }
    $kv = @(foreach ($s in $win) { [pscustomobject]@{ Time = $s.Time; H = (Get-Kv $s.Text); Raw = $s.Text } })
    $last = $win[$win.Count - 1]
    Say ('  {0} sample(s) between {1} and {2}.  The last sample is {3}.' -f $win.Count, $Start.ToString('HH:mm:ss'), $End.ToString('HH:mm:ss'), $last.Time.ToString('HH:mm:ss')) 'White'
    $gapAfter = ($End - $last.Time).TotalSeconds
    if ($gapAfter -gt 40) { Say ('  Nothing was recorded for the last {0:N0} seconds before the end of the window.' -f $gapAfter) 'Yellow' }
    Say ''
    Say '  Summary of the window (minimum / median / maximum):' 'White'
    foreach ($k in @('cpu', 'dpc', 'int', 'memfree', 'commit', 'npool', 'ppool', 'hnd', 'pgin', 'dskr', 'dskw', 'dskq', 'dskbusy', 'flush', 'gw', 'dns')) {
        $vals = @($kv | ForEach-Object { Get-Num $_.H $k } | Where-Object { $null -ne $_ })
        if ($vals.Count -eq 0) { continue }
        $mn = ($vals | Measure-Object -Minimum).Minimum
        $mx = ($vals | Measure-Object -Maximum).Maximum
        $md = Get-Median ([double[]]$vals)
        $fails = 0
        if ($k -in 'gw', 'dns') { $fails = @($kv | Where-Object { $_.H.ContainsKey($k) -and $_.H[$k] -eq 'fail' }).Count }
        $extra = ''
        if ($fails -gt 0) { $extra = ('   ({0} failed)' -f $fails) }
        if ($k -in 'npool', 'ppool', 'hnd') { $first = @($vals)[0]; $lastv = @($vals)[$vals.Count - 1]; $extra = ('   first {0}  last {1}  change {2}' -f $first, $lastv, ($lastv - $first)) }
        Say ('      {0,-8} {1,10:N1} {2,10:N1} {3,10:N1}{4}' -f $k, $mn, $md, $mx, $extra) 'Gray'
    }
    $users = @($kv | ForEach-Object { $_.H['user'] } | Where-Object { $_ } | Sort-Object -Unique)
    if ($users.Count -gt 0) { Say ('      signed-in user(s): {0}' -f ($users -join ', ')) 'DarkGray' }
    $tops = @($kv | ForEach-Object { $_.H['top'] } | Where-Object { $_ -and $_ -ne '-' } | ForEach-Object { ($_ -split ',')[0] -split ':' | Select-Object -First 1 } | Group-Object | Sort-Object Count -Descending | Select-Object -First 4)
    if ($tops.Count -gt 0) { Say ('      busiest process most often: {0}' -f (($tops | ForEach-Object { '{0} x{1}' -f $_.Name, $_.Count }) -join ', ')) 'DarkGray' }
    Say ''
    $show = $kv
    if (-not $ShowAll -and $kv.Count -gt 24) { $show = @($kv | Select-Object -Last 24); Say ('  The last 24 samples (use -ShowAll for all {0}):' -f $kv.Count) 'White' }
    else { Say '  Samples:' 'White' }
    Say ('  {0} {1} {2} {3} {4} {5} {6} {7}' -f (Pad 'time' 9), (Pad 'cpu' 5), (Pad 'memfree' 8), (Pad 'dskr/w ms' 11), (Pad 'q' 3), (Pad 'flush' 6), (Pad 'gw/dns' 9), 'top process') 'DarkCyan'
    foreach ($s in $show) {
        $h = $s.H
        $marks = @(Get-Marks $h)
        $col = 'Gray'
        if ($marks.Count -gt 0) { $col = 'Yellow' }
        $topP = $h['top']
        $flag = ''
        if ($marks.Count -gt 0) { $flag = '  ! ' + ($marks -join '; ') }
        Say ('  {0} {1} {2} {3} {4} {5} {6} {7}{8}' -f (Pad $s.Time.ToString('HH:mm:ss') 9), (Pad ([string]$h['cpu']) 5), (Pad ([string]$h['memfree']) 8), (Pad ('{0}/{1}' -f $h['dskr'], $h['dskw']) 11), (Pad ([string]$h['dskq']) 3), (Pad ([string]$h['flush']) 6), (Pad ('{0}/{1}' -f $h['gw'], $h['dns']) 9), $topP, $flag) $col
    }
    $odd = @($kv | Where-Object { @(Get-Marks $_.H).Count -gt 0 })
    Say ''
    Say ('  Samples marked "!" in this window: {0} of {1}' -f $odd.Count, $kv.Count) 'White'
    $ev = @($recs | Where-Object { $_.Kind -eq 'E' -and $_.Time -ge $Start -and $_.Time -le $End.AddMinutes(2) })
    Say ''
    Say ('  Events logged in the window (Critical/Error/Warning, WHEA, power): {0}' -f $ev.Count) 'White'
    $grp = @($ev | Group-Object { ($_.Text -split '\|')[0..2] -join '|' } | Sort-Object Count -Descending | Select-Object -First 12)
    foreach ($g in $grp) {
        $first = $g.Group[0]
        $lvl = ($first.Text -split '\|')[3]
        $col = 'Gray'
        if ($lvl -in 'CRIT', 'ERROR') { $col = 'Red' } elseif ($lvl -eq 'WARN') { $col = 'Yellow' }
        $desc = (($first.Text -split '\|', 5)[4])
        if ($desc.Length -gt 100) { $desc = $desc.Substring(0, 100) }
        Say ('      {0,-5} x{1,-3} first {2}  {3}  {4}' -f $lvl, $g.Count, $first.Time.ToString('HH:mm:ss'), $g.Name, $desc) $col
    }
    $nn = @($recs | Where-Object { $_.Kind -eq 'N' -and $_.Time -ge $Start -and $_.Time -le $End.AddMinutes(12) -and $_.Text -match '^(DISKSTALL|SESSION|POWER|NET |HEALTH|LOGGING|UPLOAD-FAIL|SAMPLE-ERROR)' })
    if ($nn.Count -gt 0) {
        Say ''
        Say '  Notes in or just after the window:' 'White'
        foreach ($n in ($nn | Select-Object -First 25)) { Say ('      {0}  {1}' -f $n.Time.ToString('HH:mm:ss'), $n.Text) 'Gray' }
    }
}

if ($haveAt) {
    Show-Window -Beat $At -Start $At.AddMinutes(-$Minutes) -End $At.AddMinutes(1) -Title ('Window around {0}' -f $At.ToString('yyyy-MM-dd HH:mm:ss'))
}
else {
    $inc = @($recs | Where-Object { $_.Kind -eq 'N' -and $_.Text -match '^UNCLEAN-RESTART' })
    Head ('Unexpected restarts recorded: {0}' -f $inc.Count)
    if ($inc.Count -eq 0) {
        Say '  No UNCLEAN-RESTART line in these logs.' 'Green'
        Say '  Overview of the odd samples in the whole range:' 'White'
        $odd = @($samples | ForEach-Object { [pscustomobject]@{ Time = $_.Time; M = @(Get-Marks (Get-Kv $_.Text)) } } | Where-Object { $_.M.Count -gt 0 })
        Say ('  {0} of {1} samples were marked.' -f $odd.Count, $samples.Count)
        foreach ($o in ($odd | Select-Object -First 30)) { Say ('      {0}  {1}' -f $o.Time.ToString('yyyy-MM-dd HH:mm:ss'), ($o.M -join '; ')) 'Yellow' }
        $stall = @($recs | Where-Object { $_.Kind -eq 'N' -and $_.Text -match '^DISKSTALL' })
        if ($stall.Count -gt 0) { Say ('  DISKSTALL notes (a log write plus flush took 3 s or more): {0}' -f $stall.Count) 'Red'; foreach ($s in ($stall | Select-Object -First 10)) { Say ('      {0}  {1}' -f $s.Time.ToString('yyyy-MM-dd HH:mm:ss'), $s.Text) 'Red' } }
    }
    foreach ($i in $inc) {
        $m = [regex]::Match($i.Text, 'last_heartbeat=(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)')
        $beat = $i.Time
        if ($m.Success) { $beat = [datetime]::ParseExact($m.Groups[1].Value, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) }
        Show-Window -Beat $beat -Start $beat.AddMinutes(-$Minutes) -End $beat.AddSeconds(30) -Title ('Restart noticed {0}   last heartbeat {1}' -f $i.Time.ToString('yyyy-MM-dd HH:mm:ss'), $beat.ToString('HH:mm:ss'))
        $after = @($recs | Where-Object { $_.Kind -eq 'N' -and $_.Time -ge $i.Time -and $_.Time -le $i.Time.AddMinutes(15) -and $_.Text -match '^(POSTBOOT|BOOT-EVIDENCE|DUMP-FILE|UPLOAD)' })
        Say ''
        Say '  After the restart (the recorder asks Windows what it logged, and looks for dump files):' 'White'
        if ($after.Count -eq 0) { Say '      nothing recorded yet (the check runs about 3 and 10 minutes after boot)' 'DarkGray' }
        foreach ($a in $after) {
            $col = 'Gray'
            if ($a.Text -match 'CONFIRMED by Windows') { $col = 'Red' } elseif ($a.Text -match 'NOT CONFIRMED') { $col = 'Yellow' }
            Say ('      {0}  {1}' -f $a.Time.ToString('HH:mm:ss'), $a.Text) $col
        }
    }
}
if ($script:LogOk) { Say ''; Say ('  Report saved: {0}' -f $script:LogFile) 'DarkGray' }
exit 0
