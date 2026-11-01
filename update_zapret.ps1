# ============================================================
#  Zapret auto-update (Flowseal/zapret-discord-youtube) 1.3
#  Запускается планировщиком при входе в Windows (или вручную
#  через run_update.bat / force_update.bat).
#  Что делает:
#   1) узнаёт последний релиз на GitHub (API; при лимите - редирект);
#   2) сравнивает с сохранённой версией (%ProgramData%\SpotifyZapretAuto);
#      ПЕРВЫЙ запуск - только сохраняет текущую версию, ничего не качает;
#   3) если вышел новый релиз (-Force - обновить без условия):
#      - СНАЧАЛА скачивает и распаковывает zip во временную папку
#        (запрет всё ещё работает - время простоя минимально);
#      - потом останавливает службу zapret и/или winws.exe -
#        иначе Windows НЕ ДАСТ заменить файлы запущенного запрета;
#      - копирует файлы С ЗАМЕНОЙ (robocopy /E - ничего лишнего
#        не удаляет: твои скрипты и настройки остаются);
#      - запускает zapret обратно (см. "КАК ЗАПУСКАЕТСЯ ОБРАТНО").
#   4) при каждом запуске управляет списками доменов:
#      - Spotify (обложки) и доп. сайты (X/Twitter и др. из my_sites.txt)
#        пишет в lists\list-general-user.txt - официальный пользовательский
#        список: его читают ВСЕ варианты bat-ников и служба, и он НЕ
#        перезаписывается обновлением (файла нет в релизе);
#      - наш старый авто-блок из list-general.txt (v3-v4) переносит туда же.
#  КАК ЗАПУСКАЕТСЯ zapret ПОСЛЕ ОБНОВЛЕНИЯ:
#      - была служба zapret            -> запускается служба;
#      - был winws.exe из bat-ника     -> стандартный тест через
#        "service.bat status_zapret", затем запускается САМЫЙ ПОДХОДЯЩИЙ
#        bat-ник - стратегия определяется по прежним аргументам winws.exe
#        (сравнение сигнатур dpi-desync-параметров и .bin-фейков);
#        bat не найден - winws.exe запускается с прежними аргументами;
#      - zapret не был запущен         -> ничего не стартует сам.
#  ПАПКА ЗАПРЕТА: указывает пользователь - settings.txt рядом со скриптом
#      (или change_folder.bat). Если не задана - ищется автоматически
#      (C:\Users\Admin\Desktop\Discord, %USERPROFILE%\Desktop\Discord),
#      при ручном запуске скрипт спросит путь и сохранит в settings.txt.
#  Репозиторий:   https://github.com/Flowseal/zapret-discord-youtube
# ============================================================
param([switch]$Silent, [switch]$Force)

$ErrorActionPreference = 'Stop'

# --- права администратора ---
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'НЕТ ПРАВ АДМИНИСТРАТОРА. Запусти run_update.bat от имени администратора.' -ForegroundColor Red
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 1
}

# --- состояние (версия + лог) ---
$StateDir    = Join-Path $env:ProgramData 'SpotifyZapretAuto'
$LogFile     = Join-Path $StateDir 'zapret_update.log'
$VersionFile = Join-Path $StateDir 'zapret_version.txt'
if (-not (Test-Path -LiteralPath $StateDir)) {
    New-Item -ItemType Directory -Path $StateDir -Force | Out-Null
}

$RepoApi    = 'https://api.github.com/repos/Flowseal/zapret-discord-youtube/releases/latest'
$RepoLatest = 'https://github.com/Flowseal/zapret-discord-youtube/releases/latest'
$RepoName   = 'Flowseal/zapret-discord-youtube'

# ================= ФУНКЦИИ =================

function Write-Log([string]$msg, [string]$color = 'Gray') {
    try {
        [IO.File]::AppendAllText($LogFile, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $msg + "`r`n", [Text.Encoding]::UTF8)
        $lines = [IO.File]::ReadAllLines($LogFile)
        if ($lines.Count -gt 400) {
            [IO.File]::WriteAllLines($LogFile, $lines[($lines.Count - 400)..($lines.Count - 1)])
        }
    } catch { }
    if (-not $Silent) { Write-Host $msg -ForegroundColor $color }
}

function Get-NormalTag([string]$t) { return $t.Trim().TrimStart('v') }

function Test-NewerVersion([string]$remoteTag, [string]$localTag) {
    $r = Get-NormalTag $remoteTag
    $l = Get-NormalTag $localTag
    try {
        return ([version]$r -gt [version]$l)
    } catch {
        return ($r -ne $l)
    }
}

function Get-LatestRelease {
    # 1) обычный GitHub API
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $rel = Invoke-RestMethod -Uri $RepoApi -Headers @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' } -TimeoutSec 20
        $asset = $rel.assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
        if ($rel.tag_name -and $asset) {
            return @{ Tag = [string]$rel.tag_name; Url = [string]$asset.browser_download_url }
        }
    } catch { }
    # 2) запасной способ: куда редиректит releases/latest -> /releases/tag/1.10.4
    try {
        $req = [Net.HttpWebRequest]::Create($RepoLatest)
        $req.AllowAutoRedirect = $false
        $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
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

# --- папка запрета: settings.txt -> автопоиск -> спросить ---

function Test-ZapretDir([string]$p) {
    # Похоже ли, что это папка запрета (внутри есть что-то характерное)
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

$ZapretDir = $null
$SettingsFile = Join-Path $PSScriptRoot 'settings.txt'
$fromSettings = Read-SettingsPath $SettingsFile
if ($fromSettings) {
    if (Test-ZapretDir $fromSettings) {
        $ZapretDir = $fromSettings
        Write-Log ('Папка запрета из settings.txt: ' + $ZapretDir)
    } else {
        Write-Log ('В settings.txt указан путь, где запрета не видно: ' + $fromSettings) 'Yellow'
        Write-Log '(исправь settings.txt или запусти change_folder.bat)'
    }
}
if (-not $ZapretDir) {
    foreach ($d in @('C:\Users\Admin\Desktop\Discord', (Join-Path $env:USERPROFILE 'Desktop\Discord'))) {
        if (Test-ZapretDir $d) { $ZapretDir = $d; break }
    }
    if ($ZapretDir) { Write-Log ('Папка запрета найдена автоматически: ' + $ZapretDir) }
}
if (-not $ZapretDir -and -not $Silent) {
    Write-Host 'Папка запрета не найдена автоматически.' -ForegroundColor Yellow
    Write-Host 'Подсказка: внутри папки запрета лежат service.bat, general*.bat, bin\winws.exe.'
    while ($true) {
        $inp = (Read-Host 'Вставь ПОЛНЫЙ путь к папке запрета (Enter - выход)').Trim().Trim('"')
        if (-not $inp) { break }
        if (Test-ZapretDir $inp) {
            $ZapretDir = $inp
            try {
                [IO.File]::WriteAllLines($SettingsFile, @(
                    '# Путь к папке запрета (zapret-discord-youtube). Менять можно вручную или через change_folder.bat.',
                    $inp))
                Write-Host ('Сохранил путь в ' + $SettingsFile) -ForegroundColor Green
            } catch {
                Write-Host ('Не удалось сохранить settings.txt: ' + $_.Exception.Message) -ForegroundColor Yellow
            }
            break
        }
        Write-Host 'В этой папке не видно запрета (нет service.bat / general*.bat / bin\winws.exe / lists). Попробуй ещё раз.' -ForegroundColor Red
    }
}
if (-not $ZapretDir) {
    Write-Log 'Папка запрета не найдена. Укажи её: change_folder.bat (или впиши путь в settings.txt рядом со скриптом).' 'Yellow'
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 1
}
$RootPrefix = $ZapretDir.TrimEnd('\') + '\'

function Ensure-ManagedLists {
    # Домены Spotify (обложки) и доп. сайты живут в lists\list-general-user.txt:
    #  - этот файл читают ВСЕ варианты bat-ников и служба (--hostlist);
    #  - его НЕТ в релизе, поэтому обновление запрета (robocopy) его не затирает;
    #  - а вот list-general.txt из релиза перезаписывается при каждом обновлении.
    # Заодно переносим туда наш старый авто-блок из list-general.txt (v3-v4).
    $listsDir = Join-Path $ZapretDir 'lists'
    if (-not (Test-Path -LiteralPath $listsDir)) {
        Write-Log ('Папка lists не найдена: ' + $listsDir) 'DarkYellow'
        return
    }

    # 1) миграция: убрать из list-general.txt наш старый блок (домены уедут в user-список)
    $oldList = Join-Path $listsDir 'list-general.txt'
    if (Test-Path -LiteralPath $oldList) {
        $oldLines = [IO.File]::ReadAllLines($oldList)
        $idx = -1
        for ($i = 0; $i -lt $oldLines.Count; $i++) {
            if ($oldLines[$i].TrimStart().StartsWith('# --- added by spotify_zapret_auto')) { $idx = $i; break }
        }
        if ($idx -ge 0) {
            $known = @{}
            foreach ($d in $AllListDomains) { $known[$d.ToLower()] = $true }
            $kept = New-Object System.Collections.Generic.List[string]
            for ($i = 0; $i -lt $idx; $i++) { $kept.Add($oldLines[$i]) }
            for ($i = $idx; $i -lt $oldLines.Count; $i++) {
                $t = $oldLines[$i].Trim()
                if ($t -eq '' -or $t.StartsWith('#')) { continue }
                if ($known.ContainsKey($t.ToLower())) { continue }
                $kept.Add($oldLines[$i])   # чужие строки не трогаем
            }
            [IO.File]::WriteAllLines($oldList, $kept)
            Write-Log 'list-general.txt: наш старый авто-блок убран (домены теперь в list-general-user.txt)'
        }
    }

    # 2) наши домены в list-general-user.txt (идемпотентно)
    $userList = Join-Path $listsDir 'list-general-user.txt'
    $lines = @()
    if (Test-Path -LiteralPath $userList) {
        $lines = [IO.File]::ReadAllLines($userList)
    }
    $have = @{}
    foreach ($l in $lines) { $have[($l.Trim().ToLower())] = $true }
    $missing = @()
    foreach ($dom in $AllListDomains) {
        if (-not $have.ContainsKey($dom.ToLower())) { $missing += $dom }
    }
    if ($missing.Count -gt 0) {
        $add = New-Object System.Collections.Generic.List[string]
        $add.Add('')
        $add.Add('# --- added by spotify_zapret_auto (Spotify + extra sites) ---')
        foreach ($m in $missing) { $add.Add($m) }
        [IO.File]::AppendAllLines($userList, $add)
        $preview = ($missing | Select-Object -First 8) -join ', '
        $suffix = ''
        if ($missing.Count -gt 8) { $suffix = ' ...' }
        Write-Log ('list-general-user.txt: дописаны домены (' + $missing.Count + ' шт.): ' + $preview + $suffix) 'Green'
    } else {
        Write-Log 'list-general-user.txt: все домены (Spotify + доп. сайты) уже на месте'
    }
}

function Get-ArgSignature([string]$argsLine) {
    # Сигнатура стратегии winws: имена параметров --dpi-desync*/фейков/сплитов,
    # для .bin-файлов - только имя файла (%переменные% и пути выбрасываются,
    # --wf-* и --filter-* пропускаются - они зависят от GameFilter).
    $sig = @()
    foreach ($t in ($argsLine -split '\s+')) {
        if (-not $t) { continue }
        $t = [regex]::Replace($t, '%[^%]*%', '')      # %BIN%, %LISTS%, %GameFilterTCP%...
        if (-not $t -or $t -eq '=') { continue }
        if ($t -like '--wf-tcp=*' -or $t -like '--wf-udp=*') { continue }
        if ($t -like '--filter-tcp=*' -or $t -like '--filter-udp=*') { continue }
        if ($t -like '--hostlist="*' -or $t -like '--hostlist-exclude*' -or $t -like '--ipset*') { continue }
        if ($t -eq '--new') { $sig += 'new'; continue }
        $name = ($t -split '=', 2)[0].Trim('"').ToLower()
        $val  = ''
        if ($t.Contains('=')) { $val = ($t -split '=', 2)[1] }
        $bins = [regex]::Matches($t, '([^\\/\s"]+\.bin)') | ForEach-Object { $_.Groups[1].Value.ToLower() }
        if ($bins) {
            # .bin-фейк: имя параметра + только имя файла (пути различаются)
            $sig += ($name + '(' + ($bins -join ',') + ')')
            continue
        }
        if ($val -and -not $val.Contains('%') -and -not $val.Contains('\') -and -not $val.Contains('/')) {
            $sig += ($name + '=' + $val.Trim('"').ToLower())
        } else {
            $sig += $name
        }
    }
    return ($sig -join ' ')
}

function Find-BestBat([string]$savedArgs) {
    # Ищем bat-ник с той же стратегией, что была у запущенного winws.exe.
    if (-not $savedArgs) { return $null }
    $savedSig = Get-ArgSignature $savedArgs
    if (-not $savedSig) { return $null }
    $matches2 = @()
    $bats = Get-ChildItem -LiteralPath $ZapretDir -Filter '*.bat' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '^service' -and $_.Name -notmatch 'update|spotify|set_folder' }
    foreach ($b in $bats) {
        try { $text = [IO.File]::ReadAllText($b.FullName, [Text.Encoding]::UTF8) } catch { continue }
        if ($text -notmatch 'winws\.exe') { continue }
        $joined = $text -replace ('\^' + "`r`n"), ' ' -replace ('\^' + "`n"), ' '
        $m = [regex]::Match($joined, 'winws\.exe"?\s+([^\r\n]+)')
        if (-not $m.Success) { continue }
        if ((Get-ArgSignature $m.Groups[1].Value) -eq $savedSig) { $matches2 += $b.FullName }
    }
    if ($matches2.Count -eq 0) { return $null }
    foreach ($b in $matches2) { if ((Split-Path $b -Leaf) -eq 'general.bat') { return $b } }
    return $matches2[0]
}

function Invoke-StandardTest {
    # Стандартный тест zapret-а: "service.bat status_zapret" - ровно то, что
    # вызывают все варианты bat-ников перед стартом winws: проверка состояния
    # службы + включение TCP timestamps. Режим неинтерактивный (без меню,
    # без pause - pause был бы только при РАБОТАЮЩЕЙ службе, а её мы
    # останавливаем до этого места).
    $serviceBat = Join-Path $ZapretDir 'service.bat'
    if (-not (Test-Path -LiteralPath $serviceBat)) { return }
    try {
        Write-Log 'Стандартный тест zapret: service.bat status_zapret...'
        Start-Process -FilePath $env:ComSpec -ArgumentList @('/d', '/c', 'call', ('"' + $serviceBat + '"'), 'status_zapret') -WorkingDirectory $ZapretDir -WindowStyle Hidden -Wait
    } catch {
        Write-Log ('service.bat status_zapret не отработал: ' + $_.Exception.Message) 'DarkYellow'
    }
}

function Start-ZapretBat([string]$batPath) {
    # Запуск варианта-батника: он сам вызовет service.bat status_zapret
    # (стандартный тест) и поднимет winws.exe со своей стратегией.
    Write-Log ('Запускаю батник: ' + (Split-Path $batPath -Leaf)) 'Green'
    Start-Process -FilePath $env:ComSpec -ArgumentList @('/d', '/c', 'call', ('"' + $batPath + '"')) -WorkingDirectory $ZapretDir -WindowStyle Hidden
}

# ============ СПИСКИ ДОМЕНОВ ДЛЯ list-general-user.txt ============

# --- Spotify ---
# Первые три - "суффиксы" (zapret покрывает ими все поддомены: scdn.co ->
# i.scdn.co и т.д.), ещё 4 - явные из проверенного фикса обложек (issue #1136).
$SpotifyListDomains = @(
    'scdn.co','spotifycdn.com','spotify.com',
    'i.scdn.co','spclient.wg.spotify.com','open.spotifycdn.com','encore.scdn.co'
)

# --- дополнительные сайты (встроенный список по умолчанию) ---
# Этих доменов нет в дефолтных списках Flowseal, но с ними сайты работают
# через zapret (обход DPI). Свои домены дописывай в файл my_sites.txt
# my_sites.txt рядом со скриптом ДОБАВЛЯЕТ свои домены к этому списку;
# строка вида -example.com исключает домен из списка.
$ExtraListDomainsDefault = @(
    # X (Twitter) + картинки/видео twimg
    'x.com','twitter.com','twimg.com','t.co','twttr.com',
    # Instagram / Facebook / Threads / WhatsApp
    'instagram.com','cdninstagram.com','fbcdn.net',
    'facebook.com','fb.com','threads.net',
    'whatsapp.com','whatsapp.net',
    # Reddit
    'reddit.com','redditstatic.com','redd.it','redditmedia.com',
    # LinkedIn
    'linkedin.com','licdn.com',
    # ChatGPT / OpenAI
    'openai.com','chatgpt.com','oaistatic.com','oaiusercontent.com',
    # TikTok: сайт + API/видео + CDN + веб-статика + legacy-домены
    'tiktok.com','tiktokv.com','tiktokcdn.com',
    'tiktokcdn-us.com','tiktokcdn-eu.com',
    'tiktokd.org','tiktokw.us','ttwstatic.com',
    'byteoversea.com','muscdn.com','musical.ly','ibyteimg.com'
)

# my_sites.txt: один домен на строку, строки с # - комментарии.
# Файл ДОБАВЛЯЕТ домены к встроенному списку (НЕ заменяет его - новые
# встроенные сайты приезжают всем даже со старым my_sites.txt).
# Строка вида -example.com (минус перед доменом) УБИРАЕТ домен из итога.
$ExtraListDomains = $ExtraListDomainsDefault
$MySitesFile = $null
foreach ($cand in @(
    (Join-Path $PSScriptRoot 'my_sites.txt'),
    (Join-Path $ZapretDir '_spotify_auto\my_sites.txt')
)) {
    if ($cand -and (Test-Path -LiteralPath $cand)) { $MySitesFile = $cand; break }
}
if ($MySitesFile) {
    $fromFile = @(Get-Content -LiteralPath $MySitesFile -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and (-not $_.StartsWith('#')) })
    if ($fromFile.Count -gt 0) {
        $excl = @($fromFile | Where-Object { $_.StartsWith('-') } |
            ForEach-Object { $_.TrimStart('-').Trim().ToLower() } | Where-Object { $_ })
        $incl = @($fromFile | Where-Object { -not $_.StartsWith('-') })
        $ExtraListDomains = @($ExtraListDomainsDefault + $incl |
            Where-Object { $excl -notcontains $_.ToLower().Trim() })
        $extraMsg = 'Доп. сайты: встроенный список + my_sites.txt (' + $MySitesFile + '): +' + $incl.Count + ' доменов'
        if ($excl.Count -gt 0) { $extraMsg += ', -' + $excl.Count + ' исключено' }
        Write-Log $extraMsg
    }
}

# Итоговый список (без повторов)
$ExtraListDomains = @($ExtraListDomains | Select-Object -Unique)
$AllListDomains = @($SpotifyListDomains + $ExtraListDomains | Select-Object -Unique)

# ================= ЗАПУСК =================

Write-Log '========== Zapret auto-update 1.4 =========='

# --- 1. последняя версия на GitHub ---
$info = Get-LatestRelease
if (-not $info) {
    Write-Log 'GitHub недоступен, жду 15 сек и пробую ещё раз (сеть могла не подняться)...' 'DarkYellow'
    Start-Sleep -Seconds 15
    $info = Get-LatestRelease
}
if (-not $info) {
    Write-Log 'GitHub недоступен - zapret не тронут.' 'Yellow'
    Write-Log '(Домены в list-general-user.txt всё равно обновлю - они не зависят от GitHub.)'
    Ensure-ManagedLists
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

# --- 2. сравнение версий ---
$localTag = $null
if (Test-Path -LiteralPath $VersionFile) {
    $raw = Get-Content -LiteralPath $VersionFile -Raw -ErrorAction SilentlyContinue
    if ($raw) { $localTag = $raw.Trim() }
}

if (-not $Force -and -not $localTag) {
    Set-Content -LiteralPath $VersionFile -Value $info.Tag -Encoding ASCII
    Write-Log ('Первый запуск: сохранена текущая версия ' + $info.Tag + ', файлы не качались.')
    Write-Log 'Обновления будут ставиться автоматически со СЛЕДУЮЩЕГО релиза.'
    Write-Log 'Обновиться прямо сейчас: force_update.bat' 'Yellow'
    Ensure-ManagedLists
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

if (-not $Force -and $localTag -and -not (Test-NewerVersion $info.Tag $localTag)) {
    Write-Log ('Обновление не нужно: установлена ' + $localTag + ', последняя ' + $info.Tag)
    Ensure-ManagedLists
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

$verLine = 'Обновляю zapret: ' + $info.Tag
if ($localTag) { $verLine = 'Обновляю zapret: ' + $localTag + ' -> ' + $info.Tag }
Write-Log $verLine 'Green'

# --- 3. скачиваем и распаковываем релиз (запрет пока ещё работает) ---
$ver    = Get-NormalTag $info.Tag
$tmpZip = Join-Path $env:TEMP ('zapret_update_' + $ver + '.zip')
$tmpDir = Join-Path $env:TEMP ('zapret_update_' + $ver)
$src    = $null
try {
    Write-Log ('Скачиваю: ' + $info.Url)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $info.Url -OutFile $tmpZip -UseBasicParsing -TimeoutSec 300 -Headers @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' }
    $len = (Get-Item -LiteralPath $tmpZip).Length
    if ($len -lt 500000) { throw ('скачанный файл слишком мал: ' + $len + ' байт') }
    Write-Log ('Скачано ' + [math]::Round($len / 1MB, 1) + ' МБ.')

    if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
    Expand-Archive -LiteralPath $tmpZip -DestinationPath $tmpDir -Force
    $items = Get-ChildItem -LiteralPath $tmpDir -Force
    $src = $tmpDir
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }
} catch {
    Write-Log ('ОШИБКА скачивания/распаковки: ' + $_.Exception.Message) 'Red'
    Write-Log 'zapret не тронут - повторю при следующем входе.' 'Red'
}

if ($src) {
    # --- 4. останавливаем zapret: иначе Windows не заменит файлы запущенного winws.exe ---
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $svcWasRunning = $false
    if ($svc -and $svc.Status -eq 'Running') {
        try {
            Write-Log 'Останавливаю службу zapret...'
            Stop-Service -Name 'zapret' -Force -ErrorAction Stop
            $svcWasRunning = $true
            Start-Sleep -Seconds 2
        } catch {
            Write-Log ('Не удалось остановить службу: ' + $_.Exception.Message) 'Yellow'
        }
    }

    $relaunch = @()
    $procs = Get-Process -Name 'winws' -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        $cim = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + $p.Id) -ErrorAction SilentlyContinue
        $exe = $null
        $cl  = ''
        if ($cim) { $exe = $cim.ExecutablePath; $cl = [string]$cim.CommandLine }
        if (-not $exe) { $exe = $p.Path }
        if ($exe -and $exe.StartsWith($RootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            $rest = ''
            if ($cl.StartsWith('"')) {
                $idx = $cl.IndexOf('"', 1)
                if ($idx -gt 0 -and $idx -lt ($cl.Length - 1)) { $rest = $cl.Substring($idx + 1).Trim() }
            } elseif ($cl.Contains(' ')) {
                $rest = $cl.Substring($cl.IndexOf(' ') + 1).Trim()
            }
            $relaunch += @{ Exe = $exe; Args = $rest }
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
    if ($relaunch.Count -gt 0) {
        Write-Log ('Остановлен winws.exe из папки запрета (экземпляров: ' + $relaunch.Count + ') - файлы разблокированы.')
        Start-Sleep -Seconds 1
    }

    # --- 5. копирование с заменой (лишние файлы НЕ удаляются) ---
    try {
        Write-Log 'Копирую файлы с заменой (robocopy)...'
        $rc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\robocopy.exe') -ArgumentList @(('"' + $src + '"'), ('"' + $ZapretDir + '"'), '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP') -Wait -PassThru -WindowStyle Hidden
        if ($rc.ExitCode -ge 8) { throw ('robocopy завершился с кодом ' + $rc.ExitCode) }
        Set-Content -LiteralPath $VersionFile -Value $info.Tag -Encoding ASCII
        Write-Log ('Готово: файлы запрета обновлены до ' + $info.Tag) 'Green'
    } catch {
        Write-Log ('ОШИБКА обновления: ' + $_.Exception.Message) 'Red'
        Write-Log 'zapret мог обновиться частично - повторю при следующем входе.' 'Red'
    }

    # --- 6. домены в list-general-user.txt ---
    Ensure-ManagedLists

    # --- 7. запускаем zapret обратно ---
    if ($svcWasRunning) {
        try {
            Start-Service -Name 'zapret' -ErrorAction Stop
            Write-Log 'Служба zapret запущена снова.' 'Green'
        } catch {
            Write-Log 'Служба zapret не запустилась - запусти service.bat из папки запрета от админа.' 'Yellow'
        }
    } elseif ($relaunch.Count -gt 0) {
        # winws запускали bat-ником: стандартный тест + самый подходящий батник
        $savedArgs = [string]$relaunch[0].Args
        $best = Find-BestBat $savedArgs
        if ($best -or $savedArgs) { Invoke-StandardTest }
        if ($best) {
            Start-ZapretBat $best
            Write-Log ('zapret запущен - стратегия восстановлена из ' + (Split-Path $best -Leaf)) 'Green'
        } else {
            # bat с той же стратегией не найден - поднимаем winws с прежними аргументами
            foreach ($r in $relaunch) {
                try {
                    if ($r.Args) {
                        Start-Process -FilePath $r.Exe -ArgumentList $r.Args -WorkingDirectory (Split-Path $r.Exe) -WindowStyle Minimized
                    } else {
                        Start-Process -FilePath $r.Exe -WorkingDirectory (Split-Path $r.Exe) -WindowStyle Minimized
                    }
                    Write-Log 'winws.exe запущен с прежними параметрами.' 'Green'
                } catch {
                    Write-Log 'Не удалось запустить winws.exe - запусти свой general-вариант вручную.' 'Yellow'
                }
            }
        }
    } else {
        Write-Log 'До обновления zapret не был запущен - сам не стартую.' 'DarkYellow'
    }
} else {
    # скачать не удалось - списки доменов всё равно обновим
    Ensure-ManagedLists
}

# --- 8. чистим временные файлы ---
Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue

if (-not $Silent) { $null = Read-Host 'Enter - выход' }
exit 0
