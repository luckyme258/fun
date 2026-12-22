# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""三处整改：
① [adv] 按占比降序打全（最多 10 个），首个带覆盖百分比；
② adv_miss 改为「整个 miss」，extent 变它的子项（父 ≥ 子），不再相减；
③ sum 用 残差 other 收口，保证 sum == total（gap 恒 0）。
"""
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, encoding="utf-8-sig", newline="").read()
nl = "\r\n" if "\r\n" in s else "\n"

# --- ② miss 计整个、extent 作子项 ---
old = nl.join([
    "        if (st) {",
    "            const _p1 = qpcNs();",
    "            m_ns_extent += ext;",
    "            m_ns_miss += (_p1 - _p0) - ext;",
    "        }",
]) + nl
new = nl.join([
    "        if (st) {",
    "            const _p1 = qpcNs();",
    "            // 父=整个 miss（含回退链），子=其中的 extent 段；sum 里只加父，子只做拆分展示",
    "            m_ns_extent += ext;",
    "            m_ns_miss += _p1 - _p0;",
    "        }",
]) + nl
assert s.count(old) == 1
s = s.replace(old, new)
print("ok[miss_parent]")

# --- ③ printMeasureSplit 重写 ---
i = s.index("pub fn printMeasureSplit(total_ns: u64) void {")
j = s.index("}\n", s.index("std.debug.print(\"[m]", i)) if "\n" in s else None
# 用整段替换到函数结束：定位到 printAdvDist 之后的下一个 "pub fn" 或文件里的结束
k = s.index("}\n", s.index('gap={d:.2}%', i))
# 找到该 print 行后的 "    });" 和函数闭括号
end = s.index("\n}\n", i)
body = [
    "pub fn printMeasureSplit(total_ns: u64) void {",
    "    // extent 是 adv_miss 的子项（父 ≥ 子）：sum 只加父，所以 sum == total 必须成立",
    "    const known = m_ns_decode + m_ns_hit + m_ns_miss;",
    "    const other: u64 = if (total_ns > known) total_ns - known else 0;",
    "    const sum = known + other;",
    '    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} other={d} sum={d} total={d} gap={d:.2}%\\n", .{',
    "        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, other, sum, total_ns,",
    "        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),",
    "    });",
    "}",
]
s = s[:i] + nl.join(body) + s[end + 2:]
print("ok[m_print]")

# --- ① [adv] 打全 + 占比 ---
i = s.index("pub fn printAdvDist() void {")
end = s.index("\n}\n", i)
body = [
    "pub fn printAdvDist() void {",
    "    // 按计数降序打全（最多 10 档）：第一个就是「最大类覆盖多少」",
    "    var idx: [64]usize = undefined;",
    "    var m: usize = 0;",
    "    while (m < adv_nv) : (m += 1) idx[m] = m;",
    "    var a: usize = 1;",
    "    while (a < adv_nv) : (a += 1) {",
    "        const kv = idx[a];",
    "        var b = a;",
    "        while (b > 0 and adv_cnts[idx[b - 1]] < adv_cnts[kv]) : (b -= 1) idx[b] = idx[b - 1];",
    "        idx[b] = kv;",
    "    }",
    "    var total: u32 = 0;",
    "    for (adv_cnts[0..adv_nv]) |c| total += c;",
    "    const top_pct: f64 = if (total == 0 or adv_nv == 0) 0 else @as(f64, @floatFromInt(adv_cnts[idx[0]])) * 100.0 / @as(f64, @floatFromInt(total));",
    '    std.debug.print("[adv] cps={d} distinct_adv={d} top={d:.2}px covers {d}/{d}={d:.2}%", .{',
    "        total, adv_nv, adv_vals[idx[0]], adv_cnts[idx[0]], total, top_pct,",
    "    });",
    "    var k: usize = 0;",
    "    while (k < adv_nv and k < 10) : (k += 1) {",
    "        const pct: f64 = if (total == 0) 0 else @as(f64, @floatFromInt(adv_cnts[idx[k]])) * 100.0 / @as(f64, @floatFromInt(total));",
    '        std.debug.print(" | {d:.2}px x{d} {d:.2}%", .{ adv_vals[idx[k]], adv_cnts[idx[k]], pct });',
    "    }",
    '    std.debug.print("\\n", .{});',
    "}",
]
s = s[:i] + nl.join(body) + s[end + 2:]
print("ok[adv_print]")

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("BOM:", open(P, "rb").read(3) == b"\xef\xbb\xbf")
