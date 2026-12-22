# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""测量脚本加前置检查：有 zig/msbuild/node/cargo/fun 在跑就直接 abort，不出数。"""
import io
import sys

P = r"E:\codes\fun\tools\t24_measure.ps1"
s = io.open(P, encoding="utf-8-sig", newline="").read()
nl = "\r\n" if "\r\n" in s else "\n"

anchor = "$ErrorActionPreference = 'Stop'" + nl
if "竞争进程前置检查" in s:
    print("skip: already patched")
    sys.exit(0)

patch = anchor + nl.join([
    "# ---- 竞争进程前置检查（2026-12-22 立）：非空直接 abort，别靠自觉 ----",
    "$busy = @(Get-Process zig, msbuild, node, cargo, fun -ErrorAction SilentlyContinue)",
    "if ($busy.Count -gt 0) {",
    '    $who = ($busy | ForEach-Object { "$($_.Name)#$($_.Id)@$($_.StartTime.ToString(\'HH:mm:ss\'))" }) -join \' \'',
    '    Write-Host "[abort] 有竞争进程在跑，本组数不出：$who"',
    '    Write-Host "[abort] 等它们退场后重跑（绝对毫秒只有在机器干净时才算数）"',
    "    exit 2",
    "}",
    "",
]) 
n = s.count(anchor)
if n != 1:
    print("FAIL: %d" % n); sys.exit(1)
s = s.replace(anchor, patch)
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok patched")
