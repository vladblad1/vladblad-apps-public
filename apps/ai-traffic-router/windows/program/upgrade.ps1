# Только установленная копия в Program Files. Вход от значка — один отпечаток
# показанного выпуска. Не принимаем пути, адреса, имена команд или архивы пользователя.
param([Parameter(Mandatory=$true)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Expected)
$ErrorActionPreference = 'Stop'
$env:PSModulePath = "$PSHOME\Modules"
$root = [IO.Path]::Combine([Environment]::GetFolderPath('ProgramFiles'), 'AI Traffic Router')
$identity = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or
    $PSScriptRoot -ne $root -or ([IO.File]::GetAttributes($root) -band [IO.FileAttributes]::ReparsePoint)) { exit 10 }
. (Join-Path $root 'system.ps1')
. (Join-Path $root 'update.ps1')
. (Join-Path $root 'trust.ps1')
if ($TrInstallDir -ne $root) { exit 10 }

function Stop-TrUpdateTasks {
    foreach ($task in @($TR.TaskGuard, $TR.TaskService)) {
        Stop-ScheduledTask -TaskPath $TR.TaskPath -TaskName $task | Out-Null
    }
    $deadline = (Get-TrNow) + 15
    foreach ($task in @($TR.TaskGuard, $TR.TaskService)) {
        while ((Get-ScheduledTask -TaskPath $TR.TaskPath -TaskName $task).State -ne 'Ready') {
            if ((Get-TrNow) -ge $deadline) { throw "Не удалось остановить $task." }
            Start-Sleep -Milliseconds 300
        }
    }
}

function Start-TrUpdateTasks {
    $script:Started = Get-TrNow
    foreach ($task in @($TR.TaskService, $TR.TaskGuard)) {
        Start-ScheduledTask -TaskPath $TR.TaskPath -TaskName $task
    }
}

function Test-TrRunningProtection {
    $s = Read-TrJson $TrStatusFile
    $g = Read-TrJson $guardPath
    $since = [Math]::Max([double]$script:Started, [double]((Get-TrNow) - $TR.StatusStale))
    if (-not $s -or -not $g -or $s.updated_unix -lt $since -or $g.updated_unix -lt $since -or
        $s.firewall -ne $cfg.firewall -or $s.boot_gate -ne $cfg.boot_gate -or
        $g.enabled -ne $guardEnabled -or $g.vpn -ne 'up' -or ($guardEnabled -and $g.probe -ne 'ok') -or
        ($g.closed -and @($g.closed).Count -gt 0) -or -not $s.browsers_ok -or
        ($cfg.boot_gate -and $s.gate -notin @('open','skipped'))) { return $false }
    foreach ($task in @($TR.TaskService, $TR.TaskGuard)) {
        if ((Get-ScheduledTask -TaskPath $TR.TaskPath -TaskName $task).State -ne 'Running') { return $false }
    }
    if ($cfg.firewall) {
        if (-not $s.fw_rules_ok -or $s.fw_service -ne 'running' -or $s.fw_profiles_off) { return $false }
        $rules = @($TR.RuleAnthropic)
        if ($s.eleven) { $rules += $TR.RuleEleven }
        foreach ($name in $rules) {
            $rule = Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
            if (-not $rule -or ('' + $rule.Enabled) -ne 'True' -or
                ('' + $rule.Action) -ne 'Block' -or ('' + $rule.Direction) -ne 'Outbound') { return $false }
        }
    }
    return ((Test-TrVpnUp) -and (Test-TrProxy) -eq 'ok')
}

function Wait-TrProtection {
    $until = (Get-TrNow) + 120
    do {
        Start-Sleep -Seconds 2
        if (Test-TrRunningProtection) { return }
    } while ((Get-TrNow) -lt $until)
    throw 'За две минуты не удалось подтвердить работу защиты и прокси Happ.'
}

$attemptStarted = Get-TrNow
$code = 10
$lock = $null; $work = $null
try {
    $lock = Open-TrUpdateLock $root
    if ([IO.File]::Exists((Join-Path $root 'pending-update.txt'))) {
        $code = 13
        throw 'Предыдущее обновление прервано. Для восстановления перезагрузите Windows.'
    }
    $offer = Get-TrCandidate
    $current = Get-TrInstalledVersion $root
    if ((Get-TrOfferHash $offer) -cne $Expected -or -not (Test-TrNewerVersion $offer.version $current)) {
        throw 'Выпуск изменился или уже установлен.'
    }
    $bytes = Get-TrUpdateBytes $offer
    $work = Join-Path $root ('.update-' + [guid]::NewGuid().ToString('N'))
    $staged = Join-Path $work 'new'; $backup = Join-Path $work 'old'
    [void][IO.Directory]::CreateDirectory($staged)
    [void][IO.Directory]::CreateDirectory($backup)
    Expand-TrUpdate $bytes $offer $staged

    $code = 11
    $cfg = Read-TrJson $TrConfigFile
    if (-not $cfg -or $cfg.user_dir -notmatch '\A[A-Za-z]:\\' -or $cfg.user_dir -match '[*?]') {
        throw 'Не удалось прочитать конфигурацию защиты.'
    }
    $guardPath = Join-Path $cfg.user_dir 'guard.json'
    $guardEnabled = Test-TrGuardEnabled $cfg.user_dir
    $script:Started = 0.0
    if (-not (Test-TrRunningProtection)) { throw 'Проверьте работу Happ и защиты перед установкой.' }
    $code = 10
    Invoke-TrUpdateTransaction $root $staged $backup
    $code = 0
} catch {
    $message = $_.Exception.Message
    if ($message.StartsWith('RESTORED:')) { $code = 12 }
    if ($message.StartsWith('ROLLBACK:')) { $code = 13 }
    if ($message.StartsWith('UNCONFIRMED:')) { $code = 15 }
    Write-TrLog (Join-Path $root 'update.log') $message
} finally {
    # Если восстановление не удалось, оставляем копию для ремонта.
    if ($work -and $code -ne 13) {
        Remove-Item -LiteralPath $work -Force -Recurse -ErrorAction SilentlyContinue
    }
    if ($lock) {
        try { Write-TrJson (Join-Path $root 'update-result.json') @{ expected=$Expected; started=$attemptStarted; code=$code } }
        finally { $lock.Dispose() }
    }
}
exit $code
