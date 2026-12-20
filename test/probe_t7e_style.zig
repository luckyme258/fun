// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E B 级探针：样式真的生效吗
//
// 验收（docs/T7-E-DOM绑定规格.md 第 9 节 B 级）：
//   1. 内联 style 的 backgroundColor / color / fontSize / border 能被引擎认出来
//      —— 依据是宿主回调收到了对应的纯色填充、文字颜色、字号、边框宽度；
//   2. 节点挂上树之后**再改颜色**，第二次绘制必须变——证明走的是
//      fun_node_set_attr 直连，不是整段重写；
//   3. className / classList 的口径与 attribute 一致；
//   4. textContent 整体替换后文字真的变了。
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");

var g_fills: [64][4]u8 = undefined;
var g_fill_n: usize = 0;

const Txt = struct {
    rgba: [4]u8 = .{ 0, 0, 0, 0 },
    size: u32 = 0,
    buf: [64]u8 = undefined,
    len: usize = 0,
};
var g_txts: [64]Txt = undefined;
var g_txt_n: usize = 0;

var g_border_w: [16]f32 = undefined;
var g_border_rgba: [16][4]u8 = undefined;
var g_border_n: usize = 0;

fn resetRecords() void {
    g_fill_n = 0;
    g_txt_n = 0;
    g_border_n = 0;
}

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
    // 把字号编码进句柄，draw_text 时再取回来（B 级只验数字，不做真字形）
    return @as(usize, @intFromFloat(size * 16));
}

fn cbDeleteFont(user: ?*anyopaque, font: usize) callconv(.c) void {
    _ = user;
    _ = font;
}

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
    _ = pos;
    _ = clip;
    if (g_txt_n >= g_txts.len) return;
    const t = &g_txts[g_txt_n];
    t.rgba = .{ color.r, color.g, color.b, color.a };
    t.size = @intCast(font / 16);
    t.len = 0;
    if (text != null) {
        const s = std.mem.span(text);
        const n = @min(s.len, t.buf.len);
        @memcpy(t.buf[0..n], s[0..n]);
        t.len = n;
    }
    g_txt_n += 1;
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = layer;
    _ = clip;
    if (g_fill_n >= g_fills.len) return;
    g_fills[g_fill_n] = .{ color.r, color.g, color.b, color.a };
    g_fill_n += 1;
}

fn cbBorders(user: ?*anyopaque, borders: [*c]const zf.fun_borders, pos: zf.fun_rect, is_root: i32, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = pos;
    _ = is_root;
    _ = clip;
    if (borders == null or g_border_n >= g_border_w.len) return;
    g_border_w[g_border_n] = borders.*.top.width;
    const col = borders.*.top.color;
    g_border_rgba[g_border_n] = .{ col.r, col.g, col.b, col.a };
    g_border_n += 1;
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

fn dumpException(ctx: ?*c.JSContext, label: []const u8) void {
    var buf: [512]u8 = undefined;
    const msg = bridge.lastExceptionText(ctx, &buf);
    std.debug.print("[{s}] threw: {s}\n", .{ label, msg });
}

fn evalInt(ctx: ?*c.JSContext, label: []const u8, script: []const u8) i32 {
    const r = c.JS_Eval(ctx, script.ptr, script.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(r)) {
        dumpException(ctx, label);
        c.JS_FreeValue(ctx, r);
        return -1;
    }
    var n: i32 = 0;
    _ = c.JS_ToInt32(ctx, &n, r);
    c.JS_FreeValue(ctx, r);
    return n;
}

fn dumpRecords(tag: []const u8) void {
    std.debug.print("--- {s} ---\n", .{tag});
    var i: usize = 0;
    while (i < g_fill_n) : (i += 1) {
        std.debug.print("  fill[{d}] = #{X:0>2}{X:0>2}{X:0>2} a={d}\n", .{ i, g_fills[i][0], g_fills[i][1], g_fills[i][2], g_fills[i][3] });
    }
    i = 0;
    while (i < g_txt_n) : (i += 1) {
        const t = g_txts[i];
        std.debug.print("  text[{d}] = \"{s}\" size={d} color=#{X:0>2}{X:0>2}{X:0>2}\n", .{ i, t.buf[0..t.len], t.size, t.rgba[0], t.rgba[1], t.rgba[2] });
    }
    i = 0;
    while (i < g_border_n) : (i += 1) {
        std.debug.print("  border[{d}] w={d} color=#{X:0>2}{X:0>2}{X:0>2}\n", .{ i, g_border_w[i], g_border_rgba[i][0], g_border_rgba[i][1], g_border_rgba[i][2] });
    }
}

fn hasFill(rgba: [4]u8) bool {
    var i: usize = 0;
    while (i < g_fill_n) : (i += 1) {
        if (g_fills[i][0] == rgba[0] and g_fills[i][1] == rgba[1] and g_fills[i][2] == rgba[2]) return true;
    }
    return false;
}

fn hasTextColorSize(rgba: [4]u8, size: u32) bool {
    var i: usize = 0;
    while (i < g_txt_n) : (i += 1) {
        const t = g_txts[i];
        if (t.rgba[0] == rgba[0] and t.rgba[1] == rgba[1] and t.rgba[2] == rgba[2] and t.size == size) return true;
    }
    return false;
}

fn hasBorder(w: f32, rgba: [4]u8) bool {
    var i: usize = 0;
    while (i < g_border_n) : (i += 1) {
        if (g_border_w[i] == w and g_border_rgba[i][0] == rgba[0] and g_border_rgba[i][1] == rgba[1] and g_border_rgba[i][2] == rgba[2]) return true;
    }
    return false;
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

    const html = "<html><head><title>t7e-style</title></head><body></body></html>";
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len));
    if (doc == null) return error.NoDoc;
    defer zf.fun_doc_destroy(doc);

    const rt = c.JS_NewRuntime();
    if (rt == null) return error.NoRuntime;
    defer c.JS_FreeRuntime(rt);
    const ctx = c.JS_NewContext(rt);
    if (ctx == null) return error.NoContext;
    defer c.JS_FreeContext(ctx);

    if (!bridge.install(ctx, doc)) {
        dumpException(ctx, "install");
        return error.BridgeFailed;
    }

    // 1. 建一个带样式与边框的块，挂上树
    const build =
        \\var d = document.createElement('div');
        \\d.className = 'box';
        \\d.style.backgroundColor = '#3366CC';
        \\d.style.color = '#00AA00';
        \\d.style.fontSize = '28px';
        \\d.style.border = '4px solid #CC0000';
        \\d.style.padding = '10px';
        \\d.textContent = 'Styled';
        \\document.body.appendChild(d);
        \\d.__p > 0 ? 1 : 0
    ;
    if (evalInt(ctx, "build", build) != 1) {
        std.debug.print("T7-E style: FAIL (node has no pointer)\n", .{});
        std.process.exit(1);
    }

    resetRecords();
    _ = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    dumpRecords("draw 1");

    const green = [4]u8{ 0x00, 0xAA, 0x00, 0xFF };
    const blue = [4]u8{ 0x33, 0x66, 0xCC, 0xFF };
    const red_border = [4]u8{ 0xCC, 0x00, 0x00, 0xFF };
    const red_text = [4]u8{ 0xFF, 0x00, 0x00, 0xFF };

    if (!hasFill(blue)) {
        std.debug.print("T7-E style: FAIL (no background #3366CC)\n", .{});
        std.process.exit(1);
    }
    if (!hasTextColorSize(green, 28)) {
        std.debug.print("T7-E style: FAIL (no text with #00AA00 at 28px)\n", .{});
        std.process.exit(1);
    }
    if (!hasBorder(4, red_border)) {
        std.debug.print("T7-E style: FAIL (no 4px border #CC0000)\n", .{});
        std.process.exit(1);
    }

    // 2. 挂上树之后再改颜色：必须走直连 set_attr，第二次绘制要变
    const recolour =
        \\var d = document.body.children[0];
        \\d.style.color = '#FF0000';
        \\1
    ;
    if (evalInt(ctx, "recolour", recolour) != 1) {
        std.debug.print("T7-E style: FAIL (recolour script)\n", .{});
        std.process.exit(1);
    }

    resetRecords();
    _ = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    dumpRecords("draw 2");

    if (!hasTextColorSize(red_text, 28)) {
        std.debug.print("T7-E style: FAIL (text colour did not change to #FF0000)\n", .{});
        std.process.exit(1);
    }

    // 3. className / classList 口径
    const cls =
        \\(function(){
        \\  var d = document.body.children[0];
        \\  var ok = 0;
        \\  if (d.classList.contains('box')) ok |= 1;
        \\  d.classList.add('active');
        \\  if (d.className === 'box active') ok |= 2;
        \\  d.classList.toggle('active');
        \\  if (d.className === 'box') ok |= 4;
        \\  return ok;
        \\})()
    ;
    const cls_rc = evalInt(ctx, "classlist", cls);
    if (cls_rc != 7) {
        std.debug.print("T7-E style: FAIL (classList ok={d}, want 7)\n", .{cls_rc});
        std.process.exit(1);
    }

    // 4. 整体替换文本
    const retitle =
        \\var d = document.body.children[0];
        \\d.textContent = 'Changed';
        \\1
    ;
    if (evalInt(ctx, "retitle", retitle) != 1) {
        std.debug.print("T7-E style: FAIL (retitle script)\n", .{});
        std.process.exit(1);
    }

    resetRecords();
    _ = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    dumpRecords("draw 3");

    var found_changed = false;
    var i: usize = 0;
    while (i < g_txt_n) : (i += 1) {
        const t = g_txts[i];
        if (std.mem.indexOf(u8, t.buf[0..t.len], "Changed") != null) found_changed = true;
    }
    if (!found_changed) {
        std.debug.print("T7-E style: FAIL (text did not change to Changed)\n", .{});
        std.process.exit(1);
    }

    std.debug.print("T7-E style probe: PASS\n", .{});
}
