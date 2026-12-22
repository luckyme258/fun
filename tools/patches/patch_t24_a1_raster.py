# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""补上 A1 的分母：`[raster] glyphs_total / visible / offscreen / ratio`。

上一轮只有 g_pending_n，没有 total、没有打印点 —— 又一个"全 0 仪表"。这次：
- appendRun 里每画一个非空白字形 g_glyphs_drawn += 1（含图集命中）；
- resetPending() 同时清 drawn；
- paintFull 在 FUN_FRAME=1 时打一行 [raster]。
"""
import io
import sys

ROOT = r"E:\codes\fun"
def load(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()
def save(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)

# ---- text.zig ----
P = ROOT + r"\src\gfx\text.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

def rep(old, new, tag, count=1):
    global s
    n = s.count(old)
    if n != count:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    s = s.replace(old, new)
    print("ok[%s]" % tag)

rep("pub var g_pending_n: usize = 0;",
    "pub var g_pending_n: usize = 0;" + nl
    + "/// A1 分母：这一帧真正进图集（含命中）的非空白字形数",
    "g_drawn",
)
# 上面那行少了变量名，单独补
s = s.replace("/// A1 分母：这一帧真正进图集（含命中）的非空白字形数" + nl,
              "/// A1 分母：这一帧真正进图集（含命中）的非空白字形数" + nl
              + "pub var g_glyphs_drawn: usize = 0;" + nl, 1)

rep("pub fn resetPending() void {" + nl + "    g_pending_n = 0;" + nl + "}",
    "pub fn resetPending() void {" + nl
    + "    g_pending_n = 0;" + nl
    + "    g_glyphs_drawn = 0;" + nl
    + "}",
    "reset.both")

rep("            const c = self.cellFor(cp) catch continue;" + nl,
    "            if (cp != ' ') g_glyphs_drawn += 1;" + nl
    + "            const c = self.cellFor(cp) catch continue;" + nl,
    "count.drawn")
save(P, s)

# ---- main.zig ----
P = ROOT + r"\src\main.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
old = ("    if (s.frame_trace and text.g_pending_n > 0)" + nl
       + '        std.debug.print("[pending] n={d}（屏幕外，未光栅化）\\n", .{text.g_pending_n});' + nl)
new = ("    if (s.frame_trace) {" + nl
       + "        const vis = text.g_glyphs_drawn;" + nl
       + "        const off = text.g_pending_n;" + nl
       + "        const tot = vis + off;" + nl
       + "        const ratio: f64 = if (tot == 0) 0 else @as(f64, @floatFromInt(vis)) * 100.0 / @as(f64, @floatFromInt(tot));" + nl
       + '        std.debug.print("[raster] glyphs_total={d} visible={d} offscreen={d} ratio={d:.1}%\\n", .{ tot, vis, off, ratio });' + nl
       + "    }" + nl)
if s.count(old) != 1:
    print("FAIL[main.raster]: %d" % s.count(old)); sys.exit(1)
s = s.replace(old, new)
save(P, s)
print("ok[main.raster]")
print("done")
