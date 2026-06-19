@echo off
title RPA Min - Today
cd /d "%~dp0"
echo ============================================
echo   RPA Min report - TODAY
echo ============================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0rpa-report.ps1" -Mode today
echo.
if errorlevel 1 (
  echo.
  echo *** Something went wrong - read the message above. ***
)
echo.
echo Press any key to close this window...
pause >nul
