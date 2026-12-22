# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""advs 命中/未命中各自的耗时与回退链次数：判「命中也要 6 us」还是「miss 太贵」。"""
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"


def rep(old, new, tag):
    global s
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    s = s.replace(old, new)


rep(nl.join([
    "pub var adv_hit: u64 = 0; // advs 命中（P0-A）",
    "pub var adv_miss: u64 = 0; // advs 未命中（P0-A）",
]) + nl,
    nl.join([
        "pub var adv_hit: u64 = 0; // advs 命中（P0-A）",
        "pub var adv_miss: u64 = 0; // advs 未命中（P0-A）",
        "pub var adv_hit_ns: u64 = 0; // 命中总耗时",
        "pub var adv_miss_ns: u64 = 0; // 未命中总耗时（含回退链）",
        "pub var adv_fb: u64 = 0; // 走回退链（GetTextExtentPoint32W）的次数",
    ]) + nl,
    "adv.ns.decl")

rep(nl.join([
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            return w;",
    "        }",
    "        adv_miss += 1;",
]) + nl,
    nl.join([
    "        const _ta = gfx.nowNs();",
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            adv_hit_ns += @intCast(gfx.nowNs() - _ta);",
    "            return w;",
    "        }",
    "        adv_miss += 1;",
        "        defer adv_miss_ns += @intCast(gfx.nowNs() - _ta);",
    ]) + nl,
    "adv.ns.count")

rep(nl.join([
    "        } else {",
    "            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，几微秒，不出位图）",
]) + nl,
    nl.join([
    "        } else {",
    "            adv_fb += 1;",
    "            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，几微秒，不出位图）",
]) + nl,
    "adv.ns.fb")

rep(nl.join([
    '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d}\\n", .{',
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss,",
    "    });",
]) + nl,
    nl.join([
        '    const ah: f64 = if (adv_hit == 0) 0 else @as(f64, @floatFromInt(adv_hit_ns)) / @as(f64, @floatFromInt(adv_hit));',
        '    const am: f64 = if (adv_miss == 0) 0 else @as(f64, @floatFromInt(adv_miss_ns)) / @as(f64, @floatFromInt(adv_miss));',
        '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0}\\n", .{',
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
    "    });",
    ]) + nl,
    "adv.ns.print")

with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("done")
