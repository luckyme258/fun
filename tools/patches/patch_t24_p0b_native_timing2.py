# -*- coding: utf-8 -*-
# 再细分：GDI 两次调用各多少，vs 建边多少
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

old = "pub var g_nat_atlas_ns: u64 = 0;\r\n"
assert s.count(old) == 1
s = s.replace(old, old + "pub var g_nat_q1_ns: u64 = 0;\r\npub var g_nat_q2_ns: u64 = 0;\r\n", 1)

old = "        const blank = CachedGlyph{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 };\r\n"
assert s.count(old) == 1
s = s.replace(old, "        const _q1 = qpcNs();\r\n        g_nat_q1_ns += _q1 - _n0;\r\n" + old, 1)

old = "        const buf = s.nbuf[0..@as(usize, got)];\r\n"
assert s.count(old) == 1
s = s.replace(old, "        const _q2 = qpcNs();\r\n        g_nat_q2_ns += _q2 - _q1;\r\n" + old, 1)

old = '        std.debug.print("[raster] native_n={d} per={d}us parse={d}us fill={d}us atlas={d}us total={d}us fb={d} outside={d}\\n", .{\r\n            g_nat_n, per, g_nat_parse_ns / 1000, g_nat_fill_ns / 1000, g_nat_atlas_ns / 1000, g_nat_ns / 1000, g_nat_fb, g_nat_out,\r\n        });\r\n'
assert s.count(old) == 1
new = (
    '        std.debug.print("[raster] native_n={d} per={d}us parse={d}us(q1={d} q2={d}) fill={d}us atlas={d}us total={d}us fb={d} outside={d}\\n", .{\r\n'
    "            g_nat_n, per, g_nat_parse_ns / 1000, g_nat_q1_ns / 1000, g_nat_q2_ns / 1000, g_nat_fill_ns / 1000, g_nat_atlas_ns / 1000, g_nat_ns / 1000, g_nat_fb, g_nat_out,\r\n"
    "        });\r\n"
    "        g_nat_q1_ns = 0;\r\n"
    "        g_nat_q2_ns = 0;\r\n"
)
s = s.replace(old, new, 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
