@echo off
setlocal
title Darner Manager
set "SCRIPT_DIR=%~dp0"
set "ACTION=%~1"

if "%ACTION%"=="" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%setup-darner.ps1" -Action menu -PauseOnExit
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%setup-darner.ps1" %*
)

set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo.
    echo Darner Manager exited with error code %RC%.
    pause
)
exit /b %RC%
