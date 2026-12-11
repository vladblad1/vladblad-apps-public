# AI Traffic Router для Windows — сторож (запускается от пользователя при входе в Windows).
# spec.md, раздел 3: следит, идёт ли путь к Anthropic через TUN Happ.
# Путь ушёл мимо TUN — сразу закрывает программы нейросетей и запоминает, какие закрыл.
# Happ вернулся (3 удачные проверки через прокси подряд и 15 секунд) — открывает их снова.
# Пароль прокси Happ сторож не трогает: на Windows не известно, где Happ его хранит
# (acceptance.md, «Что узнали», пункт 2). Включён пароль — значок пишет «выключи в Happ».

. (Join-Path $PSScriptRoot 'system.ps1')

New-Item -ItemType Directory -Force -Path $TrUserDir | Out-Null
function Log([string]$m) { Write-TrLog $TrGuardLog $m }

$closed = @()          # что закрыли: Name, Path, Aumid
$events = @()          # последние события для значка
$stab = @{ Streak = 0; FirstOk = $null; Stable = $false }
$vpnWas = $null; $probe = 'none'
$nextProbe = 0.0; $nextWrite = 0.0

function Add-Event([string]$Text) {
    $script:events = @(@($script:events) + [ordered]@{ at = Get-TrStamp; at_unix = Get-TrNow; text = $Text } | Select-Object -Last 20)
    Log $Text
}

Log 'сторож запущен'

while ($true) {
    $now = Get-TrNow
    $enabled = Test-TrGuardEnabled $TrUserDir
    $vpn = Test-TrVpnUp

    if ($enabled) {
        if (-not $vpn) {
            if ($vpnWas -ne $false) { Add-Event 'Happ перестал работать — закрываю нейросети' }
            foreach ($p in Get-TrTargetProcesses) {
                $item = [ordered]@{ Name = $p.Target.Name; Path = $p.Path; Aumid = $null; Relaunch = [bool]$p.Target.Relaunch }
                if ($p.Path -like '*\WindowsApps\*') { $item.Aumid = Get-TrAumid $p.Path }
                try {
                    Stop-Process -Id $p.Pid -Force -ErrorAction Stop
                    if ($item.Relaunch) { $closed = Add-ClosedItem $closed $item }
                    Log ("закрыл " + $item.Name + " (" + $p.Path + ")")
                } catch { }
            }
            $stab = @{ Streak = 0; FirstOk = $null; Stable = $false }
            $probe = 'vpn-down'
        } else {
            # Пока есть что открывать — проверка через прокси каждую секунду, иначе раз в минуту
            if ($vpnWas -eq $false -or $now -ge $nextProbe) {
                $probe = Test-TrProxy
                # Проверка идёт до 2,5 секунды: 15 секунд считаются от её конца, а маршрут
                # проверяется заново — Happ мог упасть, пока ждали ответа
                $now = Get-TrNow
                if (-not (Test-TrVpnUp)) { $probe = 'vpn-down'; $vpnWas = $true; continue }
                $stab = Update-Stability $stab ($probe -eq 'ok') $now
                $nextProbe = $now + $(if (@($closed).Count -gt 0) { 1 } else { 60 })
                if ($probe -eq 'auth') { Log 'прокси Happ просит пароль (407)' }
            }
            if (@($closed).Count -gt 0 -and $stab.Stable) {
                foreach ($c in $closed) {
                    $cmd = Get-RelaunchCommand $c
                    try {
                        if ($cmd.Args) { Start-Process -FilePath $cmd.File -ArgumentList $cmd.Args } else { Start-Process -FilePath $cmd.File }
                        Log ("открыл снова " + $c.Name)
                    } catch { Log ("не смог открыть " + $c.Name + ": " + $_.Exception.Message) }
                }
                Add-Event ('Happ снова работает — открыл: ' + ((@($closed) | ForEach-Object { $_.Name }) -join ', '))
                $closed = @()
            }
        }
    }
    $vpnWas = $vpn

    if ($now -ge $nextWrite) {
        $nextWrite = $now + 2
        $out = [ordered]@{
            updated = Get-TrStamp; updated_unix = $now; pid = $PID; enabled = $enabled
            vpn = $(if ($vpn) { 'up' } else { 'down' }); probe = $probe
            closed = @(@($closed) | ForEach-Object { $_.Name }); events = @($events)
        }
        try { Write-TrJson $TrGuardFile $out } catch { }
    }

    if ($vpn -and @($closed).Count -eq 0) { Start-Sleep -Milliseconds 1000 } else { Start-Sleep -Milliseconds 250 }
}
