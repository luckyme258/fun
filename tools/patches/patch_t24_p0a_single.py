# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""P0-A 修复：单字 measure 走全页共享的 advs 表（advOf），miss 路径与快路径逐字等价。"""
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"

old = nl.join([
    "        const n = decode(text, &cps);",
    "        if (n == 0) return 0;",
    "",
]) + nl
new = nl.join([
    "        const n = decode(text, &cps);",
    "        if (n == 0) return 0;",
    "",
    "        // P0-A：单字调用先查全页共享宽度表（advs）。CJK 页面实测 10673 次调用 max=3B，全是单字。",
    "        // advOf 的 miss 路径与下面的快路径逐字等价（同 glyphIndices + glyphMetrics × scale），",
    "        // 所以宽度按位相同，不是近似 —— 由 diffpx=0 验证。",
    "        if (n == 1) return self.advOf(cps[0]);",
    "",
]) + nl

n = s.count(old)
if n != 1:
    print("FAIL: %d" % n); sys.exit(1)
s = s.replace(old, new, 1)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("ok")
