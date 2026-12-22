# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""巡视整改：
1. 去 BOM（三个源文件）；本脚本自身写盘一律 utf-8 无 BOM。
2. distinct_ptr → distinct_cp（u21 码点表），并在 resetHostStats 里 clearAndFree。
3. advOf 计时改成 FUN_TIME_ADV=1 显式开启（避免 QPC 包住被测函数的观察者效应），
   顺带删掉 probe/fallback/put 三段拆分（P0-A 已收口，不再在这个靶子上花钱）。
4. [measure]/[host] 接到 frame_trace 的同一调用点，不再只挂在 FUN_PHASE 上。
"""
import io
import sys

ROOT = r"E:\codes\fun"


def rd(p):
    with io.open(p, "r", encoding="utf-8-sig", newline="") as f:
        s = f.read()
    # utf-8-sig 读入会吃掉 BOM；写回时用 utf-8 即无 BOM
    return s


def wr(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def rep(s, old, new, tag):
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    return s.replace(old, new)


# ---------------- text.zig ----------------
P = ROOT + r"\src\gfx\text.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

# 删掉三段拆分计数
s = rep(s, nl.join([
    "pub var adv_probe_ns: u64 = 0; // DWrite 探针总耗时（QPC tick）",
    "pub var adv_fb_ns: u64 = 0; // GDI 回退链总耗时",
    "pub var adv_put_ns: u64 = 0; // 缓存写入总耗时",
]) + nl, "", "text.drop_split_decl")

# 整段替换 advOf（从签名到 cellFor 之前）
start = s.index("    fn advOf(self: *TextSystem, cp: u32) f32 {")
end = s.index("    fn cellFor(self: *TextSystem, cp: u32) !Cell {")
new_fn = nl.join([
    "    /// FUN_TIME_ADV=1 才计时：QPC 包住被测函数本身就是观察者效应（hit 已被压到 1 tick），",
    "    /// 正式测量一律关掉，只看调用数与结构比例。",
    "    var g_time_adv: ?bool = null;",
    "    fn timeAdv() bool {",
    "        if (g_time_adv) |v| return v;",
    '        const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_TIME_ADV");',
    "        var buf: [8]u16 = undefined;",
    "        const n = GetEnvironmentVariableW(name, &buf, buf.len);",
    "        const on = n > 0 and buf[0] != '0';",
    "        g_time_adv = on;",
    "        return on;",
    "    }",
    "",
    "    fn advOf(self: *TextSystem, cp: u32) f32 {",
    "        const tk = timeAdv();",
    "        const _ta: u64 = if (tk) now_ns.get() else 0;",
    "        if (self.advs.get(cp)) |w| {",
    "            adv_hit += 1;",
    "            if (tk) adv_hit_ns += now_ns.get() - _ta;",
    "            return w;",
    "        }",
    "        adv_miss += 1;",
    "        var w: f32 = 0;",
    "        var ids: [1]u16 = .{0};",
    "        const one: [1]u32 = .{cp};",
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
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
    "        if (tk) adv_miss_ns += now_ns.get() - _ta;",
    "        return w;",
    "    }",
    "",
]) + nl
s = s[:start] + new_fn + s[end:]
print("ok[text.advOf_rewrite]")

# [adv] miss_split 打印删掉
i = s.find('    // advOf miss 内部拆分（QPC tick，只比比例）')
if i >= 0:
    j = s.index("    // 打完清零", i)
    s = s[:i] + s[j:]
    print("ok[text.drop_adv_print]")
else:
    print("skip[text.drop_adv_print]")

# hit_ns/miss_ns 打印改成"off"提示
s = rep(s, nl.join([
    '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0}\\n", .{',
]) + nl,
    nl.join([
        '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0} (ns 仅 FUN_TIME_ADV=1 时有值)\\n", .{',
    ]) + nl,
    "text.print_note")

wr(P, s)

# ---------------- host.zig ----------------
P = ROOT + r"\src\page\host.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s, nl.join([
    "/// 不同的 `t` 指针个数：同一段文本被量第二遍会命中同一地址",
    "pub var hstat_measure_distinct_ptr: u64 = 0;",
    "var mptr_set: std.AutoHashMapUnmanaged(u64, void) = .empty;",
]) + nl,
    nl.join([
        "/// 不同的**码点**个数（宽度表的 key 就是码点，指针去重口径不对）",
        "pub var hstat_measure_distinct_cp: u64 = 0;",
        "var mcp_set: std.AutoHashMapUnmanaged(u21, void) = .empty;",
    ]) + nl,
    "host.cp_decl")

s = rep(s, nl.join([
    "    hstat_measure_distinct_ptr = 0;",
]) + nl,
    nl.join([
        "    hstat_measure_distinct_cp = 0;",
        "    mcp_set.clearAndFree(std.heap.page_allocator);",
    ]) + nl,
    "host.cp_reset")

s = rep(s, nl.join([
    "    const pkey: u64 = (@as(u64, @intCast(@intFromPtr(t))) << 8) | @as(u64, s.len & 0xff);",
    "    if (mptr_set.getOrPut(std.heap.page_allocator, pkey) catch null) |ent| {",
    "        if (!ent.found_existing) hstat_measure_distinct_ptr += 1;",
    "    }",
]) + nl,
    nl.join([
        "    // 码点去重（与 advs 表的 key 同口径）",
    "    if (std.unicode.utf8ByteSequenceLength(s[0]) catch 0) |cl| {",
        "        if (cl <= s.len) {",
        "            const cp0 = std.unicode.utf8Decode(s[0..cl]) catch 0;",
        "            if (mcp_set.getOrPut(std.heap.page_allocator, @as(u21, @intCast(cp0))) catch null) |ent| {",
        "                if (!ent.found_existing) hstat_measure_distinct_cp += 1;",
        "            }",
        "        }",
        "    }",
    ]) + nl,
    "host.cp_count")

s = rep(s, nl.join([
    "    const ratio: f64 = if (hstat_measure_distinct_ptr == 0) 0 else @as(f64, @floatFromInt(hstat_measure_n)) / @as(f64, @floatFromInt(hstat_measure_distinct_ptr));",
    '    std.debug.print("[measure] calls={d} distinct_ptr={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
    "        hstat_measure_n, hstat_measure_distinct_ptr, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
    "    });",
]) + nl,
    nl.join([
        "    const ratio: f64 = if (hstat_measure_distinct_cp == 0) 0 else @as(f64, @floatFromInt(hstat_measure_n)) / @as(f64, @floatFromInt(hstat_measure_distinct_cp));",
        '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
        "        hstat_measure_n, hstat_measure_distinct_cp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
        "    });",
    ]) + nl,
    "host.cp_print")

wr(P, s)

# ---------------- main.zig：接到 frame_trace 同一调用点 ----------------
P = ROOT + r"\src\main.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"
s = rep(s, nl.join([
    "    if (s.frame_trace) text.printRasterStats();",
]) + nl,
    nl.join([
        "    if (s.frame_trace) {",
        "        text.printRasterStats();",
        "        page.host_mod.printHostStats(); // [measure]/[host] 与 [glyph] 同一调用点",
        "    }",
    ]) + nl,
    "main.wire_host")
wr(P, s)

# ---------------- 首字节核验 ----------------
print("--- BOM check ---")
for f in ("src\\gfx\\text.zig", "src\\main.zig", "src\\page\\host.zig"):
    b = open(ROOT + "\\" + f, "rb").read(3)
    print(f, "BOM" if b == b"\xef\xbb\xbf" else "clean")
print("done")
