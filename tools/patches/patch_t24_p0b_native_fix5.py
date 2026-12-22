# -*- coding: utf-8 -*-
# fix5：natGrow 只按「容量」决定要不要 realloc；natEdge 要自己把 len 顶上去。
#        原来 len 一直停在 0，边表永远是空的 → 每个字形都 error.GlyphOutlineFailed 落回 GDI（doc=490ms 就是这么来的）。
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

old = (
    "fn natGrow(comptime T: type, buf: *[]T, cap: *usize, need: usize) !void {\r\n"
    "    if (buf.len >= need) return;\r\n"
    "    const a = std.heap.page_allocator;\r\n"
)
new = (
    "fn natGrow(comptime T: type, buf: *[]T, cap: *usize, need: usize) !void {\r\n"
    "    if (buf.len >= need) return; // 当前有效长度够用\r\n"
    "    if (cap.* >= need) return; // 容量够，长度交给 natSize\r\n"
    "    const a = std.heap.page_allocator;\r\n"
)
assert s.count(old) == 1
s = s.replace(old, new, 1)

old = (
    "        try natGrow(NatEdge, &s.ed, &s.ecap, s.ed.len + 1);\r\n"
    "        var e = NatEdge{ .x0 = a.x, .y0 = a.y, .x1 = b.x, .y1 = b.y, .d = 1 };\r\n"
)
new = (
    "        const n = s.ed.len + 1;\r\n"
    "        try natGrow(NatEdge, &s.ed, &s.ecap, n);\r\n"
    "        natSize(NatEdge, &s.ed, n); // 边表长度必须自己加，不然永远写在下标 0\r\n"
    "        var e = NatEdge{ .x0 = a.x, .y0 = a.y, .x1 = b.x, .y1 = b.y, .d = 1 };\r\n"
)
assert s.count(old) == 1
s = s.replace(old, new, 1)

old = "        s.ed[s.ed.len] = e;\r\n"
new = "        s.ed[n - 1] = e;\r\n"
assert s.count(old) == 1
s = s.replace(old, new, 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
