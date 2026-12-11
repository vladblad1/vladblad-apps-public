# AI Traffic Router для Windows — установка, снятие, переключатели.
# install.cmd зовёт -Stage install, remove.cmd — -Stage remove.
# Части, которым нужны права администратора, запускаются отдельным окном с запросом пароля.

param(
    [ValidateSet('install', 'check', 'system', 'user', 'remove', 'remove-system', 'remove-user', 'set-toggle', 'verify')]
    [string]$Stage = 'install',
    [string]$User = '',
    [string]$UserDir = '',
    [string]$Key = '',
    [string]$Value = '',
    [string]$ResultFile = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'system.ps1')

$Source = $PSScriptRoot
$Backup = '.before-traffic-router'
$Ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Say([string]$m) { Write-Host $m }
function Bad([string]$m) { Write-Host ('СТОП: ' + $m) -ForegroundColor Red }

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Elevated([string]$StageName, [string]$Extra = '') {
    $res = Join-Path $env:TEMP ('ai-traffic-router-' + [guid]::NewGuid().ToString('N') + '.txt')
    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$Source\setup.ps1`" -Stage $StageName -ResultFile `"$res`" $Extra"
    try { Start-Process -FilePath $Ps -ArgumentList $arg -Verb RunAs -Wait } catch { Bad 'пароль администратора не введён — установка остановлена'; return $false }
    if (-not (Test-Path -LiteralPath $res)) { return $false }
    # Первая строка — ok или fail, дальше пояснения (Write-Result)
    $lines = @(Get-Content -LiteralPath $res -Encoding UTF8)
    Remove-Item -LiteralPath $res -Force
    $lines | Select-Object -Skip 1 | ForEach-Object { Say $_ }
    return ($lines.Count -gt 0 -and ('' + $lines[0]).Trim([char]0xFEFF, ' ') -eq 'ok')
}

# ---------- проверка перед установкой ----------

function Test-HappInstalled {
    foreach ($k in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        if (@(Get-ItemProperty -Path $k -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Happ*' }).Count -gt 0) { return $true }
    }
    return @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like 'happ*' }).Count -gt 0
}

function Test-ProxyPort {
    $c = New-Object Net.Sockets.TcpClient
    try { $ar = $c.BeginConnect($TR.ProxyHost, $TR.ProxyPort, $null, $null); return ($ar.AsyncWaitHandle.WaitOne(3000) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

function Invoke-Check {
    $ok = $true
    if (-not (Test-HappInstalled)) { Bad 'Happ не найден. Поставь Happ, подключи VPN и запусти install.cmd ещё раз.'; $ok = $false }
    elseif (-not (Test-ProxyPort)) { Bad "прокси Happ не отвечает на $($TR.ProxyHost):$($TR.ProxyPort). Включи Happ и проверь порт HTTP-прокси в его настройках."; $ok = $false }
    if ($ok -and -not (Test-TrVpnUp)) {
        Say 'Внимание: путь к Anthropic сейчас идёт мимо TUN Happ. Включи в Happ режим TUN — без него нейросети будут закрыты.'
    }
    return $ok
}

# ---------- часть администратора ----------

function Install-System {
    if (-not (Test-IsAdmin)) { throw 'нужны права администратора' }
    $log = @()
    # 1. Программа — в Program Files: туда пишет только администратор, а служба идёт от SYSTEM
    New-Item -ItemType Directory -Force -Path $TrInstallDir, $TrDataDir | Out-Null
    foreach ($f in @('common.ps1', 'system.ps1', 'service.ps1', 'guard.ps1', 'tray.ps1', 'setup.ps1')) {
        Copy-Item -LiteralPath (Join-Path $Source $f) -Destination $TrInstallDir -Force
    }
    $rm = Join-Path (Split-Path $Source -Parent) 'remove.cmd'
    if (Test-Path -LiteralPath $rm) { Copy-Item -LiteralPath $rm -Destination $TrInstallDir -Force }
    Write-TrText (Join-Path $TrInstallDir 'ai-domains.pac') (New-PacScript)

    # 2. Настройки: прежние переключатели сохраняются, путь к папке пользователя — новый
    $cfg = Get-TrConfig
    $cfg.user_dir = $UserDir
    Write-TrJson $TrConfigFile $cfg

    # 3. Ворота в эту загрузку не закрываются: человек уже работает (spec.md, раздел 3)
    $prev = Read-TrJson $TrStatusFile
    $boot = Get-TrBootId
    if ((Get-TrProp $prev 'boot' '') -ne $boot) {
        Write-TrJson $TrStatusFile ([ordered]@{ updated = Get-TrStamp; updated_unix = Get-TrNow; boot = $boot; gate = 'skipped'; gate_since = Get-TrStamp; firewall = $cfg.firewall; boot_gate = $cfg.boot_gate })
    }

    # 4. Задачи Windows: служба от SYSTEM при загрузке, сторож от пользователя при входе
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
    foreach ($t in @($TR.TaskService, $TR.TaskGuard)) {
        Stop-ScheduledTask -TaskPath $TR.TaskPath -TaskName $t -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskPath $TR.TaskPath -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
    }
    Stop-TrScripts @('service.ps1', 'guard.ps1')
    $svcAction = New-ScheduledTaskAction -Execute $Ps -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TrInstallDir\service.ps1`""
    Register-ScheduledTask -TaskPath $TR.TaskPath -TaskName $TR.TaskService -Action $svcAction -Trigger (New-ScheduledTaskTrigger -AtStartup) `
        -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) -Settings $set | Out-Null
    $guardAction = New-ScheduledTaskAction -Execute $Ps -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TrInstallDir\guard.ps1`""
    Register-ScheduledTask -TaskPath $TR.TaskPath -TaskName $TR.TaskGuard -Action $guardAction -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $User) `
        -Principal (New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited) -Settings $set | Out-Null

    # 5. Браузеры: Chrome и Edge открывают сайты нейросетей только через прокси Happ
    $before = Join-Path $TrDataDir 'before.json'
    $saved = @{}
    if (Test-Path -LiteralPath $before) { $saved = ConvertTo-TrHashtable (Read-TrJson $before) }
    $want = Get-ProxyPolicyJson (Get-PacUrl $cfg.pac_mode $TrInstallDir)
    $keys = @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge')
    # Сначала копия прежних политик на диск, потом правка: оборвись установка посередине,
    # снятие всё равно вернёт чужую политику
    foreach ($k in $keys) {
        $old = (Get-ItemProperty -Path $k -Name ProxySettings -ErrorAction SilentlyContinue).ProxySettings
        if (-not $saved.ContainsKey($k) -and -not (Test-TrOurProxyPolicy $old)) { $saved[$k] = $old }
    }
    Write-TrJson $before $saved
    foreach ($k in $keys) {
        # New-Item -Force на существующем ключе стёр бы все политики браузера — создаём только недостающий
        if (-not (Test-Path -Path $k)) { New-Item -Path $k -Force | Out-Null }
        Set-ItemProperty -Path $k -Name ProxySettings -Value $want -Type String
    }

    Start-ScheduledTask -TaskPath $TR.TaskPath -TaskName $TR.TaskService
    Start-ScheduledTask -TaskPath $TR.TaskPath -TaskName $TR.TaskGuard
    $log += 'Службы поставлены и запущены.'
    return $log
}

# Остановить только наши скрипты — по пути в командной строке
function Stop-TrScripts($Files) {
    foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
        foreach ($f in $Files) {
            if ($p.ProcessId -ne $PID -and $p.CommandLine -like "*AI Traffic Router\$f*") { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        }
    }
}

function Remove-System {
    if (-not (Test-IsAdmin)) { throw 'нужны права администратора' }
    foreach ($t in @($TR.TaskService, $TR.TaskGuard)) {
        Stop-ScheduledTask -TaskPath $TR.TaskPath -TaskName $t -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskPath $TR.TaskPath -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
    }
    Stop-TrScripts @('service.ps1', 'guard.ps1', 'tray.ps1')
    Get-NetFirewallRule -Group $TR.RuleGroup -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $saved = ConvertTo-TrHashtable (Read-TrJson (Join-Path $TrDataDir 'before.json'))
    foreach ($k in @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge')) {
        $now = (Get-ItemProperty -Path $k -Name ProxySettings -ErrorAction SilentlyContinue).ProxySettings
        # Трогаем только свою политику: чужую, которую мы не ставили, оставляем как есть
        if (-not (Test-TrOurProxyPolicy $now)) { continue }
        if ($saved.ContainsKey($k) -and $saved[$k]) { Set-ItemProperty -Path $k -Name ProxySettings -Value $saved[$k] -Type String }
        else { Remove-ItemProperty -Path $k -Name ProxySettings -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $TrDataDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $TrInstallDir -Recurse -Force -ErrorAction SilentlyContinue
    return @('Службы, правила брандмауэра и политика браузеров сняты.')
}

function Set-Toggle {
    if (-not (Test-IsAdmin)) { throw 'нужны права администратора' }
    if ($Key -notin @('firewall', 'boot_gate')) { throw "неизвестный переключатель $Key" }
    $cfg = Get-TrConfig
    $cfg[$Key] = ($Value -eq 'True' -or $Value -eq '1')
    Write-TrJson $TrConfigFile $cfg
    return @("$Key = $($cfg[$Key])")
}

# ---------- часть пользователя ----------

# Копия делается один раз: повторная установка не затирает настоящий прежний файл.
# Файла не было — копия пустая, и снятие удалит файл.
function Save-Original([string]$Path) {
    $b = $Path + $Backup
    if (Test-Path -LiteralPath $b) { return }
    if (Test-Path -LiteralPath $Path) { Copy-Item -LiteralPath $Path -Destination $b -Force }
    else { [IO.File]::WriteAllBytes($b, [byte[]]@()) }
}

function Restore-Original([string]$Path) {
    $b = $Path + $Backup
    if (-not (Test-Path -LiteralPath $b)) { return $false }
    if ((Get-Item -LiteralPath $b).Length -eq 0) { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
    else { Copy-Item -LiteralPath $b -Destination $Path -Force }
    Remove-Item -LiteralPath $b -Force
    return $true
}

function Install-User {
    New-Item -ItemType Directory -Force -Path $TrUserDir | Out-Null
    # Claude Code
    $cc = Join-Path $env:USERPROFILE '.claude\settings.json'
    New-Item -ItemType Directory -Force -Path (Split-Path $cc -Parent) | Out-Null
    $text = if (Test-Path -LiteralPath $cc) { [IO.File]::ReadAllText($cc) } else { '' }
    $new = Set-ProxyEnvInJson $text
    if ($null -eq $new) { Say "Внимание: $cc — не JSON-объект, файл не трогаю. Пропиши прокси Happ в Claude Code вручную." }
    else { Save-Original $cc; [IO.File]::WriteAllText($cc, $new, (New-Object Text.UTF8Encoding $false)); Say 'Claude Code: прокси Happ прописан.' }
    # Codex
    $cx = Join-Path $env:USERPROFILE '.codex\.env'
    New-Item -ItemType Directory -Force -Path (Split-Path $cx -Parent) | Out-Null
    $text = if (Test-Path -LiteralPath $cx) { [IO.File]::ReadAllText($cx) } else { '' }
    Save-Original $cx
    [IO.File]::WriteAllText($cx, (Set-ProxyEnvInDotEnv $text), (New-Object Text.UTF8Encoding $false))
    Say 'Codex: прокси Happ прописан.'
    # Значок у часов — при каждом входе и сейчас
    $cmd = "`"$Ps`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TrInstallDir\tray.ps1`""
    Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name $TR.Name -Value $cmd
    Start-Process -FilePath $Ps -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TrInstallDir\tray.ps1`"" -WindowStyle Hidden
}

function Remove-User {
    Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name $TR.Name -ErrorAction SilentlyContinue
    foreach ($p in @((Join-Path $env:USERPROFILE '.claude\settings.json'), (Join-Path $env:USERPROFILE '.codex\.env'))) {
        if (Restore-Original $p) { Say "Вернул прежний файл: $p" }
    }
    Remove-Item -LiteralPath $TrUserDir -Recurse -Force -ErrorAction SilentlyContinue
}

# ---------- проверка после установки (spec.md, раздел 8, проверки 1–3) ----------

function Invoke-Verify {
    # Служба на медленном компьютере стартует до минуты и ещё полминуты ищет адреса ElevenLabs,
    # поэтому ждём её до 2 минут, а не судим по первому взгляду.
    # Файрвол выключен переключателем пользователя — правило и не включится, его не ждём
    $fwWanted = [bool](Get-TrConfig).firewall
    $fresh = $false; $ruleOn = $false
    $until = (Get-TrNow) + 120
    do {
        Start-Sleep -Seconds 3
        $s = Read-TrJson $TrStatusFile
        $fresh = ($null -ne $s -and ((Get-TrNow) - [double](Get-TrProp $s 'updated_unix' 0)) -le $TR.StatusStale)
        $r = Get-NetFirewallRule -Name $TR.RuleAnthropic -ErrorAction SilentlyContinue
        $ruleOn = ($null -ne $r -and ('' + $r.Enabled) -eq 'True')
    } until (($fresh -and ($ruleOn -or -not $fwWanted)) -or (Get-TrNow) -gt $until)
    $good = $true
    if (-not $fresh) { Bad 'служба не пишет состояние'; $good = $false }
    if (-not $fwWanted) { Say 'Файрвол выключен переключателем в окне программы — правило брандмауэра не проверяю.' }
    elseif (-not $ruleOn) { Bad "правило брандмауэра $($TR.RuleAnthropic) не включено"; $good = $false }
    # Первая проверка в свежем процессе PowerShell медленная (загрузка TLS), поэтому до трёх попыток
    for ($i = 0; $i -lt 3; $i++) { $probe = Test-TrProxy; if ($probe -eq 'ok' -or $probe -eq 'auth') { break } }
    if ($probe -ne 'ok') { Bad "проверка через прокси Happ: $probe"; $good = $false }
    if ($good) { Say 'ХОРОШО: защита работает. Значок — у часов справа внизу (может прятаться под стрелкой ^).' }
    elseif ($probe -eq 'auth') { Say 'ПЛОХО: прокси Happ просит пароль. Выключи пароль прокси в настройках Happ и запусти install.cmd ещё раз.' }
    else { Say 'ПЛОХО: установка не закончена. Включи Happ в режиме TUN и запусти install.cmd ещё раз.' }
    return $good
}

# ---------- ход ----------

function Write-Result([bool]$Ok, $Lines) {
    if ($ResultFile) { Set-Content -LiteralPath $ResultFile -Value (@($(if ($Ok) { 'ok' } else { 'fail' })) + @($Lines)) -Encoding UTF8 }
}

switch ($Stage) {
    'check' { if (Invoke-Check) { exit 0 } else { exit 1 } }
    'install' {
        Get-ChildItem -LiteralPath (Split-Path $Source -Parent) -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
        if (-not (Invoke-Check)) { exit 1 }
        Say 'Сейчас Windows спросит разрешение для администратора — нажми «Да».'
        $who = "$env:USERDOMAIN\$env:USERNAME"
        if (-not (Invoke-Elevated 'system' "-User `"$who`" -UserDir `"$TrUserDir`"")) { Bad 'часть администратора не установилась'; exit 1 }
        Install-User
        if (Invoke-Verify) { exit 0 } else { exit 1 }
    }
    'system' { try { Write-Result $true (Install-System) } catch { Write-Result $false @("ошибка: $($_.Exception.Message)") } }
    'remove' {
        Say 'Сейчас Windows спросит разрешение для администратора — нажми «Да».'
        Remove-User
        Stop-TrScripts @('tray.ps1')
        if (Invoke-Elevated 'remove-system') { Say 'AI Traffic Router снят.' } else { Bad 'часть администратора не снята' }
        Say 'Пароль прокси Happ программа не трогала.'
    }
    'remove-system' { try { Write-Result $true (Remove-System) } catch { Write-Result $false @("ошибка: $($_.Exception.Message)") } }
    'set-toggle' { try { Write-Result $true (Set-Toggle) } catch { Write-Result $false @("ошибка: $($_.Exception.Message)") } }
    'verify' { if (Invoke-Verify) { exit 0 } else { exit 1 } }
}
