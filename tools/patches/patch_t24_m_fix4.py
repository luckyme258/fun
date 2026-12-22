# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, encoding="utf-8-sig", newline="").read()
nl = "\r\n" if "\r\n" in s else "\n"


def rep(old, new, tag):
    global s
    old = old.replace("\n", nl)
    new = new.replace("\n", nl)
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    s = s.replace(old, new)


rep("            m_ns_miss += (_p1 - _p0) - ext;",
    "            m_ns_miss += _p1 - _p0;",
    "miss_parent")

rep("""    const s_all = m_ns_decode + m_ns_hit + m_ns_miss + m_ns_extent + m_ns_other;
    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} extent={d} other={d} sum={d:.2}ms total={d:.2}ms gap={d:.2}%\\n", .{
        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, m_ns_other,
        @as(f64, @floatFromInt(s_all)) / 1e6, @as(f64, @floatFromInt(total_ns)) / 1e6,
        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(s_all)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),
    });""",
    """    // extent 是 adv_miss 的子项（父 >= 子），sum 只加父，所以 sum == total 必须成立
    const known = m_ns_decode + m_ns_hit + m_ns_miss;
    const other: u64 = if (total_ns > known) total_ns - known else 0;
    const sum = known + other;
    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} other={d} sum={d} total={d} gap={d:.2}%\\n", .{
        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, other, sum, total_ns,
        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),
    });""",
    "m_print")

rep("""    std.debug.print("[adv] cps={d} distinct_adv={d} top={d:.2}px@{d:.1}%", .{ total, adv_nv, adv_vals[idx[0]], top_pct });
    var k: usize = 0;
    while (k < adv_nv and k < 10) : (k += 1) {
        std.debug.print(" v{d}={d:.2}px x{d}", .{ k, adv_vals[idx[k]], adv_cnts[idx[k]] });
    }""",
    """    std.debug.print("[adv] cps={d} distinct_adv={d} top={d:.2}px covers {d}/{d}={d:.2}%", .{ total, adv_nv, adv_vals[idx[0]], adv_cnts[idx[0]], total, top_pct });
    var k: usize = 0;
    while (k < adv_nv and k < 10) : (k += 1) {
        const pct: f64 = if (total == 0) 0 else @as(f64, @floatFromInt(adv_cnts[idx[k]])) * 100.0 / @as(f64, @floatFromInt(total));
        std.debug.print(" | {d:.2}px x{d} {d:.2}%", .{ adv_vals[idx[k]], adv_cnts[idx[k]], pct });
    }""",
    "adv_print")

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("BOM:", open(P, "rb").read(3) == b"\xef\xbb\xbf")
