@echo off
rem ================================================================
rem  Choose the zapret folder (writes/updates settings.txt)
rem  Run any time you moved the zapret folder. Requires admin.
rem ================================================================
net session >nul 2>&1
if %errorlevel%==0 goto :admin
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:admin
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0set_folder.ps1"
