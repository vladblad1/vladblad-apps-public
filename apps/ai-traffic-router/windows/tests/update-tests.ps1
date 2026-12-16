# Вызывает run-tests.ps1. Только временные файлы, без доступа к сети, задачам и реестру.
& {
    $ErrorActionPreference = 'Stop'
    $prog = Join-Path (Split-Path $PSScriptRoot -Parent) 'program'
    . (Join-Path $prog 'update.ps1')
    . (Join-Path $prog 'trust.ps1')
    Add-Type -AssemblyName System.IO.Compression

    function Reject([string]$Name, [scriptblock]$Action) {
        $failed = $false
        try { [void](& $Action) } catch { $failed = $true }
        Check $Name $failed
    }
    function New-Case {
        $dir = Join-Path $sandbox ([guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($dir)
        return $dir
    }

    function New-FixtureZip([string]$Extra = '', [int]$Attributes = 0, [string]$Skip = '') {
        $ms = [IO.MemoryStream]::new()
        $zip = [IO.Compression.ZipArchive]::new($ms, 'Create', $true)
        foreach ($name in $TrUpdateFiles) {
            if ($name -eq $Skip) { continue }
            $source = Join-Path $prog $name
            $path = "windows/program/$name"
            if ($name -eq 'remove.cmd') {
                $source = Join-Path (Split-Path $prog -Parent) $name
                $path = 'windows/remove.cmd'
            }
            $bytes = [IO.File]::ReadAllBytes($source)
            $f = $zip.CreateEntry($path).Open()
            $f.Write($bytes,0,$bytes.Length); $f.Dispose()
        }
        if ($Extra) {
            $e = $zip.CreateEntry($Extra)
            if ($Attributes) { $e.ExternalAttributes = $Attributes }
            $f = $e.Open(); $f.WriteByte(90); $f.Dispose()
        }
        $zip.Dispose(); $ms.Dispose()
        return ,$ms.ToArray()
    }
    function New-Offer([byte[]]$Bytes) {
        return @{ app='ai-traffic-router'; platform='windows'; version=$v; changes='Проверка'; fixes='Исправления'
                  admin=$true; interruption=$true; sha256=(Get-TrReleaseHash $Bytes); size=$Bytes.Length }
    }

    $v = Get-TrInstalledVersion $prog
    Check 'Номер версии' (Test-TrVersion $v)
    Check 'Сравнение версий по числам' (Test-TrNewerVersion '1.10.0' '1.9.0')
    foreach ($bad in @('1.1.0', '1.0.99', '0.1.0', '1.1.0.1234', '1.1.2-rc1', '1.02.3', '1.3.4"', "1.5.6`n")) {
        Check "Нельзя установить $bad" (-not (Test-TrNewerVersion $bad '1.1.0'))
    }
    $now = 1234567.0
    $state = Get-TrUpdateState $null '1.0.0' $now
    Check 'Первая проверка сразу' (Test-TrCheckDue $state $now)
    $state.checked = $now; $state.remind = $now + 86400; $state.available = '1.1.0'
    $saved = $state | ConvertTo-Json | ConvertFrom-Json
    $state = Get-TrUpdateState $saved '1.0.0' ($now + 50)
    Check 'Перезапуск не отменяет перенос' (-not (Test-TrReminderDue $state ($now+86399)))
    Check 'Напоминание через сутки' (Test-TrReminderDue $state ($now+86400))
    Check 'Проверка за секунду до срока не нужна' (-not (Test-TrCheckDue $state ($now+86399)))
    Check 'Через 24 часа снова проверяем' (Test-TrCheckDue $state ($now+86400))
    Check 'После установки метка исчезает' (-not (Get-TrUpdateState $saved '1.1.0' $now).available)

    $state.retry = $now + 3600
    Check 'После ошибки есть пауза' (-not (Test-TrCheckDue $state ($now+3599)))
    Check 'Без сети при входе повторяем через час' (Test-TrCheckDue $state ($now+3600))

    $sandbox = Join-Path ([IO.Path]::GetTempPath()) ('tr-updates-' + [guid]::NewGuid().ToString('N'))
    try {
        $bytes = New-FixtureZip
        $offer = New-Offer $bytes
        $fingerprint = Get-TrOfferHash $offer
        $other = $offer.Clone(); $other.fixes = 'изменили после показа'
        Check 'Другое описание требует подтверждения' ($fingerprint -cne (Get-TrOfferHash $other))
        $other = $offer.Clone(); $other.sha256 = '0' * 64
        Check 'Тот же номер с другим архивом требует подтверждения' ($fingerprint -cne (Get-TrOfferHash $other))

        # Реальный код сверки GitHub + ответы из памяти, включая отказ при замене владельца.
        $payload = [Text.Encoding]::UTF8.GetBytes(($offer | ConvertTo-Json -Compress))
        $fixtureEnvelope = @{ payload = [Convert]::ToBase64String($payload) }
        $url = "https://github.com/vladblad1/vladblad-apps-public/releases/download/ai-traffic-router-v$v/AI-Traffic-Router-windows-$v.zip"
        $asset = @{ browser_download_url=$url; uploader=@{id=310193250}; digest=('sha256:' + $offer.sha256); size=$offer.size }
        $apiResponse = @{ tag_name="ai-traffic-router-v$v"; author=@{id=310193250}; body=('windows:' + (Get-TrReleaseHash $payload))
                          assets=@($asset); draft=$false; prerelease=$false }
        $fixture = @{ net=$true; count=0 }
        function Get-TrReleaseBytes([string]$Url, [int]$MaxBytes) {
            $fixture.count++
            if (-not $fixture.net) { throw 'сеть недоступна' }
            if ($Url -ceq 'https://raw.githubusercontent.com/vladblad1/vladblad-apps-public/main/apps/ai-traffic-router/releases/windows.json') {
                $obj = $fixtureEnvelope
            } elseif ($Url -ceq "https://api.github.com/repos/vladblad1/vladblad-apps-public/releases/tags/ai-traffic-router-v$v") {
                $obj = $apiResponse
            } elseif ($Url -ceq $asset.browser_download_url -and $MaxBytes -eq $offer.size) { return ,$archive }
            else { throw "Неизвестный адрес $Url" }
            return ,([Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 8 -Compress)))
        }
        $archive = $bytes
        $valid = Get-TrCandidate
        Check 'Проверка читает только описание и ответ API' ($fixture.count -eq 2 -and (Get-TrOfferHash $valid) -ceq $fingerprint)
        Check 'Ссылка и лимит размера при установке' ((Get-TrReleaseHash (Get-TrUpdateBytes $valid)) -ceq $offer.sha256)
        $apiResponse.author.id = 1
        Reject 'Чужой автор' { Get-TrCandidate }
        $apiResponse.author.id = 310193250; $asset.uploader.id = 1
        Reject 'Чужой архив' { Get-TrCandidate }
        $asset.uploader.id = 310193250; $asset.digest = 'sha256:' + ('a' * 64)
        Reject 'GitHub вернул другой хеш' { Get-TrCandidate }
        $asset.digest = 'sha256:' + $offer.sha256; $apiResponse.body = ''
        Reject 'В описании выпуска нет подтверждения' { Get-TrCandidate }
        $fixture.net = $false
        Reject 'Сеть недоступна' { Get-TrCandidate }

        $clean = New-Case
        Expand-TrUpdate $bytes $offer $clean
        Check 'Проверка и распаковка настоящих файлов программы' ((Get-TrInstalledVersion $clean) -ceq $v)
        $empty = New-Case
        Reject 'Неверный SHA-256' { Expand-TrUpdate $bytes $other $empty }
        $other = $offer.Clone(); $other.size++
        Reject 'Неверная длина' { Expand-TrUpdate $bytes $other $empty }
        Check 'При неверном хеше и размере ничего не записано' (@(Get-ChildItem -LiteralPath $empty -Force).Count -eq 0)
        $other = $offer.Clone(); $other.version = '99.99.99'
        Reject 'Версия внутри архива не совпадает' { Expand-TrUpdate $bytes $other (New-Case) }
        foreach ($path in @('windows/../../other.ps1', 'windows/program/tray.ps1', 'windows/program/TRAY.ps1',
                            'windows/program/tray.ps1:run.cmd', 'windows/program/new.exe', 'windows\program\x.ps1', 'C:/foo')) {
            $badZip = New-FixtureZip $path
            Reject "Недопустимый путь $path" { Expand-TrUpdate $badZip (New-Offer $badZip) (New-Case) }
        }
        $badZip = New-FixtureZip 'windows/README.md' -1610612736
        Reject 'Ссылка в архиве' { Expand-TrUpdate $badZip (New-Offer $badZip) (New-Case) }
        $badZip = New-FixtureZip -Skip 'service.ps1'
        Reject 'Неполная программа' { Expand-TrUpdate $badZip (New-Offer $badZip) (New-Case) }

        # Фактический фоновый поток значка. Копия в отдельной папке видит
        # только тестовое описание. Окно, переключатели и результат подменены.
        $ui = New-Case
        foreach ($scriptName in @('tray-update.ps1', 'update.ps1')) {
            [IO.File]::Copy((Join-Path $prog $scriptName), (Join-Path $ui $scriptName))
        }
        Write-TrText (Join-Path $ui 'version.txt') '0.0.1'
        Write-TrJson (Join-Path $ui 'reply.json') $offer
        Write-TrText (Join-Path $ui 'trust.ps1') 'function Get-TrVerifiedRelease { Get-Content -LiteralPath (Join-Path $PSScriptRoot "reply.json") -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json }'
        $TrUserDir = $ui
        . (Join-Path $ui 'tray-update.ps1')
        $controls = @{}
        foreach ($key in @('checkButton','checkMenu','swGuard','swGate','swFw','hideMenu')) {
            Set-Variable -Name $key -Value ([pscustomobject]@{ Enabled=$true })
        }
        $updateInfo = [pscustomobject]@{ Text='' }
        $uiChecks = @{ shown=0; icons=0 }
        function Update-Icon { $uiChecks.icons++ }
        function Show-TrOffer($Release) { $uiChecks.shown++ }
        function Wait-ForCheck {
            if (-not $script:Worker -or -not $script:JobHandle.AsyncWaitHandle.WaitOne(15000)) { throw 'Не завершился фоновый опрос.' }
            Update-TrRelease
        }
        Update-TrRelease
        Check 'Проверка запускается отдельно и не мешает переключателям' ($null -ne $script:Worker -and -not $checkButton.Enabled -and $swFw.Enabled)
        Wait-ForCheck
        Check 'Новая версия вызывает окно и меняет значок' ($uiChecks.shown -eq 1 -and $uiChecks.icons -eq 1 -and $script:UpdateState.available -ceq $v)
        $script:UpdateState.remind = (Get-TrNow) + 86400
        Start-TrCheck $false
        Wait-ForCheck
        Check 'При отсрочке окно не открывается' ($uiChecks.shown -eq 1)
        Start-TrCheck $true
        Wait-ForCheck
        Check 'Ручная проверка работает и до срока' ($uiChecks.shown -eq 2)
        [IO.File]::Delete((Join-Path $ui 'reply.json'))
        Start-TrCheck $false
        Wait-ForCheck
        Check 'После сбоя сеть не блокирует окно и повтор запланирован' ($checkButton.Enabled -and $script:UpdateState.retry -gt (Get-TrNow) -and $uiChecks.shown -eq 2)
        $script:ExpectedOffer = $fingerprint
        $script:InstallStarted = Get-TrNow
        Write-TrJson (Join-Path $ui 'update-result.json') @{ expected=$fingerprint; started=(Get-TrNow); code=12 }
        Check 'Откат виден без доступа к процессу администратора' ((Get-TrInstallResult) -eq 12)

        # Оборванная замена. Пока администратор держит блокировку, служба
        # не вмешивается. На следующей загрузке Windows копия возвращается.
        $first = New-Case
        $workName = '.update-' + [guid]::NewGuid().ToString('N')
        $work = Join-Path $first $workName
        $savedDir = Join-Path $work 'old'
        [void][IO.Directory]::CreateDirectory($savedDir)
        Write-TrText (Join-Path $savedDir 'version.txt') '1.0.0'
        Write-TrText (Join-Path $first 'version.txt') '1.1.0'
        Write-TrText (Join-Path $first 'pending-update.txt') $workName
        $handle = Open-TrUpdateLock $first
        try {
            if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) {
                Check 'Работающее обновление не прерывается' (-not (Restore-TrInterruptedUpdate $first))
            }
        } finally { $handle.Dispose() }
        Check 'Прерванное обновление восстановлено' (Restore-TrInterruptedUpdate $first)
        Check 'Исходная версия прочитана' ((Get-TrInstalledVersion $first) -eq '1.0.0')
        Check 'Повторная загрузка безопасна' (-not (Restore-TrInterruptedUpdate $first))
        Write-TrText (Join-Path $first 'pending-update.txt') '../other'
        Reject 'Журнал не может указать постороннюю папку' { Restore-TrInterruptedUpdate $first }

        # Замена файлов настоящая. Вместо планировщика и проверок Windows — счётчики.
        function Stop-TrUpdateTasks { $calls.stop++ }
        function Start-TrUpdateTasks { $calls.start++ }
        function Wait-TrProtection {
            $calls.wait++
            if (($mode -eq 'broken' -and -not $calls.retry) -or
                ($mode -in @('recover','blocked') -and $calls.wait -eq 1)) { throw 'защита не отвечает' }
        }
        foreach ($mode in @('ok','recover','broken','partial','blocked')) {
            $calls = @{ start=0; stop=0; wait=0 }
            $old = New-Case; $new = New-Case; $backup = New-Case
            Expand-TrUpdate $bytes $offer $new
            foreach ($name in $TrUpdateFiles) { [IO.File]::WriteAllText((Join-Path $old $name), "old $name") }
            [IO.File]::WriteAllText((Join-Path $old 'config.json'), '{"firewall":false}')
            if ($mode -eq 'partial') { [void][IO.Directory]::CreateDirectory((Join-Path $backup 'service.ps1')) }
            # Занимаем имя временного файла, в который нужно вернуть service.ps1.
            if ($mode -eq 'blocked') { [void][IO.Directory]::CreateDirectory((Join-Path $backup 'service.ps1.restore')) }
            $reason = ''
            try { Invoke-TrUpdateTransaction $old $new $backup } catch { $reason = $_.Exception.Message }
            $pending = Join-Path $old 'pending-update.txt'
            if ($mode -eq 'blocked') {
                Check 'При ошибке восстановления остаётся журнал' ($reason.StartsWith('ROLLBACK:') -and [IO.File]::Exists($pending))
                Check 'При ошибке восстановления остаётся копия' ([IO.File]::ReadAllText((Join-Path $backup 'service.ps1')) -ceq 'old service.ps1')
            } elseif ($mode -eq 'ok') {
                Check 'Новая версия запущена и проверена' (-not $reason -and $calls.wait -eq 1 -and (Get-TrInstalledVersion $old) -eq $v)
            } else {
                $allOld = $true
                foreach ($name in $TrUpdateFiles) {
                    if ([IO.File]::ReadAllText((Join-Path $old $name)) -cne "old $name") { $allOld = $false }
                }
                Check "Все прежние файлы на месте ($mode)" $allOld
                if ($mode -eq 'broken') {
                    Check 'Нет связи после возврата файлов' ($reason.StartsWith('UNCONFIRMED:') -and $calls.wait -eq 2)
                    Check 'Сбой Happ не оставляет журнал незавершённой замены' (-not [IO.File]::Exists($pending))
                    $calls.retry = $true
                    $again = New-Case
                    Expand-TrUpdate $bytes $offer $again
                    Invoke-TrUpdateTransaction $old $again (New-Case)
                    Check 'Повтор с работающим Happ проходит без перезагрузки' ((Get-TrInstalledVersion $old) -ceq $v -and $calls.wait -eq 3)
                }
                elseif ($mode -eq 'partial') { Check 'Возврат при обрыве замены файлов' ($reason.StartsWith('RESTORED:') -and $calls.wait -eq 1) }
                else { Check 'Возврат и проверка прежней версии' ($reason.StartsWith('RESTORED:') -and $calls.wait -eq 2) }
            }
            Check "Настройки целы ($mode)" ([IO.File]::ReadAllText((Join-Path $old 'config.json')) -ceq '{"firewall":false}')
        }
    } finally {
        if (Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force }
    }
}
