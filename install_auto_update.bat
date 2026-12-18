@echo off
rem ================================================================
rem  Installs a scheduled task: zapret + spotify auto-update at logon
rem  Run once (double-click). Requires administrator rights.
rem  The zapret folder is taken from settings.txt, otherwise found
rem  automatically, otherwise you TYPE it here.
rem  Scripts are copied into the zapret folder: <zapret>\_spotify_auto
rem  Replaces old scheduled tasks.
rem  Package version: 2.0
rem ================================================================
setlocal
net session >nul 2>&1
if %errorlevel%==0 goto :admin
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:admin
rem --- find the zapret folder: settings.txt -> defaults -> ask ---
set "ZAPRET_DIR="
if exist "%~dp0settings.txt" (
    for /f "usebackq eol=# delims=" %%I in ("%~dp0settings.txt") do (
        if not defined ZAPRET_DIR set "ZAPRET_DIR=%%I"
    )
)
if defined ZAPRET_DIR set "ZAPRET_DIR=%ZAPRET_DIR:"=%"
if defined ZAPRET_DIR if not exist "%ZAPRET_DIR%" (
    echo V settings.txt ukazan put, kotorogo net: "%ZAPRET_DIR%" - ignoriruyu.
    set "ZAPRET_DIR="
)
if not defined ZAPRET_DIR if exist "C:\Users\Admin\Desktop\Discord\service.bat" set "ZAPRET_DIR=C:\Users\Admin\Desktop\Discord"
if not defined ZAPRET_DIR if exist "C:\Users\Admin\Desktop\Discord\lists\list-general.txt" set "ZAPRET_DIR=C:\Users\Admin\Desktop\Discord"
if not defined ZAPRET_DIR if exist "%USERPROFILE%\Desktop\Discord\service.bat" set "ZAPRET_DIR=%USERPROFILE%\Desktop\Discord"
if not defined ZAPRET_DIR if exist "%USERPROFILE%\Desktop\Discord\lists\list-general.txt" set "ZAPRET_DIR=%USERPROFILE%\Desktop\Discord"
if not defined ZAPRET_DIR (
    echo.
    echo Papka zapreta ne naydena avtomaticheski.
    echo Podskazka: vnutri papki zapreta lezhat service.bat, general*.bat, bin\winws.exe
    set /p "ZAPRET_DIR=Vvedi POLNY put k papke zapreta (primer: C:\Users\Admin\Desktop\Discord): "
)
if defined ZAPRET_DIR set "ZAPRET_DIR=%ZAPRET_DIR:"=%"
if "%ZAPRET_DIR:~-1%"=="\" set "ZAPRET_DIR=%ZAPRET_DIR:~0,-1%"
if not defined ZAPRET_DIR goto :nodir
if not exist "%ZAPRET_DIR%" goto :nodir
if not exist "%ZAPRET_DIR%\service.bat" if not exist "%ZAPRET_DIR%\lists\list-general.txt" if not exist "%ZAPRET_DIR%\bin\winws.exe" goto :notzapret

set "DEST=%ZAPRET_DIR%\_spotify_auto"
if not exist "%DEST%" mkdir "%DEST%"
copy /Y "%~dp0update_zapret.ps1" "%DEST%\" >nul
copy /Y "%~dp0update_spotify_hosts.ps1" "%DEST%\" >nul
copy /Y "%~dp0run_update.bat" "%DEST%\" >nul
copy /Y "%~dp0set_folder.ps1" "%DEST%\" >nul
copy /Y "%~dp0change_folder.bat" "%DEST%\" >nul
copy /Y "%~dp0force_update.bat" "%DEST%\" >nul
copy /Y "%~dp0check_self_update.ps1" "%DEST%\" >nul
copy /Y "%~dp0check_update.bat" "%DEST%\" >nul
rem settings.txt: do NOT overwrite if it already exists there
if not exist "%DEST%\settings.txt" (
    > "%DEST%\settings.txt" echo # Put k papke zapreta (smenit: change_folder.bat)
    >>"%DEST%\settings.txt" echo %ZAPRET_DIR%
)
rem my_sites.txt: do NOT overwrite if user already edited it there
if not exist "%DEST%\my_sites.txt" copy /Y "%~dp0my_sites.txt" "%DEST%\" >nul
schtasks /Delete /TN "SpotifyHostsAutoUpdate" /F >nul 2>&1
schtasks /Delete /TN "SpotifyZapretAutoUpdate" /F >nul 2>&1
schtasks /Create /F /TN "SpotifyZapretAutoUpdate" /TR "\"%DEST%\run_update.bat\" silent" /SC ONLOGON /RL HIGHEST
if not %errorlevel%==0 goto :fail
echo.
echo [OK] Zadacha "SpotifyZapretAutoUpdate" sozdana.
echo      Papka zapreta:  %ZAPRET_DIR%
echo      Papka skriptov: %DEST%
echo.
echo      Pri kazhdom vhode v Windows avtomaticheski:
echo        1. Proveryaetsya obnovlenie zapret na GitHub (Flowseal).
echo           Est novaya versiya - skachaet, ostanovit zapret, zamenit
echo           faily i zapustit obratno (test service.bat + nuzhny batnik).
echo        2. Obnovlyayutsya IP v hosts dlya Spotify.
echo        3. Dopolnyayutsya domeny v list-general-user.txt:
echo           Spotify (oblozhki) + dop. sayty iz my_sites.txt
echo           (X/Twitter, Instagram i drugie).
echo        4. Proveryaetsya obnovlenie PAKETA na GitHub (AdrinaLiness):
echo           est novaya versiya - obnovit tolko skripty paketa.
echo.
echo      Svoi sayty:       %DEST%\my_sites.txt
echo      Smenit papku:     change_folder.bat (ili pravka settings.txt)
echo      Proverit paket:   check_update.bat
echo      Udality avtopusk: remove_auto_update.bat
echo.
echo ===== Pervyy zapusk (proverka i fix pryamo seychas) =====
call "%DEST%\run_update.bat"
echo.
echo Gotovo. Log: %ProgramData%\SpotifyZapretAuto\zapret_update.log
echo Esli zapret rabotal cherez batnik - perezapusti ego, chtoby on
echo prochel obnovlennyy spisok list-general-user.txt.
pause
exit /b
:nodir
echo.
echo [FAIL] Papka ne sushchestvuet ili put pustoy: "%ZAPRET_DIR%"
echo        Prover put i zapusti snova (ili smeni cherez change_folder.bat).
echo.
pause
exit /b 1
:notzapret
echo.
echo [FAIL] V "%ZAPRET_DIR%" ne vidno zapreta
echo        (net service.bat / lists\list-general.txt / bin\winws.exe).
echo        Prover put i zapusti snova.
echo.
pause
exit /b 1
:fail
echo.
echo [FAIL] Ne udalos sozdat zadachu v planirovshchike.
echo        Zapusti etot fail ot imeni administratora.
echo.
pause
