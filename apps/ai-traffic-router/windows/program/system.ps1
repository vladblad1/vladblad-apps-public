# AI Traffic Router для Windows — обращения к самой Windows.
# Общее для службы, сторожа, значка и установки. Чистая логика — в common.ps1.

. (Join-Path $PSScriptRoot 'common.ps1')

$TrInstallDir = Join-Path $env:ProgramFiles 'AI Traffic Router'
$TrDataDir    = Join-Path $env:ProgramData 'AI Traffic Router'
$TrStatusFile = Join-Path $TrDataDir 'status.json'
$TrConfigFile = Join-Path $TrDataDir 'config.json'
$TrServiceLog = Join-Path $TrDataDir 'service.log'
$TrUserDir    = Join-Path $env:LOCALAPPDATA 'AI Traffic Router'
$TrGuardFile  = Join-Path $TrUserDir 'guard.json'
$TrGuardLog   = Join-Path $TrUserDir 'guard.log'

# Файрвол и ворота включает и выключает администратор — их настройка в ProgramData.
# Сторожа пользователь выключает сам — у него своя пометка в своей папке (guard-off).
$TrDefaultConfig = [ordered]@{ firewall = $true; boot_gate = $true; pac_mode = 'data'; user_dir = '' }

function Get-TrConfig {
    $c = Read-TrJson $TrConfigFile
    $out = @{}
    foreach ($k in $TrDefaultConfig.Keys) { $out[$k] = Get-TrProp $c $k $TrDefaultConfig[$k] }
    return $out
}

function Test-TrGuardEnabled([string]$UserDir) {
    if (-not $UserDir) { return $true }
    return -not (Test-Path -LiteralPath (Join-Path $UserDir 'guard-off'))
}

# Маленькая помощь на C#: какая сетевая карта ведёт к адресу и полный путь процесса.
# Get-Process .Path у чужих и защищённых процессов бывает пустым; QueryFullProcessImageName
# с правом «только узнать сведения» работает и там.
if (-not ('TrNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
public static class TrNative {
    [DllImport("iphlpapi.dll")] static extern int GetBestInterface(uint dest, out uint index);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder name, ref int size);
    public static int BestInterface(string ip) {
        byte[] b = IPAddress.Parse(ip).GetAddressBytes();
        uint dest = BitConverter.ToUInt32(b, 0);
        uint index;
        return GetBestInterface(dest, out index) == 0 ? (int)index : -1;
    }
    public static string ProcessPath(int pid) {
        IntPtr h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return null;
        try {
            var sb = new StringBuilder(1024); int size = sb.Capacity;
            return QueryFullProcessImageName(h, 0, sb, ref size) ? sb.ToString() : null;
        } finally { CloseHandle(h); }
    }
}
'@
}

# Все сетевые карты, кроме выключенных: Name, Description, Type, Index
function Get-TrAdapters {
    $out = @()
    foreach ($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        $idx = -1
        try { $idx = $n.GetIPProperties().GetIPv4Properties().Index } catch { }
        $out += [pscustomobject]@{ Name = $n.Name; Description = $n.Description; Type = '' + $n.NetworkInterfaceType; Index = $idx; Up = ('' + $n.OperationalStatus) -eq 'Up' }
    }
    return $out
}

# Happ работает = путь к серверам Anthropic идёт через сетевую карту TUN Happ
function Test-TrVpnUp {
    $idx = -1
    try { $idx = [TrNative]::BestInterface($TR.RouteProbe) } catch { }
    if ($idx -lt 0) {
        try { $idx = (Find-NetRoute -RemoteIPAddress $TR.RouteProbe -ErrorAction Stop | Select-Object -First 1).InterfaceIndex } catch { return $false }
    }
    foreach ($a in Get-TrAdapters) { if ($a.Index -eq $idx -and $a.Up) { return (Test-IsTunAdapter $a) } }
    return $false
}

# Проверка через прокси Happ, как на Маке: CONNECT к api.anthropic.com:443, затем TLS.
# ok — прошло; auth — Happ просит пароль (407); noanswer — прокси молчит; tls — TLS не прошёл.
# Вся проверка укладывается в 2,5 секунды: пока она идёт, сторож и ворота не закрывают
# программы, а закрыть их нужно быстрее чем за 3 секунды после падения Happ.
function Test-TrProxy {
    $budget = 2500
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $left = { [Math]::Max(1, $budget - [int]$clock.ElapsedMilliseconds) }
    $client = New-Object Net.Sockets.TcpClient
    try {
        $ar = $client.BeginConnect($TR.ProxyHost, $TR.ProxyPort, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne((& $left))) { return 'noanswer' }
        $client.EndConnect($ar)
        $stream = $client.GetStream()
        $stream.WriteTimeout = (& $left)
        $req = [Text.Encoding]::ASCII.GetBytes("CONNECT $($TR.ProbeHost):443 HTTP/1.1`r`nHost: $($TR.ProbeHost):443`r`n`r`n")
        $stream.Write($req, 0, $req.Length)
        $buf = New-Object byte[] 4096; $head = ''
        while (-not $head.Contains("`r`n`r`n")) {
            if ($clock.ElapsedMilliseconds -ge $budget) { return 'noanswer' }
            $stream.ReadTimeout = (& $left)
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $head += [Text.Encoding]::ASCII.GetString($buf, 0, $n)
            if ($head.Length -gt 16384) { break }
        }
        if ($head -match '^HTTP/1\.[01] 407') { return 'auth' }
        if ($head -notmatch '^HTTP/1\.[01] 200') { return 'noanswer' }
        if ($clock.ElapsedMilliseconds -ge $budget) { return 'noanswer' }
        $ssl = New-Object Net.Security.SslStream($stream, $false)
        try {
            $task = $ssl.AuthenticateAsClientAsync($TR.ProbeHost)
            if (-not $task.Wait((& $left))) { return 'noanswer' }
            return 'ok'
        } catch { return 'tls' } finally { $ssl.Dispose() }
    } catch { return 'noanswer' } finally { $client.Close() }
}

$script:TrPathCache = @{}

# Запущенные программы нейросетей: Pid, Path, Target. Путь процесса запоминается
# по номеру и времени запуска, чтобы не спрашивать Windows каждые 100 мс.
function Get-TrTargetProcesses {
    $out = @(); $seen = @{}
    foreach ($p in [System.Diagnostics.Process]::GetProcesses()) {
        $start = $null
        try { $start = $p.StartTime.Ticks } catch { }
        $key = "$($p.Id)|$start"
        $seen[$key] = $true
        if (-not $script:TrPathCache.ContainsKey($key)) {
            $path = $null
            try { $path = [TrNative]::ProcessPath($p.Id) } catch { }
            $script:TrPathCache[$key] = $path
        }
        $path = $script:TrPathCache[$key]
        $t = Find-TrTarget $path
        if ($t) { $out += [pscustomobject]@{ Pid = $p.Id; Path = $path; Target = $t } }
    }
    foreach ($k in @($script:TrPathCache.Keys)) { if (-not $seen.ContainsKey($k)) { $script:TrPathCache.Remove($k) } }
    return $out
}

# Номер программы Store для запуска: семейство пакета + Id приложения из манифеста
function Get-TrAumid([string]$Path) {
    $full = Get-StorePackageFullName $Path
    if (-not $full) { return $null }
    try {
        $pkg = Get-AppxPackage | Where-Object { $_.PackageFullName -eq $full } | Select-Object -First 1
        if (-not $pkg) { return $null }
        $app = (Get-AppxPackageManifest $pkg).Package.Applications.Application | Select-Object -First 1
        return "$($pkg.PackageFamilyName)!$($app.Id)"
    } catch { return $null }
}

# Номер загрузки. «Завершение работы» при быстром запуске Windows (Fast Startup) — на деле
# спячка: время загрузки (LastBootUpTime) не меняется. Поэтому к нему добавляется время
# последнего события Kernel-Boot 27 в журнале System. Тип в событии: 0 — обычный запуск,
# 1 — быстрый запуск, 2 — выход из спячки; спячка с открытыми программами загрузкой не считается.
function Get-TrBootId {
    $id = 'unknown'
    try { $id = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('yyyyMMddHHmmss') } catch { }
    try {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Boot'; Id = 27 } -MaxEvents 10 -ErrorAction Stop |
            Where-Object { [int]$_.Properties[0].Value -ne 2 } | Select-Object -First 1
        if ($e) { $id += '-' + $e.TimeCreated.ToUniversalTime().ToString('yyyyMMddHHmmss') }
    } catch { }
    return $id
}

# Время входа пользователя: самый ранний запущенный «Проводник»
function Get-TrLogonTime {
    $first = $null
    foreach ($p in @(Get-Process explorer -ErrorAction SilentlyContinue)) {
        try { if ($null -eq $first -or $p.StartTime -lt $first) { $first = $p.StartTime } } catch { }
    }
    if ($null -eq $first) { return $null }
    return [double]([DateTimeOffset]$first.ToUniversalTime()).ToUnixTimeMilliseconds() / 1000.0
}

# Сторож жив: задача сторожа идёт и процесс PowerShell с guard.ps1 есть
function Test-TrGuardAlive {
    try {
        $t = Get-ScheduledTask -TaskPath $TR.TaskPath -TaskName $TR.TaskGuard -ErrorAction Stop
        if ('' + $t.State -ne 'Running') { return $false }
    } catch { return $false }
    $ps = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*guard.ps1*' })
    return $ps.Count -gt 0
}
