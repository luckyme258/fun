# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0：把 litehtml 侧的两段账（gumbo+create_node / rebuild_render_tree）接到 [phase2] 上。

为什么需要：实测 app 路径 fun_doc_create 在 32 KB 中文页要 1388 ms，而同一份 HTML 在
probe_parse 里同样两个调用只要 48 ms（29 倍）。没有这两段就只能在 create 内部猜。
"""
import io
import sys

PATH = r"E:\codes\fun\src\page\page.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()

nl = "\r\n" if "\r\n" in src else "\n"

OLD_LINES = [
    "        const t_parse = gfx.nowNs();",
    "        const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;",
]
NEW_LINES = [
    "        const t_parse = gfx.nowNs();",
    "        // T24-0：这一段要能再往下拆（gumbo+create_node vs rebuild_render_tree）",
    "        const want_phase = phaseOn();",
    "        if (want_phase) zf.fun_stat_reset();",
    "        const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;",
]

OLD2_LINES = [
    '        if (phaseOn()) std.debug.print("[phase] canvas={d:.1} parse={d:.1} layout={d:.1} ms\\n", .{',
    "            nsToMs(out.canvas), nsToMs(out.parse), nsToMs(out.layout),",
    "        });",
]
NEW2_LINES = [
    "        if (want_phase) {",
    '            std.debug.print("[phase] canvas={d:.1} parse={d:.1} layout={d:.1} ms\\n", .{',
    "                nsToMs(out.canvas), nsToMs(out.parse), nsToMs(out.layout),",
    "            });",
    '            std.debug.print("[phase2] gumbo+create_node={d:.1} rebuild={d:.1} ms elems={d}\\n", .{',
    "                nsToMs(@intCast(zf.fun_stat_parse_ns_get())),",
    "                nsToMs(@intCast(zf.fun_stat_rebuild_ns_get())),",
    "                zf.fun_stat_dom_n_get(),",
    "            });",
    "        }",
]

pairs = [
    (nl.join(OLD_LINES) + nl, nl.join(NEW_LINES) + nl, "reset"),
    (nl.join(OLD2_LINES) + nl, nl.join(NEW2_LINES) + nl, "print"),
]

for old, new, tag in pairs:
    n = src.count(old)
    if n != 1:
        print("FAIL[%s]: 命中 %d" % (tag, n))
        sys.exit(1)
    src = src.replace(old, new)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
