//! font_id —— 字体指纹（font_hash）的唯一权威实现，给字形磁盘缓存提供**稳定、非零**的身份。
//!
//! ## 公式（一句话）
//! `font_hash = (base & 0x00FF_FFFF_FFFF_FFFF) | (@as(u64, face_id) << 56)`
//!   - **低 56 位**：字体身份基数 `base`——首选 `Wyhash(0, GetFontData 取到的 TrueType 字节)`，
//!     取不到时退化为 `Wyhash(0, family(UTF-16LE) ++ lfHeight ++ lfWeight ++ lfCharSet ++ lfQuality)`；
//!   - **高 8 位**：回退链序号 `face_id`（主字体 0，`fbs[k]` 命中 = k+1）。
//!
//! ## 为什么必须带 face_id
//! 同一码点在主字体与回退字体里是**不同的字形**；而两者可能来自同一个 `.ttc`
//! （GetFontData 对整个集合返回同一份字节 → base 相同）。此时只有高 8 位的 face_id 能分开，
//! 拆掉它 = 回退字形串到主字体上 = 整页错字。
//!
//! ## 为什么绝不许 0
//! `font_hash == 0` 会让所有字体共用同一份缓存文件路径（`v3-<font_hash>-<px>-<ss>.bin`），
//! 换字体后读回别的字形的位图。本模块两条路都**显式返回 error**，绝不静默给 0——
//! 调用方按契约第 0 条（失败必须软）把 error 当成"无缓存"，回落光栅。
//!
//! ## 已知熵损失（如实记录）
//! base 被截到 56 位，两个字体撞键概率约 `n²/2⁵⁷`（n = 同页参与字体数，通常 ≤10，可忽略）。
//! 真到需要 128 位键时改磁盘格式，不在此处偷偷加宽。

const std = @import("std");

pub const HDC = *anyopaque;
pub const HFONT = *anyopaque;

/// GDI 的"失败"哨兵值（`(u32)-1`）
pub const GDI_ERROR: u32 = 0xFFFF_FFFF;

/// base 允许占用的位掩码（低 56 位）
pub const BASE_MASK: u64 = 0x00FF_FFFF_FFFF_FFFF;

/// 单个字体文件上限，超过视为异常（防止 GetFontData 报出天文数字后 OOM）
pub const MAX_FONT_BYTES: u32 = 64 << 20;

pub const FontIdError = error{
    /// 拿不到任何可辨识信息（GetFontData 失败 且 GetObjectW 也失败 / family 为空）
    NoFontIdentity,
    /// 哈希结果恰好为 0 —— 按"绝不许 0"的硬规矩升级为错误，不静默返回
    DegenerateHash,
    /// GetFontData 报出的长度超出 MAX_FONT_BYTES
    FontDataTooBig,
    OutOfMemory,
};

extern "gdi32" fn GetFontData(hdc: HDC, table: u32, offset: u32, pv: ?*anyopaque, cb: u32) callconv(.winapi) u32;
extern "gdi32" fn GetObjectW(h: *anyopaque, n: i32, pv: ?*anyopaque) callconv(.winapi) i32;
extern "gdi32" fn SelectObject(hdc: HDC, obj: *anyopaque) callconv(.winapi) *anyopaque;

/// `LOGFONTW` 的镜像（92 B：20 B 五个 i32 + 8 B u8 + 64 B 32×u16）
pub const LogFontW = extern struct {
    lfHeight: i32 = 0,
    lfWidth: i32 = 0,
    lfEscapement: i32 = 0,
    lfOrientation: i32 = 0,
    lfWeight: i32 = 400,
    lfItalic: u8 = 0,
    lfUnderline: u8 = 0,
    lfStrikeOut: u8 = 0,
    lfCharSet: u8 = 1, // DEFAULT_CHARSET
    lfOutPrecision: u8 = 0,
    lfClipPrecision: u8 = 0,
    lfQuality: u8 = 5, // ANTIALIASED_QUALITY
    lfPitchAndFamily: u8 = 0,
    lfFaceName: [32]u16 = @splat(0),
};

/// 退化路径的输入：只取能区分"不同字体"的最小字段集，**不含 lfHeight 以外的排版量**。
pub const Fields = struct {
    /// 字体族名的 UTF-16LE 字节（不含结尾 NUL），长度 1..128
    family_utf16: []const u8,
    lf_height: i32,
    lf_weight: i32,
    lf_charset: u8,
    lf_quality: u8,
};

// ───────────────────────── 纯函数（无 GDI，测试主力） ─────────────────────────

/// 字体字节 → base hash。空输入直接报错（空 = 没拿到字体）。
pub fn hashFontBytes(bytes: []const u8) FontIdError!u64 {
    if (bytes.len == 0) return FontIdError.NoFontIdentity;
    const h = std.hash.Wyhash.hash(0, bytes);
    if (h == 0) return FontIdError.DegenerateHash;
    return h;
}

/// 字段组合 → base hash。定长栈缓冲一次算完（不走流式 update，避开 Wyhash 尾块语义）。
pub fn hashFields(f: Fields) FontIdError!u64 {
    if (f.family_utf16.len == 0 or f.family_utf16.len > 128) return FontIdError.NoFontIdentity;
    var buf: [144]u8 = undefined;
    @memcpy(buf[0..f.family_utf16.len], f.family_utf16);
    var p: usize = f.family_utf16.len;
    std.mem.writeInt(i32, buf[p..][0..4], f.lf_height, .little);
    p += 4;
    std.mem.writeInt(i32, buf[p..][0..4], f.lf_weight, .little);
    p += 4;
    buf[p] = f.lf_charset;
    p += 1;
    buf[p] = f.lf_quality;
    p += 1;
    const h = std.hash.Wyhash.hash(0, buf[0..p]);
    if (h == 0) return FontIdError.DegenerateHash;
    return h;
}

/// 把 face_id 折进高 8 位（低 56 位之外的位被丢弃——那是 face_id 的专位）。
pub fn packFontHash(base_hash: u64, face_id: u8) u64 {
    return (base_hash & BASE_MASK) | (@as(u64, face_id) << 56);
}

/// 取高 8 位的 face_id
pub fn faceId(font_hash: u64) u8 {
    return @truncate(font_hash >> 56);
}

/// 取低 56 位的 base
pub fn baseHash(font_hash: u64) u64 {
    return font_hash & BASE_MASK;
}

// ───────────────────────── GDI 路径（可测，但测试容忍不可用） ─────────────────────────

fn familySlice(lf: *const LogFontW) []const u8 {
    var n: usize = 0;
    while (n < lf.lfFaceName.len and lf.lfFaceName[n] != 0) n += 1;
    return std.mem.sliceAsBytes(lf.lfFaceName[0..n]);
}

fn getLogFont(font: HFONT) ?LogFontW {
    var lf = LogFontW{};
    const got = GetObjectW(font, @sizeOf(LogFontW), &lf);
    if (got != @sizeOf(LogFontW)) return null;
    return lf;
}

/// 探针：该 HFONT 背后能取到多少字节的 TrueType 数据（0 = 取不到，会走退化路径）。
/// 供测试区分"走了字节路"还是"走了字段路"，生产代码可不调。
pub fn fontDataLen(hdc: HDC, font: HFONT) u32 {
    const old = SelectObject(hdc, font);
    defer _ = SelectObject(hdc, old);
    const size = GetFontData(hdc, 0, 0, null, 0);
    if (size == GDI_ERROR or size == 0 or size > MAX_FONT_BYTES) return 0;
    return size;
}

/// 主入口：hf 背后字体的 base hash。
/// **只在拿到字节时走字节路**（与 lfHeight 无关，故 14px 与 16px 同 base）；
/// 拿不到字节才退化为字段组合（此时 base 会随 size 变——这是退化的代价，不是 bug）。
pub fn ofSystemFont(hdc: HDC, font: HFONT) FontIdError!u64 {
    const lf = getLogFont(font) orelse return FontIdError.NoFontIdentity;

    const size = fontDataLen(hdc, font);
    if (size != 0) {
        const buf = try std.heap.page_allocator.alloc(u8, size);
        defer std.heap.page_allocator.free(buf);
        const old = SelectObject(hdc, font);
        const got = GetFontData(hdc, 0, 0, buf.ptr, size);
        _ = SelectObject(hdc, old);
        if (got != GDI_ERROR and got == size) return hashFontBytes(buf);
    }

    return hashFields(.{
        .family_utf16 = familySlice(&lf),
        .lf_height = lf.lfHeight,
        .lf_weight = lf.lfWeight,
        .lf_charset = lf.lfCharSet,
        .lf_quality = lf.lfQuality,
    });
}
