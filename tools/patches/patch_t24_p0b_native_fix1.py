# -*- coding: utf-8 -*-
# fix1：把误插进 TextSystem 结构体里的 P0-B 块搬到文件作用域；顺手修 6 处编译错
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()
assert s.count("\r\n") > 1000

# 1) 搬块 -----------------------------------------------------------------
START = "// ---- T24-P0-B"
i0 = s.index(START)
END = "\r\n    /// 光栅化一个码点：4x 灰度"
i1 = s.index(END)
block = s[i0:i1]
s = s[:i0] + s[i1 + 2:]  # 连带吃掉前面那行的 CRLF 起点

anchor = "pub const TextSystem = struct {\r\n"
assert s.count(anchor) == 1
s = s.replace(anchor, block + "\r\n\r\n" + anchor, 1)

# 2) 分支里重复的 var gm ------------------------------------------------
dup = (
    "        var gm: GdiGlyphMetrics = undefined;\r\n"
    "        if (nativeOn()) {\r\n"
)
assert s.count(dup) == 1
s = s.replace(dup, "        if (nativeOn()) {\r\n", 1)

# 3) 删掉没用的 rowOf 别名 ----------------------------------------------
bad = "        const rowOf = natRow;\r\n"
assert s.count(bad) == 1
s = s.replace(bad, "", 1)

# 4) var → const --------------------------------------------------------
for old, new in [
    ("            var cx: i32 = fxToQ8(", "            const cx: i32 = fxToQ8("),
    ("            var cy: i32 = oy * Q - fxToQ8(", "            const cy: i32 = oy * Q - fxToQ8("),
    ("        var need = GetGlyphOutlineW(dc, cp, GGO_NATIVE", "        const need = GetGlyphOutlineW(dc, cp, GGO_NATIVE"),
]:
    assert s.count(old) == 1, old
    s = s.replace(old, new, 1)

# 5) natAb 去掉 self 参数 -------------------------------------------------
old = "    fn natAb(self: *TextSystem, dc: HDC, cp: u32, dw: u32, dh: u32, mine: []const u8) void {"
new = "    fn natAb(dc: HDC, cp: u32, dw: u32, dh: u32, mine: []const u8) void {"
assert s.count(old) == 1
s = s.replace(old, new, 1)
old = "            self.natAb(dc, cp, dw, dh, px);"
new = "            natAb(dc, cp, dw, dh, px);"
assert s.count(old) == 1
s = s.replace(old, new, 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
