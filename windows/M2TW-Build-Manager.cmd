@echo off
rem ===================================================================
rem  M2TW-Build-Manager.cmd - self-elevating launcher for the Windows
rem  build manager GUI (M2TW-Build-Manager.ps1).
rem
rem  Windows-only, no VM/SSH: it just starts the toolless build manager,
rem  which drives pipeline\guest\provision-and-build.ps1 directly on this
rem  machine. Elevation is requested because the build engine installs
rem  prerequisites (Visual Studio etc.) and runs MSBuild.
rem
rem  Usage:
rem    double-click this file
rem    or from a prompt: M2TW-Build-Manager.cmd [-SelfTest]
rem
rem  Opt-in headless game-load smoke tests (console only, no GUI; exit code
rem  0 = pass, 1 = fail, 2 = setup error):
rem    M2TW-Build-Manager.cmd -TestMenu|-TestCampaign|-TestBattle|-TestAll
rem        [-TestGame rex|m2ex|both] [-TestRexDir DIR] [-TestM2exDir DIR]
rem        [-TestMod PATH] [-TestCampaignName NAME] [-TestBattleName NAME]
rem        [-TestTimeoutSec N] [-TestOutDir DIR] [-TestJson]
rem  The tests need Steam running and an installed patched REX/M2EX build and
rem  run only when a -Test* switch is given. See windows\README.md
rem  ("Headless game load tests (opt-in)").
rem ===================================================================
setlocal EnableExtensions

set "SCRIPT=%~dp0M2TW-Build-Manager.ps1"
if not exist "%SCRIPT%" (
    echo [x] M2TW-Build-Manager.ps1 not found next to this launcher.
    echo     Keep the windows\ folder together with pipeline\guest\provision-and-build.ps1.
    pause
    exit /b 2
)

net session >nul 2>&1
if not errorlevel 1 goto :run

echo Requesting administrator privileges...
rem -STA is required for the WinForms GUI thread.
set "PSCMD=-STA -NoProfile -ExecutionPolicy Bypass -File \"%SCRIPT%\""
if not "%~1"=="" set "PSCMD=%PSCMD% %*"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $env:PSCMD"
if errorlevel 1 (
    echo [x] Could not request administrator privileges.
    echo     Right-click this file and choose "Run as administrator".
    pause
)
exit /b

:run
echo Starting the M2TW Build Manager GUI...
powershell -STA -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo.
    echo The M2TW Build Manager exited with code %RC%.
    pause
)
exit /b %RC%
