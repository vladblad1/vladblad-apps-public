# Проверяем выпуск по HTTPS на GitHub. Закрытых ключей и токенов у клиента нет.
function Get-TrReleaseBytes([string]$Url, [int]$MaxBytes) {
    if ($MaxBytes -lt 1 -or $MaxBytes -gt 16777216) { throw 'Неверный предел загрузки.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $uri = [Uri]$Url
    for ($hop = 0; $hop -le 4; $hop++) {
        if ($uri.Scheme -ne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo -or $uri.Host -notin @(
                'raw.githubusercontent.com','api.github.com','github.com','release-assets.githubusercontent.com',
                'objects.githubusercontent.com','github-releases.githubusercontent.com')) { throw 'Адрес загрузки вне GitHub.' }
        $req = [Net.HttpWebRequest]::Create($uri)
        $req.UserAgent = 'AI-Traffic-Router'
        $req.AllowAutoRedirect = $false
        $req.Timeout = 15000
        $req.ReadWriteTimeout = 15000
        $req.Headers['Cache-Control'] = 'no-cache'
        $resp = $req.GetResponse()
        try {
            if ([int]$resp.StatusCode -in @(301,302,303,307,308)) {
                $uri = [Uri]::new($uri, $resp.Headers['Location'])
                continue
            }
            if ([int]$resp.StatusCode -ne 200 -or $resp.ContentLength -gt $MaxBytes) { throw 'Недопустимый ответ GitHub.' }
            $stream = $resp.GetResponseStream()
            $mem = New-Object IO.MemoryStream
            try {
                $buf = New-Object byte[] 65536
                $timer = [Diagnostics.Stopwatch]::StartNew()
                while (($n = $stream.Read($buf,0,$buf.Length)) -gt 0) {
                    if ($mem.Length + $n -gt $MaxBytes -or $timer.Elapsed.TotalSeconds -gt 60) { throw 'Превышен лимит загрузки.' }
                    $mem.Write($buf,0,$n)
                }
                if ($mem.Length -eq 0) { throw 'GitHub вернул пустой ответ.' }
                return ,$mem.ToArray()
            } finally { $mem.Dispose(); $stream.Dispose() }
        } finally { $resp.Dispose() }
    }
    throw 'Слишком много перенаправлений GitHub.'
}

function Get-TrVerifiedRelease {
    $repo = 'vladblad1/vladblad-apps-public'
    $feed = "https://raw.githubusercontent.com/$repo/main/apps/ai-traffic-router/releases/windows.json"
    $utf = [Text.UTF8Encoding]::new($false,$true)
    $envelope = $utf.GetString((Get-TrReleaseBytes $feed 32768)) | ConvertFrom-Json -ErrorAction Stop
    $bytes = [Convert]::FromBase64String($envelope.payload)
    $meta = $utf.GetString($bytes) | ConvertFrom-Json -ErrorAction Stop
    if ($meta.app -cne 'ai-traffic-router' -or $meta.platform -cne 'windows' -or
        $meta.version -isnot [string] -or $meta.version -cnotmatch '\A(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}\z' -or
        ($meta.size -isnot [long] -and $meta.size -isnot [int]) -or $meta.size -le 0 -or $meta.size -gt 16777216 -or
        $meta.sha256 -isnot [string] -or $meta.sha256 -cnotmatch '\A[a-f0-9]{64}\z' -or
        $meta.admin -isnot [bool] -or $meta.interruption -isnot [bool] -or !$meta.admin -or !$meta.interruption) {
        throw 'Неверное описание выпуска.'
    }
    foreach ($line in @($meta.changes,$meta.fixes)) {
        if ($line -isnot [string] -or !$line.Length -or $line.Length -gt 1200 -or $line -match '[\x00-\x09\x0b-\x1f]') { throw 'Неверный текст выпуска.' }
    }
    $tag = 'ai-traffic-router-v' + $meta.version
    $url = "https://github.com/$repo/releases/download/$tag/AI-Traffic-Router-windows-$($meta.version).zip"
    $api = "https://api.github.com/repos/$repo/releases/tags/$tag"
    $rel = $utf.GetString((Get-TrReleaseBytes $api 512000)) | ConvertFrom-Json -ErrorAction Stop
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
    if ($rel.tag_name -cne $tag -or $rel.draft -or $rel.prerelease -or $rel.author.id -ne 310193250 -or
        ($rel.body -split '\r?\n') -cnotcontains ('windows:' + $hash)) { throw 'GitHub не подтвердил издателя или описание выпуска.' }
    $matchesAsset = @($rel.assets | Where-Object {
        $_.browser_download_url -ceq $url -and $_.uploader.id -eq 310193250 -and
        $_.digest -ceq ('sha256:' + $meta.sha256) -and $_.size -eq $meta.size
    })
    if ($matchesAsset.Count -ne 1) { throw 'Архив не совпадает с выпуском автора.' }
    return $meta
}
