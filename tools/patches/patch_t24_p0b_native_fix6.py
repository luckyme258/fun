# -*- coding: utf-8 -*-
# fix6（重写2）：POINTFX 字段顺序是 { WORD fract; short value; }，fract 在前
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

pairs = [
    ("fxToQ8(rdI16(buf.ptr, off + 8), rdU16(buf.ptr, off + 10))",
     "fxToQ8(rdI16(buf.ptr, off + 10), rdU16(buf.ptr, off + 8))", 0),
    ("fxToQ8(rdI16(buf.ptr, off + 12), rdU16(buf.ptr, off + 14))",
     "fxToQ8(rdI16(buf.ptr, off + 14), rdU16(buf.ptr, off + 12))", 0),
    ("fxToQ8(rdI16(buf.ptr, base + i * 8), rdU16(buf.ptr, base + i * 8 + 2))",
     "fxToQ8(rdI16(buf.ptr, base + i * 8 + 2), rdU16(buf.ptr, base + i * 8))", 0),
    ("fxToQ8(rdI16(buf.ptr, base + i * 8 + 4), rdU16(buf.ptr, base + i * 8 + 6))",
     "fxToQ8(rdI16(buf.ptr, base + i * 8 + 6), rdU16(buf.ptr, base + i * 8 + 4))", 0),
    ("fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8), rdU16(buf.ptr, base + (i + 1) * 8 + 2))",
     "fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 2), rdU16(buf.ptr, base + (i + 1) * 8))", 0),
    ("fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 4), rdU16(buf.ptr, base + (i + 1) * 8 + 6))",
     "fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 6), rdU16(buf.ptr, base + (i + 1) * 8 + 4))", 0),
]
for old, new, cnt in pairs:
    n = s.count(old)
    assert n >= 1, old
    if cnt == 1:
        assert n == 1, (n, old)
    s = s.replace(old, new)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
