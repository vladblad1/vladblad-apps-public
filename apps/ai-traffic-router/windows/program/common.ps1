# AI Traffic Router для Windows — общая логика.
# Здесь только чистые функции: они не зовут команды Windows, поэтому тесты
# (tests/run-tests.ps1) проверяют их на любой системе, в том числе в pwsh на Маке.
# Синтаксис — Windows PowerShell 5.1: без ?:, ??, -AsHashtable, Join-Path с тремя частями.

$TR = @{
    Name        = 'AI Traffic Router'
    ProxyHost   = '127.0.0.1'
    ProxyPort   = 10809
    ProbeHost   = 'api.anthropic.com'
    # Адрес Anthropic: маршрут к нему должен идти через TUN Happ (на Маке — маршрут к 1.1.1.1)
    RouteProbe  = '160.79.104.10'
    Stable      = 15          # секунд подряд Happ работает, прежде чем открыть программы
    ConfirmOk   = 3           # и столько удачных проверок через прокси подряд
    LoginGrace  = 30          # первые секунды после входа ворота держат закрытыми
    StatusStale = 15          # файл состояния старше — служба не отвечает (значок красный)
    ElevenKeep  = 2592000     # 30 дней: адрес, которого DNS не давал месяц, из правила убирается
    ElevenEvery = 60
    ElevenRetry = 30
    PacPort     = 10811       # запасной способ PAC: сервер ворот на 127.0.0.1
    AnthropicNets = @('160.79.104.0/23', '2607:6bc0::/48')
    ElevenHosts = @('api.elevenlabs.io', 'api.us.elevenlabs.io', 'api.eu.residency.elevenlabs.io',
                    'api.in.residency.elevenlabs.io', 'elevenlabs.io', 'elevenreader.io', '11.ai')
    # spec.md, раздел 4.4 — тот же список, что в PAC на Маке
    Domains = @('anthropic.com', 'claude.ai', 'claude.com', 'claudeusercontent.com', 'claudemcpcontent.com',
                'claude.app', 'openai.com', 'chatgpt.com', 'oaistatic.com', 'oaiusercontent.com',
                'gemini.google.com', 'notebooklm.google.com', 'notebooklm.google', 'aistudio.google.com',
                'antigravity.google', 'antigravity.google.com', 'perplexity.ai', 'pplx.ai', 'grok.com', 'x.ai',
                'copilot.microsoft.com', 'elevenlabs.io', 'elevenreader.io', '11.ai', 'tldv.io', 'deepl.com')
    # Признаки сетевой карты TUN Happ в имени или описании. Не подтверждено на живой Windows
    # (acceptance.md, «Что узнали», пункт 1). Слово «tun» само по себе не годится: под него
    # попадает Teredo Tunneling — по нему IPv6-запрос к Anthropic ушёл бы мимо VPN.
    TunPatterns = @('wintun', 'happ', 'sing-box', 'singbox', 'xray', 'v2ray', 'tun2socks')
    # Программы нейросетей (spec.md, раздел 5). Пути на Windows не подтверждены (acceptance.md,
    # «Что узнали», пункт 4). Шаблон сравнивается с полным путём процесса без учёта регистра.
    Targets = @(
        @{ Name = 'Claude'; Relaunch = $true; Patterns = @('*\AppData\Local\AnthropicClaude\*', '*\WindowsApps\Claude_*', '*\AppData\Local\Programs\Claude\*') }
        @{ Name = 'Claude Code внутри Claude'; Relaunch = $false; Patterns = @('*\AppData\Roaming\Claude\claude-code\*') }
        @{ Name = 'ChatGPT'; Relaunch = $true; Patterns = @('*\WindowsApps\OpenAI.ChatGPT-Desktop_*', '*\AppData\Local\Programs\ChatGPT\*') }
        @{ Name = 'ChatGPT Atlas'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\ChatGPT Atlas\*', '*\WindowsApps\OpenAI.ChatGPTAtlas_*') }
        @{ Name = 'Gemini'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\Gemini\*', '*\WindowsApps\Google.Gemini*') }
        @{ Name = 'Antigravity'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\Antigravity\*', '*\Program Files\Antigravity\*') }
        @{ Name = 'Perplexity'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\Perplexity\*', '*\WindowsApps\*Perplexity*') }
        @{ Name = 'Grok'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\Grok\*', '*\WindowsApps\*Grok*') }
        @{ Name = 'Copilot'; Relaunch = $true; Patterns = @('*\WindowsApps\Microsoft.Copilot_*') }
        @{ Name = 'ElevenLabs'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\ElevenLabs\*', '*\WindowsApps\*ElevenLabs*') }
        @{ Name = 'ElevenReader'; Relaunch = $true; Patterns = @('*\AppData\Local\Programs\ElevenReader\*', '*\WindowsApps\*ElevenReader*') }
        @{ Name = 'Codex: управление компьютером'; Relaunch = $false; Patterns = @('*\.codex\computer-use\*') }
        @{ Name = 'Codex: плагины'; Relaunch = $false; Patterns = @('*\.codex\plugins\*') }
    )
    RuleAnthropic = 'AITrafficRouter-Anthropic'
    RuleEleven    = 'AITrafficRouter-ElevenLabs'
    RuleGroup     = 'AI Traffic Router'
    TaskPath      = '\AI Traffic Router\'
    TaskService   = 'AI Traffic Router service'
    TaskGuard     = 'AI Traffic Router guard'
}

# ---------- время и файлы ----------

function Get-TrNow { [double]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) / 1000.0 }

function Get-TrStamp { (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') }

function Get-TrProp($Obj, [string]$Name, $Default = $null) {
    if ($null -eq $Obj) { return $Default }
    # [hashtable] и [ordered] — словари: у них ключи, а не свойства
    if ($Obj -is [System.Collections.IDictionary]) { if ($Obj.Contains($Name)) { return $Obj[$Name] } else { return $Default } }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

# Три попытки: файл может быть занят ровно в миг замены (Windows отвечает «файл используется
# другим процессом»), и без повтора значок на 2 секунды краснел бы «сторож не отвечает».
function Read-TrJson([string]$Path) {
    for ($i = 0; $i -lt 3; $i++) {
        if (-not (Test-Path -LiteralPath $Path)) { return $null }
        try { return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json) } catch { Start-Sleep -Milliseconds 50 }
    }
    return $null
}

# JSON без BOM, через временный файл: читатель не увидит половину записи.
# [NullString]::Value, а не $null: PowerShell передаёт $null в строковый параметр .NET как "",
# и Windows PowerShell 5.1 отвечает «Путь имеет недопустимую форму» на каждую запись поверх файла.
function Write-TrText([string]$Path, [string]$Text) {
    $tmp = $Path + '.tmp'
    [IO.File]::WriteAllText($tmp, $Text, (New-Object Text.UTF8Encoding $false))
    if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
}

function Write-TrJson([string]$Path, $Obj) { Write-TrText $Path ($Obj | ConvertTo-Json -Depth 10) }

function Write-TrLog([string]$Path, [string]$Message) {
    try {
        if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path).Length -gt 1MB) {
            Move-Item -LiteralPath $Path -Destination ($Path + '.old') -Force
        }
        [IO.File]::AppendAllText($Path, "$(Get-TrStamp) $Message`r`n", (New-Object Text.UTF8Encoding $false))
    } catch { }
}

# ---------- сетевые карты и правила брандмауэра ----------

function Test-IsTunAdapter($Adapter) {
    $text = ('' + (Get-TrProp $Adapter 'Name' '') + ' ' + (Get-TrProp $Adapter 'Description' '')).ToLowerInvariant()
    foreach ($p in $TR.TunPatterns) { if ($text.Contains($p)) { return $true } }
    return $false
}

# Что должно стоять в брандмауэре при этом списке сетевых карт.
# Каждая карта, не опознанная как TUN Happ, — под запретом (Hyper-V, WSL, Docker тоже).
# Пустой список адресов в правиле Windows понимает как «любой адрес» — такое правило
# отрезало бы и сам VPN. Поэтому пустое правило не включается, а выключается.
function Get-FirewallPlan($Adapters, $ElevenAddresses, [bool]$Enabled = $true) {
    $block = @(); $tun = @()
    foreach ($a in @($Adapters)) {
        if ($null -eq $a) { continue }
        if ((Get-TrProp $a 'Type' '') -eq 'Loopback') { continue }
        if (Test-IsTunAdapter $a) { $tun += (Get-TrProp $a 'Name') } else { $block += (Get-TrProp $a 'Name') }
    }
    $block = @($block | Sort-Object -Unique)
    $eleven = @(@($ElevenAddresses) | Where-Object { $_ } | Sort-Object -Unique)
    $haveIfaces = $block.Count -gt 0
    return @{
        Block     = $block
        Tun       = @($tun | Sort-Object -Unique)
        Anthropic = @{ Enabled = ($Enabled -and $haveIfaces); Remote = $TR.AnthropicNets }
        Eleven    = @{ Enabled = ($Enabled -and $haveIfaces -and $eleven.Count -gt 0); Remote = $eleven }
    }
}

# ---------- адреса ElevenLabs ----------

function Test-ElevenAddressUsable([string]$Ip) {
    if (-not $Ip) { return $false }
    $x = $Ip.ToLowerInvariant()
    # 198.18.0.0/15 — «поддельные» адреса режима fake-ip у VPN; частные и служебные сети
    foreach ($p in @('198.18.', '198.19.', '127.', '10.', '192.168.', '169.254.', '0.')) { if ($x.StartsWith($p)) { return $false } }
    if ($x -match '^172\.(1[6-9]|2[0-9]|3[01])\.') { return $false }
    if ($x -eq '::1' -or $x -eq '::' -or $x.StartsWith('fe80:') -or $x -match '^f[cd][0-9a-f]{2}:') { return $false }
    return $true
}

# Seen: адрес → когда DNS отдал его последний раз (секунды). Новые добавляются,
# не виденные 30 дней — уходят. Возвращает новую таблицу, старую не трогает.
function Merge-ElevenAddresses($Seen, $Got, [double]$Now) {
    $out = @{}
    if ($Seen) { foreach ($k in @($Seen.Keys)) { if (($Now - [double]$Seen[$k]) -le $TR.ElevenKeep) { $out[$k] = [double]$Seen[$k] } } }
    foreach ($ip in @($Got)) { if (Test-ElevenAddressUsable $ip) { $out[$ip] = $Now } }
    return $out
}

function ConvertTo-TrHashtable($Obj) {
    $h = @{}
    if ($null -eq $Obj) { return $h }
    if ($Obj -is [hashtable]) { return $Obj }
    if ($Obj -is [System.Collections.IDictionary]) { foreach ($k in @($Obj.Keys)) { $h[$k] = $Obj[$k] }; return $h }
    foreach ($p in $Obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
    return $h
}

# ---------- «Happ вернулся»: устойчивость ----------

# Удачных проверок через прокси три подряд и 15 секунд с первой — Happ работает устойчиво.
# Любая неудача сбрасывает и счёт, и время (spec.md, раздел 3).
# Ключ — Streak, а не Count: $h.Count у словаря PowerShell — число ключей, а не значение.
function Update-Stability($State, [bool]$Ok, [double]$Now) {
    if (-not $Ok) { return @{ Streak = 0; FirstOk = $null; Stable = $false } }
    $count = 1; $first = $Now
    if ($State -and $State.Streak -gt 0) { $count = $State.Streak + 1; $first = $State.FirstOk }
    return @{ Streak = $count; FirstOk = $first; Stable = ($count -ge $TR.ConfirmOk -and ($Now - $first) -ge $TR.Stable) }
}

# ---------- ворота при загрузке ----------

# С чего начинает служба. Перезапуск в той же загрузке не закрывает ворота заново:
# иначе обновление программы посреди дня закрыло бы Claude, из которого его запустили.
function Get-StartGateStatus($Prev, [string]$BootId, [bool]$Enabled) {
    if (-not $Enabled) { return 'off' }
    $g = Get-TrProp $Prev 'gate' ''
    if ((Get-TrProp $Prev 'boot' '') -eq $BootId -and ($g -eq 'open' -or $g -eq 'skipped')) { return $g }
    return 'closed'
}

# Открыть ли ворота сейчас. Открытые и пропущенные остаются такими до перезагрузки.
function Get-GateDecision($In) {
    if (-not $In.Enabled) { return 'off' }
    if ($In.Status -eq 'open' -or $In.Status -eq 'skipped') { return $In.Status }
    if ($null -eq $In.LogonAt) { return 'closed' }
    if (($In.Now - $In.LogonAt) -lt $TR.LoginGrace) { return 'closed' }
    if ($In.GuardRequired -and -not $In.GuardAlive) { return 'closed' }
    if ($In.VpnUp -and $In.Stable) { return 'open' }
    return 'closed'
}

# ---------- программы нейросетей ----------

function Find-TrTarget([string]$Path) {
    if (-not $Path) { return $null }
    foreach ($t in $TR.Targets) { foreach ($p in $t.Patterns) { if ($Path -like $p) { return $t } } }
    return $null
}

# Программа из Microsoft Store: имя пакета — папка сразу за WindowsApps
function Get-StorePackageFullName([string]$Path) {
    if ($Path -match '\\WindowsApps\\([^\\]+)\\') { return $Matches[1] }
    return $null
}

# Чем запустить программу снова: Store — через shell:AppsFolder, обычную — по пути
function Get-RelaunchCommand($Item) {
    $aumid = Get-TrProp $Item 'Aumid'
    if ($aumid) { return @{ File = 'explorer.exe'; Args = "shell:AppsFolder\$aumid" } }
    return @{ File = (Get-TrProp $Item 'Path'); Args = $null }
}

# Добавить закрытую программу в список «запустить снова», без повторов
function Add-ClosedItem($List, $Item) {
    $out = @($List | Where-Object { $_ })
    $key = '' + (Get-TrProp $Item 'Aumid') + '|' + (Get-TrProp $Item 'Path')
    foreach ($x in $out) { if (('' + (Get-TrProp $x 'Aumid') + '|' + (Get-TrProp $x 'Path')) -eq $key) { return ,$out } }
    return ,($out + $Item)
}

# ---------- браузеры ----------

function New-PacScript {
    $list = ($TR.Domains | ForEach-Object { '"' + $_ + '"' }) -join ', '
    return "function FindProxyForURL(url, host) {`n" +
           "  var d = [$list];`n" +
           "  for (var i = 0; i < d.length; i++) {`n" +
           "    if (host == d[i] || dnsDomainIs(host, `".`" + d[i])) return `"PROXY $($TR.ProxyHost):$($TR.ProxyPort)`";`n" +
           "  }`n" +
           "  return `"DIRECT`";`n" +
           "}`n"
}

# Адрес PAC для политики браузеров. Способ — из настройки pac_mode:
# data — PAC внутри адреса (как на Маке); file — файл в папке программы; server — сервер ворот.
function Get-PacUrl([string]$Mode, [string]$InstallDir) {
    switch ($Mode) {
        'file'   { return 'file:///' + (($InstallDir -replace '\\', '/') + '/ai-domains.pac') }
        'server' { return "http://127.0.0.1:$($TR.PacPort)/ai-domains.pac" }
        default  { return 'data:application/x-ns-proxy-autoconfig;base64,' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((New-PacScript))) }
    }
}

function Get-ProxyPolicyJson([string]$PacUrl) {
    return (@{ ProxyMode = 'pac_script'; ProxyPacUrl = $PacUrl; ProxyPacMandatory = $true } | ConvertTo-Json -Compress)
}

# Политика прокси браузера — наша: PAC со списком сайтов нейросетей (любой из трёх способов
# подачи — data:, файл, местный сервер). Пустая или чужая — не наша.
function Test-TrOurProxyPolicy([string]$Value) {
    if (-not $Value) { return $false }
    $o = $null
    try { $o = $Value | ConvertFrom-Json } catch { return $false }
    $url = '' + (Get-TrProp $o 'ProxyPacUrl' '')
    if ($url -like '*/ai-domains.pac') { return $true }
    $pre = 'data:application/x-ns-proxy-autoconfig;base64,'
    if (-not $url.StartsWith($pre)) { return $false }
    # Список сайтов в другой версии программы мог быть другим — узнаём по адресу прокси Happ
    try { $pac = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($url.Substring($pre.Length))) } catch { return $false }
    return ($pac.Contains("PROXY $($TR.ProxyHost):$($TR.ProxyPort)") -and $pac.Contains('FindProxyForURL'))
}

# ---------- Claude Code и Codex ----------

function Get-ProxyEnv {
    $u = "http://$($TR.ProxyHost):$($TR.ProxyPort)"
    return [ordered]@{ HTTPS_PROXY = $u; HTTP_PROXY = $u; NO_PROXY = 'localhost,127.0.0.1,::1' }
}

# Текст settings.json Claude Code с прокси Happ. Чужие ключи и вложенные настройки остаются.
# Файл не читается как объект JSON — возвращает $null: такой файл не трогаем.
function Set-ProxyEnvInJson([string]$Text) {
    if ($null -eq $Text -or $Text.Trim() -eq '') { $Text = '{}' }
    try { $o = $Text | ConvertFrom-Json } catch { return $null }
    if ($null -eq $o -or -not ($o -is [System.Management.Automation.PSCustomObject])) { return $null }
    $envObj = Get-TrProp $o 'env'
    if ($null -eq $envObj) {
        $envObj = New-Object PSObject
        $o | Add-Member -NotePropertyName 'env' -NotePropertyValue $envObj
    } elseif (-not ($envObj -is [System.Management.Automation.PSCustomObject])) { return $null }
    $want = Get-ProxyEnv
    foreach ($k in $want.Keys) {
        if ($envObj.PSObject.Properties[$k]) { $envObj.$k = $want[$k] } else { $envObj | Add-Member -NotePropertyName $k -NotePropertyValue $want[$k] }
    }
    # без -Depth PowerShell 5.1 молча обрезает вложенное глубже двух уровней
    return ($o | ConvertTo-Json -Depth 100)
}

# Текст ~/.codex/.env: прежние строки прокси убираются, новые — в конец
function Set-ProxyEnvInDotEnv([string]$Text) {
    $want = Get-ProxyEnv
    $lines = @()
    if ($Text) { $lines = @($Text -split "`r?`n" | Where-Object { $_ -ne '' -and -not $want.Contains(($_ -split '=', 2)[0]) }) }
    foreach ($k in $want.Keys) { $lines += "$k=$($want[$k])" }
    return (($lines -join "`n") + "`n")
}

# ---------- значок ----------

# Цвет значка и причины (spec.md, раздел 6). Status — файл ворот и файрвола, Guard — файл сторожа.
function Get-IconState($Status, $Guard, [double]$Now) {
    $why = @()
    if ($null -eq $Status -and $null -eq $Guard) { return @{ Color = 'grey'; Reasons = @('данных ещё нет') } }
    $red = @()
    if ($null -eq $Status -or ($Now - [double](Get-TrProp $Status 'updated_unix' 0)) -gt $TR.StatusStale) { $red += 'служба файрвола и ворот не отвечает' }
    if ($null -eq $Guard -or ($Now - [double](Get-TrProp $Guard 'updated_unix' 0)) -gt $TR.StatusStale) { $red += 'сторож не отвечает' }
    if ($Status) {
        if ((Get-TrProp $Status 'fw_service' 'running') -ne 'running') { $red += 'служба брандмауэра Windows остановлена' }
        $off = @(Get-TrProp $Status 'fw_profiles_off' @())
        if ($off.Count -gt 0) { $red += ('брандмауэр Windows выключен в профиле: ' + ($off -join ', ')) }
    }
    if ($red.Count -gt 0) { return @{ Color = 'red'; Reasons = $red } }
    if ((Get-TrProp $Guard 'enabled' $true) -eq $false) { $why += 'сторож выключен' }
    if ((Get-TrProp $Guard 'vpn' '') -ne 'up') { $why += 'Happ не работает — нейросети закрыты' }
    else {
        $probe = Get-TrProp $Guard 'probe' ''
        if ($probe -eq 'auth') { $why += 'пароль прокси Happ включён — выключи его в настройках Happ' }
        elseif ($probe -ne 'ok') { $why += 'проверка через прокси Happ не проходит' }
    }
    if ((Get-TrProp $Status 'firewall' $true) -eq $false) { $why += 'файрвол выключен' }
    if ((Get-TrProp $Status 'boot_gate' $true) -eq $false) { $why += 'ворота при загрузке выключены' }
    if (@(Get-TrProp $Status 'eleven' @()).Count -eq 0) { $why += 'список адресов ElevenLabs ещё пуст' }
    if ((Get-TrProp $Status 'browsers_ok' $true) -eq $false) { $why += 'политика браузеров не установлена' }
    if ($why.Count -gt 0) { return @{ Color = 'orange'; Reasons = $why } }
    return @{ Color = 'green'; Reasons = @('всё работает') }
}
