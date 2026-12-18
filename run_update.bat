@echo off
rem ================================================================
rem  Spotify + Zapret auto-fix - manual launcher
rem  Double-click me. I will ask for administrator rights myself.
rem  Args: silent (from scheduler), force (forced zapret update)
rem ================================================================
setlocal
net session >nul 2>&1
if %errorlevel%==0 goto :run
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
if "%~1"=="" (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
) else (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%~1' -Verb RunAs"
)
exit /b
:run
set "PSARGS="
if /i "%~1"=="silent" set "PSARGS=-Silent"
if /i "%~1"=="force" set "PSARGS=-Silent -Force"
echo === [1/3] Zapret: proverka obnovleniy (GitHub Flowseal)...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0update_zapret.ps1" %PSARGS%
echo === [2/3] Spotify: obnovlenie IP v hosts...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0update_spotify_hosts.ps1" %PSARGS%
echo === [3/3] Paket: proverka obnovleniy (GitHub AdrinaLiness)...
if exist "%~dp0check_self_update.ps1" powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0check_self_update.ps1" %PSARGS%
if /i "%~1"=="silent" exit /b
