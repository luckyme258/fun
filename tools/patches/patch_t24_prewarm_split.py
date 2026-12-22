# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
# 给 prewarm 加分段计时：collect / DWrite glyphIndices / DWrite glyphMetrics / GDI bulk
# 目的：3.2 s 到底花在哪一段，不许猜
import io

p = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(p, "r", encoding="utf-8", newline="").read()


def sub1(old, new):
    global s
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:70])
    s = s.replace(old, new, 1)


sub1(
    "        const src = g_pre_src orelse return;\r\n        if (advGdi()) return; // 回退开关：完全不预热 = 老的逐字路径\r\n        const alloc = self.alloc;\r\n",
    "        const src = g_pre_src orelse return;\r\n        if (advGdi()) return; // 回退开关：完全不预热 = 老的逐字路径\r\n        const alloc = self.alloc;\r\n"
    "        const _t0 = qpcNs();\r\n        var _t1: u64 = 0;\r\n        var _t2: u64 = 0;\r\n        var _t3: u64 = 0;\r\n        defer {\r\n"
    "            std.debug.print(\"[adv] prewarm collect={d}us dwidx={d}us dwmet={d}us gdi={d}us n={d}\\n\", .{\r\n"
    "                (@divTrunc(_t1 - _t0, 1000)), (@divTrunc(_t2 - _t1, 1000)), (@divTrunc(_t3 - _t2, 1000)), (@divTrunc(qpcNs() - _t3, 1000)), g_prew_n,\r\n"
    "            });\r\n        }\r\n",
)

sub1(
    "        if (cps.items.len == 0) return;\r\n        const n = cps.items.len;\r\n",
    "        g_prew_n = cps.items.len;\r\n        _t1 = qpcNs();\r\n        if (cps.items.len == 0) return;\r\n        const n = cps.items.len;\r\n",
)

# glyphIndices 之后
sub1(
    "        self.face.glyphIndices(cps.items, ids) catch {};\r\n",
    "        self.face.glyphIndices(cps.items, ids) catch {};\r\n        _t2 = qpcNs();\r\n",
)

# glyphMetrics 之后（主字体批量段结束）
sub1(
    "        // 主字体没有的字：沿回退链批量量，回退字体也都画不出的最后问主 dc\r\n",
    "        _t3 = qpcNs();\r\n        // 主字体没有的字：沿回退链批量量，回退字体也都画不出的最后问主 dc\r\n",
)

# 全局计数
sub1(
    "var g_bulk_fail_cnt: usize = 0;\r\n",
    "var g_bulk_fail_cnt: usize = 0;\r\nvar g_prew_n: usize = 0;\r\n",
)

io.open(p, "w", encoding="utf-8", newline="").write(s)
print("OK")
