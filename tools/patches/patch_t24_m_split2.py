# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""advOf miss 段重写（extent 与 miss 不重复计）+ host 总计时常开 + 打印接线。"""
import io
import sys

ROOT = r"E:\codes\fun"


def rd(p):
    return io.open(p, encoding="utf-8-sig", newline="").read()


def wr(p, s):
    io.open(p, "w", encoding="utf-8", newline="").write(s)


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

start = s.index("        adv_miss += 1;")
end = s.index("    fn cellFor(self: *TextSystem, cp: u32) !Cell {")
new_body = nl.join([
    "        adv_miss += 1;",
    "        var ext: u64 = 0;",
    "        var w: f32 = 0;",
    "        var ids: [1]u16 = .{0};",
    "        const one: [1]u32 = .{cp};",
    "        const _p0 = if (st) qpcNs() else 0;",
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
    "        } else {",
    "            adv_fb += 1;",
    "            const _x0 = if (st) qpcNs() else 0;",
    "            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，不出位图）",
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
    "            if (st) ext = qpcNs() - _x0;",
    "        }",
    "        self.advs.put(self.alloc, cp, w) catch {};",
    "        advHisto(w);",
    "        if (st) {",
    "            const _p1 = qpcNs();",
    "            m_ns_extent += ext;",
    "            m_ns_miss += (_p1 - _p0) - ext;",
    "        }",
    "        return w;",
    "    }",
    "",
]) + nl
s = s[:start] + new_body + s[end:]
print("ok[advOf.rewrite]")

# [m] 的 other 用残差，保证 sum == total
rep(s, nl.join([
    "pub fn printMeasureSplit(total_ns: u64) void {",
    "    const s_all = m_ns_decode + m_ns_hit + m_ns_miss + m_ns_extent + m_ns_other;",
]) + nl,
    nl.join([
        "pub fn printMeasureSplit(total_ns: u64) void {",
        "    const known = m_ns_decode + m_ns_hit + m_ns_miss + m_ns_extent;",
        "    // other 取残差，sum 恒等于 total（对不上说明分层漏了段，gap 会自己暴露）",
        "    const m_ns_other2: u64 = if (total_ns > known) total_ns - known else 0;",
        "    _ = &m_ns_other;",
        "    const s_all = known + m_ns_other2;",
    ]) + nl,
    "text.other_residual")

rep(s,
    "        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, m_ns_other,",
    "        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, m_ns_other2,",
    "text.other_arg")

wr(P, s)

# ---------------- host.zig：总计时常开 + 打印 [m]/[adv] ----------------
P = ROOT + r"\src\page\host.zig"
s = rd(P)
nl = "\r\n" if "\r\n" in s else "\n"

rep(s, nl.join([
    "    const st = statsOn();",
    "    const t0 = if (st) gfx.nowNs() else 0;",
    "    const w = e.ts.measure(s) catch 0;",
    "    if (st) {",
    "        hstat_measure_n += 1;",
    "        hstat_measure_ns += @intCast(gfx.nowNs() - t0);",
]) + nl,
    nl.join([
        "    // 总耗时**常开**：它就是被报的那个数，不能因为闸门关掉就没有对象可报",
        "    const st = statsOn();",
        "    const t0 = gfx.text.qpcNs();",
        "    const w = e.ts.measure(s) catch 0;",
        "    hstat_measure_n += 1;",
        "    hstat_measure_ns += gfx.text.qpcNs() - t0;",
        "    if (st) {",
    ]) + nl,
    "host.total_always")

rep(s, nl.join([
    '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
    "        total_calls, dcp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
    "    });",
]) + nl,
    nl.join([
        '    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\\n", .{',
        "        total_calls, dcp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,",
        "    });",
        "    gfx.text.printMeasureSplit(hstat_measure_ns);",
        "    gfx.text.printAdvDist();",
    ]) + nl,
    "host.print_hook")

wr(P, s)

print("--- BOM ---")
for f in ("src\\gfx\\text.zig", "src\\page\\host.zig"):
    print(f, open(ROOT + "\\" + f, "rb").read(3) == b"\xef\xbb\xbf")
print("done")
