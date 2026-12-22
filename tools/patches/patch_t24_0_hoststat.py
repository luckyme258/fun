# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0：给 host 的字体回调装计数器，定位「中文页 fun_doc_create 1325 ms」到底花在哪。

实测对照：同一份 32 KB 中文 HTML
  · probe_parse（D3D host，同样的 page.Host）：create 48 ms
  · app（GDI host）：create 1325 ms
  Latin 40 KB 页：app create 106 ms
所以是「CJK × app host」特有的一段。头号嫌疑是 cbTextWidth（每个文本节点回调一次，
内部 TextSystem.measure 对中文字符要逐个回退找字体）。计数器分两个：measure 次数/耗时/字节，
fontFor 次数。
"""
import io
import sys

# ---------- 1) host.zig：计数器 ----------
HOST = r"E:\codes\fun\src\page\host.zig"
with io.open(HOST, "r", encoding="utf-8", newline="") as f:
    h = f.read()
hnl = "\r\n" if "\r\n" in h else "\n"

ANCHOR = "fn cbDeleteFont("
CNT = [
    "// ---- T24-0 诊断计数（只读，清零由 printHostStats 负责）----",
    "pub var hstat_measure_n: u64 = 0;",
    "pub var hstat_measure_ns: u64 = 0;",
    "pub var hstat_measure_bytes: u64 = 0;",
    "pub var hstat_font_n: u64 = 0;",
    "pub var hstat_font_ns: u64 = 0;",
    "",
    "pub fn resetHostStats() void {",
    "    hstat_measure_n = 0;",
    "    hstat_measure_ns = 0;",
    "    hstat_measure_bytes = 0;",
    "    hstat_font_n = 0;",
    "    hstat_font_ns = 0;",
    "}",
    "",
    "/// 一行打出「度量账」：次数 / 总耗时 / 每字节耗时 —— 用来判断是不是逐字符回退",
    "pub fn printHostStats() void {",
    '    const per_b: f64 = if (hstat_measure_bytes == 0) 0 else @as(f64, @floatFromInt(hstat_measure_ns)) / @as(f64, @floatFromInt(hstat_measure_bytes));',
    '    std.debug.print("[host] measure n={d} bytes={d} {d:.1} ms ({d:.0} ns/B) fontFor n={d} {d:.1} ms\\n", .{',
    "        hstat_measure_n, hstat_measure_bytes, @as(f64, @floatFromInt(hstat_measure_ns)) / 1e6, per_b,",
    "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
    "    });",
    "}",
    "",
]
CNT = hnl.join(CNT) + hnl
i = h.find(ANCHOR)
if i < 0:
    print("FAIL: host.zig 找不到 cbDeleteFont")
    sys.exit(1)
h = h[:i] + CNT + h[i:]

OLD_MEASURE = hnl.join([
    "fn cbTextWidth(user: ?*anyopaque, t: [*c]const u8, font: usize) callconv(.c) f32 {",
    "    _ = user;",
    "    if (t == null or font == 0) return 0;",
    "    const e: *FontEntry = @ptrFromInt(font);",
    "    const s = std.mem.span(t);",
    "    if (s.len == 0) return 0;",
    "    return e.ts.measure(s) catch 0;",
    "}",
]) + hnl
NEW_MEASURE = hnl.join([
    "fn cbTextWidth(user: ?*anyopaque, t: [*c]const u8, font: usize) callconv(.c) f32 {",
    "    _ = user;",
    "    if (t == null or font == 0) return 0;",
    "    const e: *FontEntry = @ptrFromInt(font);",
    "    const s = std.mem.span(t);",
    "    if (s.len == 0) return 0;",
    "    const t0 = gfx.nowNs();",
    "    const w = e.ts.measure(s) catch 0;",
    "    hstat_measure_n += 1;",
    "    hstat_measure_ns += @intCast(gfx.nowNs() - t0);",
    "    hstat_measure_bytes += s.len;",
    "    return w;",
    "}",
]) + hnl
if h.count(OLD_MEASURE) != 1:
    print("FAIL: cbTextWidth 命中 %d" % h.count(OLD_MEASURE))
    sys.exit(1)
h = h.replace(OLD_MEASURE, NEW_MEASURE)

# fontFor 入口计数
OLD_FF = hnl.join([
    "    fn fontFor(self: *Host, desc: *const zf.fun_font_desc) ?*FontEntry {",
    "        const k = keyFrom(desc);",
]) + hnl
NEW_FF = hnl.join([
    "    fn fontFor(self: *Host, desc: *const zf.fun_font_desc) ?*FontEntry {",
    "        const _t0 = gfx.nowNs();",
    "        defer {",
    "            hstat_font_n += 1;",
    "            hstat_font_ns += @intCast(gfx.nowNs() - _t0);",
    "        }",
    "        const k = keyFrom(desc);",
]) + hnl
if h.count(OLD_FF) != 1:
    print("FAIL: fontFor 命中 %d" % h.count(OLD_FF))
    sys.exit(1)
h = h.replace(OLD_FF, NEW_FF)

with io.open(HOST, "w", encoding="utf-8", newline="") as f:
    f.write(h)
print("host.zig ok")

# ---------- 2) page.zig：[phase2] 加上度量账 ----------
PAGE = r"E:\codes\fun\src\page\page.zig"
with io.open(PAGE, "r", encoding="utf-8", newline="") as f:
    p = f.read()
pnl = "\r\n" if "\r\n" in p else "\n"

OLD_R = hnl.join([
    "        const want_phase = phaseOn();",
    "        if (want_phase) zf.fun_stat_reset();",
]) + pnl
NEW_R = pnl.join([
    "        const want_phase = phaseOn();",
    "        if (want_phase) {",
    "            zf.fun_stat_reset();",
    "            host_mod.resetHostStats();",
    "        }",
]) + pnl
if p.count(OLD_R) != 1:
    print("FAIL: page.zig reset 命中 %d" % p.count(OLD_R))
    sys.exit(1)
p = p.replace(OLD_R, NEW_R)

OLD_P = pnl.join([
    '            std.debug.print("[phase2] gumbo+create_node={d:.1} rebuild={d:.1} ms elems={d}\\n", .{',
    "                nsToMs(@intCast(zf.fun_stat_parse_ns_get())),",
    "                nsToMs(@intCast(zf.fun_stat_rebuild_ns_get())),",
    "                zf.fun_stat_dom_n_get(),",
    "            });",
]) + pnl
NEW_P = pnl.join([
    '            std.debug.print("[phase2] gumbo+create_node={d:.1} rebuild={d:.1} ms elems={d}\\n", .{',
    "                nsToMs(@intCast(zf.fun_stat_parse_ns_get())),",
    "                nsToMs(@intCast(zf.fun_stat_rebuild_ns_get())),",
    "                zf.fun_stat_dom_n_get(),",
    "            });",
    "            host_mod.printHostStats();",
]) + pnl
if p.count(OLD_P) != 1:
    print("FAIL: page.zig print 命中 %d" % p.count(OLD_P))
    sys.exit(1)
p = p.replace(OLD_P, NEW_P)

with io.open(PAGE, "w", encoding="utf-8", newline="") as f:
    f.write(p)
print("page.zig ok")
