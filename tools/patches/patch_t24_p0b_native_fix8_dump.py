# -*- coding: utf-8 -*-
# fix8/probe：FUN_GLYPH_AB 时把第一个字形的「我们的位图」和「GDI 位图」各打一遍 ASCII，肉眼对帧
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

anchor = '        std.debug.print("[ab] cp=U+{X} {d}x{d} mean={d:.2}/255 max={d} px>16={d}/{d} shift={d} sad0={d} sadbest={d}\\n", .{\r\n'
assert s.count(anchor) == 1

dump = '''        if (traceOn() and g_ab_dump == 0) {
            g_ab_dump += 1;
            var line: [160]u8 = undefined;
            var ui: usize = 0;
            std.debug.print("[dump] ours cp=U+{X} {d}x{d}\\n", .{ cp, w, h });
            while (ui < h) : (ui += 1) {
                var xi: usize = 0;
                var n: usize = 0;
                while (xi < w) : (xi += 1) {
                    const v = mine[ui * @as(usize, dw) + xi];
                    line[n] = if (v > 191) '#' else if (v > 127) '+' else if (v > 63) ':' else if (v > 0) '.' else ' ';
                    n += 1;
                }
                line[n] = 0;
                std.debug.print("[dump] {s}\\n", .{line[0..n]});
            }
            std.debug.print("[dump] gdi  cp=U+{X} {d}x{d}\\n", .{ cp, w, h });
            ui = 0;
            while (ui < h) : (ui += 1) {
                var xi: usize = 0;
                var n: usize = 0;
                while (xi < w) : (xi += 1) {
                    const off = ui * stride + xi;
                    const gv: u32 = if (off < tmp.len) @min(@as(u32, tmp[off]), 64) else 0;
                    const v: u32 = (gv * 255) / 64;
                    line[n] = if (v > 191) '#' else if (v > 127) '+' else if (v > 63) ':' else if (v > 0) '.' else ' ';
                    n += 1;
                }
                line[n] = 0;
                std.debug.print("[dump] {s}\\n", .{line[0..n]});
            }
        }
'''
s = s.replace(anchor, dump + anchor, 1)

# g_ab_dump 全局
old = "var g_ab_n: u32 = 0;\r\n"
assert s.count(old) == 1
s = s.replace(old, old + "var g_ab_dump: u32 = 0;\r\n", 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
