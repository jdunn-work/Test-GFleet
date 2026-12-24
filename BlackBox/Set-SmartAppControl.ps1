# Set-SmartAppControl.ps1 v0.1
<#
Set-SmartAppControl.ps1 v0.1
Guam SDA Clinic - checks and turns OFF Windows 11 Smart App Control (SAC) on the PCs you name, over WinRM.
SAC stores its state in one registry value:
    HKLM\SYSTEM\CurrentControlSet\Control\CI\Policy\VerifiedAndReputablePolicyState      0 = off, 1 = ON, 2 = EVALUATION

ACTIONS (-Action)
  Check     (default, read-only) shows the value on each PC
  Preview   (read-only) shows what Apply would change
  Apply     sets the value to 0 on workstations that have the value and are not already 0. The old value of each PC is saved
            first in the state file, so Rollback can put it back. Nothing is restarted.
  Rollback  puts back the value saved by Apply (or removes the value if the PC had none)

SAFETY
  - It touches ONLY PCs that you name (-Computer or -ComputerList). There is no default list.
  - It skips servers and domain controllers (Windows product type other than 1).
  - It skips PCs that have no value (SAC is not present there), and PCs that are already 0.
  - After writing it reads the value back; "FAILED" means the write did not stick (the key may be protected on that build).
  - It does not restart anything. Whether the change takes effect immediately or only after a restart has NOT been verified on
    your builds; sources say to restart. The g PCs restart themselves at 03:20. Check again with -Action Check after a restart.
  - Turning SAC off may be permanent on a PC that does not have the April 2026 update (KB5083769); on newer builds it can be
    turned back on in Windows Security. Rollback is a registry change only and is NOT guaranteed to switch SAC back on.
  - One report says a PC blocked nearly every program after this value was edited by hand. Try ONE PC first and restart it.

SWITCHES
  -Computer <names>     PCs to work on
  -ComputerList <file>  a file with one PC name per line (; or # starts a comment)
  -StateFile <file>     where old values are saved (default: Logs\SmartAppControl_State.csv beside this script)
  -LogDir <folder>      where the log goes (default: a Logs folder beside this script)
  -ThrottleLimit <n>    PCs handled at the same time (default 16)

Exit code: 0 everything as asked, 1 at least one PC failed or could not be reached, 3 could not start.
v0.1: first build. Not run before delivery: expect to send back the log if something misbehaves.
#>
[CmdletBinding()]
param(
    [ValidateSet('Check', 'Preview', 'Apply', 'Rollback')]
    [string]$Action = 'Check',
    [string[]]$Computer,
    [string]$ComputerList,
    [string]$StateFile,
    [string]$LogDir,
    [int]$ThrottleLimit = 16
)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Host 'Set-SmartAppControl needs PowerShell 7. Start it with your ps7 command, or use Set-SmartAppControl.cmd.' -ForegroundColor Red
    exit 3
}
$ErrorActionPreference = 'Continue'
$script:Version = '0.1'
if ($ThrottleLimit -lt 1) { $ThrottleLimit = 1 }
$script:Here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Here)) { $script:Here = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $script:Here 'Logs' }
$script:LogFile = ''
$script:LogOk = $false
try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null }
    $script:LogFile = Join-Path $LogDir ('Set-SmartAppControl_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Set-Content -LiteralPath $script:LogFile -Value ('Set-SmartAppControl v{0}  log started {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII -ErrorAction Stop
    $script:LogOk = $true
}
catch { Write-Host ('WARNING: cannot write to {0}. Results are shown on screen only.' -f $LogDir) -ForegroundColor Yellow }
if ([string]::IsNullOrWhiteSpace($StateFile)) { $StateFile = Join-Path $LogDir 'SmartAppControl_State.csv' }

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
function Pad {
    param([string]$S, [int]$W)
    if ($null -eq $S) { $S = '' }
    if ($S.Length -gt $W) { return $S.Substring(0, $W - 1) + '~' }
    return $S.PadRight($W)
}
function Get-Label {
    param([string]$V)
    if ($V -eq '0') { return '0 (off)' }
    if ($V -eq '1') { return '1 (ON)' }
    if ($V -eq '2') { return '2 (evaluation)' }
    if ([string]::IsNullOrEmpty($V)) { return '(no value)' }
    return $V
}

# ---- runs ON the target PC in Windows PowerShell 5.1 ----
$Script:ReadSb = {
    $o = [pscustomobject]@{ Build = ''; ProductType = 0; Exists = $false; Value = '' }
    try {
        $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $o.Build = ('{0}.{1}' -f $cv.CurrentBuildNumber, $cv.UBR)
    } catch { }
    try { $o.ProductType = [int](Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).ProductType } catch { }
    try {
        $p = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction Stop
        if ($p.PSObject.Properties['VerifiedAndReputablePolicyState']) { $o.Exists = $true; $o.Value = [string]$p.VerifiedAndReputablePolicyState }
    } catch { }
    return $o
}
$Script:WriteSb = {
    param([string]$Mode, [string]$Val)
    $r = [pscustomobject]@{ Ok = $false; Exists = $false; Value = ''; Text = '' }
    $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy'
    try {
        if ($Mode -eq 'Remove') { Remove-ItemProperty -LiteralPath $k -Name 'VerifiedAndReputablePolicyState' -ErrorAction Stop }
        else { New-ItemProperty -LiteralPath $k -Name 'VerifiedAndReputablePolicyState' -PropertyType DWord -Value ([int]$Val) -Force -ErrorAction Stop | Out-Null }
        $p = Get-ItemProperty -LiteralPath $k -ErrorAction Stop
        if ($p.PSObject.Properties['VerifiedAndReputablePolicyState']) { $r.Exists = $true; $r.Value = [string]$p.VerifiedAndReputablePolicyState }
        if ($Mode -eq 'Remove') { $r.Ok = (-not $r.Exists) } else { $r.Ok = ($r.Exists -and $r.Value -eq $Val) }
    }
    catch { $r.Text = [string]$_.Exception.Message }
    return $r
}

Head ('Set-SmartAppControl v{0}  -  action {1}  -  {2}' -f $script:Version, $Action, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
$names = [System.Collections.Generic.List[string]]::new()
function Add-Name {
    param([string]$N)
    $N = $N.Trim()
    if ($N -and -not $names.Contains($N)) { $names.Add($N) }
}
if ($Computer -and @($Computer | Where-Object { $_ }).Count -gt 0) {
    foreach ($c0 in @($Computer)) { foreach ($c in ([string]$c0 -split '[,; ]+')) { Add-Name $c } }
}
if ($ComputerList) {
    $cl = $ComputerList
    if (-not (Test-Path -LiteralPath $cl)) { $try = Join-Path $script:Here $cl; if (Test-Path -LiteralPath $try) { $cl = $try } }
    if (-not (Test-Path -LiteralPath $cl)) { Say ('Computer list not found: {0}' -f $ComputerList) 'Red'; exit 3 }
    foreach ($line in @(Get-Content -LiteralPath $cl -ErrorAction Stop)) {
        $t = ($line -replace '[;#].*$', '').Trim()
        if ($t) { Add-Name (($t -split '\s+')[0]) }
    }
}
if ($names.Count -eq 0) { Say 'No computers given. Use -Computer <names> or -ComputerList <file>. There is no default list on purpose.' 'Red'; exit 3 }
Say ('  {0} PC(s): {1}' -f $names.Count, (($names | Select-Object -First 12) -join ', ') + $(if ($names.Count -gt 12) { ' ...' } else { '' }))
if ($Action -in 'Apply', 'Rollback') { Say ('  State file (old values): {0}' -f $StateFile) 'DarkGray' }

# pass 1: read every PC
$so = New-PSSessionOption -OpenTimeout 15000 -OperationTimeout 90000 -NoMachineProfile
$remErr = $null
$res = @(Invoke-Command -ComputerName $names.ToArray() -ConfigurationName 'Microsoft.PowerShell' -SessionOption $so -ThrottleLimit $ThrottleLimit -ScriptBlock $Script:ReadSb -ErrorAction SilentlyContinue -ErrorVariable remErr)
$by = @{}
foreach ($r in $res) { if ($r -and $r.PSObject.Properties['Exists']) { $by[([string]$r.PSComputerName).Split('.')[0].ToLowerInvariant()] = $r } }
$errBy = @{}
foreach ($er in @($remErr)) {
    if (-not $er) { continue }
    $tn = ''
    try { if ($er.TargetObject) { $tn = [string]$er.TargetObject } } catch { }
    if (-not $tn) { try { $tn = [string]$er.OriginInfo.PSComputerName } catch { } }
    if ($tn) { $k = $tn.Split('.')[0].ToLowerInvariant(); if (-not $errBy.ContainsKey($k)) { $errBy[$k] = (([string]$er.Exception.Message) -replace '\s+', ' ') } }
}

$rows = [System.Collections.Generic.List[object]]::new()
$todo = [System.Collections.Generic.List[object]]::new()
$state = @{}
if ($Action -eq 'Rollback') {
    if (-not (Test-Path -LiteralPath $StateFile)) { Say ('State file not found: {0}. Nothing to roll back.' -f $StateFile) 'Red'; exit 3 }
    foreach ($s in @(Import-Csv -LiteralPath $StateFile | Sort-Object Time)) {
        $k = ([string]$s.Computer).ToLowerInvariant()
        if (-not $state.ContainsKey($k)) { $state[$k] = $s }
    }
}
foreach ($n in $names) {
    $k = $n.Split('.')[0].ToLowerInvariant()
    $row = [pscustomobject]@{ Computer = $n; Build = ''; Before = ''; After = ''; Result = ''; Detail = '' }
    if (-not $by.ContainsKey($k)) {
        $row.Result = 'UNREACHABLE'
        if ($errBy.ContainsKey($k)) { $row.Detail = $errBy[$k] } else { $row.Detail = 'no answer over WinRM (off, or WinRM blocked)' }
        $rows.Add($row); continue
    }
    $p = $by[$k]
    $row.Build = [string]$p.Build
    $row.Before = Get-Label ([string]$p.Value)
    if ($p.ProductType -ne 1) { $row.Result = 'SKIPPED'; $row.Detail = 'not a workstation (server or domain controller); never touched'; $rows.Add($row); continue }
    if ($Action -eq 'Check') {
        if ($p.Exists) { $row.Result = 'READ'; $row.Detail = '' } else { $row.Result = 'READ'; $row.Detail = 'no value: SAC is not present on this PC' }
        $rows.Add($row); continue
    }
    if ($Action -in 'Preview', 'Apply') {
        if (-not $p.Exists) { $row.Result = 'SKIPPED'; $row.Detail = 'no value: SAC is not present on this PC'; $rows.Add($row); continue }
        if ([string]$p.Value -eq '0') { $row.Result = 'ALREADY OFF'; $rows.Add($row); continue }
        if ($Action -eq 'Preview') { $row.Result = 'WOULD CHANGE'; $row.Detail = ('{0} -> 0 (off)' -f $row.Before); $rows.Add($row); continue }
        $row.Result = 'PENDING'
        $rows.Add($row)
        $todo.Add([pscustomobject]@{ Row = $row; Name = $n; Mode = 'Set'; Val = '0'; Old = [string]$p.Value; OldExists = [bool]$p.Exists })
        continue
    }
    # Rollback
    if (-not $state.ContainsKey($k)) { $row.Result = 'SKIPPED'; $row.Detail = 'no saved value for this PC in the state file'; $rows.Add($row); continue }
    $sv = $state[$k]
    $row.Result = 'PENDING'
    $rows.Add($row)
    if ([string]$sv.Exists -eq 'True') { $todo.Add([pscustomobject]@{ Row = $row; Name = $n; Mode = 'Set'; Val = [string]$sv.OldValue; Old = [string]$p.Value; OldExists = [bool]$p.Exists }) }
    else { $todo.Add([pscustomobject]@{ Row = $row; Name = $n; Mode = 'Remove'; Val = ''; Old = [string]$p.Value; OldExists = [bool]$p.Exists }) }
}

# pass 2: write
if ($todo.Count -gt 0) {
    if ($Action -eq 'Apply') {
        try {
            $dir = Split-Path -Parent $StateFile
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            $todo | ForEach-Object { [pscustomobject]@{ Computer = $_.Name; Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); Exists = $_.OldExists; OldValue = $_.Old } } | Export-Csv -LiteralPath $StateFile -NoTypeInformation -Encoding ASCII -Append
            Say ('  Old values saved for {0} PC(s) before any change.' -f $todo.Count) 'Green'
        }
        catch {
            Say ('Cannot save the old values to {0}: {1}. NOTHING was changed.' -f $StateFile, $_.Exception.Message) 'Red'
            exit 3
        }
    }
    foreach ($t in $todo) {
        $w = $null
        try { $w = Invoke-Command -ComputerName $t.Name -ConfigurationName 'Microsoft.PowerShell' -SessionOption $so -ScriptBlock $Script:WriteSb -ArgumentList @($t.Mode, $t.Val) -ErrorAction Stop }
        catch { $t.Row.Result = 'FAILED'; $t.Row.Detail = ([string]$_.Exception.Message -replace '\s+', ' '); continue }
        $t.Row.After = $(if ($w.Exists) { Get-Label ([string]$w.Value) } else { '(no value)' })
        if ($w.Ok) {
            if ($Action -eq 'Apply') { $t.Row.Result = 'CHANGED'; $t.Row.Detail = 'value written and read back; restart the PC, then run -Action Check again' }
            else { $t.Row.Result = 'RESTORED'; $t.Row.Detail = 'old value put back; this does not guarantee SAC switches back on' }
        }
        else { $t.Row.Result = 'FAILED'; $t.Row.Detail = $(if ($w.Text) { $w.Text } else { 'the value read back is not what was written' }) }
    }
}

Head 'RESULT'
Say ('  {0} {1} {2} {3} {4} {5}' -f (Pad 'Computer' 14), (Pad 'Build' 12), (Pad 'Before' 16), (Pad 'After' 16), (Pad 'Result' 14), 'Detail') 'DarkCyan'
foreach ($r in $rows) {
    $col = 'Gray'
    if ($r.Result -in 'CHANGED', 'RESTORED', 'ALREADY OFF') { $col = 'Green' }
    elseif ($r.Result -in 'FAILED', 'UNREACHABLE') { $col = 'Red' }
    elseif ($r.Result -in 'WOULD CHANGE') { $col = 'Yellow' }
    elseif ($r.Result -eq 'READ' -and ($r.Before -like '1*' -or $r.Before -like '2*')) { $col = 'Yellow' }
    Say ('  {0} {1} {2} {3} {4} {5}' -f (Pad $r.Computer 14), (Pad $r.Build 12), (Pad $r.Before 16), (Pad $r.After 16), (Pad $r.Result 14), $r.Detail) $col
}
$on = @($rows | Where-Object { $_.Before -like '1*' }).Count
$ev = @($rows | Where-Object { $_.Before -like '2*' }).Count
$off = @($rows | Where-Object { $_.Before -like '0*' }).Count
Say ''
Say ('  Before this run: {0} off, {1} ON, {2} in evaluation (of the PCs that answered and have the value).' -f $off, $on, $ev) 'White'
$bad = @($rows | Where-Object { $_.Result -in 'FAILED', 'UNREACHABLE' }).Count
Say ('  {0} of {1} PC(s) failed or could not be reached.' -f $bad, $rows.Count) 'White'
if ($script:LogOk) { Say ('  Log: {0}' -f $script:LogFile) 'DarkGray' }
if ($bad -gt 0) { exit 1 }
exit 0
