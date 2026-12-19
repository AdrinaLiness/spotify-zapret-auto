@echo off
rem ================================================================
rem  Proverka obnovleniy PAKETA spotify_zapret_auto s GitHub
rem  Dvoynoy klik: pokazhet tekushchuyu i poslednyuyu versiyu, pri
rem  novoy - ticho obnovit skripty paketa (zapret, sluzhba, hosts,
rem  settings.txt i my_sites.txt NE trogayutsya).
rem  Takzhe proverka idet avtomaticheski pri kazhdom vhode v Windows
rem  (shag [3/3] v run_update.bat).
rem ================================================================
setlocal
net session >nul 2>&1
if %errorlevel%==0 goto :run
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:run
if exist "%~dp0check_self_update.ps1" powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0check_self_update.ps1"
endlocal
