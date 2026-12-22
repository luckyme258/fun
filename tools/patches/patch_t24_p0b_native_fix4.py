# -*- coding: utf-8 -*-
# fix4：realloc 返回的是「按新容量给的切片」，长度不等于有效元素数 → natGrow 会把 len 顶到 cap，
#       导致 ed[len] 越界（panic: index 256, len 256）。改成 natGrow 只扩容量并恢复原 len，
#       需要精确长度的缓冲一律用 natSize 显式切。
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()

# 1) natGrow + natSize
old = (
    "fn natGrow(comptime T: type, buf: *[]T, cap: *usize, need: usize) !void {\r\n"
    "    if (cap.* >= need) return;\r\n"
    "    const a = std.heap.page_allocator;\r\n"
    "    var nc: usize = if (cap.* == 0) 256 else cap.*;\r\n"
    "    while (nc < need) nc *= 2;\r\n"
    "    buf.* = try a.realloc(buf.*, nc);\r\n"
    "    cap.* = nc;\r\n"
    "}\r\n"
)
new = (
    "fn natGrow(comptime T: type, buf: *[]T, cap: *usize, need: usize) !void {\r\n"
    "    if (buf.len >= need) return;\r\n"
    "    const a = std.heap.page_allocator;\r\n"
    "    var nc: usize = if (cap.* == 0) 256 else cap.*;\r\n"
    "    while (nc < need) nc *= 2;\r\n"
    "    const keep = buf.len;\r\n"
    "    const nb = try a.realloc(buf.*, nc);\r\n"
    "    buf.* = nb[0..keep]; // realloc 给的是整段容量，有效长度必须自己留\r\n"
    "    cap.* = nc;\r\n"
    "}\r\n"
    "\r\n"
    "fn natSize(comptime T: type, buf: *[]T, n: usize) void {\r\n"
    "    buf.* = buf.*.ptr[0..n];\r\n"
    "}\r\n"
)
assert s.count(old) == 1
s = s.replace(old, new, 1)

# 2) 整个 natFill 换掉
i0 = s.index("    /// 扫描线填充：")
i1 = s.index("    /// native 光栅：GGO_NATIVE")
NEWFILL = '''    /// 扫描线填充：先按起始子扫描行做计数排序，再逐行维护活动边表，非零环绕
    fn natFill(self: *TextSystem, dw: u32, dh: u32) ![]const u8 {
        const s = &self.scr;
        const rows: usize = @as(usize, dh) * @as(usize, @intCast(NAT_SS));
        const ne = s.ed.len;
        // 每条边覆盖哪些子扫描行 → 计数
        try natGrow(u32, &s.roff, &s.rcap, rows + 2);
        natSize(u32, &s.roff, rows + 1);
        @memset(s.roff, 0);
        for (s.ed[0..ne]) |e| {
            const r0 = natRow(e.y0, rows);
            const r1 = natRow(e.y1, rows);
            if (r1 <= r0) continue;
            var r = r0;
            while (r < r1) : (r += 1) s.roff[r + 1] += 1;
        }
        var r: usize = 0;
        while (r < rows) : (r += 1) s.roff[r + 1] += s.roff[r];
        const total: usize = s.roff[rows];

        // 按起始行做计数排序（边索引）
        try natGrow(u32, &s.srt, &s.scap, total + 1);
        natSize(u32, &s.srt, total);
        try natGrow(u32, &s.rcur, &s.rccap, rows + 1);
        natSize(u32, &s.rcur, rows + 1);
        @memcpy(s.rcur, s.roff);
        for (s.ed[0..ne], 0..) |e, i| {
            const r0 = natRow(e.y0, rows);
            const r1 = natRow(e.y1, rows);
            if (r1 <= r0) continue;
            var rr = r0;
            while (rr < r1) : (rr += 1) {
                s.srt[s.rcur[rr]] = @intCast(i);
                s.rcur[rr] += 1;
            }
        }

        try natGrow(u32, &s.act, &s.acap, ne + 1);
        natSize(u32, &s.act, ne + 1);
        try natGrow(NatCross, &s.cr, &s.ccap, 256);
        natSize(NatCross, &s.cr, 256);
        const npix: usize = @as(usize, dw) * @as(usize, dh);
        try natGrow(u8, &s.acc, &s.accap, npix);
        natSize(u8, &s.acc, npix);
        @memset(s.acc, 0);

        var na: usize = 0;
        r = 0;
        while (r < rows) : (r += 1) {
            const yq: i64 = @as(i64, @intCast(r)) * 64 + 32;
            // 新开始的边进活动表
            var k = s.roff[r];
            while (k < s.roff[r + 1]) : (k += 1) {
                if (na < s.act.len) {
                    s.act[na] = s.srt[k];
                    na += 1;
                }
            }
            // 跑满 span 的边踢出去；顺带算这一行的交点
            var w: usize = 0;
            var nc: usize = 0;
            for (s.act[0..na]) |ei| {
                const e = s.ed[ei];
                if (@as(i64, e.y1) <= yq) continue;
                s.act[w] = ei;
                w += 1;
                const den: i64 = @as(i64, e.y1) - @as(i64, e.y0);
                if (den == 0) continue;
                const num: i64 = (yq - @as(i64, e.y0)) * (@as(i64, e.x1) - @as(i64, e.x0));
                const x: i32 = e.x0 + @as(i32, @intCast(@divTrunc(num, den)));
                if (nc < s.cr.len) {
                    s.cr[nc] = .{ .x = x, .d = e.d };
                    nc += 1;
                }
            }
            na = w;
            if (nc == 0) continue;
            // 交点按 x 插入排序（每行十几条，插入排序最省）
            var a: usize = 1;
            while (a < nc) : (a += 1) {
                const kv = s.cr[a];
                var b = a;
                while (b > 0 and s.cr[b - 1].x > kv.x) : (b -= 1) s.cr[b] = s.cr[b - 1];
                s.cr[b] = kv;
            }
            // 非零环绕：绕数 0→非 0 起 span，回到 0 收 span
            var wind: i32 = 0;
            var sx: i32 = 0;
            var ci: usize = 0;
            while (ci < nc) : (ci += 1) {
                const c = s.cr[ci];
                if (wind == 0) sx = c.x;
                wind += c.d;
                if (wind == 0) {
                    var sc: i32 = @divFloor(sx + SUB - 1, SUB);
                    if (sc < 0) sc = 0;
                    const last: i32 = @divFloor(c.x + SUB - 1, SUB);
                    while (sc < last) : (sc += 1) {
                        const col = @divTrunc(sc, NAT_SS);
                        if (col < 0 or col >= @as(i32, @intCast(dw))) break;
                        const idx = @as(usize, r >> 2) * @as(usize, dw) + @as(usize, @intCast(col));
                        if (idx < s.acc.len and s.acc[idx] < 16) s.acc[idx] += 1;
                    }
                }
            }
        }

        // 16 个子采样 → 0..255
        for (s.acc) |*v| {
            const n: u32 = @as(u32, v.*) * 255 + 8;
            v.* = @intCast(n / 16);
        }
        return s.acc;
    }

'''
s = s[:i0] + NEWFILL + s[i1:]

# 3) rasterizeNative：nbuf 显式定长；去掉老的 cr 预分配（已搬进 natFill）
old = "            try natGrow(u8, &s.nbuf, &s.ncap, want);\r\n"
assert s.count(old) == 1
s = s.replace(old, old + "            natSize(u8, &s.nbuf, want);\r\n", 1)

old = "        try natGrow(NatCross, &s.cr, &s.ccap, 256);\r\n        if (s.cr.len == 0) return error.GlyphOutlineFailed;\r\n"
assert s.count(old) == 1
s = s.replace(old, "", 1)

io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
