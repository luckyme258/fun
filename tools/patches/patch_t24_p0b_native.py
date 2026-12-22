# -*- coding: utf-8 -*-
# T24-P0-B：GGO_NATIVE 轮廓 + 扫描线非零环绕（4x4 子采样）光栅
# 默认走 native；FUN_GLYPH_GDI=1 一键回退到原来的 GGO_GRAY8_BITMAP 路径
# FUN_GLYPH_AB=1  前 24 个字形与 GDI 位图逐像素对账（mean/max/>16/整列偏移）
# FUN_GLYPH_TRACE=1 逐字形打 bb / origin / need / 点数 / 轮廓 bbox / 越界点数
# 坑：need 是下界，按 1.5 倍再要一次；坐标是 16.16（value + fract/65536），y 向上
import io

P = r"E:\codes\fun\src\gfx\text.zig"

CODE = r'''
// ---- T24-P0-B：GGO_NATIVE 轮廓 + 扫描线非零环绕光栅 ----------------------
//
// 为什么换：`GGO_GRAY8_BITMAP` 一个字形 ~245 μs（几乎全花在 GDI 生成灰度位图上），
// 540 个字就是 132 ms。改成自己拿轮廓（16.16 定点）后按 4x4 子采样填充，
// 输出仍是「black_box 大小、每像素 0..255 覆盖率」的灰度图，图集格式/尺寸语义不变。
// 超采样倍数 ss 恒 1（用户明确不许降）；4x4 是本路径内部的采样密度。
const GGO_NATIVE: u32 = 2;
const TT_POLYGON_TYPE: u32 = 24;
const TT_PRIM_LINE: u16 = 1;
const TT_PRIM_QSPLINE: u16 = 2;
const NAT_SS: i32 = 4; // 每像素 4x4 子采样
const Q: i32 = 256; // 几何定点：1/256 像素
const SUB: i32 = Q / NAT_SS; // 一个子采样列 = 64 个 1/256 单位

const PtQ8 = struct { x: i32, y: i32 };
const NatEdge = struct { x0: i32, y0: i32, x1: i32, y1: i32, d: i8 };
const NatCross = struct { x: i32, d: i8 };

pub var g_nat_n: u64 = 0; // native 光栅的 distinct 字形数
pub var g_nat_ns: u64 = 0; // native 光栅总耗时（ns）
pub var g_nat_fb: u64 = 0; // 轮廓异常 → 落回 GDI 兜底的次数
pub var g_nat_out: u64 = 0; // 轮廓点落在 black_box 外的样本数（坐标系自检）
var g_ab_n: u32 = 0;
var g_tr_n: u32 = 0;

var g_nat_mode: u8 = 0; // 0 未知 / 1 native / 2 GDI
fn nativeOn() bool {
    if (g_nat_mode == 0) {
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_GDI"), &wb, wb.len);
        g_nat_mode = if (n > 0 and wb[0] == '1') 2 else 1;
    }
    return g_nat_mode == 1;
}

var g_ab_flag: u8 = 0;
fn abOn() bool {
    if (g_ab_flag == 0) {
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_AB"), &wb, wb.len);
        g_ab_flag = if (n > 0 and wb[0] != '0') 1 else 2;
    }
    return g_ab_flag == 1;
}

var g_tr_flag: u8 = 0;
fn traceOn() bool {
    if (g_tr_flag == 0) {
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_TRACE"), &wb, wb.len);
        g_tr_flag = if (n > 0 and wb[0] != '0') 1 else 2;
    }
    return g_tr_flag == 1;
}

/// 16.16 定点（value + fract/65536）→ 1/256 像素
fn fxToQ8(value: i16, fract: u16) i32 {
    const num: i32 = @as(i32, value) * 65536 + @as(i32, fract);
    return @divTrunc(num, 256);
}

fn rdU16(p: [*]const u8, o: usize) u16 {
    return std.mem.readInt(u16, p[o..][0..2], .little);
}
fn rdU32(p: [*]const u8, o: usize) u32 {
    return std.mem.readInt(u32, p[o..][0..4], .little);
}
fn rdI16(p: [*]const u8, o: usize) i16 {
    return @bitCast(rdU16(p, o));
}

/// 光栅期间的临时缓冲（page_allocator，按需翻倍，绝不复用 self.alloc 的 arena）
const NatScr = struct {
    nbuf: []u8 = &.{},
    ncap: usize = 0,
    ed: []NatEdge = &.{},
    ecap: usize = 0,
    roff: []u32 = &.{},
    rcap: usize = 0,
    rcur: []u32 = &.{},
    rccap: usize = 0,
    srt: []u32 = &.{},
    scap: usize = 0,
    act: []u32 = &.{},
    acap: usize = 0,
    cr: []NatCross = &.{},
    ccap: usize = 0,
    acc: []u8 = &.{},
    accap: usize = 0,

    fn deinit(self: *NatScr) void {
        const a = std.heap.page_allocator;
        if (self.nbuf.len > 0) a.free(self.nbuf);
        if (self.ed.len > 0) a.free(self.ed);
        if (self.roff.len > 0) a.free(self.roff);
        if (self.rcur.len > 0) a.free(self.rcur);
        if (self.srt.len > 0) a.free(self.srt);
        if (self.act.len > 0) a.free(self.act);
        if (self.cr.len > 0) a.free(self.cr);
        if (self.acc.len > 0) a.free(self.acc);
        self.* = .{};
    }
};

fn natGrow(comptime T: type, buf: *[]T, cap: *usize, need: usize) !void {
    if (cap.* >= need) return;
    const a = std.heap.page_allocator;
    var nc: usize = if (cap.* == 0) 256 else cap.*;
    while (nc < need) nc *= 2;
    buf.* = try a.realloc(buf.*, nc);
    cap.* = nc;
}

/// 采样点 y = r*64 + 32，返回第一条采样点 >= y 的子行号（越界夹紧）
fn natRow(y: i32, rows: usize) usize {
    const t: i64 = @as(i64, y) - 32;
    var r: i64 = @divFloor(t, 64) + 1;
    if (r < 0) r = 0;
    if (r > @as(i64, @intCast(rows))) r = @as(i64, @intCast(rows));
    return @intCast(r);
}
'''

CODE2 = r'''
    /// 一个真正的轮廓边（bitmap q8 空间，y 向下）
    fn natEdge(self: *TextSystem, a: PtQ8, b: PtQ8) !void {
        if (a.y == b.y) return; // 水平边不进 AET
        const s = &self.scr;
        try natGrow(NatEdge, &s.ed, &s.ecap, s.ed.len + 1);
        var e = NatEdge{ .x0 = a.x, .y0 = a.y, .x1 = b.x, .y1 = b.y, .d = 1 };
        if (e.y0 > e.y1) {
            const tx = e.x0;
            const ty = e.y0;
            e.x0 = e.x1;
            e.y0 = e.y1;
            e.x1 = tx;
            e.y1 = ty;
            e.d = -1;
        }
        s.ed[s.ed.len] = e;
    }

    /// 扫描线填充：先按起始子扫描行做计数排序，再逐行维护活动边表，非零环绕
    fn natFill(self: *TextSystem, dw: u32, dh: u32) ![]const u8 {
        const s = &self.scr;
        const rows: usize = @as(usize, dh) * @as(usize, @intCast(NAT_SS));
        try natGrow(u32, &s.roff, &s.rcap, rows + 1);
        try natGrow(u32, &s.rcur, &s.rccap, rows + 1);
        try natGrow(u32, &s.srt, &s.scap, s.ed.len + 1);
        try natGrow(u32, &s.act, &s.acap, s.ed.len + 1);
        try natGrow(u8, &s.acc, &s.accap, @as(usize, dw) * @as(usize, dh));
        @memset(s.roff[0 .. rows + 1], 0);
        const acc = s.acc[0..(@as(usize, dw) * @as(usize, dh))];
        @memset(acc, 0);

        // 第一个采样点落在 y 之上的子行号（r 的采样 y = r*64 + 32）
        const rowOf = natRow;

        for (s.ed[0..s.ed.len]) |e| {
            const r0 = natRow(e.y0, rows);
            const r1 = natRow(e.y1, rows);
            if (r1 <= r0) continue;
            var r = r0;
            while (r < r1) : (r += 1) s.roff[r + 1] += 1;
        }
        var r: usize = 0;
        while (r < rows) : (r += 1) s.roff[r + 1] += s.roff[r];
        @memcpy(s.rcur[0 .. rows + 1], s.roff[0 .. rows + 1]);
        for (s.ed[0..s.ed.len], 0..) |e, i| {
            const r0 = natRow(e.y0, rows);
            const r1 = natRow(e.y1, rows);
            if (r1 <= r0) continue;
            var rr = r0;
            while (rr < r1) : (rr += 1) {
                const slot = s.rcur[rr];
                if (slot < s.srt.len) s.srt[slot] = @intCast(i);
                s.rcur[rr] += 1;
            }
        }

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
            // 已经跑满 span 的边踢出去（顺带算交点）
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
            // 交点按 x 插入排序（每行 ≤ 十几条，插入排序最省）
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
                if (wind == 0) {
                    sx = c.x;
                }
                wind += c.d;
                if (wind == 0) {
                    // span [sx, c.x) 按子采样列累加
                    var sc: i32 = @divFloor(sx + SUB - 1, SUB);
                    if (sc < 0) sc = 0;
                    const last: i32 = @divFloor(c.x + SUB - 1, SUB);
                    while (sc < last) : (sc += 1) {
                        const col = @divTrunc(sc, NAT_SS);
                        if (col < 0 or col >= @as(i32, @intCast(dw))) break;
                        const idx = @as(usize, r >> 2) * @as(usize, dw) + @as(usize, @intCast(col));
                        if (idx < acc.len and acc[idx] < 16) acc[idx] += 1;
                    }
                }
            }
        }
        // 16 个子采样 → 0..255
        for (acc) |*v| {
            const n: u32 = @as(u32, v.*) * 255 + 8;
            v.* = @intCast(n / 16);
        }
        return acc;
    }

    /// native 光栅：GGO_NATIVE 轮廓 → 4x4 子采样填充 → 图集
    fn rasterizeNative(self: *TextSystem, dc: HDC, cp: u32, gm: *GdiGlyphMetrics) !CachedGlyph {
        const _n0 = qpcNs();
        const mat = Mat2{
            .m11 = .{ .fract = 0, .value = 1 },
            .m12 = .{ .fract = 0, .value = 0 },
            .m21 = .{ .fract = 0, .value = 0 },
            .m22 = .{ .fract = 0, .value = 1 },
        };
        var need = GetGlyphOutlineW(dc, cp, GGO_NATIVE, gm, 0, null, &mat);
        if (need == GDI_ERROR) return error.GlyphOutlineFailed;
        const blank = CachedGlyph{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 };
        if (gm.black_box_x == 0 or gm.black_box_y == 0 or need == 0) return blank;

        // 文档坑：need 是下界，先按 1.5 倍再要一次；不够就翻倍重来
        const s = &self.scr;
        var want: usize = @as(usize, need) + @as(usize, need) / 2 + 64;
        var ok = false;
        var got: u32 = 0;
        var attempt: usize = 0;
        while (attempt < 4) : (attempt += 1) {
            try natGrow(u8, &s.nbuf, &s.ncap, want);
            got = GetGlyphOutlineW(dc, cp, GGO_NATIVE, gm, @intCast(want), s.nbuf.ptr, &mat);
            if (got != GDI_ERROR and @as(usize, got) <= want) {
                ok = true;
                break;
            }
            if (got != GDI_ERROR and got > 0) want = @as(usize, got) * 2 else want *= 2;
        }
        if (!ok) return error.GlyphOutlineFailed;

        const buf = s.nbuf[0..@as(usize, got)];
        const ox: i32 = gm.origin.x;
        const oy: i32 = gm.origin.y;
        s.ed = s.ed[0..0];

        // 轮廓走一遍：TT_POLYGONHEADER(16B) + 若干 TTPOLYCURVE(4B + cpfx*8B)
        var off: usize = 0;
        var npts: usize = 0;
        var nctr: usize = 0;
        var bx_min: i32 = std.math.maxInt(i32);
        var bx_max: i32 = std.math.minInt(i32);
        var by_min: i32 = std.math.maxInt(i32);
        var by_max: i32 = std.math.minInt(i32);
        while (off + 16 <= buf.len) {
            const cb = rdU32(buf.ptr, off);
            if (cb < 16 or off + cb > buf.len) break;
            if (rdU32(buf.ptr, off + 4) != TT_POLYGON_TYPE) break;
            // 起始点：设计/设备坐标 → bitmap q8
            var cx: i32 = fxToQ8(rdI16(buf.ptr, off + 8), rdU16(buf.ptr, off + 10)) + ox * Q;
            var cy: i32 = oy * Q - fxToQ8(rdI16(buf.ptr, off + 12), rdU16(buf.ptr, off + 14));
            const start = PtQ8{ .x = cx, .y = cy };
            npts += 1;
            nctr += 1;
            var cur = start;
            var co: usize = off + 16;
            while (co + 4 <= off + cb) {
                const wt = rdU16(buf.ptr, co);
                const cnt: usize = rdU16(buf.ptr, co + 2);
                const base = co + 4;
                if (base + cnt * 8 > off + cb) break;
                if (wt == TT_PRIM_LINE) {
                    var i: usize = 0;
                    while (i < cnt) : (i += 1) {
                        const p = PtQ8{
                            .x = fxToQ8(rdI16(buf.ptr, base + i * 8), rdU16(buf.ptr, base + i * 8 + 2)) + ox * Q,
                            .y = oy * Q - fxToQ8(rdI16(buf.ptr, base + i * 8 + 4), rdU16(buf.ptr, base + i * 8 + 6)),
                        };
                        try self.natEdge(cur, p);
                        cur = p;
                        npts += 1;
                    }
                } else if (wt == TT_PRIM_QSPLINE and cnt >= 2) {
                    // 二次 B 样条：中间点是控制点，相邻控制点中点是隐含的 on-curve 点
                    var i: usize = 0;
                    while (i + 1 < cnt) : (i += 1) {
                        const cpx = fxToQ8(rdI16(buf.ptr, base + i * 8), rdU16(buf.ptr, base + i * 8 + 2)) + ox * Q;
                        const cpy = oy * Q - fxToQ8(rdI16(buf.ptr, base + i * 8 + 4), rdU16(buf.ptr, base + i * 8 + 6));
                        var ex: i32 = 0;
                        var ey: i32 = 0;
                        if (i + 2 == cnt) {
                            ex = fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8), rdU16(buf.ptr, base + (i + 1) * 8 + 2)) + ox * Q;
                            ey = oy * Q - fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 4), rdU16(buf.ptr, base + (i + 1) * 8 + 6));
                        } else {
                            const nx = fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8), rdU16(buf.ptr, base + (i + 1) * 8 + 2)) + ox * Q;
                            const ny = oy * Q - fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 4), rdU16(buf.ptr, base + (i + 1) * 8 + 6));
                            ex = @divTrunc(cpx + nx, 2);
                            ey = @divTrunc(cpy + ny, 2);
                        }
                        // 一段二次曲线展成 4 段直线（8 分权重，避免浮点）
                        var k: i32 = 1;
                        while (k <= 4) : (k += 1) {
                            const w0: i32 = (4 - k) * (4 - k);
                            const w1: i32 = 2 * (4 - k) * k;
                            const w2: i32 = k * k;
                            const px = @divTrunc(w0 * cur.x + w1 * cpx + w2 * ex, 16);
                            const py = @divTrunc(w0 * cur.y + w1 * cpy + w2 * ey, 16);
                            const pp = PtQ8{ .x = px, .y = py };
                            try self.natEdge(cur, pp);
                            cur = pp;
                            npts += 1;
                        }
                        npts += 2;
                    }
                } else break; // TT_PRIM_CSPLINE 等本字体不用，出现就退出这一圈
                co = base + cnt * 8;
            }
            try self.natEdge(cur, start); // 闭合
            off += cb;
        }

        // bbox 自检：轮廓 bbox 必须落在 black_box 里（坐标系对不对，程序自己说）
        for (s.ed[0..s.ed.len]) |e| {
            if (e.x0 < bx_min) bx_min = e.x0;
            if (e.x0 > bx_max) bx_max = e.x0;
            if (e.x1 < bx_min) bx_min = e.x1;
            if (e.x1 > bx_max) bx_max = e.x1;
            if (e.y0 < by_min) by_min = e.y0;
            if (e.y1 > by_max) by_max = e.y1;
        }
        if (s.ed.len == 0) {
            g_nat_fb += 1;
            return error.GlyphOutlineFailed;
        }

        const dw: u32 = @intCast((gm.black_box_x + self.ss - 1) / self.ss);
        const dh: u32 = @intCast((gm.black_box_y + self.ss - 1) / self.ss);
        if (dw == 0 or dh == 0 or s.ed.len == 0) {
            g_nat_fb += 1;
            return error.GlyphOutlineFailed;
        }
        try natGrow(NatCross, &s.cr, &s.ccap, 256);
        if (s.cr.len == 0) return error.GlyphOutlineFailed;

        const px = try self.natFill(dw, dh);

        // 自检：轮廓点有多少落在 black_box 外（坐标系对不对，程序自己说）
        var outside: u64 = 0;
        for (s.ed[0..s.ed.len]) |e| {
            if (e.x0 < 0 or e.x0 >= @as(i32, @intCast(dw)) * Q) outside += 1;
            if (e.y0 < 0 or e.y0 >= @as(i32, @intCast(dh)) * Q) outside += 1;
            if (e.y1 < 0 or e.y1 >= @as(i32, @intCast(dh)) * Q) outside += 1;
        }
        g_nat_out += outside;

        if (traceOn() and g_tr_n < 32) {
            g_tr_n += 1;
            std.debug.print(
                "[nat] cp=U+{X} bb={d}x{d} org=({d},{d}) need={d}/{d} pts={d} ctr={d} bbox=({d:.2},{d:.2})..({d:.2},{d:.2}) out={d}\n",
                .{ cp, gm.black_box_x, gm.black_box_y, ox, oy, need, got, npts, nctr,
                   @as(f32, @floatFromInt(bx_min)) / 256.0, @as(f32, @floatFromInt(by_min)) / 256.0,
                   @as(f32, @floatFromInt(bx_max)) / 256.0, @as(f32, @floatFromInt(by_max)) / 256.0,
                   outside },
            );
        }

        if (abOn() and g_ab_n < 24) {
            g_ab_n += 1;
            self.natAb(dc, cp, dw, dh, px);
        }

        const rect = self.atlas.addGray(dw, dh, px, dw) orelse {
            g_ras_full += 1;
            return error.AtlasFull;
        };
        self.rasterized += 1;
        g_nat_n += 1;
        g_nat_ns += qpcNs() - _n0;
        return .{
            .rect = rect,
            .w = @floatFromInt(dw),
            .h = @floatFromInt(dh),
            .bearing_x = @as(f32, @floatFromInt(gm.origin.x)) / @as(f32, @floatFromInt(self.ss)),
            .bearing_y = @as(f32, @floatFromInt(gm.origin.y)) / @as(f32, @floatFromInt(self.ss)),
        };
    }

    /// FUN_GLYPH_AB=1：与 GDI 的 GGO_GRAY8 位图逐像素对账（含 ±1 整列偏移测试）
    fn natAb(self: *TextSystem, dc: HDC, cp: u32, dw: u32, dh: u32, mine: []const u8) void {
        var gm2: GdiGlyphMetrics = undefined;
        const mat = Mat2{
            .m11 = .{ .fract = 0, .value = 1 },
            .m12 = .{ .fract = 0, .value = 0 },
            .m21 = .{ .fract = 0, .value = 0 },
            .m22 = .{ .fract = 0, .value = 1 },
        };
        const need = GetGlyphOutlineW(dc, cp, GGO_GRAY8_BITMAP, &gm2, 0, null, &mat);
        if (need == GDI_ERROR or need == 0) return;
        const a = std.heap.page_allocator;
        const tmp = a.alloc(u8, need) catch return;
        defer a.free(tmp);
        if (GetGlyphOutlineW(dc, cp, GGO_GRAY8_BITMAP, &gm2, need, tmp.ptr, &mat) == GDI_ERROR) return;
        const stride: usize = (@as(usize, gm2.black_box_x) + 3) & ~@as(usize, 3);
        const w: usize = @min(@as(usize, dw), @as(usize, gm2.black_box_x));
        const h: usize = @min(@as(usize, dh), @as(usize, gm2.black_box_y));
        var sum: u64 = 0;
        var mx: u32 = 0;
        var over: usize = 0;
        var yy: usize = 0;
        while (yy < h) : (yy += 1) {
            var xx: usize = 0;
            while (xx < w) : (xx += 1) {
                const off = yy * stride + xx;
                const gv: u32 = if (off < tmp.len) @min(@as(u32, tmp[off]), 64) else 0;
                const g8: i32 = @intCast((gv * 255) / 64);
                const mv: i32 = mine[yy * @as(usize, dw) + xx];
                const d = if (mv > g8) mv - g8 else g8 - mv;
                sum += @intCast(d);
                if (@as(u32, @intCast(d)) > mx) mx = @intCast(d);
                if (d > 16) over += 1;
            }
        }
        const npx: u64 = @as(u64, w) * @as(u64, h);
        const mean: f64 = if (npx == 0) 0 else @as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(npx));
        // 整列偏移测试：mine 与 GDI 谁左谁右偏一格
        var best_shift: i32 = 0;
        var best_sad: u64 = sum;
        var sh: i32 = -1;
        while (sh <= 1) : (sh += 1) {
            if (sh == 0) continue;
            var sad: u64 = 0;
            var y2: usize = 0;
            while (y2 < h) : (y2 += 1) {
                var x2: usize = 0;
                while (x2 < w) : (x2 += 1) {
                    const x3 = @as(i32, @intCast(x2)) + sh;
                    const gv: u32 = if (x3 >= 0 and x3 < @as(i32, @intCast(gm2.black_box_x)))
                        @min(@as(u32, tmp[y2 * stride + @as(usize, @intCast(x3))]), 64)
                    else
                        0;
                    const g8: i32 = @intCast((gv * 255) / 64);
                    const mv: i32 = mine[y2 * @as(usize, dw) + x2];
                    sad += @intCast(if (mv > g8) mv - g8 else g8 - mv);
                }
            }
            if (sad < best_sad) {
                best_sad = sad;
                best_shift = sh;
            }
        }
        std.debug.print("[ab] cp=U+{X} {d}x{d} mean={d:.2}/255 max={d} px>16={d}/{d} shift={d} sad0={d} sadbest={d}\n", .{
            cp, w, h, mean, mx, over, npx, best_shift, sum, best_sad,
        });
    }
'''


def crlf(s):
    return s.replace("\r\n", "\n").replace("\n", "\r\n")


src = io.open(P, "r", encoding="utf-8", newline="").read()
assert src.count("\r\n") > 1000

# 1) 常量与工具函数：插在 rasterize 之前
anchor1 = "    /// 光栅化一个码点：4x 灰度 → 4x4 box 平均 → 图集。\r\n"
assert src.count(anchor1) == 1
src = src.replace(anchor1, crlf(CODE) + "\r\n" + anchor1, 1)

# 2) TextSystem 加 scr 字段
anchor2 = "    measuring: u32 = 0,\r\n    rasterized: usize = 0,\r\n"
assert src.count(anchor2) == 1
src = src.replace(anchor2, anchor2 + "    scr: NatScr = .{},\r\n", 1)

# 3) deinit 释放
anchor3 = "        self.cache.deinit(self.alloc);\r\n"
assert src.count(anchor3) == 1
src = src.replace(anchor3, "        self.scr.deinit();\r\n" + anchor3, 1)

# 4) rasterize 开头分流
anchor4 = "        var gm: GdiGlyphMetrics = undefined;\r\n        const mat = Mat2{\r\n"
assert src.count(anchor4) == 1
branch = (
    "        var gm: GdiGlyphMetrics = undefined;\r\n"
    "        if (nativeOn()) {\r\n"
    "            if (self.rasterizeNative(dc, cp, &gm)) |res| {\r\n"
    "                return res;\r\n"
    "            } else |e| switch (e) {\r\n"
    "                error.OutOfMemory => return e,\r\n"
    "                error.AtlasFull => return e,\r\n"
    "                else => g_nat_fb += 1, // 轮廓异常 → 落到 GDI 兜底\r\n"
    "            }\r\n"
    "        }\r\n"
)
src = src.replace(anchor4, branch + anchor4, 1)

# 5) native 方法插在 rasterize 结束之后（extentAdv 之前）
anchor5 = "    /// 单字在某个后端里的前进宽度（GDI 量的是 4x，除回去）\r\n"
assert src.count(anchor5) == 1
src = src.replace(anchor5, crlf(CODE2) + "\r\n" + anchor5, 1)

# 6) 统计行
anchor6 = '        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb,\r\n    });\r\n'
assert src.count(anchor6) == 1
stat = (
    '        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb,\r\n'
    "    });\r\n"
    "    if (statsOn()) {\r\n"
    '        const per: u64 = if (g_nat_n == 0) 0 else (g_nat_ns / 1000) / g_nat_n;\r\n'
    '        std.debug.print("[raster] native_n={d} native_us={d} per={d}us fb={d} outside={d}\\n", .{ g_nat_n, g_nat_ns / 1000, per, g_nat_fb, g_nat_out });\r\n'
    "        g_nat_n = 0;\r\n"
    "        g_nat_ns = 0;\r\n"
    "        g_nat_fb = 0;\r\n"
    "        g_nat_out = 0;\r\n"
    "    }\r\n"
)
src = src.replace(anchor6, stat, 1)

io.open(P, "w", encoding="utf-8", newline="").write(src)
print("OK")
