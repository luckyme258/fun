# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""P0-A 第一步：先出 measure 的分母，再改。

[measure] calls=N distinct_ptr=N ratio=x by_phase=open:N paint:N other:N

distinct_ptr = 不同的 `t` 指针个数（同一段文本被量第二遍会命中同一地址），
这是唯一能区分「文本里本来就有重复的字」和「同一段被量了两次」的判据。
by_phase：1=open（抓取/解析/布局，startLoad 起）2=paint 0=其他。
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


P = ROOT + r"\src\page\host.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s,
    nl.join([
        "    hstat_len_long = 0;",
        "    hstat_max_len = 0;",
    ]) + nl,
    nl.join([
        "    hstat_len_long = 0;",
        "    hstat_max_len = 0;",
        "    hstat_m_open = 0;",
        "    hstat_m_paint = 0;",
        "    hstat_m_other = 0;",
        "    hstat_measure_distinct_ptr = 0;",
    ]) + nl,
    "host.reset")

s = rep(s,
    nl.join([
        "pub var hstat_max_len: u64 = 0;",
    ]) + nl,
    nl.join([
        "pub var hstat_max_len: u64 = 0;",
        "/// measure 的阶段归属：0=其他 1=open(抓取/解析/布局) 2=paint",
        "pub var mphase: u8 = 0;",
        "pub var hstat_m_open: u64 = 0;",
        "pub var hstat_m_paint: u64 = 0;",
        "pub var hstat_m_other: u64 = 0;",
        "/// 不同的 `t` 指针个数：同一段文本被量第二遍会命中同一地址",
        "pub var hstat_measure_distinct_ptr: u64 = 0;",
        "var mptr_set: std.AutoHashMapUnmanaged(u64, void) = .empty;",
        "",
        "pub fn setMeasurePhase(p: u8) void {",
        "    mphase = p;",
        "}",
    ]) + nl,
    "host.decl")

s = rep(s,
    nl.join([
        "    if (s.len <= 3) hstat_len_short += 1 else if (s.len <= 24) hstat_len_word += 1 else hstat_len_long += 1;",
        "    if (s.len > hstat_max_len) hstat_max_len = s.len;",
    ]) + nl,
    nl.join([
        "    if (s.len <= 3) hstat_len_short += 1 else if (s.len <= 24) hstat_len_word += 1 else hstat_len_long += 1;",
        "    if (s.len > hstat_max_len) hstat_max_len = s.len;",
        "    switch (mphase) {",
        "        1 => hstat_m_open += 1,",
        "        2 => hstat_m_paint += 1,",
        "        else => hstat_m_other += 1,",
        "    }",
        "    const pkey: u64 = (@as(u64, @intCast(@intFromPtr(t))) << 8) | @as(u64, s.len & 0xff);",
        "    if (mptr_set.getOrPut(std.heap.page_allocator, pkey) catch null) |e| {",
        "        if (!e.found_existing) hstat_measure_distinct_ptr += 1;",
        "    }",
    ]) + nl,
    "host.cb")

s = rep(s,
    nl.join([
        "        hstat_len_short, hstat_len_word, hstat_len_long, hstat_max_len, per_call,",
        "    });",
    ]) + nl,
    nl.join([
        "        hstat_len_short, hstat_len_word, hstat_len_long, hstat_max_len, per_call,",
        "    });",
        "    const ratio: f64 = if (hstat_measure_distinct_ptr == 0) 0 else @as(f64, @floatFromInt(hstat_measure_n)) / @as(f64, @floatFromInt(hstat_measure_distinct_ptr));",
        '    std.debug.print("[measure] calls={d} distinct_ptr={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
        "        hstat_measure_n, hstat_measure_distinct_ptr, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
        "    });",
    ]) + nl,
    "host.print")
save(P, s)

# ---- main.zig：阶段开关 ----
P = ROOT + r"\src\main.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s,
    nl.join([
        "fn paintContent(s: *State) void {",
    ]) + nl,
    nl.join([
        "fn paintContent(s: *State) void {",
        "    page.host.setMeasurePhase(2);",
        "    defer page.host.setMeasurePhase(1);",
    ]) + nl,
    "main.paintphase")

s = rep(s,
    nl.join([
        "    if (g_busy) return; // 一次只跑一个",
    ]) + nl,
    nl.join([
        "    if (g_busy) return; // 一次只跑一个",
        "    page.host.setMeasurePhase(1); // 抓取/解析/布局都算 open",
    ]) + nl,
    "main.openphase")
save(P, s)
print("done")
