# -*- coding: utf-8 -*-
# fix9：跳过 GDI 的「问大小」调用（实测 238us/字，比真正填缓冲 93us 还贵），直接给 4KB 一次过
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

i0 = s.index("        const need = GetGlyphOutlineW(dc, cp, GGO_NATIVE, gm, 0, null, &mat);")
ENDMARK = "        if (!ok) return error.GlyphOutlineFailed;\r\n"
i1 = s.index(ENDMARK) + len(ENDMARK)

NEW = '''        // 实测：GDI「先问大小」那次调用比自己填缓冲还贵（238us vs 93us/字），所以直接给足缓冲一次过，
        // 返回 GDI_ERROR 或超过缓冲再翻倍重试（正常字形 4KB 够）
        const s = &self.scr;
        var want: usize = 4096;
        var ok = false;
        var got: u32 = 0;
        var attempt: usize = 0;
        while (attempt < 3) : (attempt += 1) {
            try natGrow(u8, &s.nbuf, &s.ncap, want);
            natSize(u8, &s.nbuf, want);
            got = GetGlyphOutlineW(dc, cp, GGO_NATIVE, gm, @intCast(want), s.nbuf.ptr, &mat);
            if (got == GDI_ERROR) {
                want *= 2;
                continue;
            }
            if (@as(usize, got) > want) {
                want = @as(usize, got) * 2;
                continue;
            }
            ok = true;
            break;
        }
        const _q1 = qpcNs();
        g_nat_q1_ns += _q1 - _n0;
        if (!ok) return error.GlyphOutlineFailed;
        const need = got;
        const blank = CachedGlyph{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 };
        if (gm.black_box_x == 0 or gm.black_box_y == 0 or need == 0) return blank;
'''
s = s[:i0] + NEW + s[i1:]

# 老代码里重复的 const s 声明要删（NEW 里已经声明）
old = (
    "        // 文档坑：need 是下界，先按 1.5 倍再要一次；不够就翻倍重来\r\n"
    "        const s = &self.scr;\r\n"
    "        var want: usize = @as(usize, need) + @as(usize, need) / 2 + 64;\r\n"
    "        var ok = false;\r\n"
    "        var got: u32 = 0;\r\n"
    "        var attempt: usize = 0;\r\n"
    "        while (attempt < 4) : (attempt += 1) {\r\n"
    "            try natGrow(u8, &s.nbuf, &s.ncap, want);\r\n"
    "            natSize(u8, &s.nbuf, want);\r\n"
    "            got = GetGlyphOutlineW(dc, cp, GGO_NATIVE, gm, @intCast(want), s.nbuf.ptr, &mat);\r\n"
    "            if (got != GDI_ERROR and @as(usize, got) <= want) {\r\n"
    "                ok = true;\r\n"
    "                break;\r\n"
    "            }\r\n"
    "            if (got != GDI_ERROR and got > 0) want = @as(usize, got) * 2 else want *= 2;\r\n"
    "        }\r\n"
)
if old in s:
    s = s.replace(old, "", 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
