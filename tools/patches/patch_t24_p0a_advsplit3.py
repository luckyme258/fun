# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""advOf miss 内部拆分（不含 print，print 已单独加）。"""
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
        "pub var adv_probe_ns: u64 = 0; // DWrite 探针总耗时（QPC tick）",
        "pub var adv_fb_ns: u64 = 0; // GDI 回退链总耗时",
        "pub var adv_put_ns: u64 = 0; // 缓存写入总耗时",
    ]) + nl,
    "decl")

rep(nl.join([
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
]) + nl,
    nl.join([
    "        const _tp = now_ns.get();",
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
]) + nl,
    "probe.start")

rep(nl.join([
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
    "        } else {",
    "            adv_fb += 1;",
]) + nl,
    nl.join([
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
    "            adv_probe_ns += now_ns.get() - _tp;",
    "        } else {",
    "            adv_probe_ns += now_ns.get() - _tp;",
    "            const _tf = now_ns.get();",
    "            adv_fb += 1;",
]) + nl,
    "probe.end")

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
    "            adv_fb_ns += now_ns.get() - _tf;",
    "        }",
    "        const _tw = now_ns.get();",
    "        self.advs.put(self.alloc, cp, w) catch {};",
    "        adv_put_ns += now_ns.get() - _tw;",
]) + nl,
    "fb.end")

with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("done")
