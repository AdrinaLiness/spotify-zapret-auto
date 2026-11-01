@echo off
rem ================================================================
rem  Removes the scheduled task (auto-update off)
rem ================================================================
net session >nul 2>&1
if %errorlevel%==0 goto :admin
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:admin
schtasks /Delete /TN "SpotifyZapretAutoUpdate" /F >nul 2>&1
schtasks /Delete /TN "SpotifyHostsAutoUpdate" /F >nul 2>&1
echo [OK] Zadachi avtopuska udaleny.
echo      Skripty ostalis v papke zapreta (_spotify_auto) - mozhno udalit.
echo      Hosts i list-general.txt izmeneny ostalis kak est.
pause
