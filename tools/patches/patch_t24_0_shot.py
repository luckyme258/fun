# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0 补丁 3：出图模式（FUN_OPEN + FUN_SHOT）也要有 ttfp / mem。

出图模式不走 startLoad/onLoaded，是自己 fetch + nav.go + paintFull 一条直路，
所以 ttfp 的起点、计数器清零、内存峰值都得在这里补一遍；否则探针页永远没有基线。
"""
import io
import sys

PATH = r"E:\codes\fun\src\main.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()


def sub(old, new, why):
    global src
    n = src.count(old)
    if n != 1:
        print("FAIL[%s]: 命中 %d 次" % (why, n))
        sys.exit(1)
    src = src.replace(old, new, 1)
    print("ok[%s]" % why)


sub(
    "            const t0 = gfx.nowNs();\r\n            const p1 = fetchPage(alloc, target);\r\n            const t1 = gfx.nowNs();\r\n",
    "            // T24-0：出图模式也是一次「打开」—— ttfp 从这一刻算起，计数器同时清零\r\n"
    "            g_ttfp_t0_ms = nowMs();\r\n"
    "            g_ttfp_net_ms = 0;\r\n"
    "            g_ttfp_js_ms = 0;\r\n"
    "            g_ttfp_armed = false;\r\n"
    "            page.resetDomStats();\r\n"
    "            st.font.resetStats();\r\n"
    "            st.small.resetStats();\r\n"
    "            const t0 = gfx.nowNs();\r\n"
    "            const p1 = fetchPage(alloc, target);\r\n"
    "            const t1 = gfx.nowNs();\r\n"
    "            g_ttfp_net_ms = @divTrunc(t1 - t0, 1_000_000);\r\n",
    "shot.ttfp",
)

sub(
    '        std.debug.print("[app] 首帧已存 {s}（{d}x{d}）\\n", .{ shot, canvas_w, canvas_h });\r\n',
    '        std.debug.print("[app] 首帧已存 {s}（{d}x{d}）\\n", .{ shot, canvas_w, canvas_h });\r\n'
    "        printPeakMem();\r\n",
    "shot.mem",
)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("done")
