@echo off
setlocal EnableExtensions
title REX/M2EX pipeline - one-time SSH bootstrap
echo ======================================================
echo  REX/M2EX build pipeline - one-time SSH bootstrap
echo ======================================================
echo.
echo This installs OpenSSH Server in this Windows VM and adds the
echo pipeline public key. Windows will ask for administrator approval
echo (UAC). No account details are collected or transmitted.
echo.
set "SCRIPT=%~dp0bootstrap-ssh.ps1"
if not exist "%SCRIPT%" (
  echo ERROR: bootstrap-ssh.ps1 not found next to this file.
  pause
  exit /b 1
)
echo Starting the bootstrap (a UAC prompt may appear)...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (
  echo The bootstrap could not start elevated PowerShell (exit %RC%).
  echo Right-click this file and choose "Run as administrator".
  pause
  exit /b %RC%
)
echo An elevated PowerShell window should now be running the bootstrap.
echo Watch that window for "SSH READY" and leave it open.
echo.
pause
exit /b 0
