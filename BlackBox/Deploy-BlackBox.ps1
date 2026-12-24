# Deploy-BlackBox.ps1 v0.2
<#
Deploy-BlackBox.ps1 v0.2
Guam SDA Clinic - installs, updates, checks and removes the BlackBox recorder service on remote PCs over WinRM.
It only touches the PCs you name. The default list is the pilot: the worst "g" PCs plus two clean ones.

ACTIONS (-Action)
  Status     (default, read-only) service state, version, newest log line, upload notes, Smart App Control state
  Sac        (read-only) only reads the Smart App Control state. Works for ANY list of PCs, not just the pilot.
  ShareTest  runs BlackBox.exe /selftest as SYSTEM on each PC (needs the EXE already installed) and shows the result
  Install    copy BlackBox.exe, create the service, start it, check it, then run the share test
  Update     same as Install (stops the service, replaces the EXE, starts it again)
  Uninstall  stop and delete the service and remove the program files (logs kept unless -RemoveData)

BEFORE AN INSTALL
  - The EXE must be approved in ThreatLocker first (by hash). If it is blocked, this script says so and stops for that PC.
  - Smart App Control (registry value VerifiedAndReputablePolicyState): 0 = off, 1 = ON, 2 = EVALUATION. When it is ON (1) it
    blocks programs that are not signed or known to Microsoft, so this script refuses to install there. In EVALUATION (2) it blocks
    nothing yet, but it can switch itself on later (it did on RX04) and then BlackBox would not start after the next restart. The
    script refuses at 2 unless you add -AllowEvaluation. It never changes Smart App Control; Set-SmartAppControl.ps1 does that.
  - Run from an elevated PowerShell 7 as a domain admin.

SWITCHES
  -Computer <names>     PCs to work on (comma separated)
  -ComputerList <file>  a file with one PC name per line (; or # starts a comment). Default: BlackBox_Computers.txt beside this script
  -ExePath <file>       the EXE to install (default: BlackBox.exe beside this script)
  -IniPath <file>       a BlackBox.ini to copy to the PC (default: the EXE writes its own defaults if the PC has none)
  -SkipShareTest        do not run the share test after an install
  -AllowEvaluation      install even when Smart App Control is in EVALUATION (value 2). The summary says so. Never overrides value 1.
  -RemoveData           with Uninstall: also delete C:\ProgramData\BlackBox (the local logs)
  -LogDir <folder>      where this script writes its log (default: a Logs folder beside this script)

Exit code: 0 everything worked, 1 at least one PC failed or was blocked, 3 could not start.
v0.2: corrected the Smart App Control labels (1 = ON, 2 = EVALUATION; the v0.1 text said 2 blocks unsigned programs, which is wrong:
      evaluation blocks nothing), added -AllowEvaluation, and the summary now flags installs made under evaluation.
v0.1: first build. Not run before delivery: expect to send back the log if something misbehaves.
#>
[CmdletBinding()]
param(
    [ValidateSet('Status', 'Sac', 'ShareTest', 'Install', 'Update', 'Uninstall')]
    [string]$Action = 'Status',
    [string[]]$Computer,
    [string]$ComputerList,
    [string]$ExePath,
    [string]$IniPath,
    [switch]$SkipShareTest,
    [switch]$AllowEvaluation,
    [switch]$RemoveData,
    [string]$LogDir
)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Host 'Deploy-BlackBox needs PowerShell 7. Start it with your ps7 command, or use Deploy-BlackBox.cmd.' -ForegroundColor Red
    exit 3
}
$ErrorActionPreference = 'Continue'
$script:Version = '0.2'
$script:Here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Here)) { $script:Here = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $script:Here 'Logs' }
$script:LogFile = ''
$script:LogOk = $false
try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null }
    $script:LogFile = Join-Path $LogDir ('Deploy-BlackBox_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Set-Content -LiteralPath $script:LogFile -Value ('Deploy-BlackBox v{0}  log started {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII -ErrorAction Stop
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
    Say ('=' * 100) 'DarkCyan'
    Say $Text 'Cyan'
    Say ('=' * 100) 'DarkCyan'
}
function Good { param([string]$t) Say ('  [ OK ]  ' + $t) 'Green' }
function Bad  { param([string]$t) Say ('  [FAIL]  ' + $t) 'Red' }
function Warn { param([string]$t) Say ('  [WARN]  ' + $t) 'Yellow' }
function Info { param([string]$t) Say ('  [INFO]  ' + $t) 'Cyan' }
function Note { param([string]$t) Say ('          ' + $t) 'DarkGray' }
function Pad {
    param([string]$S, [int]$W)
    if ($null -eq $S) { $S = '' }
    if ($S.Length -gt $W) { return $S.Substring(0, $W - 1) + '~' }
    return $S.PadRight($W)
}

# ---- scriptblocks that run ON the target PC (Windows PowerShell 5.1) ----
$Script:PreSb = {
    $o = [pscustomobject]@{ Computer = $env:COMPUTERNAME; IsAdmin = $false; Build = ''; Sac = ''; FreeGB = -1; ThreatLocker = ''; Svc = 'not installed'; SvcVersion = ''; ExePresent = $false; Error = '' }
    try { $o.IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { }
    try {
        $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $o.Build = ('{0}.{1}' -f $cv.CurrentBuildNumber, $cv.UBR)
    } catch { }
    try {
        $p = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction Stop
        if ($p.PSObject.Properties['VerifiedAndReputablePolicyState']) { $o.Sac = [string]$p.VerifiedAndReputablePolicyState }
    } catch { }
    try { $o.FreeGB = [math]::Round((Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop).FreeSpace / 1GB, 1) } catch { }
    try {
        $tl = @(Get-Service -ErrorAction Stop | Where-Object { $_.Name -match 'ThreatLocker' -or $_.DisplayName -match 'ThreatLocker' })
        if ($tl.Count -gt 0) { $o.ThreatLocker = ($tl | ForEach-Object { '{0}:{1}' -f $_.Name, $_.Status }) -join ', ' } else { $o.ThreatLocker = 'not found' }
    } catch { }
    try {
        $s = Get-Service -Name 'BlackBox' -ErrorAction Stop
        $o.Svc = [string]$s.Status
    } catch { }
    $exe = 'C:\Program Files\BlackBox\BlackBox.exe'
    if (Test-Path -LiteralPath $exe) {
        $o.ExePresent = $true
        try { $o.SvcVersion = [string](Get-Item -LiteralPath $exe -ErrorAction Stop).VersionInfo.FileVersion } catch { }
    }
    return $o
}

$Script:StopSb = {
    $r = [pscustomobject]@{ Stopped = $true; Text = '' }
    try {
        $s = Get-Service -Name 'BlackBox' -ErrorAction Stop
        if ($s.Status -ne 'Stopped') {
            & 'C:\Windows\System32\sc.exe' stop BlackBox | Out-Null
            $t0 = Get-Date
            while (((Get-Date) - $t0).TotalSeconds -lt 40) {
                $s.Refresh()
                if ($s.Status -eq 'Stopped') { break }
                Start-Sleep -Seconds 1
            }
            $s.Refresh()
            $r.Stopped = ($s.Status -eq 'Stopped')
            $r.Text = [string]$s.Status
        }
    } catch { $r.Text = 'no service' }
    return $r
}

$Script:RunSb = {
    param([string]$Args1)
    $r = [pscustomobject]@{ Ok = $false; Code = -1; Text = '' }
    $exe = 'C:\Program Files\BlackBox\BlackBox.exe'
    try {
        $out = & $exe $Args1 2>&1 | Out-String
        $r.Code = $LASTEXITCODE
        $r.Text = $out.Trim()
        $r.Ok = ($r.Code -eq 0)
    } catch { $r.Text = [string]$_.Exception.Message }
    return $r
}

$Script:VerifySb = {
    $r = [pscustomobject]@{ State = ''; Version = ''; StartLine = ''; Status = '' }
    $t0 = Get-Date
    $running = $false
    while (((Get-Date) - $t0).TotalSeconds -lt 45) {
        try {
            $s = Get-Service -Name 'BlackBox' -ErrorAction Stop
            $r.State = [string]$s.Status
            if ($s.Status -eq 'Running') {
                $f = @(Get-ChildItem -LiteralPath 'C:\ProgramData\BlackBox\Logs' -Filter 'BlackBox_*.log' -ErrorAction SilentlyContinue | Sort-Object Name)
                if ($f.Count -gt 0) {
                    $lines = @(Get-Content -LiteralPath $f[$f.Count - 1].FullName -Tail 30 -ErrorAction SilentlyContinue)
                    $st = @($lines | Where-Object { $_ -match ' N START v' } | Select-Object -Last 1)
                    if ($st.Count -gt 0) { $r.StartLine = [string]$st[0]; $running = $true; break }
                }
            }
        } catch { $r.State = 'not installed' }
        Start-Sleep -Seconds 2
    }
    try { $r.Version = [string](Get-Item -LiteralPath 'C:\Program Files\BlackBox\BlackBox.exe' -ErrorAction Stop).VersionInfo.FileVersion } catch { }
    Start-Sleep -Seconds 20
    try { $r.Status = (& 'C:\Program Files\BlackBox\BlackBox.exe' /status 2>&1 | Out-String).Trim() } catch { $r.Status = [string]$_.Exception.Message }
    return $r
}

$Script:ShareTestSb = {
    $r = [pscustomobject]@{ Text = ''; Error = '' }
    $exe = 'C:\Program Files\BlackBox\BlackBox.exe'
    $out = 'C:\ProgramData\BlackBox\selftest.txt'
    $tn = 'BlackBoxSelfTest'
    try {
        if (-not (Test-Path -LiteralPath $exe)) { $r.Error = 'BlackBox.exe is not installed on this PC'; return $r }
        if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }
        $start = Get-Date
        $a = New-ScheduledTaskAction -Execute $exe -Argument '/selftest'
        $pr = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName $tn -Action $a -Principal $pr -Force -ErrorAction Stop | Out-Null
        Start-ScheduledTask -TaskName $tn -ErrorAction Stop
        $t0 = Get-Date
        while (((Get-Date) - $t0).TotalSeconds -lt 90) {
            if (Test-Path -LiteralPath $out) {
                $fi = Get-Item -LiteralPath $out
                if ($fi.LastWriteTime -ge $start) { Start-Sleep -Seconds 1; break }
            }
            Start-Sleep -Seconds 2
        }
        if (Test-Path -LiteralPath $out) { $r.Text = [string](Get-Content -LiteralPath $out -Raw) } else { $r.Error = 'the self-test did not write its result file within 90 seconds (blocked by ThreatLocker or Smart App Control?)' }
    }
    catch { $r.Error = [string]$_.Exception.Message }
    finally { try { Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction SilentlyContinue } catch { } }
    return $r
}

$Script:RemoveSb = {
    param([bool]$RemoveData)
    $r = [pscustomobject]@{ Text = '' }
    try { & 'C:\Windows\System32\sc.exe' stop BlackBox 2>&1 | Out-Null } catch { }
    Start-Sleep -Seconds 4
    try { $r.Text += (& 'C:\Windows\System32\sc.exe' delete BlackBox 2>&1 | Out-String).Trim() } catch { }
    Start-Sleep -Seconds 2
    try { Remove-Item -LiteralPath 'C:\Program Files\BlackBox' -Recurse -Force -ErrorAction Stop; $r.Text += '  program files removed' } catch { $r.Text += '  program files NOT removed: ' + $_.Exception.Message }
    if ($RemoveData) {
        try { Remove-Item -LiteralPath 'C:\ProgramData\BlackBox' -Recurse -Force -ErrorAction Stop; $r.Text += '  local logs removed' } catch { $r.Text += '  local logs NOT removed: ' + $_.Exception.Message }
    }
    return $r
}

function Show-Pre {
    param($Pre)
    Note ('Windows build {0}   free space on C: {1} GB   ThreatLocker: {2}' -f $Pre.Build, $Pre.FreeGB, $Pre.ThreatLocker)
    $sacTxt = 'no value (the feature is not present on this PC)'
    if ($Pre.Sac -eq '0') { $sacTxt = '0 = off' }
    elseif ($Pre.Sac -eq '1') { $sacTxt = '1 = ON (blocks programs that are not signed or known to Microsoft)' }
    elseif ($Pre.Sac -eq '2') { $sacTxt = '2 = EVALUATION (blocks nothing now, but can switch itself on)' }
    elseif ($Pre.Sac) { $sacTxt = $Pre.Sac }
    Note ('Smart App Control: ' + $sacTxt)
    Note ('BlackBox service: {0}   installed EXE version: {1}' -f $Pre.Svc, $(if ($Pre.SvcVersion) { $Pre.SvcVersion } else { '(none)' }))
}

function Invoke-OnePc {
    param([string]$Pc, [string]$Exe)
    $res = [pscustomobject]@{ Computer = $Pc; Result = 'FAIL'; Stage = 'connect'; Detail = '' }
    $so = New-PSSessionOption -OpenTimeout 15000 -OperationTimeout 180000 -NoMachineProfile
    $sess = $null
    try { $sess = New-PSSession -ComputerName $Pc -SessionOption $so -ErrorAction Stop }
    catch {
        $res.Detail = 'cannot connect over WinRM (powered off, or WinRM blocked): ' + (([string]$_.Exception.Message) -replace '\s+', ' ')
        Bad $res.Detail
        return $res
    }
    try {
        $res.Stage = 'preflight'
        $pre = Invoke-Command -Session $sess -ScriptBlock $Script:PreSb -ErrorAction Stop
        Show-Pre $pre
        if (-not $pre.IsAdmin) { $res.Detail = 'the remote session is not elevated (not an administrator on that PC)'; Bad $res.Detail; return $res }

        if ($Action -eq 'Sac') {
            $res.Result = 'OK'
            $res.Stage = 'sac'
            $res.Detail = 'Smart App Control = ' + $(if ($pre.Sac) { $pre.Sac } else { 'no value' })
            if ($pre.Sac -eq '1') { $res.Result = 'SAC ON'; Warn 'Smart App Control is ON here: it blocks programs that are not signed or known to Microsoft.' }
            elseif ($pre.Sac -eq '2') { $res.Result = 'SAC EVAL'; Warn 'Smart App Control is in EVALUATION here: it blocks nothing now, but it can switch itself on (as it did on RX04).' }
            return $res
        }
        if ($Action -eq 'Status') {
            $res.Stage = 'status'
            if ($pre.ExePresent) {
                $st = Invoke-Command -Session $sess -ScriptBlock $Script:RunSb -ArgumentList '/status' -ErrorAction Stop
                foreach ($l in @($st.Text -split "`r?`n")) { Note $l }
                $res.Detail = 'service ' + $pre.Svc + ', EXE ' + $pre.SvcVersion
                if ($pre.Svc -eq 'Running') { $res.Result = 'OK' } else { $res.Result = 'NOT RUNNING' }
            }
            else { $res.Result = 'NOT INSTALLED'; $res.Detail = 'BlackBox is not installed' ; Info 'BlackBox is not installed on this PC.' }
            return $res
        }
        if ($Action -eq 'ShareTest') {
            $res.Stage = 'sharetest'
            $t = Invoke-Command -Session $sess -ScriptBlock $Script:ShareTestSb -ErrorAction Stop
            if ($t.Error) { $res.Detail = $t.Error; Bad $t.Error; return $res }
            foreach ($l in @($t.Text -split "`r?`n")) { Note $l }
            if ($t.Text -match 'RESULT: PASS') { $res.Result = 'OK'; $res.Detail = 'share test passed as SYSTEM'; Good $res.Detail } else { $res.Detail = 'share test FAILED'; Bad $res.Detail }
            return $res
        }
        if ($Action -eq 'Uninstall') {
            $res.Stage = 'uninstall'
            $u = Invoke-Command -Session $sess -ScriptBlock $Script:RemoveSb -ArgumentList ([bool]$RemoveData) -ErrorAction Stop
            Note $u.Text
            $res.Result = 'OK'
            $res.Detail = 'removed'
            Good 'BlackBox removed.'
            return $res
        }

        # Install / Update
        if ($pre.Sac -eq '1') {
            $res.Result = 'BLOCKED'
            $res.Stage = 'smart app control'
            $res.Detail = 'Smart App Control is ON (value 1); it would block BlackBox.exe. Turn it off (Set-SmartAppControl.ps1, or Windows Security > App & browser control > Smart App Control settings) and run this again.'
            Bad $res.Detail
            return $res
        }
        if ($pre.Sac -eq '2') {
            if (-not $AllowEvaluation) {
                $res.Result = 'BLOCKED'
                $res.Stage = 'smart app control'
                $res.Detail = 'Smart App Control is in EVALUATION (value 2). It blocks nothing now, but it can switch itself on later and then BlackBox would not start. Turn it off first, or run again with -AllowEvaluation.'
                Bad $res.Detail
                return $res
            }
            Warn 'Smart App Control is in EVALUATION: installing anyway (-AllowEvaluation). If it switches itself on, BlackBox will stop starting.'
        }
        if ($pre.FreeGB -ge 0 -and $pre.FreeGB -lt 15) { Warn ('Only {0} GB free on C:. The recorder pauses its local log below 10 GB.' -f $pre.FreeGB) }
        $res.Stage = 'stop service'
        $stp = Invoke-Command -Session $sess -ScriptBlock $Script:StopSb -ErrorAction Stop
        if (-not $stp.Stopped) { $res.Detail = 'the existing service would not stop'; Bad $res.Detail; return $res }
        $res.Stage = 'copy'
        Invoke-Command -Session $sess -ScriptBlock { New-Item -ItemType Directory -Path 'C:\Program Files\BlackBox' -Force | Out-Null } -ErrorAction Stop
        Copy-Item -LiteralPath $Exe -Destination 'C:\Program Files\BlackBox\BlackBox.exe' -ToSession $sess -Force -ErrorAction Stop
        if ($IniPath) { Copy-Item -LiteralPath $IniPath -Destination 'C:\Program Files\BlackBox\BlackBox.ini' -ToSession $sess -Force -ErrorAction Stop }
        Good 'EXE copied.'
        $res.Stage = 'run check'
        $v = Invoke-Command -Session $sess -ScriptBlock $Script:RunSb -ArgumentList '/version' -ErrorAction Stop
        if (-not $v.Ok) {
            $res.Result = 'BLOCKED'
            $res.Detail = 'the EXE would not run: ' + (($v.Text -replace '\s+', ' ')) + '  (ThreatLocker has not approved it yet, or Smart App Control blocked it)'
            Bad $res.Detail
            return $res
        }
        Good ('EXE runs: ' + $v.Text)
        $res.Stage = 'install'
        $i = Invoke-Command -Session $sess -ScriptBlock $Script:RunSb -ArgumentList '/install' -ErrorAction Stop
        foreach ($l in @($i.Text -split "`r?`n")) { Note $l }
        if (-not $i.Ok) { $res.Detail = 'the install command failed (exit code ' + $i.Code + ')'; Bad $res.Detail; return $res }
        $res.Stage = 'verify'
        Say '          waiting about 70 seconds for the service to start and make its first upload ...' 'DarkGray'
        $vf = Invoke-Command -Session $sess -ScriptBlock $Script:VerifySb -ErrorAction Stop
        foreach ($l in @($vf.Status -split "`r?`n")) { Note $l }
        if ($vf.State -ne 'Running' -or -not $vf.StartLine) { $res.Detail = 'the service did not reach Running with a START line in its log (state: ' + $vf.State + ')'; Bad $res.Detail; return $res }
        Good ('Service running, version ' + $vf.Version)
        if ($vf.Status -match 'UPLOAD-FAIL') { Warn 'The log already shows an UPLOAD-FAIL line. Check the share (run -Action ShareTest).' }
        $res.Result = 'OK'
        $res.Stage = 'done'
        $res.Detail = 'installed, version ' + $vf.Version
        if ($pre.Sac -eq '2') { $res.Detail += ' (Smart App Control is in EVALUATION: it can stop BlackBox from starting if it switches itself on)' }
        if (-not $SkipShareTest) {
            $res.Stage = 'sharetest'
            $t = Invoke-Command -Session $sess -ScriptBlock $Script:ShareTestSb -ErrorAction Stop
            if ($t.Error) { $res.Result = 'INSTALLED, SHARE TEST ERROR'; $res.Detail += '; ' + $t.Error; Warn $t.Error }
            else {
                foreach ($l in @($t.Text -split "`r?`n")) { Note $l }
                if ($t.Text -match 'RESULT: PASS') { Good 'Share test passed as SYSTEM.'; $res.Detail += '; share test passed' }
                else { $res.Result = 'INSTALLED, SHARE TEST FAILED'; $res.Detail += '; share test FAILED'; Warn 'The share test failed. The recorder still keeps its local log, but nothing will be uploaded until the share allows the computer account.' }
            }
        }
        return $res
    }
    catch {
        $res.Detail = ('at stage "{0}": {1}' -f $res.Stage, (([string]$_.Exception.Message) -replace '\s+', ' '))
        Bad $res.Detail
        return $res
    }
    finally { if ($sess) { Remove-PSSession -Session $sess -ErrorAction SilentlyContinue } }
}

# ---- main ----
Head ('Deploy-BlackBox v{0}  -  action {1}  -  {2}' -f $script:Version, $Action, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
$pilot = @('PS04G', 'ACCT02G', 'BUSOFF03G', 'PS03G', 'PS06G', 'INS06G')
$names = [System.Collections.Generic.List[string]]::new()
$addName = {
    param([string]$n)
    $n = $n.Trim()
    if ($n -and -not $names.Contains($n)) { $names.Add($n) }
}
function Read-NameFile {
    param([string]$Path)
    foreach ($line in @(Get-Content -LiteralPath $Path -ErrorAction Stop)) {
        $t = ($line -replace '[;#].*$', '').Trim()
        if ($t) { & $addName (($t -split '\s+')[0]) }
    }
}
if ($Computer -and @($Computer | Where-Object { $_ }).Count -gt 0) {
    foreach ($c0 in @($Computer)) { foreach ($c in ([string]$c0 -split '[,; ]+')) { & $addName $c } }
}
elseif ($ComputerList) {
    $cl = $ComputerList
    if (-not (Test-Path -LiteralPath $cl)) { $try = Join-Path $script:Here $cl; if (Test-Path -LiteralPath $try) { $cl = $try } }
    if (-not (Test-Path -LiteralPath $cl)) { Bad ('Computer list not found: {0}' -f $ComputerList); exit 3 }
    Read-NameFile $cl
}
else {
    $def = Join-Path $script:Here 'BlackBox_Computers.txt'
    if (Test-Path -LiteralPath $def) { Read-NameFile $def; Info ('PC list read from {0}' -f $def) }
    else { foreach ($p in $pilot) { & $addName $p }; Info 'No PC list given: using the built-in pilot list.' }
}
if ($names.Count -eq 0) { Bad 'No computers to work on.'; exit 3 }
Say ('  PCs: {0}' -f ($names -join ', '))

$exeFull = ''
if ($Action -in 'Install', 'Update') {
    if ([string]::IsNullOrWhiteSpace($ExePath)) { $ExePath = Join-Path $script:Here 'BlackBox.exe' }
    if (-not (Test-Path -LiteralPath $ExePath)) { Bad ('BlackBox.exe not found: {0}. Run Build-BlackBox.cmd first.' -f $ExePath); exit 3 }
    $exeFull = (Resolve-Path -LiteralPath $ExePath).Path
    $fi = Get-Item -LiteralPath $exeFull
    $hash = (Get-FileHash -LiteralPath $exeFull -Algorithm SHA256).Hash
    Say ('  EXE: {0}   version {1}   {2:N0} bytes   SHA-256 {3}' -f $exeFull, $fi.VersionInfo.FileVersion, $fi.Length, $hash)
    Note 'ThreatLocker must already approve this file (by hash), or the run check below will report it as blocked.'
    if ($IniPath) {
        if (-not (Test-Path -LiteralPath $IniPath)) { Bad ('Settings file not found: {0}' -f $IniPath); exit 3 }
        $IniPath = (Resolve-Path -LiteralPath $IniPath).Path
    }
}

$results = [System.Collections.Generic.List[object]]::new()
foreach ($pc in $names) {
    Head ('{0}   ({1})' -f $pc.ToUpperInvariant(), $Action)
    $r = Invoke-OnePc -Pc $pc -Exe $exeFull
    $results.Add($r)
}

Head 'SUMMARY'
Say ('  {0} {1} {2} {3}' -f (Pad 'Computer' 14), (Pad 'Result' 30), (Pad 'Stage' 12), 'Detail') 'DarkCyan'
foreach ($r in $results) {
    $col = 'Red'
    if ($r.Result -eq 'OK') { $col = 'Green' } elseif ($r.Result -match 'BLOCKED|SAC ON|SAC EVAL|NOT') { $col = 'Yellow' }
    Say ('  {0} {1} {2} {3}' -f (Pad $r.Computer 14), (Pad $r.Result 30), (Pad $r.Stage 12), $r.Detail) $col
}
$bad = @($results | Where-Object { $_.Result -ne 'OK' }).Count
Say ''
Say ('  {0} of {1} PC(s) OK.' -f ($results.Count - $bad), $results.Count) 'White'
if ($script:LogOk) { Say ('  Log: {0}' -f $script:LogFile) 'DarkGray' }
if ($bad -gt 0) { exit 1 }
exit 0
