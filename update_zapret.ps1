# ============================================================
#  Zapret auto-update (Flowseal/zapret-discord-youtube) v4
#  Запускается планировщиком при входе в Windows (или вручную
#  через run_update.bat / force_update.bat).
#  Что делает:
#   1) узнаёт последний релиз на GitHub (API; при лимите - редирект);
#   2) сравнивает с сохранённой версией (%ProgramData%\SpotifyZapretAuto);
#      ПЕРВЫЙ запуск - только сохраняет текущую версию, ничего не качает;
#   3) если вышел новый релиз (-Force - обновить без условия):
#      - останавливает службу zapret и/или winws.exe,
#      - скачивает zip релиза,
#      - копирует файлы С ЗАМЕНОЙ в папку запрета (robocopy /E -
#        ничего лишнего не удаляет: твои скрипты и настройки остаются),
#      - запускает zapret обратно (служба или winws с теми же аргументами);
#   4) при каждом запуске дописывает в lists\list-general.txt:
#      - домены Spotify (чтобы грузились обложки альбомов и синглов),
#      - дополнительные сайты (X/Twitter, Instagram и др., которых нет
#        в дефолтных списках запрета) - список берётся из my_sites.txt
#        рядом со скриптом, его можно править под себя.
#  Папка запрета: C:\Users\Admin\Desktop\Discord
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

# --- папка запрета ---
$ZapretDir = 'C:\Users\Admin\Desktop\Discord'
if (-not (Test-Path -LiteralPath $ZapretDir)) {
    $alt = Join-Path $env:USERPROFILE 'Desktop\Discord'
    if (Test-Path -LiteralPath $alt) { $ZapretDir = $alt }
}
if (-not (Test-Path -LiteralPath $ZapretDir)) {
    Write-Host ('Папка запрета не найдена: ' + $ZapretDir) -ForegroundColor Red
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 1
}
$RootPrefix = $ZapretDir.TrimEnd('\') + '\'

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

function Ensure-CustomList {
    # list-general.txt zapret-а: Spotify + доп. сайты, чтобы DPI их не резал
    $listFile = Join-Path $ZapretDir 'lists\list-general.txt'
    if (-not (Test-Path -LiteralPath $listFile)) {
        Write-Log ('list-general.txt не найден: ' + $listFile) 'DarkYellow'
        return
    }
    $existing = [IO.File]::ReadAllLines($listFile)
    $missing  = @()
    foreach ($dom in $AllListDomains) {
        $present = $false
        foreach ($l in $existing) {
            if ($l.Trim().ToLower() -eq $dom.ToLower()) { $present = $true; break }
        }
        if (-not $present) { $missing += $dom }
    }
    if ($missing.Count -gt 0) {
        $add = New-Object System.Collections.Generic.List[string]
        $add.Add('')
        $add.Add('# --- added by spotify_zapret_auto (Spotify + extra sites) ---')
        foreach ($m in $missing) { $add.Add($m) }
        [IO.File]::AppendAllLines($listFile, $add)
        $preview = ($missing | Select-Object -First 8) -join ', '
        $suffix = ''
        if ($missing.Count -gt 8) { $suffix = ' ...' }
        Write-Log ('list-general.txt: дописаны домены (' + $missing.Count + ' шт.): ' + $preview + $suffix) 'Green'
    } else {
        Write-Log 'list-general.txt: все домены (Spotify + доп. сайты) уже на месте'
    }
}

# ============ СПИСКИ ДОМЕНОВ ДЛЯ list-general.txt ============

# --- Spotify ---
# Первые три - "суффиксы" (zapret покрывает ими все поддомены: scdn.co ->
# i.scdn.co и т.д.), ещё 4 - явные из проверенного фикса обложек (issue #1136).
$SpotifyListDomains = @(
    'scdn.co','spotifycdn.com','spotify.com',
    'i.scdn.co','spclient.wg.spotify.com','open.spotifycdn.com','encore.scdn.co'
)

# --- дополнительные сайты (встроенный список по умолчанию) ---
# Этих доменов нет в дефолтных списках Flowseal, но с ними сайты работают
# через zapret (обход DPI). Чтобы задать СВОЙ список - отредактируй файл
# my_sites.txt рядом со скриптом (он полностью заменяет этот список).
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
    'openai.com','chatgpt.com','oaistatic.com','oaiusercontent.com'
)

# my_sites.txt: один домен на строку, строки с # - комментарии.
# Если файл есть и в нём есть хотя бы один домен - он ЗАМЕНЯЕТ встроенный
# список (так можно и убрать лишнее, и добавить своё).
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
        $ExtraListDomains = $fromFile
        Write-Log ('Доп. сайты взяты из my_sites.txt (' + $MySitesFile + '): ' + $fromFile.Count + ' доменов')
    }
}

# Итоговый список для list-general.txt (без повторов)
$AllListDomains = @($SpotifyListDomains + $ExtraListDomains | Select-Object -Unique)

# ================= ЗАПУСК =================

Write-Log '========== Zapret auto-update =========='

# --- 1. последняя версия на GitHub ---
$info = Get-LatestRelease
if (-not $info) {
    Write-Log 'GitHub недоступен, жду 15 сек и пробую ещё раз (сеть могла не подняться)...' 'DarkYellow'
    Start-Sleep -Seconds 15
    $info = Get-LatestRelease
}
if (-not $info) {
    Write-Log 'GitHub недоступен - zapret не тронут.' 'Yellow'
    Write-Log '(Домены в list-general.txt всё равно обновлю - они не зависят от GitHub.)'
    Ensure-CustomList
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
    Ensure-CustomList
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

if (-not $Force -and $localTag -and -not (Test-NewerVersion $info.Tag $localTag)) {
    Write-Log ('Обновление не нужно: установлена ' + $localTag + ', последняя ' + $info.Tag)
    Ensure-CustomList
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

$verLine = 'Обновляю zapret: ' + $info.Tag
if ($localTag) { $verLine = 'Обновляю zapret: ' + $localTag + ' -> ' + $info.Tag }
Write-Log $verLine 'Green'

# --- 3. останавливаем zapret ---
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
    Write-Log ('Остановлен winws.exe из папки запрета (экземпляров: ' + $relaunch.Count + ').')
    Start-Sleep -Seconds 1
}

# --- 4. скачиваем релиз ---
$ver    = Get-NormalTag $info.Tag
$tmpZip = Join-Path $env:TEMP ('zapret_update_' + $ver + '.zip')
$tmpDir = Join-Path $env:TEMP ('zapret_update_' + $ver)
try {
    Write-Log ('Скачиваю: ' + $info.Url)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $info.Url -OutFile $tmpZip -UseBasicParsing -TimeoutSec 300 -Headers @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' }
    $len = (Get-Item -LiteralPath $tmpZip).Length
    if ($len -lt 500000) { throw ('скачанный файл слишком мал: ' + $len + ' байт') }
    Write-Log ('Скачано ' + [math]::Round($len / 1MB, 1) + ' МБ.')

    # --- 5. распаковка во временную папку ---
    if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
    Expand-Archive -LiteralPath $tmpZip -DestinationPath $tmpDir -Force
    $items = Get-ChildItem -LiteralPath $tmpDir -Force
    $src = $tmpDir
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }

    # --- 6. копирование с заменой (лишние файлы НЕ удаляются) ---
    Write-Log 'Копирую файлы с заменой (robocopy)...'
    $rc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\robocopy.exe') -ArgumentList @(('"' + $src + '"'), ('"' + $ZapretDir + '"'), '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP') -Wait -PassThru -WindowStyle Hidden
    if ($rc.ExitCode -ge 8) { throw ('robocopy завершился с кодом ' + $rc.ExitCode) }
    Set-Content -LiteralPath $VersionFile -Value $info.Tag -Encoding ASCII
    Write-Log ('Готово: файлы запрета обновлены до ' + $info.Tag) 'Green'
} catch {
    Write-Log ('ОШИБКА обновления: ' + $_.Exception.Message) 'Red'
    Write-Log 'zapret не изменён (или изменён частично) - повторю при следующем входе.' 'Red'
} finally {
    Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

# --- 7. домены в list-general.txt (и после обновления, и просто так) ---
Ensure-CustomList

# --- 8. запускаем zapret обратно ---
if ($svcWasRunning) {
    try {
        Start-Service -Name 'zapret' -ErrorAction Stop
        Write-Log 'Служба zapret запущена снова.' 'Green'
    } catch {
        Write-Log 'Служба zapret не запустилась - запусти service.bat из папки запрета от админа.' 'Yellow'
    }
}
foreach ($r in $relaunch) {
    try {
        if ($r.Args) {
            Start-Process -FilePath $r.Exe -ArgumentList $r.Args -WorkingDirectory (Split-Path $r.Exe) -WindowStyle Minimized
        } else {
            Start-Process -FilePath $r.Exe -WorkingDirectory (Split-Path $r.Exe) -WindowStyle Minimized
        }
        Write-Log 'winws.exe запущен снова с прежними параметрами.' 'Green'
    } catch {
        Write-Log 'Не удалось запустить winws.exe - запусти general.bat вручную.' 'Yellow'
    }
}

if (-not $Silent) { $null = Read-Host 'Enter - выход' }
exit 0
