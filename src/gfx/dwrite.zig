// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T2 第一步：DirectWrite 手写绑定（只留度量与字形索引这条链）。
//!
//! 为什么不 `@cImport`：Zig 0.17.1 已删除它。为什么手写而不 `translate-c`：
//! 这条链只用 6 个接口，手写能把"槽位顺序"写清楚，出问题好查。
//!
//! **槽位顺序是从 `zig/lib/libc/include/any-windows-any/dwrite.h` 里逐条核出来的**
//! （IDWriteFactory / IDWriteFontCollection / IDWriteFontList / IDWriteFontFamily /
//!  IDWriteFont / IDWriteFontFace），不是背的：
//!
//!   Factory    3 GetSystemFontCollection（4..22 用不到，占位）
//!   Collection 3 GetFontFamilyCount  4 GetFontFamily  5 FindFamilyName  6 GetFontFromFontFace
//!   FontList   3 GetFontCollection  4 GetFontCount  5 GetFont
//!   Family     6 GetFamilyNames  7 GetFirstMatchingFont  8 GetMatchingFonts
//!   Font       3 GetFontFamily  4 GetWeight  5 GetStretch  6 GetStyle  7 IsSymbolFont
//!              8 GetFaceNames  9 GetInformationalStrings  10 GetSimulations  11 GetMetrics
//!              12 HasCharacter  13 CreateFontFace
//!   FontFace   3 GetType  4 GetFiles  5 GetIndex  6 GetSimulations  7 IsSymbolFont
//!              8 GetMetrics  9 GetGlyphCount  10 GetDesignGlyphMetrics  11 GetGlyphIndices
//!
//! 位图不由 DWrite 出：`IDWriteGlyphRunAnalysis` 在 GDI 渲染模式下只给 CLEARTYPE_3x1，
//! 三通道平均会把笔画横向抹掉 1/3 像素（MyZig 已实测踩过）。所以本文件只管
//! **字形索引 / 设计单位度量 / 行高**，灰度位图交给 `text.zig` 里的 GDI GGO_GRAY8。

const std = @import("std");

pub const HRESULT = i32;

pub inline fn succeeded(hr: HRESULT) bool {
    return hr >= 0;
}

pub const Guid = extern struct {
    d1: u32,
    d2: u16,
    d3: u16,
    d4: [8]u8,
};

/// {b859ee5a-d838-4b5b-a2e8-1adc7d93db48}
pub const IID_IDWriteFactory = Guid{
    .d1 = 0xb859ee5a,
    .d2 = 0xd838,
    .d3 = 0x4b5b,
    .d4 = .{ 0xa2, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48 },
};

pub const DWRITE_FACTORY_TYPE_SHARED: u32 = 0;

pub const DWRITE_FONT_WEIGHT_NORMAL: u32 = 400;
pub const DWRITE_FONT_STRETCH_NORMAL: u32 = 5;
pub const DWRITE_FONT_STYLE_NORMAL: u32 = 0;

/// DWRITE_FONT_METRICS：设计单位（UINT16）
pub const FontMetrics = extern struct {
    design_units_per_em: u16,
    ascent: u16,
    descent: u16,
    line_gap: u16,
    cap_height: u16,
    x_height: u16,
    underline_position: i16,
    underline_thickness: u16,
    strikethrough_position: i16,
    strikethrough_thickness: u16,
};

/// DWRITE_GLYPH_METRICS：设计单位（INT32 / UINT32）
/// **注意字段顺序**：微软文档与 mingw 头里 `leftSideBearing` 排在 `advanceWidth` 前面，
/// 不是"advance 打头"。照 MSDN 首页的小抄写会读串位（我第一版就这么翻的，
/// 表现是 advance 只有几十、宽 12px，字形全叠在笔位上）。
pub const GlyphMetrics = extern struct {
    left_side_bearing: i32,
    advance_width: u32,
    right_side_bearing: i32,
    top_side_bearing: i32,
    advance_height: u32,
    bottom_side_bearing: i32,
    vertical_origin_y: i32,
};

// ---- 接口 ---------------------------------------------------------------
pub const Factory = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Factory) callconv(.winapi) u32, // 2
        GetSystemFontCollection: *const fn (*Factory, *?*FontCollection, i32) callconv(.winapi) HRESULT, // 3
        // 4..22 用不到，占位绝不索引
        rest_4_to_22: [19]*const anyopaque,
    };
    pub fn release(self: *Factory) void {
        _ = self.vtbl.Release(self);
    }
};

pub const FontCollection = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*FontCollection) callconv(.winapi) u32, // 2
        GetFontFamilyCount: *const fn (*FontCollection) callconv(.winapi) u32, // 3
        GetFontFamily: *const fn (*FontCollection, u32, *?*FontFamily) callconv(.winapi) HRESULT, // 4
        FindFamilyName: *const fn (*FontCollection, [*:0]const u16, *u32, *i32) callconv(.winapi) HRESULT, // 5
        GetFontFromFontFace: *const anyopaque, // 6
    };
    pub fn release(self: *FontCollection) void {
        _ = self.vtbl.Release(self);
    }
};

pub const FontFamily = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*FontFamily) callconv(.winapi) u32, // 2
        GetFontCollection: *const anyopaque, // 3
        GetFontCount: *const fn (*FontFamily) callconv(.winapi) u32, // 4
        GetFont: *const anyopaque, // 5
        GetFamilyNames: *const anyopaque, // 6
        GetFirstMatchingFont: *const fn (*FontFamily, u32, u32, u32, *?*Font) callconv(.winapi) HRESULT, // 7
        GetMatchingFonts: *const anyopaque, // 8
    };
    pub fn release(self: *FontFamily) void {
        _ = self.vtbl.Release(self);
    }
};

pub const Font = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Font) callconv(.winapi) u32, // 2
        GetFontFamily: *const anyopaque, // 3
        GetWeight: *const anyopaque, // 4
        GetStretch: *const anyopaque, // 5
        GetStyle: *const anyopaque, // 6
        IsSymbolFont: *const anyopaque, // 7
        GetFaceNames: *const anyopaque, // 8
        GetInformationalStrings: *const anyopaque, // 9
        GetSimulations: *const anyopaque, // 10
        GetMetrics: *const fn (*Font, *FontMetrics) callconv(.winapi) void, // 11
        HasCharacter: *const anyopaque, // 12
        CreateFontFace: *const fn (*Font, *?*FontFace) callconv(.winapi) HRESULT, // 13
    };
    pub fn release(self: *Font) void {
        _ = self.vtbl.Release(self);
    }
};

pub const FontFace = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*FontFace) callconv(.winapi) u32, // 2
        GetType: *const anyopaque, // 3
        GetFiles: *const anyopaque, // 4
        GetIndex: *const anyopaque, // 5
        GetSimulations: *const anyopaque, // 6
        IsSymbolFont: *const anyopaque, // 7
        GetMetrics: *const fn (*FontFace, *FontMetrics) callconv(.winapi) void, // 8
        GetGlyphCount: *const fn (*FontFace) callconv(.winapi) u16, // 9
        GetDesignGlyphMetrics: *const fn (*FontFace, [*]const u16, u32, [*]GlyphMetrics, i32) callconv(.winapi) HRESULT, // 10
        GetGlyphIndices: *const fn (*FontFace, [*]const u32, u32, [*]u16) callconv(.winapi) HRESULT, // 11
        rest_12_to_17: [6]*const anyopaque,
    };
    pub fn release(self: *FontFace) void {
        _ = self.vtbl.Release(self);
    }
};

pub extern "dwrite" fn DWriteCreateFactory(
    factory_type: u32,
    iid: *const Guid,
    out_factory: *?*Factory,
) callconv(.winapi) HRESULT;

// ---------------------------------------------------------------------------
// 薄封装：一个按字号加载好的字体
// ---------------------------------------------------------------------------
pub const Face = struct {
    factory: *Factory,
    collection: *FontCollection,
    family: *FontFamily,
    font: *Font,
    face: *FontFace,
    metrics: FontMetrics,
    /// 字号（像素/em）
    px: f32,

    pub fn init(family_name: [:0]const u16, px: f32) !Face {
        var factory: ?*Factory = null;
        const hr = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, &IID_IDWriteFactory, &factory);
        if (!succeeded(hr) or factory == null) return error.DWriteFactoryFailed;

        var collection: ?*FontCollection = null;
        if (!succeeded(factory.?.vtbl.GetSystemFontCollection(factory.?, &collection, 0)) or collection == null)
            return error.FontCollectionFailed;

        var index: u32 = 0;
        var exists: i32 = 0;
        if (!succeeded(collection.?.vtbl.FindFamilyName(collection.?, family_name.ptr, &index, &exists)))
            return error.FindFamilyFailed;
        if (exists == 0) return error.FontFamilyNotFound;

        var family: ?*FontFamily = null;
        if (!succeeded(collection.?.vtbl.GetFontFamily(collection.?, index, &family)) or family == null)
            return error.FontFamilyFailed;

        var font: ?*Font = null;
        if (!succeeded(family.?.vtbl.GetFirstMatchingFont(
            family.?,
            DWRITE_FONT_WEIGHT_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            DWRITE_FONT_STYLE_NORMAL,
            &font,
        )) or font == null) return error.FontFailed;

        var face: ?*FontFace = null;
        if (!succeeded(font.?.vtbl.CreateFontFace(font.?, &face)) or face == null)
            return error.FontFaceFailed;

        var metrics: FontMetrics = undefined;
        face.?.vtbl.GetMetrics(face.?, &metrics);

        return .{
            .factory = factory.?,
            .collection = collection.?,
            .family = family.?,
            .font = font.?,
            .face = face.?,
            .metrics = metrics,
            .px = px,
        };
    }

    pub fn deinit(self: *Face) void {
        self.face.release();
        self.font.release();
        self.family.release();
        self.collection.release();
        self.factory.release();
    }

    /// 1 设计单位 = 多少像素
    pub fn scale(self: *const Face) f32 {
        return self.px / @as(f32, @floatFromInt(self.metrics.design_units_per_em));
    }

    /// 行高（像素）= (ascent + descent + lineGap) × scale
    pub fn lineHeight(self: *const Face) f32 {
        const sum: u32 = @as(u32, self.metrics.ascent) + self.metrics.descent + self.metrics.line_gap;
        return @as(f32, @floatFromInt(sum)) * self.scale();
    }

    /// 基线距行顶（像素）
    pub fn ascent(self: *const Face) f32 {
        return @as(f32, @floatFromInt(self.metrics.ascent)) * self.scale();
    }

    /// 码点 → 字形索引（一次一批，走字体的 cmap）
    pub fn glyphIndices(self: *const Face, cps: []const u32, out: []u16) !void {
        if (cps.len != out.len) return error.LengthMismatch;
        if (cps.len == 0) return;
        if (!succeeded(self.face.vtbl.GetGlyphIndices(self.face, cps.ptr, @intCast(cps.len), out.ptr)))
            return error.GlyphIndicesFailed;
    }

    /// 字形索引 → 设计单位度量（advance / bearings）
    pub fn glyphMetrics(self: *const Face, ids: []const u16, out: []GlyphMetrics) !void {
        if (ids.len != out.len) return error.LengthMismatch;
        if (ids.len == 0) return;
        if (!succeeded(self.face.vtbl.GetDesignGlyphMetrics(self.face, ids.ptr, @intCast(ids.len), out.ptr, 0)))
            return error.GlyphMetricsFailed;
    }
};
