// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 内存解图 + 解码即缩放（T16）。
//!
//! 参照 myzig 的 `src/image/decode.zig`（同一套 stb_image + alpha 加权 box 缩放），
//! 只改了输出约定：这边解出来的像素要给 D3D 上传，所以走 `R8G8B8A8_UNORM`；
//! myzig 那边也是 RGBA8，只是它的上传层用 sRGB 格式，两边不冲突。
//!
//! 为什么不用 WIC 的内存流：
//!   1. `CreateStreamOnHGlobal` 是「把字节再拷一份进 HGLOBAL」，多一次整图拷贝；
//!   2. WIC 的 `IWICBitmapSourceTransform` 只有 JPEG 认，PNG/BMP 一律要退回缩放器，
//!      两条路的产物尺寸/质量还不一样，探针口径会分叉；
//!   3. stb 是纯 C、无 COM、无线程约束，将来挪到工作线程解码最省事（myzig 已经这么做了）。
//!
//! 边界：**只管字节 → 像素**，不碰 D3D、不碰网络。支持 PNG / JPEG（stb 白名单），
//! 其他格式（WebP/GIF/BMP…）在这里就是 `DecodeFailed`，不假装支持。

const std = @import("std");

const c = @import("stb");

/// 单边上限（防 8000×8000 级把缓冲按平方撑爆）
pub const max_side: u32 = 8192;
/// 总像素上限（4000×3000 = 12M，留一倍余量）
pub const max_pixels: u32 = 24 * 1024 * 1024;
/// 输入字节上限（纯防御）
pub const max_input_bytes: usize = 32 * 1024 * 1024;

pub const DecodeError = error{
    EmptyData,
    InputTooLarge,
    /// stb 拒绝：不是 PNG/JPEG、或文件损坏、或内存不足
    DecodeFailed,
    TooLarge,
    EmptyImage,
    OutOfMemory,
    PixelSizeMismatch,
    InvalidScale,
};

/// 解码结果，RGBA8 交错、行序自上而下、stride = width*4。
///
/// **像素归谁**（照抄 myzig 的约定，踩过的坑不再踩第二遍）：
/// - `scaled = false`：这块内存是 **stb** 的，只能用 `stbi_image_free` 还
/// - `scaled = true`：归 `owner`（缺省 page_allocator）
///
/// 消费方要长期持有像素，必须自己复制走，别抄指针。
pub const Decoded = struct {
    width: u32,
    height: u32,
    pixels: []u8,
    scaled: bool = false,
    owner: ?std.mem.Allocator = null,

    pub fn deinit(self: Decoded) void {
        if (self.scaled) {
            const a = self.owner orelse std.heap.page_allocator;
            a.free(self.pixels);
        } else {
            c.stbi_image_free(@ptrCast(self.pixels.ptr));
        }
    }
};

pub const Size = struct { width: u32, height: u32 };

/// 只读头部拿尺寸（大图先量一下再决定解不解）
pub fn peekSize(bytes: []const u8) DecodeError!Size {
    if (bytes.len == 0) return error.EmptyData;
    if (bytes.len > max_input_bytes) return error.InputTooLarge;
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    if (c.stbi_info_from_memory(@ptrCast(bytes.ptr), @intCast(bytes.len), &w, &h, &comp) == 0)
        return error.DecodeFailed;
    const wu: u32 = @intCast(w);
    const hu: u32 = @intCast(h);
    if (wu == 0 or hu == 0) return error.EmptyImage;
    if (wu > max_side or hu > max_side) return error.TooLarge;
    if (@as(u64, wu) * hu > max_pixels) return error.TooLarge;
    return .{ .width = wu, .height = hu };
}

/// 解成 RGBA8（PNG 半透明保留，JPEG 恒 255）
pub fn decodeRGBA8(bytes: []const u8) DecodeError!Decoded {
    _ = try peekSize(bytes);

    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const px = c.stbi_load_from_memory(
        @ptrCast(bytes.ptr),
        @intCast(bytes.len),
        &w,
        &h,
        &comp,
        4,
    ) orelse return error.DecodeFailed;
    errdefer c.stbi_image_free(px);

    const wu: u32 = @intCast(w);
    const hu: u32 = @intCast(h);
    const n: usize = @as(usize, wu) * @as(usize, hu) * 4;
    return .{
        .width = wu,
        .height = hu,
        .pixels = @as([*]u8, @ptrCast(px))[0..n],
    };
}

/// 解成 RGBA8，并等比缩到不超过 `max_w × max_h`（只缩不放）。
///
/// 为什么先缩再上传：一张 4000×3000 解出来 48 MB，上传还要再过一遍显存；
/// 而它在页面上可能只是 400px 宽。缩到显示尺寸量级，缓冲和上传量都降一个数量级。
/// 缩放质量见 `scaleRGBA8`（alpha 加权，避免半透明边缘发脏）。
pub fn decodeScaledRGBA8(bytes: []const u8, max_w: u32, max_h: u32) DecodeError!Decoded {
    const full = try decodeRGBA8(bytes);
    if (max_w == 0 or max_h == 0 or (full.width <= max_w and full.height <= max_h)) return full;
    const out = scaleRGBA8(full.pixels, full.width, full.height, max_w, max_h) catch |e| {
        full.deinit();
        return e;
    };
    full.deinit();
    return out;
}

/// 缩放内核：RGBA8 → 等比缩到不超过 `max_w × max_h`。
///
/// 用 **alpha 加权** box：半透明边缘如果把 RGB 直接平均，会朝透明像素里的黑/白渗色，
/// 看起来像一圈脏边。故 RGB 按 alpha 加权求和，alpha 自己取算术平均。
pub fn scaleRGBA8(src: []const u8, sw: u32, sh: u32, max_w: u32, max_h: u32) DecodeError!Decoded {
    if (sw == 0 or sh == 0) return error.EmptyImage;
    if (src.len != @as(usize, sw) * @as(usize, sh) * 4) return error.PixelSizeMismatch;
    if (max_w == 0 or max_h == 0) return error.InvalidScale;

    const fw = @as(f64, @floatFromInt(sw));
    const fh = @as(f64, @floatFromInt(sh));
    const scale = @min(@as(f64, @floatFromInt(max_w)) / fw, @as(f64, @floatFromInt(max_h)) / fh);
    var tw: u32 = @intFromFloat(@floor(fw * scale));
    var th: u32 = @intFromFloat(@floor(fh * scale));
    if (tw == 0) tw = 1;
    if (th == 0) th = 1;
    tw = @min(tw, max_w);
    th = @min(th, max_h);

    const dst = std.heap.page_allocator.alloc(u8, @as(usize, tw) * @as(usize, th) * 4) catch
        return error.OutOfMemory;
    errdefer std.heap.page_allocator.free(dst);

    var y: u32 = 0;
    while (y < th) : (y += 1) {
        const y0: u32 = y * sh / th;
        const y1: u32 = @max(y0 + 1, (y + 1) * sh / th);
        var x: u32 = 0;
        while (x < tw) : (x += 1) {
            const x0: u32 = x * sw / tw;
            const x1: u32 = @max(x0 + 1, (x + 1) * sw / tw);

            var sr: u64 = 0;
            var sg: u64 = 0;
            var sb: u64 = 0;
            var sa: u64 = 0;
            var n: u32 = 0;
            var yy: u32 = y0;
            while (yy < y1) : (yy += 1) {
                var xx: u32 = x0;
                while (xx < x1) : (xx += 1) {
                    const i = (@as(usize, yy) * sw + xx) * 4;
                    const a: u64 = src[i + 3];
                    sr += @as(u64, src[i]) * a;
                    sg += @as(u64, src[i + 1]) * a;
                    sb += @as(u64, src[i + 2]) * a;
                    sa += a;
                    n += 1;
                }
            }
            const o = (@as(usize, y) * tw + x) * 4;
            if (sa != 0) {
                dst[o] = @intCast(sr / sa);
                dst[o + 1] = @intCast(sg / sa);
                dst[o + 2] = @intCast(sb / sa);
            } else {
                // 整块全透明：RGB 取算术平均（乘 alpha=0 看不见，但不留未定义字节）
                var r: u32 = 0;
                var g: u32 = 0;
                var b: u32 = 0;
                yy = y0;
                while (yy < y1) : (yy += 1) {
                    var xx: u32 = x0;
                    while (xx < x1) : (xx += 1) {
                        const i = (@as(usize, yy) * sw + xx) * 4;
                        r += src[i];
                        g += src[i + 1];
                        b += src[i + 2];
                    }
                }
                if (n != 0) {
                    dst[o] = @intCast(r / n);
                    dst[o + 1] = @intCast(g / n);
                    dst[o + 2] = @intCast(b / n);
                }
            }
            dst[o + 3] = @intCast(sa / @max(n, 1));
        }
    }

    return .{ .width = tw, .height = th, .pixels = dst, .scaled = true };
}
