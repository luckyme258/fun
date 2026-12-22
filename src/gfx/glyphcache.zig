// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T24-A3/A4：字形磁盘缓存（**纯逻辑**，不碰 GDI / DWrite / D3D，可 `zig test` 单跑）。
//!
//! 只做三件事：把「码点 → 位图 + 度量」存成文件、读回来、坏了不崩。
//! 光栅化、图集装箱、上 GPU 都不在这里；`text.zig` 接进来时只用四个业务函数 + 一个生命周期：
//!
//!     var cache = glyphcache.open(alloc, path);   // 读入内存 + 校验，失败就给空缓存
//!     const c = cache.lookup(.{ .cp = cp, .params = params }) orelse 去光栅化;
//!     cache.put(.{ .cp = cp, .params = params }, cell);
//!     cache.flush();                              // 整文件原子重写（tmp + MoveFileEx），返回 bool
//!     cache.deinit();                             // 只释放内存，不写盘
//!
//! ## 文件布局（全部小端）
//!
//! ```
//! 偏移 0   magic "FGLY"       4
//! 偏移 4   version u16        2
//! 偏移 6   entry_count u32    4
//! 偏移 10  font_hash u64      8
//! 偏移 18  px u16             2
//! 偏移 20  weight u16         2
//! 偏移 22  ss u8              1
//! 偏移 23  gamma u8           1
//! 偏移 24  hdr_crc u32        4   —— 覆盖偏移 0..24（整个头，含失效键）
//! ---------------------------- 28 字节定长头
//! 之后是 entry 首尾相接，每条 = 32 字节定长头 + 位图 w*h 字节：
//!   0  cp u32      4  adv  f32(位)  8  bearing_x f32(位)
//!   12 bearing_y   16 w u16         18 h u16
//!   20 flags u8    21..24 保留(0)   24 bitmap_len u32
//!   28 crc32 u32   —— 覆盖「entry 头 0..28 字节 + 位图字节」，不含 crc 自己
//! ```
//!
//! ## 为什么 entry 里有 CRC32（4 B × 540 ≈ 2 KB/页）
//!
//! 没有 CRC 时，位图里翻一个 bit 读出来是"结构合法、像素错"——落在字形缓存上
//! 就是某几个字长期糊掉，**重启不消失**，而且现场没有任何异常信号。
//! 这类错误会被磁盘固化，归因成本远高于这 2 KB。现在任何一处字节翻转都会让
//! 整份文件在 open 时被判死（或 lookup 时静默 miss），绝不进图集。
//!
//! ## 失效键是整体的，不做逐条混合
//!
//! `font_hash | px | weight | ss | gamma` 任一变化 → 整个文件作废重来。
//! 理由：同一文件里混两种 px 的字形，读回来之后没有任何字段能区分是哪一档，
//! 错一次就是全页面字号错乱（比慢得多），所以只允许"整文件一个键"。
//!
//! ## 坏了怎么办
//!
//! 长度自洽、magic、version、**文件头 CRC32**、键、条目自洽、**每条 CRC32**，任何一项不符 → 整文件丢弃，
//! `valid=false`，下一次 `flush()` 从头重写。**全程不抛错、不 assert、不崩**：
//! 缓存是纯加速品，命不中最多慢一点，崩掉是另一类 bug。
//!
//! 文件读写走 C 的 stdio：这个 Zig 版本把 `std.fs` 换成了要 Io 实例的新接口
//! （`std.fs.cwd()` 已不存在），为几个 fopen 去牵一整套 Io 不划算 —— 与
//! `src/shell/history.zig` 同一處理。

const std = @import("std");

// ---- C stdio（这版 Zig 没有 @cImport，见 history.zig 的说明）-----------------
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fclose(f: *anyopaque) c_int;
extern "c" fn fread(ptr: [*c]u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fwrite(ptr: [*c]const u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fseek(f: *anyopaque, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *anyopaque) c_long;
extern "c" fn remove(path: [*:0]const u8) c_int;

// ---- 原子替换（Windows）：写 *.tmp 再顶掉正式文件 -----------------------------
// 直接覆盖正式文件的话，"写一半断电"会留下一个长度够但内容半截的文件 —— 下次校验
// 能发现，但用户看到的是"缓存坏了"。改成 tmp + REPLACE_EXISTING，模型只有两种状态：
// 旧文件完好，或新文件完好。写了半截的只可能是 tmp，正式文件永远不会半截。
// 路径可能含中文（%LOCALAPPDATA%\fun 取决于用户名），所以走 W 版，不用 rename()。
extern "kernel32" fn MoveFileExW(
    existing: [*]const u16,
    new_path: [*]const u16,
    flags: u32,
) callconv(.winapi) i32;
const MOVEFILE_REPLACE_EXISTING: u32 = 0x1;
const MOVEFILE_WRITE_THROUGH: u32 = 0x8;

const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;

// ---- 常量（对外可见，文档和单测都引用这里，不允许另写一份数字）---------------

pub const magic = "FGLY";
/// 格式版本。v1/v2 没有 entry CRC，读到一律整文件丢弃（见 load 的 version 判断）。
/// v3 = **28 B 文件头（含 hdr_crc）** + 32 B entry（含 crc32）。
/// 注：v3 在出货前把文件头从 24 B 改成 28 B（加 hdr_crc），23 字节字段与 version 都没动；
/// 24 B 头的旧文件必然过不了 hdr_crc 校验，自动作废，不需要额外的版本迁移分支。
pub const version: u16 = 3;
/// 文件定长头字节数：4+2+4+8+2+2+1+1 + 4(hdr_crc)
pub const header_size: usize = 28;
/// 文件头被 hdr_crc 覆盖的前缀长度（magic..gamma，24 字节）
pub const header_crc_span: usize = 24;
/// 每条 entry 的定长头字节数：0..28 是被 CRC 覆盖的部分，28..32 是 crc32 自己
pub const entry_header_size: usize = 32;
/// 被 CRC32 覆盖的 entry 头前缀长度（cp..bitmap_len）
pub const entry_crc_span: usize = 28;
/// 整个文件上限 8 MB：超了就把内存里的内容整文件重写（不做增量压缩）
pub const max_file: usize = 8 << 20;
/// 单个字形位图上限（w*h），防坏数据把内存拉爆
pub const max_bitmap: u32 = 1 << 20;

// ---- 类型 --------------------------------------------------------------------

/// 失效键：整文件一个，任一字段变化 → 换文件/整文件作废。
pub const Params = struct {
    font_hash: u64 = 0,
    px: u16 = 0,
    weight: u16 = 400,
    ss: u8 = 1,
    gamma: u8 = 0,

    pub fn eql(a: Params, b: Params) bool {
        return a.font_hash == b.font_hash and
            a.px == b.px and
            a.weight == b.weight and
            a.ss == b.ss and
            a.gamma == b.gamma;
    }
};

/// 一次查询/写入的键：码点 + 本次会话的失效键
pub const Key = struct {
    cp: u32 = 0,
    params: Params = .{},
};

/// 一个字形：位图（R8 灰度，w*h 字节）+ 度量。图集矩形不落盘，是运行时的事。
pub const Cell = struct {
    adv: f32 = 0,
    w: u16 = 0,
    h: u16 = 0,
    bearing_x: f32 = 0,
    bearing_y: f32 = 0,
    bitmap: []const u8 = &.{},
};

/// 索引项：entry 在内存 blob 里的位置
const Ref = struct {
    off: u32,
    len: u32,
};

// ---- 缓存 --------------------------------------------------------------------

pub const Cache = struct {
    alloc: std.mem.Allocator,
    /// 0 结尾路径（C 接口要）；超过 buf 长度的路径直接当空处理
    path_z: [520:0]u8 = undefined,
    path_len: usize = 0,
    /// 同目录的临时文件 `<path>.tmp`：先写它，再 MoveFileEx 顶掉正式文件
    tmp_z: [528:0]u8 = undefined,
    tmp_len: usize = 0,

    /// 内存里的 entry 区（= 文件第 24 字节之后的部分），一次读入、不再增长
    blob: []u8 = &.{},
    blob_len: usize = 0,
    index: std.AutoHashMapUnmanaged(u32, Ref) = .empty,

    /// 本次会话的失效键；`have_params=false` 表示还没被 lookup/put 定下来
    params: Params = .{},
    have_params: bool = false,
    /// 文件头里的键（用于第一次 adopt 时判断能否沿用盘上的数据）
    file_params: ?Params = null,

    /// 物理 entry 条数（含被新条目覆盖的旧条目），用于文件头计数
    count: u32 = 0,
    /// 磁盘上已有的 entry 区字节数（仅作"有没有变化"的判断依据）
    disk_len: usize = 0,
    disk_count: u32 = 0,
    /// put 时因容量满而"整文件重来"的次数（1 号的计量口径要这个数）
    overflow_resets: u32 = 0,
    /// lookup 时 CRC 不符被拒的次数（静默 miss，但要有数可查）
    crc_rejects: u64 = 0,
    /// 盘上内容与 params 一致且校验通过；false 时 flush 会整文件重写
    valid: bool = false,

    /// 打开并校验。**不返回错误**：读不了/校验不过就给一个空缓存（valid=false）。
    pub fn open(alloc: std.mem.Allocator, path: []const u8) Cache {
        var self = Cache{ .alloc = alloc };
        if (path.len == 0 or path.len >= self.path_z.len) return self;
        @memcpy(self.path_z[0..path.len], path);
        self.path_z[path.len] = 0;
        self.path_len = path.len;
        // 同目录 tmp：`<path>.tmp`。放同目录是为了 MoveFileEx 不跨卷（跨卷不是原子替换）
        if (path.len + 4 < self.tmp_z.len) {
            @memcpy(self.tmp_z[0..path.len], path);
            @memcpy(self.tmp_z[path.len..][0..4], ".tmp");
            self.tmp_z[path.len + 4] = 0;
            self.tmp_len = path.len + 4;
        } else {
            self.tmp_len = 0;
        }
        // 一次要够 8 MB：后面 put 不再分配，也就没有"写一半 OOM"这种状态
        self.blob = alloc.alloc(u8, max_file) catch {
            self.blob = &.{};
            return self;
        };
        self.load();
        return self;
    }

    pub fn deinit(self: *Cache) void {
        self.index.deinit(self.alloc);
        if (self.blob.len > 0) self.alloc.free(self.blob);
        self.blob = &.{};
        self.blob_len = 0;
        self.count = 0;
    }

    /// 查一条。键与文件不符 → null（同时把整份内存数据作废，见 adopt）。
    /// CRC 不符 → **静默 miss**（只累加 `crc_rejects`），绝不返回坏位图、绝不抛错。
    pub fn lookup(self: *Cache, key: Key) ?Cell {
        self.adopt(key.params);
        const ref = self.index.get(key.cp) orelse return null;
        if (ref.off + entry_header_size + ref.len > self.blob_len) return null;
        const e = self.blob[ref.off..][0..entry_header_size];
        const stored = rd32(e[entry_crc_span..]);
        if (stored != crcOf(e[0..entry_crc_span], self.blob[ref.off + entry_header_size ..][0..ref.len])) {
            self.crc_rejects += 1;
            return null;
        }
        return .{
            .adv = f32Bits(rd32(e[4..])),
            .bearing_x = f32Bits(rd32(e[8..])),
            .bearing_y = f32Bits(rd32(e[12..])),
            .w = rd16(e[16..]),
            .h = rd16(e[18..]),
            .bitmap = self.blob[ref.off + entry_header_size ..][0..ref.len],
        };
    }

    /// 收一条。位图长度与 w*h 不符、超上限、内存满 → 直接不收（不报错）。
    pub fn put(self: *Cache, key: Key, cell: Cell) void {
        self.adopt(key.params);
        const w: u32 = cell.w;
        const h: u32 = cell.h;
        if (w == 0 or h == 0) return;
        const need64 = @as(u64, w) * @as(u64, h);
        if (need64 > max_bitmap) return;
        const need: u32 = @intCast(need64);
        if (cell.bitmap.len != need) return;

        const total = entry_header_size + @as(usize, need);
        // 满了：从这条开始整文件重来（先要正确，不做压缩/淘汰）。计数留给 1 号的探针。
        if (self.blob_len + total > self.blob.len) {
            self.overflow_resets += 1;
            self.reset();
        }
        if (self.blob_len + total > self.blob.len) return;

        const off: u32 = @intCast(self.blob_len);
        const e = self.blob[self.blob_len..][0..entry_header_size];
        wr32(e[0..], key.cp);
        wr32(e[4..], @bitCast(cell.adv));
        wr32(e[8..], @bitCast(cell.bearing_x));
        wr32(e[12..], @bitCast(cell.bearing_y));
        wr16(e[16..], cell.w);
        wr16(e[18..], cell.h);
        e[20] = 0; // flags：保留
        e[21] = 0;
        e[22] = 0;
        e[23] = 0;
        wr32(e[24..], need);
        @memcpy(self.blob[self.blob_len + entry_header_size ..][0..need], cell.bitmap);
        // CRC 覆盖 entry 头前缀 + 位图；自己这 4 字节不算在内
        wr32(e[entry_crc_span..], crcOf(e[0..entry_crc_span], self.blob[self.blob_len + entry_header_size ..][0..need]));

        self.blob_len += total;
        self.count += 1;
        // 同一码点重复 put：索引指向新条目，旧条目留在 blob 里（下次重写自然消失）
        self.index.put(self.alloc, key.cp, .{ .off = off, .len = need }) catch {
            // 索引放不下：本条不再可用，标记整份重来，绝不让它半吊子
            self.reset();
        };
    }

    /// 落盘：**原子替换**（写 `<path>.tmp` → `MoveFileEx(REPLACE_EXISTING)`）。
    ///
    /// 为什么不再用"原地追加 + 回写计数"：那条路径会在正式文件末尾留下半条记录，
    /// 断电/崩溃后模型看到的是"一半新一半旧"。追加省下的那点写放大量，换不来
    /// "文件永远不会半截"这条性质 —— 缓存可以慢，不能把用户目录写乱。
    /// 现在的状态机只有两种：旧文件完好，或新文件完好。
    ///
    /// 返回值是"落盘是否真的完成"：没有任何改动 → true；写了但没换成 → **false**。
    /// 不许静默吞掉失败 —— 否则调用方会以为写成功了，实际盘上还是旧内容。
    pub fn flush(self: *Cache) bool {
        if (!self.have_params) return false;
        if (self.path_len == 0 or self.tmp_len == 0) return false;
        // 没变化就不写：避免每次退出都重写 8 MB
        if (self.valid and self.blob_len == self.disk_len and self.count == self.disk_count) return true;
        return self.writeWhole();
    }

    // ---- 内部：键协商 / 读 / 校验 / 写 --------------------------------------

    /// 让本次会话的键生效。第一次调用时跟文件头比，不符就丢弃整份数据；
    /// 之后每次都必须与本次会话一致，不一致同样整份作废（不做逐条混合）。
    fn adopt(self: *Cache, p: Params) void {
        if (!self.have_params) {
            self.have_params = true;
            self.params = p;
            if (self.file_params) |fp| {
                if (!fp.eql(p)) self.reset();
            }
        } else if (!self.params.eql(p)) {
            // 会话中途换键：整个文件作废（不做逐条混合）
            self.reset();
            self.params = p;
        }
    }

    /// 丢掉内存里的一切，并要求下次 flush 整文件重写。键保持不变。
    fn reset(self: *Cache) void {
        self.index.clearRetainingCapacity();
        self.blob_len = 0;
        self.count = 0;
        self.disk_len = 0;
        self.disk_count = 0;
        self.valid = false;
        self.file_params = null;
    }

    fn load(self: *Cache) void {
        if (self.blob.len == 0) return;
        const f = fopen(self.path_z[0..self.path_len :0], "rb") orelse return;
        defer _ = fclose(f);

        if (fseek(f, 0, SEEK_END) != 0) return;
        const size_raw = ftell(f);
        if (size_raw < @as(c_long, header_size)) return;
        const size: usize = @intCast(size_raw);
        if (size > max_file + header_size) return; // 超上限：当坏文件
        if (fseek(f, 0, SEEK_SET) != 0) return;

        var hdr: [header_size]u8 = undefined;
        if (fread(&hdr, 1, header_size, f) != header_size) return;
        if (!std.mem.eql(u8, hdr[0..4], magic)) return;
        if (rd16(hdr[4..]) != version) return;
        // 文件头 CRC：翻到 magic/version/count 或失效键任一字节都在这里死掉。
        // 有它之后"结构合法但键被改"这种半死状态不存在了 —— 仪表只有一个读数：坏就整份丢。
        if (rd32(hdr[header_crc_span..]) != crcOf(hdr[0..header_crc_span], "")) return;

        const declare: u32 = rd32(hdr[6..]);
        const fp = Params{
            .font_hash = rd64(hdr[10..]),
            .px = rd16(hdr[18..]),
            .weight = rd16(hdr[20..]),
            .ss = hdr[22],
            .gamma = hdr[23],
        };

        const body = size - header_size;
        if (body > self.blob.len) return;
        if (body > 0 and fread(self.blob.ptr, 1, body, f) != body) return;

        // 逐条走一遍：任何一处不自洽就整文件作废（不保留半截）
        var off: usize = 0;
        var n: u32 = 0;
        while (off < body) {
            if (off + entry_header_size > body) return; // 定长头被截断
            const e = self.blob[off..][0..entry_header_size];
            const w: u32 = rd16(e[16..]);
            const h: u32 = rd16(e[18..]);
            const blen: u32 = rd32(e[24..]);
            if (w == 0 or h == 0) return;
            const need64 = @as(u64, w) * @as(u64, h);
            if (need64 > max_bitmap or blen != @as(u32, @intCast(need64))) return;
            if (off + entry_header_size + blen > body) return; // 位图被截断
            // CRC：头前缀 + 位图。翻一个 bit 都要在这里被抓住 —— 宁可整份丢掉重算，
            // 也不许把"结构合法、像素错"的字形喂给图集（那种错会随缓存落盘长期留存）。
            const stored = rd32(e[entry_crc_span..]);
            const bmp = self.blob[off + entry_header_size ..][0..blen];
            if (stored != crcOf(e[0..entry_crc_span], bmp)) return;
            off += entry_header_size + @as(usize, blen);
            n += 1;
            if (n > declare) return; // 比声明的多
        }
        if (off != body or n != declare) return; // 尾部有垃圾 / 条数不符

        // 全部通过：重建索引（同一码点保留最后一条）
        off = 0;
        while (off < body) {
            const e = self.blob[off..][0..entry_header_size];
            const cp = rd32(e[0..]);
            const blen = rd32(e[24..]);
            self.index.put(self.alloc, cp, .{ .off = @intCast(off), .len = blen }) catch {
                self.reset();
                return;
            };
            off += entry_header_size + @as(usize, blen);
        }
        self.blob_len = body;
        self.count = n;
        self.disk_len = body;
        self.disk_count = n;
        self.file_params = fp;
        self.valid = true;
    }

    /// 把「头 + 全部 entry」写成 `<path>.tmp`，再原子顶掉正式文件。
    /// 任何一步失败：清掉 tmp、`valid` 保持假、返回 false —— 正式文件一个字节都没动过。
    /// 把某个路径上的文件当成新缓存读一遍，逐条 lookup（lookup 内部会验 CRC）。
    /// 用来做"写完自检"：内容对不上就不许顶掉正式文件。
    fn verifyFileAt(self: *Cache, p: [:0]const u8) bool {
        var v = Cache.open(self.alloc, p);
        defer v.deinit();
        if (!v.valid or v.count != self.count) return false;
        var it = self.index.iterator();
        while (it.next()) |ent| {
            const got = v.lookup(.{ .cp = ent.key_ptr.*, .params = self.params }) orelse return false;
            if (got.bitmap.len != ent.value_ptr.len) return false;
        }
        return true;
    }

    fn writeWhole(self: *Cache) bool {
        if (self.path_len == 0 or self.tmp_len == 0) return false;
        const f = fopen(self.tmp_z[0..self.tmp_len :0], "wb") orelse return false;

        var hdr: [header_size]u8 = undefined;
        @memcpy(hdr[0..4], magic);
        wr16(hdr[4..], version);
        wr32(hdr[6..], self.count);
        wr64(hdr[10..], self.params.font_hash);
        wr16(hdr[18..], self.params.px);
        wr16(hdr[20..], self.params.weight);
        hdr[22] = self.params.ss;
        hdr[23] = self.params.gamma;
        wr32(hdr[header_crc_span..], crcOf(hdr[0..header_crc_span], ""));

        var ok = fwrite(&hdr, 1, header_size, f) == header_size;
        if (ok and self.blob_len > 0) ok = fwrite(self.blob.ptr, 1, self.blob_len, f) == self.blob_len;
        // 必须先关再换名：Windows 上打开着的文件换不了名
        if (fclose(f) != 0) ok = false;
        if (!ok) {
            _ = remove(self.tmp_z[0..self.tmp_len :0]);
            return false;
        }
        // 落盘自检：把 tmp 当成一个新文件重新 open，逐条 lookup 过 CRC，全过才敢顶掉正式文件。
        // MoveFileEx 只保证"换名原子"，不保证"内容正确"（写坏/驱动层损坏都在它视野之外）。
        if (!self.verifyFileAt(self.tmp_z[0..self.tmp_len :0])) {
            _ = remove(self.tmp_z[0..self.tmp_len :0]);
            return false;
        }
        if (!moveReplace(self.tmp_z[0..self.tmp_len :0], self.path_z[0..self.path_len :0])) {
            _ = remove(self.tmp_z[0..self.tmp_len :0]);
            return false;
        }

        self.disk_len = self.blob_len;
        self.disk_count = self.count;
        self.file_params = self.params;
        self.valid = true;
        return true;
    }
};

/// `<tmp>` 原子顶掉 `<dst>`（同目录）。路径走 UTF-16，含中文用户名也不炸。
fn moveReplace(tmp: [:0]const u8, dst: [:0]const u8) bool {
    var a: [528]u16 = undefined;
    var b: [528]u16 = undefined;
    const an = std.unicode.utf8ToUtf16Le(a[0 .. a.len - 1], tmp) catch return false;
    const bn = std.unicode.utf8ToUtf16Le(b[0 .. b.len - 1], dst) catch return false;
    a[an] = 0;
    b[bn] = 0;
    const flags: u32 = MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH;
    return MoveFileExW(&a, &b, flags) != 0;
}

// ---- 小工具（全部小端，越界一律由调用方先判）---------------------------------

fn rd16(b: []const u8) u16 {
    return @as(u16, b[0]) | (@as(u16, b[1]) << 8);
}
fn rd32(b: []const u8) u32 {
    return @as(u32, b[0]) | (@as(u32, b[1]) << 8) | (@as(u32, b[2]) << 16) | (@as(u32, b[3]) << 24);
}
fn rd64(b: []const u8) u64 {
    return @as(u64, rd32(b[0..4])) | (@as(u64, rd32(b[4..8])) << 32);
}
fn wr16(b: []u8, v: u16) void {
    b[0] = @intCast(v & 0xFF);
    b[1] = @intCast(v >> 8);
}
fn wr32(b: []u8, v: u32) void {
    b[0] = @intCast(v & 0xFF);
    b[1] = @intCast((v >> 8) & 0xFF);
    b[2] = @intCast((v >> 16) & 0xFF);
    b[3] = @intCast(v >> 24);
}
fn wr64(b: []u8, v: u64) void {
    wr32(b[0..4], @intCast(v & 0xFFFF_FFFF));
    wr32(b[4..8], @intCast(v >> 32));
}
fn wr32Buf(v: u32) [4]u8 {
    var b: [4]u8 = undefined;
    wr32(b[0..], v);
    return b;
}

/// entry 的 CRC32：头前缀（cp..bitmap_len）+ 位图字节，不含 crc 自己。
fn crcOf(head: []const u8, body: []const u8) u32 {
    var h = std.hash.Crc32.init();
    h.update(head);
    h.update(body);
    return h.final();
}
fn f32Bits(v: u32) f32 {
    return @bitCast(v);
}
