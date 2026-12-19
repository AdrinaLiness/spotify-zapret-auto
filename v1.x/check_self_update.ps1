# ============================================================
#  check_self_update.ps1 - проверка обновлений ПАКЕТА с GitHub
#  (репозиторий spotify-zapret-auto, владелец AdrinaLiness).
#  Версия пакета задаётся ниже ($PackageVersion) и приезжает
#  вместе с обновлением (файл заменяет сам себя).
#  Что делает:
#   1) узнаёт последний релиз/тег ЭТОГО репозитория (api.github.com;
#      если релизов нет - берёт теги); параллельно не мешает
#      автообновлению запрета (update_zapret.ps1 следит за Flowseal);
#   2) сравнивает с локальной версией пакета;
#   3) если вышла новая - скачивает архив (вложение релиза, а если
#      вложения нет - исходники тега с codeload), распаковывает во
#      временную папку и заменяет ТОЛЬКО скрипты пакета и README.
#      Запрет, служба, hosts, settings.txt, my_sites.txt и списки
#      запрета НЕ трогаются;
#   4) GitHub недоступен - ничего не происходит (не страшно).
#  Запуск:
#   - тихо, при каждом входе в Windows: шаг [3/3] в run_update.bat;
#   - вручную, двойным кликом: check_update.bat.
#  Лог: %ProgramData%\SpotifyZapretAuto\self_update.log
# ============================================================
param([switch]$Silent)

$ErrorActionPreference = 'Stop'

$PackageVersion = '2.0'
$SelfRepo       = 'AdrinaLiness/spotify-zapret-auto'
$UA             = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
$StateDir       = Join-Path $env:ProgramData 'SpotifyZapretAuto'
$LogFile        = Join-Path $StateDir 'self_update.log'

function Write-Log([string]$msg, [string]$color = 'Gray') {
    try {
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
        [IO.File]::AppendAllText($LogFile, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $msg + "`r`n", [Text.Encoding]::UTF8)
        $lines = [IO.File]::ReadAllLines($LogFile)
        if ($lines.Count -gt 200) {
            [IO.File]::WriteAllLines($LogFile, $lines[($lines.Count - 200)..($lines.Count - 1)])
        }
    } catch { }
    if (-not $Silent) {
        try { Write-Host $msg -ForegroundColor $color } catch { Write-Host $msg }
    }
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

function Get-SelfLatest {
    # 1) релизы (если релиз опубликован - берём zip-вложение, если есть)
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $rel = Invoke-RestMethod -Uri ('https://api.github.com/repos/' + $SelfRepo + '/releases/latest') -Headers @{ 'User-Agent' = $UA } -TimeoutSec 20
        if ($rel.tag_name) {
            $asset = $rel.assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
            $url = ''
            if ($asset) { $url = [string]$asset.browser_download_url }
            return @{ Tag = [string]$rel.tag_name; Url = $url }
        }
    } catch { }
    # 2) запасной способ: теги репозитория (работает даже без релиза)
    try {
        $tags = Invoke-RestMethod -Uri ('https://api.github.com/repos/' + $SelfRepo + '/tags') -Headers @{ 'User-Agent' = $UA } -TimeoutSec 20
        $best = $null
        foreach ($t in $tags) {
            $n = Get-NormalTag ([string]$t.name)
            if ($n -match '^[0-9]+(\.[0-9]+)*$') {
                if (-not $best -or (Test-NewerVersion $n $best)) { $best = $n }
            }
        }
        if ($best) { return @{ Tag = $best; Url = '' } }
    } catch { }
    return $null
}

if (-not $Silent) {
    Write-Host '====== Проверка обновлений пакета spotify_zapret_auto ======' -ForegroundColor Cyan
    Write-Host ('Локальная версия пакета: ' + $PackageVersion)
}

$latest = Get-SelfLatest
if (-not $latest) {
    Write-Log 'GitHub недоступен - проверка обновлений пакета пропущена.' 'Yellow'
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

if (-not (Test-NewerVersion $latest.Tag $PackageVersion)) {
    $msg = 'Пакет актуален: ' + $PackageVersion + ' (на GitHub: ' + $latest.Tag + ')'
    Write-Log $msg
    if (-not $Silent) {
        Write-Host $msg -ForegroundColor Green
        $null = Read-Host 'Enter - выход'
    }
    exit 0
}

Write-Log ('Пакет: найдено обновление ' + $latest.Tag + ' (локальная ' + $PackageVersion + ')') 'Green'

# --- скачиваем и распаковываем ---
$ver    = Get-NormalTag $latest.Tag
$tmpZip = Join-Path $env:TEMP ('spotify_zapret_auto_selfupdate_' + $ver + '.zip')
$tmpDir = Join-Path $env:TEMP ('spotify_zapret_auto_selfupdate_' + $ver)
$src    = $null
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    if ($latest.Url) {
        Write-Log ('Скачиваю: ' + $latest.Url)
        Invoke-WebRequest -Uri $latest.Url -OutFile $tmpZip -UseBasicParsing -TimeoutSec 300 -Headers @{ 'User-Agent' = $UA }
    } else {
        # релиза с вложением нет - качаем исходники тега (codeload)
        $srcUrl = 'https://codeload.github.com/' + $SelfRepo + '/zip/refs/tags/' + $latest.Tag
        Write-Log ('Скачиваю: ' + $srcUrl)
        Invoke-WebRequest -Uri $srcUrl -OutFile $tmpZip -UseBasicParsing -TimeoutSec 300 -Headers @{ 'User-Agent' = $UA }
    }
    $len = (Get-Item -LiteralPath $tmpZip).Length
    if ($len -lt 1000) { throw ('скачанный файл слишком мал: ' + $len + ' байт') }
    if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
    Expand-Archive -LiteralPath $tmpZip -DestinationPath $tmpDir -Force
    $items = Get-ChildItem -LiteralPath $tmpDir -Force
    $src = $tmpDir
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }
} catch {
    Write-Log ('ОШИБКА скачивания/распаковки пакета: ' + $_.Exception.Message) 'Red'
    Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
    exit 0
}

# --- заменяем ТОЛЬКО файлы пакета (настройки/списки/запрет не трогаем) ---
$copied = 0
$failed = 0
try {
    $PkgDir = $PSScriptRoot
    foreach ($f in @(
        'update_zapret.ps1','update_spotify_hosts.ps1','install_zapret.ps1',
        'service_tests_auto.ps1','set_folder.ps1','check_self_update.ps1',
        'run_update.bat','force_update.bat','install_zapret.bat','install_auto_update.bat',
        'remove_auto_update.bat','change_folder.bat','test_cleanup.bat','check_update.bat',
        'README.md'
    )) {
        $from = Join-Path $src $f
        if (-not (Test-Path -LiteralPath $from)) { continue }
        try {
            Copy-Item -LiteralPath $from -Destination (Join-Path $PkgDir $f) -Force
            $copied++
        } catch { $failed++ }
    }
    $msg = 'Пакет обновлён до ' + $latest.Tag + ' (заменено файлов: ' + $copied
    if ($failed -gt 0) { $msg += ', не удалось: ' + $failed }
    $msg += '). Запрет, служба, hosts, settings.txt и my_sites.txt не тронуты.'
    Write-Log $msg 'Green'
    if (-not $Silent) {
        Write-Host $msg -ForegroundColor Green
        $null = Read-Host 'Enter - выход'
    }
} catch {
    Write-Log ('ОШИБКА замены файлов пакета: ' + $_.Exception.Message) 'Red'
    if (-not $Silent) { $null = Read-Host 'Enter - выход' }
}

# --- чистим временные файлы ---
Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
exit 0
