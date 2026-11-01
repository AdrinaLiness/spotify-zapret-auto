@echo off
rem ================================================================
rem  Installs a scheduled task: zapret + spotify auto-update at logon
rem  Run once (double-click). Requires administrator rights.
rem  Scripts are copied into the zapret folder:
rem    C:\Users\Admin\Desktop\Discord\_spotify_auto
rem  Replaces the old task "SpotifyHostsAutoUpdate" if it exists.
rem ================================================================
setlocal
net session >nul 2>&1
if %errorlevel%==0 goto :admin
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:admin
set "ZAPRET_DIR=C:\Users\Admin\Desktop\Discord"
if not exist "%ZAPRET_DIR%" set "ZAPRET_DIR=%USERPROFILE%\Desktop\Discord"
if not exist "%ZAPRET_DIR%" goto :nodir
set "DEST=%ZAPRET_DIR%\_spotify_auto"
if not exist "%DEST%" mkdir "%DEST%"
copy /Y "%~dp0update_zapret.ps1" "%DEST%\" >nul
copy /Y "%~dp0update_spotify_hosts.ps1" "%DEST%\" >nul
copy /Y "%~dp0run_update.bat" "%DEST%\" >nul
rem my_sites.txt: do NOT overwrite if user already edited it there
if not exist "%DEST%\my_sites.txt" copy /Y "%~dp0my_sites.txt" "%DEST%\" >nul
schtasks /Delete /TN "SpotifyHostsAutoUpdate" /F >nul 2>&1
schtasks /Delete /TN "SpotifyZapretAutoUpdate" /F >nul 2>&1
schtasks /Create /F /TN "SpotifyZapretAutoUpdate" /TR "\"%DEST%\run_update.bat\" silent" /SC ONLOGON /RL HIGHEST
if not %errorlevel%==0 goto :fail
echo.
echo [OK] Zadacha "SpotifyZapretAutoUpdate" sozdana.
echo      Papka skriptov: %DEST%
echo.
echo      Pri kazhdom vhode v Windows avtomaticheski:
echo        1. Proveryaetsya obnovlenie zapret na GitHub (Flowseal).
echo           Est novaya versiya - skachaet i zamenit faily sam,
echo           zapret perezapustitsya (sluzhba ili winws.exe).
echo        2. Obnovlyayutsya IP v hosts dlya Spotify.
echo        3. Dopolnyayutsya domeny v list-general.txt:
echo           Spotify (oblozhki) + dop. sayty iz my_sites.txt
echo           (X/Twitter, Instagram i drugie).
echo.
echo      Svoi sayty: %DEST%\my_sites.txt (bloknotom, 1 domen = 1 stroka)
echo      Udality avtopusk: remove_auto_update.bat
echo.
echo ===== Pervyy zapusk (proverka i fix pryamo seychas) =====
call "%DEST%\run_update.bat"
echo.
echo Gotovo. Log: %ProgramData%\SpotifyZapretAuto\zapret_update.log
echo Ne zabud perezapustit zapret (general.bat), chtoby on prochel spisok.
pause
exit /b
:nodir
echo.
echo [FAIL] Papka zapreta ne naydena: C:\Users\Admin\Desktop\Discord
echo        Prover, chto papka sushchestvuet, i zapusti snova.
echo.
pause
exit /b 1
:fail
echo.
echo [FAIL] Ne udalos sozdat zadachu v planirovshchike.
echo        Zapusti etot fail ot imeni administratora.
echo.
pause
