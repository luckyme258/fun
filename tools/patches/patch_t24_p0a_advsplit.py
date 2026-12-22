# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""advOf miss 内部拆分：DWrite 探针（glyphIndices+metrics） vs GDI 回退链 vs 缓存写入。

回答「15 us 花在哪」：如果 99.7% 汉字走回退，那探针本身是纯浪费的固定开销。
"""
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"


def rep(old, new, tag):
    global s
    n = s.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    s = s.replace(old, new)


rep(nl.join([
    "pub var adv_fb: u64 = 0; // 走回退链（GetTextExtentPoint32W）的次数",
]) + nl,
    nl.join([
        "pub var adv_fb: u64 = 0; // 走回退链（GetTextExtentPoint32W）的次数",
        "pub var adv_probe_ns: u64 = 0; // DWrite 探针总耗时",
        "pub var adv_fb_ns: u64 = 0; // GDI 回退链总耗时",
        "pub var adv_put_ns: u64 = 0; // 缓存写入总耗时",
    ]) + nl,
    "adv.ns2.decl")

rep(nl.join([
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
    "        } else {",
    "            adv_fb += 1;",
]) + nl,
    nl.join([
    "        const _tp = now_ns.get();",
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
    "        } else {",
    "            adv_probe_ns += @intCast(now_ns.get() - _tp);",
    "            const _tf = now_ns.get();",
    "            adv_fb += 1;",
]) + nl,
    "adv.ns2.probe")

rep(nl.join([
    "            if (w == 0) {",
    "                if (self.dc) |dc| w = self.extentAdv(dc, cp);",
    "            }",
    "        }",
    "        self.advs.put(self.alloc, cp, w) catch {};",
]) + nl,
    nl.join([
    "            if (w == 0) {",
    "                if (self.dc) |dc| w = self.extentAdv(dc, cp);",
    "            }",
    "            adv_fb_ns += @intCast(now_ns.get() - _tf);",
    "            adv_probe_ns -= @intCast(now_ns.get() - _tp);",
    "        }",
    "        const _tw = now_ns.get();",
    "        self.advs.put(self.alloc, cp, w) catch {};",
    "        adv_put_ns += @intCast(now_ns.get() - _tw);",
]) + nl,
    "adv.ns2.fb")

rep(nl.join([
    '        std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0}\\n", .{',
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
    "    });",
]) + nl,
    nl.join([
        '        std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d} hit_ns={d:.0} miss_ns={d:.0}\\n", .{',
        "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
        "    });",
        "    // 拆分（tick 为 QPC 计数，频率见 [bin] 同一进程的 QPF，这里只比比例）",
        '    const pb: f64 = if (adv_probe_ns == 0) 0 else @as(f64, @floatFromInt(adv_probe_ns)) * 100.0 / @as(f64, @floatFromInt(adv_probe_ns + adv_fb_ns + adv_put_ns));',
        '    const fbp: f64 = if (adv_fb_ns == 0) 0 else @as(f64, @floatFromInt(adv_fb_ns)) * 100.0 / @as(f64, @floatFromInt(adv_probe_ns + adv_fb_ns + adv_put_ns));',
        '    std.debug.print("[adv] miss_split probe={d:.0}% fallback={d:.0}% put={d}(ticks) probe_t={d} fb_t={d} put_t={d}\\n", .{',
        "        pb, fbp, adv_put_ns, adv_probe_ns, adv_fb_ns, adv_put_ns,",
        "    });",
    ]) + nl,
    "adv.ns2.print")

with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("done")
