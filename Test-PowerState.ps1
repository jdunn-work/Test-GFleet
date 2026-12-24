# Test-PowerState.ps1 v0.1
<#
Test-PowerState.ps1 v0.1
Guam SDA Clinic - shows which computers named *g (or any list you give) are powered ON or OFF right now.
READ-ONLY and fast (a few seconds for 55 PCs). It only pings and tries to connect; nothing is changed on any PC.

HOW IT DECIDES
  1. Reads the computer accounts from Active Directory (enabled accounts matching -NameFilter, default *g).
  2. Finds each PC's IP address: the DNS record first; if there is none, a name-only lookup (NetBIOS/LLMNR);
     if you give -DhcpServer, the DHCP lease table too (needs the DhcpServer PowerShell module from RSAT).
  3. Pings it and tries TCP 5985 (WinRM) and TCP 445 (file sharing).

STATES
  ON            answers on 5985, so Test-GFleet and the Deploy tools can reach it
  ON_NO_WINRM   answers ping or 445 but not 5985: it is on, but WinRM is closed or the firewall blocks it
  OFF           has an IP address but nothing answers: powered off, asleep, unplugged, or blocking everything
  NO_DNS        no address found anywhere. It can be on with a missing DNS record, or off for so long that
                DNS scavenging removed the record. The "last logon" column helps tell which.

  The Note column says when a PC was found by something other than its DNS record.
  "Last logon" comes from Active Directory's lastLogonTimestamp, which Windows updates only about every 14 days,
  so it is a rough "last seen", not an exact time.

SWITCHES
  -Computer <names>        Check only these PCs
  -ComputerList <file>     One PC name per line (; or # starts a comment)
  -NameFilter <pattern>    AD name pattern when no names are given (default *g). Letters, digits, - _ and * only.
  -DhcpServer <name>       Also read the DHCP lease table from this server (helps with NO_DNS PCs)
  -WatchMinutes <n>        Keep checking every -WatchIntervalSeconds and print each PC that changes state, until
                           every PC is on, or the time is up, or you press Ctrl+C
  -WatchIntervalSeconds <n>  Default 60
  -ThrottleLimit <n>       PCs tested at the same time (default 64)
  -TimeoutMs <n>           Wait per ping or connect (default 1500)
  -LogDir <folder>         Where the .log and .csv go (default: a Logs folder beside this script)
Needs PowerShell 7. Exit code: 0 every PC is on, 1 at least one is not, 3 could not run.
v0.1: first build. Not run before delivery: expect to send back the log if something misbehaves.
#>
[CmdletBinding()]
param(
    [string[]]$Computer,
    [string]$ComputerList,
    [string]$NameFilter = '*g',
    [string]$DhcpServer,
    [int]$WatchMinutes = 0,
    [int]$WatchIntervalSeconds = 60,
    [int]$ThrottleLimit = 64,
    [int]$TimeoutMs = 1500,
    [string]$LogDir
)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Host 'Test-PowerState needs PowerShell 7. Start it with your ps7 command, or use Test-PowerState.cmd.' -ForegroundColor Red
    exit 3
}
$ErrorActionPreference = 'Continue'
$script:Version = '0.1'
if ($ThrottleLimit -lt 1) { $ThrottleLimit = 1 }
if ($TimeoutMs -lt 200) { $TimeoutMs = 200 }
if ($WatchMinutes -lt 0) { $WatchMinutes = 0 }
if ($WatchMinutes -gt 720) { $WatchMinutes = 720 }
if ($WatchIntervalSeconds -lt 10) { $WatchIntervalSeconds = 10 }
if ($NameFilter -notmatch '^[A-Za-z0-9*_-]+$') { Write-Host 'NameFilter may contain only letters, digits, - _ and *.' -ForegroundColor Red; exit 3 }
$script:Here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Here)) { $script:Here = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $script:Here 'Logs' }
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$script:LogFile = ''
$script:CsvFile = ''
$script:LogOk = $false
try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null }
    $script:LogFile = Join-Path $LogDir ('Test-PowerState_{0}.log' -f $stamp)
    $script:CsvFile = Join-Path $LogDir ('Test-PowerState_{0}.csv' -f $stamp)
    Set-Content -LiteralPath $script:LogFile -Value ('Test-PowerState v{0}  log started {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII -ErrorAction Stop
    $script:LogOk = $true
}
catch { Write-Host ('WARNING: cannot write to {0}. Results are shown on screen only.' -f $LogDir) -ForegroundColor Yellow }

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
function Get-Short {
    param([string]$N)
    return (([string]$N -split '\.')[0]).Trim()
}

function Get-AdComputers {
    param([string[]]$Names, [string]$Filter)
    $out = [System.Collections.Generic.List[object]]::new()
    Add-Type -AssemblyName System.DirectoryServices -ErrorAction Stop
    $ds = [System.DirectoryServices.DirectorySearcher]::new()
    if ($Names -and @($Names).Count -gt 0) {
        $parts = (@($Names) | ForEach-Object { '(name={0})' -f (Get-Short $_) }) -join ''
        $ds.Filter = ('(&(objectCategory=computer)(|{0}))' -f $parts)
    }
    else {
        $ds.Filter = ('(&(objectCategory=computer)(name={0})(!(userAccountControl:1.2.840.113556.1.4.803:=2)))' -f $Filter)
    }
    $ds.PageSize = 500
    foreach ($pn in @('name', 'dnshostname', 'operatingsystem', 'lastlogontimestamp', 'whencreated', 'distinguishedname', 'useraccountcontrol')) { [void]$ds.PropertiesToLoad.Add($pn) }
    $rs = $ds.FindAll()
    foreach ($r in $rs) {
        $nm = [string]$r.Properties['name'][0]
        $fq = $nm
        if ($r.Properties['dnshostname'].Count -gt 0) { $fq = [string]$r.Properties['dnshostname'][0] }
        $os = ''
        if ($r.Properties['operatingsystem'].Count -gt 0) { $os = [string]$r.Properties['operatingsystem'][0] }
        $ll = $null
        if ($r.Properties['lastlogontimestamp'].Count -gt 0) { try { $ll = [datetime]::FromFileTime([int64]$r.Properties['lastlogontimestamp'][0]) } catch { } }
        $ou = ''
        if ($r.Properties['distinguishedname'].Count -gt 0) {
            $dn = ([string]$r.Properties['distinguishedname'][0]) -split '(?<!\\),'
            if ($dn.Count -gt 1) { $ou = ($dn[1] -replace '^(OU|CN)=', '') }
        }
        $dis = $false
        if ($r.Properties['useraccountcontrol'].Count -gt 0) { try { $dis = (([int]$r.Properties['useraccountcontrol'][0] -band 2) -ne 0) } catch { } }
        $out.Add([pscustomobject]@{ Name = $nm; Fqdn = $fq; Os = $os; LastLogon = $ll; Ou = $ou; Disabled = $dis; InAd = $true })
    }
    $rs.Dispose()
    return $out
}

function Get-DhcpTable {
    param([string]$Server)
    $t = @{}
    try {
        Import-Module DhcpServer -ErrorAction Stop
        $scopes = @(Get-DhcpServerv4Scope -ComputerName $Server -ErrorAction Stop)
        foreach ($s in $scopes) {
            foreach ($l in @(Get-DhcpServerv4Lease -ComputerName $Server -ScopeId $s.ScopeId -ErrorAction SilentlyContinue)) {
                if (-not $l.HostName) { continue }
                $k = (Get-Short ([string]$l.HostName)).ToLowerInvariant()
                $exp = $null
                try { $exp = [datetime]$l.LeaseExpiryTime } catch { }
                if (-not $t.ContainsKey($k) -or ($null -ne $exp -and $null -ne $t[$k].Expires -and $exp -gt $t[$k].Expires)) {
                    $t[$k] = [pscustomobject]@{ Ip = [string]$l.IPAddress; Expires = $exp; State = [string]$l.AddressState }
                }
            }
        }
        Say ('  Read {0} DHCP lease(s) with a host name from {1}.' -f $t.Count, $Server) 'DarkGray'
    }
    catch { Say ('  WARNING: could not read DHCP leases from {0}: {1}' -f $Server, (([string]$_.Exception.Message) -replace '\s+', ' ')) 'Yellow' }
    return $t
}

function Invoke-Check {
    param($Pcs, [int]$Throttle, [int]$Tmo)
    $res = @($Pcs | ForEach-Object -ThrottleLimit $Throttle -Parallel {
        $t = $_
        $tmo = $using:Tmo
        $r = [pscustomobject]@{ Name = $t.Name; Ip = ''; IpSource = ''; Ping = $false; PingMs = -1; Winrm = $false; Smb = $false; State = ''; Note = '' }
        $cand = [System.Collections.Generic.List[object]]::new()
        $addCand = {
            param([string]$ip, [string]$src)
            if ($ip -and -not (@($cand | Where-Object { $_.Ip -eq $ip }).Count -gt 0)) { $cand.Add([pscustomobject]@{ Ip = $ip; Src = $src }) }
        }
        try {
            $a = [System.Net.Dns]::GetHostAddresses($t.Fqdn) | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1
            if ($a) { & $addCand $a.ToString() 'DNS record' }
        }
        catch { }
        if ($cand.Count -eq 0) {
            try {
                $b = [System.Net.Dns]::GetHostAddresses($t.Name) | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1
                if ($b) { & $addCand $b.ToString() 'name-only lookup (no DNS record)' }
            }
            catch { }
        }
        if ($t.DhcpIp) { & $addCand ([string]$t.DhcpIp) 'DHCP lease (no DNS record)' }
        if ($cand.Count -eq 0) {
            $r.State = 'NO_DNS'
            return $r
        }
        $tcp = {
            param([string]$ip, [int]$port, [int]$ms)
            $c = [System.Net.Sockets.TcpClient]::new()
            try {
                $tk = $c.ConnectAsync($ip, $port)
                if ($tk.Wait($ms) -and $c.Connected) { return $true }
            }
            catch { }
            finally { $c.Close() }
            return $false
        }
        $answered = $false
        foreach ($cd in $cand) {
            $ping = $false
            $ms = -1
            for ($i = 0; $i -lt 2 -and -not $ping; $i++) {
                try {
                    $p = [System.Net.NetworkInformation.Ping]::new()
                    $rep = $p.Send($cd.Ip, $tmo)
                    if ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $ping = $true; $ms = [int]$rep.RoundtripTime }
                    $p.Dispose()
                }
                catch { }
            }
            $wr = & $tcp $cd.Ip 5985 $tmo
            $sm = & $tcp $cd.Ip 445 $tmo
            if (-not $r.Ip) { $r.Ip = $cd.Ip; $r.IpSource = $cd.Src; $r.Ping = $ping; $r.PingMs = $ms; $r.Winrm = $wr; $r.Smb = $sm }
            if ($ping -or $wr -or $sm) {
                $r.Ip = $cd.Ip; $r.IpSource = $cd.Src; $r.Ping = $ping; $r.PingMs = $ms; $r.Winrm = $wr; $r.Smb = $sm
                $answered = $true
                break
            }
        }
        if ($r.Winrm) { $r.State = 'ON' }
        elseif ($answered) { $r.State = 'ON_NO_WINRM' }
        else { $r.State = 'OFF' }
        if ($r.IpSource -ne 'DNS record') { $r.Note = ('found by ' + $r.IpSource) }
        elseif ($cand.Count -gt 1) { $r.Note = 'DNS address did not answer' }
        $r
    })
    return $res
}

function Build-Rows {
    param($Pcs, $Checks, $AdBy)
    $rows = [System.Collections.Generic.List[object]]::new()
    $chBy = @{}
    foreach ($c in $Checks) { $chBy[([string]$c.Name).ToLowerInvariant()] = $c }
    foreach ($p in $Pcs) {
        $k = ([string]$p.Name).ToLowerInvariant()
        $c = $chBy[$k]
        $ad = $AdBy[$k]
        $ll = $null
        $ou = ''
        $os = ''
        $inAd = $false
        if ($ad) { $ll = $ad.LastLogon; $ou = $ad.Ou; $os = $ad.Os; $inAd = $ad.InAd }
        $days = ''
        if ($ll) { $days = [string][int][math]::Floor(((Get-Date) - $ll).TotalDays) }
        $state = 'NO_DNS'
        $note = ''
        $ip = ''
        $ping = $false
        $wr = $false
        $sm = $false
        $ms = -1
        if ($c) { $state = $c.State; $note = $c.Note; $ip = $c.Ip; $ping = $c.Ping; $wr = $c.Winrm; $sm = $c.Smb; $ms = $c.PingMs }
        if (-not $inAd) { $note = (($note + ' not found in Active Directory').Trim()) }
        if ((@('OFF', 'NO_DNS') -contains $state) -and $ll) {
            $d = [int]$days
            if ($d -ge 45) { $note = (($note + (' last logon {0} days ago: probably retired or never deployed' -f $d)).Trim()) }
        }
        $rows.Add([pscustomobject]@{ Computer = $p.Name; State = $state; Ip = $ip; Ping = $ping; PingMs = $ms; Winrm = $wr; Smb = $sm; LastLogon = $(if ($ll) { $ll.ToString('yyyy-MM-dd') } else { '' }); DaysAgo = $days; Ou = $ou; Os = $os; Note = $note })
    }
    return $rows
}

function Show-Table {
    param($Rows)
    Say ('  {0} {1} {2} {3} {4} {5} {6} {7} {8}' -f (Pad 'Computer' 17), (Pad 'State' 12), (Pad 'IP address' 15), (Pad 'ping' 6), (Pad 'WinRM' 6), (Pad 'SMB' 4), (Pad 'last logon' 11), (Pad 'OU' 16), 'Note') 'DarkCyan'
    $order = @($Rows | Sort-Object @{ Expression = { switch ($_.State) { 'OFF' { 0 } 'NO_DNS' { 1 } 'ON_NO_WINRM' { 2 } default { 3 } } } }, Computer)
    foreach ($r in $order) {
        $col = 'Gray'
        if ($r.State -eq 'ON') { $col = 'Green' } elseif ($r.State -eq 'ON_NO_WINRM') { $col = 'Yellow' } elseif ($r.State -eq 'OFF') { $col = 'Red' } else { $col = 'DarkGray' }
        $pg = ''
        if ($r.State -ne 'NO_DNS') { if ($r.Ping) { $pg = ('{0}ms' -f $r.PingMs) } else { $pg = 'no' } }
        $wr = ''
        $sm = ''
        if ($r.State -ne 'NO_DNS') { $wr = $(if ($r.Winrm) { 'yes' } else { 'no' }); $sm = $(if ($r.Smb) { 'yes' } else { 'no' }) }
        Say ('  {0} {1} {2} {3} {4} {5} {6} {7} {8}' -f (Pad $r.Computer 17), (Pad $r.State 12), (Pad $r.Ip 15), (Pad $pg 6), (Pad $wr 6), (Pad $sm 4), (Pad $r.LastLogon 11), (Pad $r.Ou 16), $r.Note) $col
    }
}

function Show-Summary {
    param($Rows)
    $total = @($Rows).Count
    $on = @($Rows | Where-Object { $_.State -eq 'ON' })
    $onNo = @($Rows | Where-Object { $_.State -eq 'ON_NO_WINRM' })
    $off = @($Rows | Where-Object { $_.State -eq 'OFF' })
    $nd = @($Rows | Where-Object { $_.State -eq 'NO_DNS' })
    Say ''
    Say ('  {0} computer(s): {1} ON, {2} ON but WinRM closed, {3} OFF, {4} with no address found.' -f $total, $on.Count, $onNo.Count, $off.Count, $nd.Count) 'White'
    $notOn = @($Rows | Where-Object { $_.State -in 'OFF', 'NO_DNS' } | ForEach-Object { $_.Computer } | Sort-Object)
    if ($notOn.Count -gt 0) { Say ('  Not on: {0}' -f ($notOn -join ', ')) 'Yellow' }
    $found = @($Rows | Where-Object { (@('ON', 'ON_NO_WINRM') -contains $_.State) -and ($_.Note -match 'found by') })
    if ($found.Count -gt 0) { Say ('  On, but with no DNS record (found another way): {0}' -f ((@($found | ForEach-Object { $_.Computer }) | Sort-Object) -join ', ')) 'Yellow' }
    $nw = @($Rows | Where-Object { $_.State -eq 'ON_NO_WINRM' } | ForEach-Object { $_.Computer } | Sort-Object)
    if ($nw.Count -gt 0) { Say ('  On, but WinRM is closed (Test-GFleet cannot read these): {0}' -f ($nw -join ', ')) 'Yellow' }
}

Head ('Test-PowerState v{0}  -  {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
Say ('  Running as {0}\{1} on {2}' -f $env:USERDOMAIN, $env:USERNAME, $env:COMPUTERNAME)

$wanted = [System.Collections.Generic.List[string]]::new()
if ($Computer -and @($Computer | Where-Object { $_ }).Count -gt 0) {
    foreach ($c0 in @($Computer)) { foreach ($c in ([string]$c0 -split '[,; ]+')) { if ($c) { $wanted.Add($c) } } }
}
if ($ComputerList) {
    $cl = $ComputerList
    if (-not (Test-Path -LiteralPath $cl)) { $try = Join-Path $script:Here $cl; if (Test-Path -LiteralPath $try) { $cl = $try } }
    if (-not (Test-Path -LiteralPath $cl)) { Say ('Computer list not found: {0}' -f $ComputerList) 'Red'; exit 3 }
    foreach ($line in @(Get-Content -LiteralPath $cl -ErrorAction Stop)) {
        $t = ($line -replace '[;#].*$', '').Trim()
        if ($t) { $wanted.Add((($t -split '\s+')[0])) }
    }
}
foreach ($w in $wanted) { if ($w -notmatch '^[A-Za-z0-9_.-]+$') { Say ('Not a valid computer name: {0}' -f $w) 'Red'; exit 3 } }

$ad = $null
try { $ad = @(Get-AdComputers -Names $wanted.ToArray() -Filter $NameFilter) }
catch { Say ('Active Directory search failed: {0}' -f $_.Exception.Message) 'Red'; exit 3 }
$adBy = @{}
foreach ($a in $ad) { $adBy[([string]$a.Name).ToLowerInvariant()] = $a }
$pcs = [System.Collections.Generic.List[object]]::new()
if ($wanted.Count -gt 0) {
    foreach ($w in $wanted) {
        $k = (Get-Short $w).ToLowerInvariant()
        if ($adBy.ContainsKey($k)) { if (-not (@($pcs | Where-Object { $_.Name.ToLowerInvariant() -eq $k }).Count -gt 0)) { $pcs.Add($adBy[$k]) } }
        elseif (-not (@($pcs | Where-Object { $_.Name.ToLowerInvariant() -eq $k }).Count -gt 0)) {
            $np = [pscustomobject]@{ Name = (Get-Short $w); Fqdn = $w; Os = ''; LastLogon = $null; Ou = ''; Disabled = $false; InAd = $false }
            $adBy[$k] = $np
            $pcs.Add($np)
        }
    }
    Say ('  {0} computer name(s) given; {1} found in Active Directory.' -f $pcs.Count, @($ad).Count)
}
else {
    foreach ($a in ($ad | Sort-Object Name)) { $pcs.Add($a) }
    Say ('  Enabled AD computers named {0}: {1}' -f $NameFilter, $pcs.Count) 'White'
}
if ($pcs.Count -eq 0) { Say 'No computers to check.' 'Red'; exit 3 }

$dhcp = @{}
if ($DhcpServer) { $dhcp = Get-DhcpTable -Server $DhcpServer }
$targets = @($pcs | ForEach-Object {
    $k = ([string]$_.Name).ToLowerInvariant()
    $dip = ''
    if ($dhcp.ContainsKey($k)) { $dip = [string]$dhcp[$k].Ip }
    [pscustomobject]@{ Name = $_.Name; Fqdn = $_.Fqdn; DhcpIp = $dip }
})

Say ('  Testing {0} computer(s), {1} at a time ...' -f $targets.Count, $ThrottleLimit) 'DarkGray'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$checks = @(Invoke-Check -Pcs $targets -Throttle $ThrottleLimit -Tmo $TimeoutMs)
$rows = Build-Rows -Pcs $pcs -Checks $checks -AdBy $adBy
Say ('  Done in {0:N0} seconds.' -f $sw.Elapsed.TotalSeconds) 'DarkGray'

Head 'One row per computer (not-on first)'
Show-Table $rows
Show-Summary $rows

if ($WatchMinutes -gt 0) {
    Head ('Watching for {0} minute(s), checking every {1} second(s). Only changes are printed. Ctrl+C stops it.' -f $WatchMinutes, $WatchIntervalSeconds)
    $end = (Get-Date).AddMinutes($WatchMinutes)
    $prev = @{}
    foreach ($r in $rows) { $prev[$r.Computer] = [string]$r.State }
    while ((Get-Date) -lt $end) {
        $allOn = (@($rows | Where-Object { $_.State -notin 'ON', 'ON_NO_WINRM' }).Count -eq 0)
        if ($allOn) { Say ('  {0}  every computer is on.' -f (Get-Date -Format 'HH:mm:ss')) 'Green'; break }
        Start-Sleep -Seconds $WatchIntervalSeconds
        $checks = @(Invoke-Check -Pcs $targets -Throttle $ThrottleLimit -Tmo $TimeoutMs)
        $rows = Build-Rows -Pcs $pcs -Checks $checks -AdBy $adBy
        foreach ($r in $rows) {
            $was = [string]$prev[$r.Computer]
            $wasOn = ($was -in 'ON', 'ON_NO_WINRM')
            $isOn = ($r.State -in 'ON', 'ON_NO_WINRM')
            if ($isOn -and -not $wasOn) { Say ('  {0}  {1} is now ON ({2})' -f (Get-Date -Format 'HH:mm:ss'), $r.Computer, $r.State) 'Green' }
            elseif ($wasOn -and -not $isOn) { Say ('  {0}  {1} went OFF' -f (Get-Date -Format 'HH:mm:ss'), $r.Computer) 'Red' }
            $prev[$r.Computer] = [string]$r.State
        }
        Say ('  {0}  {1} of {2} on' -f (Get-Date -Format 'HH:mm:ss'), @($rows | Where-Object { $_.State -in 'ON', 'ON_NO_WINRM' }).Count, @($rows).Count) 'DarkGray'
    }
    Head 'Final state'
    Show-Table $rows
    Show-Summary $rows
}

if ($script:LogOk) {
    try {
        $rows | Export-Csv -LiteralPath $script:CsvFile -NoTypeInformation -Encoding ASCII
        Say ''
        Say ('  CSV: {0}' -f $script:CsvFile) 'DarkGray'
        Say ('  Log: {0}' -f $script:LogFile) 'DarkGray'
    }
    catch { Say ('Could not write the CSV: {0}' -f $_.Exception.Message) 'Yellow' }
}
Say '  NO_DNS and OFF cannot be told apart from here alone: look at the last-logon column, and run again after the PCs are on.' 'DarkGray'
$bad = @($rows | Where-Object { $_.State -notin 'ON', 'ON_NO_WINRM' }).Count
if ($bad -gt 0) { exit 1 }
exit 0
