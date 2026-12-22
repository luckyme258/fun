# -*- coding: utf-8 -*-
import io
P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()
old = (
    "            }\r\n"
    "        }\r\n"
    "        var gm: GdiGlyphMetrics = undefined;\r\n"
    "        const mat = Mat2{\r\n"
)
new = (
    "            }\r\n"
    "        }\r\n"
    "        const mat = Mat2{\r\n"
)
assert s.count(old) == 1, s.count(old)
s = s.replace(old, new, 1)
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
