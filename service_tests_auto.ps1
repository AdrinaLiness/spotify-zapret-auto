# ============================================================
#  service_tests_auto.ps1 - автоматизация РОДНОЙ проверки запрета
#  Ничего не решает сама: запускает service.bat и нажимает:
#    12 (Run Tests) -> 1 (Standard tests) -> 1 (All configs)
#  запрет сам тестирует все конфиги и пишет "Best config: X.bat";
#  потом скрипт на главном меню жмёт 1 (Install Service) и вводит
#  номер выбранного запретом конфига из списка "Pick one of the
#  options". Если что-то пошло не так - открывает service.bat
#  окном, чтобы доделать руками (12 -> 1 -> 1, потом 1 и номер).
#  Вызывается install_zapret.ps1. Версия пакета: 1.7
# ============================================================
param([string]$ZapretDir = '')

$ErrorActionPreference = 'Continue'
if (-not $ZapretDir) { $ZapretDir = (Get-Location).Path }

function Write-Info([string]$m, $color = 'Gray') {
    try { Write-Host ('[service-auto] ' + $m) -ForegroundColor $color }
    catch { Write-Host ('[service-auto] ' + $m) }
}

function Manual-Fallback([string]$reason) {
    Write-Info ('АВТОМАТИКА НЕ СМОГЛА: ' + $reason) 'Yellow'
    Write-Info 'Открываю service.bat окном - доделай руками: 12 (Run Tests) -> 1 -> 1, потом 1 (Install Service) и номер варианта.' 'Yellow'
    Start-Process -FilePath $env:ComSpec -ArgumentList @('/d', '/k', 'service.bat') -WorkingDirectory $ZapretDir
    exit 2
}

$svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.Status -ne 'Running') { try { Start-Service -Name 'zapret' -ErrorAction SilentlyContinue } catch { } }
    $cur = $null
    try { $cur = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube' } catch { }
    Write-Info ('Служба zapret уже установлена - ок. Стратегия (выбрал сам запрет): ' + $cur) 'Green'
    exit 0
}

$bat = Join-Path $ZapretDir 'service.bat'
if (-not (Test-Path -LiteralPath $bat)) { Write-Info 'service.bat не найден в папке запрета' 'Red'; exit 1 }

Write-Info 'Запускаю родную проверку запрета: 12 (Run Tests) -> 1 (Standard tests) -> 1 (All configs)...' 'Cyan'

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $env:ComSpec
$psi.Arguments = '/d /c service.bat'
$psi.WorkingDirectory = $ZapretDir
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$enc = [Text.Encoding]::GetEncoding(866)
$psi.StandardOutputEncoding = $enc
$psi.StandardErrorEncoding = $enc

$proc = [System.Diagnostics.Process]::Start($psi)
$procIn = $proc.StandardInput

$state = [hashtable]::Synchronized(@{
    Best    = $null
    Num     = 0
    Last    = ''
    LastAt  = [DateTime]::UtcNow
    SawPick = $false
    Lines   = New-Object System.Collections.Generic.List[string]
})

function Send-Key([string]$s) {
    try {
        $procIn.WriteLine($s)
        $procIn.Flush()
        Write-Info ('> нажимаю: ' + $s) 'Cyan'
    } catch { }
}

$evOut = Register-ObjectEvent -InputObject $proc -EventName 'OutputDataReceived' -MessageData $state -Action {
    $d = $EventArgs.Data
    if ($null -eq $d) { return }
    $l = ($d -replace '\x1b\[[0-9;]*[A-Za-z]', '').Trim()
    if (-not $l) { return }
    $st = $Event.MessageData
    $st.Last = $l
    $st.LastAt = [DateTime]::UtcNow
    try { $st.Lines.Add($l) } catch { }
    if ($l -match '(?i)best\s+config\s*:\s*(.+?\.bat)') { $st.Best = $Matches[1].Trim() }
    if ($l -match '(?i)pick one of the options') { $st.SawPick = $true }
    if ($st.Best -and -not $st.Num -and $l -match '^\s{0,4}(\d{1,2})\.\s*(.+\.bat)\s*$') {
        if ($Matches[2].Trim() -ieq $st.Best) { $st.Num = [int]$Matches[1] }
    }
}

try {
    $proc.BeginOutputReadLine()

    # ---- фаза 1: меню -> тесты (12 -> 1 -> 1) ----
    Start-Sleep -Seconds 3
    Send-Key '12'
    Start-Sleep -Seconds 5
    Send-Key '1'
    Start-Sleep -Seconds 5
    Send-Key '1'
    Write-Info 'Запрет проверяет ВСЕ конфиги - это долго (5-15 минут), окна не закрывай...' 'Yellow'

    $start = [DateTime]::UtcNow
    $deadline = $start.AddMinutes(25)
    $lastBeat = $start
    $nudged = 0
    while (-not $state.Best -and -not $proc.HasExited -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 800
        if (([DateTime]::UtcNow - $lastBeat).TotalSeconds -gt 60) {
            Write-Info ('...проверка ещё идёт (' + [int]([DateTime]::UtcNow - $start).TotalSeconds + ' сек)...') 'DarkGray'
            $lastBeat = [DateTime]::UtcNow
        }
        # подстраховка: вывода давно нет - возможно, ждёт пауза (Press any key)
        if (([DateTime]::UtcNow - $state.LastAt).TotalSeconds -gt 120 -and $nudged -lt 2) {
            Send-Key ''
            $nudged++
        }
    }
    if ($proc.HasExited) { Manual-Fallback 'service.bat закрылся во время проверки' }
    if (-not $state.Best) { Manual-Fallback 'не дождался "Best config" за 25 минут' }

    Write-Info ('Запрет сам выбрал лучший конфиг: ' + $state.Best) 'Green'
    Start-Sleep -Seconds 4

    # ---- фаза 2: Install Service (1) и номер лучшего конфига ----
    $state.SawPick = $false
    $sent = 0
    while (-not $state.SawPick -and $sent -lt 4 -and -not $proc.HasExited) {
        Send-Key '1'
        $sent++
        Start-Sleep -Seconds 6
    }
    if ($proc.HasExited) { Manual-Fallback 'service.bat закрылся при установке службы' }
    if (-not $state.SawPick) { Manual-Fallback 'не попал в меню Install Service (Pick one of the options)' }

    $waitNum = [DateTime]::UtcNow.AddSeconds(30)
    while (-not $state.Num -and [DateTime]::UtcNow -lt $waitNum -and -not $proc.HasExited) {
        Start-Sleep -Milliseconds 500
    }
    if (-not $state.Num) { Manual-Fallback ('не нашёл "' + $state.Best + '" в списке вариантов') }

    Write-Info ('Выбираю в списке №' + $state.Num + ' (' + $state.Best + ') - службу ставит сам service.bat...') 'Cyan'
    Send-Key ([string]$state.Num)

    # ---- фаза 3: ждём появления службы, выходим из меню ----
    $okDeadline = [DateTime]::UtcNow.AddSeconds(90)
    while ([DateTime]::UtcNow -lt $okDeadline -and -not $proc.HasExited) {
        Start-Sleep -Seconds 2
        $s2 = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if ($s2) { break }
    }
    try { Send-Key '0' } catch { }
    Start-Sleep -Seconds 2

    $svc2 = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if (-not $svc2) { Manual-Fallback 'служба zapret так и не появилась (номер мог не дойти)' }
    if ($svc2.Status -ne 'Running') {
        try { Start-Service -Name 'zapret' -ErrorAction SilentlyContinue } catch { }
        Start-Sleep -Seconds 4
    }
    $cur = $null
    try { $cur = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube' } catch { }
    $fin = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($fin -and $fin.Status -eq 'Running') {
        Write-Info ('ГОТОВО: служба zapret работает. Лучший конфиг выбрал сам запрет: ' + $cur) 'Green'
        exit 0
    }
    Manual-Fallback ('служба есть, но не запустилась (стратегия: ' + $cur + ')')
} finally {
    try { Unregister-Event -SourceIdentifier $evOut.Name -ErrorAction SilentlyContinue } catch { }
    try { if (-not $proc.HasExited) { $proc.Kill() } } catch { }
    try { $proc.Dispose() } catch { }
}
