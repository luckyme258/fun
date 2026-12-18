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

/// 单页 R8 图集，shelf（货架）装箱：一行放满换下一行，简单且够用
pub const Atlas = struct {
    size: u32,
    pixels: []u8,
    shelf_x: u32 = 1,
    shelf_y: u32 = 1,
    shelf_h: u32 = 0,
    dirty: bool = false,
    device: *dx.Device,
    texture: ?*dx.Texture2D = null,
    srv: ?*dx.ShaderResourceView = null,
    sampler: ?*dx.SamplerState = null,

    pub fn init(alloc: std.mem.Allocator, device: *dx.Device, size: u32) !Atlas {
        const px = try alloc.alloc(u8, @as(usize, size) * @as(usize, size));
        @memset(px, 0);
        return .{ .size = size, .pixels = px, .device = device };
    }

    pub fn deinit(self: *Atlas, alloc: std.mem.Allocator) void {
        if (self.sampler) |s| dx.releaseUnknown(@ptrCast(s));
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
        const s: f32 = @floatFromInt(self.size);
        r.u0 = @as(f32, @floatFromInt(r.x)) / s;
        r.v0 = @as(f32, @floatFromInt(r.y)) / s;
        r.u1 = @as(f32, @floatFromInt(r.x + r.w)) / s;
        r.v1 = @as(f32, @floatFromInt(r.y + r.h)) / s;
        self.dirty = true;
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
                .format = dx.DXGI_FORMAT_R8_UNORM,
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

            const sd = dx.SamplerDesc{
                .filter = dx.D3D11_FILTER_MIN_MAG_MIP_LINEAR,
                .address_u = dx.D3D11_TEXTURE_ADDRESS_CLAMP,
                .address_v = dx.D3D11_TEXTURE_ADDRESS_CLAMP,
                .address_w = dx.D3D11_TEXTURE_ADDRESS_CLAMP,
                .mip_lod_bias = 0,
                .max_anisotropy = 1,
                .comparison_func = dx.D3D11_COMPARISON_NEVER,
                .border_color = .{ 0, 0, 0, 0 },
                .min_lod = 0,
                .max_lod = dx.D3D11_FLOAT32_MAX,
            };
            var smp: ?*dx.SamplerState = null;
            if (!dx.succeeded(self.device.vtbl.CreateSamplerState(self.device, &sd, &smp)) or smp == null) return;
            self.sampler = smp.?;
        }

        if (!self.dirty) return;
        self.dirty = false;
        if (self.texture) |t| {
            ctx.vtbl.UpdateSubresource(ctx, @ptrCast(t), 0, null, self.pixels.ptr, self.size, 0);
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

pub const TextSystem = struct {
    alloc: std.mem.Allocator,
    face: dwrite.Face,
    atlas: *Atlas,
    dc: ?HDC = null,
    font: ?HFONT = null,
    /// 超采样倍数（4x 光栅 → 4x4 box 平均回逻辑像素）
    ss: u32 = 4,
    cache: std.AutoHashMapUnmanaged(u32, CachedGlyph) = .empty,
    rasterized: usize = 0,

    pub fn init(alloc: std.mem.Allocator, atlas: *Atlas, family: [:0]const u16, px: f32) !TextSystem {
        var face = try dwrite.Face.init(family, px);
        errdefer face.deinit();

        const dc = CreateCompatibleDC(null) orelse return error.DcFailed;
        const height: i32 = -@as(i32, @intFromFloat(@round(px * 4.0)));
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
        ) orelse return error.FontFailed;
        _ = SelectObject(dc, font);

        return .{
            .alloc = alloc,
            .face = face,
            .atlas = atlas,
            .dc = dc,
            .font = font,
        };
    }

    pub fn deinit(self: *TextSystem) void {
        if (self.font) |f| _ = DeleteObject(f);
        if (self.dc) |d| _ = DeleteDC(d);
        self.cache.deinit(self.alloc);
        self.face.deinit();
    }

    /// 光栅化一个码点：4x 灰度 → 4x4 box 平均 → 图集
    fn rasterize(self: *TextSystem, cp: u32) !CachedGlyph {
        const dc = self.dc orelse return error.DcMissing;
        const ss = self.ss;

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
        if (gm.black_box_x == 0 or gm.black_box_y == 0) {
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
                        const v: u32 = buf[@as(usize, sy) * src_stride + @as(usize, sx)];
                        sum += @min(v, 64);
                    }
                }
                // sum 上限 n*64 → 255
                const a: u8 = @intCast((sum * 255) / (n * 64));
                out[@as(usize, yy) * @as(usize, dw) + @as(usize, xx)] = a;
            }
        }

        const rect = self.atlas.addGray(dw, dh, out, dw) orelse return error.AtlasFull;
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

    fn glyphFor(self: *TextSystem, cp: u32) !CachedGlyph {
        if (self.cache.get(cp)) |g| return g;
        const g = try self.rasterize(cp);
        try self.cache.put(self.alloc, cp, g);
        return g;
    }

    /// 量一行文字的宽度（像素）
    pub fn measure(self: *TextSystem, text: []const u8) !f32 {
        var cps: [1024]u32 = undefined;
        const n = decode(text, &cps);
        if (n == 0) return 0;
        var ids: [1024]u16 = undefined;
        var mets: [1024]dwrite.GlyphMetrics = undefined;
        try self.face.glyphIndices(cps[0..n], ids[0..n]);
        try self.face.glyphMetrics(ids[0..n], mets[0..n]);
        const s = self.face.scale();
        var w: f32 = 0;
        for (mets[0..n]) |m| w += @as(f32, @floatFromInt(m.advance_width)) * s;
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

        var ids: [1024]u16 = undefined;
        var mets: [1024]dwrite.GlyphMetrics = undefined;
        try self.face.glyphIndices(cps[0..n], ids[0..n]);
        try self.face.glyphMetrics(ids[0..n], mets[0..n]);

        const s = self.face.scale();
        var pen = x;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const adv = @as(f32, @floatFromInt(mets[i].advance_width)) * s;
            // 空白与零宽字符不占图集（走进来也只会拿到 rect=null）
            if (ids[i] != 0 and cps[i] != ' ' and cps[i] != '\t' and cps[i] != '\r' and cps[i] != '\n') {
                const g = try self.glyphFor(cps[i]);
                if (g.rect) |r| {
                    try list.drawGlyphQuad(
                        pen + g.bearing_x,
                        baseline - g.bearing_y,
                        g.w,
                        g.h,
                        .{ r.u0, r.v0 },
                        .{ r.u1, r.v1 },
                        color,
                    );
                }
            }
            pen += adv;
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
