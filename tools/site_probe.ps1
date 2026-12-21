# SPDX-FileCopyrightText: 2026 luckyme258
# SPDX-License-Identifier: GPL-3.0-or-later
#
# T7-S2 真站点体检（降级版）：只测「抓得到 / 排得出 / 画得出」这一段。
#
# 为什么不是规格里的完整五列：本仓库当前没有 fun.exe，也没有「真 URL + 跑页面 JS」
# 的跑测器（probe_net 只抓 + 排版，probe_t7e_script 只吃离线夹具）。所以本脚本
# 给的是 L1（可抓 + 可排版）这一档的硬数字，L2–L4（控制台报错 / DOM 断言 / 首屏
# 耗时）留给有 JS 驱动的下一版，不在这里假装有。
#
# 用法：
#   .\tools\site_probe.ps1 -Sites .\tools\sites_23.txt -Width 1280
#   .\tools\site_probe.ps1 -Sites ... -Csv C:\Windows\TEMP\sites\report.csv
#
# sites 文件每行：档位<TAB>名称<TAB>URL，`#` 开头为注释。
# 输出：每个站点一份 <序号>_<名称>.html / .bmp，外加一张 CSV 与控制台表。

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Sites,
    [int]$Width = 1280,
    [int]$Timeout = 25,
    [string]$OutDir = "$env:TEMP\sites",
    [string]$Probe = "",
    [string]$Csv = ""
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Write-Utf8([string]$path, [string]$text) {
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

# charset → .NET 编码名（GB 系列统一走 GB18030，超集，不会比 GBK 少字）
function Resolve-Encoding([string]$name) {
    if ([string]::IsNullOrWhiteSpace($name)) { return [System.Text.Encoding]::UTF8 }
    $n = $name.Trim().ToLower().Trim('"', "'")
    switch -Regex ($n) {
        '^(gb2312|gbk|gb18030|x-gbk|cp936)$' { return [System.Text.Encoding]::GetEncoding(54936) }
        '^(utf-?8)$' { return [System.Text.Encoding]::UTF8 }
        '^(big5)$' { return [System.Text.Encoding]::GetEncoding(950) }
        default {
            try { return [System.Text.Encoding]::GetEncoding($n) }
            catch { return [System.Text.Encoding]::UTF8 }
        }
    }
}

# HTTP 头没有 charset 时，从 <meta charset> / <meta http-equiv> 里读（只看前 4KB）
function SniffCharset([byte[]]$bytes, [string]$contentType) {
    if ($contentType -match 'charset\s*=\s*"?([\w\-]+)"?') { return $Matches[1] }
    $head = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes, 0, [Math]::Min(4096, $bytes.Length))
    if ($head -match '<meta[^>]+charset\s*=\s*"?([\w\-]+)"?') { return $Matches[1] }
    return $null
}

# litehtml 侧按 UTF-8 吃字节；转码后把 meta 改写成 utf-8，免得它按旧 charset 二次误解
function Normalize-Meta([string]$html) {
    $rx = New-Object System.Text.RegularExpressions.Regex('<meta[^>]+charset\s*=\s*"?[\w\-]+"?[^>]*>', 'IgnoreCase')
    if ($rx.IsMatch($html)) {
        return $rx.Replace($html, '<meta charset="utf-8">', 1)
    }
    $head = New-Object System.Text.RegularExpressions.Regex('<head[^>]*>', 'IgnoreCase')
    if ($head.IsMatch($html)) {
        return $head.Replace($html, { param($m) $m.Value + '<meta charset="utf-8">' }, 1)
    }
    return $html
}

# 抓原始字节：用 WebClient.DownloadData 拿 byte[]。
# 两条踩过的坑：
#   1) Invoke-WebRequest 在 chunked / 无 Content-Length 的响应上 RawContentStream 是 $null；
#   2) PS 5.1 里 HttpClient.SendAsync(...).Result 会静默给 $null（Task 绑定问题），
#      表现成「状态码 0 + 不能对 Null 值表达式调用方法」，把真错误（DNS 劫持 / TLS 被重置）全遮掉。
function Fetch([string]$url, [ref]$bytes, [ref]$status, [ref]$ctype) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) fun-site-probe/1.0')
    $wc.Headers.Add('Accept', 'text/html,application/xhtml+xml,*/*;q=0.8')
    try {
        $bytes.Value = $wc.DownloadData($url)
        $status.Value = 200
        $raw = [string]$wc.ResponseHeaders['Content-Type']
        if (-not [string]::IsNullOrWhiteSpace($raw)) { $ctype.Value = $raw }
    }
    catch {
        # 剥到最内层才有真原因（SocketException / WebException 402/403…）
        $e = $_.Exception
        while ($null -ne $e.InnerException) { $e = $e.InnerException }
        $code = 0
        if ($e -is [System.Net.WebException] -and $null -ne $e.Response) { $code = [int]$e.Response.StatusCode }
        $status.Value = $code
        throw ("{0}: {1}" -f $e.GetType().Name, $e.Message)
    }
    finally { $wc.Dispose() }
}

function Parse-ProbeOutput([string[]]$lines) {
    $m = @{}
    foreach ($line in $lines) {
        if ($line -match '^\s*doc_create\s*:\s*([\d\.]+)') { $m.doc_create = [double]$Matches[1] }
        elseif ($line -match '^\s*render\(layout\)\s*:\s*([\d\.]+)') { $m.render = [double]$Matches[1] }
        elseif ($line -match '^\s*draw\(full page\)\s*:\s*([\d\.]+)') { $m.draw = [double]$Matches[1] }
        elseif ($line -match '^\s*page height\s*:\s*([\d\.]+)') { $m.height = [double]$Matches[1] }
        elseif ($line -match '^\s*text\s*:\s*(\d+)\s+\(empty (\d+), chars (\d+)\)') {
            $m.text = [int]$Matches[1]; $m.chars = [int]$Matches[3]
        }
        elseif ($line -match '^\s*solid fill\s*:\s*(\d+)') { $m.fill = [int]$Matches[1] }
        elseif ($line -match '^\s*borders\s*:\s*(\d+)') { $m.borders = [int]$Matches[1] }
        elseif ($line -match '^\s*image\s*:\s*(\d+)') { $m.image = [int]$Matches[1] }
        elseif ($line -match '^\s*fonts created\s*:\s*(\d+)') { $m.fonts = [int]$Matches[1] }
    }
    return $m
}

if (-not (Test-Path -LiteralPath $Sites)) { throw "站点清单不存在：$Sites" }
if ([string]::IsNullOrWhiteSpace($Probe)) {
    $Probe = Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'zig-out\bin') 'probe_site.exe'
}
if (-not (Test-Path -LiteralPath $Probe)) { throw "找不到 probe_site.exe：$Probe（先 zig build -Drelease）" }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }

$rows = New-Object System.Collections.ArrayList
$i = 0
foreach ($raw in Get-Content -LiteralPath $Sites -Encoding UTF8) {
    $line = $raw.Trim()
    if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
    $parts = $line -split "`t"
    if ($parts.Count -lt 3) { continue }
    $tier = $parts[0].Trim(); $name = $parts[1].Trim(); $url = $parts[2].Trim()
    $i++
    $row = [ordered]@{
        n = $i; tier = $tier; site = $name; url = $url
        http = 0; bytes = 0; charset = ''; height = 0.0; chars = 0
        text = 0; fill = 0; borders = 0; image = 0
        doc_create = 0.0; render = 0.0; draw = 0.0
        bmp = ''; err = ''
    }
    $safe = ('{0:d2}_{1}' -f $i, ($name -replace '[^\w\-]', '_'))
    Write-Host ("[{0:d2}] {1,-14} {2}" -f $i, $name, $url) -NoNewline
    try {
        $bytes = $null; $status = 0; $ctype = ''
        Fetch $url ([ref]$bytes) ([ref]$status) ([ref]$ctype)
        $row.http = $status
        $row.bytes = $bytes.Length
        $cs = SniffCharset $bytes $ctype
        $row.charset = if ($cs) { $cs } else { '(默认utf-8)' }
        $enc = Resolve-Encoding $cs
        $text = $enc.GetString($bytes)
        $text = Normalize-Meta $text
        $htmlPath = Join-Path $OutDir "$safe.html"
        Write-Utf8 $htmlPath $text
        $bmpPath = Join-Path $OutDir "$safe.bmp"
        $out = & $Probe $htmlPath $Width $bmpPath 2>&1 | ForEach-Object { $_.ToString() }
        $m = Parse-ProbeOutput $out
        foreach ($k in @('height', 'chars', 'text', 'fill', 'borders', 'image', 'doc_create', 'render', 'draw')) {
            if ($m.ContainsKey($k)) { $row[$k] = $m[$k] }
        }
        if (Test-Path -LiteralPath $bmpPath) { $row.bmp = (Split-Path -Leaf $bmpPath) }
        Write-Host ("  HTTP {0} · {1} B · {2} · 高 {3}px · 字 {4} · {5}/{6}/{7} ms" -f $row.http, $row.bytes, $row.charset, $row.height, $row.chars, $row.doc_create, $row.render, $row.draw)
    }
    catch {
        $row.err = $_.Exception.Message
        Write-Host ("  ERR {0}" -f $row.err)
    }
    [void]$rows.Add([pscustomobject]$row)
}

$rows | Format-Table -AutoSize @{L = '#'; E = { $_.n } },
    @{L = '档'; E = { $_.tier } }, @{L = '站点'; E = { $_.site } },
    @{L = 'HTTP'; E = { $_.http } }, @{L = '字节'; E = { $_.bytes } },
    @{L = '高px'; E = { $_.height } }, @{L = '字形'; E = { $_.chars } },
    @{L = '建树ms'; E = { $_.doc_create } }, @{L = '排版ms'; E = { $_.render } },
    @{L = '绘制ms'; E = { $_.draw } } |
    Out-String -Width 200 | Write-Host

$ok = ($rows | Where-Object { $_.err -eq '' }).Count
Write-Host ("RESULT: 抓到并排出 {0}/{1}；失败 {2} 个" -f $ok, $rows.Count, ($rows.Count - $ok))

if (-not [string]::IsNullOrWhiteSpace($Csv)) {
    $rows | Export-Csv -LiteralPath $Csv -NoTypeInformation -Encoding UTF8
    Write-Host "CSV: $Csv"
}
