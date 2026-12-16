# AI Traffic Router для Windows — значок у часов и окно состояния (spec.md, раздел 6).
# Значок: зелёный — всё работает; оранжевый — Happ лежит или выключена одна из защит;
# красный — служба защиты не отвечает или выключен брандмауэр Windows; серый — данных нет.
# Обновление: окно открыто — раз в 5 секунд, закрыто — раз в 30. События сторожа — раз в 2 секунды.

. (Join-Path $PSScriptRoot 'system.ps1')
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
. (Join-Path $PSScriptRoot 'update.ps1')

# Второй значок не запускаем
$mutex = New-Object Threading.Mutex($false, 'Local\AITrafficRouterTray')
if (-not $mutex.WaitOne(0)) { exit 0 }
. (Join-Path $PSScriptRoot 'tray-update.ps1')

$colors = @{ green = [Drawing.Color]::FromArgb(46, 160, 67); orange = [Drawing.Color]::FromArgb(230, 140, 20)
             red = [Drawing.Color]::FromArgb(210, 45, 45); grey = [Drawing.Color]::FromArgb(140, 140, 140) }
$icons = @{}
foreach ($k in $colors.Keys) {
    $bmp = New-Object Drawing.Bitmap 32, 32
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.FillEllipse((New-Object Drawing.SolidBrush $colors[$k]), 3, 3, 26, 26)
    $g.DrawEllipse((New-Object Drawing.Pen ([Drawing.Color]::White), 2), 3, 3, 26, 26)
    $icons[$k] = [Drawing.Icon]::FromHandle($bmp.GetHicon())
    # Сохраняем цвет состояния под синей меткой со стрелкой.
    $g.FillEllipse([Drawing.Brushes]::RoyalBlue, 12, 12, 20, 20)
    $g.DrawEllipse([Drawing.Pens]::White, 12, 12, 19, 19)
    $arrow = [Drawing.Pen]::new([Drawing.Color]::White, 3)
    $g.DrawLine($arrow, 22, 15, 22, 26)
    $g.DrawLine($arrow, 17, 21, 22, 26)
    $g.DrawLine($arrow, 27, 21, 22, 26)
    $icons[$k + '-new'] = [Drawing.Icon]::FromHandle($bmp.GetHicon())
    $arrow.Dispose(); $g.Dispose(); $bmp.Dispose()
}
$names = @{ green = 'всё работает'; orange = 'есть предупреждение'; red = 'защита не работает'; grey = 'данных ещё нет' }

$tray = New-Object Windows.Forms.NotifyIcon
$tray.Icon = $icons.grey; $tray.Text = $TR.Name; $tray.Visible = $true

# ---------- окно ----------

$form = New-Object Windows.Forms.Form
$form.Text = "$($TR.Name) $script:CurrentVersion"; $form.Width = 520; $form.Height = 490
$form.StartPosition = 'CenterScreen'; $form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font('Segoe UI', 10)

$head = New-Object Windows.Forms.Label
$head.Left = 16; $head.Top = 12; $head.Width = 470; $head.Height = 28; $head.Font = New-Object Drawing.Font('Segoe UI', 12, [Drawing.FontStyle]::Bold)
$form.Controls.Add($head)

$body = New-Object Windows.Forms.TextBox
$body.Left = 16; $body.Top = 44; $body.Width = 470; $body.Height = 200
$body.Multiline = $true; $body.ReadOnly = $true; $body.ScrollBars = 'Vertical'; $body.BorderStyle = 'None'; $body.BackColor = $form.BackColor
$form.Controls.Add($body)

function New-Switch([string]$Text, [int]$Top) {
    $c = New-Object Windows.Forms.CheckBox
    $c.Left = 16; $c.Top = $Top; $c.Width = 470; $c.Text = $Text
    $form.Controls.Add($c)
    return $c
}
$swFw    = New-Switch 'Файрвол: Anthropic и ElevenLabs только через Happ (нужен пароль администратора)' 252
$swGate  = New-Switch 'Ворота при загрузке (нужен пароль администратора)' 282
$swGuard = New-Switch 'Сторож: закрывать нейросети, когда Happ упал' 312
$script:Loading = $false

function Set-AdminToggle([string]$Key, [bool]$Value) {
    $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TrInstallDir\setup.ps1`" -Stage set-toggle -Key $Key -Value $Value"
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -Verb RunAs -WindowStyle Hidden -Wait } catch { }
    Update-View
}
$swFw.Add_Click({ if (-not $script:Loading) { Set-AdminToggle 'firewall' $swFw.Checked } })
$swGate.Add_Click({ if (-not $script:Loading) { Set-AdminToggle 'boot_gate' $swGate.Checked } })
$swGuard.Add_Click({
    if ($script:Loading) { return }
    $flag = Join-Path $TrUserDir 'guard-off'
    if ($swGuard.Checked) { Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue }
    else { New-Item -ItemType Directory -Force -Path $TrUserDir | Out-Null; Set-Content -LiteralPath $flag -Value 'off' }
    Update-View
})

$btn = New-Object Windows.Forms.Button
$btn.Left = 16; $btn.Top = 348; $btn.Width = 200; $btn.Height = 35; $btn.Text = 'Обновить состояние'
$btn.Add_Click({ Update-View })
$form.Controls.Add($btn)
$checkButton = New-Object Windows.Forms.Button
$checkButton.SetBounds(224, 348, 262, 35)
$checkButton.Text = 'Проверить обновления'
$checkButton.Add_Click({ Start-TrCheck $true })
$form.Controls.Add($checkButton)
$updateInfo = New-Object Windows.Forms.Label
$updateInfo.SetBounds(16, 390, 470, 52)
$updateInfo.Text = if ($script:UpdateState.available) { "Доступна версия $($script:UpdateState.available)." } else { "Установлена версия $script:CurrentVersion." }
$form.Controls.Add($updateInfo)

$form.Add_FormClosing({ param($s, $e) if ($e.CloseReason -eq 'UserClosing') { $e.Cancel = $true; $form.Hide() } })

# ---------- состояние ----------

# Цвет значка — каждые 2 секунды: Happ упал — значок оранжевый сразу, а не через полминуты.
# Значок меняется только при смене цвета, чтобы не мигал.
$script:Color = ''
function Update-Icon {
    $status = Read-TrJson $TrStatusFile
    $guard = Read-TrJson $TrGuardFile
    $st = Get-IconState $status $guard (Get-TrNow)
    $key = $st.Color
    if ($script:UpdateState.available) { $key += '-new' }
    if ($key -ne $script:Color) {
        $script:Color = $key
        $tray.Icon = $icons[$key]
        $t = "$($TR.Name): $($names[$st.Color])"
        if ($script:UpdateState.available) { $t = "Доступна $($script:UpdateState.available). $t" }
        if ($t.Length -gt 63) { $t = $t.Substring(0, 63) }
        $tray.Text = $t
    }
    return @{ Status = $status; Guard = $guard; State = $st }
}

function Update-View {
    $v = Update-Icon
    $status = $v.Status; $guard = $v.Guard; $st = $v.State
    $head.Text = $names[$st.Color].Substring(0, 1).ToUpper() + $names[$st.Color].Substring(1)
    $head.ForeColor = $colors[$st.Color]
    $lines = @($st.Reasons)
    $lines += ''
    $lines += ('Ворота при загрузке: ' + (Get-TrProp $status 'gate' 'нет данных') + ' с ' + (Get-TrProp $status 'gate_since' '—'))
    $lines += ('Сеть под запретом: ' + (@(Get-TrProp $status 'ifaces_blocked' @()) -join ', '))
    $lines += ('TUN Happ: ' + (@(Get-TrProp $status 'tun' @()) -join ', '))
    $lines += ('Адресов ElevenLabs: ' + @(Get-TrProp $status 'eleven' @()).Count)
    $lines += ('Проверка через прокси Happ: ' + (Get-TrProp $guard 'probe' 'нет данных'))
    $closed = @(Get-TrProp $guard 'closed' @())
    if ($closed.Count -gt 0) { $lines += ('Закрыты до возвращения Happ: ' + ($closed -join ', ')) }
    $lines += ('Обновлено: ' + (Get-TrProp $status 'updated' '—'))
    $body.Text = ($lines -join "`r`n")
    $script:Loading = $true
    $swFw.Checked = [bool](Get-TrProp $status 'firewall' $true)
    $swGate.Checked = [bool](Get-TrProp $status 'boot_gate' $true)
    $swGuard.Checked = Test-TrGuardEnabled $TrUserDir
    $script:Loading = $false
}

# События сторожа — всплывающей подсказкой у часов
$script:LastEvent = (Get-TrNow)
function Show-GuardEvents {
    $guard = Read-TrJson $TrGuardFile
    foreach ($e in @(Get-TrProp $guard 'events' @())) {
        $at = [double](Get-TrProp $e 'at_unix' 0)
        if ($at -gt $script:LastEvent) {
            $script:LastEvent = $at
            $tray.ShowBalloonTip(5000, $TR.Name, (Get-TrProp $e 'text' ''), 'Info')
        }
    }
}

$menu = New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Открыть окно', $null, { Update-View; $form.Show(); $form.Activate() })
$checkMenu = $menu.Items.Add('Проверить обновления', $null, { Update-View; $form.Show(); $form.Activate(); Start-TrCheck $true })
$hideMenu = $menu.Items.Add('Убрать значок до следующего входа', $null, { $tray.Visible = $false; [Windows.Forms.Application]::Exit() })
$tray.ContextMenuStrip = $menu
$tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { Update-View; $form.Show(); $form.Activate() } })

$script:Tick = 0
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 2000
$timer.Add_Tick({
    $script:Tick++
    Show-GuardEvents
    try { Update-TrRelease } catch { $updateInfo.Text = 'Не удалось проверить обновление. Повторите позже.' }
    if ($form.Visible -and $script:Tick % 2 -eq 0) { Update-View } else { [void](Update-Icon) }
})
$timer.Start()
Update-View
[Windows.Forms.Application]::Run()
$tray.Visible = $false
