@echo off
setlocal
cd /d "%~dp0"

if not exist "%~dp0script.ps1" (
  echo ERROR: script.ps1 was not found.
  pause
  exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0script.ps1" %*
set "EXITCODE=%ERRORLEVEL%"

echo.
if not "%EXITCODE%"=="0" echo PowerShell exited with code %EXITCODE%.

pause
exit /b %EXITCODE%
