// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T26-A 探针：`<script type="module">` 必须真跑，`import` 必须真解析。
//!
//! 不联网：模块加载器是进程内的一张表 —— 这同时把「normalize 拼出来的名字」
//! 钉住了（名字错了表就查不到，段就失败）。整条链路：runAll 分流 → evalModuleCode
//! → JS_ResolveModule → modNormalize/modLoad → 模块求值。

const std = @import("std");
const zf = @import("fun_canvas");
const script_mod = @import("script");

var g_txt_n: usize = 0;
var g_txt: [64][96]u8 = undefined;

fn cbCreateFont(user: ?*anyopaque, desc: [*c]const zf.fun_font_desc, out: [*c]zf.fun_font_metrics) callconv(.c) usize {
    _ = user;
    _ = desc;
    out.*.ascent = 12;
    out.*.descent = 4;
    out.*.height = 16;
    out.*.x_height = 8;
    return 1;
}

fn cbDeleteFont(user: ?*anyopaque, font: usize) callconv(.c) void {
    _ = user;
    _ = font;
}

fn cbTextWidth(user: ?*anyopaque, text: [*c]const u8, font: usize) callconv(.c) f32 {
    _ = user;
    _ = font;
    const s = std.mem.span(text);
    return @as(f32, @floatFromInt(s.len)) * 8.0;
}

fn cbDrawText(user: ?*anyopaque, text: [*c]const u8, font: usize, color: zf.fun_color, pos: zf.fun_rect, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
    const s = std.mem.span(text);
    if (g_txt_n < g_txt.len) {
        const n = @min(s.len, g_txt[0].len);
        @memcpy(g_txt[g_txt_n][0..n], s[0..n]);
        g_txt[g_txt_n][n] = 0;
        g_txt_n += 1;
    }
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = layer;
    _ = color;
    _ = clip;
}

fn cbBorders(user: ?*anyopaque, borders: [*c]const zf.fun_borders, pos: zf.fun_rect, is_root: i32, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = borders;
    _ = pos;
    _ = is_root;
    _ = clip;
}

fn cbViewport(user: ?*anyopaque, out_w: [*c]i32, out_h: [*c]i32) callconv(.c) void {
    _ = user;
    out_w.* = 800;
    out_h.* = 600;
}

fn cbDefaultFontSize(user: ?*anyopaque) callconv(.c) f32 {
    _ = user;
    return 16;
}

fn cbDefaultFontName(user: ?*anyopaque) callconv(.c) [*c]const u8 {
    _ = user;
    return "Segoe UI";
}

// ---------------- 进程内模块表 ----------------

const Table = struct {
    name: []const u8,
    code: []const u8,
};

const table = [_]Table{
    .{ .name = "http://probe.local/sub.js", .code = "export const v = 7;\n" },
    .{ .name = "http://probe.local/dep.js", .code =
    \\import { v } from "./sub.js";
    \\export const D = v + 10;
    \\globalThis.__dep = v + 10;
    },
};

var g_req: [8][96]u8 = undefined;
var g_req_n: usize = 0;

fn fakeLoad(ctx: ?*anyopaque, src: []const u8) ?[]u8 {
    _ = ctx;
    if (g_req_n < g_req.len) {
        const n = @min(src.len, g_req[0].len);
        @memcpy(g_req[g_req_n][0..n], src[0..n]);
        g_req[g_req_n][n] = 0;
        g_req_n += 1;
    }
    for (table) |t| {
        if (std.mem.eql(u8, t.name, src)) {
            const p = std.heap.page_allocator.alloc(u8, t.code.len) catch return null;
            @memcpy(p, t.code);
            return p;
        }
    }
    return null;
}

fn fakeFree(ctx: ?*anyopaque, code: []u8) void {
    _ = ctx;
    std.heap.page_allocator.free(code);
}

fn fail(msg: []const u8, err: []const u8) noreturn {
    std.debug.print("T26-A module: FAIL ({s}) err='{s}'\n", .{ msg, err });
    std.process.exit(1);
}

fn reqStr(i: usize) []const u8 {
    const p: [*:0]const u8 = @ptrCast(&g_req[i]);
    return std.mem.span(p);
}

pub fn main() !void {
    var host = std.mem.zeroes(zf.fun_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.draw_solid_fill = &cbSolidFill;
    host.draw_borders = &cbBorders;
    host.get_viewport = &cbViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.fun_canvas_create(&host);
    if (canvas == null) return error.NoCanvas;
    defer zf.fun_canvas_destroy(canvas);
    zf.fun_canvas_set_viewport(canvas, 800, 600);

    const doc_url = "http://probe.local/index.html";
    script_mod.setDocUrl(doc_url);

    const html =
        \\<html><body>
        \\<div id="box">t26a</div>
        \\<script>globalThis.__classic = 1;</script>
        \\<script type="module">
        \\import { v } from "./sub.js";
        \\export const MOD = 1;
        \\globalThis.__mod = v * 2;
        \\</script>
        \\<script type="module" src="dep.js"></script>
        \\</body></html>
    ;

    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.NoDoc;
    defer zf.fun_doc_destroy(doc);

    var sc = script_mod.Script.init(doc);
    defer sc.deinit();
    if (!sc.ok) fail("bridge install", sc.lastError());

    const loader = script_mod.Loader{
        .ctx = null,
        .load = &fakeLoad,
        .free = &fakeFree,
    };
    script_mod.setModuleContext(loader, doc_url);

    const ran = sc.runAll(html, loader);
    std.debug.print("scripts ran = {d} (want 3), external = {d}, skipped = {d}\n", .{ ran, sc.external, sc.skipped });
    if (ran != 3) fail("three scripts did not run", sc.lastError());

    // 加载器看到的模块名必须是 normalize 拼出来的绝对地址
    std.debug.print("loader requests = {d}\n", .{g_req_n});
    var i: usize = 0;
    while (i < g_req_n) : (i += 1) std.debug.print("  req[{d}] = {s}\n", .{ i, reqStr(i) });
    var saw_sub: usize = 0;
    var saw_dep: usize = 0;
    i = 0;
    while (i < g_req_n) : (i += 1) {
        const s = reqStr(i);
        if (std.mem.eql(u8, s, "http://probe.local/sub.js")) saw_sub += 1;
        if (std.mem.eql(u8, s, "http://probe.local/dep.js")) saw_dep += 1;
    }
    if (saw_dep != 1) fail("dep.js should be fetched exactly once (module name must be absolute)", "");
    // sub.js 被两个入口模块 import，模块表里只该编译一次
    if (saw_sub != 1) fail("sub.js should be loaded exactly once (shared module instance)", "");

    // 模块真求值了：classic / 内联 module / 外链 module 三个赋值都在
    var buf: [256]u8 = undefined;
    const vals = sc.evalStr("(function(){ var a=[globalThis.__classic,globalThis.__mod,globalThis.__dep]; return a.join(','); })()", &buf);
    std.debug.print("globals = '{s}' (want 1,14,17)\n", .{vals});
    if (!std.mem.eql(u8, vals, "1,14,17")) fail("module side effects missing", sc.lastError());

    // 模块是独立作用域：`export const MOD` 不许泄漏成全局（classic 会泄漏）
    const leak = sc.evalInt("(typeof MOD === 'undefined') ? 1 : 0");
    std.debug.print("MOD leaked to global? {s}\n", .{if (leak == 1) "no" else "YES"});
    if (leak != 1) fail("module scope leaked", "");

    // 负例 1：模块表里没有的地址 -> 该段失败，但页面不崩，错因可读
    const html2 =
        \\<html><body><div id="b">x</div>
        \\<script type="module" src="missing.js"></script>
        \\</body></html>
    ;
    const doc2 = zf.fun_doc_create(canvas, html2.ptr, @intCast(html2.len)) orelse return error.NoDoc;
    defer zf.fun_doc_destroy(doc2);
    var sc2 = script_mod.Script.init(doc2);
    defer sc2.deinit();
    script_mod.setModuleContext(loader, doc_url);
    const ran2 = sc2.runAll(html2, loader);
    std.debug.print("missing module: ran = {d} (want 0), skipped = {d} (want 1), err = '{s}'\n", .{ ran2, sc2.skipped, sc2.lastError() });
    if (ran2 != 0) fail("missing module should not count as ran", "");
    // 抓不到源码 = 跳过，但必须计数（不能静默）
    if (sc2.skipped != 1) fail("missing module should be counted as skipped", "");

    // 负例 2：裸模块名（npm 那种）我们没有，必须报错而不是当成 `<script src>` 乱抓
    const html3 =
        \\<html><body>
        \\<script type="module">import x from "fs"; globalThis.__bare = 1;</script>
        \\</body></html>
    ;
    const doc3 = zf.fun_doc_create(canvas, html3.ptr, @intCast(html3.len)) orelse return error.NoDoc;
    defer zf.fun_doc_destroy(doc3);
    var sc3 = script_mod.Script.init(doc3);
    defer sc3.deinit();
    script_mod.setModuleContext(loader, doc_url);
    const ran3 = sc3.runAll(html3, loader);
    const bare = sc3.evalInt("(typeof __bare === 'undefined') ? 0 : 1");
    std.debug.print("bare specifier: ran = {d} (want 0), __bare = {d} (want 0), err = '{s}'\n", .{ ran3, bare, sc3.lastError() });
    if (ran3 != 0 or bare != 0) fail("bare specifier should fail cleanly", "");

    std.debug.print("T26-A module probe: PASS\n", .{});
}
