# Опрос сети в отдельном потоке PowerShell, без задания планировщика.
$script:CurrentVersion = Get-TrInstalledVersion $PSScriptRoot
$script:UpdateFile = Join-Path $TrUserDir 'updates.json'
$script:UpdateState = Get-TrUpdateState (Read-TrJson $script:UpdateFile) $script:CurrentVersion (Get-TrNow)
$script:Worker = $null; $script:Installer = $null; $script:ShowingRelease = $false
$script:ManualCheck = $false; $script:PendingOffer = $null
$script:WinPS = [IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\powershell.exe')

function Save-TrCheck {
    try {
        [void][IO.Directory]::CreateDirectory($TrUserDir)
        Write-TrJson $script:UpdateFile $script:UpdateState
    } catch { $updateInfo.Text = 'Не удалось сохранить время проверки.' }
}

function Set-TrBusy([bool]$Checking, [bool]$Installing) {
    $checkButton.Enabled = $checkMenu.Enabled = -not ($Checking -or $Installing)
    $swGuard.Enabled = $swGate.Enabled = $swFw.Enabled = $hideMenu.Enabled = -not $Installing
}

function Start-TrCheck([bool]$Manual) {
    if ($script:Worker -or $script:Installer -or $script:ShowingRelease) { return }
    $script:ManualCheck = $Manual
    $script:UpdateState.checked = Get-TrNow
    # Если на входе ещё нет сети, повторим попытку через час. Успех снимает повтор.
    $script:UpdateState.retry = $script:UpdateState.checked + 3600
    if ($script:UpdateState.remind -le $script:UpdateState.checked) { $script:UpdateState.remind = 0 }
    $updateInfo.Text = 'Проверяю обновления…'
    Save-TrCheck
    Set-TrBusy $true $false
    try {
        $script:Worker = [PowerShell]::Create()
        $code = {
            param($folder)
            $ErrorActionPreference = 'Stop'
            . (Join-Path $folder 'trust.ps1')
            . (Join-Path $folder 'update.ps1')
            Get-TrCandidate
        }
        [void]$script:Worker.AddScript($code.ToString()).AddArgument($PSScriptRoot)
        $script:JobHandle = $script:Worker.BeginInvoke()
    } catch {
        if ($script:Worker) { $script:Worker.Dispose(); $script:Worker = $null }
        Set-TrBusy $false $false
        $updateInfo.Text = 'Не удалось начать проверку. Повторите позже.'
    }
}

function Show-TrOffer($Release) {
    $box = New-Object Windows.Forms.Form
    $box.Text = 'Обновление AI Traffic Router'
    $box.ClientSize = New-Object Drawing.Size(540, 385)
    $box.Font = $form.Font; $box.StartPosition = 'CenterScreen'
    $box.FormBorderStyle = 'FixedDialog'; $box.MaximizeBox = $false
    $heading = New-Object Windows.Forms.Label
    $heading.SetBounds(18, 15, 510, 32)
    $heading.Font = $head.Font
    $heading.Text = "Установлена $script:CurrentVersion. Доступна $($Release.version)"
    $notes = New-Object Windows.Forms.TextBox
    $notes.Multiline = $true; $notes.ReadOnly = $true; $notes.ScrollBars = 'Vertical'
    $notes.SetBounds(18, 54, 505, 165)
    $notes.Text = ("Что изменится`r`n$($Release.changes)`r`n`r`nЧто исправлено`r`n$($Release.fixes)" -replace "(?<!`r)`n","`r`n")
    $notes.Select(0, 0)
    $warning = New-Object Windows.Forms.Label
    $warning.SetBounds(18, 233, 505, 83)
    $warning.Text = 'Windows попросит подтверждение или пароль администратора. При перезапуске защиты связь с нейросетями может ненадолго прерваться. Сохраните работу и оставьте Happ включённым.'
    $installButton = New-Object Windows.Forms.Button
    $installButton.SetBounds(18, 328, 175, 38)
    $installButton.Text = 'Обновить'; $installButton.DialogResult = 'OK'
    $later = New-Object Windows.Forms.Button
    $later.SetBounds(207, 328, 220, 38)
    $later.Text = 'Напомнить позже'; $later.DialogResult = 'Cancel'
    $box.CancelButton = $later
    $box.Controls.AddRange([Windows.Forms.Control[]]@($heading, $notes, $warning, $installButton, $later))
    $script:ShowingRelease = $true
    try { $confirmed = ($box.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) }
    finally { $script:ShowingRelease = $false; $box.Dispose() }
    $script:UpdateState.remind = (Get-TrNow) + 86400
    Save-TrCheck
    if (-not $confirmed) {
        $updateInfo.Text = "Доступна $($Release.version). Напомню через сутки."
        return
    }
    $form.Show(); $form.Activate()
    $updateInfo.Text = 'Проверяю архив и работу защиты. Не выключайте Happ.'
    try {
        $folder = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'AI Traffic Router'
        if ($folder -ne $PSScriptRoot) { throw 'Запустите установленную программу.' }
        $expected = Get-TrOfferHash $Release
        $script:ExpectedOffer = $expected
        $script:InstallStarted = Get-TrNow
        $argsLine = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$folder\upgrade.ps1`" -Expected $expected"
        Set-TrBusy $false $true
        $script:Installer = Start-Process -FilePath $script:WinPS -ArgumentList $argsLine -WorkingDirectory $folder -WindowStyle Hidden -Verb RunAs -PassThru -ErrorAction Stop
        [void]$script:Installer.Handle
    } catch {
        if (-not $script:Installer) {
            Set-TrBusy $false $false
            $updateInfo.Text = 'Установка не началась. Можно повторить проверку.'
        }
    }
}

function Complete-TrCheck {
    try {
        $result = @($script:Worker.EndInvoke($script:JobHandle))
        if ($script:Worker.HadErrors -or $result.Count -ne 1) { throw 'Ошибка проверки.' }
        $release = $result[0]
        $script:UpdateState.retry = 0
        $script:PendingOffer = $null
        if (Test-TrNewerVersion $release.version $script:CurrentVersion) {
            $script:UpdateState.available = $release.version
            $script:PendingOffer = $release
            $updateInfo.Text = "Доступна версия $($release.version)."
        } else {
            $script:UpdateState.available = ''
            $updateInfo.Text = "Установлена версия $script:CurrentVersion. Обновлений нет."
        }
        Save-TrCheck
    } catch {
        $updateInfo.Text = 'Не удалось проверить обновления. Повторите позже.'
        return
    } finally {
        $script:Worker.Dispose(); $script:Worker = $null
        Set-TrBusy $false $false
    }
    [void](Update-Icon)
    if ($script:PendingOffer -and ($script:ManualCheck -or (Test-TrReminderDue $script:UpdateState (Get-TrNow)))) {
        Show-TrOffer $script:PendingOffer
    }
}

function Get-TrInstallResult {
    # В том числе для входа с паролем другого администратора, когда его процесс недоступен.
    $reply = Read-TrJson (Join-Path $PSScriptRoot 'update-result.json')
    if ($reply -and $reply.expected -ceq $script:ExpectedOffer -and [double]$reply.started -ge $script:InstallStarted) {
        return [int]$reply.code
    }
    try {
        if (-not $script:Installer.HasExited) { return $null }
        $script:Installer.WaitForExit()
        if ($null -ne $script:Installer.ExitCode) { return $script:Installer.ExitCode }
    } catch { }
    if ((Get-TrNow) -ge ($script:InstallStarted + 900)) { return 14 }
    return $null
}

function Complete-TrInstall([int]$code) {
    try { $script:Installer.Dispose() } catch { }
    $script:Installer = $null
    Set-TrBusy $false $false
    if ($code -eq 0 -and (Get-TrInstalledVersion $PSScriptRoot) -ceq $script:UpdateState.available) {
        $installed = $script:UpdateState.available
        $script:UpdateState.available = ''; $script:UpdateState.remind = 0
        $script:PendingOffer = $null
        Save-TrCheck
        $updateInfo.Text = "Установлена версия $installed. Защита работает."
        $tray.ShowBalloonTip(5000, $TR.Name, $updateInfo.Text, 'Info')
        # Значок перезапускает пользователь, без прав администратора.
        $mutex.ReleaseMutex()
        try {
            Start-Process -FilePath $script:WinPS -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSScriptRoot\tray.ps1`"" -WindowStyle Hidden -ErrorAction Stop
            $timer.Stop(); $tray.Visible = $false
            [Windows.Forms.Application]::Exit()
        } catch {
            [void]$mutex.WaitOne(0)
            $updateInfo.Text = 'Обновлено. Новый значок появится при следующем входе.'
        }
        return
    }
    $updateInfo.Text = switch ($code) {
        10 { 'Не удалось проверить выпуск. Файлы программы не заменены.' }
        11 { 'Проверьте Happ и состояние защиты. Установка отложена.' }
        12 { 'Обновить не удалось. Прежняя версия восстановлена и проверена.' }
        13 { 'Ошибка восстановления! Закройте нейросети. См. update.log в папке программы.' }
        15 { 'Файлы возвращены. Состояние защиты не подтверждено. Проверьте Happ.' }
        default { 'Не удалось подтвердить обновление. Проверьте состояние защиты.' }
    }
    $tray.ShowBalloonTip(7000, $TR.Name, $updateInfo.Text, 'Warning')
}

function Update-TrRelease {
    if ($script:ShowingRelease) { return }
    if ($script:Installer) {
        $result = Get-TrInstallResult
        if ($null -ne $result) { Complete-TrInstall $result }
        return
    }
    if ($script:Worker) {
        if ($script:JobHandle.IsCompleted) { Complete-TrCheck }
        return
    }
    $now = Get-TrNow
    if (Test-TrCheckDue $script:UpdateState $now) { Start-TrCheck $false; return }
    if ($script:UpdateState.remind -gt 0 -and (Test-TrReminderDue $script:UpdateState $now)) {
        $script:UpdateState.remind = 0
        Save-TrCheck
        if ($script:PendingOffer) { Show-TrOffer $script:PendingOffer } else { Start-TrCheck $false }
    }
}
