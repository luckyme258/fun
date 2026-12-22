// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T2：字体层 —— DirectWrite 出「字形索引 + 设计单位度量」，GDI 出「8 位灰度字形位图」，
//! 合成一张 R8 图集，最后按 DrawList 的文本图元（mode=1）发出去。
//!
//! 为什么位图不走 DWrite：`IDWriteGlyphRunAnalysis` 在 GDI 渲染模式下只给 CLEARTYPE_3x1，
//! 三通道平均会把笔画横向抹掉 1/3 像素（MyZig 实测踩过）。`GetGlyphOutline(GGO_GRAY8_BITMAP)`
//! 给的是真 8 位灰度（0..64），再按 4x 超采样 + 4x4 box 平均回逻辑像素，边缘质量够看。
//!
//! 为什么度量走 DWrite：GDI 的 cellIncX 是整数字形宽度，中文混排会累积半像素误差；
//! DWrite 给设计单位（浮点精确），`advance × px/em` 才是真正的排版宽度。

const std = @import("std");
const dx = @import("dx.zig");
const dwrite = @import("dwrite.zig");
const drawlist = @import("drawlist.zig");
const now_ns = struct { extern "kernel32" fn QueryPerformanceCounter(c: *i64) i32; fn get() u64 { var c: i64 = 0; _ = QueryPerformanceCounter(&c); return @intCast(c); } };

// ---- GDI（只用字形轮廓，不建窗口）---------------------------------------
const HDC = *anyopaque;
const HGDIOBJ = *anyopaque;
const HFONT = *anyopaque;

const GdiPoint = extern struct { x: i32, y: i32 };

const GdiGlyphMetrics = extern struct {
    black_box_x: u32,
    black_box_y: u32,
    origin: GdiPoint,
    cell_inc_x: i16,
    cell_inc_y: i16,
};

const Fixed = extern struct { fract: u16, value: i16 };
const Mat2 = extern struct { m11: Fixed, m12: Fixed, m21: Fixed, m22: Fixed };

const GGO_GRAY8_BITMAP: u32 = 6;
const GDI_ERROR: u32 = 0xFFFF_FFFF;

const ANTIALIASED_QUALITY: u32 = 4;
const DEFAULT_CHARSET: u32 = 1;
const DEFAULT_PITCH: u32 = 0;

extern "gdi32" fn CreateCompatibleDC(hdc: ?HDC) callconv(.winapi) ?HDC;
extern "gdi32" fn CreateFontW(
    height: i32,
    width: i32,
    escapement: i32,
    orientation: i32,
    weight: i32,
    italic: u32,
    underline: u32,
    strike_out: u32,
    char_set: u32,
    out_precision: u32,
    clip_precision: u32,
    quality: u32,
    pitch_and_family: u32,
    face: [*:0]const u16,
) callconv(.winapi) ?HFONT;
extern "gdi32" fn SelectObject(hdc: HDC, obj: HGDIOBJ) callconv(.winapi) HGDIOBJ;
extern "gdi32" fn DeleteObject(obj: HGDIOBJ) callconv(.winapi) i32;
extern "gdi32" fn DeleteDC(hdc: HDC) callconv(.winapi) i32;
const GdiSize = extern struct { cx: i32, cy: i32 };

extern "gdi32" fn GetTextExtentPoint32W(
    hdc: HDC,
    s: [*]const u16,
    len: i32,
    size: *GdiSize,
) callconv(.winapi) i32;
extern "gdi32" fn GetGlyphOutlineW(
    hdc: HDC,
    ch: u32,
    format: u32,
    metrics: *GdiGlyphMetrics,
    buf_size: u32,
    buf: ?[*]u8,
    mat2: *const Mat2,
) callconv(.winapi) u32;

// ---- 图集 ----------------------------------------------------------------

// ---- T24-0 取证：字形缓存命中账 -----------------------------------------
//
// 为什么记在模块层而不是 TextSystem 里：正文用的是 host 按「字体族 / 字号 / 粗细」
// 现建的 TextSystem（`host.zig` 的 FontEntry），不是 main 里那两只（14 / 16 px）。
// 按实例记只会统计到工具栏，正文一个字节都不算 —— 这正是"仪表量错了对象"的经典坑。
pub var atlas_hit: u64 = 0;
pub var atlas_miss: u64 = 0;
pub var atlas_disk: u64 = 0;

pub fn resetAtlasStats() void {
    atlas_hit = 0;
    atlas_miss = 0;
    atlas_disk = 0;
}

pub fn printAtlasStats() void {
    const total = atlas_hit + atlas_miss;
    const pct: f64 = if (total == 0)
        0
    else
        @as(f64, @floatFromInt(atlas_hit)) * 100.0 / @as(f64, @floatFromInt(total));
    std.debug.print("[atlas] hit={d} miss={d} disk={d} hit%={d:.1}\n", .{
        atlas_hit, atlas_miss, atlas_disk, pct,
    });
}

/// 图集像素格式的字节数：R8_UNORM = 1。字形只要覆盖率，不需要 RGB。
/// 常驻大小口径的唯一出处——`test/bench_res.zig` 的 atlas 统计从这里取，
/// 以后改格式（比如 A8 + 另一张彩色图集）只改这一处，避免仪表和代码各写一个数字对不上。
pub const atlas_format_bytes: u32 = 1;

pub const AtlasRect = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    u0: f32,
    v0: f32,
    u1: f32,
    v1: f32,
};

/// D3D11_BOX（`dx.zig` 只封了用到的槽位，没有这个结构，就近声明）
const D3D11Box = extern struct {
    left: u32,
    top: u32,
    front: u32,
    right: u32,
    bottom: u32,
    back: u32,
};

/// 单页 R8 图集，shelf（货架）装箱：一行放满换下一行，简单且够用
pub const Atlas = struct {
    size: u32,
    pixels: []u8,
    shelf_x: u32 = 1,
    shelf_y: u32 = 1,
    shelf_h: u32 = 0,
    /// 脏行带 [dirty_y0, dirty_y1)：宽度恒为整行，所以上传时不需要重排 src 行距，
    /// 可以直接从 pixels 里按行偏移取指针（见 flush）。
    /// 为什么不是整页 dirty：1024×1024 R8 = 1 MB，一帧里字形是陆续加进来的，
    /// 原来的 `dirty: bool` 会让每次 flush 都重传整页 —— 首帧 577 个 run 就是几百 MB。
    dirty_y0: u32 = std.math.maxInt(u32),
    dirty_y1: u32 = 0,
    device: *dx.Device,
    texture: ?*dx.Texture2D = null,
    srv: ?*dx.ShaderResourceView = null,

    pub fn init(alloc: std.mem.Allocator, device: *dx.Device, size: u32) !Atlas {
        const px = try alloc.alloc(u8, @as(usize, size) * @as(usize, size));
        @memset(px, 0);
        return .{ .size = size, .pixels = px, .device = device };
    }

    pub fn deinit(self: *Atlas, alloc: std.mem.Allocator) void {
        if (self.srv) |s| dx.releaseUnknown(@ptrCast(s));
        if (self.texture) |t| dx.releaseUnknown(@ptrCast(t));
        alloc.free(self.pixels);
    }

    fn allocRect(self: *Atlas, w: u32, h: u32) ?AtlasRect {
        // 每个字形右边留 1px 空隙，避免线性采样串色
        const pad: u32 = 1;
        if (w == 0 or h == 0) return null;
        if (w + pad > self.size - 2 or h + pad > self.size - 2) return null;
        if (self.shelf_x + w + pad > self.size - 1) {
            self.shelf_y += self.shelf_h + pad;
            self.shelf_x = 1;
            self.shelf_h = 0;
        }
        if (self.shelf_y + h + pad > self.size - 1) return null;

        const r = AtlasRect{
            .x = self.shelf_x,
            .y = self.shelf_y,
            .w = w,
            .h = h,
            .u0 = 0,
            .v0 = 0,
            .u1 = 0,
            .v1 = 0,
        };
        self.shelf_x += w + pad;
        self.shelf_h = @max(self.shelf_h, h);
        return r;
    }

    /// 把一块灰度位图拷进图集（src_stride 是源行字节数，允许有行尾对齐填充）
    pub fn addGray(self: *Atlas, w: u32, h: u32, src: []const u8, src_stride: usize) ?AtlasRect {
        var r = self.allocRect(w, h) orelse return null;
        var yy: u32 = 0;
        while (yy < h) : (yy += 1) {
            const dst_off = @as(usize, r.y + yy) * @as(usize, self.size) + @as(usize, r.x);
            const src_off = @as(usize, yy) * src_stride;
            @memcpy(self.pixels[dst_off..][0..w], src[src_off..][0..w]);
        }
        self.dirty_y0 = @min(self.dirty_y0, r.y);
        self.dirty_y1 = @max(self.dirty_y1, r.y + r.h);
        const s: f32 = @floatFromInt(self.size);
        r.u0 = @as(f32, @floatFromInt(r.x)) / s;
        r.v0 = @as(f32, @floatFromInt(r.y)) / s;
        r.u1 = @as(f32, @floatFromInt(r.x + r.w)) / s;
        r.v1 = @as(f32, @floatFromInt(r.y + r.h)) / s;
        return r;
    }

    /// 建纹理（一次）+ 上传整页（脏了才传；T2 阶段每帧全传，1MB 而已，后面再做脏矩形）
    pub fn flush(self: *Atlas, ctx: *dx.Context) void {
        if (self.texture == null) {
            var tex: ?*dx.Texture2D = null;
            const desc = dx.Texture2DDesc{
                .width = self.size,
                .height = self.size,
                .mip_levels = 1,
                .array_size = 1,
                .format = dx.DXGI_FORMAT_R8_UNORM, // 必须与 atlas_format_bytes 一致（1 字节/像素）
                .sample_count = 1,
                .sample_quality = 0,
                .usage = dx.D3D11_USAGE_DEFAULT,
                .bind_flags = dx.D3D11_BIND_SHADER_RESOURCE,
                .cpu_access_flags = 0,
                .misc_flags = 0,
            };
            if (!dx.succeeded(self.device.vtbl.CreateTexture2D(self.device, &desc, null, &tex)) or tex == null) return;
            self.texture = tex.?;

            var srv: ?*dx.ShaderResourceView = null;
            if (!dx.succeeded(self.device.vtbl.CreateShaderResourceView(self.device, @ptrCast(tex.?), null, &srv)) or srv == null)
                return;
            self.srv = srv.?;
        }

        // 只传改动过的那几行：宽度 = 整行，所以 src 行距仍是 size，可以直接起点偏移，不用重排。
        const y0 = self.dirty_y0;
        const y1 = self.dirty_y1;
        if (y0 >= y1) return;
        self.dirty_y0 = std.math.maxInt(u32);
        self.dirty_y1 = 0;
        if (self.texture) |t| {
            var box = D3D11Box{
                .left = 0,
                .top = y0,
                .front = 0,
                .right = self.size,
                .bottom = y1,
                .back = 1,
            };
            const src = self.pixels.ptr + @as(usize, y0) * @as(usize, self.size);
            ctx.vtbl.UpdateSubresource(ctx, @ptrCast(t), 0, @ptrCast(&box), src, self.size, 0);
        }
    }
};

// ---- 文字系统 ------------------------------------------------------------
const CachedGlyph = struct {
    rect: ?AtlasRect,
    w: f32,
    h: f32,
    bearing_x: f32,
    bearing_y: f32,
};

/// 一个码点解析出来的东西：字形位图 + 前进宽度
const Cell = struct {
    g: CachedGlyph,
    adv: f32,
};

/// 回退字体后端：一套 GDI 设备上下文 + 字体。主字体没有的字拿它来画。
const Fallback = struct {
    dc: HDC,
    font: HFONT,
};

/// 回退链（顺序就是优先级）：微软雅黑覆盖中日韩，Segoe UI Symbol 补符号/箭头
const fallback_families: [2][:0]const u16 = .{
    std.unicode.utf8ToUtf16LeStringLiteral("Microsoft YaHei"),
    std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI Symbol"),
};

/// 这一帧真正进图集（含命中）的非空白字形数
pub var g_glyphs_drawn: usize = 0;
/// 光栅账：distinct = 本进程首次光栅的码点；repeat = 同一码点第二次光栅；
/// full = 图集装不下（AtlasFull）。判据：repeat+full > 20% 先修缓存策略，否则才谈降单字成本。
pub var g_ras_n: usize = 0;
pub var g_ras_repeat: usize = 0;
pub var g_ras_full: usize = 0;
pub var adv_hit: u64 = 0; // advs 命中（P0-A）
pub var adv_miss: u64 = 0; // advs 未命中（P0-A）
pub var adv_fb: u64 = 0; // 走回退链（GetTextExtentPoint32W）的次数
var g_seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
var g_seen_alloc: ?std.mem.Allocator = null;

pub fn resetGlyphCount() void {
    g_glyphs_drawn = 0;
}

/// 一行打出光栅账（只在 FUN_FRAME=1 时由 main 调）
/// 注意：`distinct` 用进程级 seen 表算，所以它是「本进程首次见」而不是「本页首次见」。
pub fn printRasterStats() void {
    const distinct = g_ras_n - g_ras_repeat;
    const ratio: f64 = if (g_ras_n == 0) 0 else @as(f64, @floatFromInt(g_ras_repeat + g_ras_full)) * 100.0 / @as(f64, @floatFromInt(g_ras_n));
    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}% adv_hit={d} adv_miss={d} fb={d}\n", .{
        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb,
    });
    // 打完清零：这行是「本次 paint 的账」，不是累计
    g_ras_n = 0;
    g_ras_repeat = 0;
    g_ras_full = 0;
}

/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）

var g_assert_measure: u8 = 0;
extern "kernel32" fn GetEnvironmentVariableW(lpName: [*:0]const u16, lpBuffer: [*]u16, nSize: u32) u32;

pub const TextSystem = struct {
    alloc: std.mem.Allocator,
    face: dwrite.Face,
    atlas: *Atlas,
    dc: ?HDC = null,
    font: ?HFONT = null,
    /// 超采样倍数（4x 光栅 → 4x4 box 平均回逻辑像素）
    ss: u32 = 1,
    /// 回退后端（建不出来的直接跳过，不影响主字体）
    fbs: [fallback_families.len]Fallback = undefined,
    fb_count: usize = 0,
    cache: std.AutoHashMapUnmanaged(u32, Cell) = .empty,
    /// T24-E：只存 advance 的度量缓存（cp -> 像素宽）。**不含位图**，
    /// 所以量宽度永远不会把字形光栅化。
    advs: std.AutoHashMapUnmanaged(u32, f32) = .empty,
    /// T24-E：measure 期间 > 0 —— 此刻只准量、不准画（cellFor 会拿它自检）
    measuring: u32 = 0,
    rasterized: usize = 0,

    pub fn init(alloc: std.mem.Allocator, atlas: *Atlas, family: [:0]const u16, px: f32) !TextSystem {
        var face = try dwrite.Face.init(family, px);
        errdefer face.deinit();

        const dc = CreateCompatibleDC(null) orelse return error.DcFailed;
        const font = makeFont(dc, family, px) orelse return error.FontFailed;

        var self = TextSystem{
            .alloc = alloc,
            .face = face,
            .atlas = atlas,
            .dc = dc,
            .font = font,
        };

        // 回退后端：建失败就少一个，不当错误（有些精简系统没装雅黑）
        for (fallback_families) |fam| {
            if (self.fb_count >= self.fbs.len) break;
            const fdc = CreateCompatibleDC(null) orelse continue;
            const ffont = makeFont(fdc, fam, px) orelse {
                _ = DeleteDC(fdc);
                continue;
            };
            self.fbs[self.fb_count] = .{ .dc = fdc, .font = ffont };
            self.fb_count += 1;
        }

        return self;
    }

    /// 建一套「4x 大小的字体 + 选进 dc」，主字体和回退字体共用这一段
    fn makeFont(dc: HDC, family: [:0]const u16, px: f32) ?HFONT {
        const height: i32 = -@as(i32, @intFromFloat(@round(px * 1.0)));
        const font = CreateFontW(
            height,
            0,
            0,
            0,
            @intCast(dwrite.DWRITE_FONT_WEIGHT_NORMAL),
            0,
            0,
            0,
            DEFAULT_CHARSET,
            0,
            0,
            ANTIALIASED_QUALITY,
            DEFAULT_PITCH,
            family.ptr,
        ) orelse return null;
        _ = SelectObject(dc, font);
        return font;
    }

    pub fn deinit(self: *TextSystem) void {
        for (self.fbs[0..self.fb_count]) |fb| {
            _ = DeleteObject(fb.font);
            _ = DeleteDC(fb.dc);
        }
        if (self.font) |f| _ = DeleteObject(f);
        if (self.dc) |d| _ = DeleteDC(d);
        self.cache.deinit(self.alloc);
        self.advs.deinit(self.alloc);
        self.face.deinit();
    }

    /// 光栅化一个码点：4x 灰度 → 4x4 box 平均 → 图集。
    /// `dc` 决定用哪套字体画（主字体或某个回退字体）。
    fn rasterize(self: *TextSystem, dc: HDC, cp: u32) !CachedGlyph {
        const ss = self.ss;
        // T24-A1 取证：这里是所有光栅的唯一入口，distinct / repeat 就在这里判
        g_ras_n += 1;
        {
            if (g_seen_alloc == null) g_seen_alloc = self.alloc;
            const gop = g_seen.getOrPut(g_seen_alloc.?, cp) catch null;
            if (gop) |e| {
                if (e.found_existing) g_ras_repeat += 1;
            } else g_ras_repeat += 1;
        }

        var gm: GdiGlyphMetrics = undefined;
        const mat = Mat2{
            .m11 = .{ .fract = 0, .value = 1 },
            .m12 = .{ .fract = 0, .value = 0 },
            .m21 = .{ .fract = 0, .value = 0 },
            .m22 = .{ .fract = 0, .value = 1 },
        };
        const need = GetGlyphOutlineW(dc, cp, GGO_GRAY8_BITMAP, &gm, 0, null, &mat);
        if (need == GDI_ERROR) return error.GlyphOutlineFailed;

        // 空白字形（空格、换行）：没有墨迹，正常返回 0 字节
        if (gm.black_box_x == 0 or gm.black_box_y == 0 or need == 0) {
            // need == 0 但 black_box 非零：这个码点在本字体里没有轮廓（真站点上常见，
            // 比如汉字/emoji 落到回退字体）。**当空白处理**，绝不能拿非零宽高去索引空缓冲。
            return .{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 };
        }

        const buf = try self.alloc.alloc(u8, need);
        defer self.alloc.free(buf);
        const got = GetGlyphOutlineW(dc, cp, GGO_GRAY8_BITMAP, &gm, need, buf.ptr, &mat);
        if (got == GDI_ERROR) return error.GlyphOutlineFailed;

        const src_stride: usize = (@as(usize, gm.black_box_x) + 3) & ~@as(usize, 3);
        const dw: u32 = (gm.black_box_x + ss - 1) / ss;
        const dh: u32 = (gm.black_box_y + ss - 1) / ss;
        if (dw == 0 or dh == 0) return .{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 };

        const out = try self.alloc.alloc(u8, @as(usize, dw) * @as(usize, dh));
        defer self.alloc.free(out);
        @memset(out, 0);

        // 4x4 box 平均；GGO_GRAY8 的值域是 0..64，先累加再换算成 0..255
        const n: u32 = ss * ss;
        var yy: u32 = 0;
        while (yy < dh) : (yy += 1) {
            var xx: u32 = 0;
            while (xx < dw) : (xx += 1) {
                var sum: u32 = 0;
                var by: u32 = 0;
                while (by < ss) : (by += 1) {
                    const sy = yy * ss + by;
                    if (sy >= gm.black_box_y) break;
                    var bx: u32 = 0;
                    while (bx < ss) : (bx += 1) {
                        const sx = xx * ss + bx;
                        if (sx >= gm.black_box_x) break;
                        const off = @as(usize, sy) * src_stride + @as(usize, sx);
                        if (off >= buf.len) break; // 轮廓比声明的小：越界当 0，不让它 panic
                        const v: u32 = buf[off];
                        sum += @min(v, 64);
                    }
                }
                // sum 上限 n*64 → 255
                const a: u8 = @intCast((sum * 255) / (n * 64));
                out[@as(usize, yy) * @as(usize, dw) + @as(usize, xx)] = a;
            }
        }

        const rect = self.atlas.addGray(dw, dh, out, dw) orelse {
            g_ras_full += 1; // T24-A1 取证：图集装不下 = 等于被挤掉
            return error.AtlasFull;
        };

        const inv: f32 = 1.0 / @as(f32, @floatFromInt(ss));
        self.rasterized += 1;
        return .{
            .rect = rect,
            .w = @floatFromInt(dw),
            .h = @floatFromInt(dh),
            .bearing_x = @as(f32, @floatFromInt(gm.origin.x)) * inv,
            .bearing_y = @as(f32, @floatFromInt(gm.origin.y)) * inv,
        };
    }

    /// 单字在某个后端里的前进宽度（GDI 量的是 4x，除回去）
    fn extentAdv(self: *TextSystem, dc: HDC, cp: u32) f32 {
        var u: [2]u16 = undefined;
        var n: i32 = 1;
        if (cp <= 0xFFFF) {
            u[0] = @intCast(cp);
        } else {
            const v = cp - 0x10000;
            u[0] = @intCast(0xD800 + (v >> 10));
            u[1] = @intCast(0xDC00 + (v & 0x3FF));
            n = 2;
        }
        var sz = GdiSize{ .cx = 0, .cy = 0 };
        if (GetTextExtentPoint32W(dc, &u, n, &sz) == 0) return 0;
        return @as(f32, @floatFromInt(sz.cx)) / @as(f32, @floatFromInt(self.ss));
    }

    /// 解析一个码点：主字体优先，没有就沿回退链找，都找不到当空白。
    /// T24-E：`FUN_ASSERT_MEASURE=1` 时，measure 期内调 cellFor 直接炸。
    /// 让程序自己抓违规，不靠人眼审代码（0/1 只读一次，避免每字一次 GetEnvironmentVariable）。
    fn assertMeasureOn() bool {
        if (g_assert_measure == 0) {
            const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_ASSERT_MEASURE");
            var buf: [8]u16 = undefined;
            const n = GetEnvironmentVariableW(name, &buf, buf.len);
            g_assert_measure = if (n > 0 and buf[0] != '0') 1 else 2;
        }
        return g_assert_measure == 1;
    }

    /// T24-E：只为「这个字有多宽」服务。主字体走 DWrite 设计单位，回退链走 GDI 度量，
    /// 都不建位图。宽度语义与旧路径逐字一致（同 fb.dc 的 extentAdv / 同 glyphMetrics x scale）。
    fn advOf(self: *TextSystem, cp: u32) f32 {
        if (self.advs.get(cp)) |w| {
            adv_hit += 1;
            return w;
        }
        adv_miss += 1;
        var w: f32 = 0;
        var ids: [1]u16 = .{0};
        const one: [1]u32 = .{cp};
        self.face.glyphIndices(one[0..], ids[0..]) catch {};
        if (ids[0] != 0) {
            var mets: [1]dwrite.GlyphMetrics = undefined;
            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};
            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();
        } else {
            adv_fb += 1;
            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，实测约 375 ns，不出位图）
            for (self.fbs[0..self.fb_count]) |fb| {
                const a = self.extentAdv(fb.dc, cp);
                if (a > 0) {
                    w = a;
                    break;
                }
            }
            if (w == 0) {
                if (self.dc) |dc| w = self.extentAdv(dc, cp);
            }
        }
        self.advs.put(self.alloc, cp, w) catch {};
        return w;
    }

    fn cellFor(self: *TextSystem, cp: u32) !Cell {
        if (self.measuring > 0 and assertMeasureOn()) @panic("measure 触发了 rasterize");
        if (self.cache.get(cp)) |c| {
            atlas_hit += 1;
            return c;
        }
        atlas_miss += 1;

        var ids: [1]u16 = .{0};
        const one: [1]u32 = .{cp};
        self.face.glyphIndices(one[0..], ids[0..]) catch {};

        var cell: Cell = .{
            .g = .{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 },
            .adv = 0,
        };

        if (ids[0] != 0 and self.dc != null) {
            // 主字体有这个字：宽度用 DWrite 的设计单位（浮点，中文混排不累积误差）
            var mets: [1]dwrite.GlyphMetrics = undefined;
            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};
            cell.adv = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();
            cell.g = self.rasterize(self.dc.?, cp) catch cell.g;
        } else {
            // 主字体没有：沿回退链找第一个真能画出墨迹的
            for (self.fbs[0..self.fb_count]) |fb| {
                const g = self.rasterize(fb.dc, cp) catch continue;
                if (g.rect != null) {
                    cell.g = g;
                    cell.adv = self.extentAdv(fb.dc, cp);
                    break;
                }
            }
            if (cell.g.rect == null) cell.adv = self.extentAdv(self.dc orelse return cell, cp);
        }

        try self.cache.put(self.alloc, cp, cell);
        return cell;
    }

    /// 量一行文字的宽度（像素）
    pub fn measure(self: *TextSystem, text: []const u8) !f32 {
        // T24-E：这段里禁止出位图（cellFor 会自检并在 FUN_ASSERT_MEASURE=1 时 panic）
        self.measuring += 1;
        defer self.measuring -= 1;
        var cps: [1024]u32 = undefined;
        const n = decode(text, &cps);
        if (n == 0) return 0;

        // P0-A：单字调用先查全页共享宽度表（advs）。CJK 页面实测 10673 次调用 max=3B，全是单字。
        // advOf 的 miss 路径与下面的快路径逐字等价（同 glyphIndices + glyphMetrics × scale），
        // 所以宽度按位相同，不是近似 —— 由 diffpx=0 验证。
        if (n == 1) return self.advOf(cps[0]);

        // 快路径：整串一次 glyphIndices + 一次 glyphMetrics。
        // 全串主字体都有时直接算完，不进逐码点缓存（否则 measure 变成 n 次散列查找）。
        var ids: [1024]u16 = undefined;
        var all_hit = true;
        self.face.glyphIndices(cps[0..n], ids[0..n]) catch {
            all_hit = false;
        };
        if (all_hit) {
            for (ids[0..n]) |id| {
                if (id == 0) {
                    all_hit = false;
                    break;
                }
            }
        }
        if (all_hit) {
            var mets: [1024]dwrite.GlyphMetrics = undefined;
            self.face.glyphMetrics(ids[0..n], mets[0..n]) catch {
                all_hit = false;
            };
            if (all_hit) {
                const k = self.face.scale();
                var w: f32 = 0;
                for (mets[0..n]) |m| w += @as(f32, @floatFromInt(m.advance_width)) * k;
                return w;
            }
        }

        // T24-E：慢路径只量宽度。旧实现在这里调 cellFor —— 那是「为了知道多宽，先画一遍」，
        // 中文每字约 150 us（GDI 轮廓 x4 超采样 + 图集上传），把 createFromString 拖到 1.6 s。
        var w: f32 = 0;
        for (cps[0..n]) |cp| {
            w += self.advOf(cp);
        }
        return w;
    }

    /// 往 DrawList 里追加一行文本，返回结束时的笔位 x。
    /// `baseline` 是基线 y（不是行顶），跟 CSS/浏览器一致。
    pub fn appendRun(
        self: *TextSystem,
        list: *drawlist.DrawList,
        ctx: *dx.Context,
        text: []const u8,
        x: f32,
        baseline: f32,
        color: drawlist.Color,
    ) !f32 {
        var cps: [1024]u32 = undefined;
        const n = decode(text, &cps);
        if (n == 0) return x;

        var pen = x;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const cp = cps[i];
            if (cp != ' ') g_glyphs_drawn += 1;
            const c = self.cellFor(cp) catch continue;
            // 空白（空格/换行/字体里没有）：只推进笔位，不占图集
            if (c.g.rect) |r| {
                try list.drawGlyphQuad(
                    pen + c.g.bearing_x,
                    baseline - c.g.bearing_y,
                    c.g.w,
                    c.g.h,
                    .{ r.u0, r.v0 },
                    .{ r.u1, r.v1 },
                    color,
                );
            }
            pen += c.adv;
        }

        self.atlas.flush(ctx);
        return pen;
    }
};

/// UTF-8 → 码点，返回个数（超长直接截断，探针不care）
fn decode(text: []const u8, out: []u32) usize {
    var view = std.unicode.Utf8View.init(text) catch return 0;
    var it = view.iterator();
    var n: usize = 0;
    while (it.nextCodepoint()) |cp| {
        if (n >= out.len) break;
        out[n] = cp;
        n += 1;
    }
    return n;
}
