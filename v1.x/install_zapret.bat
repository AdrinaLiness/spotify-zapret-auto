@echo off
rem ================================================================
rem  INSTALL ZAPRET - ustanovka "v odin klik"
rem  Dvoynoy klik -> sam zaprosit prava administratora, skachaet
rem  posledniy release zapret s GitHub (Flowseal) i postavit ego
rem  v papku, ukazannuyu v settings.txt (ryadom s etim failom).
rem  Potom: skripty avtoobnovleniya + zadacha planirovshchika +
rem  spiski saytov + hosts Spotify + SLUZHBA cherez RODNOY service.bat
rem  (12 Run Tests -> 1 -> 1: zapret sam testiruet vse konfigi, vybiraet
rem  Best config, potom 1 Install Service i nomer; bez okna, s Windows).
rem
rem  KAK POLZOVATSYA:
rem    1. Vpishi papku ustanovki v settings.txt (odnoy strokoy),
rem       primer:  C:\Users\Admin\Desktop\Discord
rem       (esli ne vpisat - postavit v %USERPROFILE%\Desktop\Discord)
rem    2. Dvoynoy klik po install_zapret.bat -> podtverdi Zapros
rem       Windows -> zhdii, vse sdelalos samo.
rem  Nuzhen internet. Versiya paketa: 2.0
rem ================================================================
setlocal enableextensions

net session >nul 2>&1
if %errorlevel%==0 goto :admin
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
echo (podtverdi zapros Windows - "Da")
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b

:admin
rem --- 1. ishem install_zapret.ps1 ryadom s soboy ---
set "PS1=%~dp0install_zapret.ps1"
if exist "%PS1%" goto :run

rem --- 2. net ps1 (perali tolko bat + settings) - skachivaem paket s GitHub ---
echo install_zapret.ps1 ne nayden ryadom - skachivayu paket skriptov s GitHub...
set "PKGZIP=%TEMP%\spotify_zapret_auto_pkg.zip"
set "PKGDIR=%TEMP%\zapret_installer_pkg"
if exist "%PKGZIP%" del /q "%PKGZIP%" >nul 2>&1
if exist "%PKGDIR%" rmdir /s /q "%PKGDIR%" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri 'https://github.com/AdrinaLiness/spotify-zapret-auto/releases/latest/download/spotify_zapret_auto.zip' -OutFile (Join-Path $env:TEMP 'spotify_zapret_auto_pkg.zip') -UseBasicParsing"
if not exist "%PKGZIP%" powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri 'https://codeload.github.com/AdrinaLiness/spotify-zapret-auto/zip/refs/heads/main' -OutFile (Join-Path $env:TEMP 'spotify_zapret_auto_pkg.zip') -UseBasicParsing"
if not exist "%PKGZIP%" goto :nofetch
powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -Force -LiteralPath (Join-Path $env:TEMP 'spotify_zapret_auto_pkg.zip') -DestinationPath (Join-Path $env:TEMP 'zapret_installer_pkg')"
if exist "%PKGDIR%\install_zapret.ps1" set "PS1=%PKGDIR%\install_zapret.ps1"
if not exist "%PS1%" for /f "delims=" %%D in ('dir /b /ad "%PKGDIR%" 2^>nul') do if exist "%PKGDIR%\%%D\install_zapret.ps1" set "PS1=%PKGDIR%\%%D\install_zapret.ps1"
if not exist "%PS1%" goto :nofetch
echo Paket skriptov poluchen.

:run
echo.
echo ===== Ustanovka zapreta, ne zakryvay eto okno... =====
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Root "%~dp0."
if errorlevel 1 pause
endlocal
exit /b

:nofetch
echo.
echo [FAIL] Ne udalos skachat paket skriptov s GitHub.
echo        Prover internet (ili peredavay VSE faily papki polnostyu,
echo        a ne tolko install_zapret.bat) i zapusti snova.
echo.
pause
exit /b 1
