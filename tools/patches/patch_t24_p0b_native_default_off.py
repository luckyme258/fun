# -*- coding: utf-8 -*-
# 结论落地：native 现在比 GDI 慢（GDI 的 GGO_NATIVE 单次调用 225us/字），默认必须回 GDI。
# 开关改成：FUN_GLYPH_NATIVE=1 才启用 native；FUN_GLYPH_GDI=1 优先级更高（将来默认翻过来时仍是一键回退）
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

old = '''fn nativeOn() bool {
    if (g_nat_mode == 0) {
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_GDI"), &wb, wb.len);
        g_nat_mode = if (n > 0 and wb[0] == '1') 2 else 1;
    }
    return g_nat_mode == 1;
}'''.replace("\n", "\r\n")
assert s.count(old) == 1

new = '''fn nativeOn() bool {
    if (g_nat_mode == 0) {
        // T24-P0-B 取证结论（2026-12-22）：GDI 的 GGO_NATIVE 单次调用实测 225us/字
        // （GGO_GRAY8 整条路才 245us/字），所以 native 现在**不是**默认路径。
        // 等换成自解析 TTF（stb_truetype）之后再翻默认，翻过来时 FUN_GLYPH_GDI=1 仍是一键回退。
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_GDI"), &wb, wb.len);
        var wb2: [8]u16 = undefined;
        const n2 = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_NATIVE"), &wb2, wb2.len);
        const force_gdi = n > 0 and wb[0] == '1';
        const want_native = n2 > 0 and wb2[0] != '0';
        g_nat_mode = if (want_native and !force_gdi) 1 else 2;
    }
    return g_nat_mode == 1;
}'''.replace("\n", "\r\n")
s = s.replace(old, new, 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
