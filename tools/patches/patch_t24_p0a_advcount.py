# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""advs 表命中/未命中记账，接到 [glyph] 行上，回答「单字缓存到底有没有省到」。"""
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"


def rep(old, new, tag, src=None):
    global s
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    s = s.replace(old, new)


rep(nl.join([
    "    fn advOf(self: *TextSystem, cp: u32) f32 {",
    "        if (self.advs.get(cp)) |w| return w;",
]) + nl,
    nl.join([
        "    /// advs 表命中/未命中（P0-A 取证：单字 measure 是否真的省到了）",
        "    pub var adv_hit: u64 = 0;",
        "    pub var adv_miss: u64 = 0;",
        "",
        "    fn advOf(self: *TextSystem, cp: u32) f32 {",
        "        if (self.advs.get(cp)) |w| {",
        "            adv_hit += 1;",
        "            return w;",
        "        }",
        "        adv_miss += 1;",
    ]) + nl,
    "adv.counters")

rep(nl.join([
    '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}%\\n", .{',
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio,",
    "    });",
]) + nl,
    nl.join([
        '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d}\\n", .{',
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss,",
    "    });",
]) + nl,
    "adv.print")

with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("done")
