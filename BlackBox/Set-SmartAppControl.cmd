@echo off
setlocal
set "PSE="
if exist "C:\Program Files\PowerShell\7\pwsh.exe" set "PSE=C:\Program Files\PowerShell\7\pwsh.exe"
if not defined PSE if exist "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" set "PSE=C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
if not defined PSE goto _err
"%PSE%" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Set-SmartAppControl.ps1" %*
goto _end
:_err
echo.Error: Neither PowerShell 7 nor PowerShell 5 was found.
:_end
endlocal
:_eof
