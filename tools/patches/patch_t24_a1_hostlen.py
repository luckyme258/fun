# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""补上 [host] measure 长度分档打印（上一版因 CRLF/LF 不匹配没落到文件里）。"""
import io
import sys

P = r"E:\codes\fun\src\page\host.zig"
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"

old = nl.join([
    "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
    "    });",
    "}",
]) + nl
new = nl.join([
    "        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,",
    "    });",
    "    const per_call: f64 = if (hstat_measure_n == 0) 0 else @as(f64, @floatFromInt(hstat_measure_ns)) / @as(f64, @floatFromInt(hstat_measure_n));",
    '    std.debug.print("[host] measure len<=3B={d} 4-24B={d} >24B={d} max={d}B ns_per_call={d:.0}\\n", .{',
    "        hstat_len_short, hstat_len_word, hstat_len_long, hstat_max_len, per_call,",
    "    });",
    "}",
]) + nl

n = s.count(old)
if n != 1:
    print("FAIL: %d" % n); sys.exit(1)
s = s.replace(old, new)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("ok")
