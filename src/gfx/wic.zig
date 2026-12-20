// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! WIC 解图（手写 COM 绑定，和 dx.zig 一个路子：只用 extern 声明，不碰 @cImport）。
//!
//! 只做一件事：把磁盘上的图片文件解成 **32bppBGRA**（straight alpha 的 BGRA8，
//! 和 DXGI_FORMAT_B8G8R8A8_UNORM 的内存布局一致）放进调用方给的分配器。
//!
//! 走的链路：
//!   CoCreateInstance(WICImagingFactory)
//!     → CreateDecoderFromFilename          按扩展名挑解码器（PNG/JPEG/GIF/BMP/TIFF…）
//!     → decoder.GetFrame(0)                静态图只取第一帧
//!     → factory.CreateFormatConverter      统一到 32bppBGRA（省得给每种像素格式写分支）
//!     → converter.GetSize / CopyPixels
//!
//! 槽位全部对着 `D:\tools\zig\lib\libc\include\any-windows-any\wincodec.h` 数出来的，
//! 不是凭印象：Factory 0..2 = IUnknown，3 = CreateDecoderFromFilename，10 = CreateFormatConverter；
//! Decoder 13 = GetFrame；Converter 3 = GetSize、7 = CopyPixels、8 = Initialize。

const std = @import("std");
const dx = @import("dx.zig");

pub const HRESULT = dx.HRESULT;

// ---- GUID（数值取自 wincodec.h / wincodec.h 的 DEFINE_GUID）----------------
pub const CLSID_WICImagingFactory = dx.Guid{
    .data1 = 0xcacaf262,
    .data2 = 0x9370,
    .data3 = 0x4615,
    .data4 = .{ 0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a },
};

/// 32bppBGRA（**非**预乘 alpha）。
/// 为什么不用 PBGRA：我们的混合态是 SRC_ALPHA / INV_SRC_ALPHA（标准的 straight-alpha 混合），
/// 传预乘像素进来会被再乘一次 alpha，半透明图会明显发暗。
pub const GUID_WICPixelFormat32bppBGRA = dx.Guid{
    .data1 = 0x6fddc324,
    .data2 = 0x4e03,
    .data3 = 0x4bfe,
    .data4 = .{ 0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x0e },
};

/// 注意：IID 和 CLSID 是两个不同的 GUID（踩过：拿 CLSID 当 IID 传，CoCreateInstance 直接
/// 返回 E_NOINTERFACE）。CLSID 决定「造哪个类」，IID 决定「按哪个接口拿」。
pub const IID_IWICImagingFactory = dx.Guid{
    .data1 = 0xec5ec8a9,
    .data2 = 0xc395,
    .data3 = 0x4314,
    .data4 = .{ 0x9c, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70 },
};

const CLSCTX_INPROC_SERVER: u32 = 0x1;
const COINIT_APARTMENTTHREADED: u32 = 0x2;
const WICBitmapDitherTypeNone: u32 = 0x0;
const WICBitmapPaletteTypeCustom: u32 = 0x0;
const GENERIC_READ: u32 = 0x8000_0000;

extern "ole32" fn CoInitializeEx(pv_reserved: ?*anyopaque, co_init: u32) HRESULT;
extern "ole32" fn CoCreateInstance(
    rclsid: *const dx.Guid,
    p_unk_outer: ?*anyopaque,
    dw_cls_context: u32,
    riid: *const dx.Guid,
    ppv: *?*anyopaque,
) HRESULT;

// ---- 三个接口的虚表 ------------------------------------------------------
pub const Factory = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const anyopaque,
        CreateDecoderFromFilename: *const fn (
            *Factory,
            [*:0]const u16,
            ?*const dx.Guid,
            u32,
            u32,
            *?*anyopaque,
        ) callconv(.winapi) HRESULT,
        CreateDecoderFromStream: *const anyopaque,
        CreateDecoderFromFileHandle: *const anyopaque,
        CreateComponentInfo: *const anyopaque,
        CreateDecoder: *const anyopaque,
        CreateEncoder: *const anyopaque,
        CreatePalette: *const anyopaque,
        CreateFormatConverter: *const fn (*Factory, *?*anyopaque) callconv(.winapi) HRESULT,
    };
};

pub const Decoder = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const anyopaque,
        QueryCapability: *const anyopaque,
        Initialize: *const anyopaque,
        GetContainerFormat: *const anyopaque,
        GetDecoderInfo: *const anyopaque,
        CopyPalette: *const anyopaque,
        GetMetadataQueryReader: *const anyopaque,
        GetPreview: *const anyopaque,
        GetColorContexts: *const anyopaque,
        GetThumbnail: *const anyopaque,
        GetFrameCount: *const anyopaque,
        GetFrame: *const fn (*Decoder, u32, *?*anyopaque) callconv(.winapi) HRESULT,
    };
};

pub const Converter = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const anyopaque,
        GetSize: *const fn (*Converter, *u32, *u32) callconv(.winapi) HRESULT,
        GetPixelFormat: *const anyopaque,
        GetResolution: *const anyopaque,
        CopyPalette: *const anyopaque,
        CopyPixels: *const fn (
            *Converter,
            ?*const dx.Rect,
            u32,
            u32,
            [*]u8,
        ) callconv(.winapi) HRESULT,
        Initialize: *const fn (
            *Converter,
            *anyopaque,
            *const dx.Guid,
            u32,
            ?*anyopaque,
            f64,
            u32,
        ) callconv(.winapi) HRESULT,
    };
};

/// 解出来的图：BGRA8 straight alpha，行紧凑（stride = w*4），左上原点
pub const Bitmap = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(self: *Bitmap, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }
};

fn release(p: ?*anyopaque) void {
    if (p) |obj| dx.releaseUnknown(obj);
}

/// 解码一个文件。失败返回 error.WicFailed（调用方决定是跳过还是报错）。
pub fn decodeFile(alloc: std.mem.Allocator, path: []const u8) !Bitmap {
    _ = CoInitializeEx(null, COINIT_APARTMENTTHREADED); // 已初始化过会返回 S_FALSE，无害

    var factory: ?*anyopaque = null;
    if (!dx.succeeded(CoCreateInstance(&CLSID_WICImagingFactory, null, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory, &factory)))
        return error.WicFailed;
    const fac: *Factory = @ptrCast(@alignCast(factory.?));
    defer release(factory);

    // 路径转 UTF-16（CreateDecoderFromFilename 只吃宽字符）
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, path);
    defer alloc.free(path_w);

    var dec_raw: ?*anyopaque = null;
    if (!dx.succeeded(fac.vtbl.CreateDecoderFromFilename(fac, path_w.ptr, null, GENERIC_READ, 0, &dec_raw)))
        return error.WicFailed;
    const dec: *Decoder = @ptrCast(@alignCast(dec_raw.?));
    defer release(dec_raw);

    var frame_raw: ?*anyopaque = null;
    if (!dx.succeeded(dec.vtbl.GetFrame(dec, 0, &frame_raw))) return error.WicFailed;
    defer release(frame_raw);

    var conv_raw: ?*anyopaque = null;
    if (!dx.succeeded(fac.vtbl.CreateFormatConverter(fac, &conv_raw))) return error.WicFailed;
    const conv: *Converter = @ptrCast(@alignCast(conv_raw.?));
    defer release(conv_raw);

    if (!dx.succeeded(conv.vtbl.Initialize(
        conv,
        frame_raw.?,
        &GUID_WICPixelFormat32bppBGRA,
        WICBitmapDitherTypeNone,
        null,
        0,
        WICBitmapPaletteTypeCustom,
    ))) return error.WicFailed;

    var w: u32 = 0;
    var h: u32 = 0;
    if (!dx.succeeded(conv.vtbl.GetSize(conv, &w, &h))) return error.WicFailed;
    if (w == 0 or h == 0) return error.WicFailed;

    const stride: u32 = w * 4;
    const total: usize = @as(usize, stride) * @as(usize, h);
    const px = try alloc.alloc(u8, total);
    errdefer alloc.free(px);

    if (!dx.succeeded(conv.vtbl.CopyPixels(conv, null, stride, @intCast(total), px.ptr))) {
        return error.WicFailed;
    }

    return .{ .width = w, .height = h, .pixels = px };
}
