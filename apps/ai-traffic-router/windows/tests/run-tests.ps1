# Тесты чистой логики AI Traffic Router для Windows. Без Pester и без прав администратора.
# Запуск: powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
# (или pwsh на любой системе). Выход 0 — всё прошло.

. (Join-Path (Split-Path $PSScriptRoot -Parent) 'program\common.ps1')

$script:Fail = 0; $script:Pass = 0
function Check([string]$Name, [bool]$Cond) {
    if ($Cond) { $script:Pass++ } else { $script:Fail++; Write-Host "ПРОВАЛ: $Name" -ForegroundColor Red }
}
function A($n, $d) { [pscustomobject]@{ Name = $n; Description = $d; Type = 'Ethernet' } }

# --- устойчивость Happ: 3 удачи подряд и 15 секунд, любая неудача сбрасывает ---
$s = @{ Streak = 0; FirstOk = $null; Stable = $false }
$s = Update-Stability $s $true 100; Check 'первая удача — ещё не устойчиво' (-not $s.Stable -and $s.Streak -eq 1 -and $s.FirstOk -eq 100)
$s = Update-Stability $s $true 105
$s = Update-Stability $s $true 110; Check 'три удачи за 10 с — ещё не устойчиво' (-not $s.Stable)
$s = Update-Stability $s $true 115; Check 'четыре удачи за 15 с — устойчиво' $s.Stable
$s = Update-Stability $s $false 116; Check 'неудача сбрасывает' (-not $s.Stable -and $s.Streak -eq 0)
$s = Update-Stability $s $true 200; $s = Update-Stability $s $true 201; $s = Update-Stability $s $true 230
Check 'три удачи за 30 с — устойчиво' $s.Stable
$s = Update-Stability $null $true 5000; Check 'с пустого состояния — счёт 1' ($s.Streak -eq 1 -and -not $s.Stable)

# --- [ordered] из сторожа читается как словарь ---
$o = [ordered]@{ Name = 'Claude'; Path = 'C:\Users\user\AppData\Local\AnthropicClaude\claude.exe'; Aumid = $null }
Check '[ordered]: путь доходит до запуска' ((Get-RelaunchCommand $o).File -eq $o.Path)
$o2 = [ordered]@{ Name = 'ChatGPT'; Path = 'x'; Aumid = 'OpenAI.ChatGPT-Desktop_abc!ChatGPT' }
Check '[ordered]: Store — через AppsFolder' ((Get-RelaunchCommand $o2).Args -eq 'shell:AppsFolder\OpenAI.ChatGPT-Desktop_abc!ChatGPT')
Check '[ordered]: без повторов' (@(Add-ClosedItem (Add-ClosedItem @() $o) $o).Count -eq 1)

# --- ворота при загрузке ---
$base = @{ Enabled = $true; Status = 'closed'; Now = 1000; LogonAt = 900; GuardRequired = $true; GuardAlive = $true; VpnUp = $true; Stable = $true }
Check 'всё готово — открыть' ((Get-GateDecision $base) -eq 'open')
$x = $base.Clone(); $x.LogonAt = 990; Check 'меньше 30 с после входа — закрыто' ((Get-GateDecision $x) -eq 'closed')
$x = $base.Clone(); $x.LogonAt = $null; Check 'никто не вошёл — закрыто' ((Get-GateDecision $x) -eq 'closed')
$x = $base.Clone(); $x.GuardAlive = $false; Check 'сторож не жив — закрыто' ((Get-GateDecision $x) -eq 'closed')
$x = $base.Clone(); $x.GuardAlive = $false; $x.GuardRequired = $false; Check 'сторож выключен — не ждём его' ((Get-GateDecision $x) -eq 'open')
$x = $base.Clone(); $x.VpnUp = $false; Check 'Happ лежит — закрыто' ((Get-GateDecision $x) -eq 'closed')
$x = $base.Clone(); $x.Stable = $false; Check 'Happ не устойчив — закрыто' ((Get-GateDecision $x) -eq 'closed')
$x = $base.Clone(); $x.Status = 'open'; $x.VpnUp = $false; Check 'открытые ворота не закрываются до перезагрузки' ((Get-GateDecision $x) -eq 'open')
$x = $base.Clone(); $x.Enabled = $false; Check 'выключено — off' ((Get-GateDecision $x) -eq 'off')
Check 'та же загрузка, было открыто — открыто' ((Get-StartGateStatus @{ boot = 'b1'; gate = 'open' } 'b1' $true) -eq 'open')
Check 'та же загрузка, было пропущено — пропущено' ((Get-StartGateStatus @{ boot = 'b1'; gate = 'skipped' } 'b1' $true) -eq 'skipped')
Check 'новая загрузка — закрыто' ((Get-StartGateStatus @{ boot = 'b1'; gate = 'open' } 'b2' $true) -eq 'closed')
Check 'нет файла — закрыто' ((Get-StartGateStatus $null 'b2' $true) -eq 'closed')

# --- адреса ElevenLabs ---
$day = 86400
$seen = @{ '203.0.113.5' = 0; '203.0.113.6' = (31 * $day - 10) }
$m = Merge-ElevenAddresses $seen @('203.0.113.7', '198.18.0.4', '127.0.0.1', '10.1.2.3', '192.168.1.1', '172.20.0.1', '::1', 'fe80::1', 'fd00::5', '2001:db8::9') (31 * $day)
Check 'старше 30 дней — убран' (-not $m.ContainsKey('203.0.113.5'))
Check 'свежий — оставлен' $m.ContainsKey('203.0.113.6')
Check 'новый — добавлен' $m.ContainsKey('203.0.113.7')
Check 'IPv6 — добавлен' $m.ContainsKey('2001:db8::9')
foreach ($bad in @('198.18.0.4', '127.0.0.1', '10.1.2.3', '192.168.1.1', '172.20.0.1', '::1', 'fe80::1', 'fd00::5')) { Check "служебный $bad не берётся" (-not $m.ContainsKey($bad)) }

# --- правила брандмауэра ---
$ad = @(
    (A 'Ethernet' 'Intel(R) Ethernet Connection'),
    (A 'Wi-Fi' 'Intel(R) Wi-Fi 6 AX201'),
    (A 'happ-tun' 'Wintun Userspace Tunnel'),
    (A 'vEthernet (WSL)' 'Hyper-V Virtual Ethernet Adapter'),
    (A 'vEthernet (Default Switch)' 'Hyper-V Virtual Ethernet Adapter #2'),
    (A 'Teredo Tunneling Pseudo-Interface' 'Teredo Tunneling Pseudo-Interface'),
    [pscustomobject]@{ Name = 'Loopback Pseudo-Interface 1'; Description = 'Software Loopback Interface 1'; Type = 'Loopback' }
)
$p = Get-FirewallPlan $ad @('203.0.113.7') $true
Check 'TUN Happ не под запретом' ($p.Block -notcontains 'happ-tun' -and $p.Tun -contains 'happ-tun')
Check 'Wi-Fi под запретом' ($p.Block -contains 'Wi-Fi')
Check 'WSL под запретом' ($p.Block -contains 'vEthernet (WSL)')
Check 'Teredo под запретом' ($p.Block -contains 'Teredo Tunneling Pseudo-Interface')
Check 'петля не в списке' ($p.Block -notcontains 'Loopback Pseudo-Interface 1')
Check 'Anthropic включено' $p.Anthropic.Enabled
Check 'Anthropic — обе сети' (($p.Anthropic.Remote -join ',') -eq '160.79.104.0/23,2607:6bc0::/48')
Check 'ElevenLabs включено' $p.Eleven.Enabled
$p = Get-FirewallPlan $ad @() $true
Check 'пустой список ElevenLabs — правило выключено, а не «любой адрес»' (-not $p.Eleven.Enabled)
$p = Get-FirewallPlan @((A 'happ-tun' 'Wintun Userspace Tunnel')) @('203.0.113.7') $true
Check 'нет карт под запрет — правила выключены' (-not $p.Anthropic.Enabled -and -not $p.Eleven.Enabled)
$p = Get-FirewallPlan $ad @('203.0.113.7') $false
Check 'файрвол выключен — правила выключены' (-not $p.Anthropic.Enabled -and -not $p.Eleven.Enabled)
Check 'sing-box — это TUN' (Test-IsTunAdapter (A 'tun0' 'sing-box TUN'))
Check 'просто «tunnel» — не TUN Happ' (-not (Test-IsTunAdapter (A 'isatap' 'Microsoft ISATAP Tunnel Adapter')))

# --- программы нейросетей ---
Check 'Claude из AppData' ($null -ne (Find-TrTarget 'C:\Users\user\AppData\Local\AnthropicClaude\app-1.0.0\claude.exe'))
Check 'Claude из Store' ($null -ne (Find-TrTarget 'C:\Program Files\WindowsApps\Claude_1.0.0.0_x64__abc\app\claude.exe'))
Check 'Claude Code в терминале — не трогаем' ($null -eq (Find-TrTarget 'C:\Users\user\AppData\Roaming\npm\node_modules\@anthropic-ai\claude-code\claude.exe'))
Check 'Codex computer-use' ($null -ne (Find-TrTarget 'C:\Users\user\.codex\computer-use\helper.exe'))
Check 'блокнот — не нейросеть' ($null -eq (Find-TrTarget 'C:\Windows\System32\notepad.exe'))
Check 'имя пакета Store' ((Get-StorePackageFullName 'C:\Program Files\WindowsApps\Claude_1.0.0.0_x64__abc\app\claude.exe') -eq 'Claude_1.0.0.0_x64__abc')
$r = Get-RelaunchCommand @{ Aumid = 'Claude_abc!App'; Path = 'x' }
Check 'Store запускается через shell:AppsFolder' ($r.File -eq 'explorer.exe' -and $r.Args -eq 'shell:AppsFolder\Claude_abc!App')
$l = Add-ClosedItem @() @{ Name = 'Claude'; Path = 'C:\a.exe'; Aumid = $null }
$l = Add-ClosedItem $l @{ Name = 'Claude'; Path = 'C:\a.exe'; Aumid = $null }
Check 'закрытая программа запоминается один раз' (@($l).Count -eq 1)

# --- PAC ---
$pac = New-PacScript
Check 'PAC: прокси Happ' ($pac.Contains('return "PROXY 127.0.0.1:10809";'))
Check 'PAC: все 26 доменов' ((@($TR.Domains | Where-Object { $pac.Contains('"' + $_ + '"') })).Count -eq 26)
Check 'PAC: остальное напрямую' ($pac.Contains('return "DIRECT";'))
$u = Get-PacUrl 'data' 'C:\Program Files\AI Traffic Router'
Check 'PAC внутри адреса раскодируется обратно' ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($u.Substring($u.IndexOf(',') + 1))) -eq $pac)
Check 'PAC файлом' ((Get-PacUrl 'file' 'C:\Program Files\AI Traffic Router') -eq 'file:///C:/Program Files/AI Traffic Router/ai-domains.pac')
$pol = Get-ProxyPolicyJson 'data:x' | ConvertFrom-Json
Check 'политика браузеров' ($pol.ProxyMode -eq 'pac_script' -and $pol.ProxyPacUrl -eq 'data:x' -and $pol.ProxyPacMandatory -eq $true)

# --- Claude Code и Codex ---
$deep = '{"a":{"b":{"c":{"d":{"e":[1,2,{"f":"g"}]}}}},"env":{"KEEP":"1","HTTPS_PROXY":"old"},"model":"x"}'
$out = Set-ProxyEnvInJson $deep | ConvertFrom-Json
Check 'вложенность 5 уровней цела' ($out.a.b.c.d.e[2].f -eq 'g')
Check 'чужая переменная цела' ($out.env.KEEP -eq '1')
Check 'прокси прописан' ($out.env.HTTPS_PROXY -eq 'http://127.0.0.1:10809' -and $out.env.HTTP_PROXY -eq 'http://127.0.0.1:10809' -and $out.env.NO_PROXY -eq 'localhost,127.0.0.1,::1')
Check 'прочие ключи целы' ($out.model -eq 'x')
Check 'пустой файл — новый объект' ((Set-ProxyEnvInJson '' | ConvertFrom-Json).env.HTTPS_PROXY -eq 'http://127.0.0.1:10809')
Check 'не JSON — не трогаем' ($null -eq (Set-ProxyEnvInJson '{broken'))
Check 'массив вместо объекта — не трогаем' ($null -eq (Set-ProxyEnvInJson '[1,2]'))
$again = Set-ProxyEnvInJson (Set-ProxyEnvInJson $deep)
Check 'повторная установка ничего не меняет' ($again -eq (Set-ProxyEnvInJson $deep))
$envText = Set-ProxyEnvInDotEnv "OPENAI_KEY=abc`nHTTPS_PROXY=old`n"
Check '.env: свой ключ цел' ($envText.Contains('OPENAI_KEY=abc'))
Check '.env: старый прокси убран' (-not $envText.Contains('HTTPS_PROXY=old'))
Check '.env: прокси один раз' (([regex]::Matches($envText, 'HTTPS_PROXY=')).Count -eq 1)

# --- значок ---
$now = 5000
$okStatus = @{ updated_unix = $now; fw_service = 'running'; fw_profiles_off = @(); firewall = $true; boot_gate = $true; eleven = @('203.0.113.7'); browsers_ok = $true }
$okGuard = @{ updated_unix = $now; enabled = $true; vpn = 'up'; probe = 'ok' }
Check 'нет данных — серый' ((Get-IconState $null $null $now).Color -eq 'grey')
Check 'всё в порядке — зелёный' ((Get-IconState $okStatus $okGuard $now).Color -eq 'green')
$x = $okStatus.Clone(); $x.updated_unix = $now - 60; Check 'служба молчит — красный' ((Get-IconState $x $okGuard $now).Color -eq 'red')
$x = $okStatus.Clone(); $x.fw_service = 'stopped'; Check 'брандмауэр Windows остановлен — красный' ((Get-IconState $x $okGuard $now).Color -eq 'red')
$x = $okStatus.Clone(); $x.fw_profiles_off = @('Public'); Check 'профиль брандмауэра выключен — красный' ((Get-IconState $x $okGuard $now).Color -eq 'red')
$g = $okGuard.Clone(); $g.vpn = 'down'; Check 'Happ лежит — оранжевый' ((Get-IconState $okStatus $g $now).Color -eq 'orange')
$g = $okGuard.Clone(); $g.probe = 'auth'; $st = Get-IconState $okStatus $g $now
Check 'пароль прокси — оранжевый с подсказкой' ($st.Color -eq 'orange' -and ($st.Reasons -join ' ').Contains('выключи его в настройках Happ'))
$x = $okStatus.Clone(); $x.firewall = $false; Check 'файрвол выключен — оранжевый' ((Get-IconState $x $okGuard $now).Color -eq 'orange')
$x = $okStatus.Clone(); $x.eleven = @(); Check 'нет адресов ElevenLabs — оранжевый' ((Get-IconState $x $okGuard $now).Color -eq 'orange')
$g = $okGuard.Clone(); $g.enabled = $false; Check 'сторож выключен — оранжевый' ((Get-IconState $okStatus $g $now).Color -eq 'orange')

# --- своя политика браузера узнаётся, чужая — нет (снятие трогает только свою) ---
Check 'своя: data-PAC' (Test-TrOurProxyPolicy (Get-ProxyPolicyJson (Get-PacUrl 'data' '')))
Check 'своя: файл PAC' (Test-TrOurProxyPolicy (Get-ProxyPolicyJson (Get-PacUrl 'file' 'C:\Program Files\AI Traffic Router')))
Check 'своя: сервер PAC' (Test-TrOurProxyPolicy (Get-ProxyPolicyJson (Get-PacUrl 'server' '')))
$otherPac = 'data:application/x-ns-proxy-autoconfig;base64,' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('function FindProxyForURL(u,h){return "PROXY corp:3128";}'))
Check 'чужая: PAC компании' (-not (Test-TrOurProxyPolicy (Get-ProxyPolicyJson $otherPac)))
Check 'чужая: фиксированный прокси' (-not (Test-TrOurProxyPolicy '{"ProxyMode":"fixed_servers","ProxyServer":"corp:3128"}'))
Check 'пустая — не своя' (-not (Test-TrOurProxyPolicy ''))
Check 'не JSON — не своя' (-not (Test-TrOurProxyPolicy 'abc'))

# --- запись поверх существующего файла (5.1 падал на [IO.File]::Replace с $null) ---
$tf = Join-Path ([IO.Path]::GetTempPath()) ('tr-test-' + [guid]::NewGuid().ToString('N') + '.json')
try {
    Write-TrJson $tf @{ n = 1 }; Write-TrJson $tf @{ n = 2 }
    Check 'вторая запись поверх файла' ((Read-TrJson $tf).n -eq 2)
    Check 'временный файл убран' (-not (Test-Path -LiteralPath ($tf + '.tmp')))
} catch { Check "запись поверх файла: $($_.Exception.Message)" $false }
finally { Remove-Item -LiteralPath $tf, ($tf + '.tmp') -ErrorAction SilentlyContinue }

# --- файл занят другим процессом в миг чтения: пустой ответ без ошибки, потом — снова читается ---
# Запрет на совместное открытие действует только на Windows (на Маке и Linux он не соблюдается).
if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) {
    $lf = Join-Path ([IO.Path]::GetTempPath()) ('tr-test-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        Write-TrJson $lf @{ n = 3 }
        $fs = [IO.File]::Open($lf, 'Open', 'ReadWrite', 'None')
        try { $r = Read-TrJson $lf; Check 'занятый файл — пустой ответ без ошибки' ($null -eq $r) } finally { $fs.Close() }
        Check 'освобождённый файл читается' ((Read-TrJson $lf).n -eq 3)
    } catch { Check "чтение занятого файла: $($_.Exception.Message)" $false }
    finally { Remove-Item -LiteralPath $lf -ErrorAction SilentlyContinue }
}

try { . (Join-Path $PSScriptRoot 'update-tests.ps1') }
catch { Check "обновления: $($_.Exception.Message) $($_.ScriptStackTrace)" $false }

Write-Host "Прошло: $($script:Pass), провалилось: $($script:Fail)"
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
