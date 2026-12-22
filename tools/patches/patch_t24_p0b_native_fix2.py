# -*- coding: utf-8 -*-
# fix2：把 var gm 放回分支前（native 与 GDI 两条路共用一个 metrics 缓冲）
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

old = "        if (nativeOn()) {\r\n"
assert s.count(old) == 1
s = s.replace(old, "        var gm: GdiGlyphMetrics = undefined;\r\n" + old, 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
