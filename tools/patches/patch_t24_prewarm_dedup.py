# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
# 去重：prewarm 收集后先排序+去重，只把 distinct cp 拼进 bulk 串
# 上一轮 bulk n=31701 而 distinct 只有 15/4710 级别 —— 每个重复字符都按 ~100us 收费
import io

p = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(p, "r", encoding="utf-8", newline="").read()


def sub1(old, new):
    global s
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:70])
    s = s.replace(old, new, 1)


sub1(
    "        g_prew_n = cps.items.len;\r\n        _t1 = qpcNs();\r\n        if (cps.items.len == 0) return;\r\n        const n = cps.items.len;\r\n",
    "        // 去重：同一个字量一次就够（bulk 是按字符收费的）\r\n"
    "        if (cps.items.len > 1) {\r\n"
    "            std.mem.sort(u32, cps.items, {}, std.sort.asc(u32));\r\n"
    "            var w: usize = 1;\r\n"
    "            var r: usize = 1;\r\n"
    "            while (r < cps.items.len) : (r += 1) {\r\n"
    "                if (cps.items[r] == cps.items[w - 1]) continue;\r\n"
    "                cps.items[w] = cps.items[r];\r\n"
    "                w += 1;\r\n"
    "            }\r\n"
    "            cps.shrinkRetainingCapacity(w);\r\n"
    "        }\r\n"
    "        g_prew_n = cps.items.len;\r\n"
    "        _t1 = qpcNs();\r\n"
    "        if (cps.items.len == 0) return;\r\n"
    "        const n = cps.items.len;\r\n",
)

io.open(p, "w", encoding="utf-8", newline="").write(s)
print("OK")
