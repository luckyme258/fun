// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 图片管线（T16）：抓字节 → 解码即缩放 → 上传纹理 → LRU 缓存 → 贴图槽。
//!
//! 为什么单独一层：`load_image` 和 `import_css` 一样是**同步**回调，
//! litehtml 在解析 `<img>` / 背景图时当场就要句柄和固有尺寸。
//! 所以这一层必须自己带刹车，也得自己管缓存 —— 一条新闻页 20–50 张图，
//! 全都按原图解码成 BGRA，一张 4000×3000 就是 48 MB，三十张能把整机内存顶爆。
//!
//! 三层账，都留数字给探针读：
//!   1. **单页预算**（`Budget`，每页 reset）：张数 / 单张字节 / 单页总量 / 总时长
//!   2. **跨页缓存**（`Cache`）：按 URL 去重 + LRU，上限 `cache_bytes`（默认 64 MB）
//!   3. **解码即缩放**：纹理边长封顶 `max_side`（默认 1024），固有尺寸照原图报给布局
//!
//! 抓取与解码都可注入（`Fetcher`），探针用假的做离线对账，产品走 WinHTTP + WIC。

const std = @import("std");
const gfx = @import("gfx");
const net = @import("net");

const http = net.http;
const url_join = net.url_join;

/// 调试用：把 href 按 base 解成绝对地址（解不出返回空串）。
/// 只给日志用，不参与决策 —— 真正的解析在 `load` 里做一次就够。
pub fn resolve(buf: []u8, base: []const u8, href: []const u8) []const u8 {
    if (base.len == 0) return "";
    return url_join.join(buf, base, href) orelse "";
}
pub const Caps = struct {
    /// 单页最多几张（也是句柄上限、贴图槽预算）
    max_images: u32 = 24,
    max_image_bytes: usize = 3 << 20,
    max_total_bytes: usize = 12 << 20,
    timeout_ms: u32 = 2_500,
    budget_ms: u32 = 4_000,
    /// LRU 上限（按**上传纹理**的 BGRA 字节算，不是下载字节）
    cache_bytes: usize = 64 << 20,
    /// 纹理边长上限：解码时就按这个收边，省掉「大图解码再缩」的一整份内存
    max_side: u32 = 1024,
};

/// 为什么没加载。产品路径不打日志（低端机），但计数留在 Budget 里给探针读。
pub const Skip = enum {
    none,
    no_base,
    bad_url,
    bad_scheme,
    too_many,
    over_budget,
    cached_failed,
    image_too_big,
    total_too_big,
    fetch_failed,
    decode_failed,
    upload_failed,

    pub fn label(self: Skip) []const u8 {
        return switch (self) {
            .none => "none",
            .no_base => "no_base",
            .bad_url => "bad_url",
            .bad_scheme => "bad_scheme",
            .too_many => "too_many",
            .over_budget => "over_budget",
            .cached_failed => "cached_failed",
            .image_too_big => "image_too_big",
            .total_too_big => "total_too_big",
            .fetch_failed => "fetch_failed",
            .decode_failed => "decode_failed",
            .upload_failed => "upload_failed",
        };
    }
};

pub const Fetched = struct {
    body: []u8,
};

pub const GrabFn = *const fn (
    ctx: ?*anyopaque,
    alloc: std.mem.Allocator,
    url: []const u8,
    max_bytes: usize,
    timeout_ms: u32,
) anyerror!Fetched;

pub const Fetcher = struct {
    ctx: ?*anyopaque = null,
    grab: GrabFn = &grabWinHttp,
};

/// 一页的图片预算账本（`page.openTimed` 里 reset）
pub const Budget = struct {
    caps: Caps = .{},
    /// 真加载成功的张数 / 下载字节
    loaded: u32 = 0,
    bytes: usize = 0,
    skipped: u32 = 0,
    failed: u32 = 0,
    last_skip: Skip = .none,
    started_ms: i64 = 0,
    fetch_ms_total: i64 = 0,
    fetch_ms_max: i64 = 0,
    decode_ms_total: i64 = 0,
    /// 时源可换：单测塞假时钟，免得用 sleep 造超时
    clock: *const fn () i64 = &net.css.nowMs,

    pub fn reset(self: *Budget) void {
        self.loaded = 0;
        self.bytes = 0;
        self.skipped = 0;
        self.failed = 0;
        self.last_skip = .none;
        self.started_ms = self.clock();
        self.fetch_ms_total = 0;
        self.fetch_ms_max = 0;
        self.decode_ms_total = 0;
    }

    fn overBudget(self: *Budget, now: i64) bool {
        if (self.caps.budget_ms == 0) return true;
        // T28-C：预算按「为了图已经花掉多少毫秒」算，不按「页面打开后过了多久」。
        // 原来用 now - started_ms：必应搜索页 open->pixel 4.4 s、预算 4 s，于是绘制时
        // 每一张图都被判 over_budget —— logo 和所有缩略图全空（实测 11 次 SKIP 全是
        // 这一条）。fetch_ms_total 在每次抓取后累加，语义正是「图这条路已经付出多少
        // 时间」，这才是该封顶的量；页面自己慢不该牵连图片。
        // now 不再参与判定，但保留参数：抓取本身仍受 timeout_ms、max_images、
        // max_image_bytes、max_total_bytes 四道闸门约束。
        _ = now;
        return self.fetch_ms_total > @as(i64, @intCast(self.caps.budget_ms));
    }
};

pub const Entry = struct {
    url: []u8,
    image: gfx.image.Image,
    /// 原图尺寸（布局用的固有尺寸）；`image.width/height` 是纹理尺寸，可能更小
    natural_w: u32,
    natural_h: u32,
    /// 纹理占用字节（LRU 记账）
    tex_bytes: usize,
    last_used: u64 = 0,
    /// 帧内贴图槽（0 = 本帧还没分配，渲染层只认 1..max_textures-1）
    slot: u32 = 0,
    /// 在哪个帧被分配过槽位 / 被画过（用来挡住「本帧正在用却被淘汰」）
    pin_frame: u64 = 0,
};

pub const Cache = struct {
    alloc: std.mem.Allocator,
    device: *gfx.dx.Device,
    map: std.StringHashMapUnmanaged(*Entry) = .empty,
    list: std.ArrayListUnmanaged(*Entry) = .empty,
    /// 失败过的 URL：记住，别每帧重试（一条坏图不该让整页反复等超时）
    dead: std.StringHashMapUnmanaged(void) = .empty,
    caps: Caps = .{},
    tick: u64 = 0,
    frame_id: u64 = 0,
    bytes_live: usize = 0,
    decodes: u32 = 0,
    decode_failures: u32 = 0,
    evictions: u32 = 0,
    /// 累计上传的纹理字节（自证「解码即缩放」省了多少）
    decoded_bytes: usize = 0,

    pub fn init(alloc: std.mem.Allocator, device: *gfx.dx.Device) Cache {
        return .{ .alloc = alloc, .device = device };
    }

    pub fn deinit(self: *Cache) void {
        for (self.list.items) |e| {
            // 注意：entry.url 和 map 的 key 是**同一块内存**（insert 时一把 dupe 两处用），
            // 所以这里 free 它之后，map 的 key 绝对不能再 free 一遍 —— 那是双重释放，
            // 表现是退出时在 Allocator.free 里崩（probe_images 曾因此 exit=3）。
            self.alloc.free(e.url);
            e.image.deinit();
            self.alloc.destroy(e);
        }
        self.list.deinit(self.alloc);
        self.map.deinit(self.alloc);
        var dit = self.dead.keyIterator();
        while (dit.next()) |k| self.alloc.free(k.*);
        self.dead.deinit(self.alloc);
        self.bytes_live = 0;
    }

    pub fn count(self: *const Cache) usize {
        return self.list.items.len;
    }

    /// 每帧开头调一次：换帧号，上一帧的槽位绑定全部失效
    pub fn beginFrame(self: *Cache) void {
        self.frame_id += 1;
    }

    /// 本帧正在画这张图：钉住，淘汰时不许拆
    pub fn pin(self: *Cache, e: *Entry) void {
        e.pin_frame = self.frame_id;
    }

    fn touch(self: *Cache, e: *Entry) void {
        self.tick += 1;
        e.last_used = self.tick;
    }

    fn isDead(self: *const Cache, abs: []const u8) bool {
        return self.dead.contains(abs);
    }

    fn markDead(self: *Cache, abs: []const u8) void {
        if (self.dead.contains(abs)) return;
        const k = self.alloc.dupe(u8, abs) catch return;
        self.dead.put(self.alloc, k, {}) catch self.alloc.free(k);
    }

    fn dropAt(self: *Cache, idx: usize) void {
        const e = self.list.items[idx];
        _ = self.map.remove(e.url);
        self.alloc.free(e.url);
        self.bytes_live -= @min(self.bytes_live, e.tex_bytes);
        e.image.deinit();
        self.alloc.destroy(e);
        _ = self.list.orderedRemove(idx);
    }

    /// 超了上限就淘汰最久未用；**本帧被钉住的跳过**（正在画的东西不能当场拆掉）
    fn evictIfNeeded(self: *Cache) void {
        while (self.bytes_live > self.caps.cache_bytes and self.list.items.len > 1) {
            var victim: ?usize = null;
            var oldest: u64 = std.math.maxInt(u64);
            for (self.list.items, 0..) |e, i| {
                if (e.pin_frame == self.frame_id) continue;
                if (e.last_used <= oldest) {
                    oldest = e.last_used;
                    victim = i;
                }
            }
            const vi = victim orelse break; // 全被钉住：这帧放过，下一帧再说
            self.dropAt(vi);
            self.evictions += 1;
        }
    }

    fn insert(
        self: *Cache,
        abs: []const u8,
        img: gfx.image.Image,
        nw: u32,
        nh: u32,
    ) ?*Entry {
        const entry = self.alloc.create(Entry) catch return null;
        const key = self.alloc.dupe(u8, abs) catch {
            self.alloc.destroy(entry);
            return null;
        };
        self.tick += 1;
        entry.* = .{
            .url = key,
            .image = img,
            .natural_w = nw,
            .natural_h = nh,
            .tex_bytes = @as(usize, img.width) * @as(usize, img.height) * 4,
            .last_used = self.tick,
        };
        self.map.put(self.alloc, key, entry) catch {
            self.alloc.free(key);
            self.alloc.destroy(entry);
            return null;
        };
        self.list.append(self.alloc, entry) catch {
            _ = self.map.remove(key);
            self.alloc.free(key);
            self.alloc.destroy(entry);
            return null;
        };
        self.bytes_live += entry.tex_bytes;
        self.decoded_bytes += entry.tex_bytes;
        self.decodes += 1;
        self.evictIfNeeded();
        return entry;
    }

    /// 查（不抓）。纯查询用：布局阶段先看有没有，没有再说
    pub fn find(self: *Cache, abs: []const u8) ?*Entry {
        if (self.map.get(abs)) |e| {
            self.touch(e);
            return e;
        }
        return null;
    }
};

fn skipWith(b: *Budget, why: Skip) ?*Entry {
    b.skipped += 1;
    b.last_skip = why;
    if (why == .fetch_failed or why == .decode_failed or why == .upload_failed) b.failed += 1;
    return null;
}

fn isHttp(abs: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(abs, "http://") or
        std.ascii.startsWithIgnoreCase(abs, "https://");
}

/// 加载一张图（命中缓存直接返回）。`base_in` 是 litehtml 递回来的上级 base，
/// 内联 `<style>` 里它可能是空的 —— 那就用文档地址兜底。
pub fn load(
    alloc: std.mem.Allocator,
    cache: *Cache,
    b: *Budget,
    f: Fetcher,
    doc_url: []const u8,
    src: []const u8,
    base_in: []const u8,
) ?*Entry {
    const base = if (base_in.len > 0) base_in else doc_url;
    if (base.len == 0) return skipWith(b, .no_base);

    // 自带 scheme 但不是 http(s)（data: / about: / chrome-extension:）→ 直接挡
    if (url_join.hasScheme(src) and !isHttp(src)) return skipWith(b, .bad_scheme);
    var abs_buf: [1024]u8 = undefined;
    const abs = url_join.join(&abs_buf, base, src) orelse return skipWith(b, .bad_url);
    if (!isHttp(abs)) return skipWith(b, .bad_scheme);

    if (cache.find(abs)) |e| {
        b.last_skip = .none;
        return e;
    }
    if (cache.isDead(abs)) return skipWith(b, .cached_failed);

    if (b.loaded >= b.caps.max_images) return skipWith(b, .too_many);
    const t0 = b.clock();
    if (b.overBudget(t0)) return skipWith(b, .over_budget);

    const got = f.grab(f.ctx, alloc, abs, b.caps.max_image_bytes, b.caps.timeout_ms) catch |e| {
        cache.markDead(abs);
        return skipWith(b, if (e == error.BodyTooLarge) .image_too_big else .fetch_failed);
    };
    defer alloc.free(got.body);

    const dt = b.clock() - t0;
    b.fetch_ms_total += dt;
    if (dt > b.fetch_ms_max) b.fetch_ms_max = dt;

    if (got.body.len > b.caps.max_image_bytes) {
        cache.markDead(abs);
        return skipWith(b, .image_too_big);
    }
    if (b.bytes + got.body.len > b.caps.max_total_bytes) return skipWith(b, .total_too_big);

    const t1 = b.clock();
    // 解码 + 解码即缩放：纹理边长封顶 max_side，像素走 RGBA8（stb 的顺序，省一次倒通道）
    const dec = gfx.imgdec.decodeScaledRGBA8(got.body, cache.caps.max_side, cache.caps.max_side) catch {
        cache.decode_failures += 1;
        cache.markDead(abs);
        return skipWith(b, .decode_failed);
    };
    defer dec.deinit();
    b.decode_ms_total += b.clock() - t1;

    // 报给布局的固有尺寸是**原图**尺寸；纹理是缩过的（各自记，别混）
    const nat = gfx.imgdec.peekSize(got.body) catch
        gfx.imgdec.Size{ .width = dec.width, .height = dec.height };

    const img = gfx.image.Image.fromRgba(cache.device, dec.width, dec.height, dec.pixels) catch
        return skipWith(b, .upload_failed);
    const entry = cache.insert(abs, img, nat.width, nat.height) orelse {
        var tmp = img;
        tmp.deinit();
        return skipWith(b, .upload_failed);
    };

    b.loaded += 1;
    b.bytes += got.body.len;
    b.last_skip = .none;
    return entry;
}

/// 产品路径的抓取器：WinHTTP 同步 GET，只关心字节（解码器自己认格式）
fn grabWinHttp(
    ctx: ?*anyopaque,
    alloc: std.mem.Allocator,
    url: []const u8,
    max_bytes: usize,
    timeout_ms: u32,
) anyerror!Fetched {
    _ = ctx;
    var resp = try http.fetch(alloc, url, .{ .timeout_ms = timeout_ms, .max_bytes = max_bytes });
    errdefer resp.deinit();
    if (resp.status < 200 or resp.status > 299) return error.HttpStatus;
    const body = resp.bytes;
    alloc.free(resp.content_type);
    alloc.free(resp.charset);
    return .{ .body = body };
}

// ---------------------------------------------------------------------------
// 单测：假抓取器（图片字节来自 WIC 真解码的 PNG），不联网
// ---------------------------------------------------------------------------

var fake_now_value: i64 = 0;
fn fakeNow() i64 {
    return fake_now_value;
}

test "相对地址解析 + 缓存去重：同一 URL 只抓一次" {
    const alloc = std.testing.allocator;
    var cm = Cache.init(alloc, undefined);
    defer cm.deinit();
    var b = Budget{ .clock = &fakeNow };
    b.reset();

    // 只走「地址解析 + 缓存」这一段：抓取器必定失败，用来验证不会重复发请求
    const srv = struct {
        var hits: usize = 0;
        fn grab(ctx: ?*anyopaque, a: std.mem.Allocator, url: []const u8, mb: usize, tm: u32) anyerror!Fetched {
            _ = ctx;
            _ = a;
            _ = url;
            _ = mb;
            _ = tm;
            hits += 1;
            return error.Refused;
        }
    };
    const f = Fetcher{ .grab = &srv.grab };

    try std.testing.expect(null == load(alloc, &cm, &b, f, "https://a.test/p.html", "i.png", ""));
    try std.testing.expectEqual(Skip.fetch_failed, b.last_skip);
    try std.testing.expectEqual(@as(usize, 1), srv.hits);
    // 同一个坏地址第二次：走 dead 表，不再发请求
    try std.testing.expect(null == load(alloc, &cm, &b, f, "https://a.test/p.html", "i.png", ""));
    try std.testing.expectEqual(Skip.cached_failed, b.last_skip);
    try std.testing.expectEqual(@as(usize, 1), srv.hits);

    // 非 http scheme：一次都不许发
    try std.testing.expect(null == load(alloc, &cm, &b, f, "https://a.test/p.html", "data:image/png;base64,AA", ""));
    try std.testing.expectEqual(Skip.bad_scheme, b.last_skip);
    try std.testing.expectEqual(@as(usize, 1), srv.hits);

    // 没有文档地址：相对地址无从下手
    try std.testing.expect(null == load(alloc, &cm, &b, f, "", "i.png", ""));
    try std.testing.expectEqual(Skip.no_base, b.last_skip);
}

test "闸门：张数与总预算（都不发请求）" {
    const alloc = std.testing.allocator;
    var cm = Cache.init(alloc, undefined);
    defer cm.deinit();
    const srv = struct {
        var hits: usize = 0;
        fn grab(ctx: ?*anyopaque, a: std.mem.Allocator, url: []const u8, mb: usize, tm: u32) anyerror!Fetched {
            _ = ctx;
            _ = a;
            _ = url;
            _ = mb;
            _ = tm;
            hits += 1;
            return error.Refused;
        }
    };
    const f = Fetcher{ .grab = &srv.grab };

    var b = Budget{ .clock = &fakeNow, .caps = .{ .max_images = 1 } };
    fake_now_value = 0;
    b.reset();
    b.loaded = 1; // 假装已经加载过一张
    try std.testing.expect(null == load(alloc, &cm, &b, f, "https://a.test/p", "i.png", ""));
    try std.testing.expectEqual(Skip.too_many, b.last_skip);
    try std.testing.expectEqual(@as(usize, 0), srv.hits);

    var b2 = Budget{ .clock = &fakeNow, .caps = .{ .budget_ms = 100 } };
    fake_now_value = 0;
    b2.reset();
    fake_now_value = 500;
    try std.testing.expect(null == load(alloc, &cm, &b2, f, "https://a.test/p", "i.png", ""));
    try std.testing.expectEqual(Skip.over_budget, b2.last_skip);
    try std.testing.expectEqual(@as(usize, 0), srv.hits);
}
