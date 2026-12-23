// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 外链 CSS 的抓取与硬限额。
//!
//! 为什么单独一层：`document_container::import_css` 是**同步**回调，litehtml 在
//! 解析 `<link>` / `@import` 时当场就要文本。所以这里必须自己带刹车 ——
//! 一个慢站、一张 20 MB 的样式表，不能让整页永远转圈，也不能把内存顶爆。
//!
//! 四道闸（顺序即检查顺序）：
//!   1. `max_sheets`    单页最多抓几张表（`@import` 也算，天然把递归深度压住）
//!   2. `budget_ms`     从第一张开始算的总预算，超了就一张都不再抓
//!   3. `max_sheet_bytes` 单张上限（抓的时候就限，不是抓完再判）
//!   4. `max_total_bytes` 单页总字节上限
//!
//! 抓取动作本身可注入（`Fetcher`）：探针用假抓取器做离线对账，
//! 产品路径用 WinHTTP。这样「限额逻辑」能有确定性单测，不必联网。

const std = @import("std");

const http = @import("http.zig");
const encoding = @import("encoding.zig");
const url_join = @import("url_join.zig");

extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GetEnvironmentVariableA(name: [*:0]const u8, b: [*]u8, n: u32) callconv(.winapi) u32;

/// 单调毫秒（开机起算）。用它而不是墙上时间：预算不该被校时跳变影响。
pub fn nowMs() i64 {
    return @intCast(GetTickCount64() & 0x7fff_ffff_ffff_ffff);
}

pub const Caps = struct {
    /// 单页最多收下几张表。这是**防呆硬顶**（挡住 `@import` 递归、垃圾页的上千条 <link>），
    /// 真正约束内存的是 `max_total_bytes`、约束时间的是 `budget_ms`。
    ///
    /// T19-B（2026-12-22）：8 → 128。原来那 8 是拍脑袋当"内存闸门"用的，结果
    /// 必应这种「一页 94 张样式表」的站只收前 8 张、静默丢 86 张 —— 不是慢，是**排版直接不对**。
    /// 现在张数只是防呆：真闸在字节（4 MB）与时间（12 s）上，94 张各 20 KB 的站能整页吃下。
    max_sheets: u32 = 128,
    /// 单张上限。T19-B 只动了张数与总量，单张一直留在 480 KB —— 结果现代站把样式
    /// 打进一个大 bundle，一超就被 BodyTooLarge 整张丢掉，页面直接裸奔。
    /// 2026-12-23 实测：news.qq.com 全页只有 **1 张** CSS，`static.css` = 798,367 B（780 KB），
    /// 480 KB 闸门把它砍了 → 用户看到的"页面显示不全 / 必应字体不对"就是这个。
    /// 480 KB → 2 MB。总量闸仍是 4 MB，所以**峰值内存账不变**（只是允许单张吃掉半个总额度）。
    max_sheet_bytes: usize = 2 << 20,
    /// T19-B：1.5 MB → 4 MB。文本进来后 litehtml 还要建规则对象，实测放大 3~4 倍，
    /// 4 MB 文本对应 ~15 MB 峰值，仍在 T10-C 的账里（见 docs/PERF-资源.md）。
    max_total_bytes: usize = 4 << 20,
    timeout_ms: u32 = 4_000,
    budget_ms: u32 = 12_000,
};

/// `FUN_CSS_CAP="<张数>,<总KB>"`：不改代码就能 A/B 限额（产品路径不设就用上面的默认）。
/// 只认两个十进制数；写错、越界一律**保留默认**，绝不因为环境变量打错就把闸门关掉。
pub fn capsFromEnv() Caps {
    var c = Caps{};
    var buf: [64]u8 = undefined;
    const n = GetEnvironmentVariableA("FUN_CSS_CAP", &buf, buf.len);
    if (n == 0 or n >= buf.len) return c;
    const s = std.mem.trim(u8, buf[0..n], " \t");
    const comma = std.mem.indexOfScalar(u8, s, ',') orelse return c;
    if (std.fmt.parseInt(u32, std.mem.trim(u8, s[0..comma], " \t"), 10)) |v| {
        if (v >= 1) c.max_sheets = v;
    } else |_| {}
    if (std.fmt.parseInt(usize, std.mem.trim(u8, s[comma + 1 ..], " \t"), 10)) |kb| {
        if (kb >= 64) c.max_total_bytes = kb << 10;
    } else |_| {}
    return c;
}

pub const Fetched = struct {
    body: []u8,
    /// HTTP 头里的 charset 标签（可空串），已小写
    charset: []u8,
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

/// 为什么没抓。产品路径不打日志（低端机），但计数留在 Budget 里给探针读。
pub const Skip = enum {
    none,
    no_base, // 文档没 URL、也没有 <base href>：相对路径无从下手
    bad_url, // 拼不出绝对地址
    bad_scheme, // 不是 http(s)（data: / file: / chrome-extension: 等）
    offline, // bench 离线档：网络被主动关掉，不是失败
    too_many,
    over_budget,
    sheet_too_big,
    total_too_big,
    fetch_failed,
    decode_failed,

    pub fn label(self: Skip) []const u8 {
        return switch (self) {
            .none => "none",
            .no_base => "no_base",
            .bad_url => "bad_url",
            .bad_scheme => "bad_scheme",
            .offline => "offline",
            .too_many => "too_many",
            .over_budget => "over_budget",
            .sheet_too_big => "sheet_too_big",
            .total_too_big => "total_too_big",
            .fetch_failed => "fetch_failed",
            .decode_failed => "decode_failed",
        };
    }
};

/// 一页的 CSS 预算账本。**每页 reset 一次**（page.openTimed 里做）。
pub const Budget = struct {
    caps: Caps = .{},
    /// 成功收下的表数
    sheets: u32 = 0,
    /// 成功收下的 UTF-8 字节数
    bytes: usize = 0,
    /// 被闸门挡下的次数
    skipped: u32 = 0,
    /// 抓取/解码真失败次数
    failed: u32 = 0,
    last_skip: Skip = .none,
    started_ms: i64 = 0,
    /// 累计与最慢一次抓取耗时（自证「是不是网络在拖」）
    fetch_ms_total: i64 = 0,
    fetch_ms_max: i64 = 0,
    /// 时源可换：单测塞假时钟，避免用 sleep 造超时
    clock: *const fn () i64 = &nowMs,

    pub fn reset(self: *Budget) void {
        const t = self.clock();
        self.sheets = 0;
        self.bytes = 0;
        self.skipped = 0;
        self.failed = 0;
        self.last_skip = .none;
        self.started_ms = t;
        self.fetch_ms_total = 0;
        self.fetch_ms_max = 0;
    }

    fn overBudget(self: *Budget, now: i64) bool {
        if (self.caps.budget_ms == 0) return true;
        return now - self.started_ms > @as(i64, @intCast(self.caps.budget_ms));
    }
};

pub const Output = struct {
    alloc: std.mem.Allocator,
    /// UTF-8 的 CSS 正文（不含结尾 NUL）
    css: []u8,
    /// 这张表自己的绝对地址 —— 回填给 litehtml 当 baseurl，
    /// 表里的 `url(...)` 与 `@import` 才会相对对
    base: []u8,

    pub fn deinit(self: *Output) void {
        self.alloc.free(self.css);
        self.alloc.free(self.base);
        self.* = undefined;
    }
};

fn skipWith(b: *Budget, why: Skip) ?Output {
    b.skipped += 1;
    b.last_skip = why;
    if (why == .fetch_failed or why == .decode_failed) b.failed += 1;
    return null;
}

fn isHttp(abs: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(abs, "http://") or
        std.ascii.startsWithIgnoreCase(abs, "https://");
}

/// 抓一张表。`base_in` 是 litehtml 递回来的上级 baseurl（`<link>` 时为空，
/// `@import` 时是父表的地址）；`doc_url` 是文档自身地址。
///
/// 返回 null = 被闸门挡下或失败，原因在 `b.last_skip`。
pub fn load(
    alloc: std.mem.Allocator,
    b: *Budget,
    f: Fetcher,
    doc_url: []const u8,
    href: []const u8,
    base_in: []const u8,
) !?Output {
    const base = if (base_in.len > 0) base_in else doc_url;
    if (base.len == 0) return skipWith(b, .no_base);

    var abs_buf: [1024]u8 = undefined;
    // 自带 scheme 但又不是 http(s)（data: / blob: / chrome-extension:）→ 直接挡，
    // 别让它掉进 bad_url 的坑里，两种原因要能分得清
    if (url_join.hasScheme(href) and !isHttp(href)) return skipWith(b, .bad_scheme);
    const abs = url_join.join(&abs_buf, base, href) orelse return skipWith(b, .bad_url);
    if (!isHttp(abs)) return skipWith(b, .bad_scheme);

    if (b.sheets >= b.caps.max_sheets) return skipWith(b, .too_many);
    const t0 = b.clock();
    if (b.overBudget(t0)) return skipWith(b, .over_budget);

    const got = f.grab(f.ctx, alloc, abs, b.caps.max_sheet_bytes, b.caps.timeout_ms) catch |e| {
        return skipWith(b, if (e == error.BodyTooLarge) .sheet_too_big else .fetch_failed);
    };
    defer alloc.free(got.body);
    defer alloc.free(got.charset);

    const dt = b.clock() - t0;
    b.fetch_ms_total += dt;
    if (dt > b.fetch_ms_max) b.fetch_ms_max = dt;

    if (got.body.len > b.caps.max_sheet_bytes) return skipWith(b, .sheet_too_big);
    if (b.bytes + got.body.len > b.caps.max_total_bytes) return skipWith(b, .total_too_big);

    const css = decodeCss(alloc, got.body, got.charset) catch return skipWith(b, .decode_failed);
    errdefer alloc.free(css);
    const base_abs = try alloc.dupe(u8, abs);

    b.sheets += 1;
    b.bytes += css.len;
    b.last_skip = .none;
    return Output{ .alloc = alloc, .css = css, .base = base_abs };
}

/// CSS 的字符集：HTTP 头 → `@charset "..."` → UTF-8。
/// （`@charset` 只在文件最开头才算数，这是 CSS 规范要求的）
fn decodeCss(alloc: std.mem.Allocator, body: []const u8, header_label: []const u8) ![]u8 {
    if (header_label.len > 0) {
        if (encoding.fromLabel(header_label)) |cs| return encoding.toUtf8(alloc, body, cs);
    }
    if (std.mem.startsWith(u8, body, "@charset")) {
        const q1 = std.mem.indexOfScalar(u8, body, '"') orelse std.math.maxInt(usize);
        if (q1 != std.math.maxInt(usize)) {
            const after = body[q1 + 1 ..];
            if (std.mem.indexOfScalar(u8, after, '"')) |q2| {
                if (encoding.fromLabel(after[0..q2])) |cs| return encoding.toUtf8(alloc, body, cs);
            }
        }
    }
    return encoding.toUtf8(alloc, body, .utf8);
}

/// 产品路径的抓取器：WinHTTP 同步 GET + 字符集标签透传。
pub fn grabWinHttp(
    ctx: ?*anyopaque,
    alloc: std.mem.Allocator,
    url: []const u8,
    max_bytes: usize,
    timeout_ms: u32,
) anyerror!Fetched {
    _ = ctx;
    const session = try http.openSession(.{ .timeout_ms = timeout_ms, .max_bytes = max_bytes });
    defer http.closeSession(session);
    return grabSession(session, alloc, url, max_bytes, timeout_ms);
}

/// 在**既有会话**上抓一张样式表（T17-C 的 4 路并发走这里：每线程一个会话，整批复用）。
pub fn grabSession(
    session: ?*anyopaque,
    alloc: std.mem.Allocator,
    url: []const u8,
    max_bytes: usize,
    timeout_ms: u32,
) anyerror!Fetched {
    var resp = try http.fetchOnSession(alloc, session, url, .{ .timeout_ms = timeout_ms, .max_bytes = max_bytes });
    errdefer resp.deinit();
    if (resp.status < 200 or resp.status > 299) return error.HttpStatus;
    // 只带走 body 与 charset，content_type 当场释放
    const body = resp.bytes;
    const charset = resp.charset;
    alloc.free(resp.content_type);
    return .{ .body = body, .charset = charset };
}

// ---------------------------------------------------------------------------
// 单测：假抓取器 + 假时钟，全程不联网
// ---------------------------------------------------------------------------

const Entry = struct { url: []const u8, css: []const u8 };

const FakeServer = struct {
    alloc: std.mem.Allocator,
    entries: []const Entry,
    hits: usize = 0,
    last_url: []const u8 = "",
    /// 每次抓取前进多少毫秒（模拟慢站）
    jump_ms: i64 = 0,

    fn grab(ctx: ?*anyopaque, alloc: std.mem.Allocator, url: []const u8, max_bytes: usize, timeout_ms: u32) anyerror!Fetched {
        _ = timeout_ms;
        const self: *FakeServer = @ptrCast(@alignCast(ctx.?));
        self.hits += 1;
        self.last_url = url;
        for (self.entries) |e| {
            if (std.mem.eql(u8, e.url, url)) {
                if (e.css.len > max_bytes) return error.BodyTooLarge;
                return .{
                    .body = try alloc.dupe(u8, e.css),
                    .charset = try alloc.dupe(u8, ""),
                };
            }
        }
        return error.NotFound;
    }

    fn fetcher(self: *FakeServer) Fetcher {
        return .{ .ctx = @ptrCast(self), .grab = &FakeServer.grab };
    }
};

var fake_now_value: i64 = 0;
fn fakeNow() i64 {
    return fake_now_value;
}

test "抓一张相对路径的表，回填的 base 是表的绝对地址（@import 才能相对对）" {
    const alloc = std.testing.allocator;
    var srv = FakeServer{
        .alloc = alloc,
        .entries = &.{
            .{ .url = "https://a.test/dir/a.css", .css = ".x{height:10px}" },
            .{ .url = "https://a.test/dir/sub/b.css", .css = ".y{height:20px}" },
        },
    };
    var b = Budget{ .clock = &fakeNow };
    fake_now_value = 100;
    b.reset();

    var out = (try load(alloc, &b, srv.fetcher(), "https://a.test/dir/page.html", "a.css", "")).?;
    defer out.deinit();

    try std.testing.expectEqualStrings(".x{height:10px}", out.css);
    try std.testing.expectEqualStrings("https://a.test/dir/a.css", out.base);
    try std.testing.expectEqual(@as(u32, 1), b.sheets);
    try std.testing.expectEqual(@as(u32, 0), b.skipped);
    try std.testing.expectEqual(Skip.none, b.last_skip);

    // @import：base_in 用父表地址
    var out2 = (try load(alloc, &b, srv.fetcher(), "https://a.test/dir/page.html", "sub/b.css", out.base)).?;
    defer out2.deinit();
    try std.testing.expectEqualStrings("https://a.test/dir/sub/b.css", out2.base);
    try std.testing.expectEqual(@as(u32, 2), b.sheets);
}

test "闸门：张数 / 单张 / 总量 / 非 http" {
    const alloc = std.testing.allocator;
    var b = Budget{ .clock = &fakeNow, .caps = .{ .max_sheets = 2, .max_sheet_bytes = 10, .max_total_bytes = 15 } };
    fake_now_value = 0;
    b.reset();

    var srv = FakeServer{
        .alloc = alloc,
        .entries = &.{
            .{ .url = "https://a.test/1.css", .css = "aaaa" }, // 4
            .{ .url = "https://a.test/2.css", .css = "bbbb" }, // 4 → 共 8
            .{ .url = "https://a.test/3.css", .css = "cccc" },
            .{ .url = "https://a.test/big.css", .css = "0123456789ABCDEF" }, // > 10
        },
    };
    const f = srv.fetcher();

    var o1 = (try load(alloc, &b, f, "https://a.test/p", "1.css", "")).?;
    o1.deinit();
    var o2 = (try load(alloc, &b, f, "https://a.test/p", "2.css", "")).?;
    o2.deinit();
    // 第 3 张：张数超限
    try std.testing.expect(null == try load(alloc, &b, f, "https://a.test/p", "3.css", ""));
    try std.testing.expectEqual(Skip.too_many, b.last_skip);
    try std.testing.expectEqual(@as(usize, 2), srv.hits);

    // 单张超限
    var b2 = Budget{ .clock = &fakeNow, .caps = .{ .max_sheet_bytes = 10 } };
    fake_now_value = 0;
    b2.reset();
    try std.testing.expect(null == try load(alloc, &b2, f, "https://a.test/p", "big.css", ""));
    try std.testing.expectEqual(Skip.sheet_too_big, b2.last_skip);

    // 总量超限（单张 4 B，上限 6 B）
    var b3 = Budget{ .clock = &fakeNow, .caps = .{ .max_total_bytes = 6 } };
    fake_now_value = 0;
    b3.reset();
    var o3 = (try load(alloc, &b3, f, "https://a.test/p", "1.css", "")).?;
    o3.deinit();
    try std.testing.expect(null == try load(alloc, &b3, f, "https://a.test/p", "2.css", ""));
    try std.testing.expectEqual(Skip.total_too_big, b3.last_skip);

    // 非 http：不许发请求
    var b4 = Budget{ .clock = &fakeNow };
    fake_now_value = 0;
    b4.reset();
    const before = srv.hits;
    try std.testing.expect(null == try load(alloc, &b4, f, "https://a.test/p", "data:text/css,x", ""));
    try std.testing.expectEqual(Skip.bad_scheme, b4.last_skip);
    try std.testing.expectEqual(before, srv.hits);

    // 没有文档 URL：相对路径无从下手
    try std.testing.expect(null == try load(alloc, &b4, f, "", "a.css", ""));
    try std.testing.expectEqual(Skip.no_base, b4.last_skip);
}

test "T19-B 回归：默认限额要能收下一页 40 张表，不许再按 8 张截断" {
    const alloc = std.testing.allocator;
    var entries: [40]Entry = undefined;
    var urls: [40][40]u8 = undefined;
    for (0..40) |i| {
        const u = try std.fmt.bufPrint(&urls[i], "https://a.test/s{d}.css", .{i});
        entries[i] = .{ .url = u, .css = ".x{height:1px}" };
    }
    var srv = FakeServer{ .alloc = alloc, .entries = &entries };
    var b = Budget{ .clock = &fakeNow };
    fake_now_value = 0;
    b.reset();

    // 默认值就是 T19-B 的口径：128 防呆（原来是 8），真闸在字节上
    try std.testing.expectEqual(@as(u32, 128), b.caps.max_sheets);
    try std.testing.expectEqual(@as(usize, 4 << 20), b.caps.max_total_bytes);

    for (0..40) |i| {
        var ub: [40]u8 = undefined;
        const href = try std.fmt.bufPrint(&ub, "s{d}.css", .{i});
        if (try load(alloc, &b, srv.fetcher(), "https://a.test/p", href, "")) |got| {
            var o = got;
            o.deinit();
        } else {
            try std.testing.expectEqual(Skip.too_many, b.last_skip);
        }
    }
    // 40 张全进（原来只进 8），一张都不许丢
    try std.testing.expectEqual(@as(u32, 40), b.sheets);
    try std.testing.expectEqual(@as(u32, 0), b.skipped);

    // 真闸还在：把张数压到 5，第 6 张就该被挡（证明防呆没被拆掉）
    var b5 = Budget{ .clock = &fakeNow, .caps = .{ .max_sheets = 5 } };
    fake_now_value = 0;
    b5.reset();
    for (0..6) |i| {
        var ub: [40]u8 = undefined;
        const href = try std.fmt.bufPrint(&ub, "s{d}.css", .{i});
        if (try load(alloc, &b5, srv.fetcher(), "https://a.test/p", href, "")) |got| {
            var o = got;
            o.deinit();
        } else {}
    }
    try std.testing.expectEqual(@as(u32, 5), b5.sheets);
    try std.testing.expectEqual(Skip.too_many, b5.last_skip);
}

test "闸门：总预算耗尽后一张都不再抓" {
    const alloc = std.testing.allocator;
    var b = Budget{ .clock = &fakeNow, .caps = .{ .budget_ms = 100 } };
    fake_now_value = 0;
    b.reset();
    var srv = FakeServer{
        .alloc = alloc,
        .entries = &.{.{ .url = "https://a.test/a.css", .css = "x{}" }},
    };
    var o = (try load(alloc, &b, srv.fetcher(), "https://a.test/p", "a.css", "")).?;
    o.deinit();
    try std.testing.expectEqual(@as(usize, 1), srv.hits);

    fake_now_value = 500; // 已经过了 500 ms
    try std.testing.expect(null == try load(alloc, &b, srv.fetcher(), "https://a.test/p", "a.css", ""));
    try std.testing.expectEqual(Skip.over_budget, b.last_skip);
    try std.testing.expectEqual(@as(usize, 1), srv.hits); // 真的没发请求
}

test "抓取失败不算崩溃，记账即可" {
    const alloc = std.testing.allocator;
    var b = Budget{ .clock = &fakeNow };
    fake_now_value = 0;
    b.reset();
    var srv = FakeServer{ .alloc = alloc, .entries = &.{} };
    try std.testing.expect(null == try load(alloc, &b, srv.fetcher(), "https://a.test/p", "missing.css", ""));
    try std.testing.expectEqual(Skip.fetch_failed, b.last_skip);
    try std.testing.expectEqual(@as(u32, 1), b.failed);
}

test "@charset 参与判定" {
    const alloc = std.testing.allocator;
    var b = Budget{ .clock = &fakeNow };
    fake_now_value = 0;
    b.reset();
    const gbk = try encoding.fromUtf8(alloc, ".x{content:\"中文\"}", .gbk);
    defer alloc.free(gbk);
    const prefix = "@charset \"gbk\";\n";
    var body = try alloc.alloc(u8, gbk.len + prefix.len);
    defer alloc.free(body);
    @memcpy(body[0..prefix.len], prefix);
    @memcpy(body[prefix.len..], gbk);

    var srv = FakeServer{ .alloc = alloc, .entries = &.{.{ .url = "https://a.test/g.css", .css = body }} };
    var o = (try load(alloc, &b, srv.fetcher(), "https://a.test/p", "g.css", "")).?;
    defer o.deinit();
    try std.testing.expect(std.mem.indexOf(u8, o.css, "中文") != null);
}
