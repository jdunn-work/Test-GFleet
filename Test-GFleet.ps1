# Test-GFleet.ps1 v0.5
<#
Test-GFleet.ps1 v0.5
Guam SDA Clinic - checks every computer in Active Directory whose name ends with "g" (the new GMKtec PCs, for example INS07g)
for unexpected restarts, blue screens, fatal hardware (WHEA) errors, failed crash dumps and application crashes, and collects the
hardware, firmware, memory, storage and configuration facts that can show WHAT the PCs with restarts have in common.
READ-ONLY. It reads event logs, file lists, WMI/CIM data and the driver list over WinRM and changes nothing on any PC.

WHAT IT DOES
  1. Finds the computers in AD (enabled accounts only) whose name matches -NameFilter (default *g).
  2. Checks which are turned on: DNS name, TCP 5985 (WinRM), and a ping to tell "off" from "on but WinRM closed".
  3. On every PC that answers, reads the last -Days days of:
       - Kernel-Power Event 41 (unexpected restart): bug check code and parameter 1, plus the power-button, sleep, checkpoint and
         WHEA-boot-error fields; EventLog Event 6008 (the time Windows last updated its "alive" stamp)
       - Bug check Event 1001, WHEA-Logger (FATAL 1/18/20 flagged, corrected 17/19/47 counted only, raw records saved), volmgr 161
         (dump could not be written, with its BugCheckProgress value), every boot (Kernel-General 12)
       - dump files (MEMORY.DMP, Minidump, LiveKernelReports), Edge crash dump files, Application Error crashes (app, module, exception),
         kernel/LiveKernel/BlueScreen Windows Error Reporting records
       - storage problems from stornvme, storahci, storport, Disk, Ntfs, partmgr and the Storport logs; sleep/resume events; CPU speed
         limited by firmware (Kernel-Processor-Power 37)
       - for every unexpected restart: the Critical/Error/Warning events around it, the last log entry before the restart, and how many
         entries were logged in each 5-minute slice before it (shows whether the PC went quiet before it restarted)
       - NEW in v0.3, hardware inventory: memory modules (slot, maker, part number, serial, capacity, rated and configured speed,
         voltage), board, chassis, BIOS and embedded controller versions, CPU and microcode, NVMe model, firmware, serial, wear,
         temperature, error counters, maximum I/O latencies, PCIe link width and speed, C: free space
       - NEW in v0.3, configuration: pagefile and dump settings, Fast Startup, hibernate, modern standby, VBS/HVCI, the Reliability
         time-stamp interval, kernel file version, install date
  4. Shows one table (one row per PC), details for every PC with a finding, and a fleet summary.
  5. Fleet analysis: section 7 events before crashes, section 8 drivers, NEW section 9 hardware and settings that separate the PCs
     with restarts from the PCs without, NEW section 10 timing (silence before restart, uptime at crash, time of day, resume from
     sleep), NEW section 11 storage, application crashes and kernel reports, NEW section 12 PCs with no issues at all.
  Correlations are NOT proof of a cause: the groups are small and PCs deployed together share many settings.

STATES  COMPLETE, TCP_UNAVAILABLE (usually off), SESSION_FAILED, COLLECTION_FAILED, NO_DNS

SWITCHES
  -Computer <names>             Check only these PCs (skips the AD search). First test: -Computer INS07g
  -NameFilter <pattern>         AD name pattern (default *g). Letters, digits, - _ and * only.
  -Days <n>                     How far back to read (default 14, 1 to 365; Windows keeps only what its logs hold, often 60 to 90 days).
  -ScheduledTime <HH:mm>        Time of the daily scheduled reboot (default 03:20).
  -ScheduledWindowMinutes <n>   Events this close to that time count as "near the scheduled reboot" (default 10).
  -PreMinutes <n>               Minutes BEFORE the last-alive time to include in before-crash events (default 10, 1 to 120).
  -PostMinutes <n>              Minutes AFTER the last-alive time to include, never past the restart (default 30, 0 to 240).
  -MinCleanLogDays <n>          A PC counts as "no restarts" only if its System log covers at least this many days (default 3).
  -NoPreCrash                   Skip the before-crash event collection.
  -NoDrivers                    Skip the driver and software collection.
  -NoHardware                   Skip the hardware inventory (memory, storage, board, PCIe link, configuration).
  -NoHtml                       Do not write the colored HTML copy of the log (it opens in Word with the colors kept).
  -ThrottleLimit <n>            PCs handled at the same time (default 32).
  -TimeoutMs <n>                TCP wait per PC when testing WinRM (default 2000).
  -LogDir <folder>              Where the output files go (default: a Logs folder beside this script).
Output files: .log, .html, .csv (one row per PC), _events.csv, _precrash.csv, _drivers.csv, _inventory.csv (send this one to the
vendor), _whearaw.txt (raw WHEA records).
Needs PowerShell 7 here, and WinRM with admin rights on the PCs.
Exit code: 0 nothing found, 1 findings that need a look, 2 a PC had an unexpected restart or a fatal WHEA event, 3 could not run.

v0.5: disk problems are now ALWAYS flagged (flags disk-error, drive-reset, io-stall) for every PC, not only when the count of storage events is
      unusually high: Disk 7/11/51/153, Ntfs 50/55/57, stornvme/storahci 129 (drive reset), Storport 557 (an I/O took 30 s or more). FIXED A FLAW in
      v0.3/v0.4: the hourly Storport event 524 filled the 200-event limit of the Storport log query, so on PCs with more than about 8 days of
      log the older, rarer Storport events (549, 554, 557) were silently missing. 524 is now counted separately (inventory column Storport524)
      and left out of the list, and the Storport query reads up to 3000 events. New flags: wake-restart (restart within 5 minutes after
      waking from sleep), long-gap-restart (no bug check and the last sign of life more than 2 hours earlier: probably off, asleep or power
      lost, not a crash), cpu-limited (Kernel-Processor-Power 37), build-differs (Windows build line differs from the rest of the fleet).
      New inventory columns: thermal zone temperatures and CPU percent of maximum frequency (one reading, not a history). New section 13:
      a short list of the issue types for the vendor, also saved as _vendor.csv. -Days now goes up to 365. The Smart App Control wording is corrected.
v0.4: fixes from the 12-10 run and new checks. Smart App Control state per PC (0 = off; 1 or 2 = on or in evaluation) in section 9, the
      inventory CSV and a section 6 warning; BlackBox recorder service state; the NVMe "max temperature" is no longer used (it is the
      drive's own limit, the same on every PC); storage problem events are broken down by source and ID with rates per PC-day for PCs
      with and without restarts, and only an unusually high rate counts as a finding (every PC logs some); storage events in the 10
      minutes before each crash are compared with chance, split by crashes that did and did not write a dump; section 10 shows how
      often the System log kept recording after the alive stamp stopped (line G) and no longer says a long gap means the PC hung.
v0.3: memory/board/BIOS/CPU/NVMe/PCIe inventory and the settings comparison (section 9), timing analysis (section 10), storage and
      application-crash analysis (section 11), PCs-with-no-issues list (section 12), colored HTML log, full WHEA raw records in a
      separate file, Event 41 extra fields, blue screen names added (0x13A heap corruption, 0x9F, 0x7F and others), before-crash
      windows no longer include the first seconds of the next boot, short-log now means less than -MinCleanLogDays, listing of
      all PCs (not just 12) with dump failures.
v0.2: before-crash events, driver comparison, clock check.
v0.1: first build.
#>
[CmdletBinding()]
param(
    [string[]]$Computer,
    [string]$NameFilter = '*g',
    [int]$Days = 14,
    [string]$ScheduledTime = '03:20',
    [int]$ScheduledWindowMinutes = 10,
    [int]$PreMinutes = 10,
    [int]$PostMinutes = 30,
    [int]$MinCleanLogDays = 3,
    [switch]$NoPreCrash,
    [switch]$NoDrivers,
    [switch]$NoHardware,
    [switch]$NoHtml,
    [int]$ThrottleLimit = 32,
    [int]$TimeoutMs = 2000,
    [string]$LogDir
)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Host 'Test-GFleet needs PowerShell 7. Start it with your ps7 command, or use Test-GFleet.cmd.' -ForegroundColor Red
    exit 3
}
$ErrorActionPreference = 'Continue'
$script:Version = '0.5'
if ($Days -lt 1) { $Days = 1 }
if ($Days -gt 365) { $Days = 365 }
if ($PreMinutes -lt 1) { $PreMinutes = 1 }
if ($PreMinutes -gt 120) { $PreMinutes = 120 }
if ($PostMinutes -lt 0) { $PostMinutes = 0 }
if ($PostMinutes -gt 240) { $PostMinutes = 240 }
if ($MinCleanLogDays -lt 0) { $MinCleanLogDays = 0 }
if ($ThrottleLimit -lt 1) { $ThrottleLimit = 1 }
if ($TimeoutMs -lt 200) { $TimeoutMs = 200 }
if ($ScheduledWindowMinutes -lt 1) { $ScheduledWindowMinutes = 1 }
if ($NameFilter -notmatch '^[A-Za-z0-9*_-]+$') { Write-Host 'NameFilter may contain only letters, digits, - _ and *.' -ForegroundColor Red; exit 3 }
$schedTs = [TimeSpan]::Zero
if (-not [TimeSpan]::TryParse($ScheduledTime, [ref]$schedTs)) { Write-Host 'ScheduledTime must look like 03:20.' -ForegroundColor Red; exit 3 }
$script:Here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Here)) { $script:Here = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $script:Here 'Logs' }
$script:Stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$script:LogFile = ''
$script:HtmlFile = ''
$script:CsvFile = ''
$script:EvFile = ''
$script:PreFile = ''
$script:DrvFile = ''
$script:InvFile = ''
$script:WheaFile = ''
$script:LogOk = $false
$script:HtmlLines = [System.Collections.Generic.List[string]]::new()
$script:AttrOrder = [System.Collections.Generic.List[string]]::new()
$script:HtmlColor = @{ Gray = '#404040'; DarkGray = '#808080'; White = '#000000'; Cyan = '#005a9e'; DarkCyan = '#00697c'; Green = '#107c10'; Yellow = '#9a6700'; Red = '#c50f1f'; Magenta = '#881798'; DarkYellow = '#9a6700'; DarkRed = '#750b1c'; DarkGreen = '#0b6a0b'; Blue = '#0037da'; DarkBlue = '#001f8a'; DarkMagenta = '#5c126b' }
try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null }
    $script:LogFile = Join-Path $LogDir ('Test-GFleet_{0}.log' -f $script:Stamp)
    $script:HtmlFile = Join-Path $LogDir ('Test-GFleet_{0}.html' -f $script:Stamp)
    $script:CsvFile = Join-Path $LogDir ('Test-GFleet_{0}.csv' -f $script:Stamp)
    $script:EvFile = Join-Path $LogDir ('Test-GFleet_{0}_events.csv' -f $script:Stamp)
    $script:PreFile = Join-Path $LogDir ('Test-GFleet_{0}_precrash.csv' -f $script:Stamp)
    $script:DrvFile = Join-Path $LogDir ('Test-GFleet_{0}_drivers.csv' -f $script:Stamp)
    $script:InvFile = Join-Path $LogDir ('Test-GFleet_{0}_inventory.csv' -f $script:Stamp)
    $script:WheaFile = Join-Path $LogDir ('Test-GFleet_{0}_whearaw.txt' -f $script:Stamp)
    Set-Content -LiteralPath $script:LogFile -Value ('Test-GFleet v{0}  log started {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII -ErrorAction Stop
    $script:LogOk = $true
}
catch {
    Write-Host ('WARNING: cannot write to {0} ({1}). Results are shown on screen only.' -f $LogDir, $_.Exception.Message) -ForegroundColor Yellow
}
$script:Findings = [System.Collections.Generic.List[object]]::new()

#region Output helpers
function Write-Log {
    param([string]$Text)
    if (-not $script:LogOk) { return }
    try { Add-Content -LiteralPath $script:LogFile -Value $Text -Encoding ASCII -ErrorAction Stop }
    catch { $script:LogOk = $false; Write-Host 'WARNING: the log file can no longer be written.' -ForegroundColor Yellow }
}
function Add-HtmlLine {
    param([object[]]$Segs)
    if ($NoHtml) { return }
    $sb = [System.Text.StringBuilder]::new()
    foreach ($s in $Segs) {
        $hex = $script:HtmlColor[[string]$s[1]]
        if (-not $hex) { $hex = '#404040' }
        [void]$sb.Append('<span style="color:' + $hex + '">' + [System.Net.WebUtility]::HtmlEncode([string]$s[0]) + '</span>')
    }
    $script:HtmlLines.Add($sb.ToString())
}
function Save-Html {
    if ($NoHtml -or -not $script:LogOk) { return }
    try {
        $hd = '<!DOCTYPE html><html><head><meta charset="utf-8"><title>Test-GFleet</title></head><body style="margin:12px"><pre style="font-family:Consolas,''Courier New'',monospace;font-size:9pt;line-height:1.15">'
        $body = ($script:HtmlLines -join "`r`n")
        Set-Content -LiteralPath $script:HtmlFile -Value ($hd + $body + '</pre></body></html>') -Encoding ASCII -ErrorAction Stop
    }
    catch { Write-Host ('WARNING: could not write the HTML log: ' + $_.Exception.Message) -ForegroundColor Yellow }
}
function Say {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    Write-Log $Text
    Add-HtmlLine @(, @($Text, $Color))
}
function SayRow {
    param([object[]]$Segs)
    $plain = ''
    foreach ($s in $Segs) {
        Write-Host ([string]$s[0]) -ForegroundColor ([string]$s[1]) -NoNewline
        $plain += [string]$s[0]
    }
    Write-Host ''
    Write-Log $plain
    Add-HtmlLine $Segs
}
function Head {
    param([string]$Text)
    Say ''
    Say ('=' * 110) 'DarkCyan'
    Say $Text 'Cyan'
    Say ('=' * 110) 'DarkCyan'
}
function Good { param([string]$t) Say ('  [ OK ]  ' + $t) 'Green' }
function Bad  { param([string]$t) Say ('  [FAIL]  ' + $t) 'Red' }
function Warn { param([string]$t) Say ('  [WARN]  ' + $t) 'Yellow' }
function Info { param([string]$t) Say ('  [INFO]  ' + $t) 'Cyan' }
function Note { param([string]$t) Say ('          ' + $t) 'DarkGray' }
function Add-Finding {
    param([string]$Level, [string]$Text)
    $script:Findings.Add([pscustomobject]@{ Level = $Level; Text = $Text })
    if ($Level -eq 'FAIL') { Bad $Text } elseif ($Level -eq 'WARN') { Warn $Text } else { Info $Text }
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
function Get-Items {
    param($X)
    return @($X | Where-Object { $null -ne $_ })
}
function Get-ShortHash {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $b = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
        return (($b | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join '')
    }
    finally { $sha.Dispose() }
}
function Get-Median {
    param([double[]]$V)
    $a = @($V | Sort-Object)
    if ($a.Count -eq 0) { return 0 }
    $m = [int][math]::Floor($a.Count / 2)
    if ($a.Count % 2 -eq 1) { return [double]$a[$m] }
    return (([double]$a[$m - 1] + [double]$a[$m]) / 2)
}
function ConvertTo-Dbl {
    param($X)
    $o = 0.0
    if ([double]::TryParse([string]$X, [ref]$o)) { return $o }
    return -1.0
}
function Set-Attr {
    param($Row, [string]$Name, $Value)
    $Row.Attr[$Name] = [string]$Value
    if (-not $script:AttrOrder.Contains($Name)) { $script:AttrOrder.Add($Name) }
}
#endregion

# Runs ON each PC in Windows PowerShell 5.1 (no PowerShell 7-only syntax in here). Read-only.
$Script:Probe = {
    param([int]$Days, [int]$PreMin, [int]$PostMin, [bool]$DoPre, [bool]$DoDrv, [bool]$DoHw)
    $ErrorActionPreference = 'Continue'
    $fmt = 'yyyy-MM-dd HH:mm:ss'
    $icv = [System.Globalization.CultureInfo]::InvariantCulture
    $since = (Get-Date).AddDays(-$Days)
    $notes = New-Object System.Collections.Generic.List[string]
    $ev = New-Object System.Collections.Generic.List[object]
    $o = [pscustomobject]@{ IsProbe = $true; Computer = $env:COMPUTERNAME; Error = ''; Model = ''; Maker = ''; RamGB = 0; Bios = ''; Os = ''; Build = ''; LastBoot = ''; LogOldest = ''; UtcUnix = 0
        CrashDumpEnabled = ''; AutoReboot = ''; PagefileMB = 0; AutoPagefile = ''; Cpu37 = 0; Events = @(); Dumps = @(); EdgeDumps = @()
        Wins = @(); Pre = @(); Base = @(); Quiet = @(); Drivers = @(); Software = @(); Cfg = $null; Mem = @(); Disks = @(); WheaRaw = @(); Notes = @() }
    $cfg = [ordered]@{}
    $stor524 = 0
    function S {
        param($x)
        if ($null -eq $x) { return '' }
        return ([string]$x).Trim()
    }
    function Get-Reg {
        param([string]$Path, [string]$Name)
        try {
            $p = Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
            if ($p.PSObject.Properties[$Name]) { return ([string]$p.$Name).Trim() }
        }
        catch { }
        return ''
    }
    function Get-Ev {
        param([hashtable]$F, [int]$Max = 3000)
        try { return @(Get-WinEvent -FilterHashtable $F -MaxEvents $Max -ErrorAction Stop) }
        catch {
            if ($_.Exception.Message -notmatch 'No events were found|not an event provider|not an event log') { $notes.Add('Event query failed: ' + $_.Exception.Message) }
            return @()
        }
    }
    function Get-Data {
        param($E)
        $h = @{}
        try {
            $x = [xml]$E.ToXml()
            foreach ($d in @($x.Event.EventData.Data)) { if ($d.Name) { $h[[string]$d.Name] = [string]$d.'#text' } }
        }
        catch { }
        return $h
    }
    function ConvertTo-Num {
        param([string]$s)
        if (-not $s) { return [int64]0 }
        $s = $s.Trim()
        try {
            if ($s -match '^0x') { return [Convert]::ToInt64($s.Substring(2), 16) }
            return [int64]$s
        }
        catch { return [int64]0 }
    }
    function New-Ev {
        param($Time, [string]$Kind, $Id, [string]$Code = '', [string]$P1 = '', [string]$Dump = '', [string]$Bdf = '', [string]$Down = '', [string]$Text = '', [string]$Detail = '')
        $t = ($Text -replace '\s+', ' ')
        if ($t.Length -gt 200) { $t = $t.Substring(0, 200) }
        return [pscustomobject]@{ Time = $Time.ToString($fmt); Kind = $Kind; Id = [string]$Id; Code = $Code; P1 = $P1; Dump = $Dump; Bdf = $Bdf; Down = $Down; Text = $t; Detail = $Detail }
    }

    try { $o.UtcUnix = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds() } catch { }
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $o.Maker = [string]$cs.Manufacturer
        $o.Model = [string]$cs.Model
        $o.RamGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        $o.AutoPagefile = [string]$cs.AutomaticManagedPagefile
    }
    catch { $notes.Add('Win32_ComputerSystem: ' + $_.Exception.Message) }
    try {
        $b = Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop
        $o.Bios = [string]$b.SMBIOSBIOSVersion
        $cfg['BiosMfr'] = S $b.Manufacturer
        if ($b.ReleaseDate) { try { $cfg['BiosDate'] = ([datetime]$b.ReleaseDate).ToString('yyyy-MM-dd') } catch { } }
        $cfg['BiosRevision'] = ('{0}.{1}' -f (S $b.SystemBiosMajorVersion), (S $b.SystemBiosMinorVersion))
        if ($null -ne $b.EmbeddedControllerMajorVersion -and [int]$b.EmbeddedControllerMajorVersion -ne 255) { $cfg['EcVersion'] = ('{0}.{1}' -f $b.EmbeddedControllerMajorVersion, $b.EmbeddedControllerMinorVersion) }
    }
    catch { }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $o.Os = [string]$os.Caption
        $o.LastBoot = $os.LastBootUpTime.ToString($fmt)
        if ($os.InstallDate) { $cfg['InstallDate'] = $os.InstallDate.ToString('yyyy-MM-dd') }
        $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
        if ($cv) { $o.Build = ('{0}.{1}' -f $cv.CurrentBuildNumber, $cv.UBR) } else { $o.Build = [string]$os.Version }
    }
    catch { }
    $cfg['BuildLab'] = Get-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'BuildLabEx'
    $cfg['DisplayVersion'] = Get-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'DisplayVersion'
    try { $cfg['Kernel'] = [string](Get-Item -LiteralPath 'C:\Windows\System32\ntoskrnl.exe' -ErrorAction Stop).VersionInfo.FileVersion } catch { }
    try {
        $cc = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' -ErrorAction Stop
        $o.CrashDumpEnabled = [string]$cc.CrashDumpEnabled
        $o.AutoReboot = [string]$cc.AutoReboot
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($n in @('CrashDumpEnabled', 'AutoReboot', 'Overwrite', 'LogEvent', 'AlwaysKeepMemoryDump', 'DumpFile', 'MinidumpDir', 'DedicatedDumpFile')) {
            if ($cc.PSObject.Properties[$n]) { $parts.Add(($n + '=' + [string]$cc.$n)) }
        }
        $cfg['DumpSettings'] = ($parts -join ' ')
    }
    catch { }
    try {
        $pfu = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)
        $o.PagefileMB = [int](($pfu | Measure-Object -Property AllocatedBaseSize -Sum).Sum)
        $cfg['PagefilePeakMB'] = [int](($pfu | Measure-Object -Property PeakUsage -Maximum).Maximum)
        $cfg['PagefilePath'] = (($pfu | ForEach-Object { $_.Name }) -join ',')
    }
    catch { }
    try {
        $ld = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
        $cfg['CSizeGB'] = [math]::Round($ld.Size / 1GB, 0)
        $cfg['CFreeGB'] = [math]::Round($ld.FreeSpace / 1GB, 1)
    }
    catch { }
    $cfg['FastStartup'] = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled'
    $cfg['Hibernate'] = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' 'HibernateEnabled'
    $cfg['TimeStampInterval'] = Get-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Reliability' 'TimeStampInterval'
    $cfg['TimeStampPolicy'] = ('interval=' + (Get-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Reliability' 'TimeStampInterval') + ' enabled=' + (Get-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Reliability' 'TimeStampEnabled'))
    $cfg['HvciRegistry'] = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled'
$cfg['SmartAppControl'] = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' 'VerifiedAndReputablePolicyState'
$cfg['BlackBox'] = 'not installed'
try {
    $bbs = Get-Service -Name 'BlackBox' -ErrorAction Stop
    $cfg['BlackBox'] = [string]$bbs.Status
    try { $cfg['BlackBoxVersion'] = [string](Get-Item -LiteralPath 'C:\Program Files\BlackBox\BlackBox.exe' -ErrorAction Stop).VersionInfo.FileVersion } catch { }
    try {
        $bbl = @(Get-ChildItem -LiteralPath 'C:\ProgramData\BlackBox\Logs' -Filter 'BlackBox_*.log' -ErrorAction Stop)
        $cfg['BlackBoxLogFiles'] = $bbl.Count
        $cfg['BlackBoxLogMB'] = [math]::Round((($bbl | Measure-Object -Property Length -Sum).Sum) / 1MB, 1)
    } catch { }
} catch { }
    try {
        $oldest = Get-WinEvent -LogName System -Oldest -MaxEvents 1 -ErrorAction Stop
        $o.LogOldest = $oldest.TimeCreated.ToString($fmt)
    }
    catch { $o.Error = 'Cannot read the System event log: ' + $_.Exception.Message }

    # Hardware inventory (v0.3)
    $mem = New-Object System.Collections.Generic.List[object]
    $dsk = New-Object System.Collections.Generic.List[object]
    if ($DoHw) {
        try {
            $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop | Select-Object -First 1
            $cfg['BoardMfr'] = S $bb.Manufacturer
            $cfg['BoardProduct'] = S $bb.Product
            $cfg['BoardVersion'] = S $bb.Version
            $cfg['BoardSerial'] = S $bb.SerialNumber
        }
        catch { $notes.Add('Baseboard: ' + $_.Exception.Message) }
        try { $cfg['ChassisSerial'] = S (Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction Stop | Select-Object -First 1).SerialNumber } catch { }
        try {
            $cp = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
            $cfg['CpuName'] = S $cp.Name
            $cfg['CpuCores'] = S $cp.NumberOfCores
            $cfg['CpuLogical'] = S $cp.NumberOfLogicalProcessors
            $cfg['CpuId'] = S $cp.ProcessorId
        }
        catch { $notes.Add('Processor: ' + $_.Exception.Message) }
        $cfg['CpuIdentifier'] = Get-Reg 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' 'Identifier'
        try {
            $tz = @(Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ThermalZoneInformation -ErrorAction Stop)
            $cfg['ThermalZones'] = (($tz | ForEach-Object { '{0}={1}C' -f $_.Name, [math]::Round(([double]$_.Temperature - 273.15), 0) }) -join ' ')
            $cfg['ThermalPassiveLimit'] = (($tz | ForEach-Object { [string]$_.PercentPassiveLimit } | Sort-Object -Unique) -join ',')
        }
        catch { }
        try {
            $pfq = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -ErrorAction Stop | Select-Object -First 1
            $cfg['CpuPctOfMaxFreq'] = S $pfq.PercentofMaximumFrequency
        }
        catch { }
        try {
            $ub = (Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -ErrorAction Stop).'Update Revision'
            if ($ub -is [byte[]]) { $cfg['Microcode'] = ([BitConverter]::ToString($ub) -replace '-', '') }
        }
        catch { }
        try {
            foreach ($m in @(Get-CimInstance -ClassName Win32_PhysicalMemory -ErrorAction Stop)) {
                $tp = ''
                $t = [int]$m.SMBIOSMemoryType
                if ($t -eq 26) { $tp = 'DDR4' } elseif ($t -eq 34) { $tp = 'DDR5' } elseif ($t -eq 35) { $tp = 'LPDDR5' } elseif ($t -eq 30) { $tp = 'LPDDR4' } elseif ($t -eq 24) { $tp = 'DDR3' } elseif ($t -gt 0) { $tp = 'type' + $t }
                $ff = ''
                $f = [int]$m.FormFactor
                if ($f -eq 12) { $ff = 'SODIMM' } elseif ($f -eq 8) { $ff = 'DIMM' } elseif ($f -gt 0) { $ff = 'ff' + $f }
                $mem.Add([pscustomobject]@{ Slot = S $m.DeviceLocator; Bank = S $m.BankLabel; Mfr = S $m.Manufacturer; Part = S $m.PartNumber; Serial = S $m.SerialNumber; CapGB = [math]::Round([double]$m.Capacity / 1GB, 0); Rated = S $m.Speed; Config = S $m.ConfiguredClockSpeed; Volt = S $m.ConfiguredVoltage; Type = $tp; Form = $ff; DataW = S $m.DataWidth; TotalW = S $m.TotalWidth })
            }
        }
        catch { $notes.Add('Memory inventory: ' + $_.Exception.Message) }
        try {
            $pa = Get-CimInstance -ClassName Win32_PhysicalMemoryArray -ErrorAction Stop | Select-Object -First 1
            $cfg['MemArrayMaxGB'] = [math]::Round([double]$pa.MaxCapacity / 1MB, 0)
            $cfg['MemSlotCount'] = S $pa.MemoryDevices
            $cfg['MemEcc'] = S $pa.MemoryErrorCorrection
        }
        catch { }
        try {
            foreach ($pd in @(Get-PhysicalDisk -ErrorAction Stop)) {
                $rc = $null
                try { $rc = $pd | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
                $dsk.Add([pscustomobject]@{ Name = S $pd.FriendlyName; Model = S $pd.Model; Serial = S $pd.SerialNumber; Firmware = S $pd.FirmwareVersion; Bus = S $pd.BusType; Media = S $pd.MediaType; SizeGB = [math]::Round([double]$pd.Size / 1GB, 0); Health = S $pd.HealthStatus; Op = ((@($pd.OperationalStatus) | ForEach-Object { [string]$_ }) -join ',')
                        Wear = S $rc.Wear; Temp = S $rc.Temperature; TempMax = S $rc.TemperatureMax; PowerOnHours = S $rc.PowerOnHours; ReadErrU = S $rc.ReadErrorsUncorrected; WriteErrU = S $rc.WriteErrorsUncorrected; ReadErrT = S $rc.ReadErrorsTotal; WriteErrT = S $rc.WriteErrorsTotal
                        ReadLatMax = S $rc.ReadLatencyMax; WriteLatMax = S $rc.WriteLatencyMax; FlushLatMax = S $rc.FlushLatencyMax })
            }
        }
        catch { $notes.Add('Physical disks: ' + $_.Exception.Message) }
        try {
            $link = New-Object System.Collections.Generic.List[string]
            $nv = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.InstanceId -like 'PCI\*' -and ([string]$_.FriendlyName -match 'NVM Express|NVMe') })
            foreach ($d in ($nv | Select-Object -First 2)) {
                $props = @(Get-PnpDeviceProperty -InstanceId $d.InstanceId -ErrorAction Stop | Where-Object { [string]$_.KeyName -match 'LinkSpeed|LinkWidth' })
                foreach ($pr in $props) { $link.Add(((([string]$pr.KeyName) -replace 'DEVPKEY_PciDevice_', '') + '=' + [string]$pr.Data)) }
            }
            $cfg['PcieLink'] = ($link -join ' ')
        }
        catch { $notes.Add('PCIe link: ' + $_.Exception.Message) }
        try {
            $dg = Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard -ErrorAction Stop | Select-Object -First 1
            $cfg['VbsStatus'] = S $dg.VirtualizationBasedSecurityStatus
            $cfg['VbsRunning'] = ((@($dg.SecurityServicesRunning) | ForEach-Object { [string]$_ }) -join ',')
        }
        catch { }
        try {
            $pcx = (& 'C:\Windows\System32\powercfg.exe' /a 2>&1 | Out-String)
            $avail = ($pcx -split 'not available')[0]
            if ($avail -match 'S0 Low Power Idle') { $cfg['Standby'] = 'S0 modern standby' }
            elseif ($avail -match 'Standby \(S3\)') { $cfg['Standby'] = 'S3' }
            else { $cfg['Standby'] = 'none or other' }
        }
        catch { }
    }

    $wraw = New-Object System.Collections.Generic.List[object]
    if (-not $o.Error) {
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since })) {
            $h = Get-Data $e
            $bc = ConvertTo-Num $h['BugcheckCode']
            $p1 = ConvertTo-Num $h['BugcheckParameter1']
            $ex = ('PwrBtn={0};Sleep={1};Chk={2}/{3};CS={4};EFI={5};LongBtn={6};WheaBoot={7};BootApp={8};' -f $h['PowerButtonTimestamp'], $h['SleepInProgress'], $h['Checkpoint'], $h['CheckpointStatus'], $h['ConnectedStandbyInProgress'], $h['BugcheckInfoFromEFI'], $h['LongPowerButtonPressDetected'], $h['WHEABootErrorCount'], $h['BootAppStatus'])
            $ev.Add((New-Ev $e.TimeCreated 'Unexpected41' 41 ('0x{0:x}' -f $bc) ('0x{0:x}' -f $p1) '' '' '' 'Kernel-Power 41' $ex))
        }
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'EventLog'; Id = 6008; StartTime = $since })) {
            $down = ''
            try {
                $t = ([string]$e.Properties[0].Value) -replace '[^0-9:APMapm ]', ''
                $d = ([string]$e.Properties[1].Value) -replace '[^0-9/]', ''
                $dt = [datetime]::MinValue
                if ([datetime]::TryParse(($d + ' ' + $t.Trim()), [ref]$dt)) { $down = $dt.ToString($fmt) }
            }
            catch { }
            $ev.Add((New-Ev $e.TimeCreated 'Unexpected6008' 6008 '' '' '' '' $down 'EventLog 6008'))
        }
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $since })) {
            $m = [string]$e.Message
            $code = ''
            $p1 = ''
            $dmp = ''
            if ($m -match 'bugcheck was: (0x[0-9a-fA-F]+) \((0x[0-9a-fA-F]+)') { $code = ('0x{0:x}' -f (ConvertTo-Num $Matches[1])); $p1 = ('0x{0:x}' -f (ConvertTo-Num $Matches[2])) }
            if ($m -match 'saved in: (\S+?\.dmp)') { $dmp = $Matches[1] }
            $ev.Add((New-Ev $e.TimeCreated 'BugCheck1001' 1001 $code $p1 $dmp '' '' 'WER-SystemErrorReporting 1001'))
        }
        $e3n = 0
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $since } 5000)) {
            $k = 'WheaOther'
            if ($e.Id -in 1, 18, 20) { $k = 'WheaFatal' }
            elseif ($e.Id -in 17, 19, 47) { $k = 'WheaCorrected' }
            $bdf = ''
            if ([string]$e.Message -match 'Function: (0x[0-9a-fA-F]+:0x[0-9a-fA-F]+:0x[0-9a-fA-F]+)') { $bdf = $Matches[1] }
            $keep = $false
            if ($k -eq 'WheaFatal') { $keep = $true }
            elseif ($k -eq 'WheaOther' -and $e.Id -eq 3 -and $e3n -lt 3) { $keep = $true; $e3n++ }
            if ($keep) {
                $xmlText = ''
                try { $xmlText = ([string]$e.ToXml() -replace '\s+', ' '); if ($xmlText.Length -gt 24000) { $xmlText = $xmlText.Substring(0, 24000) } } catch { }
                $wraw.Add([pscustomobject]@{ Time = $e.TimeCreated.ToString($fmt); Id = [string]$e.Id; Kind = $k; Xml = $xmlText })
            }
            $ev.Add((New-Ev $e.TimeCreated $k $e.Id '' '' '' $bdf '' ([string]$e.Message)))
        }
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'volmgr'; Id = 161; StartTime = $since } 500)) { $ev.Add((New-Ev $e.TimeCreated 'DumpFailed161' 161 '' '' '' '' '' ([string]$e.Message))) }
        foreach ($sp in @('stornvme', 'storahci', 'Microsoft-Windows-StorPort', 'storport', 'Disk', 'Ntfs', 'Microsoft-Windows-Ntfs', 'partmgr')) {
            foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = $sp; Level = 1, 2, 3; StartTime = $since } 400)) { $ev.Add((New-Ev $e.TimeCreated 'Storage' $e.Id '' '' '' '' '' ($sp + ': ' + [string]$e.Message))) }
        }
        foreach ($ln in @('Microsoft-Windows-Storage-Storport/Operational', 'Microsoft-Windows-Storage-Storport/Health')) {
            foreach ($e in (Get-Ev @{ LogName = $ln; Level = 1, 2, 3; StartTime = $since } 3000)) {
                if ($e.Id -eq 524) { $stor524++; continue }
                $ev.Add((New-Ev $e.TimeCreated 'Storage' $e.Id '' '' '' '' '' ($ln + ': ' + [string]$e.Message)))
            }
        }
        foreach ($e in (Get-Ev @{ LogName = 'Microsoft-Windows-Kernel-PnP/Configuration'; Level = 1, 2, 3; StartTime = $since } 200)) { $ev.Add((New-Ev $e.TimeCreated 'PnP' $e.Id '' '' '' '' '' ([string]$e.Message))) }
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12; StartTime = $since } 1000)) { $ev.Add((New-Ev $e.TimeCreated 'Boot' 12 '' '' '' '' '' 'OS started')) }
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 42, 107, 506, 507; StartTime = $since } 2000)) { $ev.Add((New-Ev $e.TimeCreated 'Power' $e.Id '' '' '' '' '' ('Kernel-Power ' + $e.Id))) }
        foreach ($e in (Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = 1; StartTime = $since } 500)) { $ev.Add((New-Ev $e.TimeCreated 'Power' 1 '' '' '' '' '' 'Power-Troubleshooter 1 (woke)')) }
        $o.Cpu37 = @(Get-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Processor-Power'; Id = 37; StartTime = $since } 5000).Count
        foreach ($e in (Get-Ev @{ LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000; StartTime = $since } 1500)) {
            $pp = @($e.Properties)
            if ($pp.Count -ge 8) { $ev.Add((New-Ev $e.TimeCreated 'AppCrash' 1000 ([string]$pp[6].Value) '' '' '' '' ([string]$pp[0].Value) ([string]$pp[3].Value))) }
        }
        foreach ($e in (Get-Ev @{ LogName = 'Application'; ProviderName = 'Windows Error Reporting'; Id = 1001; StartTime = $since } 800)) {
            $m = [string]$e.Message
            $en = ''
            if ($m -match 'Event Name:\s*(\S+)') { $en = $Matches[1] }
            if ($en -match 'Kernel|BlueScreen|WHEA|PCI|Storage|Power') {
                $q1 = ''; if ($m -match 'P1:\s*(\S+)') { $q1 = $Matches[1] }
                $q2 = ''; if ($m -match 'P2:\s*(\S+)') { $q2 = $Matches[1] }
                $q3 = ''; if ($m -match 'P3:\s*(\S+)') { $q3 = $Matches[1] }
                $q4 = ''; if ($m -match 'P4:\s*(\S+)') { $q4 = $Matches[1] }
                $ev.Add((New-Ev $e.TimeCreated 'WerKernel' 1001 $q1 '' '' '' '' ($en + ' P1=' + $q1 + ' P2=' + $q2 + ' P3=' + $q3 + ' P4=' + $q4)))
            }
        }
    }
    $o.Events = $ev.ToArray()
    $cfg['Storport524'] = $stor524

    # Events around each unexpected restart, and the last log entry before it
    $wins = New-Object System.Collections.Generic.List[object]
    $preEv = New-Object System.Collections.Generic.List[object]
    $quiet = New-Object System.Collections.Generic.List[object]
    $baseTab = @{}
    if ($DoPre -and -not $o.Error) {
        try {
            $u41p = @($ev | Where-Object { $_.Kind -eq 'Unexpected41' })
            $u6p = @($ev | Where-Object { $_.Kind -eq 'Unexpected6008' })
            $bootsDt = @($ev | Where-Object { $_.Kind -eq 'Boot' } | ForEach-Object { [datetime]::ParseExact($_.Time, $fmt, $icv) } | Sort-Object)
            foreach ($u in $u41p) {
                $ut = [datetime]::ParseExact($u.Time, $fmt, $icv)
                $eff = $ut
                foreach ($s6 in $u6p) {
                    $st6 = [datetime]::ParseExact($s6.Time, $fmt, $icv)
                    if ([math]::Abs(($ut - $st6).TotalSeconds) -le 180 -and $s6.Down) { $eff = [datetime]::ParseExact($s6.Down, $fmt, $icv); break }
                }
                if ($eff -gt $ut) { $eff = $ut }
                $bs = $ut
                $bcand = @($bootsDt | Where-Object { $_ -le $ut })
                if ($bcand.Count -gt 0) { $bs = $bcand[$bcand.Count - 1] }
                $wsd = $eff.AddMinutes(-$PreMin)
                $wed = $eff.AddMinutes($PostMin)
                if ($wed -gt $bs) { $wed = $bs }
                $wins.Add([pscustomobject]@{ CrashTime = [string]$u.Time; Code = [string]$u.Code; Eff = $eff.ToString($fmt); Start = $wsd.ToString($fmt); End = $wed.ToString($fmt); BootStart = $bs.ToString($fmt) })
                $sysQ = @(Get-Ev @{ LogName = 'System'; StartTime = $bs.AddMinutes(-30); EndTime = $bs.AddSeconds(-1) } 4000)
                $lastE = $null
                $bk = @(0, 0, 0, 0, 0, 0)
                foreach ($e in $sysQ) {
                    if ($null -eq $lastE -or $e.TimeCreated -gt $lastE.TimeCreated) { $lastE = $e }
                    $bi = [int][math]::Floor(($bs - $e.TimeCreated).TotalMinutes / 5)
                    if ($bi -ge 0 -and $bi -le 5) { $bk[$bi] = $bk[$bi] + 1 }
                }
                $lt = ''; $lp = ''; $li = ''; $qm = ''
                if ($lastE) { $lt = $lastE.TimeCreated.ToString($fmt); $lp = [string]$lastE.ProviderName; $li = [string]$lastE.Id; $qm = [math]::Round(($bs - $lastE.TimeCreated).TotalMinutes, 1) }
                $quiet.Add([pscustomobject]@{ CrashTime = [string]$u.Time; BootStart = $bs.ToString($fmt); LastTime = $lt; LastProvider = $lp; LastId = $li; QuietMin = $qm; Buckets = ($bk -join ',') })
            }
            if ($wins.Count -gt 0) {
                $allE = New-Object System.Collections.Generic.List[object]
                foreach ($ln in @('System', 'Application')) {
                    foreach ($e in (Get-Ev @{ LogName = $ln; Level = 1, 2, 3; StartTime = $since } 8000)) { $allE.Add($e) }
                }
                foreach ($e in $allE) {
                    $bk2 = ([string]$e.ProviderName) + '|' + [string]$e.Id
                    if ($baseTab.ContainsKey($bk2)) { $baseTab[$bk2] = $baseTab[$bk2] + 1 } else { $baseTab[$bk2] = 1 }
                }
                foreach ($w in $wins) {
                    $wsd = [datetime]::ParseExact($w.Start, $fmt, $icv)
                    $wed = [datetime]::ParseExact($w.End, $fmt, $icv)
                    $inW = @($allE | Where-Object { $_.TimeCreated -ge $wsd -and $_.TimeCreated -le $wed } | Sort-Object Level, TimeCreated)
                    $n = 0
                    foreach ($e in $inW) {
                        if ($n -ge 150) { break }
                        $pn = [string]$e.ProviderName
                        if ($pn -eq 'Microsoft-Windows-Kernel-Power' -and $e.Id -eq 41) { continue }
                        if ($pn -eq 'EventLog' -and $e.Id -in 6005, 6006, 6008, 6009, 6013) { continue }
                        $txt = ''
                        try { $txt = ([string]$e.Message -replace '\s+', ' ') } catch { }
                        if (-not $txt) { try { $txt = ([string]$e.Properties[0].Value -replace '\s+', ' ') } catch { } }
                        if ($txt.Length -gt 220) { $txt = $txt.Substring(0, 220) }
                        $preEv.Add([pscustomobject]@{ CrashTime = [string]$w.CrashTime; Time = $e.TimeCreated.ToString($fmt); Log = [string]$e.LogName; Level = [int]$e.Level; Provider = $pn; Id = [string]$e.Id; Text = $txt })
                        $n++
                    }
                }
            }
        }
        catch { $notes.Add('Events before the crashes: ' + $_.Exception.Message) }
    }
    $o.Wins = $wins.ToArray()
    $o.Pre = $preEv.ToArray()
    $o.Quiet = $quiet.ToArray()
    $o.Base = @($baseTab.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Key = [string]$_.Key; Count = [int]$_.Value } })

    # Driver and software inventory
    $drv = New-Object System.Collections.Generic.List[object]
    $sw = New-Object System.Collections.Generic.List[object]
    if ($DoDrv) {
        try {
            $seenD = @{}
            foreach ($d in @(Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop)) {
                if (-not $d.DeviceName) { continue }
                $dd = ''
                if ($d.DriverDate) { try { $dd = ([datetime]$d.DriverDate).ToString('yyyy-MM-dd') } catch { } }
                $dk = ([string]$d.DeviceName) + '|' + ([string]$d.DriverProviderName) + '|' + ([string]$d.DriverVersion)
                if ($seenD.ContainsKey($dk)) { continue }
                $seenD[$dk] = $true
                $drv.Add([pscustomobject]@{ Name = [string]$d.DeviceName; Class = [string]$d.DeviceClass; Provider = [string]$d.DriverProviderName; Version = [string]$d.DriverVersion; Date = $dd; Inf = [string]$d.InfName })
            }
        }
        catch { $notes.Add('Driver inventory: ' + $_.Exception.Message) }
        try {
            $swPat = 'gmk|k15|driver|intel|realtek|mediatek|amd |nvidia|bundle|chipset|firmware|bios|wi-?fi|bluetooth|audio|graphics|thunderbolt|serial io|management engine'
            $seenS = @{}
            foreach ($rk in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
                foreach ($k in @(Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue)) {
                    $nm = [string]$k.DisplayName
                    if (-not $nm) { continue }
                    if ($nm -notmatch $swPat) { continue }
                    $sk = $nm + '|' + [string]$k.DisplayVersion
                    if ($seenS.ContainsKey($sk)) { continue }
                    $seenS[$sk] = $true
                    $sw.Add([pscustomobject]@{ Name = $nm; Version = [string]$k.DisplayVersion; Publisher = [string]$k.Publisher })
                }
            }
        }
        catch { $notes.Add('Software list: ' + $_.Exception.Message) }
    }
    $o.Drivers = $drv.ToArray()
    $o.Software = $sw.ToArray()

    $dumps = New-Object System.Collections.Generic.List[object]
    try {
        if (Test-Path -LiteralPath 'C:\Windows\MEMORY.DMP') { $f = Get-Item -LiteralPath 'C:\Windows\MEMORY.DMP' -ErrorAction Stop; $dumps.Add([pscustomobject]@{ Path = [string]$f.FullName; Time = $f.LastWriteTime.ToString($fmt); SizeMB = [int]($f.Length / 1MB) }) }
        foreach ($f in @(Get-ChildItem -LiteralPath 'C:\Windows\Minidump' -Filter *.dmp -ErrorAction SilentlyContinue)) { $dumps.Add([pscustomobject]@{ Path = [string]$f.FullName; Time = $f.LastWriteTime.ToString($fmt); SizeMB = [int]($f.Length / 1MB) }) }
        foreach ($f in @(Get-ChildItem -LiteralPath 'C:\Windows\LiveKernelReports' -Filter *.dmp -Recurse -ErrorAction SilentlyContinue | Select-Object -First 30)) { $dumps.Add([pscustomobject]@{ Path = [string]$f.FullName; Time = $f.LastWriteTime.ToString($fmt); SizeMB = [int]($f.Length / 1MB) }) }
    }
    catch { $notes.Add('Dump file listing: ' + $_.Exception.Message) }
    $o.Dumps = $dumps.ToArray()

    $edge = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($u in @(Get-ChildItem -LiteralPath 'C:\Users' -Directory -ErrorAction SilentlyContinue)) {
            $rep = Join-Path $u.FullName 'AppData\Local\Microsoft\Edge\User Data\Crashpad\reports'
            if (-not (Test-Path -LiteralPath $rep)) { continue }
            foreach ($f in @(Get-ChildItem -LiteralPath $rep -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.dmp' -and $_.LastWriteTime -ge $since })) {
                $edge.Add([pscustomobject]@{ User = [string]$u.Name; Time = $f.LastWriteTime.ToString($fmt) })
            }
        }
    }
    catch { $notes.Add('Edge crash file listing: ' + $_.Exception.Message) }
    $o.EdgeDumps = $edge.ToArray()
    $o.Cfg = New-Object PSObject -Property $cfg
    $o.Mem = $mem.ToArray()
    $o.Disks = $dsk.ToArray()
    $o.WheaRaw = $wraw.ToArray()
    $o.Notes = $notes.ToArray()
    return $o
}

#region Main
Head ('Test-GFleet v{0}  -  {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
Say ('  Running as      : {0}\{1} on {2}' -f $env:USERDOMAIN, $env:USERNAME, $env:COMPUTERNAME)
Say ('  Look back       : {0} day(s)' -f $Days)
Say ('  Scheduled reboot: {0}   (events within {1} minute(s) of it count as "near the scheduled reboot")' -f $schedTs.ToString('hh\:mm'), $ScheduledWindowMinutes)
if ($NoPreCrash) { Say '  Before-crash events: skipped (-NoPreCrash)' } else { Say ('  Before-crash events: {0} min before the last-alive time up to {1} min after it, never past the restart' -f $PreMinutes, $PostMinutes) }
if ($NoDrivers) { Say '  Drivers/software   : skipped (-NoDrivers)' } else { Say '  Drivers/software   : collected' }
if ($NoHardware) { Say '  Hardware inventory : skipped (-NoHardware)' } else { Say '  Hardware inventory : collected (memory, board, BIOS, CPU, NVMe, PCIe link, configuration)' }
if ($script:LogOk) { Say ('  Log file        : {0}' -f $script:LogFile) }

Head '1. Finding the computers'
$gc = [System.Collections.Generic.List[object]]::new()
if ($Computer -and @($Computer | Where-Object { $_ }).Count -gt 0) {
    foreach ($c0 in @($Computer)) {
        foreach ($c in ([string]$c0 -split '[,; ]+')) {
            if (-not $c) { continue }
            $gc.Add([pscustomobject]@{ Name = (Get-Short $c); Fqdn = $c; Os = ''; LastLogon = $null })
        }
    }
    Say ('  Using the {0} computer name(s) you gave (no AD search).' -f $gc.Count) 'Gray'
}
else {
    try {
        Add-Type -AssemblyName System.DirectoryServices -ErrorAction Stop
        $ds = [System.DirectoryServices.DirectorySearcher]::new()
        $ds.Filter = ('(&(objectCategory=computer)(name={0})(!(userAccountControl:1.2.840.113556.1.4.803:=2)))' -f $NameFilter)
        $ds.PageSize = 500
        foreach ($pn in @('name', 'dnshostname', 'operatingsystem', 'lastlogontimestamp')) { [void]$ds.PropertiesToLoad.Add($pn) }
        $rs = $ds.FindAll()
        foreach ($r in $rs) {
            $nm = [string]$r.Properties['name'][0]
            $fq = $nm
            if ($r.Properties['dnshostname'].Count -gt 0) { $fq = [string]$r.Properties['dnshostname'][0] }
            $os = ''
            if ($r.Properties['operatingsystem'].Count -gt 0) { $os = [string]$r.Properties['operatingsystem'][0] }
            $ll = $null
            if ($r.Properties['lastlogontimestamp'].Count -gt 0) { try { $ll = [datetime]::FromFileTime([int64]$r.Properties['lastlogontimestamp'][0]) } catch { } }
            $gc.Add([pscustomobject]@{ Name = $nm; Fqdn = $fq; Os = $os; LastLogon = $ll })
        }
        $rs.Dispose()
    }
    catch {
        Bad ('Active Directory search failed: {0}' -f $_.Exception.Message)
        exit 3
    }
    Say ('  Enabled AD computers named {0}: {1}' -f $NameFilter, $gc.Count) 'White'
}
if ($gc.Count -eq 0) { Bad 'No computers to check.'; exit 3 }
$gc = [System.Collections.Generic.List[object]]@($gc | Sort-Object Name)
Note ('Name only decides which PCs are checked: any PC whose name ends with the letter is included, GMKtec or not. The model is shown for every PC read.')

Head '2. Which of them are turned on'
Say ('  Testing DNS, TCP 5985 and ping for {0} computer(s), {1} at a time ...' -f $gc.Count, $ThrottleLimit) 'DarkGray'
$tmo = $TimeoutMs
$targets = @($gc | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Fqdn = $_.Fqdn } })
$reach = @($targets | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
    $t0 = $_
    $r = [pscustomobject]@{ Name = $t0.Name; Fqdn = $t0.Fqdn; Ip = ''; Dns = $false; Tcp = $false; Ping = $false }
    try {
        $a = [System.Net.Dns]::GetHostAddresses($t0.Fqdn) | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } | Select-Object -First 1
        if ($a) { $r.Ip = $a.ToString(); $r.Dns = $true }
    }
    catch { }
    if ($r.Dns) {
        $c = [System.Net.Sockets.TcpClient]::new()
        try {
            $tk = $c.ConnectAsync($r.Ip, 5985)
            if ($tk.Wait($using:tmo) -and $c.Connected) { $r.Tcp = $true }
        }
        catch { }
        finally { $c.Close() }
        if (-not $r.Tcp) {
            try {
                $pg = [System.Net.NetworkInformation.Ping]::new()
                $pr = $pg.Send($r.Ip, 1000)
                if ($pr.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $r.Ping = $true }
            }
            catch { }
        }
    }
    $r
})
$reachBy = @{}
foreach ($r in $reach) { $reachBy[$r.Name.ToLowerInvariant()] = $r }
$upList = @($reach | Where-Object { $_.Tcp } | ForEach-Object { $_.Fqdn })
Say ('  WinRM answers on {0} of {1}.' -f $upList.Count, $gc.Count) 'White'

Head ('3. Reading the event logs, hardware and drivers ({0} PC(s), about three to six minutes)' -f $upList.Count)
$probeBy = @{}
$errBy = @{}
$sendUtc = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$recvUtc = $sendUtc
if ($upList.Count -gt 0) {
    $so = New-PSSessionOption -OpenTimeout 20000 -OperationTimeout 900000 -NoMachineProfile
    $remErr = $null
    $res = @(Invoke-Command -ComputerName $upList -ConfigurationName 'Microsoft.PowerShell' -SessionOption $so -ThrottleLimit $ThrottleLimit -ScriptBlock $Script:Probe -ArgumentList @($Days, $PreMinutes, $PostMinutes, (-not $NoPreCrash), (-not $NoDrivers), (-not $NoHardware)) -ErrorAction SilentlyContinue -ErrorVariable remErr)
    foreach ($r in $res) {
        if ($r -and $r.PSObject.Properties['IsProbe']) {
            $pk = (Get-Short $r.PSComputerName).ToLowerInvariant()
            $probeBy[$pk] = $r
        }
    }
    $recvUtc = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    foreach ($er in @($remErr)) {
        if (-not $er) { continue }
        $tn = ''
        try { if ($er.TargetObject) { $tn = [string]$er.TargetObject } } catch { }
        if (-not $tn) { try { $tn = [string]$er.OriginInfo.PSComputerName } catch { } }
        if (-not $tn) { continue }
        $k = (Get-Short $tn).ToLowerInvariant()
        if (-not $errBy.ContainsKey($k)) { $errBy[$k] = (([string]$er.Exception.Message) -replace '\s+', ' ') }
    }
    Say ('  Read {0} PC(s); {1} session error(s).' -f $probeBy.Count, $errBy.Count) 'White'
}

# Analysis helpers
$bcNames = @{ '0x1a' = 'MEMORY_MANAGEMENT'; '0x124' = 'WHEA_UNCORRECTABLE_ERROR'; '0x9c' = 'MACHINE_CHECK_EXCEPTION'; '0x7a' = 'KERNEL_DATA_INPAGE_ERROR'; '0x50' = 'PAGE_FAULT_IN_NONPAGED_AREA'; '0x4e' = 'PFN_LIST_CORRUPT'; '0x19' = 'BAD_POOL_HEADER'; '0xc2' = 'BAD_POOL_CALLER'; '0xa' = 'IRQL_NOT_LESS_OR_EQUAL'; '0xd1' = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL'; '0x1e' = 'KMODE_EXCEPTION_NOT_HANDLED'; '0x3b' = 'SYSTEM_SERVICE_EXCEPTION'; '0x7e' = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED'; '0x139' = 'KERNEL_SECURITY_CHECK_FAILURE'; '0x133' = 'DPC_WATCHDOG_VIOLATION'; '0x116' = 'VIDEO_TDR_FAILURE'; '0xef' = 'CRITICAL_PROCESS_DIED'; '0x154' = 'UNEXPECTED_STORE_EXCEPTION'; '0xc000021a' = 'WINLOGON_OR_CSRSS_TERMINATED'; '0x13a' = 'KERNEL_MODE_HEAP_CORRUPTION'; '0x9f' = 'DRIVER_POWER_STATE_FAILURE'; '0x7f' = 'UNEXPECTED_KERNEL_MODE_TRAP'; '0x77' = 'KERNEL_STACK_INPAGE_ERROR'; '0x7b' = 'INACCESSIBLE_BOOT_DEVICE'; '0xc4' = 'DRIVER_VERIFIER_DETECTED_VIOLATION'; '0x24' = 'NTFS_FILE_SYSTEM' }
$memClass = @('0x1a', '0x4e', '0x50', '0x19', '0xc2', '0x124', '0x9c', '0x13a')
$coreDrvClass = '^(DISPLAY|NET|BLUETOOTH|MEDIA|SYSTEM|HDC|SCSIADAPTER|FIRMWARE|PROCESSOR|SENSOR|CAMERA)$'
function Get-BcLabel {
    param([string]$Code)
    $c = ([string]$Code).ToLowerInvariant()
    if ($bcNames.ContainsKey($c)) { return ('{0} {1}' -f $c, $bcNames[$c]) }
    return $c
}
function Get-SchedDist {
    param([string]$T)
    try {
        $d = [datetime]::ParseExact($T, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
        return [math]::Abs(($d.TimeOfDay - $schedTs).TotalMinutes)
    }
    catch { return 99999 }
}
function Get-LevelName {
    param($L)
    $n = [int]$L
    if ($n -eq 1) { return 'CRIT' }
    if ($n -eq 2) { return 'ERROR' }
    if ($n -eq 3) { return 'WARN' }
    return 'INFO'
}
function Get-ParsedTime {
    param([string]$T)
    try { return [datetime]::ParseExact($T, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
}
$sinceDt = (Get-Date).AddDays(-$Days)

$rows = [System.Collections.Generic.List[object]]::new()
$allEv = [System.Collections.Generic.List[object]]::new()
$allPre = [System.Collections.Generic.List[object]]::new()
$allDrv = [System.Collections.Generic.List[object]]::new()
$wheaRaw = [System.Collections.Generic.List[object]]::new()
foreach ($g in $gc) {
    $k = $g.Name.ToLowerInvariant()
    $row = [pscustomobject]@{ Computer = $g.Name; State = ''; Detail = ''; Model = ''; Bios = ''; Build = ''; LastBoot = ''; LogDays = 0; ClockSkewMin = 0; Unexpected = 0; Crash = 0; NoBugcheck = 0; WheaFatal = 0; WheaCorrected = 0; DumpFailed = 0
        Storage = 0; Dumps = 0; LiveKernel = 0; EdgeDumps = 0; AppCrash = 0; WerKernel = 0; Cpu37 = 0; BootsSched = 0; BootsOther = 0; NearSched = 0; PreEvents = 0; DriverCount = 0
        MemModules = 0; MemTotalGB = 0; MemParts = ''; MemSpeed = ''; MemSig = ''; NvmeModel = ''; NvmeFw = ''; LinkText = ''
        CrashDumpEnabled = ''; AutoReboot = ''; PagefileMB = 0; Flags = ''
        P = $null; Cfg = $null; Mem = @(); Disks = @(); Nvme = $null; Attr = @{}; Boots = @(); Power = @(); Quiet = @()
        U = @(); BC = @(); WF = @(); DF = @(); ED = @(); DM = @(); Wins = @(); Pre = @(); Base = @(); DrvKeys = @(); DrvCoreKeys = @(); SwKeys = @() }
    $r = $reachBy[$k]
    if (-not $r -or -not $r.Dns) { $row.State = 'NO_DNS'; $row.Detail = 'no IP address for this name'; $rows.Add($row); continue }
    if (-not $r.Tcp) {
        $row.State = 'TCP_UNAVAILABLE'
        if ($r.Ping) { $row.Detail = 'answers ping, WinRM closed' } else { $row.Detail = 'no answer (probably powered off)' }
        $rows.Add($row)
        continue
    }
    if (-not $probeBy.ContainsKey($k)) {
        $row.State = 'SESSION_FAILED'
        if ($errBy.ContainsKey($k)) { $row.Detail = $errBy[$k] } else { $row.Detail = 'WinRM answered but returned nothing' }
        $rows.Add($row)
        continue
    }
    $p = $probeBy[$k]
    $row.P = $p
    $row.Model = ('{0} {1}' -f $p.Maker, $p.Model).Trim()
    $row.Bios = [string]$p.Bios
    $row.Build = [string]$p.Build
    $row.LastBoot = [string]$p.LastBoot
    $row.CrashDumpEnabled = [string]$p.CrashDumpEnabled
    $row.AutoReboot = [string]$p.AutoReboot
    $row.PagefileMB = [int]$p.PagefileMB
    $row.Cpu37 = [int]$p.Cpu37
    try {
        $pu = [int64]$p.UtcUnix
        if ($pu -gt 0) {
            if ($pu -gt $recvUtc) { $row.ClockSkewMin = [math]::Round(($pu - $recvUtc) / 60.0, 1) }
            elseif ($pu -lt $sendUtc) { $row.ClockSkewMin = [math]::Round(($pu - $sendUtc) / 60.0, 1) }
        }
    }
    catch { }
    if ($p.Error -or -not $p.LogOldest) { $row.State = 'COLLECTION_FAILED'; $row.Detail = [string]$p.Error; $rows.Add($row); continue }
    $row.State = 'COMPLETE'
    $lo = Get-ParsedTime ([string]$p.LogOldest)
    if ($lo) { $row.LogDays = [int][math]::Max(0, [math]::Min($Days, [math]::Floor(((Get-Date) - $lo).TotalDays))) }
    $evs = @(Get-Items $p.Events)
    foreach ($e in $evs) { $allEv.Add([pscustomobject]@{ Computer = $g.Name; Time = $e.Time; Kind = $e.Kind; Id = $e.Id; Code = $e.Code; P1 = $e.P1; Dump = $e.Dump; Bdf = $e.Bdf; Down = $e.Down; Text = $e.Text; Detail = $e.Detail }) }
    foreach ($wr in @(Get-Items $p.WheaRaw)) { $wheaRaw.Add([pscustomobject]@{ Computer = $g.Name; Time = $wr.Time; Id = $wr.Id; Kind = $wr.Kind; Xml = $wr.Xml }) }
    $u41 = @($evs | Where-Object { $_.Kind -eq 'Unexpected41' } | Sort-Object Time)
    $u6008 = @($evs | Where-Object { $_.Kind -eq 'Unexpected6008' })
    foreach ($u in $u41) {
        $u | Add-Member -NotePropertyName Eff -NotePropertyValue $u.Time -Force
        try {
            $ut = [datetime]::ParseExact($u.Time, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
            foreach ($s in $u6008) {
                $st = [datetime]::ParseExact($s.Time, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
                if ([math]::Abs(($ut - $st).TotalSeconds) -le 180 -and $s.Down) { $u.Eff = $s.Down; break }
            }
        }
        catch { }
    }
    $bc1001 = @($evs | Where-Object { $_.Kind -eq 'BugCheck1001' } | Sort-Object Time)
    $wf = @($evs | Where-Object { $_.Kind -eq 'WheaFatal' } | Sort-Object Time)
    $wc = @($evs | Where-Object { $_.Kind -eq 'WheaCorrected' })
    $df = @($evs | Where-Object { $_.Kind -eq 'DumpFailed161' } | Sort-Object Time)
    $st = @($evs | Where-Object { $_.Kind -eq 'Storage' })
    $bo = @($evs | Where-Object { $_.Kind -eq 'Boot' })
    $dm = @(Get-Items $p.Dumps | Where-Object { try { [datetime]::ParseExact([string]$_.Time, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) -ge $sinceDt } catch { $false } } | Sort-Object Time -Descending)
    $ed = @(Get-Items $p.EdgeDumps | Sort-Object Time)
    $row.Unexpected = $u41.Count
    $row.Crash = @($u41 | Where-Object { $_.Code -ne '0x0' }).Count
    $row.NoBugcheck = @($u41 | Where-Object { $_.Code -eq '0x0' }).Count
    $row.WheaFatal = $wf.Count
    $row.WheaCorrected = $wc.Count
    $row.DumpFailed = $df.Count
    $row.Storage = $st.Count
    $row.Dumps = $dm.Count
    $row.LiveKernel = @($dm | Where-Object { [string]$_.Path -match 'LiveKernelReports' }).Count
    $row.EdgeDumps = $ed.Count
    $row.AppCrash = @($evs | Where-Object { $_.Kind -eq 'AppCrash' }).Count
    $row.WerKernel = @($evs | Where-Object { $_.Kind -eq 'WerKernel' }).Count
    $row.BootsSched = @($bo | Where-Object { (Get-SchedDist $_.Time) -le $ScheduledWindowMinutes }).Count
    $row.BootsOther = $bo.Count - $row.BootsSched
    $row.Boots = @($bo | ForEach-Object { Get-ParsedTime ([string]$_.Time) } | Where-Object { $null -ne $_ } | Sort-Object)
    $row.Power = @($evs | Where-Object { $_.Kind -eq 'Power' } | Sort-Object Time)
    $dErrN = 0
    $nvResetN = 0
    $ioStallN = 0
    foreach ($s5 in @($evs | Where-Object { $_.Kind -eq 'Storage' })) {
        $tx5 = [string]$s5.Text
        $id5 = [string]$s5.Id
        if ($tx5 -match '^Disk: ' -and @('7', '11', '51', '153') -contains $id5) { $dErrN++ }
        elseif ($tx5 -match '^(Microsoft-Windows-)?Ntfs: ' -and @('50', '55', '57') -contains $id5) { $dErrN++ }
        elseif ($tx5 -match '^(stornvme|storahci): ' -and $id5 -eq '129') { $nvResetN++ }
        elseif ($tx5 -match '^Microsoft-Windows-Storage-Storport/Operational: ' -and $id5 -eq '557') { $ioStallN++ }
    }
    $wakeN = 0
    $plossN = 0
    foreach ($u5 in $u41) {
        $bt5 = Get-ParsedTime ([string]$u5.Time)
        $ef5 = Get-ParsedTime ([string]$u5.Eff)
        if ($null -eq $bt5) { continue }
        foreach ($pw5 in $row.Power) {
            if ([string]$pw5.Id -in @('1', '107')) {
                $pt5 = Get-ParsedTime ([string]$pw5.Time)
                if ($pt5 -and $pt5 -le $bt5 -and ($bt5 - $pt5).TotalMinutes -le 5) { $wakeN++; break }
            }
        }
        if ($u5.Code -eq '0x0' -and $null -ne $ef5 -and ($bt5 - $ef5).TotalMinutes -gt 120) { $plossN++ }
    }
    $row | Add-Member -NotePropertyName DiskErr -NotePropertyValue $dErrN -Force
    $row | Add-Member -NotePropertyName NvmeReset -NotePropertyValue $nvResetN -Force
    $row | Add-Member -NotePropertyName IoStall -NotePropertyValue $ioStallN -Force
    $row | Add-Member -NotePropertyName WakeRestart -NotePropertyValue $wakeN -Force
    $row | Add-Member -NotePropertyName PowerLoss -NotePropertyValue $plossN -Force
    $nearU = @($u41 | Where-Object { (Get-SchedDist $_.Eff) -le $ScheduledWindowMinutes })
    $nearW = @($wf | Where-Object { (Get-SchedDist $_.Time) -le $ScheduledWindowMinutes })
    $row.NearSched = $nearU.Count + $nearW.Count
    $row.U = $u41
    $row.BC = $bc1001
    $row.WF = $wf
    $row.DF = $df
    $row.ED = $ed
    $row.DM = $dm
    $row.Wins = @(Get-Items $p.Wins)
    $row.Pre = @(Get-Items $p.Pre)
    $row.Base = @(Get-Items $p.Base)
    $row.Quiet = @(Get-Items $p.Quiet)
    $row.PreEvents = $row.Pre.Count
    foreach ($pe in $row.Pre) { $allPre.Add([pscustomobject]@{ Computer = $g.Name; CrashTime = $pe.CrashTime; Time = $pe.Time; Log = $pe.Log; Level = (Get-LevelName $pe.Level); Provider = $pe.Provider; Id = $pe.Id; Text = $pe.Text }) }
    $drvAll = @(Get-Items $p.Drivers)
    $swAll = @(Get-Items $p.Software)
    $row.DriverCount = $drvAll.Count
    $nonMs = @($drvAll | Where-Object { [string]$_.Provider -notmatch '^Microsoft( Windows)?$' -and [string]$_.Provider })
    $row.DrvKeys = @($nonMs | ForEach-Object { '{0}|{1}|{2}' -f $_.Name, $_.Provider, $_.Version } | Sort-Object -Unique)
    $row.DrvCoreKeys = @($nonMs | Where-Object { ([string]$_.Class).ToUpperInvariant() -match $coreDrvClass } | ForEach-Object { '{0}|{1}|{2}' -f $_.Name, $_.Provider, $_.Version } | Sort-Object -Unique)
    $row.SwKeys = @($swAll | ForEach-Object { '{0}|{1}' -f $_.Name, $_.Version } | Sort-Object -Unique)
    foreach ($d in $drvAll) { $allDrv.Add([pscustomobject]@{ Computer = $g.Name; Class = [string]$d.Class; Name = [string]$d.Name; Provider = [string]$d.Provider; Version = [string]$d.Version; Date = [string]$d.Date; Inf = [string]$d.Inf }) }
    foreach ($s2 in $swAll) { $allDrv.Add([pscustomobject]@{ Computer = $g.Name; Class = 'SOFTWARE'; Name = [string]$s2.Name; Provider = [string]$s2.Publisher; Version = [string]$s2.Version; Date = ''; Inf = '' }) }

    # Hardware and configuration facts for the comparison (section 9) and the inventory CSV
    $cfg = $p.Cfg
    $row.Cfg = $cfg
    $memL = @(Get-Items $p.Mem)
    $dskL = @(Get-Items $p.Disks)
    $row.Mem = $memL
    $row.Disks = $dskL
    $row.MemModules = $memL.Count
    $row.MemTotalGB = [int](($memL | Measure-Object -Property CapGB -Sum).Sum)
    $row.MemParts = ((@($memL | ForEach-Object { ('{0} {1}' -f $_.Mfr, $_.Part).Trim() }) | Sort-Object -Unique) -join ' + ')
    $row.MemSpeed = ((@($memL | ForEach-Object { '{0}/{1}' -f $_.Rated, $_.Config }) | Sort-Object -Unique) -join ' + ')
    $row.MemSig = ((@($memL | ForEach-Object { '{0}:{1}GB {2}/{3}MHz {4} {5}' -f $_.Slot, $_.CapGB, $_.Config, $_.Rated, $_.Mfr, $_.Part } | Sort-Object)) -join ' | ')
    $nv = @($dskL | Where-Object { $_.Bus -eq 'NVMe' } | Select-Object -First 1)
    if ($nv.Count -eq 0) { $nv = @($dskL | Select-Object -First 1) }
    if ($nv.Count -gt 0) { $row.Nvme = $nv[0]; $row.NvmeModel = [string]$nv[0].Model; $row.NvmeFw = [string]$nv[0].Firmware }
    if ($null -ne $cfg) { $row.LinkText = [string]$cfg.PcieLink }
    $gpu = @($drvAll | Where-Object { ([string]$_.Class) -eq 'DISPLAY' -and [string]$_.Provider -notmatch '^Microsoft' } | Select-Object -First 1)
    $wifi = @($drvAll | Where-Object { ([string]$_.Class) -eq 'NET' -and [string]$_.Name -match 'Wi-?Fi|Wireless|WLAN' } | Select-Object -First 1)
    $bt = @($drvAll | Where-Object { ([string]$_.Class) -eq 'BLUETOOTH' -and [string]$_.Provider -notmatch '^Microsoft' } | Select-Object -First 1)
    $ramShown = $row.MemTotalGB
    if ($row.MemModules -eq 0) { $ramShown = [math]::Round([double]$p.RamGB, 0) }
    Set-Attr $row 'Pagefile size MB' $row.PagefileMB
    Set-Attr $row 'Pagefile managed by Windows' $p.AutoPagefile
    Set-Attr $row 'RAM total GB' $ramShown
    if ($null -ne $cfg) {
        if (-not $NoHardware) {
            Set-Attr $row 'Memory modules installed' $row.MemModules
            Set-Attr $row 'Memory slots used' ((@($memL | ForEach-Object { $_.Slot } | Sort-Object)) -join ',')
            Set-Attr $row 'Memory module (maker part number)' $row.MemParts
            Set-Attr $row 'Memory speed rated/configured MHz' $row.MemSpeed
            Set-Attr $row 'Memory type' ((@($memL | ForEach-Object { $_.Type } | Sort-Object -Unique)) -join '+')
            Set-Attr $row 'Memory voltage mV' ((@($memL | ForEach-Object { $_.Volt } | Sort-Object -Unique)) -join '+')
            Set-Attr $row 'Board product / version' ('{0} / {1}' -f $cfg.BoardProduct, $cfg.BoardVersion)
            $bsn = [string]$cfg.BoardSerial
            if ($bsn.Length -gt 6) { $bsn = $bsn.Substring(0, 6) }
            Set-Attr $row 'Board serial (first 6 characters)' $bsn
            Set-Attr $row 'BIOS version / date / revision' ('{0} / {1} / {2}' -f $p.Bios, $cfg.BiosDate, $cfg.BiosRevision)
            Set-Attr $row 'Embedded controller version' $cfg.EcVersion
            Set-Attr $row 'CPU' $cfg.CpuName
            Set-Attr $row 'CPU microcode (raw)' $cfg.Microcode
            Set-Attr $row 'NVMe model' $row.NvmeModel
            Set-Attr $row 'NVMe firmware' $row.NvmeFw
            Set-Attr $row 'NVMe PCIe link (raw)' $cfg.PcieLink
            Set-Attr $row 'Standby type' $cfg.Standby
            Set-Attr $row 'VBS status / services running' ('{0} / {1}' -f $cfg.VbsStatus, $cfg.VbsRunning)
        }
        Set-Attr $row 'Windows install date' $cfg.InstallDate
        Set-Attr $row 'Kernel file version' $cfg.Kernel
        Set-Attr $row 'Fast Startup' $cfg.FastStartup
        Set-Attr $row 'Hibernate enabled' $cfg.Hibernate
        Set-Attr $row 'HVCI (memory integrity) registry' $cfg.HvciRegistry
        Set-Attr $row 'Smart App Control (0 = off; 1 or 2 = on or evaluation)' $cfg.SmartAppControl
        Set-Attr $row 'BlackBox recorder service' $cfg.BlackBox
        Set-Attr $row 'Reliability TimeStampInterval' $cfg.TimeStampInterval
        Set-Attr $row 'Dump settings' $cfg.DumpSettings
    }
    Set-Attr $row 'Windows build' $p.Build
    if ($gpu.Count -gt 0) { Set-Attr $row 'Display driver' ('{0} {1}' -f $gpu[0].Name, $gpu[0].Version) }
    if ($wifi.Count -gt 0) { Set-Attr $row 'Wi-Fi driver' ('{0} {1}' -f $wifi[0].Name, $wifi[0].Version) }
    if ($bt.Count -gt 0) { Set-Attr $row 'Bluetooth driver' ('{0} {1}' -f $bt[0].Name, $bt[0].Version) }
    $schedYes = 'no'
    if ($row.BootsSched -gt 0) { $schedYes = 'yes' }
    Set-Attr $row 'Booted at the scheduled time in this log' $schedYes
    $wcy = 'no'
    if ($row.WheaCorrected -gt 0) { $wcy = 'yes' }
    Set-Attr $row 'Corrected WHEA events seen' $wcy

    $fl = [System.Collections.Generic.List[string]]::new()
    if ($row.Crash -gt 0) { $fl.Add('crash') }
    if ($row.NoBugcheck -gt 0) { $fl.Add('no-bugcheck') }
    if ($row.WheaFatal -gt 0) { $fl.Add('whea-fatal') }
    if ($row.DumpFailed -gt 0) { $fl.Add('dump-failed') }
    if ($row.Crash -gt 0 -and $row.Dumps -eq 0) { $fl.Add('no-dump-file') }
    if ($row.Storage -gt 0) { $fl.Add('storage-err') }
    if ($row.EdgeDumps -gt 0) { $fl.Add('edge-crash') }
    if ($row.LiveKernel -gt 0 -or $row.WerKernel -gt 0) { $fl.Add('live-kernel') }
    if ($row.NearSched -gt 0) { $fl.Add('near-sched') }
    if ($row.LogDays -lt $MinCleanLogDays) { $fl.Add('short-log') }
    if ($row.DiskErr -gt 0) { $fl.Add('disk-error') }
    if ($row.NvmeReset -gt 0) { $fl.Add('drive-reset') }
    if ($row.IoStall -gt 0) { $fl.Add('io-stall') }
    if ($row.WakeRestart -gt 0) { $fl.Add('wake-restart') }
    if ($row.PowerLoss -gt 0) { $fl.Add('long-gap-restart') }
    if ([math]::Abs($row.ClockSkewMin) -gt 5) { $fl.Add('clock-off') }
    $row.Flags = ($fl -join ' ')
    $rows.Add($row)
}

# v0.4: every PC logs some storage problem events, so only an unusually high rate per day counts
$stRates = [System.Collections.Generic.List[double]]::new()
foreach ($r in $rows) {
    if ($r.State -ne 'COMPLETE') { continue }
    $lo5 = Get-ParsedTime ([string]$r.P.LogOldest)
    $span5 = 1.0
    if ($lo5) { $span5 = [math]::Max(0.5, ((Get-Date) - $lo5).TotalDays) }
    $rate5 = [double]$r.Storage / $span5
    $r | Add-Member -NotePropertyName StorageRate -NotePropertyValue $rate5 -Force
    $stRates.Add($rate5)
}
$stMedRate = Get-Median ([double[]]@($stRates))
# v0.5: Windows build line that differs from the rest of the fleet, and CPU speed limited by firmware
$bLines = @($rows | Where-Object { $_.State -eq 'COMPLETE' -and $_.Build } | ForEach-Object { ([string]$_.Build -split '\.')[0] } | Group-Object | Sort-Object Count -Descending)
$mainLine = ''
if ($bLines.Count -gt 0) { $mainLine = [string]$bLines[0].Name }
foreach ($r in $rows) {
    if ($r.State -ne 'COMPLETE') { continue }
    $fl6 = @(([string]$r.Flags) -split ' ' | Where-Object { $_ })
    if ($mainLine -and (([string]$r.Build -split '\.')[0]) -ne $mainLine) { $fl6 += 'build-differs' }
    if ($r.Cpu37 -gt 0) { $fl6 += 'cpu-limited' }
    $r.Flags = ($fl6 -join ' ')
}
foreach ($r in $rows) {
    $hi5 = $false
    if ($r.State -eq 'COMPLETE' -and [double]$r.Storage -ge 50 -and [double]$r.StorageRate -gt (2.0 * $stMedRate)) { $hi5 = $true }
    $r | Add-Member -NotePropertyName StorageHigh -NotePropertyValue $hi5 -Force
    if ($r.State -eq 'COMPLETE') {
        $fl5 = @(([string]$r.Flags) -split ' ' | Where-Object { $_ -and $_ -ne 'storage-err' })
        if ($hi5) { $fl5 += 'storage-high' }
        $r.Flags = ($fl5 -join ' ')
    }
}

Head ('4. One row per computer   (last {0} days; times are each PC''s own clock)' -f $Days)
Say '  Unexp = unexpected restarts (Event 41)   Crash = of those, with a bug check code   NoBC = no bug check (freeze, power loss, forced off)' 'DarkGray'
Say '  WHEAf = FATAL hardware errors   WHEAc = corrected (self-correcting, not a problem on their own)   Dmp-f = dump could not be written (volmgr 161)' 'DarkGray'
Say '  Dumps = dump files kept   EdgeD = Edge crash dump files   AppC = application crashes   Boots = at the scheduled time / other times   Log = days of System log' 'DarkGray'
Say ('  short-log in Flags = less than {0} day(s) of System log, so "no restarts" proves little.  clock-off = the PC clock differs from this computer by more than 5 minutes.' -f $MinCleanLogDays) 'DarkGray'
Say ''
SayRow @(@((Pad 'Computer' 14), 'DarkCyan'), @((Pad 'State' 17), 'DarkCyan'), @((Pad 'Unexp' 6), 'DarkCyan'), @((Pad 'Crash' 6), 'DarkCyan'), @((Pad 'NoBC' 5), 'DarkCyan'), @((Pad 'WHEAf' 6), 'DarkCyan'), @((Pad 'WHEAc' 6), 'DarkCyan'), @((Pad 'Dmp-f' 6), 'DarkCyan'), @((Pad 'Dumps' 6), 'DarkCyan'), @((Pad 'EdgeD' 6), 'DarkCyan'), @((Pad 'AppC' 5), 'DarkCyan'), @((Pad 'Boots' 8), 'DarkCyan'), @((Pad 'Log' 5), 'DarkCyan'), @('Flags / detail', 'DarkCyan'))
$order = @($rows | Sort-Object @{ Expression = { if ($_.State -eq 'COMPLETE') { if ($_.Unexpected -gt 0 -or $_.WheaFatal -gt 0) { 0 } elseif ((($_.Flags -replace 'short-log', '') -match '\S')) { 1 } else { 2 } } else { 3 } } }, @{ Expression = { -1 * $_.Unexpected } }, Computer)
foreach ($r in $order) {
    if ($r.State -ne 'COMPLETE') {
        SayRow @(@((Pad $r.Computer 14), 'DarkGray'), @((Pad $r.State 17), 'DarkGray'), @($r.Detail, 'DarkGray'))
        continue
    }
    $col = 'Green'
    if ($r.Unexpected -gt 0 -or $r.WheaFatal -gt 0) { $col = 'Red' } elseif ((($r.Flags -replace 'short-log', '').Trim()) -ne '') { $col = 'Yellow' }
    SayRow @(@((Pad $r.Computer 14), $col), @((Pad $r.State 17), $col), @((Pad ([string]$r.Unexpected) 6), $col), @((Pad ([string]$r.Crash) 6), $col), @((Pad ([string]$r.NoBugcheck) 5), $col), @((Pad ([string]$r.WheaFatal) 6), $col), @((Pad ([string]$r.WheaCorrected) 6), $col), @((Pad ([string]$r.DumpFailed) 6), $col), @((Pad ([string]$r.Dumps) 6), $col), @((Pad ([string]$r.EdgeDumps) 6), $col), @((Pad ([string]$r.AppCrash) 5), $col), @((Pad ('{0}/{1}' -f $r.BootsSched, $r.BootsOther) 8), $col), @((Pad ([string]$r.LogDays) 5), $col), @($r.Flags, $col))
}

Head '5. Details for every PC with a finding'
$detail = @($rows | Where-Object { $_.State -eq 'COMPLETE' -and ($_.Unexpected -gt 0 -or $_.WheaFatal -gt 0 -or $_.DumpFailed -gt 0 -or $_.StorageHigh -or $_.DiskErr -gt 0 -or $_.NvmeReset -gt 0 -or $_.IoStall -gt 0 -or $_.WakeRestart -gt 0 -or $_.EdgeDumps -gt 0 -or $_.LiveKernel -gt 0 -or $_.WerKernel -gt 0) } | Sort-Object @{ Expression = { -1 * $_.Unexpected } }, Computer)
if ($detail.Count -eq 0) { Good 'No PC had an unexpected restart, fatal WHEA event, dump failure, storage error, Edge crash dump or kernel report in the window.' }
foreach ($r in $detail) {
    Say ''
    Say ('  {0}   {1}   BIOS {2}   {3}   last boot {4}' -f $r.Computer, $r.Model, $r.Bios, $r.Build, $r.LastBoot) 'White'
    $hw = ''
    if ($r.MemModules -gt 0) { $hw = ('RAM {0} GB in {1} module(s): {2}' -f $r.MemTotalGB, $r.MemModules, $r.MemParts) }
    if ($r.NvmeModel) { $hw += ('   NVMe {0} fw {1}' -f $r.NvmeModel, $r.NvmeFw) }
    if ($hw) { Say ('      hardware: ' + $hw) 'DarkGray' }
    Say ('      dump settings: CrashDumpEnabled={0} AutoReboot={1} pagefile={2} MB' -f $r.CrashDumpEnabled, $r.AutoReboot, $r.PagefileMB) 'DarkGray'
    foreach ($u in $r.U) {
        $nearTxt = ''
        if ((Get-SchedDist $u.Eff) -le $ScheduledWindowMinutes) { $nearTxt = '   NEAR THE SCHEDULED REBOOT' }
        $what = 'no bug check (freeze, power loss or forced off)'
        if ($u.Code -ne '0x0') { $what = ('bug check {0}, parameter 1 = {1}' -f (Get-BcLabel $u.Code), $u.P1) }
        $down = ''
        if ($u.Eff -ne $u.Time) { $down = ('   last alive {0}' -f $u.Eff) }
        Say ('      unexpected restart logged {0}{1}: {2}{3}' -f $u.Time, $down, $what, $nearTxt) 'Red'
        if ($u.Detail) { Say ('          event 41 fields: {0}' -f $u.Detail) 'DarkGray' }
        $qq = @(Get-Items $r.Quiet | Where-Object { $_.CrashTime -eq $u.Time } | Select-Object -First 1)
        if ($qq.Count -gt 0 -and [string]$qq[0].LastTime -ne '') {
            Say ('          log silence: last System log entry {0} ({1} {2}), {3} min before the restart; entries per 5 min going back from the restart: {4}' -f ([string]$qq[0].LastTime).Substring(11), $qq[0].LastProvider, $qq[0].LastId, $qq[0].QuietMin, $qq[0].Buckets) 'DarkGray'
        }
        $wn = @(Get-Items $r.Wins | Where-Object { $_.CrashTime -eq $u.Time } | Select-Object -First 1)
        if ($wn.Count -gt 0) {
            $pe = @(Get-Items $r.Pre | Where-Object { $_.CrashTime -eq $u.Time })
            Say ('          Critical/Error/Warning events {0} to {1}: {2}' -f $wn[0].Start.Substring(11), $wn[0].End.Substring(11), $(if ($pe.Count -eq 0) { 'none' } else { '' + $pe.Count })) 'DarkGray'
            if ($pe.Count -gt 0) {
                $grp = @($pe | Group-Object { '{0}|{1}' -f $_.Provider, $_.Id } | Sort-Object @{ Expression = { ($_.Group | Measure-Object -Property Level -Minimum).Minimum } }, @{ Expression = { -1 * $_.Count } } | Select-Object -First 8)
                foreach ($gp in $grp) {
                    $f1 = $gp.Group[0]
                    $tx = [string]$f1.Text
                    if ($tx.Length -gt 90) { $tx = $tx.Substring(0, 90) }
                    Say ('            {0,-5} {1} {2} x{3}  {4}' -f (Get-LevelName (($gp.Group | Measure-Object -Property Level -Minimum).Minimum)), $f1.Provider, $f1.Id, $gp.Count, $tx) 'DarkGray'
                }
            }
        }
    }
    foreach ($b in $r.BC) {
        $dmp = $b.Dump
        if (-not $dmp) { $dmp = '(no dump path recorded)' }
        Say ('      bug check logged {0}: {1}, parameter 1 = {2}, dump: {3}' -f $b.Time, (Get-BcLabel $b.Code), $b.P1, $dmp) 'Yellow'
    }
    foreach ($w in $r.WF) {
        $nearTxt = ''
        if ((Get-SchedDist $w.Time) -le $ScheduledWindowMinutes) { $nearTxt = '   NEAR THE SCHEDULED REBOOT' }
        $dv = $w.Bdf
        if (-not $dv) { $dv = '(no device named in the message)' }
        Say ('      FATAL WHEA event {0} at {1}, device {2}{3}   (raw record saved in the _whearaw.txt file)' -f $w.Id, $w.Time, $dv, $nearTxt) 'Red'
    }
    foreach ($d in ($r.DF | Select-Object -First 6)) { Say ('      crash dump could not be written (volmgr 161) at {0}' -f $d.Time) 'Yellow' }
    if ($r.ED.Count -gt 0) { Say ('      Edge crash dump files: {0}, newest {1}, users: {2}' -f $r.ED.Count, $r.ED[$r.ED.Count - 1].Time, ((@($r.ED | ForEach-Object { $_.User }) | Sort-Object -Unique) -join ', ')) 'Yellow' }
    if ($r.Storage -gt 0) { Say ('      storage problem events (stornvme/storahci/storport/Disk/Ntfs/partmgr, without the hourly Storport 524): {0}' -f $r.Storage) 'Yellow' }
    if ($r.DiskErr -gt 0) {
        $dEv5 = @($allEv | Where-Object { $_.Computer -eq $r.Computer -and $_.Kind -eq 'Storage' -and ([string]$_.Text -match '^(Disk|Ntfs|Microsoft-Windows-Ntfs): ') -and @('7', '11', '50', '51', '55', '57', '153') -contains [string]$_.Id } | Sort-Object Time)
        $dWhen = ''
        if ($dEv5.Count -gt 0) { $dWhen = ('   first {0}  last {1}  distinct moments {2}' -f $dEv5[0].Time, $dEv5[$dEv5.Count - 1].Time, @($dEv5 | ForEach-Object { $_.Time } | Sort-Object -Unique).Count) }
        Say ('      DISK ERRORS: {0} event(s) (Disk 7 bad block, 11 controller error, 51 paging error, 153 retried I/O; Ntfs 50/55/57){1}' -f $r.DiskErr, $dWhen) 'Red'
    }
    if ($r.NvmeReset -gt 0) { Say ('      Windows reset the drive because it stopped answering (stornvme/storahci 129): {0} time(s)' -f $r.NvmeReset) 'Red' }
    if ($r.IoStall -gt 0) { Say ('      a drive I/O took 30 seconds or more (Storport 557): {0} time(s)' -f $r.IoStall) 'Red' }
    if ($r.WakeRestart -gt 0) { Say ('      restarts within 5 minutes after waking from sleep (a sleep/resume failure): {0}' -f $r.WakeRestart) 'Red' }
    if ($r.PowerLoss -gt 0) { Say ('      restarts with no bug check and the last sign of life more than 2 hours earlier (probably off, asleep or power lost, not a crash): {0}' -f $r.PowerLoss) 'DarkGray' }
    foreach ($d in ($r.DM | Select-Object -First 5)) { Say ('      dump file {0}  {1}  {2} MB' -f $d.Path, $d.Time, $d.SizeMB) 'DarkGray' }
}

Head '6. Fleet summary'
$all = @($rows)
$comp = @($rows | Where-Object { $_.State -eq 'COMPLETE' })
$byState = @($all | Group-Object State | Sort-Object Name)
Say ('  Computers matching {0} in AD : {1}' -f $NameFilter, $all.Count) 'White'
foreach ($s in $byState) { Say ('      {0,-18} {1}' -f $s.Name, $s.Count) 'Gray' }
$tcpRows = @($all | Where-Object { $_.State -eq 'TCP_UNAVAILABLE' })
$pingOn = @($tcpRows | Where-Object { $_.Detail -match 'answers ping' })
if ($pingOn.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) answer ping but not WinRM, so they are on and were NOT checked: {1}' -f $pingOn.Count, ((@($pingOn | ForEach-Object { $_.Computer }) | Select-Object -First 25) -join ', ')) }
$sf = @($all | Where-Object { $_.State -eq 'SESSION_FAILED' -or $_.State -eq 'COLLECTION_FAILED' })
if ($sf.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) are on but could not be read ({1}). First message: {2}' -f $sf.Count, ((@($sf | ForEach-Object { $_.Computer }) | Select-Object -First 25) -join ', '), $sf[0].Detail) }
if ($tcpRows.Count -gt 0) { Note ('Not checked because they are off or unreachable: {0}' -f (($tcpRows | ForEach-Object { $_.Computer } | Select-Object -First 40) -join ', ')) }
Say ''
Say '  Models read:' 'White'
foreach ($m in @($comp | Group-Object Model | Sort-Object Count -Descending)) { Say ('      {0,-28} {1}' -f $m.Name, $m.Count) 'Gray' }
Say '  BIOS versions read:' 'White'
foreach ($b in @($comp | Group-Object Bios | Sort-Object Count -Descending)) { Say ('      {0,-28} {1}' -f $b.Name, $b.Count) 'Gray' }
Say '  Windows builds read:' 'White'
foreach ($b in @($comp | Group-Object Build | Sort-Object Count -Descending)) { Say ('      {0,-28} {1}' -f $b.Name, $b.Count) 'Gray' }
if ($comp.Count -gt 0) {
    $spans = @($comp | ForEach-Object { [double]$_.LogDays })
    $mn = ($spans | Measure-Object -Minimum).Minimum
    $mx = ($spans | Measure-Object -Maximum).Maximum
    Add-Finding 'INFO' ('The System log covers {0} to {1} day(s) per PC (median {2}), so the counts cover different amounts of time and a PC with a short log has had little chance to show a restart.' -f $mn, $mx, (Get-Median $spans))
}
$sacOn = @($comp | Where-Object { $null -ne $_.Cfg -and ([string]$_.Cfg.SmartAppControl -in @('1', '2')) })
$sacOff = @($comp | Where-Object { $null -ne $_.Cfg -and [string]$_.Cfg.SmartAppControl -eq '0' }).Count
$sacNone = $comp.Count - $sacOn.Count - $sacOff
Say ('  Smart App Control: off on {0} PC(s), on or in evaluation on {1}, no value on {2}.' -f $sacOff, $sacOn.Count, $sacNone) 'Gray'
if ($sacOn.Count -gt 0) { Add-Finding 'WARN' ('Smart App Control is on or in evaluation (registry value 1 or 2) on {0} PC(s): {1}. When it is on it blocks programs that are not signed by a trusted publisher or known to Microsoft (KiXtart, Liberty and the BlackBox recorder were or would be blocked). In evaluation it blocks nothing yet but can switch itself on. Values: 0 = off, 1 = on, 2 = evaluation.' -f $sacOn.Count, ((@($sacOn | ForEach-Object { $_.Computer }) | Select-Object -First 25) -join ', ')) }
$bbRun = @($comp | Where-Object { $null -ne $_.Cfg -and [string]$_.Cfg.BlackBox -eq 'Running' })
if ($bbRun.Count -gt 0) { Add-Finding 'INFO' ('The BlackBox recorder service is running on {0} of {1} PC(s) read: {2}' -f $bbRun.Count, $comp.Count, ((@($bbRun | ForEach-Object { $_.Computer }) | Select-Object -First 25) -join ', ')) }
$clockOff = @($comp | Where-Object { [math]::Abs($_.ClockSkewMin) -gt 5 })
if ($clockOff.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) have a clock more than 5 minutes different from this computer, so their event times and log length are not reliable: {1}' -f $clockOff.Count, ((@($clockOff | ForEach-Object { '{0} ({1:N0} min)' -f $_.Computer, $_.ClockSkewMin }) | Select-Object -First 10) -join ', ')) }

Say ''
$withU = @($comp | Where-Object { $_.Unexpected -gt 0 })
$withF = @($comp | Where-Object { $_.WheaFatal -gt 0 })
Say ('  Of {0} PC(s) read: {1} had at least one unexpected restart, {2} had a fatal WHEA event.' -f $comp.Count, $withU.Count, $withF.Count) 'White'
$totalU = ($comp | Measure-Object -Property Unexpected -Sum).Sum
if (-not $totalU) { $totalU = 0 }
$totalBootsS = ($comp | Measure-Object -Property BootsSched -Sum).Sum
$totalBootsO = ($comp | Measure-Object -Property BootsOther -Sum).Sum
if (-not $totalBootsS) { $totalBootsS = 0 }
if (-not $totalBootsO) { $totalBootsO = 0 }
Say ('  Unexpected restarts in total: {0}.  Boots at the scheduled time: {1}.  Boots at other times: {2} (crash recoveries, manual restarts, update restarts, setup).' -f $totalU, $totalBootsS, $totalBootsO) 'Gray'
$codes = @{}
foreach ($r in $comp) { foreach ($u in $r.U) { if ($u.Code -ne '0x0') { $c = ([string]$u.Code).ToLowerInvariant(); if (-not $codes.ContainsKey($c)) { $codes[$c] = [System.Collections.Generic.List[string]]::new() }; $codes[$c].Add($r.Computer) } } }
if ($codes.Count -gt 0) {
    Say '  Bug check codes seen (count, and which PCs):' 'White'
    foreach ($c in @($codes.Keys | Sort-Object { -1 * $codes[$_].Count })) {
        $pcs = @($codes[$c] | Group-Object | Sort-Object Count -Descending | ForEach-Object { if ($_.Count -gt 1) { '{0} x{1}' -f $_.Name, $_.Count } else { $_.Name } })
        $tag = ''
        if ($memClass -contains $c) { $tag = '   [memory-corruption class]' }
        Say ('      {0,-40} {1,3}   {2}{3}' -f (Get-BcLabel $c), $codes[$c].Count, (($pcs | Select-Object -First 8) -join ', '), $tag) 'Gray'
    }
}
if ($withU.Count -gt 0) { Add-Finding 'FAIL' ('{0} of {1} PC(s) read had unexpected restarts in the last {2} days: {3}' -f $withU.Count, $comp.Count, $Days, ((@($withU | Sort-Object Unexpected -Descending | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.Unexpected }) | Select-Object -First 30) -join ', ')) }
if ($withF.Count -gt 0) { Add-Finding 'FAIL' ('{0} PC(s) logged a FATAL WHEA hardware error: {1}. The raw records are in the _whearaw.txt file.' -f $withF.Count, ((@($withF | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.WheaFatal }) | Select-Object -First 15) -join ', ')) }
$memPcs = @()
foreach ($c in $codes.Keys) { if ($memClass -contains $c) { $memPcs += @($codes[$c]) } }
$memPcs = @($memPcs | Sort-Object -Unique)
if ($memPcs.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) had a memory-corruption-class bug check (0x1A, 0x4E, 0x50, 0x19, 0xC2, 0x124, 0x9C or 0x13A): {1}. Bad RAM or a failing component is the first thing to rule out; a driver writing to freed memory can also cause it.' -f $memPcs.Count, ($memPcs -join ', ')) }
$near = @($comp | Where-Object { $_.NearSched -gt 0 })
if ($near.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) had an unexpected restart or a fatal WHEA event within {1} minute(s) of the {2} scheduled reboot: {3}. The scheduled reboot may be involved on those PCs.' -f $near.Count, $ScheduledWindowMinutes, $schedTs.ToString('hh\:mm'), ((@($near | ForEach-Object { $_.Computer }) | Select-Object -First 15) -join ', ')) }
elseif ($comp.Count -gt 0) { Good ('No unexpected restart and no fatal WHEA event fell within {0} minute(s) of the {1} scheduled reboot on any PC read.' -f $ScheduledWindowMinutes, $schedTs.ToString('hh\:mm')) }
$dfPcs = @($comp | Where-Object { $_.DumpFailed -gt 0 })
if ($dfPcs.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) logged volmgr 161 (a crash dump could not be written): {1}. The cause of those crashes cannot be identified without a dump.' -f $dfPcs.Count, ((@($dfPcs | ForEach-Object { $_.Computer }) | Select-Object -First 40) -join ', ')) }
$noDump = @($comp | Where-Object { $_.Crash -gt 0 -and $_.Dumps -eq 0 })
if ($noDump.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) had a crash with a bug check code but kept no dump file: {1}.' -f $noDump.Count, ((@($noDump | ForEach-Object { $_.Computer }) | Select-Object -First 40) -join ', ')) }
$edgeP = @($comp | Where-Object { $_.EdgeDumps -gt 0 })
if ($edgeP.Count -gt 0) { Add-Finding 'INFO' ('{0} PC(s) have Edge crash dump files in the window: {1}.' -f $edgeP.Count, ((@($edgeP | Sort-Object EdgeDumps -Descending | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.EdgeDumps }) | Select-Object -First 12) -join ', ')) }
$dErrPcs = @($comp | Where-Object { $_.DiskErr -gt 0 })
if ($dErrPcs.Count -gt 0) { Add-Finding 'FAIL' ('{0} PC(s) logged DISK ERRORS (Disk 7 bad block, 11 controller error, 51 paging error, 153 retried I/O; Ntfs 50/55/57): {1}. Read the drive SMART data before anything else.' -f $dErrPcs.Count, ((@($dErrPcs | Sort-Object DiskErr -Descending | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.DiskErr }) | Select-Object -First 15) -join ', ')) }
$nvrPcs = @($comp | Where-Object { $_.NvmeReset -gt 0 })
if ($nvrPcs.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s): Windows reset the drive because it stopped answering (stornvme/storahci Event 129): {1}' -f $nvrPcs.Count, ((@($nvrPcs | Sort-Object NvmeReset -Descending | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.NvmeReset }) | Select-Object -First 15) -join ', ')) }
$ioPcs = @($comp | Where-Object { $_.IoStall -gt 0 })
if ($ioPcs.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s): a drive I/O took 30 seconds or more (Storport 557): {1}. A stalled drive can freeze a PC and stop a crash dump from being written.' -f $ioPcs.Count, ((@($ioPcs | Sort-Object IoStall -Descending | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.IoStall }) | Select-Object -First 15) -join ', ')) }
$wkPcs = @($comp | Where-Object { $_.WakeRestart -gt 0 })
if ($wkPcs.Count -gt 0) { Add-Finding 'WARN' ('{0} PC(s) restarted within 5 minutes after waking from sleep: {1}. That points at a sleep/resume failure (drive power state, firmware or driver), not a crash while working.' -f $wkPcs.Count, ((@($wkPcs | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.WakeRestart }) | Select-Object -First 15) -join ', ')) }
$plPcs = @($comp | Where-Object { $_.PowerLoss -gt 0 })
if ($plPcs.Count -gt 0) { Add-Finding 'INFO' ('{0} PC(s) have unexpected restarts with no bug check and the last sign of life more than 2 hours earlier ({1} restart(s) in total): probably the PC was off, asleep or lost power. Do not count these as crashes: {2}' -f $plPcs.Count, (($plPcs | Measure-Object -Property PowerLoss -Sum).Sum), ((@($plPcs | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.PowerLoss }) | Select-Object -First 15) -join ', ')) }
$bdPcs = @($comp | Where-Object { ([string]$_.Flags) -match 'build-differs' })
if ($bdPcs.Count -gt 0) { Add-Finding 'INFO' ('{0} PC(s) run a different Windows build line from most of the fleet ({1}): {2}' -f $bdPcs.Count, $mainLine, ((@($bdPcs | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.Build }) | Select-Object -First 15) -join ', ')) }
$wcT = ($comp | Measure-Object -Property WheaCorrected -Sum).Sum
if ($wcT -gt 0) { Add-Finding 'INFO' ('{0} corrected WHEA event(s) across {1} PC(s). Corrected events are self-correcting and are not counted as a problem.' -f $wcT, @($comp | Where-Object { $_.WheaCorrected -gt 0 }).Count) }

Head '7. What happened in the minutes before the crashes (events that show up before the crashes more often than chance)'
if ($NoPreCrash) { Note 'Skipped (-NoPreCrash).' }
else {
    $obs = @{}
    $exp = @{}
    $pcsBy = @{}
    $meta = @{}
    $nWin = 0
    $nPc = 0
    foreach ($r in $comp) {
        $wins = @(Get-Items $r.Wins | Where-Object { $_.Code -ne '0x0' })
        if ($wins.Count -eq 0) { continue }
        $nPc++
        $baseT = @{}
        foreach ($b in $r.Base) { $baseT[[string]$b.Key] = [int]$b.Count }
        $spanMin = 60.0
        $lo2 = Get-ParsedTime ([string]$r.P.LogOldest)
        if ($lo2) { $spanMin = [math]::Max(60.0, [math]::Min($Days * 1440.0, ((Get-Date) - $lo2).TotalMinutes)) }
        foreach ($w in $wins) {
            $nWin++
            $ws2 = Get-ParsedTime ([string]$w.Start)
            $we2 = Get-ParsedTime ([string]$w.End)
            $wmin = 1.0
            if ($ws2 -and $we2) { $wmin = [math]::Max(1.0, ($we2 - $ws2).TotalMinutes) }
            $pe = @(Get-Items $r.Pre | Where-Object { $_.CrashTime -eq $w.CrashTime })
            $keysIn = @($pe | ForEach-Object { '{0}|{1}' -f $_.Provider, $_.Id } | Sort-Object -Unique)
            foreach ($kk in $keysIn) {
                if ($obs.ContainsKey($kk)) { $obs[$kk] = $obs[$kk] + 1 } else { $obs[$kk] = 1 }
                if (-not $pcsBy.ContainsKey($kk)) { $pcsBy[$kk] = @{} }
                $pcsBy[$kk][$r.Computer] = $true
                if (-not $meta.ContainsKey($kk)) { $f1 = $pe | Where-Object { ('{0}|{1}' -f $_.Provider, $_.Id) -eq $kk } | Select-Object -First 1; $meta[$kk] = $f1 }
            }
            foreach ($kk in $baseT.Keys) {
                $lam = ([double]$baseT[$kk] / $spanMin) * $wmin
                $pr = 1.0 - [math]::Exp(-$lam)
                if ($exp.ContainsKey($kk)) { $exp[$kk] = $exp[$kk] + $pr } else { $exp[$kk] = $pr }
            }
        }
    }
    if ($nWin -eq 0) { Note 'No crash with a bug check code and a collected before-crash window (nothing to compare).' }
    else {
        Say ('  {0} crash(es) with a bug check on {1} PC(s). "before" = in how many of those crashes the event appeared in the window; "chance" = how many would be expected if the event' -f $nWin, $nPc) 'DarkGray'
        Say '  were spread at random through that PC''s log (so events that are always in the log, like DCOM 10016, do not stand out).' 'DarkGray'
        Say ''
        SayRow @(@((Pad 'Event (provider and ID)' 62), 'DarkCyan'), @((Pad 'before' 8), 'DarkCyan'), @((Pad 'chance' 8), 'DarkCyan'), @((Pad 'PCs' 5), 'DarkCyan'), @('verdict', 'DarkCyan'))
        $cand = @($obs.Keys | Where-Object { $obs[$_] -ge 2 } | Sort-Object { -1 * ($obs[$_] - $(if ($exp.ContainsKey($_)) { $exp[$_] } else { 0 })) } | Select-Object -First 15)
        $stand = [System.Collections.Generic.List[string]]::new()
        foreach ($kk in $cand) {
            $e1 = 0.0
            if ($exp.ContainsKey($kk)) { $e1 = [double]$exp[$kk] }
            $sy = ''
            $col = 'Gray'
            if ($obs[$kk] -ge 3 -and $obs[$kk] -ge (2 * [math]::Max($e1, 0.5))) { $sy = 'STANDS OUT'; $col = 'Yellow'; $stand.Add($kk) }
            $lab = ($kk -replace '\|', ' ')
            SayRow @(@((Pad $lab 62), $col), @((Pad ('{0}/{1}' -f $obs[$kk], $nWin) 8), $col), @((Pad ('{0:N1}' -f $e1) 8), $col), @((Pad ([string]$pcsBy[$kk].Count) 5), $col), @($sy, $col))
        }
        if ($cand.Count -eq 0) { Note 'No event type appeared before two or more crashes.' }
        foreach ($kk in ($stand | Select-Object -First 5)) {
            $m = $meta[$kk]
            $tx = ''
            if ($m) { $tx = [string]$m.Text; if ($tx.Length -gt 140) { $tx = $tx.Substring(0, 140) } }
            Add-Finding 'INFO' ('Before {0} of {1} crashes on {2} PC(s): {3} ({4}) - {5}. This is a correlation; it may be a symptom of the crash, not its cause.' -f $obs[$kk], $nWin, $pcsBy[$kk].Count, ($kk -replace '\|', ' ID '), $(if ($m) { Get-LevelName $m.Level } else { '' }), $tx)
        }
        if ($stand.Count -eq 0 -and $cand.Count -gt 0) { Note 'None of these is clearly more common before the crashes than chance would give.' }
        if ($nWin -lt 8) { Note ('Only {0} crash window(s): too few to separate a real pattern from coincidence.' -f $nWin) }
        Note 'Event details for each crash are in section 5 and in the _precrash CSV.'
    }
}

Head '8. Drivers and software: PCs with restarts compared with PCs without'
function Show-SetDiff {
    param($CrashSet, $CleanSet, [string]$Title, [int]$Top = 15)
    $nA = @($CrashSet).Count
    $nB = @($CleanSet).Count
    $cA = @{}
    $cB = @{}
    foreach ($x in $CrashSet) { foreach ($kk in @($x.Keys | Sort-Object -Unique)) { if ($cA.ContainsKey($kk)) { $cA[$kk] = $cA[$kk] + 1 } else { $cA[$kk] = 1 } } }
    foreach ($x in $CleanSet) { foreach ($kk in @($x.Keys | Sort-Object -Unique)) { if ($cB.ContainsKey($kk)) { $cB[$kk] = $cB[$kk] + 1 } else { $cB[$kk] = 1 } } }
    $res = [System.Collections.Generic.List[object]]::new()
    foreach ($kk in $cA.Keys) {
        $a = [int]$cA[$kk]
        $b = 0
        if ($cB.ContainsKey($kk)) { $b = [int]$cB[$kk] }
        $fa = $a / [double]$nA
        $fb = 0.0
        if ($nB -gt 0) { $fb = $b / [double]$nB }
        if ($a -ge 2 -and ($fa - $fb) -ge 0.3) { $res.Add([pscustomobject]@{ Key = $kk; A = $a; B = $b; Diff = ($fa - $fb) }) }
    }
    Say ''
    Say ('  {0}: {1} on {2} PC(s) with restarts, compared with {3} PC(s) without' -f $Title, $(if ($nA -gt 0) { 'checked' } else { 'not checked' }), $nA, $nB) 'White'
    if ($nB -eq 0) { Note ('No PC without restarts has {0} or more days of System log, so there is nothing to compare against.' -f $MinCleanLogDays); return }
    if ($res.Count -eq 0) { Note 'Nothing is clearly more common on the PCs with restarts.'; return }
    SayRow @(@((Pad 'Item (name | provider | version)' 92), 'DarkCyan'), @((Pad 'with restarts' 14), 'DarkCyan'), @('without', 'DarkCyan'))
    foreach ($x in ($res | Sort-Object Diff -Descending | Select-Object -First $Top)) {
        $lab = ($x.Key -replace '\|', ' | ')
        SayRow @(@((Pad $lab 92), 'Yellow'), @((Pad ('{0}/{1}' -f $x.A, $nA) 14), 'Yellow'), @(('{0}/{1}' -f $x.B, $nB), 'Yellow'))
    }
}
if ($NoDrivers) { Note 'Skipped (-NoDrivers).' }
else {
    $withDrv = @($comp | Where-Object { $_.DriverCount -gt 0 })
    if ($withDrv.Count -eq 0) { Note 'No driver list could be read from any PC.' }
    else {
        $crashSet = @($withDrv | Where-Object { $_.Unexpected -gt 0 } | ForEach-Object { [pscustomobject]@{ Computer = $_.Computer; Keys = @($_.DrvKeys) } })
        $cleanSet = @($withDrv | Where-Object { $_.Unexpected -eq 0 -and $_.LogDays -ge $MinCleanLogDays } | ForEach-Object { [pscustomobject]@{ Computer = $_.Computer; Keys = @($_.DrvKeys) } })
        $unproven = @($withDrv | Where-Object { $_.Unexpected -eq 0 -and $_.LogDays -lt $MinCleanLogDays })
        Say ('  Driver lists read from {0} PC(s): {1} with restarts, {2} without restarts and at least {3} day(s) of log, {4} without restarts but too little log to count as stable.' -f $withDrv.Count, $crashSet.Count, $cleanSet.Count, $MinCleanLogDays, $unproven.Count) 'White'
        Say '  Only non-Microsoft drivers are compared. This is a correlation on small groups, not proof of a cause.' 'DarkGray'
        Show-SetDiff -CrashSet $crashSet -CleanSet $cleanSet -Title 'Drivers (name | provider | version)'
        $crashSw = @($withDrv | Where-Object { $_.Unexpected -gt 0 } | ForEach-Object { [pscustomobject]@{ Computer = $_.Computer; Keys = @($_.SwKeys) } })
        $cleanSw = @($withDrv | Where-Object { $_.Unexpected -eq 0 -and $_.LogDays -ge $MinCleanLogDays } | ForEach-Object { [pscustomobject]@{ Computer = $_.Computer; Keys = @($_.SwKeys) } })
        Show-SetDiff -CrashSet $crashSw -CleanSet $cleanSw -Title 'Driver/vendor software (name | version)'
        Say ''
        Say '  Do the PCs share one driver set? (core hardware classes only: display, network, Bluetooth, audio, system, storage, firmware, processor, sensor, camera)' 'White'
        $sigGroups = @{}
        foreach ($r in $withDrv) {
            $sig = Get-ShortHash ((@($r.DrvCoreKeys | Sort-Object -Unique)) -join "`n")
            if (-not $sigGroups.ContainsKey($sig)) { $sigGroups[$sig] = [System.Collections.Generic.List[object]]::new() }
            $sigGroups[$sig].Add($r)
        }
        $sigOrder = @($sigGroups.Keys | Sort-Object { -1 * $sigGroups[$_].Count })
        $letter = 65
        $bigKeys = $null
        foreach ($sg in ($sigOrder | Select-Object -First 8)) {
            $mem = @($sigGroups[$sg])
            $withR = @($mem | Where-Object { $_.Unexpected -gt 0 }).Count
            $nm2 = (@($mem | Select-Object -First 6 | ForEach-Object { $_.Computer }) -join ', ')
            if ($mem.Count -gt 6) { $nm2 += ', ...' }
            Say ('      Set {0}: {1} PC(s), {2} with restarts   ({3})' -f [char]$letter, $mem.Count, $withR, $nm2) 'Gray'
            if ($null -eq $bigKeys) { $bigKeys = @($mem[0].DrvCoreKeys) }
            else {
                $mine = @($mem[0].DrvCoreKeys)
                $onlyBig = @($bigKeys | Where-Object { $mine -notcontains $_ } | Select-Object -First 4)
                $onlyMine = @($mine | Where-Object { $bigKeys -notcontains $_ } | Select-Object -First 4)
                foreach ($x in $onlyBig) { Say ('          only in Set A : {0}' -f ($x -replace '\|', ' | ')) 'DarkGray' }
                foreach ($x in $onlyMine) { Say ('          only in Set {0} : {1}' -f [char]$letter, ($x -replace '\|', ' | ')) 'DarkGray' }
            }
            $letter++
        }
        if ($sigOrder.Count -gt 8) { Note ('{0} more driver set(s) not shown; the full list is in the _drivers CSV.' -f ($sigOrder.Count - 8)) }
        if ($sigOrder.Count -eq 1) { Good 'All PCs read have the same core driver set, so a driver difference does not separate crashing from non-crashing PCs.' }
    }
}

Head '9. Hardware and settings: what do the PCs with restarts have in common?'
$inv = @($comp | Where-Object { $null -ne $_.Cfg })
if ($inv.Count -eq 0) { Note 'No hardware or configuration data could be read from any PC.' }
else {
    if (-not $NoHardware) {
        Say '  Memory modules per PC (slot: capacity, configured/rated MHz, maker, part number). Yellow = the PC had unexpected restarts.' 'DarkGray'
        foreach ($r in @($inv | Sort-Object @{ Expression = { $_.MemSig } }, @{ Expression = { -1 * $_.Unexpected } }, Computer)) {
            $col = 'Gray'
            if ($r.Unexpected -gt 0) { $col = 'Yellow' }
            $mt = (@(Get-Items $r.Mem | ForEach-Object { '{0}: {1}GB {2}/{3}MHz {4} {5}' -f $_.Slot, $_.CapGB, $_.Config, $_.Rated, $_.Mfr, $_.Part }) -join '  |  ')
            if (-not $mt) { $mt = '(not read)' }
            SayRow @(@((Pad $r.Computer 12), $col), @((Pad ('{0} restart(s)' -f $r.Unexpected) 14), $col), @($mt, $col))
        }
        Say ''
        Say '  Memory sets (same modules in the same slots): PCs, and how many of them had restarts' 'White'
        foreach ($g2 in @($inv | Group-Object MemSig | Sort-Object Count -Descending)) {
            $k2 = @($g2.Group | Where-Object { $_.Unexpected -gt 0 }).Count
            $nmx = $g2.Name
            if (-not $nmx) { $nmx = '(no memory data)' }
            Say ('      {0,2} PC(s), {1,2} with restarts   {2}' -f $g2.Count, $k2, $nmx) 'Gray'
        }
        $noMemRead = @($inv | Where-Object { $_.MemModules -eq 0 })
        if ($noMemRead.Count -gt 0) { Add-Finding 'INFO' ('Memory modules could not be read on {0} PC(s): {1}.' -f $noMemRead.Count, ((@($noMemRead | ForEach-Object { $_.Computer }) | Select-Object -First 12) -join ', ')) }
    }
    $pop = @($inv | Where-Object { $_.Unexpected -gt 0 -or $_.LogDays -ge $MinCleanLogDays })
    $nAll = $pop.Count
    $kAll = @($pop | Where-Object { $_.Unexpected -gt 0 }).Count
    Say ''
    Say ('  Settings compared across {0} PC(s): {1} with restarts, {2} without restarts and at least {3} day(s) of log.' -f $nAll, $kAll, ($nAll - $kAll), $MinCleanLogDays) 'White'
    Say '  A value "separates" when at least 3 PCs have it, at least 3 do not, and the share with restarts differs by 40 points or more.' 'DarkGray'
    Say '  This is a correlation on small groups. A value that separates may only mark a group of PCs that were set up together.' 'DarkGray'
    $noSep = [System.Collections.Generic.List[string]]::new()
    $sepNames = [System.Collections.Generic.List[string]]::new()
    foreach ($an in $script:AttrOrder) {
        $vals = @{}
        foreach ($r in $pop) {
            $v = [string]$r.Attr[$an]
            if ([string]::IsNullOrWhiteSpace($v)) { $v = '(not read)' }
            if (-not $vals.ContainsKey($v)) { $vals[$v] = @(0, 0) }
            $vals[$v][0] = $vals[$v][0] + 1
            if ($r.Unexpected -gt 0) { $vals[$v][1] = $vals[$v][1] + 1 }
        }
        if ($vals.Count -lt 2) { continue }
        $sep = $false
        $lines = [System.Collections.Generic.List[object]]::new()
        foreach ($v in @($vals.Keys | Sort-Object { -1 * $vals[$_][0] })) {
            $n = [int]$vals[$v][0]
            $k3 = [int]$vals[$v][1]
            $nO = $nAll - $n
            $kO = $kAll - $k3
            $flag = ''
            if ($n -ge 3 -and $nO -ge 3) {
                $d = ([double]$k3 / $n) - ([double]$kO / $nO)
                if ([math]::Abs($d) -ge 0.4) { $flag = 'SEPARATES'; $sep = $true }
            }
            $lines.Add([pscustomobject]@{ V = $v; N = $n; K = $k3; Flag = $flag })
        }
        if ($sep) {
            $sepNames.Add($an)
            Say ('  {0}' -f $an) 'White'
            foreach ($l in ($lines | Select-Object -First 8)) {
                $col = 'Gray'
                if ($l.Flag) { $col = 'Yellow' }
                Say ('      {0} {1,3} PC(s), {2,3} with restarts  {3}' -f (Pad $l.V 66), $l.N, $l.K, $l.Flag) $col
            }
        }
        else {
            $noSep.Add(('{0}: {1}' -f $an, (($lines | Select-Object -First 4 | ForEach-Object { '{0} ({1}/{2})' -f $_.V, $_.K, $_.N }) -join '; ')))
        }
    }
    if ($sepNames.Count -eq 0) { Say '  No single setting separates the PCs with restarts from the PCs without.' 'Gray' }
    else { Add-Finding 'INFO' ('{0} setting(s) separate the PCs with restarts from the PCs without: {1}. A correlation on small groups, not proof of a cause.' -f $sepNames.Count, ($sepNames -join '; ')) }
    if ($noSep.Count -gt 0) {
        Say ''
        Say '  Settings that do NOT separate, value (with restarts/PCs):' 'DarkGray'
        foreach ($q in $noSep) { Note $q }
    }
}

Head '10. Timing: silence before each restart, uptime at the crash, time of day, resume from sleep'
function Show-Buckets {
    param($Values, [double[]]$Edges, [string[]]$Labels)
    $cnt = New-Object 'int[]' ($Labels.Count)
    foreach ($v in @($Values)) {
        $ix = $Edges.Count
        for ($i = 0; $i -lt $Edges.Count; $i++) { if ([double]$v -le $Edges[$i]) { $ix = $i; break } }
        $cnt[$ix] = $cnt[$ix] + 1
    }
    for ($i = 0; $i -lt $Labels.Count; $i++) { Say ('      {0,-16} {1,3}  {2}' -f $Labels[$i], $cnt[$i], ('#' * [int]$cnt[$i])) 'Gray' }
}
$cr = [System.Collections.Generic.List[object]]::new()
foreach ($r in $comp) {
    foreach ($u in $r.U) {
        $wn = @(Get-Items $r.Wins | Where-Object { $_.CrashTime -eq $u.Time } | Select-Object -First 1)
        $qn = @(Get-Items $r.Quiet | Where-Object { $_.CrashTime -eq $u.Time } | Select-Object -First 1)
        $bs = Get-ParsedTime ([string]$u.Time)
        $eff = Get-ParsedTime ([string]$u.Eff)
        if ($wn.Count -gt 0) { $t1 = Get-ParsedTime ([string]$wn[0].BootStart); if ($t1) { $bs = $t1 } }
        if ($null -eq $bs -or $null -eq $eff) { continue }
        $gap = [math]::Round(($bs - $eff).TotalMinutes, 1)
        if ($gap -lt 0) { $gap = 0 }
        $prev = $null
        foreach ($bt in @(Get-Items $r.Boots)) { if ($bt -lt $bs.AddSeconds(-10)) { $prev = $bt } }
        $upH = $null
        if ($prev) { $upH = [math]::Round(($bs - $prev).TotalHours, 2) }
        $qm = $null
        $qp = ''
        if ($qn.Count -gt 0 -and [string]$qn[0].QuietMin -ne '') { $qm = [double]$qn[0].QuietMin; $qp = ('{0} {1}' -f $qn[0].LastProvider, $qn[0].LastId) }
        $rs = 0
        foreach ($pw in @(Get-Items $r.Power)) {
            if ([string]$pw.Id -in '107', '507', '1') {
                $pt = Get-ParsedTime ([string]$pw.Time)
                if ($pt -and $pt -ge $eff.AddMinutes(-30) -and $pt -le $bs) { $rs++ }
            }
        }
        $la = $null
        if ($null -ne $qm) { $la = [math]::Round((($bs.AddMinutes(-1 * [double]$qm)) - $eff).TotalMinutes, 1) }
        $cr.Add([pscustomobject]@{ LogAfter = $la; Computer = $r.Computer; Code = [string]$u.Code; BootStart = $bs; Gap = $gap; UptimeH = $upH; Hour = $bs.Hour; QuietMin = $qm; QuietProv = $qp; Resume = $rs; Ext = [string]$u.Detail })
    }
}
$bcr = @($cr | Where-Object { $_.Code -ne '0x0' })
$nbr = @($cr | Where-Object { $_.Code -eq '0x0' })
if ($cr.Count -eq 0) { Note 'No unexpected restart to analyze.' }
else {
    $ivs = @($comp | ForEach-Object { [string]$_.Attr['Reliability TimeStampInterval'] } | Sort-Object -Unique)
    $ivTxt = ($ivs | ForEach-Object { if ($_) { $_ } else { '(not set)' } }) -join ', '
    Say ('  Windows refreshes an "alive" time stamp on a fixed schedule and reports it in Event 6008 as the time of the shutdown. Reliability TimeStampInterval seen on the PCs: {0}.' -f $ivTxt) 'DarkGray'
    Say '  The gap below is the time between that last stamp and the start of the next boot. The gap is not a measure of how long the PC was in trouble: line G compares it with what the System log recorded.' 'DarkGray'
    Say ''
    Say ('  A. Gap between the last alive stamp and the restart, {0} crash(es) with a bug check code (median {1} min, longest {2} min):' -f $bcr.Count, (Get-Median @($bcr | ForEach-Object { [double]$_.Gap })), $(if ($bcr.Count -gt 0) { ($bcr | Measure-Object -Property Gap -Maximum).Maximum } else { 0 })) 'White'
    Show-Buckets @($bcr | ForEach-Object { $_.Gap }) @(2, 5, 10, 20) @('up to 2 min', '2-5 min', '5-10 min', '10-20 min', 'over 20 min')
    if ($nbr.Count -gt 0) { Say ('      restarts with no bug check ({0}): gaps in minutes {1}' -f $nbr.Count, ((@($nbr | ForEach-Object { [math]::Round($_.Gap, 0) }) | Sort-Object) -join ', ')) 'Gray' }
    Say ''
    $qv = @($bcr | Where-Object { $null -ne $_.QuietMin })
    if ($qv.Count -gt 0) {
        $q2 = @($qv | Where-Object { $_.QuietMin -ge 2 }).Count
        $q10 = @($qv | Where-Object { $_.QuietMin -ge 10 }).Count
        Say ('  B. Silence in the System log just before the restart: median {0} min between the last log entry and the start of the next boot; {1} of {2} crashes were silent for 2 minutes or more, {3} for 10 minutes or more.' -f (Get-Median @($qv | ForEach-Object { [double]$_.QuietMin })), $q2, $qv.Count, $q10) 'White'
        $lp = @($qv | Where-Object { $_.QuietProv } | Group-Object QuietProv | Sort-Object Count -Descending | Select-Object -First 5)
        if ($lp.Count -gt 0) { Say ('      last log entry before the restart, most common: {0}' -f ((@($lp | ForEach-Object { '{0} x{1}' -f $_.Name, $_.Count })) -join '; ')) 'Gray' }
        Say '      A PC that is hung does not log; a PC that logs until the end and then restarts failed suddenly. Per-crash detail is in section 5.' 'DarkGray'
    }
    Say ''
    $uv = @($bcr | Where-Object { $null -ne $_.UptimeH })
    Say ('  C. Uptime when the crash happened (time since the previous boot in the log), {0} crash(es) (median {1} h):' -f $uv.Count, (Get-Median @($uv | ForEach-Object { [double]$_.UptimeH }))) 'White'
    if ($uv.Count -gt 0) { Show-Buckets @($uv | ForEach-Object { $_.UptimeH }) @(0.5, 2, 6, 12, 24) @('up to 30 min', '0.5-2 h', '2-6 h', '6-12 h', '12-24 h', 'over 24 h') }
    Say ''
    $hh = @{}
    foreach ($c in $cr) { $hh[[int]$c.Hour] = 1 + [int]$hh[[int]$c.Hour] }
    Say ('  D. Hour of day when the PC restarted (local time of that PC): {0}' -f ((@($hh.Keys | Sort-Object | ForEach-Object { '{0:00}h={1}' -f $_, $hh[$_] })) -join '  ')) 'White'
    Say ''
    $rsn = @($bcr | Where-Object { $_.Resume -gt 0 }).Count
    Say ('  E. Crashes with a resume from sleep or standby in the 30 minutes before the alive stamp stopped or until the restart: {0} of {1}.' -f $rsn, $bcr.Count) 'White'
    $pbn = @($cr | Where-Object { $_.Ext -match 'PwrBtn=(?!0;)[^;]+;' }).Count
    $wbn = @($cr | Where-Object { $_.Ext -match 'WheaBoot=(?!0;)[^;]+;' }).Count
    $efn = @($cr | Where-Object { $_.Ext -match 'EFI=true' }).Count
    $slp = @($cr | Where-Object { $_.Ext -match 'Sleep=(?!0;)[^;]+;' }).Count
    Say ('  F. Event 41 fields over {0} restart(s): power button held {1}, firmware-supplied bug check {2}, WHEA boot errors reported {3}, sleep in progress {4}.' -f $cr.Count, $pbn, $efn, $wbn, $slp) 'White'
    $lav = @($bcr | Where-Object { $null -ne $_.LogAfter })
    if ($lav.Count -gt 0) {
        $cont = @($lav | Where-Object { $_.LogAfter -ge 2 })
        Say ('  G. The System log kept recording AFTER the last alive stamp (by 2 minutes or more) in {0} of {1} crashes (median {2} min later, longest {3} min). So the PC was still running in that time: the alive stamp is not the crash time, and a long gap in A does not show the PC was hanging.' -f $cont.Count, $lav.Count, (Get-Median @($lav | ForEach-Object { [double]$_.LogAfter })), (($lav | Measure-Object -Property LogAfter -Maximum).Maximum)) 'White'
    }
    if ($nbr.Count -gt 0) {
        $pbx = @($nbr | Where-Object { $_.Ext -match 'PwrBtn=(?!0;)[^;]+;' }).Count
        Say ('      of the {0} restart(s) with no bug check, the power button was held in {1}; the rest look like power loss, a hard hang reset by the hardware, or a dump that could not be written.' -f $nbr.Count, $pbx) 'Gray'
    }
}

Head '11. Storage, application crashes and kernel reports'
$nvAll = @($comp | Where-Object { $null -ne $_.Nvme })
if ($NoHardware -or $nvAll.Count -eq 0) { Note 'No NVMe or disk data (skipped or unreadable).' }
else {
    Say '  Disk models and firmware: PCs, and how many had restarts' 'White'
    foreach ($g3 in @($nvAll | Group-Object { '{0} | firmware {1} | {2} GB' -f $_.Nvme.Model, $_.Nvme.Firmware, $_.Nvme.SizeGB } | Sort-Object Count -Descending)) {
        $k4 = @($g3.Group | Where-Object { $_.Unexpected -gt 0 }).Count
        Say ('      {0,2} PC(s), {1,2} with restarts   {2}' -f $g3.Count, $k4, $g3.Name) 'Gray'
    }
    Say ''
    Say '  Per PC: wear %, temperature now/max C, power-on hours, uncorrected read/write errors, longest I/O latency read/write/flush in ms (Microsoft: flush above 10 s may mean a problem with the disk), PCIe link (raw), C: free GB' 'DarkGray'
    SayRow @(@((Pad 'Computer' 12), 'DarkCyan'), @((Pad 'wear' 5), 'DarkCyan'), @((Pad 'temp' 8), 'DarkCyan'), @((Pad 'hours' 7), 'DarkCyan'), @((Pad 'err r/w' 8), 'DarkCyan'), @((Pad 'latency r/w/f ms' 20), 'DarkCyan'), @((Pad 'C: free' 8), 'DarkCyan'), @('PCIe link (raw)', 'DarkCyan'))
    $fHealth = [System.Collections.Generic.List[string]]::new()
    $fWear = [System.Collections.Generic.List[string]]::new()
    $fTemp = [System.Collections.Generic.List[string]]::new()
    $fErr = [System.Collections.Generic.List[string]]::new()
    $fLat = [System.Collections.Generic.List[string]]::new()
    $fLink = [System.Collections.Generic.List[string]]::new()
    foreach ($r in @($nvAll | Sort-Object @{ Expression = { -1 * $_.Unexpected } }, Computer)) {
        $d = $r.Nvme
        $col = 'Gray'
        if ($r.Unexpected -gt 0) { $col = 'Yellow' }
        $cf = ''
        if ($null -ne $r.Cfg) { $cf = [string]$r.Cfg.CFreeGB }
        SayRow @(@((Pad $r.Computer 12), $col), @((Pad ([string]$d.Wear) 5), $col), @((Pad ('{0}/{1}' -f $d.Temp, $d.TempMax) 8), $col), @((Pad ([string]$d.PowerOnHours) 7), $col), @((Pad ('{0}/{1}' -f $d.ReadErrU, $d.WriteErrU) 8), $col), @((Pad ('{0}/{1}/{2}' -f $d.ReadLatMax, $d.WriteLatMax, $d.FlushLatMax) 20), $col), @((Pad $cf 8), $col), @([string]$r.LinkText, $col))
        if ($d.Health -and $d.Health -ne 'Healthy') { $fHealth.Add($r.Computer) }
        if ((ConvertTo-Dbl $d.Wear) -ge 80) { $fWear.Add($r.Computer) }
        if ((ConvertTo-Dbl $d.Temp) -ge 75) { $fTemp.Add($r.Computer) }
        if ((ConvertTo-Dbl $d.ReadErrU) -gt 0 -or (ConvertTo-Dbl $d.WriteErrU) -gt 0) { $fErr.Add($r.Computer) }
        $lat = (@((ConvertTo-Dbl $d.ReadLatMax), (ConvertTo-Dbl $d.WriteLatMax), (ConvertTo-Dbl $d.FlushLatMax)) | Measure-Object -Maximum).Maximum
        if ($lat -ge 5000) { $fLat.Add(('{0} ({1} ms)' -f $r.Computer, $lat)) }
        $ls = [string]$r.LinkText
        $cs = -1; $ms = -1; $cw = -1; $mw = -1
        if ($ls -match 'CurrentLinkSpeed=(\d+)') { $cs = [int]$Matches[1] }
        if ($ls -match 'MaxLinkSpeed=(\d+)') { $ms = [int]$Matches[1] }
        if ($ls -match 'CurrentLinkWidth=(\d+)') { $cw = [int]$Matches[1] }
        if ($ls -match 'MaxLinkWidth=(\d+)') { $mw = [int]$Matches[1] }
        if (($cs -ge 0 -and $ms -gt 0 -and $cs -lt $ms) -or ($cw -ge 0 -and $mw -gt 0 -and $cw -lt $mw)) { $fLink.Add($r.Computer) }
    }
    if ($fHealth.Count -gt 0) { Add-Finding 'WARN' ('Disk health is not "Healthy" on: {0}' -f ($fHealth -join ', ')) }
    if ($fWear.Count -gt 0) { Add-Finding 'WARN' ('NVMe wear is 80% or more on: {0}' -f ($fWear -join ', ')) }
    Note 'The "max" temperature is the drive''s own limit (it reads the same on every PC), so it is not used for warnings.'
    if ($fTemp.Count -gt 0) { Add-Finding 'WARN' ('The NVMe current temperature is 75 C or more on: {0}' -f ($fTemp -join ', ')) }
    if ($fErr.Count -gt 0) { Add-Finding 'WARN' ('Uncorrected NVMe read/write errors are recorded on: {0}' -f ($fErr -join ', ')) }
    if ($fLat.Count -gt 0) { Add-Finding 'WARN' ('The longest recorded I/O latency is 5 seconds or more on: {0}. A stalled disk can freeze a PC and prevent a crash dump from being written.' -f ($fLat -join ', ')) }
    if ($fLink.Count -gt 0) { Add-Finding 'WARN' ('The NVMe PCIe link runs below its maximum speed or width on: {0}. A link trained down often points at marginal signal quality.' -f ($fLink -join ', ')) }
    if ($fHealth.Count + $fWear.Count + $fTemp.Count + $fErr.Count + $fLat.Count + $fLink.Count -eq 0) { Good 'No NVMe health, wear, temperature, error, latency or PCIe-link problem was found on the PCs that reported these values (a blank value means the drive did not report it).' }
    $stR = @($nvAll | Where-Object { $_.StorageHigh })
    if ($stR.Count -gt 0) { Add-Finding 'WARN' ('Storage problem events are unusually frequent (more than twice the fleet median per day, at least 50 events) on {0} PC(s): {1}' -f $stR.Count, ((@($stR | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.Storage }) | Select-Object -First 25) -join ', ')) }
    else { Good 'No PC logs an unusually high number of stornvme, storahci, storport, Disk, Ntfs or partmgr problem events (every PC logs some).' }
    $stEv = @($allEv | Where-Object { $_.Kind -eq 'Storage' })
    if ($stEv.Count -gt 0) {
        $rsSet = @{}
        $sdR = 0.0
        $sdN = 0.0
        foreach ($rr in $comp) {
            $lo7 = Get-ParsedTime ([string]$rr.P.LogOldest)
            $sp7 = 1.0
            if ($lo7) { $sp7 = [math]::Max(0.5, ((Get-Date) - $lo7).TotalDays) }
            if ($rr.Unexpected -gt 0) { $rsSet[$rr.Computer] = $true; $sdR += $sp7 } else { $sdN += $sp7 }
        }
        Say ''
        Say ('  Storage-related problem events by source and ID: {0} event(s) on {1} PC(s). Each source is read up to 400 events per PC; the Storport log up to 3000, without the hourly ID 524 (counted separately, see the Storport524 column of the inventory CSV).' -f $stEv.Count, @($stEv | ForEach-Object { $_.Computer } | Sort-Object -Unique).Count) 'White'
        Say '      columns: events, PCs, events per PC-day on PCs WITH restarts / on PCs WITHOUT restarts. Every PC logs some; a difference between the two rates is what matters.' 'DarkGray'
        $grp7 = @($stEv | Group-Object { '{0} ID {1}' -f (([string]$_.Text -split ': ', 2)[0]), $_.Id } | Sort-Object Count -Descending | Select-Object -First 12)
        foreach ($g7 in $grp7) {
            $evR = @($g7.Group | Where-Object { $rsSet.ContainsKey($_.Computer) }).Count
            $evN = $g7.Count - $evR
            $pc7 = @($g7.Group | ForEach-Object { $_.Computer } | Sort-Object -Unique).Count
            $rateR = 0.0
            if ($sdR -gt 0) { $rateR = $evR / $sdR }
            $rateN = 0.0
            if ($sdN -gt 0) { $rateN = $evN / $sdN }
            $txt7 = ([string]$g7.Group[0].Text -split ': ', 2)
            $samp = ''
            if ($txt7.Count -gt 1) { $samp = $txt7[1]; if ($samp.Length -gt 90) { $samp = $samp.Substring(0, 90) } }
            Say ('      {0,-58} {1,5} ev  {2,2} PCs  {3,6:N1} / {4,6:N1}   {5}' -f $g7.Name, $g7.Count, $pc7, $rateR, $rateN, $samp) 'Gray'
        }
    }
}
Say ''
$bcp = @{}
foreach ($e in @($allEv | Where-Object { $_.Kind -eq 'DumpFailed161' })) {
    if ([string]$e.Text -match 'BugCheckProgress was: (0x[0-9a-fA-F]+)') { $kk = $Matches[1].ToLowerInvariant(); $bcp[$kk] = 1 + [int]$bcp[$kk] }
}
if ($bcp.Count -gt 0) { Say ('  Dump failures (volmgr 161) by the BugCheckProgress value they report: {0}. Microsoft does not document this value; the same value every time means the dump fails at the same stage.' -f ((@($bcp.Keys | Sort-Object | ForEach-Object { '{0} x{1}' -f $_, $bcp[$_] })) -join ', ')) 'White' }
# v0.4: storage problem events shortly before each crash, split by whether the crash wrote a dump
$stBy = @{}
foreach ($e5 in @($allEv | Where-Object { $_.Kind -eq 'Storage' })) {
    $t5 = Get-ParsedTime ([string]$e5.Time)
    if ($null -eq $t5) { continue }
    if (-not $stBy.ContainsKey($e5.Computer)) { $stBy[$e5.Computer] = [System.Collections.Generic.List[datetime]]::new() }
    $stBy[$e5.Computer].Add($t5)
}
$dfBy = @{}
foreach ($e5 in @($allEv | Where-Object { $_.Kind -eq 'DumpFailed161' })) {
    $t5 = Get-ParsedTime ([string]$e5.Time)
    if ($null -eq $t5) { continue }
    if (-not $dfBy.ContainsKey($e5.Computer)) { $dfBy[$e5.Computer] = [System.Collections.Generic.List[datetime]]::new() }
    $dfBy[$e5.Computer].Add($t5)
}
$rowBy5 = @{}
foreach ($rr in $comp) { $rowBy5[$rr.Computer] = $rr }
$cN = 0; $cS = 0; $cDF = 0; $cDFs = 0; $cOK = 0; $cOKs = 0; $expS = 0.0
foreach ($c5 in $bcr) {
    $cN++
    $hit = $false
    if ($stBy.ContainsKey($c5.Computer)) { $hit = (@($stBy[$c5.Computer] | Where-Object { $_ -ge $c5.BootStart.AddMinutes(-10) -and $_ -le $c5.BootStart }).Count -gt 0) }
    $failed = $false
    if ($dfBy.ContainsKey($c5.Computer)) { $failed = (@($dfBy[$c5.Computer] | Where-Object { [math]::Abs(($_ - $c5.BootStart).TotalSeconds) -le 90 }).Count -gt 0) }
    if ($hit) { $cS++ }
    if ($failed) { $cDF++; if ($hit) { $cDFs++ } } else { $cOK++; if ($hit) { $cOKs++ } }
    $rw5 = $rowBy5[$c5.Computer]
    if ($null -ne $rw5) {
        $lo6 = Get-ParsedTime ([string]$rw5.P.LogOldest)
        $spanM = 1440.0
        if ($lo6) { $spanM = [math]::Max(1440.0, ((Get-Date) - $lo6).TotalMinutes) }
        $expS += 1.0 - [math]::Exp(-(([double]$rw5.Storage / $spanM) * 10.0))
    }
}
if ($cN -gt 0) {
    Say ('  Storage problem events in the 10 minutes before the restart: {0} of {1} crashes with a bug check (about {2:N1} expected by chance from each PC''s own event rate).' -f $cS, $cN, $expS) 'White'
    Say ('      crashes that FAILED to write a dump: {0} of {1} had one; crashes that wrote a dump: {2} of {3} had one.' -f $cDFs, $cDF, $cOKs, $cOK) 'Gray'
    if ($cS -ge 5 -and $cS -gt (2.0 * $expS)) { Say '      Storage problems appear before the crashes clearly more often than chance. That fits a disk or NVMe link problem, but it is a correlation.' 'Yellow' }
    else { Say '      That is not clearly more than chance, so these storage events do not point at the crashes by themselves.' 'DarkGray' }
}
$apps = @($allEv | Where-Object { $_.Kind -eq 'AppCrash' })
if ($apps.Count -eq 0) { Say '  No application crashes (Application Error 1000) were logged on the PCs read.' 'Gray' }
else {
    $apcs = @($apps | ForEach-Object { $_.Computer } | Sort-Object -Unique).Count
    Say ('  {0} application crash(es) on {1} PC(s). Most frequent (application | faulting module | exception code):' -f $apps.Count, $apcs) 'White'
    foreach ($g4 in @($apps | Group-Object { '{0} | {1} | {2}' -f $_.Text, $_.Detail, $_.Code } | Sort-Object Count -Descending | Select-Object -First 10)) {
        $pc4 = @($g4.Group | ForEach-Object { $_.Computer } | Sort-Object -Unique).Count
        Say ('      {0,4} x  {1}   on {2} PC(s)' -f $g4.Count, (Pad $g4.Name 72), $pc4) 'Gray'
    }
    $av = @($apps | Where-Object { $_.Code -match 'c0000005' }).Count
    $ab = @($apps | Where-Object { $_.Code -match 'c0000409' }).Count
    $ah = @($apps | Where-Object { $_.Code -match 'c0000374' }).Count
    Say ('      exception codes: c0000005 (access violation) {0}, c0000409 (stack buffer overrun / fail fast) {1}, c0000374 (heap corruption) {2}, other {3}' -f $av, $ab, $ah, ($apps.Count - $av - $ab - $ah)) 'Gray'
    $mR = Get-Median @($comp | Where-Object { $_.Unexpected -gt 0 } | ForEach-Object { [double]$_.AppCrash })
    $mC = Get-Median @($comp | Where-Object { $_.Unexpected -eq 0 -and $_.LogDays -ge $MinCleanLogDays } | ForEach-Object { [double]$_.AppCrash })
    Say ('      application crashes per PC (median): {0} on PCs with restarts, {1} on PCs without restarts (and at least {2} day(s) of log)' -f $mR, $mC, $MinCleanLogDays) 'Gray'
}
$lk = [System.Collections.Generic.List[object]]::new()
foreach ($r in $comp) { foreach ($d in $r.DM) { if ([string]$d.Path -match 'LiveKernelReports\\([^\\]+)\\') { $lk.Add([pscustomobject]@{ Computer = $r.Computer; Folder = $Matches[1] }) } } }
if ($lk.Count -gt 0) {
    Say ('  LiveKernelReports dump files by type: {0}' -f ((@($lk | Group-Object Folder | Sort-Object Count -Descending | ForEach-Object { '{0} x{1} on {2} PC(s)' -f $_.Name, $_.Count, @($_.Group | ForEach-Object { $_.Computer } | Sort-Object -Unique).Count })) -join '; ')) 'White'
    Say '      These are kernel watchdog and live reports written while Windows kept running. They have not been analyzed; open the .dmp files in WinDbg (!analyze -v).' 'DarkGray'
}
$wk = @($allEv | Where-Object { $_.Kind -eq 'WerKernel' })
if ($wk.Count -gt 0) {
    Say ('  Windows Error Reporting kernel/LiveKernel/BlueScreen records: {0}. Most common: {1}' -f $wk.Count, ((@($wk | Group-Object Text | Sort-Object Count -Descending | Select-Object -First 4 | ForEach-Object { '{0} x{1}' -f $_.Name, $_.Count })) -join '; ')) 'White'
}
$c37 = @($comp | Where-Object { $_.Cpu37 -gt 0 } | Sort-Object Cpu37 -Descending)
if ($c37.Count -gt 0) { Add-Finding 'INFO' ('Kernel-Processor-Power Event 37 (CPU speed limited by firmware) was logged on {0} PC(s): {1}' -f $c37.Count, ((@($c37 | Select-Object -First 8 | ForEach-Object { '{0} ({1})' -f $_.Computer, $_.Cpu37 })) -join ', ')) }

foreach ($r in $c37) {
    if ($null -ne $r.Cfg -and ([string]$r.Cfg.ThermalZones -or [string]$r.Cfg.CpuPctOfMaxFreq)) {
        Say ('      {0}: thermal zones now {1}; CPU at {2}% of its maximum frequency now. This is one reading when the scan ran, not a history. Firmware can limit the CPU for heat OR for a power limit; the event does not say which.' -f $r.Computer, $r.Cfg.ThermalZones, $r.Cfg.CpuPctOfMaxFreq) 'Gray'
    }
}
Head '12. PCs with no issues'
Say ('  "No issues" here means: read successfully, at least {0} day(s) of System log, and none of: unexpected restart, fatal or corrected WHEA event, dump failure, an unusually high number of storage problem events (every PC logs some), any disk error (Disk 7/11/51/153, Ntfs 50/55/57), drive reset (129), 30-second I/O stall (Storport 557), Edge crash dump, kernel report.' -f $MinCleanLogDays) 'DarkGray'
Say '  It does NOT cover problems this scan cannot see. Application crash counts are shown so you can judge for yourself.' 'DarkGray'
$noIssue = @($comp | Where-Object { $_.LogDays -ge $MinCleanLogDays -and $_.Unexpected -eq 0 -and $_.WheaFatal -eq 0 -and $_.WheaCorrected -eq 0 -and $_.DumpFailed -eq 0 -and -not $_.StorageHigh -and $_.DiskErr -eq 0 -and $_.NvmeReset -eq 0 -and $_.IoStall -eq 0 -and $_.EdgeDumps -eq 0 -and $_.LiveKernel -eq 0 -and $_.WerKernel -eq 0 } | Sort-Object LogDays -Descending)
$corrOnly = @($comp | Where-Object { $_.LogDays -ge $MinCleanLogDays -and $_.Unexpected -eq 0 -and $_.WheaFatal -eq 0 -and $_.WheaCorrected -gt 0 -and $_.DumpFailed -eq 0 -and -not $_.StorageHigh -and $_.DiskErr -eq 0 -and $_.NvmeReset -eq 0 -and $_.IoStall -eq 0 -and $_.EdgeDumps -eq 0 -and $_.LiveKernel -eq 0 -and $_.WerKernel -eq 0 } | Sort-Object LogDays -Descending)
$tooShort = @($comp | Where-Object { $_.LogDays -lt $MinCleanLogDays -and $_.Unexpected -eq 0 -and $_.WheaFatal -eq 0 -and $_.DumpFailed -eq 0 -and -not $_.StorageHigh -and $_.DiskErr -eq 0 -and $_.NvmeReset -eq 0 -and $_.IoStall -eq 0 -and $_.EdgeDumps -eq 0 -and $_.LiveKernel -eq 0 -and $_.WerKernel -eq 0 } | Sort-Object LogDays -Descending)
Say ''
Say ('  No issues, {0} PC(s):' -f $noIssue.Count) 'Green'
foreach ($r in $noIssue) { Say ('      {0,-14} {1} day(s) of log, {2} application crash(es), memory: {3}' -f $r.Computer, $r.LogDays, $r.AppCrash, $(if ($r.MemParts) { $r.MemParts } else { '(not read)' })) 'Green' }
Say ''
Say ('  No issues except corrected WHEA events (self-correcting), {0} PC(s):' -f $corrOnly.Count) 'Gray'
foreach ($r in $corrOnly) { Say ('      {0,-14} {1} day(s) of log, {2} corrected WHEA event(s), {3} application crash(es)' -f $r.Computer, $r.LogDays, $r.WheaCorrected, $r.AppCrash) 'Gray' }
Say ''
Say ('  Nothing found, but too little log to say anything (under {0} day(s)), {1} PC(s):' -f $MinCleanLogDays, $tooShort.Count) 'DarkGray'
foreach ($r in $tooShort) { Say ('      {0,-14} {1} day(s) of log, {2} corrected WHEA event(s)' -f $r.Computer, $r.LogDays, $r.WheaCorrected) 'DarkGray' }
$noSched = @($comp | Where-Object { $_.LogDays -ge $MinCleanLogDays -and $_.BootsSched -eq 0 })
if ($noSched.Count -gt 0) { Add-Finding 'INFO' ('{0} PC(s) show no boot within {1} minute(s) of {2} in their log, so the scheduled reboot did not happen on them (off at that time, different schedule, or task missing): {3}' -f $noSched.Count, $ScheduledWindowMinutes, $schedTs.ToString('hh\:mm'), ((@($noSched | ForEach-Object { $_.Computer }) | Select-Object -First 25) -join ', ')) }

Head '13. Short list for the vendor: the issue types seen on these PCs'
$vk = [ordered]@{}
$vAdd = {
    param([string]$Key, [string]$Pc, [int]$N)
    if ($N -le 0) { return }
    if (-not $vk.Contains($Key)) { $vk[$Key] = [pscustomobject]@{ Key = $Key; Pcs = [System.Collections.Generic.List[string]]::new(); N = 0 } }
    $vk[$Key].Pcs.Add($Pc)
    $vk[$Key].N = $vk[$Key].N + $N
}
foreach ($r in $comp) {
    $nEf = @($r.U | Where-Object { ([string]$_.Code).ToLowerInvariant() -eq '0xef' }).Count
    $nMem = @($r.U | Where-Object { $memClass -contains ([string]$_.Code).ToLowerInvariant() }).Count
    $nOth = @($r.U | Where-Object { $_.Code -ne '0x0' -and ([string]$_.Code).ToLowerInvariant() -ne '0xef' -and $memClass -notcontains ([string]$_.Code).ToLowerInvariant() }).Count
    & $vAdd 'Blue screen 0xEF CRITICAL_PROCESS_DIED' $r.Computer $nEf
    & $vAdd 'Blue screen, memory-corruption class (0x1A, 0x13A, 0x50, 0x124 ...)' $r.Computer $nMem
    & $vAdd 'Blue screen, other bug check codes' $r.Computer $nOth
    & $vAdd 'Restart with no bug check, within 2 hours of the last sign of life (hang or forced off)' $r.Computer ($r.NoBugcheck - $r.PowerLoss)
    & $vAdd 'Restart with no bug check, 2 hours or more after the last sign of life (probably off, asleep or power lost)' $r.Computer $r.PowerLoss
    & $vAdd 'Restart within 5 minutes after waking from sleep' $r.Computer $r.WakeRestart
    & $vAdd 'Crash dump could not be written (volmgr 161)' $r.Computer $r.DumpFailed
    & $vAdd 'Fatal WHEA hardware error' $r.Computer $r.WheaFatal
    & $vAdd 'Disk errors (Disk 7/11/51/153, Ntfs 50/55/57)' $r.Computer $r.DiskErr
    & $vAdd 'Drive reset by Windows (stornvme/storahci 129)' $r.Computer $r.NvmeReset
    & $vAdd 'Drive I/O took 30 seconds or more (Storport 557)' $r.Computer $r.IoStall
    & $vAdd 'CPU speed limited by firmware (Kernel-Processor-Power 37)' $r.Computer $r.Cpu37
}
Say ('  Counted over {0} PC(s) read, last {1} day(s). One PC can appear in several rows; one restart is counted once per row it fits.' -f $comp.Count, $Days) 'DarkGray'
Say ('  {0} {1} {2} {3}' -f (Pad 'Issue' 100), (Pad 'PCs' 5), (Pad 'Events' 8), 'Examples') 'DarkCyan'
if ($vk.Count -eq 0) { Say '  No issue of these types was found.' 'Green' }
foreach ($v in $vk.Values) {
    Say ('  {0} {1} {2} {3}' -f (Pad $v.Key 100), (Pad ([string]$v.Pcs.Count) 5), (Pad ([string]$v.N) 8), (((@($v.Pcs | Select-Object -First 5)) -join ', ') + $(if ($v.Pcs.Count -gt 5) { ' ...' } else { '' }))) 'Gray'
}
$vendFile = ''
if ($script:LogOk) {
    try {
        $vendFile = ($script:CsvFile -replace '\.csv$', '_vendor.csv')
        @($vk.Values | ForEach-Object { [pscustomobject]@{ Issue = $_.Key; PCs = $_.Pcs.Count; Events = $_.N; PcList = ($_.Pcs -join '; ') } }) | Export-Csv -LiteralPath $vendFile -NoTypeInformation -Encoding ASCII
        Say ('  Saved: {0}' -f $vendFile) 'DarkGray'
    }
    catch { Say ('  Could not save the vendor list: {0}' -f $_.Exception.Message) 'Yellow' }
}
Head 'VERDICT'
$f = @($script:Findings | Where-Object { $_.Level -eq 'FAIL' })
$w = @($script:Findings | Where-Object { $_.Level -eq 'WARN' })
if ($f.Count -eq 0 -and $w.Count -eq 0) { Good ('No unexpected restart or fatal hardware error was found on the {0} PC(s) read.' -f $comp.Count) }
else {
    Say ('  {0} FAIL, {1} WARN' -f $f.Count, $w.Count) $(if ($f.Count -gt 0) { 'Red' } else { 'Yellow' })
    foreach ($x in $f) { Say ('  [FAIL]  ' + $x.Text) 'Red' }
    foreach ($x in $w) { Say ('  [WARN]  ' + $x.Text) 'Yellow' }
}
Say ''
Say ('  Coverage: {0} of {1} PC(s) were read. PCs that were off are not in the counts; run it again when they are on.' -f $comp.Count, $all.Count) 'DarkGray'
Say '  Event logs only keep what Windows retained; "Log" in the table shows how many days that was for each PC.' 'DarkGray'
Say '  Sections 7 to 11 are correlations on small groups. Send the _inventory.csv, the _whearaw.txt and this log to the vendor together with the dump files.' 'DarkGray'

if ($script:LogOk) {
    try {
        $rows | Select-Object Computer, State, Detail, Model, Bios, Build, LastBoot, LogDays, ClockSkewMin, Unexpected, Crash, NoBugcheck, WheaFatal, WheaCorrected, DumpFailed, Storage, Dumps, LiveKernel, EdgeDumps, AppCrash, WerKernel, Cpu37, DiskErr, NvmeReset, IoStall, WakeRestart, PowerLoss, BootsSched, BootsOther, NearSched, PreEvents, DriverCount, MemModules, MemTotalGB, MemParts, MemSpeed, NvmeModel, NvmeFw, LinkText, CrashDumpEnabled, AutoReboot, PagefileMB, Flags | Export-Csv -LiteralPath $script:CsvFile -NoTypeInformation -Encoding ASCII
        $allEv | Sort-Object Computer, Time | Export-Csv -LiteralPath $script:EvFile -NoTypeInformation -Encoding ASCII
        Say ''
        Say ('  Summary CSV  : {0}' -f $script:CsvFile) 'DarkGray'
        Say ('  Events CSV   : {0}' -f $script:EvFile) 'DarkGray'
        if ($allPre.Count -gt 0) {
            $allPre | Sort-Object Computer, CrashTime, Time | Export-Csv -LiteralPath $script:PreFile -NoTypeInformation -Encoding ASCII
            Say ('  Before-crash : {0}' -f $script:PreFile) 'DarkGray'
        }
        if ($allDrv.Count -gt 0) {
            $allDrv | Sort-Object Computer, Class, Name | Export-Csv -LiteralPath $script:DrvFile -NoTypeInformation -Encoding ASCII
            Say ('  Drivers CSV  : {0}' -f $script:DrvFile) 'DarkGray'
        }
        $invOut = foreach ($r in $comp) {
            $c = $r.Cfg
            $d = $r.Nvme
            $h = [ordered]@{ Computer = $r.Computer; Restarts = $r.Unexpected; BugChecks = $r.Crash; NoBugCheck = $r.NoBugcheck; DumpFailed = $r.DumpFailed; AppCrashes = $r.AppCrash; LogDays = $r.LogDays; Model = $r.Model
                BoardMfr = $c.BoardMfr; BoardProduct = $c.BoardProduct; BoardVersion = $c.BoardVersion; BoardSerial = $c.BoardSerial; ChassisSerial = $c.ChassisSerial
                BiosVersion = $r.Bios; BiosDate = $c.BiosDate; BiosRevision = $c.BiosRevision; EcVersion = $c.EcVersion; CpuName = $c.CpuName; CpuIdentifier = $c.CpuIdentifier; Microcode = $c.Microcode
                RamGB = $r.MemTotalGB; MemModules = $r.MemModules; MemSlotCount = $c.MemSlotCount; MemArrayMaxGB = $c.MemArrayMaxGB; MemEcc = $c.MemEcc }
            for ($i = 0; $i -lt 4; $i++) {
                $m = $null
                if ($i -lt @($r.Mem).Count) { $m = @($r.Mem)[$i] }
                $px = 'Mem{0}_' -f ($i + 1)
                foreach ($fld in @('Slot', 'Mfr', 'Part', 'Serial', 'CapGB', 'Type', 'Rated', 'Config', 'Volt')) { $h[$px + $fld] = $(if ($m) { $m.$fld } else { '' }) }
            }
            $h['DiskModel'] = $(if ($d) { $d.Model } else { '' }); $h['DiskSerial'] = $(if ($d) { $d.Serial } else { '' }); $h['DiskFirmware'] = $(if ($d) { $d.Firmware } else { '' }); $h['DiskBus'] = $(if ($d) { $d.Bus } else { '' }); $h['DiskSizeGB'] = $(if ($d) { $d.SizeGB } else { '' })
            $h['DiskHealth'] = $(if ($d) { $d.Health } else { '' }); $h['DiskWear'] = $(if ($d) { $d.Wear } else { '' }); $h['DiskTemp'] = $(if ($d) { $d.Temp } else { '' }); $h['DiskTempMax'] = $(if ($d) { $d.TempMax } else { '' }); $h['DiskPowerOnHours'] = $(if ($d) { $d.PowerOnHours } else { '' })
            $h['DiskReadErrUncorrected'] = $(if ($d) { $d.ReadErrU } else { '' }); $h['DiskWriteErrUncorrected'] = $(if ($d) { $d.WriteErrU } else { '' }); $h['DiskReadLatMaxMs'] = $(if ($d) { $d.ReadLatMax } else { '' }); $h['DiskWriteLatMaxMs'] = $(if ($d) { $d.WriteLatMax } else { '' }); $h['DiskFlushLatMaxMs'] = $(if ($d) { $d.FlushLatMax } else { '' })
            $h['PcieLink'] = $c.PcieLink; $h['WindowsBuild'] = $r.Build; $h['Kernel'] = $c.Kernel; $h['InstallDate'] = $c.InstallDate; $h['FastStartup'] = $c.FastStartup; $h['Hibernate'] = $c.Hibernate; $h['Standby'] = $c.Standby
            $h['VbsStatus'] = $c.VbsStatus; $h['VbsRunning'] = $c.VbsRunning; $h['HvciRegistry'] = $c.HvciRegistry; $h['TimeStampInterval'] = $c.TimeStampInterval; $h['PagefileMB'] = $r.PagefileMB; $h['PagefilePeakMB'] = $c.PagefilePeakMB; $h['DumpSettings'] = $c.DumpSettings; $h['CFreeGB'] = $c.CFreeGB; $h['SmartAppControl'] = $c.SmartAppControl; $h['BlackBox'] = $c.BlackBox; $h['BlackBoxVersion'] = $c.BlackBoxVersion; $h['Storport524'] = $c.Storport524; $h['ThermalZones'] = $c.ThermalZones; $h['ThermalPassiveLimit'] = $c.ThermalPassiveLimit; $h['CpuPctOfMaxFreq'] = $c.CpuPctOfMaxFreq; $h['DiskErrEvents'] = $r.DiskErr; $h['DriveResets'] = $r.NvmeReset; $h['IoStalls30s'] = $r.IoStall; $h['WakeRestarts'] = $r.WakeRestart; $h['PowerLossRestarts'] = $r.PowerLoss; $h['Cpu37Events'] = $r.Cpu37
            [pscustomobject]$h
        }
        @($invOut) | Export-Csv -LiteralPath $script:InvFile -NoTypeInformation -Encoding ASCII
        Say ('  Inventory CSV: {0}' -f $script:InvFile) 'DarkGray'
        if ($wheaRaw.Count -gt 0) {
            $wl = foreach ($wr in ($wheaRaw | Sort-Object Computer, Time)) {
                ('PC={0}  time={1}  event={2}  kind={3}' -f $wr.Computer, $wr.Time, $wr.Id, $wr.Kind)
                [string]$wr.Xml
                ''
            }
            Set-Content -LiteralPath $script:WheaFile -Value @($wl) -Encoding ASCII
            Say ('  WHEA raw     : {0}' -f $script:WheaFile) 'DarkGray'
        }
        if (-not $NoHtml) { Say ('  Colored log  : {0}   (open it in Word or a browser)' -f $script:HtmlFile) 'DarkGray' }
        Say ('  Log          : {0}' -f $script:LogFile) 'DarkGray'
    }
    catch { Warn ('Could not write the output files: {0}' -f $_.Exception.Message) }
    Save-Html
}
if ($withU.Count -gt 0 -or $withF.Count -gt 0) { exit 2 }
if ($w.Count -gt 0) { exit 1 }
exit 0
#endregion
