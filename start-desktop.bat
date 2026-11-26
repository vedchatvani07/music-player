@echo off
title Melo Music Desktop
echo ========================================================
echo               MELO MUSIC DESKTOP LAUNCHER               
echo ========================================================
echo.
cd /d "%~dp0"

echo Ensuring port 1420 is available...
for /f "tokens=5" %%a in ('netstat -aon ^| findstr :1420 ^| findstr LISTENING') do taskkill /F /PID %%a >nul 2>&1

echo Checking Melo backend API...
netstat -aon | findstr :3001 | findstr LISTENING >nul 2>&1
if %ERRORLEVEL% NEQ 0 (
    echo Starting Melo backend API on port 3001...
    start /min "Melo Backend API" cmd /c "npm --workspace=apps/api run start:dev"
)

echo Starting dev server and native desktop window...
call npm --workspace=apps/desktop run tauri dev
if %ERRORLEVEL% NEQ 0 (
    echo.
    echo An error occurred while launching. Press any key to exit.
    pause >nul
)
