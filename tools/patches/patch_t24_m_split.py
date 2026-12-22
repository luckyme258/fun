# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""第一步：qpcNs() 统一单位 + measure 四层分层 + [adv] distinct_adv 分布。
第二步：按需归约（本脚本只出数，不做归约）。

[m] decode= adv_hit= adv_miss= extent= other= sum=   （单位 ns，sum 必须对上 [host] measure）
"""
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, encoding="utf-8-sig", newline="").read()
nl = "\r\n" if "\r\n" in s else "\n"


def rep(old, new, tag):
    global s
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    s = s.replace(old, new)


# ---------- 1) 统一的 qpcNs() ----------
rep(nl.join([
    'const now_ns = struct { extern "kernel32" fn QueryPerformanceCounter(c: *i64) i32; fn get() u64 { var c: i64 = 0; _ = QueryPerformanceCounter(&c); return @intCast(c); } };',
]) + nl,
    nl.join([
        "// 统一的纳秒时钟：QPC 返回的是 tick，必须除以频率才是 ns。",
        "// （上一轮把 tick 当 ns 报出去过，教训写在 docs/PERF-口径.md §4-J-8。）",
        "pub const clock = struct {",
        '    extern "kernel32" fn QueryPerformanceCounter(c: *i64) i32;',
        '    extern "kernel32" fn QueryPerformanceFrequency(f: *i64) i32;',
        "    var freq: u64 = 0;",
        "    fn freqHz() u64 {",
        "        if (freq != 0) return freq;",
        "        var f: i64 = 0;",
        "        _ = QueryPerformanceFrequency(&f);",
        "        freq = if (f > 0) @intCast(f) else 1;",
        "        return freq;",
        "    }",
        "    fn tick() u64 {",
        "        var c: i64 = 0;",
        "        _ = QueryPerformanceCounter(&c);",
        "        return @intCast(c);",
        "    }",
        "};",
        "",
        "pub fn qpcNs() u64 {",
        "    return tick() *% 1_000_000_000 / clock.freqHz();",
        "}",
        "",
        "fn tickRaw() u64 {",
        "    return clock.tick();",
        "}",
        "",
        "fn ticksToNs(d: u64) u64 {",
        "    return d *% 1_000_000_000 / clock.freqHz();",
        "}",
    ]) + nl,
    "clock")

s = s.replace("now_ns.get()", "tickRaw()")
print("ok[now_ns->tickRaw]")

# ---------- 2) 四层计数器 + 分布 + 闸 ----------
rep(nl.join([
    "pub var adv_hit: u64 = 0; // advs 命中（P0-A）",
]) + nl,
    nl.join([
        "pub var adv_hit: u64 = 0; // advs 命中（P0-A）",
        "// ---- measure 四层分层（FUN_STATS=1 才记；单位 ns，qpcNs 已除频率）----",
        "pub var m_ns_decode: u64 = 0;",
        "pub var m_ns_hit: u64 = 0;",
        "pub var m_ns_miss: u64 = 0;",
        "pub var m_ns_extent: u64 = 0;",
        "pub var m_ns_other: u64 = 0;",
        "var g_stats: ?bool = null;",
        "pub fn statsOn() bool {",
        "    if (g_stats) |v| return v;",
        '    const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_STATS");',
        "    var buf: [8]u16 = undefined;",
        "    const n = GetEnvironmentVariableW(name, &buf, buf.len);",
        "    const on = n > 0 and buf[0] != 0x30;",
        "    g_stats = on;",
        "    return on;",
        "}",
        "",
        "// ---- advance 分布：CJK 全角是否等宽，决定能不能按等价类归约 ----",
        "var adv_vals: [64]f32 = undefined;",
        "var adv_cnts: [64]u32 = undefined;",
        "var adv_nv: usize = 0;",
        "fn advHisto(w: f32) void {",
        "    var i: usize = 0;",
        "    while (i < adv_nv) : (i += 1) {",
        "        const d = adv_vals[i] - w;",
        "        if (d < 0.01 and d > -0.01) {",
        "            adv_cnts[i] += 1;",
        "            return;",
        "        }",
        "    }",
        "    if (adv_nv < adv_vals.len) {",
        "        adv_vals[adv_nv] = w;",
        "        adv_cnts[adv_nv] = 1;",
        "        adv_nv += 1;",
        "    }",
        "}",
        "",
        "pub fn printAdvDist() void {",
        "    var total: u32 = 0;",
        "    for (adv_cnts[0..adv_nv]) |c| total += c;",
        '    std.debug.print("[adv] cps={d} distinct_adv={d}", .{ total, adv_nv });',
        "    var k: usize = 0;",
        "    while (k < adv_nv and k < 5) : (k += 1) {",
        '        std.debug.print(" v{d}={d:.2}px x{c}", .{ k, adv_vals[k], adv_cnts[k] });',
        "    }",
        '    std.debug.print("\\n", .{});',
        "}",
        "",
        "pub fn printMeasureSplit(total_ns: u64) void {",
        "    const s_all = m_ns_decode + m_ns_hit + m_ns_miss + m_ns_extent + m_ns_other;",
        '    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} extent={d} other={d} sum={d:.2}ms total={d:.2}ms gap={d:.2}%\\n", .{',
        "        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, m_ns_other,",
        "        @as(f64, @floatFromInt(s_all)) / 1e6, @as(f64, @floatFromInt(total_ns)) / 1e6,",
        "        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(s_all)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),",
        "    });",
        "}",
    ]) + nl,
    "counters")

# ---------- 3) measure 四层 ----------
rep(nl.join([
    "        var cps: [1024]u32 = undefined;",
    "        const n = decode(text, &cps);",
    "        if (n == 0) return 0;",
]) + nl,
    nl.join([
        "        var cps: [1024]u32 = undefined;",
        "        const st = statsOn();",
        "        const _d0 = if (st) qpcNs() else 0;",
        "        const n = decode(text, &cps);",
        "        if (st) m_ns_decode += qpcNs() - _d0;",
        "        if (n == 0) return 0;",
    ]) + nl,
    "measure.decode")

# ---------- 4) advOf：命中/未命中/回退三段 ----------
rep(nl.join([
    "    fn advOf(self: *TextSystem, cp: u32) f32 {",
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            return w;",
    "        }",
    "        adv_miss += 1;",
]) + nl,
    nl.join([
    "    fn advOf(self: *TextSystem, cp: u32) f32 {",
    "        const st = statsOn();",
    "        const _a0 = if (st) qpcNs() else 0;",
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            if (st) m_ns_hit += qpcNs() - _a0;",
    "            advHisto(w);",
    "            return w;",
    "        }",
    "        adv_miss += 1;",
    ]) + nl,
    "advOf.hit")

rep(nl.join([
    "        } else {",
    "            adv_fb += 1;",
    "            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，实测约 375 ns，不出位图）",
    "            for (self.fbs[0..self.fb_count]) |fb| {",
    "                const a = self.extentAdv(fb.dc, cp);",
    "                if (a > 0) {",
    "                    w = a;",
    "                    break;",
    "                }",
    "            }",
    "            if (w == 0) {",
    "                if (self.dc) |dc| w = self.extentAdv(dc, cp);",
    "            }",
    "        }",
    "        self.advs.put(self.alloc, cp, w) catch {};",
    "        return w;",
]) + nl,
    nl.join([
    "        } else {",
    "            adv_fb += 1;",
    "            const _x0 = if (st) qpcNs() else 0;",
    "            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，不出位图）",
    "            for (self.fbs[0..self.fb_count]) |fb| {",
    "                const a = self.extentAdv(fb.dc, cp);",
    "                if (a > 0) {",
    "                    w = a;",
    "                    break;",
    "                }",
    "            }",
    "            if (w == 0) {",
    "                if (self.dc) |dc| w = self.extentAdv(dc, cp);",
    "            }",
    "            if (st) m_ns_extent += qpcNs() - _x0;",
    "        }",
    "        self.advs.put(self.alloc, cp, w) catch {};",
    "        advHisto(w);",
    "        if (st) m_ns_miss += (qpcNs() - _a0) - 0;",
    "        return w;",
]) + nl,
    "advOf.miss")

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("--- BOM ---", open(P, "rb").read(3) == b"\xef\xbb\xbf")
print("done")
