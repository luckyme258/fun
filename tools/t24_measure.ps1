param(
    [Parameter(Mandatory = $true)][string]$Url,
    [int]$Seconds = 6,
    [string]$Tag = "run",
    [string]$Exe = "E:\codes\fun\zig-out-t24\bin\fun.exe",
    [string]$ExtraEnv = "",
    [int]$WarmMs = 2500
)
# T24 取证采样器（一份脚本，三种场景共用）
#
# 口径纪律（docs/T24-JS能力上限抬升-2026-12-22.md + 12-22 追加）：
#   · 采样窗口从「页面已经跑完」之后开始，窗口内只数窗口内新增的 [frame] 行；
#   · 除自己这一只以外，机器上不许有第二只 fun（用户自己开的那只按 PID 报告、不碰）；
#   · 日志一律按 UTF-8 读（Get-Content 默认按 ANSI 读，中文行会变成乱码、正则匹配不上）。
$ErrorActionPreference = 'Stop'
# ---- 竞争进程前置检查（2026-12-22 立）：非空直接 abort，别靠自觉 ----
$busy = @(Get-Process zig, msbuild, node, cargo, fun -ErrorAction SilentlyContinue)
if ($busy.Count -gt 0) {
    $who = ($busy | ForEach-Object { "$($_.Name)#$($_.Id)@$($_.StartTime.ToString('HH:mm:ss'))" }) -join ' '
    Write-Host "[abort] 有竞争进程在跑，本组数不出：$who"
    Write-Host "[abort] 等它们退场后重跑（绝对毫秒只有在机器干净时才算数）"
    exit 2
}

$log = "C:\Windows\TEMP\t24_$Tag.err"
$bmp = "C:\Windows\TEMP\t24_$Tag.bmp"
Remove-Item $log, $bmp -ErrorAction SilentlyContinue

$env:FUN_FRAME = '1'
$env:FUN_OPEN = $Url
$env:FUN_SHOT = $bmp
$env:FUN_SHOT_HOLD = [string](($Seconds + 6) * 1000)
if ($ExtraEnv -ne "") {
    foreach ($kv in $ExtraEnv.Split(';')) {
        if ($kv.Trim() -eq "") { continue }
        $i = $kv.IndexOf('=')
        if ($i -gt 0) { Set-Item -Path ("Env:" + $kv.Substring(0, $i)) -Value $kv.Substring($i + 1) }
    }
}

$others = @(Get-Process fun -ErrorAction SilentlyContinue)
if ($others.Count -gt 0) {
    "NOTE: 采样前机器上已有 fun 进程（不是本脚本的）：" + (($others | ForEach-Object { "PID=$($_.Id)" }) -join ' ')
}

$p = Start-Process -FilePath $Exe -WorkingDirectory 'E:\codes\fun' -RedirectStandardError $log -PassThru
Start-Sleep -Milliseconds $WarmMs

if ($p.HasExited) { "FAIL: 进程提前退出"; Get-Content $log -Encoding UTF8 -Tail 20; exit 1 }

$off = (Get-Item $log).Length
$c0 = (Get-Process -Id $p.Id).CPU
$t0 = Get-Date
Start-Sleep -Seconds $Seconds
$t1 = Get-Date
$c1 = (Get-Process -Id $p.Id).CPU

$dt = ($t1 - $t0).TotalSeconds
$cpu = 0.0
if ($dt -gt 0) { $cpu = ($c1 - $c0) / $dt / 2.0 * 100.0 }

# 只统计采样窗口内新增的日志
$fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
$fs.Position = $off
$sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
$tail = $sr.ReadToEnd()
$sr.Close(); $fs.Close()

$frames = ([regex]::Matches($tail, '\[frame\]')).Count
$chrome = ([regex]::Matches($tail, '\[frame\] chrome')).Count
$content = ([regex]::Matches($tail, '\[frame\] content')).Count
$full = ([regex]::Matches($tail, '\[frame\] full')).Count
$fps = 0.0
if ($dt -gt 0) { $fps = $frames / $dt }

"=== $Tag  url=$Url  window=$([math]::Round($dt,2))s  pid=$($p.Id) ==="
"cpu%      = {0:N2}   (2 cores; CPU {1:N2}s in {2:N2}s)" -f $cpu, ($c1 - $c0), $dt
"frames    = $frames  fps={0:N1}  full=$full content=$content chrome=$chrome" -f $fps

if (-not $p.HasExited) { $p.WaitForExit(20000) | Out-Null }
if (-not $p.HasExited) { $p.Kill(); "KILLED(pid=$($p.Id))" }

"--- 全程摘要（整份日志，UTF-8） ---"
$full_log = Get-Content $log -Encoding UTF8
($full_log | Select-String -Pattern '\[ttfp\]|\[js\]|\[dom\]|\[dom4\]|\[atlas\]|\[mem\]|\[perf\]|\[load\]|\[lat\]|\[paint\]|\[page\]|\[app\]') |
    ForEach-Object { $_.Line }
