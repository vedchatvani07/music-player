@echo off
title MELO Music Desktop
echo ========================================================
echo               MELO MUSIC DESKTOP LAUNCHER               
echo ========================================================
echo.
cd /d "%~dp0"

echo Ensuring port 1420 is available...
for /f "tokens=5" %%a in ('netstat -aon ^| findstr :1420 ^| findstr LISTENING') do taskkill /F /PID %%a >nul 2>&1

echo Starting MELO desktop application...
call npm --workspace=apps/desktop run tauri dev
if %ERRORLEVEL% NEQ 0 (
    echo.
    echo An error occurred while launching. Press any key to exit.
    pause >nul
)
