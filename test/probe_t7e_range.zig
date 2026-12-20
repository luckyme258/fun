// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E C12 诊断探针：Range（cloneContents / extractContents / deleteContents / 活体边界）
//
// 用法：zig build t7e-range
//
// 全部场景照抄 C:\Windows\TEMP\wpt\wpt\dom\nodes\
// processing-instruction-attributes-clone-and-range.html 里 range_cases + 活体范围那几组，
// 只把断言换成打印，用来定位「DOM 侧算出来的内容」和「规范期望」差在哪。
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");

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
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
    _ = text;
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = layer;
    _ = color;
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

fn complain(ctx: ?*c.JSContext, label: []const u8) void {
    const exc = c.JS_GetException(ctx);
    defer c.JS_FreeValue(ctx, exc);
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, exc, false);
    if (s != null) {
        std.debug.print("[{s}] THREW: {s}\n", .{ label, s[0..len] });
        c.JS_FreeCString(ctx, s);
    } else {
        std.debug.print("[{s}] THREW: <no text>\n", .{label});
    }
}

fn drainJobs(rt: ?*c.JSRuntime, rounds: usize) usize {
    var ran: usize = 0;
    var i: usize = 0;
    while (i < rounds) : (i += 1) {
        var pctx: ?*c.JSContext = null;
        const rc = c.JS_ExecutePendingJob(rt, &pctx);
        if (rc < 0) break;
        if (rc == 0) break;
        ran += 1;
    }
    return ran;
}

fn dump(ctx: ?*c.JSContext, label: []const u8, src: []const u8) void {
    const v = c.JS_Eval(ctx, src.ptr, src.len, "diag.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(v)) {
        complain(ctx, label);
        c.JS_FreeValue(ctx, v);
        return;
    }
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, v, false);
    if (s != null) {
        std.debug.print("[{s}] {s}\n", .{ label, s[0..len] });
        c.JS_FreeCString(ctx, s);
    }
    c.JS_FreeValue(ctx, v);
}

pub fn main() !void {
    var host = std.mem.zeroes(zf.fun_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.draw_solid_fill = &cbSolidFill;
    host.get_viewport = &cbViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.fun_canvas_create(&host);
    if (canvas == null) return error.NoCanvas;
    defer zf.fun_canvas_destroy(canvas);
    zf.fun_canvas_set_viewport(canvas, 800, 600);

    const html = "<html><head><title>range</title></head><body></body></html>";
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len));
    if (doc == null) return error.NoDoc;
    defer zf.fun_doc_destroy(doc);

    const rt = c.JS_NewRuntime();
    if (rt == null) return error.NoRuntime;
    defer c.JS_FreeRuntime(rt);
    c.JS_SetMaxStackSize(rt, 4 * 1024 * 1024);
    const ctx = c.JS_NewContext(rt);
    if (ctx == null) return error.NoContext;
    defer c.JS_FreeContext(ctx);

    if (!bridge.install(ctx, doc)) {
        complain(ctx, "bridge");
        return error.BridgeFailed;
    }

    // 公共件：DATA 与容器（container > "before" pi "after"）
    dump(ctx, "setup",
        \\(function(){
        \\  globalThis.DATA = 'a="b" x="yy"';
        \\  globalThis.mkWrap = function(pi){
        \\    var d = pi.ownerDocument;
        \\    var c = d.createElement('container');
        \\    c.append('before', pi, 'after');
        \\    return c;
        \\  };
        \\  var d = document;
        \\  return 'createPI=' + typeof d.createProcessingInstruction +
        \\         ' createRange=' + typeof d.createRange;
        \\})()
    );

    dump(ctx, "wrap",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  var c = mkWrap(pi);
        \\  var out = 'kids=' + c.children.length;
        \\  for (var i = 0; i < c.children.length; i++) {
        \\    out += ' [' + i + ']nt=' + c.children[i].nodeType + ':' + JSON.stringify(c.children[i]._text);
        \\  }
        \\  out += ' pi.parent=' + (pi.parentNode === c);
        \\  return out;
        \\})()
    );

    // 四个 range_cases，逐个打 cloneContents / extractContents / deleteContents 的结果
    dump(ctx, "case1-clone",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(pi, 6); r.setEnd(pi, 12);
        \\  var f = r.cloneContents();
        \\  return 'n=' + f.children.length + ' [0]nt=' + f.children[0].nodeType +
        \\         ' data=' + JSON.stringify(f.children[0]._text) +
        \\         ' target=' + f.children[0].target;
        \\})()
    );

    dump(ctx, "case1-delete",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(pi, 6); r.setEnd(pi, 12);
        \\  r.deleteContents();
        \\  return 'data=' + JSON.stringify(pi.data) + ' parent=' + (pi.parentNode ? pi.parentNode.tagName : 'null');
        \\})()
    );

    dump(ctx, "case3-clone",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  var c = mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(c, 0); r.setEnd(pi, 5);
        \\  var f = r.cloneContents();
        \\  var out = 'n=' + f.children.length;
        \\  for (var i = 0; i < f.children.length; i++) {
        \\    out += ' [' + i + ']nt=' + f.children[i].nodeType + ' data=' + JSON.stringify(f.children[i]._text);
        \\  }
        \\  return out;
        \\})()
    );

    dump(ctx, "case3-extract",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  var c = mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(c, 0); r.setEnd(pi, 5);
        \\  var f = r.extractContents();
        \\  return 'frag=' + f.children.length + ' piData=' + JSON.stringify(pi.data) +
        \\         ' piInTree=' + (pi.parentNode === c) + ' containerKids=' + c.children.length;
        \\})()
    );

    dump(ctx, "case2-clone",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  var c = mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(pi, 6); r.setEnd(c, 3);
        \\  var f = r.cloneContents();
        \\  var out = 'n=' + f.children.length;
        \\  for (var i = 0; i < f.children.length; i++) {
        \\    out += ' [' + i + ']nt=' + f.children[i].nodeType + ' data=' + JSON.stringify(f.children[i]._text);
        \\  }
        \\  return out;
        \\})()
    );

    // 活体边界：(pi,6)-(pi,12) 被 setAttribute 收拢到 0
    dump(ctx, "live-inside",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(pi, 6); r.setEnd(pi, 12);
        \\  pi.setAttribute('x', 'zz');
        \\  return 'sIn=' + (r.startContainer === pi) + ' sOff=' + r.startOffset +
        \\         ' eIn=' + (r.endContainer === pi) + ' eOff=' + r.endOffset +
        \\         ' data=' + JSON.stringify(pi.data);
        \\})()
    );

    dump(ctx, "live-cross",
        \\(function(){
        \\  var pi = document.createProcessingInstruction('t', DATA);
        \\  var c = mkWrap(pi);
        \\  var r = document.createRange();
        \\  r.setStart(c, 0); r.setEnd(pi, 5);
        \\  pi.setAttribute('x', 'zz');
        \\  var f = r.cloneContents();
        \\  return 'sIn=' + (r.startContainer === c) + ' sOff=' + r.startOffset +
        \\         ' eIn=' + (r.endContainer === pi) + ' eOff=' + r.endOffset +
        \\         ' fragN=' + f.children.length + ' lastData=' + JSON.stringify(f.children[f.children.length - 1]._text);
        \\})()
    );

    // CharacterData 方法要能在 PI 上跑（PI 在新规范里也是 CharacterData）
    dump(ctx, "chardata",
        \\(function(){
        \\  var a = document.createProcessingInstruction('t', DATA);
        \\  a.appendData(' c="d"');
        \\  var b = document.createProcessingInstruction('t', DATA);
        \\  b.insertData(0, 'c="d" ');
        \\  var d = document.createProcessingInstruction('t', DATA);
        \\  d.deleteData(0, 6);
        \\  var e = document.createProcessingInstruction('t', DATA);
        \\  e.replaceData(9, 2, 'zzz');
        \\  return 'append=' + JSON.stringify(a.data) + ' insert=' + JSON.stringify(b.data) +
        \\         ' del=' + JSON.stringify(d.data) + ' repl=' + JSON.stringify(e.data) +
        \\         ' len=' + (typeof a.length === 'number' ? a.length : 'none');
        \\})()
    );

    dump(ctx, "xml",
        \\(function(){
        \\  var xd = new DOMParser().parseFromString('<root></root>', 'application/xml');
        \\  var pi = xd.createProcessingInstruction('t', DATA);
        \\  var pi2 = new DOMParser().parseFromString('<?t ' + DATA + '?><root></root>', 'application/xml').firstChild;
        \\  return 'xmlDoc=' + (xd.nodeType === 9) + ' ct=' + xd.contentType +
        \\         ' root=' + (xd.documentElement ? xd.documentElement.tagName : 'null') +
        \\         ' piType=' + pi.nodeType + ' pi2=' + (pi2 ? pi2.nodeType + ':' + JSON.stringify(pi2.data) + ':' + pi2.target : 'null');
        \\})()
    );

    dump(ctx, "xml-range",
        \\(function(){
        \\  var pi = new DOMParser().parseFromString('<?t ' + DATA + '?><root></root>', 'application/xml').firstChild;
        \\  var r = pi.ownerDocument.createRange();
        \\  r.setStart(pi, 6); r.setEnd(pi, 12);
        \\  var f = r.cloneContents();
        \\  return 'nt=' + f.children[0].nodeType + ' data=' + JSON.stringify(f.children[0]._text) +
        \\         ' names=' + JSON.stringify(f.children[0].getAttributeNames());
        \\})()
    );

    _ = drainJobs(rt, 16);
    std.debug.print("T7-E range probe: done\n", .{});
}
