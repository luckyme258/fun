// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E 探针：Element.getBoundingClientRect + window.getComputedStyle
//
// 验收：
//   1. getComputedStyle 能从 litehtml 的计算样式里拿到真值（display / color /
//      background-color / font-size / width / font-style / opacity），
//      颜色按浏览器的口径归一化成 rgb()；
//   2. 不认识的属性回 ""（getPropertyValue 的空值语义），驼峰直读也认；
//   3. getBoundingClientRect 返回的盒子 = litehtml 的 placement（文档坐标），
//      滚动量为 0 时两者必须逐位相等；right/bottom = x+w / y+h；
//   4. bridge.setScroll 注入滚动量之后，rect 只平移、placement 不动——证明
//      视口换了算的是换算，不是重新布局。
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");

var g_fill_n: usize = 0;
var g_txt_n: usize = 0;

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
    _ = text;
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
    g_txt_n += 1;
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = layer;
    _ = color;
    _ = clip;
    g_fill_n += 1;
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

fn dumpException(ctx: ?*c.JSContext, label: []const u8) void {
    var buf: [512]u8 = undefined;
    const msg = bridge.lastExceptionText(ctx, &buf);
    std.debug.print("[{s}] threw: {s}\n", .{ label, msg });
}

// 跑一段 JS，把结果（ToCString）抄进 out，返回长度
fn evalStr(ctx: ?*c.JSContext, label: []const u8, script: []const u8, out: []u8) []const u8 {
    const r = c.JS_Eval(ctx, script.ptr, script.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(r)) {
        dumpException(ctx, label);
        c.JS_FreeValue(ctx, r);
        return out[0..0];
    }
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, r, false);
    c.JS_FreeValue(ctx, r);
    if (s == null) return out[0..0];
    defer c.JS_FreeCString(ctx, s);
    const n = @min(len, out.len);
    @memcpy(out[0..n], s[0..n]);
    return out[0..n];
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

    const html = "<html><head><title>t7e-rect</title></head><body></body></html>";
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

    var buf: [1024]u8 = undefined;

    // 1. 建一个量测目标：定宽定高、带颜色和字号
    const build =
        \\(function(){
        \\  var d = document.createElement('div');
        \\  d.style.width = '200px';
        \\  d.style.height = '40px';
        \\  d.style.backgroundColor = '#3366CC';
        \\  d.style.color = '#00AA00';
        \\  d.style.fontSize = '28px';
        \\  d.style.fontStyle = 'italic';
        \\  d.textContent = 'Rect';
        \\  document.body.appendChild(d);
        \\  return d.__p > 0 ? 1 : 0;
        \\})()
    ;
    const built = evalStr(ctx, "build", build, &buf);
    if (built.len != 1 or built[0] != '1') {
        std.debug.print("T7-E rect: FAIL (node has no pointer, got '{s}')\n", .{built});
        std.process.exit(1);
    }

    _ = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);

    // 2. 计算样式
    const cs_js =
        \\(function(){
        \\  var d = document.body.children[0];
        \\  var cs = getComputedStyle(d);
        \\  return [
        \\    cs.getPropertyValue('display'),
        \\    cs.getPropertyValue('color'),
        \\    cs.getPropertyValue('background-color'),
        \\    cs.getPropertyValue('font-size'),
        \\    cs.getPropertyValue('width'),
        \\    cs.getPropertyValue('font-style'),
        \\    cs.opacity,
        \\    cs.backgroundColor,
        \\    JSON.stringify(cs.getPropertyValue('nope-xyz'))
        \\  ].join('|');
        \\})()
    ;
    const cs = evalStr(ctx, "computed", cs_js, &buf);
    std.debug.print("computed = {s}\n", .{cs});

    if (std.mem.indexOf(u8, cs, "display=block") == null and !std.mem.startsWith(u8, cs, "block|")) {
        std.debug.print("T7-E rect: FAIL (display is not block)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, cs, "rgb(0, 170, 0)") == null) {
        std.debug.print("T7-E rect: FAIL (color is not rgb(0, 170, 0))\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, cs, "rgb(51, 102, 204)") == null) {
        std.debug.print("T7-E rect: FAIL (background-color is not rgb(51, 102, 204))\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, cs, "28px") == null) {
        std.debug.print("T7-E rect: FAIL (font-size is not 28px)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, cs, "200px") == null) {
        std.debug.print("T7-E rect: FAIL (width is not 200px)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, cs, "italic") == null) {
        std.debug.print("T7-E rect: FAIL (font-style is not italic)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, cs, "\"\"") == null) {
        std.debug.print("T7-E rect: FAIL (unknown property is not empty string)\n", .{});
        std.process.exit(1);
    }

    // 3. 矩形：滚动量为 0 时视口坐标 == 文档坐标
    const rect_js =
        \\(function(){
        \\  var d = document.body.children[0];
        \\  var r = d.getBoundingClientRect();
        \\  var pl = __fun_place(d).split(',');
        \\  var ok = 0;
        \\  if (r.width > 0 && r.height > 0) ok |= 1;
        \\  if (Math.abs(r.right - (r.x + r.width)) < 0.001) ok |= 2;
        \\  if (Math.abs(r.bottom - (r.y + r.height)) < 0.001) ok |= 4;
        \\  if (Math.abs(r.x - +pl[0]) < 0.001) ok |= 8;
        \\  if (Math.abs(r.y - +pl[1]) < 0.001) ok |= 16;
        \\  if (d.getClientRects().length === 1) ok |= 32;
        \\  return 'ok=' + ok + ';rect=' + [r.x, r.y, r.width, r.height].join(',')
        \\    + ';place=' + pl.join(',') + ';scroll=' + scrollX + ',' + scrollY;
        \\})()
    ;
    const rect = evalStr(ctx, "rect", rect_js, &buf);
    std.debug.print("rect0 = {s}\n", .{rect});
    if (std.mem.indexOf(u8, rect, "ok=63") == null) {
        std.debug.print("T7-E rect: FAIL (rect assertions, want ok=63)\n", .{});
        std.process.exit(1);
    }

    // 4. 注入滚动量：rect 只平移，placement 不动
    bridge.setScroll(0, 40);
    const shift_js =
        \\(function(){
        \\  var d = document.body.children[0];
        \\  var r = d.getBoundingClientRect();
        \\  var pl = __fun_place(d).split(',');
        \\  return 'dy=' + (pl[1] - r.y) + ';placeY=' + pl[1] + ';rectY=' + r.y
        \\    + ';sx=' + scrollX + ';sy=' + scrollY + ';py=' + pageYOffset;
        \\})()
    ;
    const shift = evalStr(ctx, "shift", shift_js, &buf);
    std.debug.print("rect1 = {s}\n", .{shift});
    bridge.setScroll(0, 0);

    if (std.mem.indexOf(u8, shift, "dy=40") == null) {
        std.debug.print("T7-E rect: FAIL (rect did not shift by scrollY=40)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, shift, "sy=40") == null) {
        std.debug.print("T7-E rect: FAIL (window.scrollY is not 40)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, shift, "py=40") == null) {
        std.debug.print("T7-E rect: FAIL (window.pageYOffset is not 40)\n", .{});
        std.process.exit(1);
    }

    std.debug.print("T7-E rect probe: PASS (fills={d} texts={d})\n", .{ g_fill_n, g_txt_n });
}
