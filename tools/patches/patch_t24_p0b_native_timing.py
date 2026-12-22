# -*- coding: utf-8 -*-
# P0-B 分段计时：parse（取轮廓+建边）/ fill（扫描线）/ atlas（上传）三份分开，
# 否则 320us/字 说不清是填充慢还是图集上传慢。
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

# 1) 全局
old = "pub var g_nat_out: u64 = 0; // 轮廓点落在 black_box 外的样本数（坐标系自检）\r\n"
assert s.count(old) == 1
s = s.replace(
    old,
    old
    + "pub var g_nat_parse_ns: u64 = 0;\r\n"
    + "pub var g_nat_fill_ns: u64 = 0;\r\n"
    + "pub var g_nat_atlas_ns: u64 = 0;\r\n",
    1,
)

# 2) 解析结束点（边表建完、bbox 自检前）
old = "        // bbox 自检：轮廓 bbox 必须落在 black_box 里（坐标系对不对，程序自己说）\r\n"
assert s.count(old) == 1
s = s.replace(old, "        const _tp = qpcNs();\r\n        g_nat_parse_ns += _tp - _n0;\r\n" + old, 1)

# 3) 填充结束点
old = "        const px = try self.natFill(dw, dh);\r\n"
assert s.count(old) == 1
s = s.replace(
    old,
    "        const px = try self.natFill(dw, dh);\r\n"
    + "        const _tf = qpcNs();\r\n"
    + "        g_nat_fill_ns += _tf - _tp;\r\n",
    1,
)

# 4) 图集结束点
old = (
    "        const rect = self.atlas.addGray(dw, dh, px, dw) orelse {\r\n"
    "            g_ras_full += 1;\r\n"
    "            return error.AtlasFull;\r\n"
    "        };\r\n"
)
assert s.count(old) == 1
s = s.replace(
    old,
    old + "        g_nat_atlas_ns += qpcNs() - _tf;\r\n",
    1,
)

# 5) 打印
old = '        std.debug.print("[raster] native_n={d} native_us={d} per={d}us fb={d} outside={d}\\n", .{ g_nat_n, g_nat_ns / 1000, per, g_nat_fb, g_nat_out });\r\n'
assert s.count(old) == 1
new = (
    '        std.debug.print("[raster] native_n={d} per={d}us parse={d}us fill={d}us atlas={d}us total={d}us fb={d} outside={d}\\n", .{\r\n'
    "            g_nat_n, per, g_nat_parse_ns / 1000, g_nat_fill_ns / 1000, g_nat_atlas_ns / 1000, g_nat_ns / 1000, g_nat_fb, g_nat_out,\r\n"
    "        });\r\n"
    "        g_nat_parse_ns = 0;\r\n"
    "        g_nat_fill_ns = 0;\r\n"
    "        g_nat_atlas_ns = 0;\r\n"
)
s = s.replace(old, new, 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
