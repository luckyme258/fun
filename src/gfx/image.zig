// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 图片 → D3D11 纹理。解图交给 wic.zig，这里只管「BGRA 像素 → Texture2D + SRV」。
//!
//! 为什么用 B8G8R8A8_UNORM：WIC 的 32bppPBGRA 内存序就是 B,G,R,A，
//! DXGI 的 B8G8R8A8_UNORM 也是 B,G,R,A，两者可以直接 memcpy，不用在 CPU 上倒腾通道。

const std = @import("std");
const dx = @import("dx.zig");
const wic = @import("wic.zig");

pub const Image = struct {
    width: u32,
    height: u32,
    texture: ?*dx.Texture2D = null,
    srv: ?*dx.ShaderResourceView = null,

    pub fn deinit(self: *Image) void {
        if (self.srv) |s| dx.releaseUnknown(@ptrCast(s));
        if (self.texture) |t| dx.releaseUnknown(@ptrCast(t));
        self.srv = null;
        self.texture = null;
    }

    /// 像素已经在 CPU 上（BGRA8、行紧凑）时用这个
    pub fn fromBgra(device: *dx.Device, w: u32, h: u32, pixels: []const u8) !Image {
        return fromPixels(device, w, h, pixels, dx.DXGI_FORMAT_B8G8R8A8_UNORM);
    }

    /// 像素是 RGBA8（stb_image 出来的就是这个顺序）时用这个 —— 省掉一次全图倒通道
    pub fn fromRgba(device: *dx.Device, w: u32, h: u32, pixels: []const u8) !Image {
        return fromPixels(device, w, h, pixels, dx.DXGI_FORMAT_R8G8B8A8_UNORM);
    }

    fn fromPixels(device: *dx.Device, w: u32, h: u32, pixels: []const u8, format: u32) !Image {
        if (w == 0 or h == 0) return error.EmptyImage;
        if (pixels.len < @as(usize, w) * @as(usize, h) * 4) return error.BufferTooSmall;

        var img = Image{ .width = w, .height = h };

        const desc = dx.Texture2DDesc{
            .width = w,
            .height = h,
            .mip_levels = 1,
            .array_size = 1,
            .format = format,
            .sample_count = 1,
            .sample_quality = 0,
            .usage = dx.D3D11_USAGE_IMMUTABLE, // 图片解码后不再改，IMMUTABLE 省一次拷贝
            .bind_flags = dx.D3D11_BIND_SHADER_RESOURCE,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        const init = dx.SubresourceData{
            .sys_mem = pixels.ptr,
            .sys_mem_pitch = w * 4,
            .sys_mem_slice_pitch = 0,
        };
        var tex: ?*dx.Texture2D = null;
        if (!dx.succeeded(device.vtbl.CreateTexture2D(device, &desc, &init, &tex)) or tex == null)
            return error.TextureFailed;
        img.texture = tex.?;
        errdefer img.deinit();

        var srv: ?*dx.ShaderResourceView = null;
        if (!dx.succeeded(device.vtbl.CreateShaderResourceView(device, @ptrCast(tex.?), null, &srv)) or srv == null)
            return error.SrvFailed;
        img.srv = srv.?;
        return img;
    }

    /// 从文件加载（PNG / JPEG / GIF 第一帧 / BMP / TIFF，看 WIC 装了哪些解码器）
    pub fn loadFile(alloc: std.mem.Allocator, device: *dx.Device, path: []const u8) !Image {
        var bmp = try wic.decodeFile(alloc, path);
        defer bmp.deinit(alloc);
        return fromBgra(device, bmp.width, bmp.height, bmp.pixels);
    }
};

/// 按路径去重的图片缓存：同一张图只解一次、只占一张纹理。
/// 页面里 logo/图标会被引用几十次，没有去重光显存就爆了（T5 的 max_textures 只有 8 个槽）。
pub const Cache = struct {
    alloc: std.mem.Allocator,
    device: *dx.Device,
    map: std.StringHashMapUnmanaged(Image) = .empty,
    /// 真实解码次数（验收用：取两次同一路径，这个数只能 +1）
    decodes: usize = 0,
    /// 累计占用字节（按 BGRA 算，报告里能看出解码开销）
    decoded_bytes: usize = 0,

    pub fn init(alloc: std.mem.Allocator, device: *dx.Device) Cache {
        return .{ .alloc = alloc, .device = device };
    }

    pub fn deinit(self: *Cache) void {
        var it = self.map.iterator();
        while (it.next()) |kv| {
            self.alloc.free(kv.key_ptr.*);
            var img = kv.value_ptr.*;
            img.deinit();
        }
        self.map.deinit(self.alloc);
    }

    /// 取（没有就解）。返回的指针由 Cache 持有，Cache.deinit 之前一直有效。
    pub fn get(self: *Cache, path: []const u8) !*Image {
        if (self.map.getPtr(path)) |p| return p;

        var img = try Image.loadFile(self.alloc, self.device, path);
        errdefer img.deinit();
        const key = try self.alloc.dupe(u8, path);
        errdefer self.alloc.free(key);

        try self.map.put(self.alloc, key, img);
        self.decodes += 1;
        self.decoded_bytes += @as(usize, img.width) * @as(usize, img.height) * 4;
        return self.map.getPtr(key).?;
    }

    pub fn count(self: *const Cache) usize {
        return self.map.count();
    }
};

/// CSS `background-size` 的几何：把图（iw×ih）铺进区域（bw×bh），返回目标矩形。
///
/// - `stretch`：直接拉伸到区域（CSS 默认 `100% 100%`）
/// - `cover`：等比放大到**盖满**区域（会裁掉溢出部分，交给裁剪区去剪）
/// - `contain`：等比缩放到**装进**区域（可能留边）
///
/// 这三个都是纯函数，probe 里用数字对账，不靠肉眼看比例。
pub const Fit = enum { stretch, cover, contain };

pub const Box = struct { x: f32, y: f32, w: f32, h: f32 };

pub fn fitBox(iw: u32, ih: u32, bw: f32, bh: f32, fit: Fit) Box {
    const wi: f32 = @floatFromInt(@max(iw, 1));
    const hi: f32 = @floatFromInt(@max(ih, 1));
    if (fit == .stretch)
        return .{ .x = 0, .y = 0, .w = bw, .h = bh };

    const sx = bw / wi;
    const sy = bh / hi;
    const s = if (fit == .cover) @max(sx, sy) else @min(sx, sy);
    const w = wi * s;
    const h = hi * s;
    // cover 时居中裁切：目标是「以区域中心对齐」，所以左上角会是负数
    return .{ .x = (bw - w) * 0.5, .y = (bh - h) * 0.5, .w = w, .h = h };
}
