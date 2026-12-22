# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""巡视第二轮：仪表比被测对象重。

1. 删掉 cbTextWidth 里的码点 map（page_allocator + 每次倍增 rehash = 116 ms 假账）。
   distinct_cp 直接读 text.adv_miss（同一帧内 adv_miss 就是「宽度表没命中 = 首次见该码点」）。
2. 其余 per-call 记账（长度分档 / phase / bytes）全部塞进 FUN_STATS 门后，默认关。
3. text.zig 的 hit_ns/miss_ns 计时整块删除（P0-A 已收口，不再要单次代价）。
"""
import io
import sys

ROOT = r"E:\codes\fun"


def rd(p):
    with io.open(p, "r", encoding="utf-8-sig", newline="") as f:
        return f.read()


def wr(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def rep(s, old, new, tag):
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    return s.replace(old, new)


# ================= host.zig =================
P = ROOT + r"\src\page\host.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

# --- 删 map 声明，换成 FUN_STATS 开关 ---
s = rep(s, nl.join([
    "/// 不同的**码点**个数（宽度表的 key 就是码点，指针去重口径不对）",
    "pub var hstat_measure_distinct_cp: u64 = 0;",
    "var mcp_set: std.AutoHashMapUnmanaged(u21, void) = .empty;",
]) + nl,
    nl.join([
        "/// per-call 统计总闸：FUN_STATS=1 才记（默认关，仪表开销必须远小于被测对象）",
        "var g_stats: ?bool = null;",
        "pub fn statsOn() bool {",
        "    if (g_stats) |v| return v;",
        '    const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_STATS");',
        "    var buf: [8]u16 = undefined;",
        "    const n = GetEnvironmentVariableW(name, &buf, buf.len);",
        "    const on = n > 0 and buf[0] != '0';",
        "    g_stats = on;",
        "    return on;",
        "}",
    ]) + nl,
    "host.stats_gate")

s = rep(s, nl.join([
    "    hstat_measure_distinct_cp = 0;",
    "    mcp_set.clearAndFree(std.heap.page_allocator);",
]) + nl,
    "",
    "host.reset_map")

# --- cbTextWidth：per-call 记账进门 ---
s = rep(s, nl.join([
    "    hstat_measure_n += 1;",
    "    hstat_measure_ns += @intCast(gfx.nowNs() - t0);",
    "    hstat_measure_bytes += s.len;",
    "    if (s.len <= 3) hstat_len_short += 1 else if (s.len <= 24) hstat_len_word += 1 else hstat_len_long += 1;",
    "    if (s.len > hstat_max_len) hstat_max_len = s.len;",
    "    switch (mphase) {",
    "        1 => hstat_m_open += 1,",
    "        2 => hstat_m_paint += 1,",
    "        else => hstat_m_other += 1,",
    "    }",
    "    // 码点去重（与 advs 表的 key 同口径）",
    "    const cl: u3 = std.unicode.utf8ByteSequenceLength(s[0]) catch 0;",
    "    if (cl <= s.len) {",
    "        const cp0 = std.unicode.utf8Decode(s[0..cl]) catch 0;",
    "        if (mcp_set.getOrPut(std.heap.page_allocator, @as(u21, @intCast(cp0))) catch null) |ent| {",
    "            if (!ent.found_existing) hstat_measure_distinct_cp += 1;",
    "        }",
    "    }",
]) + nl,
    nl.join([
    "    if (statsOn()) {",
    "        hstat_measure_n += 1;",
    "        hstat_measure_ns += @intCast(gfx.nowNs() - t0);",
    "        hstat_measure_bytes += s.len;",
    "        if (s.len <= 3) hstat_len_short += 1 else if (s.len <= 24) hstat_len_word += 1 else hstat_len_long += 1;",
    "        if (s.len > hstat_max_len) hstat_max_len = s.len;",
    "        switch (mphase) {",
    "            1 => hstat_m_open += 1,",
    "            2 => hstat_m_paint += 1,",
    "            else => hstat_m_other += 1,",
    "        }",
    "    }",
]) + nl,
    "host.cb_gate")

# t0 也只在 statsOn 时取（QPC 也不该白跑）
s = rep(s, nl.join([
    "    const t0 = gfx.nowNs();",
    "    const w = e.ts.measure(s) catch 0;",
]) + nl,
    nl.join([
    "    const st = statsOn();",
    "    const t0 = if (st) gfx.nowNs() else 0;",
    "    const w = e.ts.measure(s) catch 0;",
]) + nl,
    "host.t0_gate")

# --- [measure] 行：distinct_cp 读 adv_miss ---
s = rep(s, nl.join([
    "    const ratio: f64 = if (hstat_measure_distinct_cp == 0) 0 else @as(f64, @floatFromInt(hstat_measure_n)) / @as(f64, @floatFromInt(hstat_measure_distinct_cp));",
    '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
    "        hstat_measure_n, hstat_measure_distinct_cp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
    "    });",
]) + nl,
    nl.join([
        "    // distinct_cp 直接读宽度表的未命中数：同一帧内「adv_miss = 首次见该码点」",
        "    const dcp: u64 = gfx.text.adv_miss;",
        "    const total_calls: u64 = gfx.text.adv_hit + dcp;",
        "    const ratio: f64 = if (dcp == 0) 0 else @as(f64, @floatFromInt(total_calls)) / @as(f64, @floatFromInt(dcp));",
        '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
        "        total_calls, dcp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
        "    });",
    ]) + nl,
    "host.print_dcp")

# --- [host] measure 行加 stats 状态标记 ---
s = rep(s,
    nl.join([
        '    std.debug.print("[host] measure n={d} bytes={d} {d:.1} ms ({d:.0} ns/B) fontFor n={d} {d:.1} ms\\n", .{',
    ]) + nl,
    nl.join([
        '    std.debug.print("[host] measure n={d} bytes={d} {d:.1} ms ({d:.0} ns/B) fontFor n={d} {d:.1} ms stats={s}\\n", .{',
    ]) + nl,
    "host.print_flag")

# 上面的 print 参数表要补一个 stats 参数
s = rep(s, nl.join([
    "        hstat_measure_n, hstat_measure_bytes, @as(f64, @floatFromInt(hstat_measure_ns)) / 1e6, per_b,",
    "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
    "    });",
]) + nl,
    nl.join([
        "        hstat_measure_n, hstat_measure_bytes, @as(f64, @floatFromInt(hstat_measure_ns)) / 1e6, per_b,",
        "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
        '        if (statsOn()) "on" else "off",',
        "    });",
    ]) + nl,
    "host.print_args")

wr(P, s)

# ================= text.zig：删 hit_ns/miss_ns =================
P = ROOT + r"\src\gfx\text.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s, nl.join([
    "pub var adv_hit_ns: u64 = 0; // 命中总耗时",
    "pub var adv_miss_ns: u64 = 0; // 未命中总耗时（含回退链）",
]) + nl, "", "text.drop_ns_decl")

start = s.index("    /// FUN_TIME_ADV=1 才计时")
end = s.index("    fn advOf(self: *TextSystem, cp: u32) f32 {")
s = s[:start] + s[end:]
print("ok[text.drop_timeAdv]")

s = rep(s, nl.join([
    "        const tk = timeAdv();",
    "        const _ta: u64 = if (tk) now_ns.get() else 0;",
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            if (tk) adv_hit_ns += now_ns.get() - _ta;",
    "            return w;",
    "        }",
]) + nl,
    nl.join([
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            return w;",
    "        }",
    ]) + nl,
    "text.hit_plain")

s = rep(s, nl.join([
    "        if (tk) adv_miss_ns += now_ns.get() - _ta;",
    "        return w;",
]) + nl,
    nl.join([
        "        return w;",
    ]) + nl,
    "text.miss_plain")

# [glyph] 打印去掉 ns 字段
s = rep(s, nl.join([
    "    const ah: f64 = if (adv_hit == 0) 0 else @as(f64, @floatFromInt(adv_hit_ns)) / @as(f64, @floatFromInt(adv_hit));",
    "    const am: f64 = if (adv_miss == 0) 0 else @as(f64, @floatFromInt(adv_miss_ns)) / @as(f64, @floatFromInt(adv_miss));",
    '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0} (ns 仅 FUN_TIME_ADV=1 时有值)\\n", .{',
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
    "    });",
]) + nl,
    nl.join([
        '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d}\\n", .{',
        "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb,",
        "    });",
    ]) + nl,
    "text.print_plain")

wr(P, s)

print("--- BOM ---")
for f in ("src\\gfx\\text.zig", "src\\main.zig", "src\\page\\host.zig"):
    b = open(ROOT + "\\" + f, "rb").read(3)
    print(f, "BOM!" if b == b"\xef\xbb\xbf" else "clean")
print("done")
