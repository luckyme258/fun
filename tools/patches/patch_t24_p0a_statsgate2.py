# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""statsgate 剩余步骤（前半已落地）。"""
import io
import sys

ROOT = r"E:\codes\fun"


def rd(p):
    with io.open(p, "r", encoding="utf-8-sig", newline="") as f:
        return f.read()


def wr(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def rep(s, old, new, tag, optional=False):
    n = s.count(old)
    if n == 0 and optional:
        print("skip[%s]" % tag)
        return s
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    return s.replace(old, new)


P = ROOT + r"\src\page\host.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s, nl.join([
    "    const ratio: f64 = if (hstat_measure_distinct_cp == 0) 0 else @as(f64, @floatFromInt(hstat_measure_n)) / @as(f64, @floatFromInt(hstat_measure_distinct_cp));",
    '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
    "        hstat_measure_n, hstat_measure_distinct_cp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
    "    });",
]) + nl,
    nl.join([
        "    // distinct_cp 直接读宽度表未命中数：同一帧内「adv_miss = 首次见该码点」，不再另建 map",
        "    const dcp: u64 = gfx.text.adv_miss;",
        "    const total_calls: u64 = gfx.text.adv_hit + dcp;",
        "    const ratio: f64 = if (dcp == 0) 0 else @as(f64, @floatFromInt(total_calls)) / @as(f64, @floatFromInt(dcp));",
        '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
        "        total_calls, dcp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
        "    });",
    ]) + nl,
    "host.print_dcp")

s = rep(s, nl.join([
    '    std.debug.print("[host] measure n={d} bytes={d} {d:.1} ms ({d:.0} ns/B) fontFor n={d} {d:.1} ms\\n", .{',
    "        hstat_measure_n, hstat_measure_bytes, @as(f64, @floatFromInt(hstat_measure_ns)) / 1e6, per_b,",
    "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
    "    });",
]) + nl,
    nl.join([
        '    std.debug.print("[host] measure n={d} bytes={d} {d:.1} ms ({d:.0} ns/B) fontFor n={d} {d:.1} ms stats={s}\\n", .{',
        "        hstat_measure_n, hstat_measure_bytes, @as(f64, @floatFromInt(hstat_measure_ns)) / 1e6, per_b,",
        "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
        '        if (statsOn()) "on" else "off",',
        "    });",
    ]) + nl,
    "host.print_flag")
wr(P, s)

P = ROOT + r"\src\gfx\text.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s, nl.join([
    "pub var adv_hit_ns: u64 = 0; // 命中总耗时",
    "pub var adv_miss_ns: u64 = 0; // 未命中总耗时（含回退链）",
]) + nl, "", "text.drop_ns_decl", optional=True)

if "    /// FUN_TIME_ADV=1 才计时" in s:
    start = s.index("    /// FUN_TIME_ADV=1 才计时")
    end = s.index("    fn advOf(self: *TextSystem, cp: u32) f32 {")
    s = s[:start] + s[end:]
    print("ok[text.drop_timeAdv]")

s = rep(s, nl.join([
    "        const tk = timeAdv();",
    "        const _ta: u64 = if (tk) now_ns.get() else 0;",
]) + nl, "", "text.drop_tk", optional=True)

s = rep(s, nl.join([
    "            if (tk) adv_hit_ns += now_ns.get() - _ta;",
]) + nl, "", "text.drop_hit_ns", optional=True)

s = rep(s, nl.join([
    "        if (tk) adv_miss_ns += now_ns.get() - _ta;",
]) + nl, "", "text.drop_miss_ns", optional=True)

s = rep(s, nl.join([
    "    const ah: f64 = if (adv_hit == 0) 0 else @as(f64, @floatFromInt(adv_hit_ns)) / @as(f64, @floatFromInt(adv_hit));",
    "    const am: f64 = if (adv_miss == 0) 0 else @as(f64, @floatFromInt(adv_miss_ns)) / @as(f64, @floatFromInt(adv_miss));",
]) + nl, "", "text.drop_ah_am")

s = rep(s,
    '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0} (ns 仅 FUN_TIME_ADV=1 时有值)\\n", .{',
    '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d}\\n", .{',
    "text.print_plain")

s = rep(s,
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb,",
    "text.print_args")
wr(P, s)

print("--- BOM / now_ns 使用 ---")
for f in ("src\\gfx\\text.zig", "src\\page\\host.zig"):
    b = open(ROOT + "\\" + f, "rb").read(3)
    print(f, "BOM!" if b == b"\xef\xbb\xbf" else "clean")
print("done")
