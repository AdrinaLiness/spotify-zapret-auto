# ============================================================
#  Spotify hosts auto-fix (скрипт обновления) 1.3
#  Что делает при каждом запуске:
#   1) качает свежий список IP (GeoHideDNS eu / зеркало jsDelivr),
#      при недоступности обеих ссылок - встроенный запасной список;
#   2) проверяет TCP-порт 443 и выбирает первый ЖИВОЙ IP;
#   3) делает бэкап hosts;
#   4) удаляет из hosts ВСЕ старые spotify/scdn-строки и свой старый блок;
#   5) прописывает 21 домен Spotify на выбранный живой IP
#      (только домены, которые фронт реально обслуживает - проверено);
#   6) дописывает домены Spotify и доп. сайты (X и др.) в
#      lists\list-general-user.txt zapret-а (папка задана в settings.txt,
#      иначе ищется автоматически). User-список читают все bat-ники
#      и служба, и обновление zapret его не затирает;
#   7) чистит DNS-кэш;
#   8) в ручном режиме предлагает перезапустить Spotify и Discord.
#  Папка запрета: указывает пользователь (settings.txt рядом со скриптом
#      или change_folder.bat); если не задана - ищется автоматически,
#      при ручном запуске скрипт спросит и сохранит.
#  Обсуждение: https://github.com/Flowseal/zapret-discord-youtube/issues/1136
# ============================================================
param([switch]$Silent)

$ErrorActionPreference = 'Stop'

# --- проверка прав администратора ---
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'НЕТ ПРАВ АДМИНИСТРАТОРА. Запусти run_update.bat от имени администратора.' -ForegroundColor Red
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 1
}

# --- папка запрета: settings.txt -> автопоиск -> спросить ---
# (нужна для list-general-user.txt; если не найдена - hosts всё равно чинится)
function Test-ZapretDir([string]$p) {
    if (-not ($p -and (Test-Path -LiteralPath $p -PathType Container))) { return $false }
    if (Test-Path -LiteralPath (Join-Path $p 'service.bat')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $p 'bin\winws.exe')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $p 'lists\list-general.txt')) { return $true }
    $gb = Get-ChildItem -LiteralPath $p -Filter 'general*.bat' -File -ErrorAction SilentlyContinue
    return ($gb.Count -gt 0)
}

function Read-SettingsPath([string]$file) {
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
        Write-Host ('Папка запрета из settings.txt: ' + $ZapretDir)
    } else {
        Write-Host ('В settings.txt указан путь, где запрета не видно: ' + $fromSettings) -ForegroundColor Yellow
    }
}
if (-not $ZapretDir) {
    foreach ($d in @('C:\Users\Admin\Desktop\Discord', (Join-Path $env:USERPROFILE 'Desktop\Discord'))) {
        if (Test-ZapretDir $d) { $ZapretDir = $d; break }
    }
    if ($ZapretDir) { Write-Host ('Папка запрета найдена автоматически: ' + $ZapretDir) }
}
if (-not $ZapretDir -and -not $Silent) {
    Write-Host 'Папка запрета не найдена автоматически (нужна только для списка запрета).' -ForegroundColor Yellow
    while ($true) {
        $inp = (Read-Host 'Вставь ПОЛНЫЙ путь к папке запрета (Enter - пропустить)').Trim().Trim('"')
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
    Write-Host 'Папка запрета не задана - list-general-user.txt пропускаю.' -ForegroundColor DarkYellow
    Write-Host '(Укажи папку через change_folder.bat или settings.txt рядом со скриптом.)'
}

$HostsPath   = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$MarkerStart = '# === SPOTIFY-FIX-BEGIN (auto) ==='
$MarkerEnd   = '# === SPOTIFY-FIX-END (auto) ==='

# Домены Spotify для hosts - ТОЛЬКО те, что фронт реально обслуживает
# (у каждого проверен TLS-сертификат Spotify; *.spotifycdn.com и apex scdn.co
#  фронт НЕ умеет - их не пишем в hosts, они ходят напрямую через DNS+zapret)
$SpotifyHosts = @(
    'accounts.scdn.co','accounts.spotify.com','aet.spotify.com',
    'api-partner.spotify.com','api.spotify.com','canvaz.scdn.co',
    'daily-mix.scdn.co','encore.scdn.co','gew1-dealer.spotify.com',
    'gew1-spclient.spotify.com','i.scdn.co','login5.spotify.com',
    'mosaic.scdn.co','newjams-images.scdn.co','open.spotify.com',
    'spclient.wg.spotify.com','spotify.com','thisis-images.scdn.co',
    'www-growth.scdn.co','www.scdn.co','www.spotify.com'
)

# Запасной список IP (проверен 01.11.2026), если обе ссылки недоступны
$FallbackIps = @('37.221.93.141','37.221.93.128','5.175.161.3',
                 '5.175.161.40','45.13.237.213','31.25.239.132')

# Строки hosts, содержащие эти подстроки, считаем старыми spotify-записями
$OldLinesPattern = 'spotify|scdn\.co|spoti\.fi'

# Домены для list-general-user.txt zapret-а (суффикс-матч покрывает все поддомены:
# scdn.co -> i.scdn.co и пр.; spotifycdn.com -> image-cdn-ak.spotifycdn.com).
# Ещё 4 домена продублированы явно - из проверенного фикса обложек (issue #1136).
$ZapretDomains = @('scdn.co','spotifycdn.com','spotify.com',
                   'i.scdn.co','spclient.wg.spotify.com',
                   'open.spotifycdn.com','encore.scdn.co')

# --- дополнительные сайты для list-general-user.txt (X/Twitter, Instagram и др.) ---
# Этих доменов нет в дефолтных списках Flowseal, но с ними сайты работают
# через zapret (обход DPI). Файл my_sites.txt рядом со скриптом (или в
# _spotify_auto папки запрета) ПОЛНОСТЬЮ заменяет этот встроенный список.
$ExtraListDomainsDefault = @(
    'x.com','twitter.com','twimg.com','t.co','twttr.com',
    'instagram.com','cdninstagram.com','fbcdn.net',
    'facebook.com','fb.com','threads.net',
    'whatsapp.com','whatsapp.net',
    'reddit.com','redditstatic.com','redd.it','redditmedia.com',
    'linkedin.com','licdn.com',
    'openai.com','chatgpt.com','oaistatic.com','oaiusercontent.com'
)
$ExtraListDomains = $ExtraListDomainsDefault
$MySitesFile = $null
$MySitesCands = @((Join-Path $PSScriptRoot 'my_sites.txt'))
if ($ZapretDir) { $MySitesCands += (Join-Path $ZapretDir '_spotify_auto\my_sites.txt') }
foreach ($cand in $MySitesCands) {
    if ($cand -and (Test-Path -LiteralPath $cand)) { $MySitesFile = $cand; break }
}
if ($MySitesFile) {
    $fromFile = @(Get-Content -LiteralPath $MySitesFile -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and (-not $_.StartsWith('#')) })
    if ($fromFile.Count -gt 0) {
        $ExtraListDomains = $fromFile
        Write-Host ('Доп. сайты взяты из my_sites.txt: ' + $fromFile.Count + ' доменов')
    }
}
# Итоговый список для list-general-user.txt (без повторов)
$AllListDomains = @($ZapretDomains + $ExtraListDomains | Select-Object -Unique)

Write-Host '================ Spotify hosts auto-fix 1.3 ================'
Write-Host ('Время: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

# --- 1. Скачиваем свежих кандидатов ---
$candidates = @()
$sources = @(
    'https://raw.githubusercontent.com/Internet-Helper/GeoHideDNS/main/hosts/eu/hosts',
    'https://cdn.jsdelivr.net/gh/Internet-Helper/GeoHideDNS@main/hosts/eu/hosts'
)
foreach ($url in $sources) {
    try {
        Write-Host ('Качаю свежие IP: ' + $url)
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $resp  = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 20
        $lines = $resp.Content -split "`r?`n"
        foreach ($line in $lines) {
            if ($line -match '^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+(\S+)\s*$') {
                $ip = $Matches[1]
                $hn = $Matches[2].ToLower()
                if ($hn -match 'spotify|scdn\.co|spoti\.fi') { $candidates += $ip }
            }
        }
        if ($candidates.Count -gt 0) {
            Write-Host ('  получено кандидатов: ' + $candidates.Count)
            break
        }
    } catch {
        Write-Host ('  недоступно: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}
$candidates = @($candidates | Select-Object -Unique)
foreach ($ip in $FallbackIps) {
    if ($candidates -notcontains $ip) { $candidates += $ip }
}
Write-Host ('Всего кандидатов на проверку: ' + $candidates.Count)

# --- 2. Проверяем TCP:443, берём первый живой (2 попытки, если сеть ещё поднимается) ---
function Test-IpAlive([string]$ip) {
    try {
        $client = New-Object Net.Sockets.TcpClient
        $async  = $client.BeginConnect($ip, 443, $null, $null)
        $ok     = $async.AsyncWaitHandle.WaitOne(3000)
        $alive  = ($ok -and $client.Connected)
        $client.Close()
        return $alive
    } catch { return $false }
}

function Pick-AliveIp([string[]]$ips) {
    foreach ($ip in $ips) {
        if (Test-IpAlive $ip) { return $ip }
        Write-Host ('  не отвечает: ' + $ip) -ForegroundColor DarkYellow
    }
    return $null
}

$chosenIp = Pick-AliveIp $candidates
if (-not $chosenIp) {
    Write-Host 'Похоже, сеть ещё не готова. Жду 20 секунд и пробую ещё раз...'
    Start-Sleep -Seconds 20
    $chosenIp = Pick-AliveIp $candidates
}
if (-not $chosenIp) {
    Write-Host 'Ни один IP не отвечает - hosts НЕ изменён, чтобы не сломать Spotify.' -ForegroundColor Red
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 1
}
Write-Host ('Выбран живой IP: ' + $chosenIp) -ForegroundColor Green

# --- 3-5. Переписываем hosts ---
try {
    $stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = "$HostsPath.spotify-backup-$stamp"
    Copy-Item -Path $HostsPath -Destination $backup -Force
    Write-Host ('Бэкап: ' + $backup)

    $inBlock = $false
    $kept    = New-Object System.Collections.Generic.List[string]
    foreach ($line in [IO.File]::ReadAllLines($HostsPath)) {
        $t = $line.Trim()
        if ($t -eq $MarkerStart) { $inBlock = $true;  continue }
        if ($t -eq $MarkerEnd)   { $inBlock = $false; continue }
        if ($inBlock) { continue }
        if ($t -match $OldLinesPattern) { continue }
        $kept.Add($line)
    }

    $block = New-Object System.Collections.Generic.List[string]
    $block.Add($MarkerStart)
    $block.Add('# Обновлено автоматически: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
    $block.Add('# Источник IP: github.com/Internet-Helper/GeoHideDNS (eu) / issue #1136')
    foreach ($h in $SpotifyHosts) { $block.Add($chosenIp + ' ' + $h) }
    $block.Add($MarkerEnd)

    [IO.File]::WriteAllLines($HostsPath, $kept)
    [IO.File]::AppendAllLines($HostsPath, $block)
    Write-Host ('hosts обновлён: ' + $SpotifyHosts.Count + ' доменов -> ' + $chosenIp) -ForegroundColor Green
} catch {
    Write-Host ('Ошибка записи hosts: ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host 'Файл можно восстановить из бэкапа hosts.spotify-backup-*' -ForegroundColor Red
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 1
}

# --- 6. Автопатч list-general-user.txt у zapret (обложки + доп. сайты) ---
Write-Host ''
Write-Host '--- Проверка list-general-user.txt (zapret) ---'
$generalListPath = $null

# Сначала папка из настроек (settings.txt), она уже найдена выше:
if ($ZapretDir) {
    $listsDir = Join-Path $ZapretDir 'lists'
    if ((Test-Path -LiteralPath (Join-Path $listsDir 'list-general-user.txt')) -or
        (Test-Path -LiteralPath (Join-Path $listsDir 'list-general.txt'))) {
        # user-списка может ещё не быть - создадим его рядом с основным
        $generalListPath = Join-Path $listsDir 'list-general-user.txt'
    }
}

# Запасной поиск (если папка вдруг переехала):
if (-not $generalListPath) {
    $searchRoots = @(
        "$env:USERPROFILE\Desktop",
        "$env:USERPROFILE\Downloads",
        "$env:USERPROFILE\OneDrive\Desktop",
        "$env:USERPROFILE\OneDrive\Рабочий стол",
        'C:\zapret-discord-youtube'
    ) | Select-Object -Unique | Where-Object { $_ -and (Test-Path $_) }

    foreach ($root in $searchRoots) {
        $dirs = @()
        try {
            $dirs = Get-ChildItem -Path $root -Directory -Recurse -Depth 2 -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'zapret|discord' }
        } catch { }
        foreach ($d in $dirs) {
            $listsDir = Join-Path $d.FullName 'lists'
            if ((Test-Path -LiteralPath (Join-Path $listsDir 'list-general.txt')) -or
                (Test-Path -LiteralPath (Join-Path $listsDir 'list-general-user.txt'))) {
                $generalListPath = Join-Path $listsDir 'list-general-user.txt'; break
            }
        }
        if ($generalListPath) { break }
    }
}

if ($generalListPath) {
    Write-Host ('Найден список запрета, работаю с: ' + $generalListPath)
    $existing = @()
    if (Test-Path -LiteralPath $generalListPath) {
        $existing = [IO.File]::ReadAllLines($generalListPath)
    }
    $missing  = @()
    foreach ($dom in $AllListDomains) {
        $present = $false
        foreach ($l in $existing) {
            if ($l -match ('^\s*' + [regex]::Escape($dom) + '\s*$')) { $present = $true; break }
        }
        if (-not $present) { $missing += $dom }
    }
    if ($missing.Count -gt 0) {
        $add = New-Object System.Collections.Generic.List[string]
        $add.Add('')
        $add.Add('# --- added by spotify_zapret_auto (Spotify + extra sites) ---')
        foreach ($m in $missing) { $add.Add($m) }
        [IO.File]::AppendAllLines($generalListPath, $add)
        Write-Host ('Добавлены домены: ' + ($missing -join ', ')) -ForegroundColor Green
        Write-Host 'ВАЖНО: перезапусти zapret (general.bat), чтобы он перечитал список.' -ForegroundColor Yellow
    } else {
        Write-Host 'Все нужные домены уже в списке.'
    }
} else {
    Write-Host 'list-general-user.txt не найден - это не страшно.' -ForegroundColor DarkYellow
    Write-Host 'Если обложки НЕ загрузятся или не откроются доп. сайты -'
    Write-Host 'укажи папку запрета (change_folder.bat или settings.txt),'
    Write-Host 'запусти run_update.bat и проверь lists\list-general-user.txt:'
    Write-Host 'в конце должны быть scdn.co, spotifycdn.com, spotify.com, i.scdn.co,'
    Write-Host 'spclient.wg.spotify.com, open.spotifycdn.com, encore.scdn.co,'
    Write-Host 'плюс домены из my_sites.txt (x.com, twitter.com и т.д.).'
    Write-Host '(после правки перезапусти zapret-скрипт, вариант general).'
}

# --- 7. Сбрасываем DNS-кэш ---
& ipconfig /flushdns | Out-Null
Write-Host 'DNS-кэш очищен.'

# --- 8. Перезапуск приложений (только в ручном режиме) ---
if (-not $Silent) {
    $ans = Read-Host 'Перезапустить Spotify и Discord сейчас? (Y/N)'
    if ($ans -match '^[YyДд]') {
        foreach ($name in @('Spotify','Discord')) {
            Get-Process -Name $name -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Seconds 1
        $spotifyExe = Join-Path $env:APPDATA 'Spotify\Spotify.exe'
        if (Test-Path $spotifyExe) { Start-Process -FilePath $spotifyExe }
        $discordUpdate = Join-Path $env:LOCALAPPDATA 'Discord\Update.exe'
        if (Test-Path $discordUpdate) {
            Start-Process -FilePath $discordUpdate -ArgumentList '--processStart','Discord.exe'
        }
        Write-Host 'Приложения перезапущены.'
    }
}

Write-Host '================ Готово! ================'
if (-not $Silent) { $null = Read-Host 'Enter - выход' }
