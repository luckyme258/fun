# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
import io

P = r"E:\codes\fun\src\page\host.zig"
s = io.open(P, encoding="utf-8", newline="").read()
nl = "\r\n" if "\r\n" in s else "\n"

decl_old = nl.join([
    "/// 不同的**码点**个数（宽度表的 key 就是码点，指针去重口径不对）",
    "pub var hstat_measure_distinct_cp: u64 = 0;",
    "var mcp_set: std.AutoHashMapUnmanaged(u21, void) = .empty;",
]) + nl
decl_new = nl.join([
    "/// per-call 统计总闸：FUN_STATS=1 才记（默认关，仪表开销必须远小于被测对象）",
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
]) + nl
print("decl", s.count(decl_old))
s = s.replace(decl_old, decl_new)

res_old = nl.join([
    "    hstat_measure_distinct_cp = 0;",
    "    mcp_set.clearAndFree(std.heap.page_allocator);",
]) + nl
print("reset", s.count(res_old))
s = s.replace(res_old, "")

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("done")
