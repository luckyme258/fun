# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0：main.zig 改用模块级字形账（正文用的是 host 现建的 TextSystem，按实例记会漏）。"""
import io
import sys

PATH = r"E:\codes\fun\src\main.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()

REPS = [
    (
        "    s.font.resetStats();\r\n    s.small.resetStats();\r\n",
        "    text.resetAtlasStats();\r\n",
        "startLoad.atlas",
    ),
    (
        "    // 字形缓存账跟第一帧同一时刻打：同一个页面、同一段账\r\n"
        "    const hit = s.font.hit + s.small.hit;\r\n"
        "    const miss = s.font.miss + s.small.miss;\r\n"
        "    const disk = s.font.disk + s.small.disk;\r\n"
        '    std.debug.print("[atlas] hit={d} miss={d} disk={d}\\n", .{ hit, miss, disk });\r\n',
        "    // 字形缓存账跟第一帧同一时刻打：同一个页面、同一段账\r\n"
        "    // （账在 gfx/text.zig 模块层：正文用的是 host 现建的 TextSystem，按实例记会漏）\r\n"
        "    text.printAtlasStats();\r\n",
        "markTtfp.atlas",
    ),
    (
        "            st.font.resetStats();\r\n            st.small.resetStats();\r\n",
        "            text.resetAtlasStats();\r\n",
        "shot.atlas",
    ),
]

for old, new, why in REPS:
    n = src.count(old)
    if n < 1:
        print("FAIL[%s]: 命中 %d" % (why, n))
        sys.exit(1)
    src = src.replace(old, new)
    print("ok[%s] x%d" % (why, n))

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("done")
