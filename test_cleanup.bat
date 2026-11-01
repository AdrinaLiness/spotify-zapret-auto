@echo off
rem ================================================================
rem  TEST CLEANUP - polnyy sbros zapreta dlya chistogo testa
rem  Udalyaet VsE, chto stavila proga:
rem    - sluzhbu zapret (service Windows)
rem    - zadachu planirovshchika SpotifyZapretAutoUpdate
rem    - process winws.exe
rem    - papku ustanovki (put iz settings.txt, naprimer Desktop\Discord)
rem    - sostoyanie v C:\ProgramData\SpotifyZapretAuto (versiya + log)
rem  Posle etogo: dvoynoy klik po install_zapret.bat = chistyy test
rem  "odna knopka". Papku paketa (gde lezhat eti skripty) ne trezaet.
rem  Versiya paketa: 1.5
rem ================================================================
setlocal enableextensions

net session >nul 2>&1
if %errorlevel%==0 goto :admin
echo Trebuyutsya prava administratora, otkryvayu okno s POVYSHENIEM...
echo (podtverdi zapros Windows - "Da")
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b

:admin
echo ===== Chistka zapreta dlya chistogo testa =====
echo.

rem --- 1. sluzhba zapret ---
sc stop zapret >nul 2>&1
sc delete zapret >nul 2>&1
echo [1/5] Sluzhba zapret udalena (esli byla).

rem --- 2. zadacha avtoobnovleniya ---
schtasks /Delete /F /TN "SpotifyZapretAutoUpdate" >nul 2>&1
schtasks /Delete /F /TN "SpotifyHostsAutoUpdate" >nul 2>&1
echo [2/5] Zadacha planirovshchika udalena (esli byla).

rem --- 3. process winws ---
taskkill /F /IM winws.exe >nul 2>&1
echo [3/5] winws.exe zakryt (esli rabotal).
timeout /t 1 /nobreak >nul 2>&1

rem --- 4. papka ustanovki (put berem iz settings.txt ryadom) ---
set "PKGDIR=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$pkg='%PKGDIR%'; $s=Join-Path $pkg 'settings.txt'; $done=$false; if(Test-Path -LiteralPath $s){ $p=@(Get-Content -LiteralPath $s | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })[0]; if($p){ $p=[Environment]::ExpandEnvironmentVariables($p).Trim().Trim([char]34).Trim(); $p=$p.TrimEnd('\'); if($p -and (Test-Path -LiteralPath $p) -and ($p.TrimEnd('\') -ne $pkg.TrimEnd('\'))){ Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue; $done=-not (Test-Path -LiteralPath $p); if($done){Write-Host ('[4/5] Papka ustanovki udalena: ' + $p)}else{Write-Host ('[4/5] Ne udalos udalit papku (fayly zanyaty?): ' + $p)} } } }; if(-not $done){ if(-not (Test-Path -LiteralPath $s)){Write-Host '[4/5] settings.txt ne nayden - papku ustanovki ne chistil'}else{Write-Host '[4/5] Papka ustanovki ne ukazana, ne suschestvuet ili sovpadaet s papkoy paketa - propusk'} }"

rem --- 5. sostoyanie i logi ---
rd /s /q "%ProgramData%\SpotifyZapretAuto" >nul 2>&1
echo [5/5] Sostoyanie (ProgramData\SpotifyZapretAuto) udaleno.

echo.
echo ===== CHISTO. Teper dvoynoy klik po install_zapret.bat =====
echo i smotri v okne po shagam: papka - skachka - spiski - zadacha -
echo sluzhba (podboro varianta) - GOTOVO. Zatem Discord/YouTube/Spotify/X.
echo.
pause
endlocal
exit /b
