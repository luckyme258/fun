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
const glyphcache = @import("glyphcache.zig");
const font_id = @import("font_id.zig");
// 统一的纳秒时钟：QPC 返回的是 tick，必须除以频率才是 ns。
// （上一轮把 tick 当 ns 报出去过，教训写在 docs/PERF-口径.md §4-J-8。）
pub const clock = struct {
    extern "kernel32" fn QueryPerformanceCounter(c: *i64) i32;
    extern "kernel32" fn QueryPerformanceFrequency(f: *i64) i32;
    var freq: u64 = 0;
    fn freqHz() u64 {
        if (freq != 0) return freq;
        var f: i64 = 0;
        _ = QueryPerformanceFrequency(&f);
        freq = if (f > 0) @intCast(f) else 1;
        return freq;
    }
    fn tick() u64 {
        var c: i64 = 0;
        _ = QueryPerformanceCounter(&c);
        return @intCast(c);
    }
};

pub fn qpcNs() u64 {
    return clock.tick() *% 1_000_000_000 / clock.freqHz();
}

fn tickRaw() u64 {
    return clock.tick();
}

fn ticksToNs(d: u64) u64 {
    return d *% 1_000_000_000 / clock.freqHz();
}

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


// ---- A3：磁盘字形缓存（2 号 的 glyphcache.zig + font_id.zig，语义不改）----------
//
// 为什么值：paint 里 132 ms 子弹是「540 个 distinct 字形各走一次 GDI GGO_GRAY8」，
// 一个字 245 μs。盘上有位图之后就只剩「读 8 MB 文件 + 逐字 atlas 上传」。
// 契约：docs/glyphcache-接线契约.md（失败一律软回落，只打 [glyphcache] reject=<原因>）。
const DISK_FACES: usize = 3; // 主字体 + 两条回退

extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fclose(f: *anyopaque) c_int;
extern "c" fn fread(ptr: [*c]u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fseek(f: *anyopaque, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *anyopaque) c_long;
const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;
fn cFopen(p: [*:0]const u8, m: []const u8) ?*anyopaque {
    var mz: [8:0]u8 = undefined;
    if (m.len >= mz.len) return null;
    @memcpy(mz[0..m.len], m);
    mz[m.len] = 0;
    return fopen(p, mz[0..m.len :0]);
}
fn cFclose(f: *anyopaque) c_int {
    return fclose(f);
}
fn cFread(ptr: [*c]u8, size: usize, n: usize, f: *anyopaque) usize {
    return fread(ptr, size, n, f);
}
fn cFseek(f: *anyopaque, off: c_long, whence: c_int) c_int {
    return fseek(f, off, whence);
}
fn cFtell(f: *anyopaque) c_long {
    return ftell(f);
}

pub var g_disk_hits: u64 = 0;
pub var g_disk_lookups: u64 = 0;
pub var g_disk_puts: u64 = 0;
pub var g_disk_flush_ok: u64 = 0;
pub var g_disk_ns_open: u64 = 0; // A3 取证：open（含 8 MB blob + 整份 CRC + 建索引）净耗时
pub var g_disk_ns_hit: u64 = 0; // A3 取证：lookup + atlas.addGray 净耗时
pub var g_disk_flush_fail: u64 = 0;
var g_disk_reg: [8]*glyphcache.Cache = undefined;
var g_disk_reg_n: usize = 0;
var g_disk_any: bool = false;

var g_disk_dir: [512]u8 = undefined;
var g_disk_dir_len: usize = 0;
var g_disk_dir_done: bool = false;

// ---- 字体指纹记忆化：字节哈希与字号无关，一个进程里同一族只算一次 ----
// 键取「面名的 UTF-16 字节」；将来若引入 bold/italic，必须把 weight/style 拼进键。
const FH_MAX = 8;
var g_fh_bytes: [FH_MAX][96]u8 = undefined;
var g_fh_len: [FH_MAX]usize = @splat(0);
var g_fh_hash: [FH_MAX]u64 = @splat(0);
var g_fh_n: usize = 0;
pub var g_disk_ns_hash: u64 = 0; // A3 取证：GetFontData+Wyhash 的净耗时
pub var g_disk_hash_calls: u64 = 0;

fn baseHashCached(dc: HDC, font: HFONT, name: [:0]const u16) ?u64 {
    const nb = std.mem.sliceAsBytes(name);
    if (nb.len == 0 or nb.len > 96) return null;
    var i: usize = 0;
    while (i < g_fh_n) : (i += 1) {
        if (g_fh_len[i] == nb.len and std.mem.eql(u8, g_fh_bytes[i][0..nb.len], nb)) return g_fh_hash[i];
    }
    const t0 = qpcNs();
    const h = font_id.ofSystemFont(dc, font) catch return null;
    g_disk_ns_hash += qpcNs() - t0;
    g_disk_hash_calls += 1;
    if (g_fh_n < FH_MAX) {
        @memcpy(g_fh_bytes[g_fh_n][0..nb.len], nb);
        g_fh_len[g_fh_n] = nb.len;
        g_fh_hash[g_fh_n] = h;
        g_fh_n += 1;
    }
    return h;
}

/// %LOCALAPPDATA%\fun\glyphcache（算一次；建目录用 UTF-16 走 CreateDirectoryW）
fn diskDir() []const u8 {
    if (g_disk_dir_done) return g_disk_dir[0..g_disk_dir_len];
    g_disk_dir_done = true;
    var wb: [500]u16 = undefined;
    const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"), &wb, wb.len);
    if (n == 0 or n >= wb.len) {
        std.debug.print("[glyphcache] reject=no-localappdata\n", .{});
        return g_disk_dir[0..0];
    }
    const cnt = std.unicode.utf16LeToUtf8(g_disk_dir[0..], wb[0..n]) catch {
        std.debug.print("[glyphcache] reject=dir-utf8\n", .{});
        return g_disk_dir[0..0];
    };
    const tail = "\\fun\\glyphcache";
    if (cnt + tail.len >= g_disk_dir.len) return g_disk_dir[0..0];
    @memcpy(g_disk_dir[cnt..][0..tail.len], tail);
    g_disk_dir_len = cnt + tail.len;
    // 建目录：CreateDirectoryW(全路径) 两级都建（已存在返回 0 + ERROR_ALREADY_EXISTS，当成功）
    var wpath: [520]u16 = undefined;
    const wn = std.unicode.utf8ToUtf16Le(&wpath, g_disk_dir[0..g_disk_dir_len]) catch 0;
    if (wn > 0) {
        wpath[wn] = 0;
        // 先建 <local>\fun
        var cut: usize = 0;
        var k: usize = 0;
        while (k < wn) : (k += 1) {
            if (wpath[k] == '\\') cut = k;
        }
        if (cut > 3) {
            wpath[cut] = 0;
            _ = CreateDirectoryW(@ptrCast(&wpath), null);
            wpath[cut] = '\\';
        }
        _ = CreateDirectoryW(@ptrCast(&wpath), null);
    }
    return g_disk_dir[0..g_disk_dir_len];
}

/// 盘上那份文件为什么没被采用（open 期是整份校验：坏一条就整份作废）。
/// 文件不存在 = 冷启动正常，返回 null（不打日志）。
fn rejectReason(path: []const u8, size_out: *u64) ?[]const u8 {
    size_out.* = 0;
    var pz: [600:0]u8 = undefined;
    if (path.len >= pz.len) return null;
    @memcpy(pz[0..path.len], path);
    pz[path.len] = 0;
    const f = cFopen(pz[0..path.len :0], "rb") orelse return null;
    defer _ = cFclose(f);
    _ = cFseek(f, 0, SEEK_END);
    const sz = cFtell(f);
    if (sz < 0) return "stat";
    size_out.* = @intCast(sz);
    _ = cFseek(f, 0, SEEK_SET);
    var h: [6]u8 = undefined;
    const n = cFread(&h, 1, 6, f);
    if (n < 6) return "short";
    if (!std.mem.eql(u8, h[0..4], glyphcache.magic)) return "magic";
    const want_lo: u8 = @intCast(glyphcache.version & 0xFF);
    const want_hi: u8 = @intCast(glyphcache.version >> 8);
    if (h[4] != want_lo or h[5] != want_hi) return "version";
    return "crc-or-structure";
}

/// 这个 face 的缓存文件路径：<dir>\g<hash:016x>_f<n>_p<px>_s<ss>_w<weight>_y<gamma>.bin
fn diskPath(buf: []u8, dir: []const u8, par: glyphcache.Params, face: u8) ?[]const u8 {
    const p = std.fmt.bufPrint(buf, "{s}\\g{x:0>16}_f{d}_p{d}_s{d}_w{d}_y{d}.bin", .{
        dir, par.font_hash, face, par.px, par.ss, par.weight, par.gamma,
    }) catch return null;
    return p;
}

/// 首帧后调一次：把所有已开的缓存落盘（失败只打一行，绝不抛）
/// 刷一个缓存（含失败分级打印）。没协商过键 = 没数据 = 不算失败。
fn flushOne(c: *glyphcache.Cache) bool {
    if (!c.have_params) return true;
    if (c.crc_rejects > 0) std.debug.print("[glyphcache] reject=crc n={d}\n", .{c.crc_rejects});
    if (c.flush()) return true;
    std.debug.print("[glyphcache] reject=write-fail\n", .{});
    return false;
}

/// 从全局表里摘掉一个指针（**必须在 destroy 之前调**）。
/// 这张表只放活着的 Cache；谁销毁谁摘链，否则下一次遍历就是 use-after-free。
fn diskUnregister(c: *glyphcache.Cache) void {
    var i: usize = 0;
    while (i < g_disk_reg_n) : (i += 1) {
        if (g_disk_reg[i] == c) {
            g_disk_reg_n -= 1;
            g_disk_reg[i] = g_disk_reg[g_disk_reg_n];
            return;
        }
    }
}

pub fn flushAllDisks() bool {
    if (g_disk_reg_n == 0) return true;
    var ok = true;
    var done: u64 = 0;
    var skip: u64 = 0;
    var i: usize = 0;
    while (i < g_disk_reg_n) : (i += 1) {
        const c = g_disk_reg[i];
        if (!c.have_params) {
            skip += 1;
            continue;
        }
        if (flushOne(c)) {
            g_disk_flush_ok += 1;
            done += 1;
        } else {
            g_disk_flush_fail += 1;
            ok = false;
        }
    }
    std.debug.print("[glyphcache] flush ok={d} fail={d} skip={d} puts={d}\n", .{ done, g_disk_flush_fail, skip, g_disk_puts });
    return ok;
}

/// main 侧判断"现在值不值得落盘"
pub fn diskPuts() u64 {
    return g_disk_puts;
}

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

extern "kernel32" fn CreateDirectoryW(lpPathName: [*:0]const u16, lpSecurityAttributes: ?*anyopaque) callconv(.winapi) i32;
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

// ---- 为什么没有走 GGO_GLYPH_INDEX（CJK-4，2026-12-23 实测撤回）----
//
// 曾经按 MSDN 的标准姿势改过：GetGlyphIndicesW 拿 glyph index，再配 GGO_GLYPH_INDEX
// 交给 GetGlyphOutlineW（因为 uChar 是按 dc 的 charset 解释的字符码，不是 Unicode 码点）。
// 结果实测**更糟**：清空字形缓存后，所有字形（连工具栏的 ← 都算）一律
// GlyphOutlineFailed，`[paint] shapes=0 glyphs=769`，整页空白；而撤回后同一份页面正常。
// 也就是说这台机器上 GGO_GRAY8_BITMAP 与 GGO_GLYPH_INDEX 组合取不到轮廓。
// 中文能不能显示的真因在 glyphFor：主字体取不到墨迹时必须落回退链（见那里的注释）。

// ---- 图集 ----------------------------------------------------------------

// ---- T24-0 取证：字形缓存命中账 -----------------------------------------
//
// 为什么记在模块层而不是 TextSystem 里：正文用的是 host 按「字体族 / 字号 / 粗细」
// 现建的 TextSystem（`host.zig` 的 FontEntry），不是 main 里那两只（14 / 16 px）。
// 按实例记只会统计到工具栏，正文一个字节都不算 —— 这正是"仪表量错了对象"的经典坑。
pub var atlas_hit: u64 = 0;
pub var atlas_miss: u64 = 0;
pub var atlas_disk: u64 = 0;

/// T28-A 取证：整条回退链都取不到墨迹、被静默当空白画掉的码点。
/// 只在最终出口计（cellFor 里回退链走完 rect 仍为 null）——单个 face 没有某字是
/// 正常的，回退链还会救；救不回来才是「这个字真的消失了」。
pub var g_blank_final: u64 = 0;
pub var g_blank_cps: [48]u32 = undefined;
pub var g_blank_cp_n: usize = 0;
pub var g_blank_more: u64 = 0;

/// 真空白类（空格/换行/制表/各种空格/零宽）本来就没墨迹，不能算缺字，
/// 否则每页都会被几百个空格淹没，真缺的字反而看不见。
fn isBlankCp(cp: u32) bool {
    return switch (cp) {
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x200B,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => true,
        0x2000...0x200A => true,
        else => false,
    };
}

fn noteBlankCp(cp: u32) void {
    if (isBlankCp(cp)) return;
    g_blank_final += 1;
    var i: usize = 0;
    while (i < g_blank_cp_n) : (i += 1) {
        if (g_blank_cps[i] == cp) return;
    }
    if (g_blank_cp_n < g_blank_cps.len) {
        g_blank_cps[g_blank_cp_n] = cp;
        g_blank_cp_n += 1;
    } else g_blank_more += 1;
}

pub fn printBlankStats() void {
    std.debug.print("[glyphblank] blank={d} distinct={d} more={d}", .{
        g_blank_final, g_blank_cp_n, g_blank_more,
    });
    var i: usize = 0;
    while (i < g_blank_cp_n) : (i += 1) {
        if (i == 0) std.debug.print(" cps=", .{});
        std.debug.print("U+{X}", .{g_blank_cps[i]});
        const last = i + 1 == g_blank_cp_n;
        if (!last) std.debug.print(",", .{});
    }
    std.debug.print("\n", .{});
}

pub fn resetAtlasStats() void {
    atlas_hit = 0;
    atlas_miss = 0;
    atlas_disk = 0;
    g_blank_final = 0;
    g_blank_cp_n = 0;
    g_blank_more = 0;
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
/// T24-V1：本次 paint 的字形盒子与裁剪区求交结果
/// p_tot = 真的发出去的字形四边形数；p_vis = 与裁剪区相交；p_clipd = 被裁掉
pub var p_vis: u64 = 0;
pub var p_tot: u64 = 0;
pub var p_clipd: u64 = 0;
pub fn resetPaintVis() void {
    p_vis = 0;
    p_tot = 0;
    p_clipd = 0;
}
/// 光栅账：distinct = 本进程首次光栅的码点；repeat = 同一码点第二次光栅；
/// full = 图集装不下（AtlasFull）。判据：repeat+full > 20% 先修缓存策略，否则才谈降单字成本。
pub var g_ras_n: usize = 0;
pub var g_ras_repeat: usize = 0;
pub var g_ras_full: usize = 0;
/// 主字体分支取字形失败的次数（含 AtlasFull / 轮廓失败）。以前这里是 `catch cell.g`
/// 静默吞，图集满和轮廓异常都只表现为「字凭空消失」，日志里一点痕迹都没有。
pub var g_glyph_fail: usize = 0;
pub var adv_hit: u64 = 0; // advs 命中（P0-A）
// ---- measure 四层分层（FUN_STATS=1 才记；单位 ns，qpcNs 已除频率）----
pub var m_ns_decode: u64 = 0;
pub var m_ns_hit: u64 = 0;
pub var m_ns_miss: u64 = 0;
pub var m_ns_extent: u64 = 0;
pub var m_ns_other: u64 = 0;
var g_stats: ?bool = null;
pub fn statsOn() bool {
    if (g_stats) |v| return v;
    const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_STATS");
    var buf: [8]u16 = undefined;
    const n = GetEnvironmentVariableW(name, &buf, buf.len);
    const on = n > 0 and buf[0] != 0x30;
    g_stats = on;
    return on;
}

// ---- advance 分布：CJK 全角是否等宽，决定能不能按等价类归约 ----
var adv_vals: [64]f32 = undefined;
var adv_cnts: [64]u32 = undefined;
var adv_nv: usize = 0;
fn advHisto(w: f32) void {
    var i: usize = 0;
    while (i < adv_nv) : (i += 1) {
        const d = adv_vals[i] - w;
        if (d < 0.01 and d > -0.01) {
            adv_cnts[i] += 1;
            return;
        }
    }
    if (adv_nv < adv_vals.len) {
        adv_vals[adv_nv] = w;
        adv_cnts[adv_nv] = 1;
        adv_nv += 1;
    }
}

pub fn printAdvDist() void {
    // fix5：adv_nv==0（首帧还没量过任何字）时下面的 idx[] 还没初始化，
    // idx[0] 是栈上垃圾 → adv_vals[垃圾] 越界读 → ReleaseFast 静默崩。必须先挡。
    if (adv_nv == 0) {
        std.debug.print("[adv] cps=0 distinct_adv=0 top=n/a covers 0/0=0.00%\n", .{});
        return;
    }
    // 按占比排序：决定「CJK 全角等宽」这条归约能不能成立
    var idx: [64]usize = undefined;
    var m: usize = 0;
    while (m < adv_nv) : (m += 1) idx[m] = m;
    var a: usize = 1;
    while (a < adv_nv) : (a += 1) {
        const k = idx[a];
        var b = a;
        while (b > 0 and adv_cnts[idx[b - 1]] < adv_cnts[k]) : (b -= 1) idx[b] = idx[b - 1];
        idx[b] = k;
    }
    var total: u32 = 0;
    for (adv_cnts[0..adv_nv]) |c| total += c;
    const top_pct: f64 = if (total == 0 or adv_nv == 0) 0 else @as(f64, @floatFromInt(adv_cnts[idx[0]])) * 100.0 / @as(f64, @floatFromInt(total));
    std.debug.print("[adv] cps={d} distinct_adv={d} top={d:.2}px covers {d}/{d}={d:.2}%", .{ total, adv_nv, adv_vals[idx[0]], adv_cnts[idx[0]], total, top_pct });
    var k: usize = 0;
    while (k < adv_nv and k < 10) : (k += 1) {
        const pct: f64 = if (total == 0) 0 else @as(f64, @floatFromInt(adv_cnts[idx[k]])) * 100.0 / @as(f64, @floatFromInt(total));
        std.debug.print(" | {d:.2}px x{d} {d:.2}%", .{ adv_vals[idx[k]], adv_cnts[idx[k]], pct });
    }
    std.debug.print("\n", .{});
    // T24-P0-A2 自证：bulk 填了多少、失败多少、前 5 个失败码点
    std.debug.print("[adv] bulk n={d} fail={d} calls={d}", .{ g_bulk_n, g_bulk_fail, g_bulk_calls });
    var fi: usize = 0;
    while (fi < g_bulk_fail_cnt) : (fi += 1) {
        std.debug.print(" fail_cp=U+{X}", .{g_bulk_fails[fi]});
    }
    std.debug.print("\n", .{});
}

pub fn printMeasureSplit(host_ns: u64, host_calls: u64) void {
    // T24-P1-2：窗口 = measure() 自己。known/prewarm 是它的子项，other 是同一窗口内的残差。
    // host 那份（cbTextWidth 外层）单独打出来对账：host < all 说明有 measure 不经宿主回调。
    const known = m_ns_decode + m_ns_hit + m_ns_miss;
    const seg = known + m_ns_prewarm;
    const other: u64 = if (m_ns_all > seg) m_ns_all - seg else 0;
    const sum = seg + other;
    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} prewarm={d} other={d} known={d} sum={d} all={d} host={d} gap={d:.2}% calls={d}/{d}\n", .{
        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, m_ns_prewarm, other, known, sum, m_ns_all, host_ns,
        if (m_ns_all == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(m_ns_all))) * 100.0 / @as(f64, @floatFromInt(m_ns_all)),
        m_calls, host_calls,
    });
}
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
    // A3：磁盘字形缓存的本轮账（hits/lookups 是累计，冷热对照看这两个的增长）
    std.debug.print("[glyphcache] hits={d} lookups={d} puts={d} flush_ok={d} flush_fail={d} open_ns={d} hit_ns={d} hash_ns={d} hash_calls={d}\n", .{ g_disk_hits, g_disk_lookups, g_disk_puts, g_disk_flush_ok, g_disk_flush_fail, g_disk_ns_open, g_disk_ns_hit, g_disk_ns_hash, g_disk_hash_calls });
    if (statsOn()) {
        const per: u64 = if (g_nat_n == 0) 0 else (g_nat_ns / 1000) / g_nat_n;
        std.debug.print("[raster] native_n={d} per={d}us parse={d}us(q1={d} q2={d}) fill={d}us atlas={d}us total={d}us fb={d} outside={d}\n", .{
            g_nat_n, per, g_nat_parse_ns / 1000, g_nat_q1_ns / 1000, g_nat_q2_ns / 1000, g_nat_fill_ns / 1000, g_nat_atlas_ns / 1000, g_nat_ns / 1000, g_nat_fb, g_nat_out,
        });
        g_nat_q1_ns = 0;
        g_nat_q2_ns = 0;
        g_nat_parse_ns = 0;
        g_nat_fill_ns = 0;
        g_nat_atlas_ns = 0;
        g_nat_n = 0;
        g_nat_ns = 0;
        g_nat_fb = 0;
        g_nat_out = 0;
    }
    // 打完清零：这行是「本次 paint 的账」，不是累计
    g_ras_n = 0;
    g_ras_repeat = 0;
    g_ras_full = 0;
}

/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）

var g_assert_measure: u8 = 0;
extern "kernel32" fn GetEnvironmentVariableW(lpName: [*:0]const u16, lpBuffer: [*]u16, nSize: u32) u32;

// ---- T24-P0-A2：bulk advance 预热 ----
extern "gdi32" fn GetTextExtentExPointW(dc: HDC, s: [*]const u16, n: i32, max_extent: i32, fit: ?*i32, dx: ?[*]i32, sz: *GdiSize) i32;
var g_pre_src: ?[]const u8 = null;
/// T18：setPrewarmSource 的入参是**借用**的（调用方 `defer alloc.free(p.html)`），
/// 直接存裸切片会留下悬空指针 —— 下一次 measure 的 prewarm 扫它 = 读已释放页（0xC0000005）。
/// 所以这里自己留一份拷贝，生命周期归本模块。
var g_pre_buf: std.ArrayListUnmanaged(u8) = .empty;
var g_pre_gen: u32 = 0;
pub var m_ns_prewarm: u64 = 0;
/// measure() 自己的外层窗口（所有分段都是它的子项），以及调用次数
pub var m_ns_all: u64 = 0;
pub var m_calls: u64 = 0;
var g_bulk_n: u64 = 0;
var g_bulk_fail: u64 = 0;
var g_bulk_calls: u64 = 0;
var g_bulk_fails: [5]u32 = .{ 0, 0, 0, 0, 0 };
var g_bulk_fail_cnt: usize = 0;
var g_prew_n: usize = 0;

/// 每次开页前把 html 交给这里：下一个 measure 会用同一次源做一次全量预热
pub fn setPrewarmSource(src: []const u8) void {
    const a = std.heap.page_allocator;
    g_pre_buf.clearRetainingCapacity();
    g_pre_buf.appendSlice(a, src) catch {
        g_pre_src = null; // 拷不下来就别预热，绝不拿着借用指针往下走
        g_pre_gen +%= 1;
        return;
    };
    g_pre_src = g_pre_buf.items;
    g_pre_gen +%= 1;
}

var g_adv_gdi: u8 = 0;
fn advGdi() bool { // FUN_ADV_GDI=1 → 回退到逐字 GetTextExtentPoint32W
    if (g_adv_gdi == 0) {
        const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_ADV_GDI");
        var buf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(name, &buf, buf.len);
        g_adv_gdi = if (n > 0 and buf[0] != '0') 1 else 2;
    }
    return g_adv_gdi == 1;
}

var g_adv_assert: u8 = 0;
fn advAssertOn() bool { // FUN_ADV_ASSERT=1 → bulk 与逐字对账
    if (g_adv_assert == 0) {
        const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_ADV_ASSERT");
        var buf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(name, &buf, buf.len);
        g_adv_assert = if (n > 0 and buf[0] != '0') 1 else 2;
    }
    return g_adv_assert == 1;
}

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
pub var g_nat_parse_ns: u64 = 0;
pub var g_nat_fill_ns: u64 = 0;
pub var g_nat_atlas_ns: u64 = 0;
pub var g_nat_q1_ns: u64 = 0;
pub var g_nat_q2_ns: u64 = 0;
var g_ab_n: u32 = 0;
var g_ab_dump: u32 = 0;
var g_tr_n: u32 = 0;

var g_nat_mode: u8 = 0; // 0 未知 / 1 native / 2 GDI
fn nativeOn() bool {
    if (g_nat_mode == 0) {
        // T24-P0-B 取证结论（2026-12-22）：GDI 的 GGO_NATIVE 单次调用实测 225us/字
        // （GGO_GRAY8 整条路才 245us/字），所以 native 现在**不是**默认路径。
        // 等换成自解析 TTF（stb_truetype）之后再翻默认，翻过来时 FUN_GLYPH_GDI=1 仍是一键回退。
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_GDI"), &wb, wb.len);
        var wb2: [8]u16 = undefined;
        const n2 = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_GLYPH_NATIVE"), &wb2, wb2.len);
        const force_gdi = n > 0 and wb[0] == '1';
        const want_native = n2 > 0 and wb2[0] != '0';
        g_nat_mode = if (want_native and !force_gdi) 1 else 2;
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
    if (buf.len >= need) return; // 当前有效长度够用
    if (cap.* >= need) return; // 容量够，长度交给 natSize
    const a = std.heap.page_allocator;
    var nc: usize = if (cap.* == 0) 256 else cap.*;
    while (nc < need) nc *= 2;
    const keep = buf.len;
    const nb = try a.realloc(buf.*, nc);
    buf.* = nb[0..keep]; // realloc 给的是整段容量，有效长度必须自己留
    cap.* = nc;
}

fn natSize(comptime T: type, buf: *[]T, n: usize) void {
    buf.* = buf.*.ptr[0..n];
}

/// 采样点 y = r*64 + 32，返回第一条采样点 >= y 的子行号（越界夹紧）
fn natRow(y: i32, rows: usize) usize {
    const t: i64 = @as(i64, y) - 32;
    var r: i64 = @divFloor(t, 64) + 1;
    if (r < 0) r = 0;
    if (r > @as(i64, @intCast(rows))) r = @as(i64, @intCast(rows));
    return @intCast(r);
}


pub const TextSystem = struct {
    alloc: std.mem.Allocator,
    face: dwrite.Face,
    atlas: *Atlas,
    dc: ?HDC = null,
    font: ?HFONT = null,
    /// 超采样倍数（4x 光栅 → 4x4 box 平均回逻辑像素）
    ss: u32 = 1,
    /// 预热代数：与 g_pre_gen 不等就说明是「新一页」，要再做一次 bulk 预热
    pre_gen: u32 = 0,
    /// 回退后端（建不出来的直接跳过，不影响主字体）
    fbs: [fallback_families.len]Fallback = undefined,
    fb_count: usize = 0,
    cache: std.AutoHashMapUnmanaged(u32, Cell) = .empty,
    /// T24-E：只存 advance 的度量缓存（cp -> 像素宽）。**不含位图**，
    /// 所以量宽度永远不会把字形光栅化。
    advs: std.AutoHashMapUnmanaged(u32, f32) = .empty,
    /// 查过但主字体 + 整条回退链都量不出宽度的码点（负结果缓存）。
    /// 没有这张表时，同样的 319 个生僻字每页都要把整条 dc 链重跑一遍：
    /// 实测 [adv] prewarm gdi=90,802~133,720 us（400 us/字，GDI 逐级 font-linking），
    /// 而 advs 里查不到就永远重来 —— 用户连看 16 个站，13 次都付了这 130 ms。
    adv_miss: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// T24-E：measure 期间 > 0 —— 此刻只准量、不准画（cellFor 会拿它自检）
    measuring: u32 = 0,
    rasterized: usize = 0,
    scr: NatScr = .{},
    /// A3：每 face 一份磁盘缓存（null = 没开/开失败）
    disks: [DISK_FACES]?*glyphcache.Cache = @splat(null),
    disk_par: [DISK_FACES]glyphcache.Params = @splat(glyphcache.Params{}),
    /// rasterize 把 box 平均之后的位图复制到这里，cellFor 拿去 put
    disk_bmp: []u8 = &.{},
    disk_bmp_cap: usize = 0,
    /// 逻辑像素大小取整后的值（进 Params.px；与 rasterize 用的一致）
    px_u16: u16 = 0,
    /// 每个 face 的面名（0 = 主字体，k+1 = fallback_families[k]），给指纹记忆化做键
    face_names: [DISK_FACES][:0]const u16 = @splat(&.{0}),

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

        self.face_names[0] = family;
        var nm: usize = 0;
        while (nm < self.fb_count) : (nm += 1) self.face_names[nm + 1] = fallback_families[nm];

        // A3：这里**不**预开磁盘缓存。每个缓存是一份 8 MB blob + 整份 CRC，
        // 预开会让它全压进 parse 段（实测 [phase] parse 101 → 254 ms）。改成首次用到才开。
        self.px_u16 = @intCast(@max(1, @as(i32, @intFromFloat(@round(px)))));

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
        // A3：先落盘再释放（契约 §6 R3）。**只刷自己这几个**，绝不遍历全局表，
        // 否则会碰到别的 TextSystem 已经 destroy 掉的 Cache（2026-12-22 退出 AV 的根因）。
        var dk: usize = 0;
        while (dk < DISK_FACES) : (dk += 1) {
            if (self.disks[dk]) |c| {
                _ = flushOne(c);
                diskUnregister(c); // 先摘链
                c.deinit();
                self.alloc.destroy(c); // 再销毁
            }
            self.disks[dk] = null;
        }
        if (self.disk_bmp.len > 0) self.alloc.free(self.disk_bmp);
        self.disk_bmp = &.{};
        self.disk_bmp_cap = 0;
        for (self.fbs[0..self.fb_count]) |fb| {
            _ = DeleteObject(fb.font);
            _ = DeleteDC(fb.dc);
        }
        if (self.font) |f| _ = DeleteObject(f);
        if (self.dc) |d| _ = DeleteDC(d);
        self.scr.deinit();
        self.cache.deinit(self.alloc);
        self.advs.deinit(self.alloc);
        self.adv_miss.deinit(self.alloc);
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
        if (nativeOn()) {
            if (self.rasterizeNative(dc, cp, &gm)) |res| {
                return res;
            } else |e| switch (e) {
                error.OutOfMemory => return e,
                error.AtlasFull => return e,
                else => g_nat_fb += 1, // 轮廓异常 → 落到 GDI 兜底
            }
        }
        const mat = Mat2{
            .m11 = .{ .fract = 0, .value = 1 },
            .m12 = .{ .fract = 0, .value = 0 },
            .m21 = .{ .fract = 0, .value = 0 },
            .m22 = .{ .fract = 0, .value = 1 },
        };
        // CJK-4：这里**不要**改成 GGO_GLYPH_INDEX + GetGlyphIndicesW。实测（2026-12-23，
        // 清空字形缓存后）那条路会让所有字形都返回 GlyphOutlineFailed（连工具栏的 ← 都挂），
        // 原本这条「uChar 直接传字符码」的调用反而是能画出中文的。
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

        // A3：先留一份位图给 cellFor 落盘（在 addGray 之前，尺寸与 out 完全一致）
        self.diskCapture(out, dw, dh);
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


    /// 一个真正的轮廓边（bitmap q8 空间，y 向下）
    fn natEdge(self: *TextSystem, a: PtQ8, b: PtQ8) !void {
        if (a.y == b.y) return; // 水平边不进 AET
        const s = &self.scr;
        const n = s.ed.len + 1;
        try natGrow(NatEdge, &s.ed, &s.ecap, n);
        natSize(NatEdge, &s.ed, n); // 边表长度必须自己加，不然永远写在下标 0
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
        s.ed[n - 1] = e;
    }

    /// 扫描线填充：先按起始子扫描行做计数排序，再逐行维护活动边表，非零环绕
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

    /// native 光栅：GGO_NATIVE 轮廓 → 4x4 子采样填充 → 图集
    fn rasterizeNative(self: *TextSystem, dc: HDC, cp: u32, gm: *GdiGlyphMetrics) !CachedGlyph {
        const _n0 = qpcNs();
        const mat = Mat2{
            .m11 = .{ .fract = 0, .value = 1 },
            .m12 = .{ .fract = 0, .value = 0 },
            .m21 = .{ .fract = 0, .value = 0 },
            .m22 = .{ .fract = 0, .value = 1 },
        };
        // 实测：GDI「先问大小」那次调用比自己填缓冲还贵（238us vs 93us/字），所以直接给足缓冲一次过，
        // 返回 GDI_ERROR 或超过缓冲再翻倍重试（正常字形 4KB 够）
        const s = &self.scr;
        var want: usize = 4096;
        var ok = false;
        var got: u32 = 0;
        var attempt: usize = 0;
        while (attempt < 3) : (attempt += 1) {
            try natGrow(u8, &s.nbuf, &s.ncap, want);
            natSize(u8, &s.nbuf, want);
            got = GetGlyphOutlineW(dc, cp, GGO_NATIVE, gm, @intCast(want), s.nbuf.ptr, &mat);
            if (got == GDI_ERROR) {
                want *= 2;
                continue;
            }
            if (@as(usize, got) > want) {
                want = @as(usize, got) * 2;
                continue;
            }
            ok = true;
            break;
        }
        const _q1 = qpcNs();
        g_nat_q1_ns += _q1 - _n0;
        if (!ok) return error.GlyphOutlineFailed;
        const need = got;
        const blank = CachedGlyph{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 };
        if (gm.black_box_x == 0 or gm.black_box_y == 0 or need == 0) return blank;

        const _q2 = qpcNs();
        g_nat_q2_ns += _q2 - _q1;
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
            const cx: i32 = fxToQ8(rdI16(buf.ptr, off + 10), rdU16(buf.ptr, off + 8)) - ox * Q;
            const cy: i32 = oy * Q - fxToQ8(rdI16(buf.ptr, off + 14), rdU16(buf.ptr, off + 12));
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
                            .x = fxToQ8(rdI16(buf.ptr, base + i * 8 + 2), rdU16(buf.ptr, base + i * 8)) - ox * Q,
                            .y = oy * Q - fxToQ8(rdI16(buf.ptr, base + i * 8 + 6), rdU16(buf.ptr, base + i * 8 + 4)),
                        };
                        try self.natEdge(cur, p);
                        cur = p;
                        npts += 1;
                    }
                } else if (wt == TT_PRIM_QSPLINE and cnt >= 2) {
                    // 二次 B 样条：中间点是控制点，相邻控制点中点是隐含的 on-curve 点
                    var i: usize = 0;
                    while (i + 1 < cnt) : (i += 1) {
                        const cpx = fxToQ8(rdI16(buf.ptr, base + i * 8 + 2), rdU16(buf.ptr, base + i * 8)) - ox * Q;
                        const cpy = oy * Q - fxToQ8(rdI16(buf.ptr, base + i * 8 + 6), rdU16(buf.ptr, base + i * 8 + 4));
                        var ex: i32 = 0;
                        var ey: i32 = 0;
                        if (i + 2 == cnt) {
                            ex = fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 2), rdU16(buf.ptr, base + (i + 1) * 8)) - ox * Q;
                            ey = oy * Q - fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 6), rdU16(buf.ptr, base + (i + 1) * 8 + 4));
                        } else {
                            const nx = fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 2), rdU16(buf.ptr, base + (i + 1) * 8)) - ox * Q;
                            const ny = oy * Q - fxToQ8(rdI16(buf.ptr, base + (i + 1) * 8 + 6), rdU16(buf.ptr, base + (i + 1) * 8 + 4));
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

        const _tp = qpcNs();
        g_nat_parse_ns += _tp - _n0;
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

        const px = try self.natFill(dw, dh);
        const _tf = qpcNs();
        g_nat_fill_ns += _tf - _tp;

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
            natAb(dc, cp, dw, dh, px);
        }

        const rect = self.atlas.addGray(dw, dh, px, dw) orelse {
            g_ras_full += 1;
            return error.AtlasFull;
        };
        g_nat_atlas_ns += qpcNs() - _tf;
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
    fn natAb(dc: HDC, cp: u32, dw: u32, dh: u32, mine: []const u8) void {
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
        if (traceOn() and g_ab_dump < 6) {
            g_ab_dump += 1;
            var line: [160]u8 = undefined;
            var ui: usize = 0;
            std.debug.print("[dump] ours cp=U+{X} {d}x{d}\n", .{ cp, w, h });
            while (ui < h) : (ui += 1) {
                var xi: usize = 0;
                var n: usize = 0;
                while (xi < w) : (xi += 1) {
                    const v = mine[ui * @as(usize, dw) + xi];
                    line[n] = if (v > 191) '#' else if (v > 127) '+' else if (v > 63) ':' else if (v > 0) '.' else ' ';
                    n += 1;
                }
                line[n] = 0;
                std.debug.print("[dump] {s}\n", .{line[0..n]});
            }
            std.debug.print("[dump] gdi  cp=U+{X} {d}x{d}\n", .{ cp, w, h });
            ui = 0;
            while (ui < h) : (ui += 1) {
                var xi: usize = 0;
                var n: usize = 0;
                while (xi < w) : (xi += 1) {
                    const off = ui * stride + xi;
                    const gv: u32 = if (off < tmp.len) @min(@as(u32, tmp[off]), 64) else 0;
                    const v: u32 = (gv * 255) / 64;
                    line[n] = if (v > 191) '#' else if (v > 127) '+' else if (v > 63) ':' else if (v > 0) '.' else ' ';
                    n += 1;
                }
                line[n] = 0;
                std.debug.print("[dump] {s}\n", .{line[0..n]});
            }
        }
        std.debug.print("[ab] cp=U+{X} {d}x{d} mean={d:.2}/255 max={d} px>16={d}/{d} shift={d} sad0={d} sadbest={d}\n", .{
            cp, w, h, mean, mx, over, npx, best_shift, sum, best_sad,
        });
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
        const st = statsOn();
        const _a0 = if (st) qpcNs() else 0;
        if (self.advs.get(cp)) |w| {
            adv_hit += 1;
            if (st) m_ns_hit += qpcNs() - _a0;
            advHisto(w);
            return w;
        }
        adv_miss += 1;
        var ext: u64 = 0;
        var w: f32 = 0;
        var ids: [1]u16 = .{0};
        const one: [1]u32 = .{cp};
        const _p0 = if (st) qpcNs() else 0;
        self.face.glyphIndices(one[0..], ids[0..]) catch {};
        if (ids[0] != 0) {
            var mets: [1]dwrite.GlyphMetrics = undefined;
            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};
            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();
        } else {
            adv_fb += 1;
            const _x0 = if (st) qpcNs() else 0;
            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，不出位图）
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
            if (st) ext = qpcNs() - _x0;
        }
        self.advs.put(self.alloc, cp, w) catch {};
        advHisto(w);
        if (st) {
            const _p1 = qpcNs();
            m_ns_extent += ext;
            m_ns_miss += _p1 - _p0;
        }
        return w;
    }


    // ---- A3：磁盘字形缓存 -------------------------------------------------
    //
    // 键 = (cp, px, ss, weight, gamma, font_hash) ；font_hash 高 8 位折 face_id。
    // 一个 face 一份文件（Params 是文件级失效键，不共用）。
    // 所有失败都软回落：open 不抛、查不到返回 null、写盘失败只让 flush 返 false。

    fn diskOpen(self: *TextSystem, face: usize) void {
        if (face >= DISK_FACES) return;
        if (self.disks[face] != null) return;
        const dir = diskDir();
        if (dir.len == 0) return;
        const dc: HDC = if (face == 0) (self.dc orelse return) else self.fbs[face - 1].dc;
        const font: HFONT = if (face == 0) (self.font orelse return) else self.fbs[face - 1].font;
        const base = baseHashCached(dc, font, self.face_names[face]) orelse {
            std.debug.print("[glyphcache] reject=no-font-bytes face={d}\n", .{face});
            return;
        };
        if (base == 0) {
            std.debug.print("[glyphcache] reject=zero-hash face={d}\n", .{face});
            return;
        }
        const par = glyphcache.Params{
            .font_hash = font_id.packFontHash(base, @intCast(face)),
            .px = self.px_u16,
            .weight = 400,
            .ss = @intCast(@min(self.ss, 255)),
            .gamma = 0,
        };
        var pbuf: [600]u8 = undefined;
        const path = diskPath(&pbuf, dir, par, @intCast(face)) orelse {
            std.debug.print("[glyphcache] reject=path-too-long face={d}\n", .{face});
            return;
        };
        const c = self.alloc.create(glyphcache.Cache) catch return;
        c.* = glyphcache.Cache.open(self.alloc, path);
        self.disks[face] = c;
        self.disk_par[face] = par;
        std.debug.print("[glyphcache] open face={d} px={d} hash={x:0>16} valid={} count={d} crc_rejects={d} path={s}\n", .{
            face, par.px, par.font_hash, c.valid, c.count, c.crc_rejects, path,
        });
        if (!c.valid) {
            var fsz: u64 = 0;
            if (rejectReason(path, &fsz)) |why| {
                std.debug.print("[glyphcache] reject={s} face={d} size={d}\n", .{ why, face, fsz });
            }
        }
        if (!c.valid and c.crc_rejects > 0) {
            std.debug.print("[glyphcache] reject=crc face={d} n={d}\n", .{ face, c.crc_rejects });
        }
        if (c.path_len != 0 and c.blob.len != 0) {
            g_disk_any = true;
            if (g_disk_reg_n < g_disk_reg.len) {
                g_disk_reg[g_disk_reg_n] = c;
                g_disk_reg_n += 1;
            }
        }
    }

    /// 首次用到这个 face 才 open（开成功/失败都记在 self.disks[face] 上，失败不重试）
    fn diskFace(self: *TextSystem, face: usize) ?*glyphcache.Cache {
        if (face >= DISK_FACES) return null;
        if (self.disks[face]) |c| return c;
        const t0 = qpcNs();
        self.diskOpen(face);
        g_disk_ns_open += qpcNs() - t0;
        return self.disks[face];
    }

    /// 查盘：命中就 atlas 上传并返回（契约 §4：命中路径仍要 addGray）
    fn diskTry(self: *TextSystem, cp: u32, face: usize) ?Cell {
        const c = self.diskFace(face) orelse return null;
        if (c.path_len == 0 or c.blob.len == 0) return null;
        const par = self.disk_par[face];
        g_disk_lookups += 1;
        const t0 = qpcNs();
        const cell = c.lookup(.{ .cp = cp, .params = par }) orelse {
            g_disk_ns_hit += qpcNs() - t0;
            return null;
        };
        const dw: u32 = cell.w;
        const dh: u32 = cell.h;
        const rect = self.atlas.addGray(dw, dh, cell.bitmap, dw) orelse {
            std.debug.print("[glyphcache] reject=atlas-full cp={d}\n", .{cp});
            return null;
        };
        g_disk_ns_hit += qpcNs() - t0;
        g_disk_hits += 1;
        return .{
            .g = .{
                .rect = rect,
                .w = @floatFromInt(cell.w),
                .h = @floatFromInt(cell.h),
                .bearing_x = cell.bearing_x,
                .bearing_y = cell.bearing_y,
            },
            .adv = cell.adv,
        };
    }

    /// 落盘一条（w/h==0 的空白字形不入盘，契约 §4）
    fn diskPut(self: *TextSystem, cp: u32, face: usize, cell: Cell) void {
        const c = self.diskFace(face) orelse return;
        if (c.path_len == 0 or c.blob.len == 0) return;
        const dw = cell.g.w;
        const dh = cell.g.h;
        if (dw <= 0 or dh <= 0) return;
        const w: u16 = @intFromFloat(@round(dw));
        const h: u16 = @intFromFloat(@round(dh));
        if (w == 0 or h == 0) return;
        const need: usize = @as(usize, w) * @as(usize, h);
        if (need > self.disk_bmp.len) return; // rasterize 没存下来（或尺寸对不上）
        c.put(.{ .cp = cp, .params = self.disk_par[face] }, .{
            .adv = cell.adv,
            .w = w,
            .h = h,
            .bearing_x = cell.g.bearing_x,
            .bearing_y = cell.g.bearing_y,
            .bitmap = self.disk_bmp[0..need],
        });
        g_disk_puts += 1;
    }

    /// rasterize 的产物（box 平均后的 dw*dh R8）复制到 self.disk_bmp
    fn diskCapture(self: *TextSystem, src: []const u8, dw: u32, dh: u32) void {
        const need: usize = @as(usize, dw) * @as(usize, dh);
        if (need == 0 or src.len < need) return;
        if (need > self.disk_bmp_cap) {
            if (need > self.disk_bmp_cap) {
                const nb = self.alloc.alloc(u8, need) catch return;
                if (self.disk_bmp.len > 0) self.alloc.free(self.disk_bmp);
                self.disk_bmp = nb;
                self.disk_bmp_cap = need;
            }
        }
        @memcpy(self.disk_bmp[0..need], src[0..need]);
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

        // A3：主 face 先查盘 —— 命中就完全跳过 GDI 光栅（paint 的大头）
        if (ids[0] != 0) {
            if (self.diskTry(cp, 0)) |c| {
                try self.cache.put(self.alloc, cp, c);
                return c;
            }
        }

        var cell: Cell = .{
            .g = .{ .rect = null, .w = 0, .h = 0, .bearing_x = 0, .bearing_y = 0 },
            .adv = 0,
        };

        if (ids[0] != 0 and self.dc != null) {
            // 主字体有这个字：宽度用 DWrite 的设计单位（浮点，中文混排不累积误差）
            var mets: [1]dwrite.GlyphMetrics = undefined;
            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};
            cell.adv = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();
            cell.g = self.rasterize(self.dc.?, cp) catch |e| blk: {
                // 主字体这条分支以前是 `catch cell.g`：图集满、轮廓异常全被吞成空白。
                // 现在至少留一笔账 + 首次打印，别再让「字消失」在日志里无声无息。
                g_glyph_fail += 1;
                if (g_glyph_fail == 1) {
                    std.debug.print("[glyph] 主字体取字形失败（{s}）cp=U+{X}：后续同类失败只计数不打印\n", .{ @errorName(e), cp });
                }
                break :blk cell.g;
            };
            if (cell.g.rect != null) self.diskPut(cp, 0, cell);
        }
        // CJK-3（2026-12-23 实测）：主字体没墨迹就**必须**落到回退链。
        // DWrite 的 glyphIndices 会报「主字体有这个字」，但 GDI 的 GetGlyphOutline 对 CJK
        // 可能一个轮廓都取不到（24px 的「中」就是），而以前这里是 if/else ——
        // 一旦走了主字体分支，失败也回不到 else，整行字就这么凭空消失。
        if (cell.g.rect == null) {
            // 沿回退链找第一个真能画出墨迹的
            for (self.fbs[0..self.fb_count], 0..) |fb, fk| {
                // A3：这条回退 face 的盘上有就直接用
                if (self.diskTry(cp, fk + 1)) |c| {
                    cell.g = c.g;
                    cell.adv = c.adv;
                    try self.cache.put(self.alloc, cp, cell);
                    return cell;
                }
                const g = self.rasterize(fb.dc, cp) catch continue;
                if (g.rect != null) {
                    cell.g = g;
                    cell.adv = self.extentAdv(fb.dc, cp);
                    self.diskPut(cp, fk + 1, cell);
                    break;
                }
            }
            if (cell.g.rect == null) {
                // T28-A：回退链走完还没墨迹 = 这个码点在本机所有 face 里都取不到轮廓，
                // 它会被当空白画掉（不是没提交绘制，是位图是空的）。记一笔。
                noteBlankCp(cp);
                cell.adv = self.extentAdv(self.dc orelse return cell, cp);
            }
        }

        try self.cache.put(self.alloc, cp, cell);
        return cell;
    }

    /// 一次 GetTextExtentExPointW 量一整串：lpnDx 差分得到每字 advance。
    /// adv[i] 写 0 表示「这个 dc 量不出来」（随后交给下一个回退字体）。
    /// 约束：nMaxExtent=0 + lpnFit=NULL = 不限制、全量算；串里不能有 NUL（cps 已在调用侧过滤控制符）。
    fn bulkAdvs(self: *TextSystem, dc: HDC, cps: []const u32, adv: []f32) void {
        const alloc = self.alloc;
        if (cps.len == 0 or adv.len != cps.len) return;
        const wbuf = alloc.alloc(u16, cps.len * 2) catch return;
        defer alloc.free(wbuf);
        const off = alloc.alloc(u32, cps.len) catch return;
        defer alloc.free(off);
        var wn: usize = 0;
        for (cps, 0..) |cp, k| {
            off[k] = @intCast(wn);
            if (cp <= 0xFFFF) {
                wbuf[wn] = @intCast(cp);
                wn += 1;
            } else {
                const v = cp - 0x10000;
                wbuf[wn] = @intCast(0xD800 + (v >> 10));
                wbuf[wn + 1] = @intCast(0xDC00 + (v & 0x3FF));
                wn += 2;
            }
        }
        if (wn == 0) return;
        const dxs = alloc.alloc(i32, wn) catch return;
        defer alloc.free(dxs);
        var sz = GdiSize{ .cx = 0, .cy = 0 };
        g_bulk_calls += 1;
        if (GetTextExtentExPointW(dc, wbuf.ptr, @intCast(wn), 0, null, dxs.ptr, &sz) == 0) {
            for (adv) |*a| a.* = 0;
            return;
        }
        for (cps, 0..) |_, k| {
            const o = off[k];
            const can_end: usize = if (cps[k] <= 0xFFFF) o else o + 1;
            if (can_end >= wn) {
                adv[k] = 0;
                continue;
            }
            const last = dxs[can_end];
            const prev: i32 = if (o == 0) 0 else dxs[o - 1];
            const d = last - prev;
            adv[k] = if (d > 0) @as(f32, @floatFromInt(d)) / @as(f32, @floatFromInt(self.ss)) else 0;
        }
    }

    /// 全页预热：把本次 html 里出现过的非 ASCII 码点一次性填进 advs。
    /// 主字体走 DWrite 批量；主字体没有的走回退链的批量 GDI。填不出来的留给逐字 miss 路径。
    fn prewarm(self: *TextSystem) void {
        const src = g_pre_src orelse return;
        if (advGdi()) return; // 回退开关：完全不预热 = 老的逐字路径
        const alloc = self.alloc;
        const _t0 = qpcNs();
        // 提前 return 时这几个还没赋值；从 _t0 起步，日志才不会是"开机至今"的假数
        var _t1: u64 = _t0;
        var _t2: u64 = _t0;
        var _t3: u64 = _t0;
        defer {
            std.debug.print("[adv] prewarm collect={d}us dwidx={d}us dwmet={d}us gdi={d}us n={d}\n", .{
                (@divTrunc(_t1 - _t0, 1000)), (@divTrunc(_t2 - _t1, 1000)), (@divTrunc(_t3 - _t2, 1000)), (@divTrunc(qpcNs() - _t3, 1000)), g_prew_n,
            });
        }
        // 一次预分配：page_allocator 上逐条 append，每次扩容都是一次 VirtualAlloc（mptr_set 老坑）
        const cap: usize = @min(src.len + 1, 65536);
        const cbuf = alloc.alloc(u32, cap) catch return;
        defer alloc.free(cbuf);
        var cn: usize = 0;
        var i: usize = 0;
        while (i < src.len) {
            if (src[i] < 0x80) {
                i += 1;
                continue;
            }
            const need: usize = std.unicode.utf8ByteSequenceLength(src[i]) catch {
                i += 1;
                continue;
            };
            if (i + need > src.len) break;
            const cp: u32 = std.unicode.utf8Decode(src[i .. i + need]) catch {
                i += need;
                continue;
            };
            i += need;
            if (cp < 0x20) continue;
            if (self.advs.contains(cp)) continue;
            if (self.adv_miss.contains(cp)) continue; // 负结果：整条链都量不出来，别再跑一遍
            if (cn >= cap) break;
            cbuf[cn] = cp;
            cn += 1;
        }
        // 去重：同一个字量一次就够（bulk 是按字符收费的）
        var cn2: usize = cn;
        if (cn2 > 1) {
            std.mem.sort(u32, cbuf[0..cn2], {}, std.sort.asc(u32));
            var w2: usize = 1;
            var r2: usize = 1;
            while (r2 < cn2) : (r2 += 1) {
                if (cbuf[r2] == cbuf[w2 - 1]) continue;
                cbuf[w2] = cbuf[r2];
                w2 += 1;
            }
            cn2 = w2;
        }
        const cs = cbuf[0..cn2];
        g_prew_n = cn2;
        _t1 = qpcNs();
        if (cn2 == 0) {
            // 全是已知无解的字（负结果缓存命中）：把后两段钉在 _t1，
            // 否则 defer 里算 _t2-_t1 会用初值 _t0 减出 18446744073709526us 这种下溢假数
            _t2 = _t1;
            _t3 = _t1;
            return;
        }
        const n = cn2;
        const ids = alloc.alloc(u16, n) catch return;
        defer alloc.free(ids);
        @memset(ids, 0);
        self.face.glyphIndices(cs, ids) catch {};
        _t2 = qpcNs();

        // 主字体有这个字：一次批量 glyphMetrics（设计单位 x scale，与 advOf 逐字同式）
        var mid: std.ArrayListUnmanaged(u16) = .empty;
        defer mid.deinit(alloc);
        var mcp: std.ArrayListUnmanaged(u32) = .empty;
        defer mcp.deinit(alloc);
        for (ids, 0..) |gid, k| {
            if (gid == 0) continue;
            mid.append(alloc, gid) catch continue;
            mcp.append(alloc, cs[k]) catch continue;
        }
        if (mid.items.len > 0) {
            const mets = alloc.alloc(dwrite.GlyphMetrics, mid.items.len) catch return;
            defer alloc.free(mets);
            self.face.glyphMetrics(mid.items, mets) catch return;
            for (mets, 0..) |mt, k| {
                const w = @as(f32, @floatFromInt(mt.advance_width)) * self.face.scale();
                if (w <= 0) continue;
                self.advs.put(alloc, mcp.items[k], w) catch continue;
                g_bulk_n += 1;
            }
        }

        _t3 = qpcNs();
        // 主字体没有的字：沿回退链批量量，回退字体也都画不出的最后问主 dc
        var rest: std.ArrayListUnmanaged(u32) = .empty;
        defer rest.deinit(alloc);
        for (ids, 0..) |gid, k| {
            if (gid == 0) rest.append(alloc, cs[k]) catch {};
        }
        if (rest.items.len == 0) return;
        var dcs: [8]HDC = undefined;
        var ndc: usize = 0;
        for (self.fbs[0..self.fb_count]) |fb| {
            if (ndc < dcs.len) {
                dcs[ndc] = fb.dc;
                ndc += 1;
            }
        }
        if (self.dc) |dc| {
            if (ndc < dcs.len) {
                dcs[ndc] = dc;
                ndc += 1;
            }
        }
        for (dcs[0..ndc]) |dc| {
            if (rest.items.len == 0) break;
            const adv = alloc.alloc(f32, rest.items.len) catch break;
            self.bulkAdvs(dc, rest.items, adv);
            var next: std.ArrayListUnmanaged(u32) = .empty;
            for (adv, 0..) |a, k| {
                if (a <= 0) {
                    next.append(alloc, rest.items[k]) catch {};
                    continue;
                }
                if (advAssertOn()) {
                    const one = self.extentAdv(dc, rest.items[k]);
                    if (@abs(one - a) > 0.01) {
                        std.debug.print("[adv] ASSERT bulk!=gdi cp=U+{X} bulk={d:.2} gdi={d:.2} n={d}\n", .{ rest.items[k], a, one, rest.items.len });
                        @panic("bulk advance 与逐字 GetTextExtentPoint32W 不一致");
                    }
                }
                self.advs.put(alloc, rest.items[k], a) catch {};
                g_bulk_n += 1;
            }
            alloc.free(adv);
            rest.deinit(alloc);
            rest = next;
        }
        for (rest.items) |cp| {
            g_bulk_fail += 1;
            self.adv_miss.put(alloc, cp, {}) catch {};
            if (g_bulk_fail_cnt < g_bulk_fails.len) {
                g_bulk_fails[g_bulk_fail_cnt] = cp;
                g_bulk_fail_cnt += 1;
            }
        }
    }

    /// 量一行文字的宽度（像素）
    pub fn measure(self: *TextSystem, text: []const u8) !f32 {
        // T24-P1-2：外层窗口就在这里，decode/hit/miss/prewarm 都是它的子项
        const _st_all = statsOn();
        const _m0 = if (_st_all) qpcNs() else 0;
        defer if (_st_all) {
            m_calls += 1;
            m_ns_all += qpcNs() - _m0;
        };
        // T24-E：这段里禁止出位图（cellFor 会自检并在 FUN_ASSERT_MEASURE=1 时 panic）
        self.measuring += 1;
        defer self.measuring -= 1;
        // T24-P0-A2：新一页的第一次 measure 先做一次全量 bulk 预热（只在有源时触发）
        if (self.pre_gen != g_pre_gen and g_pre_src != null) {
            self.pre_gen = g_pre_gen;
            if (statsOn()) {
                const _w0 = qpcNs();
                self.prewarm();
                m_ns_prewarm += qpcNs() - _w0;
            } else {
                self.prewarm();
            }
        }
        var cps: [1024]u32 = undefined;
        const st = statsOn();
        const _d0 = if (st) qpcNs() else 0;
        const n = decode(text, &cps);
        if (st) m_ns_decode += qpcNs() - _d0;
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
                // T24-V1：拿「真正要发的那个四边形」跟当前裁剪区求交，不按字符数×行数估
                {
                    const gx = @round(pen + c.g.bearing_x);
                    const gy = @round(baseline - c.g.bearing_y);
                    const box = drawlist.Rect{ .x = gx, .y = gy, .w = c.g.w, .h = c.g.h };
                    const crc = list.clipRect();
                    p_tot += 1;
                    if (crc.isEmpty() or box.intersect(crc).isEmpty()) {
                        p_clipd += 1;
                    } else {
                        p_vis += 1;
                    }
                }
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
