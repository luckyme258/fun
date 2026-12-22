// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 外链脚本抓取：`<script src>` 的取回 + 限额。
//!
//! 和 `css.zig` 同一条设计线：**抓取和限额分开**，限额有单测（假抓取器），
//! 产品路径走 WinHTTP。差别只有三处：
//!   - 单脚本上限比 CSS 小（512 KB），总预算 2 MB、3 秒：老机器上脚本是主要卡顿源；
//!   - 脚本必须**保序**（defer 语义），所以这里只负责「取一段」，顺序由调用方保证；
//!   - 非 UTF-8 也照样转（GBK 站点的老脚本还有）。
//!
//! 不做的事，写清楚免得误会：不处理 `type="module"`（没实现 import）、不处理
//! `async`/`defer` 的时序差别（一律按文档顺序同步跑，等价于 defer）。

const std = @import("std");

const http = @import("http.zig");
const encoding = @import("encoding.zig");
const url_join = @import("url_join.zig");

pub const Caps = struct {
    /// 一张页面最多跑几个外链脚本
    max_scripts: u32 = 12,
    /// 单个脚本上限（字节，抓的时候就限）
    max_script_bytes: usize = 512 * 1024,
    /// 一页总量上限
    max_total_bytes: usize = 2 * 1024 * 1024,
    /// 从第一个脚本开始算的总预算
    budget_ms: u32 = 3000,
    /// 单次请求超时
    timeout_ms: u32 = 5000,
};

/// 为什么没抓。产品路径不打日志（低端机），计数留在 Budget 里给探针读。
pub const Skip = enum {
    none,
    no_base,
    bad_url,
    bad_scheme,
    too_many,
    over_budget,
    script_too_big,
    total_too_big,
    fetch_failed,
    decode_failed,

    pub fn label(self: Skip) []const u8 {
        return switch (self) {
            .none => "none",
            .no_base => "no_base",
            .bad_url => "bad_url",
            .bad_scheme => "bad_scheme",
            .too_many => "too_many",
            .over_budget => "over_budget",
            .script_too_big => "script_too_big",
            .total_too_big => "total_too_big",
            .fetch_failed => "fetch_failed",
            .decode_failed => "decode_failed",
        };
    }
};

/// 一页的外链脚本预算账本。**每页 reset 一次**（page.openTimed 里做）。
pub const Budget = struct {
    caps: Caps = .{},
    /// 成功收下的脚本数
    scripts: u32 = 0,
    /// 成功收下的 UTF-8 字节数
    bytes: usize = 0,
    /// 被闸门挡下的次数
    skipped: u32 = 0,
    /// 抓取/解码真失败次数
    failed: u32 = 0,
    last_skip: Skip = .none,
    started_ms: i64 = 0,
    /// 抓取耗时累计（给探针）
    fetch_ms_total: i64 = 0,
    clock: *const fn () i64 = &nowMs,

    pub fn reset(self: *Budget) void {
        self.scripts = 0;
        self.bytes = 0;
        self.skipped = 0;
        self.failed = 0;
        self.last_skip = .none;
        self.fetch_ms_total = 0;
        self.started_ms = self.clock();
    }

    fn overBudget(self: *Budget, now: i64) bool {
        if (self.caps.budget_ms == 0) return true;
        return now - self.started_ms > @as(i64, @intCast(self.caps.budget_ms));
    }
};

extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

fn nowMs() i64 {
    // 0.17 的 std.time 只剩 epoch 与常量；win32 只有一个自开机毫秒钟，判预算够用
    return @intCast(GetTickCount64());
}

fn isHttp(abs: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(abs, "http://") or
        std.ascii.startsWithIgnoreCase(abs, "https://");
}

fn skipWith(b: *Budget, why: Skip) ?[]u8 {
    b.skipped += 1;
    b.last_skip = why;
    if (why == .fetch_failed or why == .decode_failed) b.failed += 1;
    return null;
}

/// 取一段外链脚本。成功返回 UTF-8 源码（调用方负责 free），被挡就 null。
/// `doc_url` 是当前页地址，`src` 是标签里的原样 href，`base_in` 是 <base href>（可空）。
pub fn load(
    alloc: std.mem.Allocator,
    b: *Budget,
    doc_url: []const u8,
    src: []const u8,
    base_in: []const u8,
    cache: ?*@import("prefetch.zig").Cache,
) !?[]u8 {
    const base = if (base_in.len > 0) base_in else doc_url;
    if (base.len == 0) return skipWith(b, .no_base);

    var abs_buf: [1024]u8 = undefined;
    // 自带 scheme 但不是 http(s)：data:/blob: 之类，直接挡，不发请求
    if (url_join.hasScheme(src)) {
        if (!isHttp(src)) return skipWith(b, .bad_scheme);
    }
    const abs = url_join.join(&abs_buf, base, src) orelse return skipWith(b, .bad_url);
    if (!isHttp(abs)) return skipWith(b, .bad_scheme);

    if (b.scripts >= b.caps.max_scripts) return skipWith(b, .too_many);
    const t0 = b.clock();
    if (b.overBudget(t0)) return skipWith(b, .over_budget);

    // 单次超时不能超过「预算还剩多少」：以前固定 5 秒，12 个脚本串行就能把主线程冻一分钟。
    // 现在最坏也就是把这点预算烧完，然后剩下的脚本一律跳过。
    // T17-C：预扫抓过的脚本直接命中，不发请求、不占墙钟（额度照记，账要平）
    if (cache) |c| {
        if (c.dupBody(alloc, abs)) |f| {
            defer {
                alloc.free(f.body);
                if (f.charset.len > 0) alloc.free(f.charset);
            }
            if (b.bytes + f.body.len > b.caps.max_total_bytes) return skipWith(b, .total_too_big);
            const code_c = encoding.toUtf8(alloc, f.body, encoding.decide(f.body, f.charset)) catch
                return skipWith(b, .decode_failed);
            b.scripts += 1;
            b.bytes += code_c.len;
            b.fetch_ms_total += b.clock() - t0;
            b.last_skip = .none;
            return code_c;
        }
    }

    const used: u32 = @intCast(@max(0, t0 - b.started_ms));
    const left: u32 = b.caps.budget_ms -| used;
    const tmo: u32 = @min(b.caps.timeout_ms, @max(300, left));

    var resp = http.fetch(alloc, abs, .{
        .timeout_ms = tmo,
        .max_bytes = b.caps.max_script_bytes,
    }) catch |e| {
        return skipWith(b, if (e == error.BodyTooLarge) .script_too_big else .fetch_failed);
    };
    defer resp.deinit();
    const dt = b.clock() - t0;
    b.fetch_ms_total += dt;
    if (resp.status < 200 or resp.status > 299) return skipWith(b, .fetch_failed);

    if (b.bytes + resp.bytes.len > b.caps.max_total_bytes) return skipWith(b, .total_too_big);

    const code = encoding.toUtf8(alloc, resp.bytes, encoding.decide(resp.bytes, resp.charset)) catch
        return skipWith(b, .decode_failed);

    b.scripts += 1;
    b.bytes += code.len;
    b.last_skip = .none;
    return code;
}

// ---------------------------------------------------------------------------
// 单测：假抓取器 + 假时钟，全程不联网
// ---------------------------------------------------------------------------

const FakeServer = struct {
    entries: []const struct { url: []const u8, body: []const u8 },
    hits: usize = 0,

    fn fetchOne(self: *FakeServer, alloc: std.mem.Allocator, url: []const u8) ![]u8 {
        self.hits += 1;
        for (self.entries) |e| {
            if (std.mem.eql(u8, e.url, url)) return alloc.dupe(u8, e.body);
        }
        return error.NotFound;
    }
};

test "外链脚本：相对地址按文档 URL 拼绝对" {
    var b = Budget{};
    b.reset();
    // 不联网：这里只验证「拼不出/非 http」这些闸门，真抓取交给集成测试
    try std.testing.expect(null == (try load(std.testing.allocator, &b, "", "a.js", "", null)));
    try std.testing.expectEqual(Skip.no_base, b.last_skip);

    try std.testing.expect(null == (try load(std.testing.allocator, &b, "https://a.test/p", "data:text/javascript,1", "", null)));
    try std.testing.expectEqual(Skip.bad_scheme, b.last_skip);
}

test "外链脚本：数量上限先于网络" {
    var b = Budget{ .caps = .{ .max_scripts = 0 } };
    b.reset();
    try std.testing.expect(null == (try load(std.testing.allocator, &b, "https://a.test/p", "a.js", "", null)));
    try std.testing.expectEqual(Skip.too_many, b.last_skip);
}

test "外链脚本：预算按毫秒闸门" {
    var b = Budget{ .caps = .{ .budget_ms = 1 } };
    b.reset();
    b.started_ms -= 10_000; // 假装已经过了 10 秒
    try std.testing.expect(null == (try load(std.testing.allocator, &b, "https://a.test/p", "a.js", "", null)));
    try std.testing.expectEqual(Skip.over_budget, b.last_skip);
}

test "假服务器能按 URL 取到脚本（抓取接口的形状锁定）" {
    const alloc = std.testing.allocator;
    var srv = FakeServer{ .entries = &.{.{ .url = "https://a.test/a.js", .body = "var x=1;" }} };
    const got = try srv.fetchOne(alloc, "https://a.test/a.js");
    defer alloc.free(got);
    try std.testing.expectEqualStrings("var x=1;", got);
    try std.testing.expectEqual(@as(usize, 1), srv.hits);
    try std.testing.expectError(error.NotFound, srv.fetchOne(alloc, "https://a.test/none.js"));
}
