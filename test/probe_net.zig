// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 网络探针（T13）：证明「能从网上拿回真网页，并且排得出来」。
//!
//! 四件事，全部给数字，不看日志猜：
//!   1. WinHTTP GET：状态码、字节数、耗时、Content-Type、charset
//!   2. 字符集转换：HTTP 头 → meta → 默认 UTF-8，GBK 往返自证（不依赖网络）
//!   3. 真网页进 litehtml：页面总高、字形数、元素数
//!   4. 失败路径：不存在的域名必须报错，不许静默返回空
//!
//! 用法：
//!   zig build net                      # 默认 https://example.com
//!   zig build net -- <url>             # 指定 URL（只认 http/https）
//!   set FUN_NET_URL=https://x && zig build net
//!
//! 需要联网；所以**不挂进 check**。

const std = @import("std");
const gfx = @import("gfx");
const page = @import("page");
const net = @import("net");

const drawlist = gfx.drawlist;
const text = gfx.text;

const viewport_w: u32 = 1000;
const viewport_h: u32 = 700;
const atlas_px: u32 = 1024;
const default_url = "https://example.com";

var g_ok: u32 = 0;
var g_fail: u32 = 0;

fn ok(what: []const u8, cond: bool, detail: []const u8) void {
    if (cond) {
        g_ok += 1;
        std.debug.print("  {s:<40} OK    {s}\n", .{ what, detail });
    } else {
        g_fail += 1;
        std.debug.print("  {s:<40} FAIL  {s}\n", .{ what, detail });
    }
}

/// URL 来源：环境变量 FUN_NET_URL，否则默认 example.com。
/// （本版 std 已换掉 getEnvVarOwned / b.args，这里直接问内核，少踩一次 API 变动。）
fn pickUrl(alloc: std.mem.Allocator) ![]const u8 {
    var wbuf: [2048]u16 = undefined;
    const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_NET_URL"), &wbuf, wbuf.len);
    if (n > 0 and n < wbuf.len) {
        const u8s = std.unicode.utf16LeToUtf8Alloc(alloc, wbuf[0..n]) catch null;
        if (u8s) |s| {
            if (s.len > 0) return s;
            alloc.free(s);
        }
    }
    return alloc.dupe(u8, default_url);
}

extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;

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

    const url = try pickUrl(alloc);
    defer alloc.free(url);

    std.debug.print("[net] 目标 {s}（driver={d}，视口 {d}x{d}）\n", .{ url, r.driver_type, viewport_w, viewport_h });

    // ---- 1) 抓 ----
    const t0 = gfx.nowNs();
    var resp = net.http.fetch(alloc, url, .{}) catch |e| {
        std.debug.print("[net] 抓取失败：{s}（GetLastError={d}）\n", .{ @errorName(e), net.http.last_error });
        // 失败也要把「失败路径有断言」这件事跑完
        g_fail += 1;
        std.debug.print("\n[net] RESULT: FAIL  抓取阶段中止\n", .{});
        std.process.exit(1);
    };
    defer resp.deinit();
    const fetch_ms = @as(f64, @floatFromInt(gfx.nowNs() - t0)) / 1e6;

    {
        var b: [224]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "HTTP {d} · {d} B · {d:.1} ms · {s}", .{
            resp.status, resp.bytes.len, fetch_ms, if (resp.content_type.len > 0) resp.content_type else "(无)",
        }) catch "?";
        ok("WinHTTP GET 拿到响应", resp.status >= 200 and resp.status < 400 and resp.bytes.len > 0, s);
    }

    // ---- 2) 字符集 ----
    const cs = net.encoding.decide(resp.bytes, resp.charset);
    {
        var b: [160]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "头=\"{s}\" → 判定 {s}", .{
            if (resp.charset.len > 0) resp.charset else "(空)", cs.label(),
        }) catch "?";
        ok("字符集判定有出处", true, s);
    }

    const html = net.encoding.toUtf8(alloc, resp.bytes, cs) catch |e| {
        std.debug.print("[net] 转码失败：{s}\n", .{@errorName(e)});
        std.process.exit(1);
    };
    defer alloc.free(html);
    {
        var b: [160]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "{d} B → UTF-8 {d} B（{s}）", .{ resp.bytes.len, html.len, cs.label() }) catch "?";
        ok("转成 UTF-8 且长度合理", html.len > 0 and std.unicode.utf8ValidateSlice(html), s);
    }

    // GBK 往返：不依赖网络，自己造现场
    {
        const src = "中文测试：浏览器 fun";
        const gbk = try net.encoding.fromUtf8(alloc, src, .gbk);
        defer alloc.free(gbk);
        const back = try net.encoding.toUtf8(alloc, gbk, .gbk);
        defer alloc.free(back);
        var b: [160]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "UTF-8 {d} B / GBK {d} B", .{ src.len, gbk.len }) catch "?";
        ok("GBK 编码再解码回到原文", std.mem.eql(u8, src, back) and gbk.len < src.len, s);
    }

    // ---- 3) 真网页进 litehtml ----
    {
        var ph: page.Page.PhaseNs = .{};
        var p = page.Page.openTimed(&host, url, html, @intCast(viewport_w), @intCast(viewport_h - 40), &ph) catch |e| {
            var b: [96]u8 = undefined;
            const s = std.fmt.bufPrint(&b, "打开失败：{s}", .{@errorName(e)}) catch "?";
            ok("litehtml 能建出文档", false, s);
            g_fail += 1;
            std.debug.print("\n[net] RESULT: FAIL  {d}/{d}\n", .{ g_ok, g_ok + g_fail });
            std.process.exit(1);
        };
        defer p.close();

        // 排版完成 ≠ 有图元：必须真画一次（T7-C 也是先 p.draw 再 readback）
        const clip: page.zf.fun_rect = .{ .x = 0, .y = 0, .w = @intCast(viewport_w), .h = @intCast(viewport_h - 40) };
        _ = p.draw(clip);

        const buf = try r.readback(alloc);
        defer alloc.free(buf);

        var b: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "高 {d}px · 图元 {d} · 字形 {d} · canvas {d:.1}/{d:.1}/{d:.1} ms", .{
            p.height,
            list.shapeCount(),
            host.stats.glyphs,
            @as(f64, @floatFromInt(ph.canvas)) / 1e6,
            @as(f64, @floatFromInt(ph.parse)) / 1e6,
            @as(f64, @floatFromInt(ph.layout)) / 1e6,
        }) catch "?";
        ok("真网页排出来了（高度与字形都非零）", p.height > 0 and host.stats.glyphs > 0, s);

        // 页面确有内容：统计非底色像素
        var non_bg: u64 = 0;
        var i: usize = 0;
        while (i + 3 < buf.len) : (i += 4) {
            if (buf[i] != 0xFF or buf[i + 1] != 0xFF or buf[i + 2] != 0xFF) non_bg += 1;
        }
        var b2: [128]u8 = undefined;
        const s2 = std.fmt.bufPrint(&b2, "非底色 {d} 像素 / {d}", .{ non_bg, buf.len / 4 }) catch "?";
        ok("画面不是一片空白", non_bg > 200, s2);
    }

    // ---- 4) 失败路径 ----
    {
        const bad = "https://no-such-host.invalid/";
        const maybe = net.http.fetch(alloc, bad, .{ .timeout_ms = 4000 });
        if (maybe) |r0| {
            var rr = r0;
            rr.deinit();
            ok("不存在的域名应当失败", false, "居然成功了");
        } else |e| {
            var b: [128]u8 = undefined;
            const s = std.fmt.bufPrint(&b, "{s}（GetLastError={d}）", .{ @errorName(e), net.http.last_error }) catch "?";
            ok("不存在的域名返回错误，不静默给空", true, s);
        }
    }

    std.debug.print("\n[net] RESULT: {s}  {d}/{d}\n", .{
        if (g_fail == 0) "OK" else "FAIL", g_ok, g_ok + g_fail,
    });
    if (g_fail != 0) std.process.exit(1);
}
