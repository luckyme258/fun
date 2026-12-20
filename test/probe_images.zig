// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 图片管线探针（T16）。
//!
//! A 段（离线，必跑，进 check）：假抓取器 + 自己按规范拼的 PNG，证明七件事
//!   A1 `<img>` 用**固有尺寸**参与布局（页面高度差 = 图高）
//!   A2 图真的画上屏了，而且颜色/方向对（四象限像素对账）
//!   A3 内联 `<style>` 的 `url()` 没有 base 时用文档地址兜底（相对地址解对）
//!   A4 解码即缩放：1600×1200 → 1024×768，缓冲 3.1 MB 而不是 7.7 MB
//!   A5 LRU：超过上限真的淘汰最久未用，`bytes_live` 不越界
//!   A6 张数闸：单页上限到了就不抓（请求次数不涨）
//!   A7 30 张图的页：加载到上限就停，贴图槽够用、不错绑
//!
//! B 段（联网，可选）：`FUN_IMG_URL` 指向真网页，统计这页的图片账。
//!   没设环境变量就整段跳过并如实打印「跳过」，不假装跑过。
//!
//! 用法：`zig build images`（离线）/ `set FUN_IMG_URL=https://news.site && zig build images`

const std = @import("std");
const gfx = @import("gfx");
const page = @import("page");
const net = @import("net");

const drawlist = gfx.drawlist;
const text = gfx.text;
const images = page.images;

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
// PNG 生成（自己按规范拼，像素值写死；zlib 用 stored 块，不压缩）
// ---------------------------------------------------------------------------

const Px = [4]u8;

fn adler32(data: []const u8) u32 {
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |v| {
        a = (a + v) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

fn putU32(buf: []u8, v: u32) void {
    buf[0] = @truncate(v >> 24);
    buf[1] = @truncate(v >> 16);
    buf[2] = @truncate(v >> 8);
    buf[3] = @truncate(v);
}

fn chunkInto(out: []u8, pos: *usize, kind: []const u8, data: []const u8) void {
    putU32(out[pos.*..][0..4], @intCast(data.len));
    pos.* += 4;
    @memcpy(out[pos.*..][0..4], kind);
    pos.* += 4;
    @memcpy(out[pos.*..][0..data.len], data);
    pos.* += data.len;
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    putU32(out[pos.*..][0..4], crc.final());
    pos.* += 4;
}

/// w×h 的 RGBA PNG，四象限：左上红 / 右上半透明绿 / 左下蓝 / 右下白
fn quadPngBytes(alloc: std.mem.Allocator, w: u32, h: u32) ![]u8 {
    const stride: usize = 1 + @as(usize, w) * 4;
    const raw_len: usize = stride * @as(usize, h);
    const raw = try alloc.alloc(u8, raw_len);
    defer alloc.free(raw);

    var y: usize = 0;
    while (y < h) : (y += 1) {
        const base = y * stride;
        raw[base] = 0; // filter = None
        var x: usize = 0;
        while (x < w) : (x += 1) {
            const top = y < h / 2;
            const left = x < w / 2;
            const c: Px = if (top and left)
                .{ 255, 0, 0, 255 }
            else if (top)
                .{ 0, 255, 0, 128 }
            else if (left)
                .{ 0, 0, 255, 255 }
            else
                .{ 255, 255, 255, 255 };
            @memcpy(raw[base + 1 + x * 4 ..][0..4], &c);
        }
    }

    // zlib 流：头 + 若干 stored 块（单块上限 65535）+ adler32
    const block_max: usize = 65535;
    const nblocks = (raw_len + block_max - 1) / block_max;
    const z_len = 2 + nblocks * 5 + raw_len + 4;
    const idat = try alloc.alloc(u8, z_len);
    defer alloc.free(idat);

    var zp: usize = 0;
    idat[zp] = 0x78;
    idat[zp + 1] = 0x01;
    zp += 2;
    var off: usize = 0;
    while (off < raw_len) {
        const n = @min(block_max, raw_len - off);
        const last: u8 = if (off + n >= raw_len) 1 else 0;
        idat[zp] = last; // BFINAL + BTYPE=00
        idat[zp + 1] = @truncate(n & 0xff);
        idat[zp + 2] = @truncate((n >> 8) & 0xff);
        idat[zp + 3] = ~idat[zp + 1];
        idat[zp + 4] = ~idat[zp + 2];
        zp += 5;
        @memcpy(idat[zp..][0..n], raw[off..][0..n]);
        zp += n;
        off += n;
    }
    putU32(idat[zp..][0..4], adler32(raw));
    zp += 4;

    var ihdr: [13]u8 = undefined;
    putU32(ihdr[0..4], w);
    putU32(ihdr[4..8], h);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;

    const out_len = 8 + 25 + (12 + zp) + 12;
    const out = try alloc.alloc(u8, out_len);
    errdefer alloc.free(out);
    const sig = [8]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a };
    @memcpy(out[0..8], &sig);
    var pos: usize = 8;
    chunkInto(out, &pos, "IHDR", &ihdr);
    chunkInto(out, &pos, "IDAT", idat[0..zp]);
    chunkInto(out, &pos, "IEND", "");
    return out;
}

// ---------------------------------------------------------------------------
// 假抓取器：URL → 图片字节，全在内存里
// ---------------------------------------------------------------------------

const Item = struct { url: []const u8, bytes: []const u8 };

const FakeServer = struct {
    entries: []const Item = &.{},
    hits: u32 = 0,
    url_buf: [512]u8 = @splat(0),
    url_len: usize = 0,

    fn grab(ctx: ?*anyopaque, alloc: std.mem.Allocator, url: []const u8, max_bytes: usize, timeout_ms: u32) anyerror!images.Fetched {
        _ = timeout_ms;
        const self: *FakeServer = @ptrCast(@alignCast(ctx.?));
        self.hits += 1;
        self.url_len = @min(url.len, self.url_buf.len);
        @memcpy(self.url_buf[0..self.url_len], url[0..self.url_len]);
        for (self.entries) |e| {
            if (std.mem.eql(u8, e.url, url)) {
                if (e.bytes.len > max_bytes) return error.BodyTooLarge;
                return .{ .body = try alloc.dupe(u8, e.bytes) };
            }
        }
        return error.NotFound;
    }

    fn lastUrl(self: *const FakeServer) []const u8 {
        return self.url_buf[0..self.url_len];
    }

    fn fetcher(self: *FakeServer) images.Fetcher {
        return .{ .ctx = @ptrCast(self), .grab = &FakeServer.grab };
    }
};

fn px(buf: []const u8, x: u32, y: u32) Px {
    return gfx.pixelAt(buf, viewport_w, x, y);
}

fn rgb(p: Px) [3]u8 {
    return .{ p[0], p[1], p[2] };
}

fn near(a: [3]u8, want: [3]u8, tol: i32) bool {
    const d0: i32 = @as(i32, a[0]) - @as(i32, want[0]);
    const d1: i32 = @as(i32, a[1]) - @as(i32, want[1]);
    const d2: i32 = @as(i32, a[2]) - @as(i32, want[2]);
    return @abs(d0) <= tol and @abs(d1) <= tol and @abs(d2) <= tol;
}

fn colorCheck(name: []const u8, buf: []const u8, x: u32, y: u32, want: [3]u8, tol: i32) void {
    var tmp: [96]u8 = undefined;
    const got = rgb(px(buf, x, y));
    const s = std.fmt.bufPrint(&tmp, "({d},{d}) 期望 #{X:0>2}{X:0>2}{X:0>2} 实得 #{X:0>2}{X:0>2}{X:0>2}", .{
        x, y, want[0], want[1], want[2], got[0], got[1], got[2],
    }) catch "?";
    ok(name, near(got, want, tol), s);
}

const Ctx = struct {
    alloc: std.mem.Allocator,
    r: *gfx.Renderer,
    host: *page.Host,
    list: *drawlist.DrawList,
};

const bg = [3]u8{ 0x10, 0x10, 0x14 };
const full_clip: page.zf.fun_rect = .{ .x = 0, .y = 0, .w = 900, .h = 600 };

/// WIC 出来的是 BGRA，读回的画布是 RGBA —— 两边各自按自己的顺序取
fn bgraRgb(p: Px) [3]u8 {
    return .{ p[2], p[1], p[0] };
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

/// 开一页 → 画一帧 → 读回像素（读回的内存由调用方 free）
fn renderPage(c: *Ctx, url: []const u8, html: []const u8) !struct { height: i32, shapes: usize, buf: []u8 } {
    var ph: page.Page.PhaseNs = .{};
    var p = try page.Page.openTimed(c.host, url, html, @intCast(viewport_w), @intCast(viewport_h), &ph);
    defer p.close();

    c.list.reset(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });
    const shapes = p.draw(full_clip);
    c.r.clear(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });
    c.r.submitList(c.list);
    const buf = try c.r.readback(c.alloc);
    return .{ .height = p.height, .shapes = shapes, .buf = buf };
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

    std.debug.print("[img] 视口 {d}x{d}（driver={d}） 贴图槽上限 {d}\n\n", .{
        viewport_w, viewport_h, r.driver_type, gfx.max_textures,
    });

    var c = Ctx{ .alloc = alloc, .r = &r, .host = &host, .list = &list };

    const small = try quadPngBytes(alloc, 8, 8);
    defer alloc.free(small);

    const doc_url = "https://a.test/sub/page.html";

    // ---- A1：<img> 用固有尺寸参与布局 ----
    var with_img_height: i32 = 0;
    var buf_a2: []u8 = &.{};
    {
        std.debug.print("[A1] <img> 的固有尺寸参与布局（同一份 HTML，一张有图一张没图）\n", .{});
        var srv = FakeServer{ .entries = &.{
            .{ .url = "https://a.test/sub/q.png", .bytes = small },
        } };
        host.img_fetcher = srv.fetcher();

        const bare_html =
            "<html><body style=\"margin:0;padding:0\">x</body></html>";
        const img_html =
            "<html><body style=\"margin:0;padding:0\"><img src=\"q.png\" style=\"display:block\"></body></html>";

        const a = try renderPage(&c, doc_url, bare_html);
        defer alloc.free(a.buf);
        const b = try renderPage(&c, doc_url, img_html);
        buf_a2 = b.buf;
        with_img_height = b.height;

        var t: [192]u8 = undefined;
        const s = std.fmt.bufPrint(&t, "无图高 {d}px → 有图高 {d}px（差 {d}）· 加载 {d} 张 · 请求 {s}", .{
            a.height, b.height, b.height - a.height, host.stats.images_loaded, srv.lastUrl(),
        }) catch "?";
        // 注意：不能拿「无图页」当基线相减 —— 无图页里那行 "x" 自己就有行高（22px），
        // 有图页是 display:block 的图（8px），两者比的不是同一件事。
        // 这里要比的是：有图页高 == 图的固有高，即布局真的用了固有尺寸。
        ok(
            "固有尺寸 8x8 → 有图页高 8px（文本行 22px 仅作对照）",
            b.height == 8 and a.height == 22 and host.stats.images_loaded >= 1 and
                std.mem.eql(u8, srv.lastUrl(), "https://a.test/sub/q.png"),
            s,
        );
    }

    // ---- A2：真的画上屏（四象限像素对账）----
    {
        std.debug.print("\n[A2] 像素对账（图贴在画布左上，8x8）\n", .{});
        defer alloc.free(buf_a2);
        var t: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&t, "页高 {d}px · 画了 {d} 张", .{ with_img_height, host.stats.images_drawn }) catch "?";
        ok("图片真被画了", host.stats.images_drawn >= 1, s);
        colorCheck("左上 纯红", buf_a2, 1, 1, .{ 255, 0, 0 }, 3);
        colorCheck("左下 纯蓝", buf_a2, 1, 5, .{ 0, 0, 255 }, 3);
        colorCheck("右下 纯白", buf_a2, 5, 5, .{ 255, 255, 255 }, 3);
        // 半透明绿压在 bg(16,16,20) 上：a=128/255 → (8,136,10)
        colorCheck("右上 半透明绿按 straight alpha 混", buf_a2, 5, 1, .{ 8, 136, 10 }, 4);
    }

    // ---- A3：内联 <style> 的 url() 用文档地址兜底 ----
    {
        std.debug.print("\n[A3] 内联 style 的 background-image（base 为空 → 文档地址兜底）\n", .{});
        var srv = FakeServer{ .entries = &.{
            .{ .url = "https://a.test/sub/bg.png", .bytes = small },
        } };
        host.img_fetcher = srv.fetcher();

        const html =
            "<html><body style=\"margin:0;padding:0\">" ++
            "<div style=\"width:20px;height:20px;background-image:url(bg.png)\"></div>" ++
            "</body></html>";
        const r1 = try renderPage(&c, doc_url, html);
        defer alloc.free(r1.buf);

        var t: [224]u8 = undefined;
        const s = std.fmt.bufPrint(&t, "请求 {s} · 加载 {d} · 画了 {d} 次", .{
            srv.lastUrl(), host.stats.images_loaded, host.stats.images_drawn,
        }) catch "?";
        ok(
            "相对地址按文档目录解开并加载",
            std.mem.eql(u8, srv.lastUrl(), "https://a.test/sub/bg.png") and host.stats.images_loaded >= 1,
            s,
        );
    }

    // ---- A4：解码即缩放 ----
    {
        std.debug.print("\n[A4] 解码即缩放（真 JPEG 1600x1200 四象限，stb + alpha 加权 box）\n", .{});
        var jb_buf: [1 << 20]u8 = undefined;
        const jpg_bytes: ?[]u8 = slurpFile("test/fixtures/jpeg_big.jpg", &jb_buf) catch |e| blk: {
            std.debug.print("[A4] 读夹具失败：{s}（先跑 make_big_jpeg.ps1）\n", .{@errorName(e)});
            break :blk @as(?[]u8, null);
        };
        if (jpg_bytes) |jb| {

            const head = gfx.imgdec.peekSize(jb) catch gfx.imgdec.Size{ .width = 0, .height = 0 };

            const big = gfx.imgdec.decodeScaledRGBA8(jb, 1024, 1024) catch |e| blk: {
                std.debug.print("[A4] 解码失败：{s}\n", .{@errorName(e)});
                break :blk @as(gfx.imgdec.Decoded, .{ .width = 0, .height = 0, .pixels = &.{} });
            };
            defer if (big.pixels.len > 0) big.deinit();

            var t: [224]u8 = undefined;
            const s = std.fmt.bufPrint(&t, "原图 {d}x{d} → 纹理 {d}x{d} · 像素 {d} B（全尺寸要 {d} B）", .{
                head.width, head.height, big.width, big.height, big.pixels.len, 1600 * 1200 * 4,
            }) catch "?";
            ok(
                "解到 1024x768 且省下 >50% 缓冲",
                big.width == 1024 and big.height == 768 and
                    big.pixels.len * 2 < 1600 * 1200 * 4,
                s,
            );
            ok("头部先量出原图尺寸（布局要用）", head.width == 1600 and head.height == 1200, "1600x1200");

            const quarter = gfx.imgdec.decodeScaledRGBA8(jb, 400, 400) catch |e| blk: {
                std.debug.print("[A4] 1/4 解码失败：{s}\n", .{@errorName(e)});
                break :blk @as(gfx.imgdec.Decoded, .{ .width = 0, .height = 0, .pixels = &.{} });
            };
            defer if (quarter.pixels.len > 0) quarter.deinit();
            var t2: [128]u8 = undefined;
            const s2 = std.fmt.bufPrint(&t2, "{d}x{d}（等比）", .{ quarter.width, quarter.height }) catch "?";
            ok("400x400 上限 → 400x300，比例不歪", quarter.width == 400 and quarter.height == 300, s2);

            // 象限颜色（有损 + 缩放，容差 25）
            const qw = quarter.width;
            const qh = quarter.height;
            const pxs = [4]Px{
                gfx.pixelAt(quarter.pixels, qw, qw / 4, qh / 4),
                gfx.pixelAt(quarter.pixels, qw, qw / 4 * 3, qh / 4),
                gfx.pixelAt(quarter.pixels, qw, qw / 4, qh / 4 * 3),
                gfx.pixelAt(quarter.pixels, qw, qw / 4 * 3, qh / 4 * 3),
            };
            var t3: [192]u8 = undefined;
            const s3 = std.fmt.bufPrint(&t3, "红 #{X:0>2}{X:0>2}{X:0>2} 绿 #{X:0>2}{X:0>2}{X:0>2} 蓝 #{X:0>2}{X:0>2}{X:0>2} 白 #{X:0>2}{X:0>2}{X:0>2}", .{
                pxs[0][0], pxs[0][1], pxs[0][2],
                pxs[1][0], pxs[1][1], pxs[1][2],
                pxs[2][0], pxs[2][1], pxs[2][2],
                pxs[3][0], pxs[3][1], pxs[3][2],
            }) catch "?";
            ok(
                "缩放后四象限颜色仍对（容差 25）",
                near(rgb(pxs[0]), .{ 200, 60, 30 }, 25) and
                    near(rgb(pxs[1]), .{ 30, 180, 90 }, 25) and
                    near(rgb(pxs[2]), .{ 40, 80, 220 }, 25) and
                    near(rgb(pxs[3]), .{ 240, 240, 240 }, 25),
                s3,
            );
        } else {
            ok("解码即缩放（缺夹具）", false, "test/fixtures/jpeg_big.jpg 不存在");
        }
    }

    // ---- A5：LRU 淘汰 ----
    {
        std.debug.print("\n[A5] LRU：上限调小，最久未用的真的被拆掉\n", .{});
        const big_png = try quadPngBytes(alloc, 512, 512);
        defer alloc.free(big_png);
        var srv = FakeServer{ .entries = &.{
            .{ .url = "https://a.test/lru1.png", .bytes = big_png },
            .{ .url = "https://a.test/lru2.png", .bytes = big_png },
        } };
        var b = images.Budget{};
        b.reset();

        const old_cap = host.img_cache.caps.cache_bytes;
        const old_live = host.img_cache.bytes_live;
        host.img_cache.caps.cache_bytes = old_live + 1536 * 1024; // 只装得下 1.5 张 512x512（每张 1 MB）

        const e1 = images.load(alloc, &host.img_cache, &b, srv.fetcher(), "https://a.test/p", "lru1.png", "");
        const e2 = images.load(alloc, &host.img_cache, &b, srv.fetcher(), "https://a.test/p", "lru2.png", "");
        var t: [224]u8 = undefined;
        const s = std.fmt.bufPrint(&t, "e1={s} e2={s} · 淘汰 {d} 次 · 存活 {d} B（上限 {d}）", .{
            if (e1 == null) "拆了" else "在",
            if (e2 == null) "拆了" else "在",
            host.img_cache.evictions,
            host.img_cache.bytes_live,
            host.img_cache.caps.cache_bytes,
        }) catch "?";
        ok(
            "第二张进来时把第一张淘汰掉",
            e1 != null and e2 != null and e1.? != e2.? and
                host.img_cache.evictions >= 1 and
                host.img_cache.bytes_live <= host.img_cache.caps.cache_bytes,
            s,
        );

        host.img_cache.caps.cache_bytes = old_cap;
    }

    // ---- A6：张数闸 ----
    {
        std.debug.print("\n[A6] 张数闸：到上限就不再发请求\n", .{});
        var srv = FakeServer{ .entries = &.{
            .{ .url = "https://b.test/g1.png", .bytes = small },
            .{ .url = "https://b.test/g2.png", .bytes = small },
        } };
        const f = srv.fetcher();
        var b = images.Budget{ .caps = .{ .max_images = 1 } };
        b.reset();

        // 用不同文档地址绕开跨页缓存，专门测「本页张数」
        const e1 = images.load(alloc, &host.img_cache, &b, f, "https://b.test/p", "g1.png", "");
        const hits_after_first = srv.hits;
        const e2 = images.load(alloc, &host.img_cache, &b, f, "https://b.test/p", "g2.png", "");
        var t: [192]u8 = undefined;
        const s = std.fmt.bufPrint(&t, "第一张 {s} · 第二张 last_skip={s} · 请求 {d}→{d}", .{
            if (e1 == null) "没拿到" else "拿到",
            b.last_skip.label(),
            hits_after_first,
            srv.hits,
        }) catch "?";
        ok(
            "第 2 张被 too_many 挡下且不发请求",
            e1 != null and e2 == null and b.last_skip == .too_many and srv.hits == hits_after_first,
            s,
        );
    }

    // ---- A7：30 张图的页 ----
    {
        std.debug.print("\n[A7] 30 张图的一页：加载到上限就停，槽位够用\n", .{});
        var items: [30]Item = undefined;
        var urls: [30][64]u8 = undefined;
        for (&items, 0..) |*it, i| {
            const u = try std.fmt.bufPrint(&urls[i], "https://a.test/m/{d}.png", .{i});
            it.* = .{ .url = u, .bytes = small };
        }
        var srv = FakeServer{ .entries = &items };
        host.img_fetcher = srv.fetcher();

        var html_buf: [4096]u8 = undefined;
        var n: usize = 0;
        const head = "<html><body style=\"margin:0;padding:0\">";
        @memcpy(html_buf[0..head.len], head);
        n += head.len;
        for (0..30) |i| {
            const piece = std.fmt.bufPrint(html_buf[n..], "<img src=\"{d}.png\" style=\"display:block\">", .{i}) catch break;
            n += piece.len;
        }
        const tail = "</body></html>";
        @memcpy(html_buf[n..][0..tail.len], tail);
        n += tail.len;

        // stats 是全程累计的，这里必须取差值，否则会被前几段污染
        const s0 = host.stats;
        const r1 = try renderPage(&c, "https://a.test/m/page.html", html_buf[0..n]);
        defer alloc.free(r1.buf);

        const d_loaded = host.stats.images_loaded - s0.images_loaded;
        const d_skipped = host.stats.image_skipped - s0.image_skipped;
        const d_drawn = host.stats.images_drawn - s0.images_drawn;
        const d_miss = host.stats.image_slot_miss - s0.image_slot_miss;
        var t: [224]u8 = undefined;
        const s = std.fmt.bufPrint(&t, "本页加载 {d}/{d} 张 · 跳过 {d} · 画 {d} 次 · 槽位没分到 {d} 次 · 请求 {d}", .{
            d_loaded, page.max_images, d_skipped, d_drawn, d_miss, srv.hits,
        }) catch "?";
        ok(
            "加载封顶、跳过记账、贴图槽不错绑",
            d_loaded == page.max_images and
                d_skipped == 30 - page.max_images and
                d_drawn == page.max_images and
                d_miss == 0,
            s,
        );
    }

    // ---- 缓存总账 ----
    {
        std.debug.print("\n[cache] 条目 {d} · 纹理 {d} B · 解码 {d} 次 · 失败 {d} · 淘汰 {d}\n", .{
            host.img_cache.count(),
            host.img_cache.bytes_live,
            host.img_cache.decodes,
            host.img_cache.decode_failures,
            host.img_cache.evictions,
        });
    }

    // ---- B 段：真站（可选）----
    {
        const env = try pickEnv(alloc, "FUN_IMG_URL");
        if (env) |url| {
            defer alloc.free(url);
            std.debug.print("\n[B] 真站 {s}\n", .{url});
            var resp = net.http.fetch(alloc, url, .{ .timeout_ms = 15000, .max_bytes = 8 << 20 }) catch |e| {
                std.debug.print("[B] 抓首页失败：{s}，跳过\n", .{@errorName(e)});
                return;
            };
            defer resp.deinit();
            const t_open = gfx.nowNs();
            const r1 = try renderPage(&c, url, resp.bytes);
            const dt_ms = @divTrunc(gfx.nowNs() - t_open, 1_000_000);
            alloc.free(r1.buf);

            std.debug.print("[B] 页高 {d}px · 开页 {d} ms（含图片同步抓取）· 图元 {d}\n", .{
                r1.height, dt_ms, r1.shapes,
            });
            std.debug.print("[B] 图片：看到 {d} · 加载 {d} · 跳过 {d} · 失败 {d} · 下载 {d} B · 抓 {d} ms · 解 {d} ms\n", .{
                host.stats.images_seen,
                host.stats.images_loaded,
                host.stats.image_skipped,
                host.stats.image_failed,
                host.stats.image_bytes,
                host.stats.image_fetch_ms,
                host.stats.image_decode_ms,
            });
            std.debug.print("[B] 缓存：条目 {d} · 纹理 {d} B\n", .{
                host.img_cache.count(), host.img_cache.bytes_live,
            });
        } else {
            std.debug.print("\n[B] 跳过真站段（没设 FUN_IMG_URL）\n", .{});
        }
    }

    std.debug.print("\n[img] RESULT: {s}  {d}/{d} 命中\n", .{
        if (g_fail == 0) "OK" else "FAIL", g_ok, g_ok + g_fail,
    });
    if (g_fail != 0) std.process.exit(1);
}

// ---- 读夹具（Zig 0.17 顶层 std.fs 没有 cwd()/readFileAlloc，探针直接用 libc stdio）----
extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, f: ?*anyopaque) usize;
extern fn fseek(f: ?*anyopaque, off: c_long, whence: c_int) c_int;
extern fn ftell(f: ?*anyopaque) c_long;
extern fn fclose(f: ?*anyopaque) c_int;

var g_path_buf: [512]u8 = undefined;

fn toCString(s: []const u8) [*:0]const u8 {
    const n = @min(s.len, g_path_buf.len - 1);
    @memcpy(g_path_buf[0..n], s[0..n]);
    g_path_buf[n] = 0;
    return @ptrCast(&g_path_buf[0]);
}

fn slurpFile(path: []const u8, out: []u8) ![]u8 {
    const f = fopen(toCString(path), "rb") orelse return error.OpenFailed;
    defer _ = fclose(f);
    if (fseek(f, 0, 2) != 0) return error.SeekFailed; // 2 = SEEK_END
    const size = ftell(f);
    if (size < 0) return error.TellFailed;
    if (@as(usize, @intCast(size)) > out.len) return error.TooBig;
    if (fseek(f, 0, 0) != 0) return error.SeekFailed; // 0 = SEEK_SET
    const got = fread(out.ptr, 1, @intCast(size), f);
    return out[0..got];
}
