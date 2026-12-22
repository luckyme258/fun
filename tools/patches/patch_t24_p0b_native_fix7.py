# -*- coding: utf-8 -*-
# fix7：bitmap 左边缘 = origin + origin.x，所以轮廓 x → bitmap 是 x - ox（不是 + ox）
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

n = s.count("+ ox * Q")
assert n >= 4, n
s = s.replace("+ ox * Q", "- ox * Q")
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
