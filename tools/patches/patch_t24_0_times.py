# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0：出图模式补齐两件事。

1. 出图模式原来**从不跑脚本**（script_pending 只在 onLoaded 里置位，而出图模式走的是
   `nav.go` 直路）—— 探针页的 JS 一次都没跑过，[js]/[dom]/[dom4] 永远打不出来。
   补：开完页就把 script_pending 置上，交给 frameStep 去跑。
2. `FUN_OPEN_TIMES=n`：同一份 HTML 连开 n 次（每次是新文档、字形缓存是热的），
   用来量「二次打开同页」那一格（[paint] doc ≤2 ms、[atlas] hit ≥90%）。
"""
import io
import sys

PATH = r"E:\codes\fun\src\main.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()

OLD = (
    "            g_pre = p1;\r\n"
    "            const ok = if (p1.ok) blk: {\r\n"
    "                nav.go(p1.url) catch break :blk false;\r\n"
    "                break :blk true;\r\n"
    "            } else false;\r\n"
    "            g_pre = null;\r\n"
    "            const t2 = gfx.nowNs();\r\n"
    '            std.debug.print("[app] 抓取 {d} ms / 解析 {d} ms / ok={}\\n", .{\r\n'
    "                @divTrunc(t1 - t0, 1_000_000), @divTrunc(t2 - t1, 1_000_000), ok,\r\n"
    "            });\r\n"
    "            if (p1.html.len > 0) alloc.free(p1.html);\r\n"
    "            alloc.free(p1.url);\r\n"
    "            if (p1.why.len > 0) alloc.free(p1.why);\r\n"
    "            alloc.destroy(p1);\r\n"
    "            if (ok) afterNavigate(&st);\r\n"
    "            paintFull(&st); // 第一帧画的是空页，抓完必须重画一帧再读像素\r\n"
)

NEW = (
    "            g_pre = p1;\r\n"
    "            // `FUN_OPEN_TIMES=n`：同一份 HTML 连开 n 次。第 2 次起 = 「二次打开同页」，\r\n"
    "            // 字形缓存是热的，这一格才量得准。默认 1（老行为）。\r\n"
    "            var nbuf: [16]u8 = undefined;\r\n"
    '            const ntxt = envStr("FUN_OPEN_TIMES", &nbuf);\r\n'
    "            const reps: usize = if (ntxt.len > 0) (std.fmt.parseInt(usize, ntxt, 10) catch 1) else 1;\r\n"
    "            var ok = false;\r\n"
    "            var rep: usize = 0;\r\n"
    "            while (rep < @max(reps, 1)) : (rep += 1) {\r\n"
    "                if (rep > 0) {\r\n"
    "                    // 重新算一次「打开」：新文档、新排版，字形缓存是热的\r\n"
    "                    g_ttfp_t0_ms = nowMs();\r\n"
    "                    g_ttfp_net_ms = 0;\r\n"
    "                    g_ttfp_js_ms = 0;\r\n"
    "                    g_ttfp_armed = false;\r\n"
    "                    page.resetDomStats();\r\n"
    "                    text.resetAtlasStats();\r\n"
    "                }\r\n"
    "                ok = if (p1.ok) blk: {\r\n"
    "                    nav.go(p1.url) catch break :blk false;\r\n"
    "                    break :blk true;\r\n"
    "                } else false;\r\n"
    "                const t2 = gfx.nowNs();\r\n"
    '                std.debug.print("[app] 抓取 {d} ms / 解析 {d} ms / ok={} open#{d}/{d}\\n", .{\r\n'
    "                    @divTrunc(t1 - t0, 1_000_000), @divTrunc(t2 - t1, 1_000_000), ok, rep + 1, reps,\r\n"
    "                });\r\n"
    "                if (ok) afterNavigate(&st);\r\n"
    "                paintFull(&st); // 第一帧画的是空页，抓完必须重画一帧再读像素\r\n"
    "                // 出图模式也要跑脚本：以前这里不置 script_pending，\r\n"
    "                // 探针页的 JS 一次都没跑过（[js]/[dom]/[dom4] 永远打不出来）\r\n"
    "                if (ok) {\r\n"
    "                    if (st.nav.current()) |pg| {\r\n"
    "                        if (!pg.scripts_done) st.script_pending = true;\r\n"
    "                    }\r\n"
    "                }\r\n"
    "            }\r\n"
    "            g_pre = null;\r\n"
    "            if (p1.html.len > 0) alloc.free(p1.html);\r\n"
    "            alloc.free(p1.url);\r\n"
    "            if (p1.why.len > 0) alloc.free(p1.why);\r\n"
    "            alloc.destroy(p1);\r\n"
)

n = src.count(OLD)
if n != 1:
    print("FAIL: 命中 %d 次" % n)
    sys.exit(1)

src = src.replace(OLD, NEW)
with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
