// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E DOM 探针（A 级）：JS 建树 -> 真实排版 -> 出字
//
// 判定标准（docs/T7-E-DOM绑定规格.md 第 9 节 A 级）：
//   JS 里 document.createElement('div'); div.textContent = 'Hello';
//   document.body.appendChild(div);
//   跑完 render + draw 之后，宿主回调里必须收到 "Hello" 这个字符串。
//
// 宿主只填三个回调（字体度量 / 文字宽度 / draw_text），其余留 NULL——
// 按 canvas.h 的约定，NULL 就是「不支持，静默跳过」，不影响本用例。
//
// 输出全 ASCII，避免 PowerShell 5.1 编码坑。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");

// ---------------------------------------------------------------------------
// draw_text 记录器：把收到的文字片段存下来，最后一起看
// ---------------------------------------------------------------------------
const MAX_TEXT = 256;
const MAX_TEXT_LEN = 256;

var g_texts: [MAX_TEXT][MAX_TEXT_LEN]u8 = undefined;
var g_text_lens: [MAX_TEXT]usize = undefined;
var g_text_n: usize = 0;

fn recordText(s: []const u8) void {
    if (g_text_n >= MAX_TEXT) return;
    const n = @min(s.len, MAX_TEXT_LEN);
    @memcpy(g_texts[g_text_n][0..n], s[0..n]);
    g_text_lens[g_text_n] = n;
    g_text_n += 1;
}

fn recordCStr(s: [*c]const u8) void {
    if (s == null) {
        recordText("<null>");
        return;
    }
    recordText(std.mem.span(s));
}

// ---------------------------------------------------------------------------
// 宿主回调
// ---------------------------------------------------------------------------
fn cbCreateFont(user: ?*anyopaque, desc: [*c]const zf.fun_font_desc, out: [*c]zf.fun_font_metrics) callconv(.c) usize {
    _ = user;
    var size: f32 = 16;
    if (desc != null and desc.*.size > 0) size = desc.*.size;
    out.* = .{
        .font_size = size,
        .height = size * 1.2,
        .ascent = size * 0.88,
        .descent = size * 0.32,
        .x_height = size * 0.5,
        .ch_width = size * 0.5,
        .line_height = size * 1.2,
        .sub_shift = size * 0.25,
        .super_shift = -size * 0.25,
        .draw_spaces = 1,
    };
    return 1;
}

fn cbDeleteFont(user: ?*anyopaque, font: usize) callconv(.c) void {
    _ = user;
    _ = font;
}

// 每码点 8px，够排版用（A 级不看画质）
fn cbTextWidth(user: ?*anyopaque, text: [*c]const u8, font: usize) callconv(.c) f32 {
    _ = user;
    _ = font;
    if (text == null) return 0;
    const s = std.mem.span(text);
    var n: f32 = 0;
    for (s) |b| {
        if ((b & 0xC0) != 0x80) n += 1;
    }
    return n * 8;
}

fn cbDrawText(user: ?*anyopaque, text: [*c]const u8, font: usize, color: zf.fun_color, pos: zf.fun_rect, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
    recordCStr(text);
}

fn cbGetViewport(user: ?*anyopaque, out_w: [*c]i32, out_h: [*c]i32) callconv(.c) void {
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

// ---------------------------------------------------------------------------
// 主流程
// ---------------------------------------------------------------------------
fn dumpException(ctx: ?*c.JSContext, label: []const u8) void {
    var buf: [512]u8 = undefined;
    const msg = bridge.lastExceptionText(ctx, &buf);
    std.debug.print("[{s}] threw: {s}\n", .{ label, msg });
}

pub fn main() !void {
    // 1. 宿主 + 画布 + 空文档
    var host = std.mem.zeroes(zf.fun_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.get_viewport = &cbGetViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.fun_canvas_create(&host);
    if (canvas == null) {
        std.debug.print("canvas create failed\n", .{});
        return error.NoCanvas;
    }
    defer zf.fun_canvas_destroy(canvas);
    zf.fun_canvas_set_viewport(canvas, 800, 600);

    const html = "<html><head><title>t7e</title></head><body></body></html>";
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len));
    if (doc == null) {
        std.debug.print("doc create failed\n", .{});
        return error.NoDoc;
    }
    defer zf.fun_doc_destroy(doc);

    // 2. JS 引擎 + 桥
    const rt = c.JS_NewRuntime();
    if (rt == null) return error.NoRuntime;
    defer c.JS_FreeRuntime(rt);
    const ctx = c.JS_NewContext(rt);
    if (ctx == null) return error.NoContext;
    defer c.JS_FreeContext(ctx);

    if (!bridge.install(ctx, doc)) {
        std.debug.print("bridge install failed\n", .{});
        dumpException(ctx, "install");
        return error.BridgeFailed;
    }
    std.debug.print("bridge installed\n", .{});

    // 3. 跑测试脚本
    const script =
        \\var d = document.createElement('div');
        \\d.textContent = 'Hello';
        \\document.body.appendChild(d);
        \\var n = document.createElement('span');
        \\n.textContent = ' world';
        \\document.body.appendChild(n);
        \\document.body.textContent.length;
    ;
    const r = c.JS_Eval(ctx, script.ptr, script.len, "case_a.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(r)) {
        dumpException(ctx, "case_a");
        return error.ScriptFailed;
    }
    var rc: i32 = 0;
    _ = c.JS_ToInt32(ctx, &rc, r);
    c.JS_FreeValue(ctx, r);
    std.debug.print("script ok, body text length = {d}\n", .{rc});

    // 4. 排版 + 绘制（绘制过程中宿主会收到 draw_text）
    const page_h = zf.fun_doc_render(doc, 800);
    std.debug.print("page height = {d}\n", .{@as(i32, @intFromFloat(page_h))});
    zf.fun_doc_draw(doc, 0, 0, null);

    // 5. 对账：有没有收到 "Hello"
    std.debug.print("draw_text count = {d}\n", .{g_text_n});
    var found_hello = false;
    var found_world = false;
    var i: usize = 0;
    while (i < g_text_n) : (i += 1) {
        const s = g_texts[i][0..g_text_lens[i]];
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, s });
        if (std.mem.indexOf(u8, s, "Hello") != null) found_hello = true;
        if (std.mem.indexOf(u8, s, "world") != null) found_world = true;
    }

    if (!found_hello) {
        std.debug.print("T7-E dom probe: FAIL (no Hello)\n", .{});
        std.process.exit(1);
    }
    if (!found_world) {
        std.debug.print("T7-E dom probe: FAIL (no world)\n", .{});
        std.process.exit(1);
    }
    std.debug.print("T7-E dom probe: PASS\n", .{});
}
