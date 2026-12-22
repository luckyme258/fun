# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
# fix：bulkAdvs 里的局部 dx 撞了模块级 `const dx = @import("dx.zig")`，改名 dxs
import io

p = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(p, "r", encoding="utf-8", newline="").read()

pairs = [
    ("const dx = alloc.alloc(i32, wn)", "const dxs = alloc.alloc(i32, wn)"),
    ("defer alloc.free(dx);", "defer alloc.free(dxs);"),
    ("dx.ptr, &sz)", "dxs.ptr, &sz)"),
    ("const last = dx[can_end];", "const last = dxs[can_end];"),
    ("0 else dx[o - 1];", "0 else dxs[o - 1];"),
]
for a, b in pairs:
    assert s.count(a) == 1, "hit=%d %r" % (s.count(a), a)
    s = s.replace(a, b, 1)

assert "const dx = @import" in s
io.open(p, "w", encoding="utf-8", newline="").write(s)
print("OK")
