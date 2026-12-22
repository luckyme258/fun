# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""两件事：
1. printRasterStats 打完就清零（之前是累计值，第二帧看起来像"重栅了 559 个"，其实是 540+19）。
2. [host] measure 按调用长度分档，判断是不是每个汉字一次调用（而不是每段重解一次 utf8）。
"""
import io
import sys

ROOT = r"E:\codes\fun"


def load(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()


def save(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def rep(src, old, new, tag):
    n = src.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    return src.replace(old, new)


# ---- text.zig：打完清零 ----
P = ROOT + r"\src\gfx\text.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
s = rep(s,
    nl.join([
        "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio,",
        "    });",
        "}",
    ]) + nl,
    nl.join([
        "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio,",
        "    });",
        "    // 打完清零：这行是「本次 paint 的账」，不是累计",
        "    g_ras_n = 0;",
        "    g_ras_repeat = 0;",
        "    g_ras_full = 0;",
        "}",
    ]) + nl,
    "text.reset")
save(P, s)

# ---- host.zig：长度分档 ----
P = ROOT + r"\src\page\host.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s,
    nl.join([
        "pub var hstat_measure_n: u64 = 0;",
        "pub var hstat_measure_ns: u64 = 0;",
        "pub var hstat_measure_bytes: u64 = 0;",
    ]) + nl,
    nl.join([
        "pub var hstat_measure_n: u64 = 0;",
        "pub var hstat_measure_ns: u64 = 0;",
        "pub var hstat_measure_bytes: u64 = 0;",
        "/// 调用长度分档（判「每字一次调用」还是「每段重解 utf8」）",
        "pub var hstat_len_short: u64 = 0; // 1..3 B（单个 1-3 字节字，含 3 字节汉字）",
        "pub var hstat_len_word: u64 = 0; // 4..24 B",
        "pub var hstat_len_long: u64 = 0; // >24 B",
        "pub var hstat_max_len: u64 = 0;",
    ]) + nl,
    "host.decl")

s = rep(s,
    nl.join([
        "    hstat_measure_bytes = 0;",
        "    hstat_font_n = 0;",
    ]) + nl,
    nl.join([
        "    hstat_measure_bytes = 0;",
        "    hstat_len_short = 0;",
        "    hstat_len_word = 0;",
        "    hstat_len_long = 0;",
        "    hstat_max_len = 0;",
        "    hstat_font_n = 0;",
    ]) + nl,
    "host.reset")

s = rep(s,
    "    hstat_measure_bytes += s.len;",
    nl.join([
        "    hstat_measure_bytes += s.len;",
        "    if (s.len <= 3) hstat_len_short += 1 else if (s.len <= 24) hstat_len_word += 1 else hstat_len_long += 1;",
        "    if (s.len > hstat_max_len) hstat_max_len = s.len;",
    ]) + nl,
    "host.cb")
save(P, s)
print("done")
