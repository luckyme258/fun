# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""printAdvDist 按占比排序输出（决定 CJK 等宽归约能否成立）。"""
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, encoding="utf-8-sig", newline="").read()
nl = "\r\n" if "\r\n" in s else "\n"

i = s.index("pub fn printAdvDist() void {")
j = s.index("pub fn printMeasureSplit", i)

body = [
    "pub fn printAdvDist() void {",
    "    // 按占比排序：决定「CJK 全角等宽」这条归约能不能成立",
    "    var idx: [64]usize = undefined;",
    "    var m: usize = 0;",
    "    while (m < adv_nv) : (m += 1) idx[m] = m;",
    "    var a: usize = 1;",
    "    while (a < adv_nv) : (a += 1) {",
    "        const k = idx[a];",
    "        var b = a;",
    "        while (b > 0 and adv_cnts[idx[b - 1]] < adv_cnts[k]) : (b -= 1) idx[b] = idx[b - 1];",
    "        idx[b] = k;",
    "    }",
    "    var total: u32 = 0;",
    "    for (adv_cnts[0..adv_nv]) |c| total += c;",
    "    const top_pct: f64 = if (total == 0 or adv_nv == 0) 0 else @as(f64, @floatFromInt(adv_cnts[idx[0]])) * 100.0 / @as(f64, @floatFromInt(total));",
    '    std.debug.print("[adv] cps={d} distinct_adv={d} top={d:.2}px@{d:.1}%", .{ total, adv_nv, adv_vals[idx[0]], top_pct });',
    "    var k: usize = 0;",
    "    while (k < adv_nv and k < 10) : (k += 1) {",
    '        std.debug.print(" v{d}={d:.2}px x{d}", .{ k, adv_vals[idx[k]], adv_cnts[idx[k]] });',
    "    }",
    '    std.debug.print("\\n", .{});',
    "}",
    "",
]
s = s[:i] + nl.join(body) + nl + s[j:]
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
