# -*- coding: utf-8 -*-
# 续 patch_t24_v1_paint_visible：page.zig 是 LF（不是 CRLF），用 LF 锚点补 [paint] 的可见率字段
import io

P = r"E:\codes\fun\src\page\page.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()
assert s.count("\r\n") == 0, "page.zig 不是纯 LF"


def sub1(old, new):
    global s
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:60])
    s = s.replace(old, new, 1)


sub1(
    '            std.debug.print("[paint] doc={d:.2} shapes={d} glyphs={d}\\n", .{\n'
    "                nsToMs(d_doc),\n"
    "                self.host.list.shapeCount() - before,\n"
    "                self.host.stats.glyphs - gl0,\n"
    "            });\n",
    '            std.debug.print("[paint] doc={d:.2} shapes={d} glyphs={d} visible={d} total={d} ratio={d:.1}% clip={d:.1}%\\n", .{\n'
    "                nsToMs(d_doc),\n"
    "                self.host.list.shapeCount() - before,\n"
    "                self.host.stats.glyphs - gl0,\n"
    "                gfx.text.p_vis,\n"
    "                gfx.text.p_tot,\n"
    "                if (gfx.text.p_tot == 0) 0.0 else @as(f64, @floatFromInt(gfx.text.p_vis)) * 100.0 / @as(f64, @floatFromInt(gfx.text.p_tot)),\n"
    "                if (gfx.text.p_tot == 0) 0.0 else @as(f64, @floatFromInt(gfx.text.p_clipd)) * 100.0 / @as(f64, @floatFromInt(gfx.text.p_tot)),\n"
    "            });\n"
    "            gfx.text.resetPaintVis();\n",
)

sub1(
    "        if (host_mod.trace_split) {\n            tracePaintDoc(\n",
    "        if (host_mod.trace_split) {\n            gfx.text.resetPaintVis();\n            tracePaintDoc(\n",
)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("OK")
