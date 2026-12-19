# ============================================================
#  install_zapret.ps1 - установка запрета "в один клик"
#  Вызывается install_zapret.bat (двойной клик). Что делает:
#   1) берёт папку установки из settings.txt (рядом с bat-ником);
#      если путь не указан - C:\Users\Admin\Desktop\Discord,
#      если и её нет - Discord на рабочем столе текущего
#      пользователя; папка создаётся автоматически;
#   2) если запрета в папке ещё нет - скачивает ПОСЛЕДНИЙ релиз
#      Flowseal/zapret-discord-youtube с GitHub и распаковывает
#      в эту папку;
#   3) копирует скрипты автообновления в <zapret>\_spotify_auto
#      и создаёт задачу SpotifyZapretAutoUpdate (при входе
#      в Windows: обновление запрета + hosts Spotify + списки);
#   4) прописывает домены (Spotify + сайты из my_sites.txt) в
#      lists\list-general-user.txt и обновляет hosts Spotify;
#   5) службу ставит САМ ЗАПРЕТ: прога запускает родной service.bat и
#      нажимает 12 (Run Tests) -> 1 (Standard tests) -> 1 (All configs)
#      - запрет сам тестирует все конфиги и сам пишет "Best config",
#      потом нажимается 1 (Install Service) и номер выбранного
#      запретом варианта. Служба стартует с Windows, без окна.
#      Прогино дело - только: скачать/обновить запрет + hosts Spotify
#      + list-general. Не вышло автоматически - service.bat откроется
#      окном, доделай руками (12 -> 1 -> 1, потом 1 и номер).
#  Версия пакета: 1.7
# ============================================================
param([string]$Root = '', [switch]$NoStart)

$ErrorActionPreference = 'Stop'

# --- права администратора ---
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'НЕТ ПРАВ АДМИНИСТРАТОРА. Запусти install_zapret.bat ещё раз и подтверди запрос Windows.' -ForegroundColor Red
    $null = Read-Host 'Enter - выход'
    exit 1
}

if (-not $Root) { $Root = $PSScriptRoot }
# чистим Root от мусора (кавычки/переносы - бывают от хвостового \\ в bat-никах)
$Root = ($Root -replace '[\r\n\"]', '').Trim()
if ($Root.Length -gt 3) { $Root = $Root.TrimEnd('\\') }
if (-not $Root) { $Root = $PSScriptRoot }
$SettingsFile = Join-Path $Root 'settings.txt'

$RepoApi    = 'https://api.github.com/repos/Flowseal/zapret-discord-youtube/releases/latest'
$RepoLatest = 'https://github.com/Flowseal/zapret-discord-youtube/releases/latest'
$RepoName   = 'Flowseal/zapret-discord-youtube'
$UA         = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
$StateDir   = Join-Path $env:ProgramData 'SpotifyZapretAuto'

function Get-NormalTag([string]$t) { return $t.Trim().TrimStart('v') }

function Test-ZapretDir([string]$p) {
    if (-not ($p -and (Test-Path -LiteralPath $p -PathType Container))) { return $false }
    if (Test-Path -LiteralPath (Join-Path $p 'service.bat')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $p 'bin\winws.exe')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $p 'lists\list-general.txt')) { return $true }
    $gb = Get-ChildItem -LiteralPath $p -Filter 'general*.bat' -File -ErrorAction SilentlyContinue
    return ($gb.Count -gt 0)
}

function Read-SettingsPath([string]$file) {
    # Первый путь из settings.txt (строки с # - комментарии)
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        $t = $line.Trim()
        if ($t -and -not $t.StartsWith('#')) { return $t.Trim('"') }
    }
    return $null
}

function Save-SettingsPath([string]$file, [string]$pathValue) {
    # Переписываем settings.txt: шапка (комментарии) + путь одной строкой
    try {
        $head = @()
        if (Test-Path -LiteralPath $file) {
            $head = @([IO.File]::ReadAllLines($file) | Where-Object { $_.Trim() -eq '' -or $_.TrimStart().StartsWith('#') })
        } else {
            $head = @('# Путь к папке запрета (zapret-discord-youtube). Менять можно вручную или через change_folder.bat.')
        }
        [IO.File]::WriteAllLines($file, ($head + $pathValue))
    } catch { }
}

function Get-LatestRelease {
    # 1) обычный GitHub API
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $rel = Invoke-RestMethod -Uri $RepoApi -Headers @{ 'User-Agent' = $UA } -TimeoutSec 20
        $asset = $rel.assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
        if ($rel.tag_name -and $asset) {
            return @{ Tag = [string]$rel.tag_name; Url = [string]$asset.browser_download_url }
        }
    } catch { }
    # 2) запасной способ: куда редиректит releases/latest -> /releases/tag/1.10.4
    try {
        $req = [Net.HttpWebRequest]::Create($RepoLatest)
        $req.AllowAutoRedirect = $false
        $req.UserAgent = $UA
        $req.Timeout   = 20000
        $resp = $req.GetResponse()
        $loc  = $resp.Headers['Location']
        $resp.Close()
        if ($loc -match '/releases/tag/(.+?)/?$') {
            $tag = $Matches[1]
            $url = 'https://github.com/' + $RepoName + '/releases/download/' + $tag + '/zapret-discord-youtube-' + (Get-NormalTag $tag) + '.zip'
            return @{ Tag = $tag; Url = $url }
        }
    } catch { }
    return $null
}

function Stop-ForeignWinws([string]$keepDir) {
    # Закрывает winws.exe из ДРУГИХ папок (иначе два winws конфликтуют
    # за WinDivert). Возвращает число закрытых.
    $keep   = $keepDir.TrimEnd('\') + '\'
    $killed = 0
    $procs  = Get-Process -Name 'winws' -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        $exe = $p.Path
        if (-not $exe) {
            try {
                $cim = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + $p.Id) -ErrorAction Stop
                $exe = $cim.ExecutablePath
            } catch { }
        }
        if ($exe -and (-not $exe.StartsWith($keep, [StringComparison]::OrdinalIgnoreCase))) {
            try {
                Stop-Process -Id $p.Id -Force -ErrorAction Stop
                $killed++
            } catch { }
        }
    }
    return $killed
}

Write-Host '====== УСТАНОВКА ЗАПРЕТА (zapret-discord-youtube) ======' -ForegroundColor Cyan

# ================= 1. ПАПКА УСТАНОВКИ =================

$fromSettings = Read-SettingsPath $SettingsFile
if ($fromSettings) {
    $fromSettings = [Environment]::ExpandEnvironmentVariables($fromSettings).Trim().Trim('"')
    if ($fromSettings.EndsWith('\')) { $fromSettings = $fromSettings.TrimEnd('\') }
}

$ZapretDir = $null
if ($fromSettings) {
    $parent = $null
    try { $parent = Split-Path -Parent $fromSettings } catch { }
    if ((Test-Path -LiteralPath $fromSettings -PathType Container) -or ($parent -and (Test-Path -LiteralPath $parent -PathType Container))) {
        $ZapretDir = $fromSettings
    } else {
        Write-Host ('В settings.txt указана папка "' + $fromSettings + '", но диска/пользователя с таким путём на этом ПК нет.') -ForegroundColor Yellow
        Write-Host 'Ставлю в папку Discord на рабочем столе текущего пользователя.' -ForegroundColor Yellow
    }
}
if (-not $ZapretDir) {
    $ZapretDir = Join-Path $env:USERPROFILE 'Desktop\Discord'
}
Write-Host ('Папка установки: ' + $ZapretDir)

try {
    if (-not (Test-Path -LiteralPath $ZapretDir -PathType Container)) {
        New-Item -ItemType Directory -Path $ZapretDir -Force | Out-Null
    }
} catch {
    Write-Host ('ОШИБКА: не удалось создать папку: ' + $_.Exception.Message) -ForegroundColor Red
    $null = Read-Host 'Enter - выход'
    exit 1
}

# запоминаем папку в settings.txt (рядом с установщиком)
$alreadyInSettings = ($fromSettings -and ($fromSettings.TrimEnd('\').ToLower() -eq $ZapretDir.TrimEnd('\').ToLower()))
if (-not $alreadyInSettings) { Save-SettingsPath $SettingsFile $ZapretDir }

# ================= 2. САМ ЗАПРЕТ =================

$needDownload = -not (Test-ZapretDir $ZapretDir)
$tag = $null

if ($needDownload) {
    Write-Host 'Скачиваю последний релиз Flowseal/zapret-discord-youtube с GitHub...'
    $info = Get-LatestRelease
    if (-not $info) {
        Write-Host 'Жду 15 сек и пробую ещё раз (сеть могла не подняться)...' -ForegroundColor DarkYellow
        Start-Sleep -Seconds 15
        $info = Get-LatestRelease
    }
    if (-not $info) {
        Write-Host 'ОШИБКА: GitHub недоступен. Проверь интернет и запусти install_zapret.bat ещё раз.' -ForegroundColor Red
        $null = Read-Host 'Enter - выход'
        exit 1
    }
    $tag = $info.Tag
    $ver    = Get-NormalTag $tag
    $tmpZip = Join-Path $env:TEMP ('zapret_install_' + $ver + '.zip')
    $tmpDir = Join-Path $env:TEMP ('zapret_install_' + $ver)
    $src    = $null
    try {
        Write-Host ('Скачиваю: ' + $info.Url)
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $info.Url -OutFile $tmpZip -UseBasicParsing -TimeoutSec 300 -Headers @{ 'User-Agent' = $UA }
        $len = (Get-Item -LiteralPath $tmpZip).Length
        if ($len -lt 500000) { throw ('скачанный файл слишком мал: ' + $len + ' байт') }
        Write-Host ('Скачано ' + [math]::Round($len / 1MB, 1) + ' МБ. Распаковываю...')
        if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        Expand-Archive -LiteralPath $tmpZip -DestinationPath $tmpDir -Force
        $items = Get-ChildItem -LiteralPath $tmpDir -Force
        $src = $tmpDir
        if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }
    } catch {
        Write-Host ('ОШИБКА скачивания/распаковки: ' + $_.Exception.Message) -ForegroundColor Red
        Write-Host 'Проверь интернет и запусти install_zapret.bat ещё раз.' -ForegroundColor Red
        Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        $null = Read-Host 'Enter - выход'
        exit 1
    }

    # --- останавливаем winws из других папок (конфликт WinDivert) ---
    $killed = Stop-ForeignWinws $ZapretDir
    if ($killed -gt 0) {
        Write-Host ('Закрыт winws.exe из другой папки (экземпляров: ' + $killed + ').') -ForegroundColor DarkYellow
    }

    Write-Host ('Распаковываю запрет в ' + $ZapretDir + ' ...')
    $rc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\robocopy.exe') `
            -ArgumentList @(('"' + $src + '"'), ('"' + $ZapretDir + '"'), '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP') `
            -Wait -PassThru -WindowStyle Hidden
    Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    if ($rc.ExitCode -ge 8) {
        Write-Host ('ОШИБКА: robocopy завершился с кодом ' + $rc.ExitCode + ' - файлы не скопированы.') -ForegroundColor Red
        $null = Read-Host 'Enter - выход'
        exit 1
    }
    if (-not (Test-Path -LiteralPath (Join-Path $ZapretDir 'bin\winws.exe'))) {
        Write-Host 'ОШИБКА: в релизе не нашлось bin\winws.exe - структура zip изменилась?' -ForegroundColor Red
        $null = Read-Host 'Enter - выход'
        exit 1
    }
    Write-Host ('Запрет ' + $tag + ' установлен.') -ForegroundColor Green

    # --- состояние версии: чтобы автообновление знало, что стоит последняя ---
    try {
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
        Set-Content -LiteralPath (Join-Path $StateDir 'zapret_version.txt') -Value $tag -Encoding ASCII
    } catch { }
} else {
    Write-Host 'Запрет уже установлен в эту папку - скачивание не нужно.' -ForegroundColor Green
}

# ================= 3. СКРИПТЫ АВТООБНОВЛЕНИЯ =================

$SrcDir = $null
foreach ($cand in @($PSScriptRoot, $Root)) {
    if ($cand -and (Test-Path -LiteralPath (Join-Path $cand 'update_zapret.ps1'))) { $SrcDir = $cand; break }
}
if (-not $SrcDir) {
    Write-Host 'ОШИБКА: рядом нет update_zapret.ps1 (файлы пакета неполные).' -ForegroundColor Red
    Write-Host 'Скачай ПОЛНЫЙ архив spotify_zapret_auto.zip и запусти install_zapret.bat из него.' -ForegroundColor Red
    $null = Read-Host 'Enter - выход'
    exit 1
}

$Dest = Join-Path $ZapretDir '_spotify_auto'
if (-not (Test-Path -LiteralPath $Dest)) { New-Item -ItemType Directory -Path $Dest -Force | Out-Null }
foreach ($f in @('update_zapret.ps1','update_spotify_hosts.ps1','run_update.bat','set_folder.ps1',
                 'change_folder.bat','force_update.bat','remove_auto_update.bat','README.txt')) {
    $from = Join-Path $SrcDir $f
    if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination (Join-Path $Dest $f) -Force }
}
if (-not (Test-Path -LiteralPath (Join-Path $Dest 'my_sites.txt'))) {
    $from = Join-Path $SrcDir 'my_sites.txt'
    if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination (Join-Path $Dest 'my_sites.txt') }
}
# settings.txt в _spotify_auto: путь = установленная папка (перезаписываем,
# чтобы автообновление работало именно с ней)
try {
    [IO.File]::WriteAllLines((Join-Path $Dest 'settings.txt'), @(
        '# Путь к папке запрета (zapret-discord-youtube). Менять можно вручную или через change_folder.bat.',
        $ZapretDir))
} catch { }
Write-Host ('Скрипты автообновления установлены: ' + $Dest)

# ================= 4. ЗАДАЧА ПЛАНИРОВЩИКА =================

# Удаляем старые задачи (наши прежние имена)
foreach ($oldTask in @('SpotifyHostsAutoUpdate', 'SpotifyZapretAutoUpdate')) {
    try {
        Unregister-ScheduledTask -TaskName $oldTask -Confirm:$false -ErrorAction Stop
    } catch { }
}
# Создаём задачу cmdlet-ом (без проблем с кавычками в путях);
# при неудаче - fallback на schtasks через временный .cmd
$taskOk = $false
try {
    $action    = New-ScheduledTaskAction -Execute (Join-Path $Dest 'run_update.bat') -Argument 'silent'
    $trigger   = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -RunLevel Highest
    Register-ScheduledTask -TaskName 'SpotifyZapretAutoUpdate' -Action $action -Trigger $trigger -Principal $principal -Force -ErrorAction Stop | Out-Null
    $taskOk = $true
} catch {
    try {
        $cmdFile = Join-Path $env:TEMP 'zapret_make_task.cmd'
        $line1 = '@echo off'
        $line2 = 'schtasks /Create /F /TN "SpotifyZapretAutoUpdate" /TR "\"' + (Join-Path $Dest 'run_update.bat') + '\" silent" /SC ONLOGON /RL HIGHEST'
        [IO.File]::WriteAllLines($cmdFile, @($line1, $line2), [Text.Encoding]::ASCII)
        & $env:ComSpec /d /c ('"' + $cmdFile + '"') | Out-Null
        $taskOk = ($LASTEXITCODE -eq 0)
        Remove-Item -LiteralPath $cmdFile -Force -ErrorAction SilentlyContinue
    } catch { }
}
if ($taskOk) {
    Write-Host 'Задача "SpotifyZapretAutoUpdate" создана (при каждом входе в Windows: обновление запрета + hosts Spotify + списки).' -ForegroundColor Green
} else {
    Write-Host 'Не удалось создать задачу в планировщике - автообновление не включено (запрет работать будет).' -ForegroundColor Yellow
    Write-Host 'Включить вручную: install_auto_update.bat из папки _spotify_auto.' -ForegroundColor Yellow
}

# ================= 5. ПЕРВЫЙ ЗАПУСК: СПИСКИ + HOSTS =================

Write-Host 'Прописываю домены (Spotify + сайты из my_sites.txt) и обновляю hosts Spotify...'
& $env:ComSpec /d /c call ('"' + (Join-Path $Dest 'run_update.bat') + '"') silent | Out-Null

# ================= 6. СЛУЖБА - СТАВИТ САМ ЗАПРЕТ (service.bat) =================
# Прога НЕ выбирает варианты сама: она нажимает в родном service.bat
# 12 (Run Tests) -> 1 (Standard tests) -> 1 (All configs), запрет сам
# тестирует все конфиги и пишет Best config, потом нажимается
# 1 (Install Service) и номер выбранного запретом варианта.
# hosts Spotify + list-general уже обновлены выше - это и есть
# вся работа проги.

if (-not $NoStart) {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -ne 'Running') {
            try { Start-Service -Name 'zapret' -ErrorAction Stop } catch { }
            Start-Sleep -Seconds 3
        }
        Write-Host 'Служба zapret уже установлена (её ставил сам запрет) - ok.' -ForegroundColor Green
    } else {
        # WinDivert держит только один экземпляр - закрываем все winws
        Get-Process -Name 'winws' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        $auto = Join-Path $SrcDir 'service_tests_auto.ps1'
        if (Test-Path -LiteralPath $auto) {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $auto -ZapretDir $ZapretDir
            if ($LASTEXITCODE -eq 2) {
                Write-Host 'Доделай в открывшемся окне service.bat руками: 12 -> 1 -> 1, потом 1 и номер варианта.' -ForegroundColor Yellow
            }
        } else {
            Write-Host 'service_tests_auto.ps1 не найден - открываю service.bat, поставь службу руками (1 и номер).' -ForegroundColor Yellow
            Start-Process -FilePath $env:ComSpec -ArgumentList @('/d', '/k', 'service.bat') -WorkingDirectory $ZapretDir
        }
    }
}

# ================= ИТОГ =================

Write-Host ''
Write-Host '================= ГОТОВО =================' -ForegroundColor Cyan
Write-Host ('Папка запрета:      ' + $ZapretDir)
Write-Host ('Скрипты/настройки:  ' + $Dest)
Write-Host ('Свои сайты:         ' + (Join-Path $Dest 'my_sites.txt') + ' (блокнотом)')
Write-Host ('Сменить папку:      change_folder.bat')
Write-Host ('Обновить сейчас:    force_update.bat')
Write-Host ('Убрать автозапуск:  remove_auto_update.bat')
Write-Host ('Лог:                ' + (Join-Path $StateDir 'zapret_update.log'))
Write-Host 'Проверь Discord/Spotify/YouTube/TikTok - если что-то не открылось,'
Write-Host 'запусти service.bat в папке запрета: 12 (Run Tests) -> 1 -> 1 - запрет'
Write-Host 'сам заново выберет Best config, или 1 (Install Service) и номер руками.'
Write-Host ''
$null = Read-Host 'Enter - выход'
exit 0
