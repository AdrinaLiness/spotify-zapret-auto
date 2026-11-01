# ============================================================
#  set_folder.ps1 - выбор папки запрета (вызывается change_folder.bat)
#  Спрашивает путь, проверяет, что это папка запрета, и сохраняет
#  её в settings.txt рядом с собой. После установки скрипты лежат
#  в папке запрета (_spotify_auto) - туда же пишется settings.txt.
#  Версия пакета: 1.3
# ============================================================
$ErrorActionPreference = 'Stop'

# --- права администратора ---
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'НЕТ ПРАВ АДМИНИСТРАТОРА. Запусти change_folder.bat от имени администратора.' -ForegroundColor Red
    $null = Read-Host 'Enter - выход'
    exit 1
}

function Test-ZapretDir([string]$p) {
    if (-not ($p -and (Test-Path -LiteralPath $p -PathType Container))) { return $false }
    if (Test-Path -LiteralPath (Join-Path $p 'service.bat')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $p 'bin\winws.exe')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $p 'lists\list-general.txt')) { return $true }
    $gb = Get-ChildItem -LiteralPath $p -Filter 'general*.bat' -File -ErrorAction SilentlyContinue
    return ($gb.Count -gt 0)
}

Write-Host '====== Выбор папки запрета (zapret-discord-youtube) ======'
$SettingsFile = Join-Path $PSScriptRoot 'settings.txt'
if (Test-Path -LiteralPath $SettingsFile) {
    foreach ($line in [IO.File]::ReadAllLines($SettingsFile)) {
        $t = $line.Trim()
        if ($t -and -not $t.StartsWith('#')) {
            if (Test-ZapretDir $t) {
                Write-Host ('Текущая папка: ' + $t) -ForegroundColor Green
            } else {
                Write-Host ('В settings.txt записан путь "' + $t + '", но запрета там не видно.') -ForegroundColor Yellow
            }
            break
        }
    }
} else {
    Write-Host 'settings.txt пока не создан.' -ForegroundColor DarkYellow
}

while ($true) {
    $inp = (Read-Host 'Вставь ПОЛНЫЙ путь к папке запрета (Enter - выход)').Trim().Trim('"')
    if (-not $inp) { exit 0 }
    if (Test-ZapretDir $inp) {
        try {
            [IO.File]::WriteAllLines($SettingsFile, @(
                '# Путь к папке запрета (zapret-discord-youtube). Менять можно вручную или через change_folder.bat.',
                $inp))
            Write-Host ('Сохранил: ' + $inp) -ForegroundColor Green
            Write-Host ('Файл: ' + $SettingsFile)
            Write-Host 'Если zapret сейчас работает - перезапусти его. При следующем входе в Windows автообновление будет работать уже с этой папкой.'
        } catch {
            Write-Host ('Не удалось записать settings.txt: ' + $_.Exception.Message) -ForegroundColor Red
        }
        $null = Read-Host 'Enter - выход'
        exit 0
    }
    Write-Host 'В этой папке не видно запрета (нет service.bat / general*.bat / bin\winws.exe / lists\list-general.txt). Попробуй ещё раз.' -ForegroundColor Red
}
