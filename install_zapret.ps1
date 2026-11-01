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
#   5) ставит службу zapret (ровно как service.bat Flowseal): сам
#      перебирает ВСЕ general-варианты и каждый проверяет реальным
#      HTTPS-запросом через запрет (WinDivert перехватывает весь
#      трафик системы, значит TLS до Discord/YouTube проходит только
#      на рабочей стратегии); лучший вариант пишется в реестр
#      (CurrentStrategy для service.bat); не вышло - запускает
#      general.bat свёрнутым окном.
#  Версия пакета: 1.6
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

function Test-TcpConnect([string]$dstHost, [int]$dstPort) {
    # Быстрая TCP-проверка (только рукопожатие, без TLS)
    try {
        $c = New-Object Net.Sockets.TcpClient
        $ok = $c.ConnectAsync($dstHost, $dstPort).Wait(3000)
        $c.Close()
        return ($ok -eq $true)
    } catch { return $false }
}

function Get-GameFilterRanges([string]$zapretDir) {
    # Ровно как у Flowseal (:game_switch_status): фильтр выключен -> порты 12,
    # включён -> диапазоны из utils\game_filter.enabled
    $tcp = '12'; $udp = '12'
    $flag = Join-Path $zapretDir 'utils\game_filter.enabled'
    if (Test-Path -LiteralPath $flag) {
        $mode = 'disabled'; $tcpC = ''; $udpC = ''
        foreach ($ln in [IO.File]::ReadAllLines($flag)) {
            $t = $ln.Trim()
            if (-not $t -or $t.StartsWith('#')) { continue }
            $kv = $t -split '=', 2
            $k = $kv[0].Trim().ToLower()
            $v = if ($kv.Count -gt 1) { $kv[1].Trim() } else { '' }
            if ($k -eq 'mode') { $mode = $v.ToLower() }
            elseif ($k -eq 'all') { $mode = 'all' }
            elseif ($k -eq 'udp') { if ($v) { $udpC = $v } else { $mode = 'udp' } }
            elseif ($k -eq 'tcp') { if ($v) { $tcpC = $v } else { $mode = 'tcp' } }
        }
        if ($mode -eq 'all' -or $mode -eq 'tcp') {
            if ($tcpC -match '^[\d\-,]+$') { $tcp = $tcpC } else { $tcp = '1024-65535' }
        }
        if ($mode -eq 'all' -or $mode -eq 'udp') {
            if ($udpC -match '^[\d\-,]+$') { $udp = $udpC } else { $udp = '1024-65535' }
        }
    }
    return @{ TCP = $tcp; UDP = $udp }
}

function Convert-BatToServiceArgs([string]$batPath, [string]$zapretDir, $gf) {
    # Порт парсера service.bat Flowseal (:service_install): всё после первого
    # winws.exe до конца файла, ^-переносы склеены, кавыченные аргументы
    # становятся абсолютными, %BIN%/%LISTS%/%GameFilter% раскрываются как
    # это делал бы cmd в контексте service.bat. Возвращает строку аргументов
    # для binPath (внутренние кавычки в виде \\") или $null.
    try { $text = [IO.File]::ReadAllText($batPath, [Text.Encoding]::UTF8) } catch { return $null }
    $joined = $text -replace ('\^' + "`r`n"), ' ' -replace ('\^' + "`n"), ' '
    $i = $joined.IndexOf('winws.exe', [StringComparison]::OrdinalIgnoreCase)
    if ($i -lt 0) { return $null }
    $i += 'winws.exe'.Length
    if ($i -lt $joined.Length -and $joined.Substring($i, 1) -eq '"') { $i++ }
    $tail = $joined.Substring($i)

    $dir = $zapretDir.TrimEnd('\') + '\'

    # свои set VAR=... из самого bat (встречаются в ALT/экспериментальных)
    $batDir = ([IO.Path]::GetDirectoryName($batPath)).TrimEnd('\') + '\'
    $setVars = @{}
    foreach ($m in [regex]::Matches($text, '(?im)^\s*set\s+(.+?)\s*$')) {
        $body = $m.Groups[1].Value
        if ($body.StartsWith('"') -and $body.Length -ge 2) { $body = $body.Trim('"') }
        $eq = $body.IndexOf('=')
        if ($eq -lt 1) { continue }
        $name = $body.Substring(0, $eq).Trim().ToUpper()
        if ($name -notmatch '^[A-Z_][A-Z0-9_]*$') { continue }
        $v = $body.Substring($eq + 1).Trim()
        if ($v.StartsWith('"') -and $v.EndsWith('"') -and $v.Length -ge 2) { $v = $v.Trim('"') }
        $v = $v.Replace('%~dp0', $batDir).Replace('%~d0', [IO.Path]::GetPathRoot($batDir))
        $setVars[$name] = $v
    }
    foreach ($k in @($setVars.Keys)) {
        $tail = [regex]::Replace($tail, ('%' + [regex]::Escape($k) + '%'), $setVars[$k].Replace('$', '$$'), 'IgnoreCase')
    }

    $tail = $tail.Replace('%BIN%', ($dir + 'bin\'))
    $tail = $tail.Replace('%LISTS%', ($dir + 'lists\'))
    $tail = $tail.Replace('%GameFilterTCP%', [string]$gf.TCP)
    $tail = $tail.Replace('%GameFilterUDP%', [string]$gf.UDP)
    if ($tail -match '%[A-Za-z_][A-Za-z0-9_]*%') { return $null }   # неизвестная переменная - не рискуем

    # токены: пробелы вне кавычек (запятые и '=' внутри токенов не режем)
    $tokens = New-Object 'System.Collections.Generic.List[string]'
    $sb = New-Object System.Text.StringBuilder
    $inQ = $false
    foreach ($ch in $tail.ToCharArray()) {
        if ($ch -eq '"') { $inQ = -not $inQ; [void]$sb.Append($ch); continue }
        if (-not $inQ -and [char]::IsWhiteSpace($ch)) {
            if ($sb.Length -gt 0) { $tokens.Add($sb.ToString()); [void]$sb.Clear() }
            continue
        }
        [void]$sb.Append($ch)
    }
    if ($sb.Length -gt 0) { $tokens.Add($sb.ToString()) }
    if ($tokens.Count -eq 0) { return $null }

    # аргументы, за которыми идёт значение (как в service.bat)
    $argsWithValue = @('sni', 'host', 'altorder')
    $out = New-Object 'System.Collections.Generic.List[string]'
    $mergeargs = 0
    foreach ($tok in $tokens) {
        $arg = $tok
        if ($arg.StartsWith('--') -and $mergeargs -ne 0) { $mergeargs = 0 }
        if ($arg.StartsWith('"') -and $arg.Length -ge 2) {
            $inner = $arg.Trim('"')
            if ($inner.Contains(':')) {
                $arg = '\"' + $inner + '\"'
            } elseif ($inner.StartsWith('@')) {
                $arg = '\"@' + $dir + $inner.Substring(1) + '\"'
            } else {
                $arg = '\"' + $dir + $inner + '\"'
            }
        }
        if ($mergeargs -eq 1 -and $out.Count -gt 0) {
            $out[$out.Count - 1] = $out[$out.Count - 1] + ',' + $arg
        } elseif ($mergeargs -eq 3 -and $out.Count -gt 0) {
            $out[$out.Count - 1] = $out[$out.Count - 1] + '=' + $arg
            $mergeargs = 1
        } else {
            $out.Add($arg)
        }
        if ($arg.StartsWith('--')) {
            $mergeargs = 2
        } elseif ($mergeargs -ge 1) {
            if ($mergeargs -eq 2) { $mergeargs = 1 }
            foreach ($x in $argsWithValue) { if ($x -eq $arg.ToLower()) { $mergeargs = 3 } }
        }
    }
    if ($out.Count -eq 0) { return $null }
    return ($out -join ' ')
}

function Test-HttpThrough([string]$url) {
    # Настоящая проверка "через запрет": WinDivert перехватывает ВЕСЬ
    # трафик системы, поэтому если HTTPS-запрос дошёл до сайта (любой
    # HTTP-ответ, даже 3xx/4xx) - TLS не порезан DPI и стратегия реально
    # работает. TCP-рукопожатие так проверять не умеет: оно часто
    # проходит даже на нерабочем варианте.
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $null = Invoke-WebRequest -Uri $url -Method Get -UseBasicParsing -TimeoutSec 7 -Headers @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' }
        return $true
    } catch {
        $e = $_.Exception
        while ($e -and -not $e.Response) { $e = $e.InnerException }
        return [bool]($e -and $e.Response)
    }
}

function Install-ZapretService([string]$zapretDir) {
    # Ставит службу zapret так же, как service.bat Flowseal (меню 1):
    # перебирает general-варианты, пока один не поднимется и не пройдёт
    # TCP-проверку Discord/YouTube. Вариант пишется в реестр
    # (HKLM\...\Services\zapret\zapret-discord-youtube) - service.bat
    # покажет его как CurrentStrategy. Если служба уже была - только
    # запускает её (настройки пользователя не трогаем).
    $svcExisting = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($svcExisting) {
        if ($svcExisting.Status -ne 'Running') {
            try { Start-Service -Name 'zapret' -ErrorAction Stop } catch { }
            Start-Sleep -Seconds 3
        }
        if ($svcExisting.Status -eq 'Running' -or (Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction SilentlyContinue).State -eq 'Running') {
            $prevName = $null
            try {
                $prevName = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube'
            } catch { }
            return @{ Ok = $true; Bat = $prevName; Tried = 0; Check = $null; Existing = $true }
        }
    }

    $winws = Join-Path $zapretDir 'bin\winws.exe'
    if (-not (Test-Path -LiteralPath $winws)) {
        return @{ Ok = $false; Tried = 0; Reason = 'bin\winws.exe не найден'; Existing = $false }
    }

    # прежняя служба и все winws - стоп (WinDivert может быть только один)
    if ($svcExisting) {
        try { Stop-Service -Name 'zapret' -Force -ErrorAction SilentlyContinue } catch { }
        Start-Sleep -Seconds 1
        & sc.exe delete zapret | Out-Null
        Start-Sleep -Seconds 1
    }
    Get-Process -Name 'winws' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1

    $gf = Get-GameFilterRanges $zapretDir

    # кандидаты: bat-ники с winws.exe (наши скрипты - мимо); general.bat
    # первым, затем natural sort как в service.bat; вариант из реестра -
    # раньше всех
    $bats = Get-ChildItem -LiteralPath $zapretDir -Filter '*.bat' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '^(service|update|spotify|set_folder|install|run_update|force_update|remove_auto|change_folder)' } |
        Sort-Object { [regex]::Replace($_.Name, '(\d+)', { $args[0].Value.PadLeft(8, '0') }) }
    $ordered = New-Object 'System.Collections.Generic.List[object]'
    $prevName = $null
    try {
        $prevName = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube'
    } catch { }
    foreach ($b in $bats) { if ($prevName -and ([IO.Path]::GetFileNameWithoutExtension($b.Name) -eq $prevName)) { $ordered.Add($b) } }
    foreach ($b in $bats) { if ($b.Name -eq 'general.bat') { $ordered.Add($b) } }
    foreach ($b in $bats) { if (-not ($ordered -contains $b)) { $ordered.Add($b) } }

    $tried = 0
    $firstAlive = $null
    foreach ($b in $ordered) {
        $argsStr = Convert-BatToServiceArgs $b.FullName $zapretDir $gf
        if (-not $argsStr) { continue }
        $tried++
        $leaf = [IO.Path]::GetFileNameWithoutExtension($b.Name)
        Write-Host ('  вариант ' + $tried + ': ' + $b.Name + ' ...') -ForegroundColor DarkGray
        $binPath = '\"' + $winws + '\" ' + $argsStr
        $created = $false
        try {
            New-Service -Name 'zapret' -BinaryPathName $binPath -DisplayName 'zapret' -StartupType Automatic -ErrorAction Stop | Out-Null
            $created = $true
        } catch { }
        if (-not $created) { & sc.exe delete zapret | Out-Null; continue }
        & sc.exe description zapret 'Zapret DPI bypass software' | Out-Null
        try {
            Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -Value $leaf -ErrorAction SilentlyContinue
        } catch { }
        try { Start-Service -Name 'zapret' -ErrorAction SilentlyContinue } catch { }
        Start-Sleep -Seconds 5
        $alive = $false
        $st = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction SilentlyContinue
        if ($st -and $st.State -eq 'Running') {
            if (Get-Process -Name 'winws' -ErrorAction SilentlyContinue) { $alive = $true }
        }
        if (-not $alive) {
            # второй шанс - winws мог не успеть поднять WinDivert
            Start-Sleep -Seconds 4
            $st = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction SilentlyContinue
            if ($st -and $st.State -eq 'Running') {
                if (Get-Process -Name 'winws' -ErrorAction SilentlyContinue) { $alive = $true }
            }
        }
        if ($alive -and (-not $firstAlive)) {
            $firstAlive = @{ Bat = $leaf; Args = $argsStr }
        }
        if ($alive) {
            # проверка ЧЕРЕЗ ЗАПРЕТ: запросы идут через winws (WinDivert),
            # значит TLS до сайта проходит только на рабочей стратегии
            $httpOk = (Test-HttpThrough 'https://discord.com/api/v9/gateway') -or (Test-HttpThrough 'https://www.youtube.com/generate_204')
            if ($httpOk) {
                return @{ Ok = $true; Bat = $leaf; Tried = $tried; Check = 'http'; Existing = $false }
            }
            $tcpOk = (Test-TcpConnect 'discord.com' 443) -and (Test-TcpConnect 'www.youtube.com' 443)
            if ($tcpOk) {
                return @{ Ok = $true; Bat = $leaf; Tried = $tried; Check = 'tcp'; Existing = $false }
            }
        }
        # не поднялся / TCP не прошёл - сносим и пробуем следующий вариант
        try { Stop-Service -Name 'zapret' -Force -ErrorAction SilentlyContinue } catch { }
        & sc.exe delete zapret | Out-Null
        Start-Sleep -Seconds 1
    }

    if ($firstAlive) {
        # ни один вариант не прошёл TCP - возвращаем первую живую стратегию
        $binPath = '\"' + $winws + '\" ' + $firstAlive.Args
        try {
            New-Service -Name 'zapret' -BinaryPathName $binPath -DisplayName 'zapret' -StartupType Automatic -ErrorAction SilentlyContinue | Out-Null
            & sc.exe description zapret 'Zapret DPI bypass software' | Out-Null
            try {
                Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -Value $firstAlive.Bat -ErrorAction SilentlyContinue
            } catch { }
            Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
        } catch { }
        Start-Sleep -Seconds 3
        return @{ Ok = $true; Bat = $firstAlive.Bat; Tried = $tried; Check = 'none'; Existing = $false }
    }
    return @{ Ok = $false; Tried = $tried; Reason = ''; Existing = $false }
}

function Test-WinwsRunningFrom([string]$dir) {
    $keep  = $dir.TrimEnd('\') + '\'
    $procs = Get-Process -Name 'winws' -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        $exe = $p.Path
        if (-not $exe) {
            try {
                $cim = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + $p.Id) -ErrorAction SilentlyContinue
                $exe = $cim.ExecutablePath
            } catch { }
        }
        if ($exe -and $exe.StartsWith($keep, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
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

# ================= 6. СЛУЖБА ЗАПРЕТА (автоподбор лучшего варианта) =================

if (Test-WinwsRunningFrom $ZapretDir) {
    Write-Host 'Запрет работает из этой папки в ОКНЕ (general.bat) - закрываю его и ставлю службу...'
    Get-Process -Name 'winws' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
}
if (-not $NoStart) {
    Write-Host 'Ставлю службу zapret (перебираю ВСЕ варианты, каждый проверяю реальным запросом через запрет)...'
    $res = Install-ZapretService $ZapretDir
    if ($res.Ok) {
        if ($res.Existing) {
            Write-Host ('Служба zapret уже была настроена - запустил её.' + $(if ($res.Bat) { ' Стратегия: ' + $res.Bat })) -ForegroundColor Green
        } elseif ($res.Check -eq 'http') {
            Write-Host ('Служба zapret установлена и работает. Стратегия: ' + $res.Bat + ' (вариантов проверено: ' + $res.Tried + ', проверка Discord/YouTube ЧЕРЕЗ ЗАПРЕТ пройдена).') -ForegroundColor Green
        } elseif ($res.Check -eq 'tcp') {
            Write-Host ('Служба zapret установлена и работает. Стратегия: ' + $res.Bat + ' (вариантов проверено: ' + $res.Tried + ').') -ForegroundColor Green
            Write-Host 'HTTPS-проверка не прошла (DNS/провайдер), но связь с Discord/YouTube есть - если что-то не откроется, смени вариант: service.bat -> 1.' -ForegroundColor DarkYellow
        } else {
            Write-Host ('Служба zapret установлена. Стратегия: ' + $res.Bat + ' (вариантов проверено: ' + $res.Tried + '), но проверки связи не прошли (сеть/провайдер).') -ForegroundColor DarkYellow
            Write-Host 'Перебери варианты руками: service.bat -> 1 (например, попробуй ALT).'
        }
        Write-Host 'Автозапуск: служба стартует сама с Windows, окна winws не будет.'
    } else {
        if ($res.Reason) { Write-Host ('Службу поставить не удалось: ' + $res.Reason) -ForegroundColor Yellow }
        else { Write-Host ('Служба не поднялась ни на одном из ' + $res.Tried + ' вариантов - запускаю general.bat окном.') -ForegroundColor Yellow }
        $killed = Stop-ForeignWinws $ZapretDir
        if ($killed -gt 0) {
            Write-Host ('Закрыт winws.exe из другой папки (экземпляров: ' + $killed + ').') -ForegroundColor DarkYellow
        }
        $startBat = Join-Path $ZapretDir 'general.bat'
        if (-not (Test-Path -LiteralPath $startBat)) {
            $gb = Get-ChildItem -LiteralPath $ZapretDir -Filter 'general*.bat' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($gb) { $startBat = $gb.FullName }
        }
        if (Test-Path -LiteralPath $startBat) {
            Start-Process -FilePath $env:ComSpec -ArgumentList @('/d', '/c', 'call', ('"' + $startBat + '"')) -WorkingDirectory $ZapretDir -WindowStyle Hidden
            Write-Host ('Запрет запущен (' + (Split-Path $startBat -Leaf) + '), окно winws свернуто.') -ForegroundColor Green
        } else {
            Write-Host 'general.bat не найден - запусти любой general-вариант из папки запрета вручную.' -ForegroundColor Yellow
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
Write-Host 'смени вариант: service.bat в папке запрета (меню 1 - Install Service),'
Write-Host 'затем install_zapret.bat уже не нужен - служба запомнит выбор.'
Write-Host ''
$null = Read-Host 'Enter - выход'
exit 0
