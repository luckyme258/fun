// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 外链 CSS 探针（T15）。
//!
//! A 段（离线，必跑，进 check）：假抓取器 + 小页面，证明四件事
//!   A1 一张相对路径的外链表真的被应用了（页面高度随表里的 height 变）
//!   A2 `@import` 的相对地址按**表自己的目录**解析（base 回填是否生效）
//!   A3 四道闸：张数 / 单张 / 总预算（挡下来了，而且真的没发请求）
//!   A4 文档 URL 成为相对地址的基准（host.baseUrl()）
//!
//! B 段（联网，可选）：`FUN_CSS_URL` 指向真网页，走 WinHTTP 真抓外链表。
//!   没设环境变量就整段跳过并如实打印「跳过」，不假装跑过。
//!
//! 用法：`zig build css`（离线）/ `set FUN_CSS_URL=https://news.site && zig build css`

const std = @import("std");
const gfx = @import("gfx");
const page = @import("page");
const net = @import("net");

const drawlist = gfx.drawlist;
const text = gfx.text;

const viewport_w: u32 = 900;
const viewport_h: u32 = 600;
const atlas_px: u32 = 1024;

var g_ok: u32 = 0;
var g_fail: u32 = 0;

fn ok(what: []const u8, cond: bool, detail: []const u8) void {
    if (cond) {
        g_ok += 1;
        std.debug.print("  {s:<44} OK    {s}\n", .{ what, detail });
    } else {
        g_fail += 1;
        std.debug.print("  {s:<44} FAIL  {s}\n", .{ what, detail });
    }
}

// ---------------------------------------------------------------------------
// 假抓取器：URL → CSS 文本，全在内存里，不联网
// ---------------------------------------------------------------------------

const Entry = struct { url: []const u8, css: []const u8 };

const FakeServer = struct {
    entries: []const Entry = &.{},
    hits: u32 = 0,
    url_buf: [512]u8 = @splat(0),
    url_len: usize = 0,
    /// 一切请求都失败（模拟断网）
    fail_all: bool = false,

    fn grab(ctx: ?*anyopaque, alloc: std.mem.Allocator, url: []const u8, max_bytes: usize, timeout_ms: u32) anyerror!net.css.Fetched {
        _ = timeout_ms;
        const self: *FakeServer = @ptrCast(@alignCast(ctx.?));
        self.hits += 1;
        self.url_len = @min(url.len, self.url_buf.len);
        @memcpy(self.url_buf[0..self.url_len], url[0..self.url_len]);
        if (self.fail_all) return error.Refused;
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

    fn lastUrl(self: *const FakeServer) []const u8 {
        return self.url_buf[0..self.url_len];
    }

    fn fetcher(self: *FakeServer) net.css.Fetcher {
        return .{ .ctx = @ptrCast(self), .grab = &FakeServer.grab };
    }
};

/// 打开一页，返回排出来的高度；顺带把「这页抓了几张表」等数字带出来。
const Opened = struct {
    height: i32,
    sheets: u32,
    skipped: u32,
    bytes: usize,
    last_skip: net.css.Skip,
};

fn openPage(
    host: *page.Host,
    url: []const u8,
    html: []const u8,
    stats_before: page.host_mod.Stats,
) !Opened {
    var ph: page.Page.PhaseNs = .{};
    var p = try page.Page.openTimed(host, url, html, @intCast(viewport_w), @intCast(viewport_h), &ph);
    defer p.close();
    return .{
        .height = p.height,
        .sheets = host.stats.css_sheets - stats_before.css_sheets,
        .skipped = host.stats.css_skipped - stats_before.css_skipped,
        .bytes = host.stats.css_bytes - stats_before.css_bytes,
        .last_skip = host.css_budget.last_skip,
    };
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(viewport_w, viewport_h);
    defer r.deinit();
    var atlas = try text.Atlas.init(alloc, r.device, atlas_px);
    defer atlas.deinit(alloc);
    var list = drawlist.DrawList.init(alloc, viewport_w, viewport_h);
    defer list.deinit();
    var host = page.Host.init(alloc, &r, &atlas, &list);
    defer host.deinit();
    host.setViewport(@intCast(viewport_w), @intCast(viewport_h));
    host.bind();

    std.debug.print("[css] 视口 {d}x{d}（driver={d}）\n\n", .{ viewport_w, viewport_h, r.driver_type });

    var srv = FakeServer{};
    host.css_fetcher = srv.fetcher();

    const doc_url = "https://a.test/sub/page.html";

    // ---- A1：一张相对路径的外链表真的被应用 ----
    {
        std.debug.print("[A1] 外链表生效（自带 <style> 做对照）\n", .{});
        const html_bare =
            "<html><head><title>t</title></head><body><div class=blk>hi</div></body></html>";
        const html_link =
            "<html><head><title>t</title><link rel=stylesheet href=\"a.css\"></head><body><div class=blk>hi</div></body></html>";

        srv = .{ .entries = &.{
            .{ .url = "https://a.test/sub/a.css", .css = ".blk{display:block;height:300px;background:#123456}" },
        } };
        host.css_fetcher = srv.fetcher();

        var before = host.stats;
        const bare = try openPage(&host, doc_url, html_bare, before);

        before = host.stats;
        const with_css = try openPage(&host, doc_url, html_link, before);

        var b: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "无表高 {d}px → 有表高 {d}px · 抓 {d} 张 {d} B · 请求 {s}", .{
            bare.height, with_css.height, with_css.sheets, with_css.bytes, srv.lastUrl(),
        }) catch "?";
        ok(
            "外链 CSS 让页面长高 300px",
            with_css.sheets == 1 and with_css.height - bare.height >= 250,
            s,
        );

        var b2: [128]u8 = undefined;
        const s2 = std.fmt.bufPrint(&b2, "baseUrl={s}", .{host.baseUrl()}) catch "?";
        ok("文档 URL 成为相对地址基准", std.mem.eql(u8, host.baseUrl(), doc_url), s2);
    }

    // ---- A2：@import 的相对地址按表自己的目录解析 ----
    {
        std.debug.print("\n[A2] @import 链（a.css → sub/imp.css）\n", .{});
        const html =
            "<html><head><title>t</title><link rel=stylesheet href=\"a.css\"></head><body><div class=blk>hi</div></body></html>";

        srv = .{ .entries = &.{
            // a.css 在 /sub/ 下，所以 "sub/imp.css" 应解到 /sub/sub/imp.css
            .{ .url = "https://a.test/sub/a.css", .css = "@import \"sub/imp.css\";\n.blk{display:block}" },
            .{ .url = "https://a.test/sub/sub/imp.css", .css = ".blk{height:260px}" },
        } };
        host.css_fetcher = srv.fetcher();

        const before = host.stats;
        const got = try openPage(&host, doc_url, html, before);

        var b: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "高 {d}px · 抓 {d} 张 · 最后一个请求 {s}", .{
            got.height, got.sheets, srv.lastUrl(),
        }) catch "?";
        ok(
            "@import 按表目录解析并被应用",
            got.sheets == 2 and
                std.mem.eql(u8, srv.lastUrl(), "https://a.test/sub/sub/imp.css") and
                got.height >= 250,
            s,
        );
    }

    // ---- A3：四道闸 ----
    {
        std.debug.print("\n[A3] 闸门（张数 / 单张 / 总预算 / 全失败不崩）\n", .{});
        // 10 条 <link>，默认 max_sheets=8
        const html =
            "<html><head><title>t</title>" ++
            "<link rel=stylesheet href=1.css><link rel=stylesheet href=2.css><link rel=stylesheet href=3.css>" ++
            "<link rel=stylesheet href=4.css><link rel=stylesheet href=5.css><link rel=stylesheet href=6.css>" ++
            "<link rel=stylesheet href=7.css><link rel=stylesheet href=8.css><link rel=stylesheet href=9.css>" ++
            "<link rel=stylesheet href=10.css></head><body><p>x</p></body></html>";

        var entries: [10]Entry = undefined;
        var urls: [10][64]u8 = undefined;
        for (0..10) |i| {
            const u = std.fmt.bufPrint(&urls[i], "https://a.test/sub/{d}.css", .{i + 1}) catch unreachable;
            entries[i] = .{ .url = u, .css = ".p{color:#111}" };
        }
        srv = .{ .entries = &entries };
        host.css_fetcher = srv.fetcher();

        const before = host.stats;
        const got = try openPage(&host, doc_url, html, before);
        var b: [160]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "抓 {d} 张 / 挡 {d} 次（{s}）", .{ got.sheets, got.skipped, got.last_skip.label() }) catch "?";
        // T19-B（2026-12-22）：张数上限从 8 提到 128（只做防呆，真闸在字节/时间上）。
        // 原来这里断言的是「第 9 张起被张数闸挡下」，现在 10 张必须全收。
        ok("10 张外链表全收（张数闸不再按 8 张截断）", got.sheets == 10 and got.skipped == 0, s);

        // 单张超限。2026-12-23：单表闸 480 KB → 2 MB（news.qq 的 static.css 780 KB 被砍
        // 导致整页裸奔），所以这里跟着挪到 3 MB 才越线，断言的行为不变。
        const big_css = try alloc.alloc(u8, 3 * 1024 * 1024);
        defer alloc.free(big_css);
        @memset(big_css, 'a');
        srv = .{ .entries = &.{.{ .url = "https://a.test/sub/big.css", .css = big_css }} };
        host.css_fetcher = srv.fetcher();
        const html_one = "<html><head><title>t</title><link rel=stylesheet href=big.css></head><body><p>x</p></body></html>";
        const before2 = host.stats;
        const got2 = try openPage(&host, doc_url, html_one, before2);
        var b2: [160]u8 = undefined;
        const s2 = std.fmt.bufPrint(&b2, "抓 {d} 张，last_skip={s}", .{ got2.sheets, got2.last_skip.label() }) catch "?";
        ok("3 MB 的单张被单表闸挡下", got2.sheets == 0 and got2.last_skip == .sheet_too_big, s2);

        // 总预算：把 budget_ms 设 0，一张都不许抓
        host.css_budget.caps.budget_ms = 0;
        srv = .{ .entries = &.{.{ .url = "https://a.test/sub/a.css", .css = ".blk{height:10px}" }} };
        host.css_fetcher = srv.fetcher();
        const before3 = host.stats;
        const got3 = try openPage(&host, doc_url, "<html><head><title>t</title><link rel=stylesheet href=a.css></head><body><p>x</p></body></html>", before3);
        var b3: [160]u8 = undefined;
        const s3 = std.fmt.bufPrint(&b3, "抓 {d} 张，请求次数 {d}，last_skip={s}", .{ got3.sheets, srv.hits, got3.last_skip.label() }) catch "?";
        ok("预算耗尽 → 一张不抓且不发请求", got3.sheets == 0 and srv.hits == 0 and got3.last_skip == .over_budget, s3);
        const default_caps = net.css.Caps{};
        host.css_budget.caps.budget_ms = default_caps.budget_ms;

        // 全失败：页面照样开得出来（不许崩、不许空等）
        srv = .{ .fail_all = true };
        host.css_fetcher = srv.fetcher();
        const before4 = host.stats;
        const got4 = try openPage(&host, doc_url, "<html><head><title>t</title><link rel=stylesheet href=a.css></head><body><p>还是有字</p></body></html>", before4);
        var b4: [160]u8 = undefined;
        const s4 = std.fmt.bufPrint(&b4, "高 {d}px · 抓 {d} 张 · 失败 {d} 次（{s}）", .{
            got4.height, got4.sheets, host.stats.css_failed - before4.css_failed, got4.last_skip.label(),
        }) catch "?";
        ok("抓不到表页面照样打开", got4.height > 0 and got4.sheets == 0, s4);
        host.css_budget.caps = .{};
    }

    // ---- A6：T19-B 一页 40 张外链表，一张都不许丢，而且顺序要生效（最后一张说了算） ----
    {
        std.debug.print("[A6] 一页 40 张外链表（T19-B：张数闸 8 → 128 防呆）\n", .{});
        var entries: [40]Entry = undefined;
        var urls: [40][64]u8 = undefined;
        var cssbuf: [40][96]u8 = undefined;
        for (0..40) |i| {
            const u = std.fmt.bufPrint(&urls[i], "https://a.test/sub/s{d}.css", .{i + 1}) catch unreachable;
            const c = std.fmt.bufPrint(&cssbuf[i], ".blk{{display:block;height:{d}px}}", .{100 + i}) catch unreachable;
            entries[i] = .{ .url = u, .css = c };
        }
        srv = .{ .entries = &entries };
        host.css_fetcher = srv.fetcher();

        var html: [4096]u8 = undefined;
        const head = "<html><head><title>t</title>";
        @memcpy(html[0..head.len], head);
        var w: usize = head.len;
        for (0..40) |i| {
            const tag = std.fmt.bufPrint(html[w..], "<link rel=stylesheet href=s{d}.css>", .{i + 1}) catch unreachable;
            w += tag.len;
        }
        const tail = "</head><body><div class=blk>hi</div></body></html>";
        @memcpy(html[w..][0..tail.len], tail);
        w += tail.len;

        const before6 = host.stats;
        const got6 = try openPage(&host, doc_url, html[0..w], before6);
        var b6: [192]u8 = undefined;
        const s6 = std.fmt.bufPrint(&b6, "抓 {d} 张 / 挡 {d} 次 / 页高 {d}px（第 40 张给 139px）", .{
            got6.sheets, got6.skipped, got6.height,
        }) catch "?";
        ok(
            "40 张表全收且顺序生效（第 40 张的高度赢）",
            got6.sheets == 40 and got6.skipped == 0 and got6.height >= 130,
            s6,
        );
    }

    // ---- B：可选，联网打真站 ----
    {
        std.debug.print("\n[B] 真站外链表（可选，读 FUN_CSS_URL）\n", .{});
        const maybe_url = try pickEnv(alloc, "FUN_CSS_URL");
        if (maybe_url) |url| {
            defer alloc.free(url);
            host.css_fetcher = .{}; // 产品抓取器（WinHTTP）
            host.css_budget.caps = .{};

            var resp = net.http.fetch(alloc, url, .{ .max_bytes = 4 << 20 }) catch |e| {
                var b: [160]u8 = undefined;
                const s = std.fmt.bufPrint(&b, "抓主文档失败：{s}（GetLastError={d}）", .{ @errorName(e), net.http.last_error }) catch "?";
                ok("真站主文档抓取", false, s);
                std.debug.print("\n[css] RESULT: FAIL  {d}/{d}\n", .{ g_ok, g_ok + g_fail });
                std.process.exit(1);
            };
            defer resp.deinit();
            const html = try net.encoding.toUtf8(alloc, resp.bytes, net.encoding.decide(resp.bytes, resp.charset));
            defer alloc.free(html);

            const before = host.stats;
            const got = try openPage(&host, url, html, before);
            var b: [256]u8 = undefined;
            const s = std.fmt.bufPrint(&b, "{d} 张 · {d} B · 抓取共 {d} ms · 页面高 {d}px", .{
                got.sheets, got.bytes, host.stats.css_fetch_ms - before.css_fetch_ms, got.height,
            }) catch "?";
            ok("真站外链表抓到并参与排版", got.sheets > 0, s);
        } else {
            std.debug.print("  跳过（没设 FUN_CSS_URL）\n", .{});
        }
    }

    std.debug.print("\n[css] RESULT: {s}  {d}/{d}\n", .{
        if (g_fail == 0) "OK" else "FAIL", g_ok, g_ok + g_fail,
    });
    if (g_fail != 0) std.process.exit(1);
}

extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;

fn pickEnv(alloc: std.mem.Allocator, comptime name: []const u8) !?[]u8 {
    var wbuf: [2048]u16 = undefined;
    const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral(name), &wbuf, wbuf.len);
    if (n == 0 or n >= wbuf.len) return null;
    const s = try std.unicode.utf16LeToUtf8Alloc(alloc, wbuf[0..n]);
    if (s.len == 0) {
        alloc.free(s);
        return null;
    }
    return s;
}
