@echo off
setlocal EnableExtensions
set "SCRIPT=%~dp0provision-and-build.ps1"
if not exist "%SCRIPT%" (
    echo [x] provision-and-build.ps1 not found next to this launcher.
    pause
    exit /b 2
)

net session >nul 2>&1
if errorlevel 1 (
    echo Requesting administrator privileges...
    set "PSCMD=-NoProfile -ExecutionPolicy Bypass -File \"%SCRIPT%\" %*"
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $env:PSCMD"
    exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
set "RC=%ERRORLEVEL%"
echo.
echo Exit code: %RC%
pause
exit /b %RC%
