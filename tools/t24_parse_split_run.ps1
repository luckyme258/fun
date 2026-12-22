# SPDX-License-Identifier: GPL-3.0-or-later
param(
    [int]$MaxWaitSec = 900,
    [string]$Out = "C:\Windows\TEMP\parse_split.txt"
)
# T24-0：parse-split 探针的「干净环境」跑法
#
# 纪律（监工 0 号定的四点）：
#   fun=0/1（只能是自己那只） zig=0（不许有别的编译在抢 2 核） wsearch=Stopped idle<5%
# 所以先等别人的 zig 编译退场，再构建，构建完再等一次，最后才跑探针。
$ErrorActionPreference = 'Stop'
$exe = 'E:\codes\fun\zig-out-fast\bin\parse_split.exe'

function Wait-NoZig([int]$limit) {
    $t0 = Get-Date
    while ($true) {
        $n = @(Get-Process zig -ErrorAction SilentlyContinue).Count
        if ($n -eq 0) { return $true }
        if (((Get-Date) - $t0).TotalSeconds -gt $limit) {
            "[wait] 超时：仍有 zig=$n 在跑"
            return $false
        }
        Start-Sleep -Seconds 10
    }
}

"[step1] 等别人的编译退场 (limit ${MaxWaitSec}s)" 
if (-not (Wait-NoZig $MaxWaitSec)) { exit 2 }

"[step2] 构建 parse_split (-Dfast)"
Push-Location 'E:\codes\fun'
& D:\tools\zig\zig.exe build -Dfast --prefix E:\codes\fun\zig-out-fast 2>&1 |
    Select-String -Pattern 'error|\.zig:' | Select-Object -First 12 | ForEach-Object { $_.Line }
Pop-Location
if (-not (Test-Path $exe)) { "[fail] 没有 $exe"; exit 3 }

"[step3] 构建后再等一次（自己那只 zig 也要退场）"
if (-not (Wait-NoZig 120)) { exit 4 }
Start-Sleep -Seconds 2

$idle = (Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples 3).CounterSamples |
    ForEach-Object { [math]::Round($_.CookedValue, 1) }
$funN = @(Get-Process fun -ErrorAction SilentlyContinue).Count
$zigN = @(Get-Process zig -ErrorAction SilentlyContinue).Count
$ws = (Get-Service WSearch).Status
"[env] fun=$funN zig=$zigN wsearch=$ws idle=$($idle -join '/')%"

"[step4] 跑探针 → $Out"
$t0 = Get-Date
& $exe *> $Out
"[done] {0:N1}s  输出 $((Get-Item $Out).Length) 字节" -f ((Get-Date) - $t0).TotalSeconds
