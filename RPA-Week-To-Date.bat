@echo off
title RPA Min - Week To Date
cd /d "%~dp0"
echo ============================================
echo   RPA Min report - WEEK TO DATE (Mon-today)
echo ============================================
echo   Note: this scrapes each day separately and
echo   can take ~4 minutes PER day. Please be patient.
echo ============================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0rpa-report.ps1" -Mode week
echo.
if errorlevel 1 (
  echo.
  echo *** Something went wrong - read the message above. ***
)
echo.
echo Press any key to close this window...
pause >nul
