@echo off
rem Build-BlackBox.cmd v0.1 - compiles BlackBox.cs into BlackBox.exe with the C# 5 compiler that ships with Windows.
rem No Visual Studio or SDK needed. ThreatLocker may need to allow csc.exe on this PC for the build.
setlocal
set "CSC=C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" goto _nocsc
if not exist "%~dp0BlackBox.cs" goto _nosrc
if exist "%~dp0BlackBox.exe" copy /y "%~dp0BlackBox.exe" "%~dp0BlackBox.exe.bak" >nul
"%CSC%" /nologo /target:exe /platform:x64 /optimize+ /debug- /warn:4 /out:"%~dp0BlackBox.exe" /reference:System.dll /reference:System.Core.dll /reference:System.ServiceProcess.dll /reference:System.Management.dll "%~dp0BlackBox.cs"
if errorlevel 1 goto _fail
echo.
echo Built: %~dp0BlackBox.exe
"%~dp0BlackBox.exe" /version
dir "%~dp0BlackBox.exe" | C:\Windows\System32\find.exe "BlackBox.exe"
echo.
echo Next: approve this exact file in ThreatLocker, then run Deploy-BlackBox.cmd
goto _end
:_nocsc
echo.Error: %CSC% was not found. Install the .NET Framework 4.8 feature, or tell me and I will switch the build to another compiler.
goto _end
:_nosrc
echo.Error: %~dp0BlackBox.cs was not found.
goto _end
:_fail
echo.
echo The build failed. Copy the error lines above and send them to me; they name the file line number.
:_end
endlocal
:_eof
