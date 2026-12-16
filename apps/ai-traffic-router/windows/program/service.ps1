# AI Traffic Router для Windows — служба (запускается от SYSTEM при загрузке Windows).
# Делает три вещи (spec.md, разделы 2–4):
# 1. файрвол: два правила брандмауэра Windows не пускают запросы к Anthropic и ElevenLabs
#    ни через одну сетевую карту, кроме TUN Happ; список карт перечитывается каждые 2 секунды;
# 2. ворота при загрузке: пока Happ не заработал устойчиво, программы нейросетей закрываются сразу;
# 3. адреса ElevenLabs: раз в минуту спрашивает DNS и копит адреса 30 дней.

# Если Windows перезагрузили в середине замены, сначала возвращаем прежние файлы.
if ([IO.File]::Exists((Join-Path $PSScriptRoot 'pending-update.txt'))) {
    . (Join-Path $PSScriptRoot 'update.ps1')
    if (Restore-TrInterruptedUpdate $PSScriptRoot) {
        . (Join-Path $PSScriptRoot 'service.ps1')
        exit
    }
}
. (Join-Path $PSScriptRoot 'system.ps1')

New-Item -ItemType Directory -Force -Path $TrDataDir | Out-Null
$ElevenFile = Join-Path $TrDataDir 'eleven.json'

function Log([string]$m) { Write-TrLog $TrServiceLog $m }

# ---------- брандмауэр ----------

$script:LastPlan = ''
$script:RulesOk = $false

function Set-TrRule([string]$Name, [string]$Display, $Part, $Ifaces) {
    $enabled = if ($Part.Enabled) { 'True' } else { 'False' }
    $rule = Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue
    if (-not $rule) {
        # Правило без адресов не создаём: пустой список Windows понимает как «любой адрес»
        if (@($Part.Remote).Count -eq 0 -or @($Ifaces).Count -eq 0) { return }
        New-NetFirewallRule -Name $Name -DisplayName $Display -Group $TR.RuleGroup -Direction Outbound -Action Block `
            -Profile Any -RemoteAddress $Part.Remote -InterfaceAlias $Ifaces -Enabled $enabled -ErrorAction Stop | Out-Null
        return
    }
    if ($Part.Enabled) {
        Set-NetFirewallRule -Name $Name -RemoteAddress $Part.Remote -InterfaceAlias $Ifaces -Enabled True -ErrorAction Stop
    } else {
        Set-NetFirewallRule -Name $Name -Enabled False -ErrorAction Stop
    }
}

function Update-TrFirewall($Config, $ElevenList) {
    $plan = Get-FirewallPlan (Get-TrAdapters) $ElevenList ([bool]$Config.firewall)
    $key = ($plan | ConvertTo-Json -Depth 5 -Compress)
    if ($key -ne $script:LastPlan) {
        try {
            Set-TrRule $TR.RuleAnthropic 'AI Traffic Router: Anthropic только через Happ' $plan.Anthropic $plan.Block
            Set-TrRule $TR.RuleEleven 'AI Traffic Router: ElevenLabs только через Happ' $plan.Eleven $plan.Block
            $script:LastPlan = $key
            $script:RulesOk = $true
            Log ("файрвол: под запретом " + ($plan.Block -join ', ') + "; TUN: " + ($plan.Tun -join ', ') +
                 "; Anthropic " + $plan.Anthropic.Enabled + ", ElevenLabs " + $plan.Eleven.Enabled + " (" + @($plan.Eleven.Remote).Count + " адр.)")
        } catch {
            $script:RulesOk = $false
            Log ("файрвол: ошибка " + $_.Exception.Message)
        }
    }
    return $plan
}

function Get-TrFirewallHealth {
    $svc = 'stopped'
    try { $svc = ('' + (Get-Service mpssvc -ErrorAction Stop).Status).ToLowerInvariant() } catch { }
    $off = @()
    try { $off = @(Get-NetFirewallProfile -ErrorAction Stop | Where-Object { -not $_.Enabled } | ForEach-Object { '' + $_.Name }) } catch { }
    return @{ Service = $svc; ProfilesOff = $off }
}

# ---------- ElevenLabs ----------

function Update-TrEleven($Seen) {
    $got = @()
    foreach ($h in $TR.ElevenHosts) {
        try { $got += @([Net.Dns]::GetHostAddresses($h) | ForEach-Object { $_.IPAddressToString }) } catch { }
    }
    $new = Merge-ElevenAddresses $Seen $got (Get-TrNow)
    try { Write-TrJson $ElevenFile $new } catch { }
    return @{ Seen = $new; Resolved = (@($got | Where-Object { Test-ElevenAddressUsable $_ }).Count -gt 0) }
}

# ---------- браузеры ----------

function Test-TrBrowserPolicy([string]$PacUrl) {
    $want = Get-ProxyPolicyJson $PacUrl
    foreach ($k in @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge')) {
        $v = (Get-ItemProperty -Path $k -Name ProxySettings -ErrorAction SilentlyContinue).ProxySettings
        if ($v -ne $want) { return $false }
    }
    return $true
}

# Запасной способ PAC (pac_mode = server): отдаёт ai-domains.pac на 127.0.0.1
$script:Pac = $null
function Start-TrPacServer {
    try {
        $script:Pac = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $TR.PacPort)
        $script:Pac.Start()
    } catch { $script:Pac = $null; Log ("PAC-сервер не запустился: " + $_.Exception.Message) }
}
function Invoke-TrPacServer {
    if (-not $script:Pac) { return }
    while ($script:Pac.Pending()) {
        $c = $script:Pac.AcceptTcpClient()
        try {
            $s = $c.GetStream(); $s.ReadTimeout = 500
            $buf = New-Object byte[] 2048
            try { [void]$s.Read($buf, 0, $buf.Length) } catch { }
            $body = [Text.Encoding]::UTF8.GetBytes((New-PacScript))
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/x-ns-proxy-autoconfig`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
            $s.Write($head, 0, $head.Length); $s.Write($body, 0, $body.Length)
        } catch { } finally { $c.Close() }
    }
}

# ---------- главный цикл ----------

$boot = Get-TrBootId
$prev = Read-TrJson $TrStatusFile
$config = Get-TrConfig
$gate = Get-StartGateStatus $prev $boot ([bool]$config.boot_gate)
$gateSince = if ($gate -eq (Get-TrProp $prev 'gate') -and (Get-TrProp $prev 'boot') -eq $boot) { Get-TrProp $prev 'gate_since' (Get-TrStamp) } else { Get-TrStamp }
$wasGateEnabled = [bool]$config.boot_gate
Log ("служба запущена; загрузка $boot; ворота: $gate")

$seen = ConvertTo-TrHashtable (Read-TrJson $ElevenFile)
$stab = @{ Streak = 0; FirstOk = $null; Stable = $false }
$vpnUp = $false; $probe = 'none'
$nextSlow = 0.0; $nextProbe = 0.0; $nextEleven = 0.0
$plan = $null; $fwHealth = @{ Service = 'running'; ProfilesOff = @() }
$lastTick = Get-TrNow; $bootCheckUntil = 0.0
if ($config.pac_mode -eq 'server') { Start-TrPacServer }

while ($true) {
    $now = Get-TrNow
    # Цикл стоял дольше 20 секунд — компьютер спал или «выключался» быстрым запуском,
    # а служба проспала это вместе с Windows. Минуту сверяем номер загрузки: событие
    # о запуске попадает в журнал не сразу.
    if ($now - $lastTick -gt 20) { $bootCheckUntil = $now + 60 }
    $lastTick = $now

    if ($now -ge $nextSlow) {
        $nextSlow = $now + 2
        $config = Get-TrConfig
        if ($now -lt $bootCheckUntil) {
            $newBoot = Get-TrBootId
            if ($newBoot -ne $boot) {
                $boot = $newBoot; $bootCheckUntil = 0.0
                if ([bool]$config.boot_gate) {
                    $gate = 'closed'; $gateSince = Get-TrStamp; $stab = @{ Streak = 0; FirstOk = $null; Stable = $false }
                    Log "новая загрузка $boot (быстрый запуск Windows): ворота закрыты"
                }
            }
        }
        # Ворота включили посреди работы — действуют со следующей загрузки, как при установке
        if ([bool]$config.boot_gate -and -not $wasGateEnabled) { $gate = 'skipped'; $gateSince = Get-TrStamp; Log 'ворота включены: заработают со следующей загрузки' }
        if (-not [bool]$config.boot_gate -and $gate -ne 'off') { $gate = 'off'; $gateSince = Get-TrStamp; Log 'ворота выключены' }
        $wasGateEnabled = [bool]$config.boot_gate
        if ($now -ge $nextEleven) {
            $r = Update-TrEleven $seen
            $seen = $r.Seen
            $nextEleven = $now + $(if ($r.Resolved) { $TR.ElevenEvery } else { $TR.ElevenRetry })
        }
        $plan = Update-TrFirewall $config @($seen.Keys)
        $fwHealth = Get-TrFirewallHealth
        $pacUrl = Get-PacUrl $config.pac_mode $TrInstallDir
        $status = [ordered]@{
            updated = Get-TrStamp; updated_unix = $now; pid = $PID; boot = $boot
            gate = $gate; gate_since = $gateSince
            firewall = [bool]$config.firewall; boot_gate = [bool]$config.boot_gate
            fw_rules_ok = $script:RulesOk; fw_service = $fwHealth.Service; fw_profiles_off = $fwHealth.ProfilesOff
            ifaces_blocked = $plan.Block; tun = $plan.Tun
            eleven = @($seen.Keys | Sort-Object)
            pac_mode = $config.pac_mode; browsers_ok = (Test-TrBrowserPolicy $pacUrl)
        }
        try { Write-TrJson $TrStatusFile $status } catch { Log ("не записал состояние: " + $_.Exception.Message) }
    }

    Invoke-TrPacServer

    if ($gate -eq 'closed') {
        foreach ($p in Get-TrTargetProcesses) {
            try { Stop-Process -Id $p.Pid -Force -ErrorAction Stop; Log ("ворота закрыты: закрыл " + $p.Target.Name + " (" + $p.Path + ")") } catch { }
        }
        if ($now -ge $nextProbe) {
            $nextProbe = $now + 1
            $vpnUp = Test-TrVpnUp
            $probe = if ($vpnUp) { Test-TrProxy } else { 'vpn-down' }
            $now = Get-TrNow   # проверка идёт до 2,5 секунды: время — после её конца
            if ($vpnUp) { $vpnUp = Test-TrVpnUp }
            $stab = Update-Stability $stab ($vpnUp -and $probe -eq 'ok') $now
            $userDir = '' + $config.user_dir
            $decision = Get-GateDecision @{
                Enabled = [bool]$config.boot_gate; Status = $gate; Now = $now; LogonAt = (Get-TrLogonTime)
                GuardRequired = (Test-TrGuardEnabled $userDir); GuardAlive = (Test-TrGuardAlive)
                VpnUp = $vpnUp; Stable = $stab.Stable
            }
            if ($decision -ne $gate) { $gate = $decision; $gateSince = Get-TrStamp; Log ("ворота: $gate") }
        }
        Start-Sleep -Milliseconds 100
    } else {
        Start-Sleep -Milliseconds 500
    }
}
