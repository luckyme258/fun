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
#   .\tools\site_probe.ps1 -Sites ... -MaxBytes 2097152 -Timeout 15   # 单页上限 2MB / 单站 15s
#
# 两条硬闸（2026-12-21 加，起因是 edition.cnn.com 的 7MB 单页把整轮卡死 10 分钟）：
#   -Timeout   ：单站超时，管连接、头、以及**每一次**读；超了立刻中断，不空等
#   -MaxBytes  ：单页字节上限，先看 Content-Length 预判，再边读边数，超了当场掐断
#
# sites 文件每行：档位<TAB>名称<TAB>URL，`#` 开头为注释。
# 输出：每个站点一份 <序号>_<名称>.html / .bmp，外加一张 CSV 与控制台表。

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Sites,
    [int]$Width = 1280,
    [int]$Timeout = 25,
    [int]$MaxBytes = 4194304,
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

# 抓原始字节：HttpWebRequest 流式读，边读边数，两道硬闸。
# 踩过的坑，别改回去：
#   1) Invoke-WebRequest 在 chunked / 无 Content-Length 的响应上 RawContentStream 是 $null；
#   2) PS 5.1 里 HttpClient.SendAsync(...).Result 会静默给 $null，真错误（DNS 劫持 / TLS 重置）全被遮掉；
#   3) WebClient 没有超时也没有字节上限 —— CNN 那个 7MB 页就是在这里挂死 10 分钟的。
function Fetch([string]$url, [ref]$bytes, [ref]$status, [ref]$ctype) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) fun-site-probe/1.0'
    $req.Accept = 'text/html,application/xhtml+xml,*/*;q=0.8'
    $req.Timeout = $Timeout * 1000
    # 单次读最多等 8s（比总预算小），这样「超时」判定最多晚 8s 落地，不会一路空等
    $req.ReadWriteTimeout = [Math]::Min($Timeout, 8) * 1000
    $req.AllowAutoRedirect = $true
    $req.MaximumAutomaticRedirections = 3
    try { $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate } catch { }
    $resp = $null
    $stream = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        try {
            $resp = $req.GetResponse()
        }
        catch {
            $e = $_.Exception
            while ($null -ne $e.InnerException) { $e = $e.InnerException }
            $code = 0
            if ($e -is [System.Net.WebException] -and $null -ne $e.Response) { $code = [int]$e.Response.StatusCode }
            $status.Value = $code
            throw ("{0}: {1}" -f $e.GetType().Name, $e.Message)
        }
        $status.Value = [int]$resp.StatusCode
        if (-not [string]::IsNullOrWhiteSpace($resp.ContentType)) { $ctype.Value = $resp.ContentType }
        if ($sw.Elapsed.TotalSeconds -gt $Timeout) {
            throw ("超时：拿到响应头已用 {0:N1}s > -Timeout {1}s（跳转累计，不继续读）" -f $sw.Elapsed.TotalSeconds, $Timeout)
        }
        $len = $resp.ContentLength
        if ($len -gt $MaxBytes) {
            throw ("超上限：Content-Length {0} B > -MaxBytes {1} B（不下载）" -f $len, $MaxBytes)
        }
        $stream = $resp.GetResponseStream()
        $ms = New-Object System.IO.MemoryStream
        $buf = New-Object byte[] 65536
        while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
            $ms.Write($buf, 0, $n)
            if ($sw.Elapsed.TotalSeconds -gt $Timeout) {
                throw ("超时：读正文已用 {0:N1}s > -Timeout {1}s（已读 {2} B）" -f $sw.Elapsed.TotalSeconds, $Timeout, $ms.Length)
            }
            if ($ms.Length -gt $MaxBytes) {
                throw ("超上限：已读 {0} B > -MaxBytes {1} B（已掐断）" -f $ms.Length, $MaxBytes)
            }
        }
        $bytes.Value = $ms.ToArray()
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($null -ne $resp) { $resp.Dispose() }
    }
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
