@echo off
setlocal
cd /d "%~dp0"

if not exist "%~dp0script.ps1" (
  echo ОШИБКА: рядом с этим BAT-файлом не найден script.ps1.
  pause
  exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0script.ps1" %*
set "EXITCODE=%ERRORLEVEL%"

echo.
if not "%EXITCODE%"=="0" echo PowerShell-скрипт завершился с кодом %EXITCODE%.

pause
exit /b %EXITCODE%
