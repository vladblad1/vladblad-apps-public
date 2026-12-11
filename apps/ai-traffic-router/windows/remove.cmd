@echo off
chcp 65001 >nul
set "T=%TEMP%\ai-traffic-router-remove"
rmdir /s /q "%T%" 2>nul
mkdir "%T%"
if exist "%~dp0setup.ps1" copy /y "%~dp0*.ps1" "%T%\" >nul
if exist "%~dp0program\setup.ps1" copy /y "%~dp0program\*.ps1" "%T%\" >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%T%\setup.ps1" -Stage remove
pause
