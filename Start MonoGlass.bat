@echo off
rem Opens MonoGlass. If it fails, the error stays visible in this window.
cd /d "%~dp0"
if not exist "MonoGlass.ps1" (
  echo MonoGlass.ps1 was not found. Extract the whole ZIP first, then run this again.
  pause
  exit /b 1
)
title MonoGlass - keep this window open
echo Starting MonoGlass...
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0MonoGlass.ps1"
if errorlevel 1 (
  echo.
  echo MonoGlass stopped with an error. Take a screenshot of this window.
  pause
)
