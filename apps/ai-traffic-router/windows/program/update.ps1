# Общие функции значка и администратора. Сам этот файл ничего не запускает.
$TrProgramFiles = @('common.ps1', 'system.ps1', 'service.ps1', 'guard.ps1', 'tray.ps1',
                    'setup.ps1', 'trust.ps1', 'tray-update.ps1', 'update.ps1', 'upgrade.ps1', 'version.txt')
$TrUpdateFiles = $TrProgramFiles + 'remove.cmd'

function Test-TrVersion([string]$Text) {
    return ($Text -cmatch '\A(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}\z')
}

function Get-TrInstalledVersion([string]$Folder) {
    $v = [IO.File]::ReadAllText((Join-Path $Folder 'version.txt')).Trim()
    if (-not (Test-TrVersion $v)) { throw 'Не удалось прочитать номер установленной версии.' }
    return $v
}

function Test-TrNewerVersion([string]$Candidate, [string]$Current) {
    return ((Test-TrVersion $Candidate) -and (Test-TrVersion $Current) -and ([version]$Candidate -gt [version]$Current))
}

function Get-TrUpdateState($Saved, [string]$Current, [double]$Now) {
    # Здесь нет команд, ссылок или текста релиза. При установке заново проверяем всё,
    # включая номер версии на диске. Неверная дата не может отключить проверки навсегда.
    $out = @{ checked = 0.0; retry = 0.0; remind = 0.0; available = '' }
    try {
        $prev = [double]$Saved.checked
        $next = [double]$Saved.remind
        $retry = [double]$Saved.retry
        if ($prev -gt 0 -and $prev -le $Now) { $out.checked = $prev }
        if ($retry -gt 0 -and $retry -le ($Now + 3600)) { $out.retry = $retry }
        if ($next -gt 0 -and $next -le ($Now + 86400)) { $out.remind = $next }
        if (Test-TrNewerVersion $Saved.available $Current) { $out.available = [string]$Saved.available }
    } catch { }
    return $out
}

function Test-TrCheckDue($State, [double]$Now) {
    if ($State.retry -gt 0) { return ($Now -ge $State.retry -or $State.retry -gt $Now + 3600) }
    return ($State.checked -le 0 -or $Now -lt $State.checked -or ($Now - $State.checked) -ge 86400)
}

function Test-TrReminderDue($State, [double]$Now) {
    return ($State.available -and $State.remind -le $Now)
}

function Get-TrReleaseHash([byte[]]$Bytes) {
    $algo = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($algo.ComputeHash($Bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $algo.Dispose() }
}

# Нажатие относится именно к показанным условиям и архиву. Даже новый подтверждённый GitHub
# выпуск с другим описанием требует заново открыть окно.
function Get-TrOfferHash($Offer) {
    $fields = [ordered]@{}
    foreach ($name in @('version','sha256','size','admin','interruption','changes','fixes')) {
        $fields[$name] = $Offer.$name
    }
    return Get-TrReleaseHash ([Text.Encoding]::UTF8.GetBytes(($fields | ConvertTo-Json -Compress)))
}

function Get-TrCandidate {
    $r = Get-TrVerifiedRelease
    if ($r.app -cne 'ai-traffic-router' -or $r.platform -cne 'windows' -or
        -not (Test-TrVersion $r.version) -or $r.sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
        $r.size -lt 1 -or $r.size -gt 16MB -or
        $r.admin -isnot [bool] -or -not $r.admin -or $r.interruption -isnot [bool] -or -not $r.interruption) {
        throw 'Сведения об обновлении несовместимы с этой программой.'
    }
    return $r
}

function Get-TrUpdateBytes($Offer) {
    if (-not (Test-TrVersion $Offer.version)) { throw 'Неверный номер выпуска.' }
    $v = $Offer.version
    $url = "https://github.com/vladblad1/vladblad-apps-public/releases/download/ai-traffic-router-v$v/AI-Traffic-Router-windows-$v.zip"
    return ,(Get-TrReleaseBytes $url ([int]$Offer.size))
}

function Expand-TrUpdate([byte[]]$Bytes, $Offer, [string]$Folder) {
    if ($Bytes.Length -ne $Offer.size -or $Bytes.Length -gt 16MB -or (Get-TrReleaseHash $Bytes) -cne $Offer.sha256) {
        throw 'Размер или контрольная сумма архива не совпадает с описанием на GitHub.'
    }
    Add-Type -AssemblyName System.IO.Compression
    $source = [IO.MemoryStream]::new($Bytes, $false)
    try {
        $zip = [IO.Compression.ZipArchive]::new($source, [IO.Compression.ZipArchiveMode]::Read)
        $files = @{'windows/remove.cmd' = 'remove.cmd'}
        foreach ($name in $TrProgramFiles) { $files["windows/program/$name"] = $name }
        $skip = @('windows/', 'windows/program/', 'windows/tests/', 'windows/install.cmd',
                  'windows/README.md', 'windows/CLAUDE.md', 'windows/acceptance.md')
        $seen = @{}
        if ($zip.Entries.Count -gt 128) { throw 'Слишком много файлов в архиве.' }
        foreach ($item in $zip.Entries) {
            $path = $item.FullName
            $kind = ($item.ExternalAttributes -shr 16) -band 0xf000
            if ($seen.ContainsKey($path) -or ($item.ExternalAttributes -band 0x400) -or
                ($kind -ne 0 -and $kind -ne 0x8000 -and -not ($kind -eq 0x4000 -and $path.EndsWith('/')))) {
                throw 'Архив содержит повторяющиеся имена, ссылки или специальные файлы.'
            }
            $seen[$path] = $true
            if ($skip -ccontains $path -or $path -cmatch '\Awindows/tests/[A-Za-z0-9_-]+\.ps1\z') { continue }
            # Для записи используются лишь константы из программы, никогда пути из ZIP.
            if ($files.Keys -cnotcontains $path -or ($item.ExternalAttributes -band 0x10) -or
                $item.Length -lt 1 -or $item.Length -gt 1MB) { throw 'В архиве неожиданный файл.' }
            $name = $files[$path]
            $target = Join-Path $Folder $name
            $inputStream = $item.Open()
            try {
                $out = [IO.File]::Open($target, 'CreateNew', 'Write', 'None')
                try {
                    $buffer = New-Object byte[] 32768
                    while (($count = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                        if ($out.Length + $count -gt $item.Length) { throw 'Файл больше заявленного.' }
                        $out.Write($buffer, 0, $count)
                    }
                    if ($out.Length -ne $item.Length) { throw 'Неполный файл в архиве.' }
                } finally { $out.Dispose() }
            } finally { $inputStream.Dispose() }
            if ($name.EndsWith('.ps1')) {
                $tokens = $null; $parseErrors = $null
                [void][Management.Automation.Language.Parser]::ParseFile($target, [ref]$tokens, [ref]$parseErrors)
                if ($parseErrors.Count -gt 0) { throw "Ошибка PowerShell в $name." }
            }
        }
        foreach ($key in $files.Keys) {
            if (-not $seen.ContainsKey($key)) { throw "В архиве нет $key." }
        }
        if ((Get-TrInstalledVersion $Folder) -cne $Offer.version) { throw 'Номер версии в архиве не совпадает.' }
    } finally { if ($zip) { $zip.Dispose() }; $source.Dispose() }
}

# На всём протяжении сеанса обновления администратор держит этот файл открытым
# без совместного доступа. Windows отпускает блокировку и при обрыве процесса.
function Open-TrUpdateLock([string]$Installed) {
    return [IO.File]::Open((Join-Path $Installed 'update.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
}

function Restore-TrUpdateFiles([string]$Installed, [string]$Backup) {
    foreach ($name in $TrUpdateFiles) {
        $old = Join-Path $Backup $name
        if (-not [IO.File]::Exists($old)) { continue }
        try {
            $target = Join-Path $Installed $name
            $tmp = $old + '.restore'
            [IO.File]::Copy($old, $tmp, $true)
            if ([IO.File]::Exists($target)) { [IO.File]::Replace($tmp, $target, [NullString]::Value) }
            else { [IO.File]::Move($tmp, $target) }
        } catch { $name }
    }
}

# При загрузке Windows восстановление идёт от SYSTEM перед запуском защиты.
# Все пути фиксированы в защищённой папке. Ничего из профиля пользователя не запускаем.
function Restore-TrInterruptedUpdate([string]$Installed) {
    $marker = Join-Path $Installed 'pending-update.txt'
    if (-not [IO.File]::Exists($marker)) { return $false }
    try { $lock = Open-TrUpdateLock $Installed } catch { return $false }
    try {
        if (-not [IO.File]::Exists($marker)) { return $false }
        $workName = [IO.File]::ReadAllText($marker)
        if ($workName -cnotmatch '\A\.update-[0-9a-f]{32}\z') { throw 'Повреждён журнал обновления.' }
        $work = Join-Path $Installed $workName
        $backup = Join-Path $work 'old'
        if (-not [IO.Directory]::Exists($backup)) { throw 'Нет резервной копии обновления.' }
        $failed = @(Restore-TrUpdateFiles $Installed $backup)
        if ($failed.Count -gt 0) { throw "Не восстановлены $($failed -join ', ')." }
        [IO.File]::Delete($marker)
        Remove-Item -LiteralPath $work -Force -Recurse -ErrorAction SilentlyContinue
        return $true
    } finally { $lock.Dispose() }
}

# Код уже установлен в Program Files. Настройки, PAC, правила и исходные копии
# не переустанавливаем. File.Replace сохраняет оригинал на том же диске.
function Invoke-TrUpdateTransaction([string]$Installed, [string]$Staged, [string]$Backup) {
    foreach ($name in $TrUpdateFiles) {
        foreach ($dir in @($Installed, $Staged)) {
            $file = Join-Path $dir $name
            if (-not [IO.File]::Exists($file) -or ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Нет обычного файла $file."
            }
        }
    }
    $marker = Join-Path $Installed 'pending-update.txt'
    if ([IO.File]::Exists($marker)) { throw 'Предыдущее обновление не завершено.' }
    Write-TrText $marker (Split-Path (Split-Path $Backup -Parent) -Leaf)
    try {
        Stop-TrUpdateTasks
        foreach ($name in $TrUpdateFiles) {
            [IO.File]::Replace((Join-Path $Staged $name), (Join-Path $Installed $name), (Join-Path $Backup $name))
        }
        Start-TrUpdateTasks
        Wait-TrProtection
        [IO.File]::Delete($marker)
    } catch {
        $failure = $_.Exception.Message
        # Пытаемся вернуть каждый файл, даже если один из них занят.
        try { Stop-TrUpdateTasks } catch { }
        $failed = @(Restore-TrUpdateFiles $Installed $Backup)
        $protectionError = $null
        if (-not @($failed | Where-Object { $_ -in @('system.ps1','common.ps1','guard.ps1','service.ps1') }).Count) {
            try { Start-TrUpdateTasks; Wait-TrProtection }
            catch { $protectionError = $_.Exception.Message }
        }
        if ($failed.Count -gt 0) {
            throw "ROLLBACK: $failure. Не удалось восстановить $($failed -join ', '). Копия в $Backup."
        }
        try { [IO.File]::Delete($marker) } catch { throw "ROLLBACK: $failure. Копия в $Backup." }
        # Недоступный Happ не означает ошибку возврата файлов. После восстановления
        # связи можно повторить обновление без перезагрузки Windows.
        if ($null -ne $protectionError) { throw "UNCONFIRMED: $failure. $protectionError" }
        throw "RESTORED: $failure"
    }
}
