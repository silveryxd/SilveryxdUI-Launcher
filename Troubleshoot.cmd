@echo off
setlocal
title SilveryxdUI Launcher
set ERRFILE=%~dp0last-error.txt
if exist "%ERRFILE%" del "%ERRFILE%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0Launcher.ps1"
if exist "%ERRFILE%" (
    title SilveryxdUI Launcher - error
    type "%ERRFILE%"
    pause
)
endlocal
