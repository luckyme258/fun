// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E C2 探针：事件通了没有 —— React 的 onClick + useState 能不能真的把数字改掉
//
// 用法：zig build t7e-event
// 素材：.zig-cache/react182/{react.js,react-dom.js}（React 18.2 UMD 生产版）
//
// 这一关比 C 级更硬：静态挂树不碰事件，一挂 onClick 就必须有
//   ① 命中测试（这点下面是 button）
//   ② 监听器注册（React 在容器上挂捕获 + 冒泡两套）
//   ③ dispatch 的捕获/冒泡顺序与 target/currentTarget
//   ④ 文本更新（React 走 nodeValue，不是 textContent）
//   ⑤ 更新后重新排版，页面上的字真的从 0 变 1
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");
const opts = @import("opts");

const MAX_TXT = 128;
var g_txt: [MAX_TXT][128]u8 = undefined;
var g_txt_len: [MAX_TXT]usize = undefined;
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
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
    if (g_txt_n >= MAX_TXT or text == null) return;
    const s = std.mem.span(text);
    const n = @min(s.len, g_txt[g_txt_n].len);
    @memcpy(g_txt[g_txt_n][0..n], s[0..n]);
    g_txt_len[g_txt_n] = n;
    g_txt_n += 1;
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
    }
    const stack = c.JS_GetPropertyStr(ctx, exc, "stack");
    defer c.JS_FreeValue(ctx, stack);
    if (c.JS_IsString(stack)) {
        var slen: usize = 0;
        const ss = c.JS_ToCStringLen2(ctx, &slen, stack, false);
        if (ss != null) {
            std.debug.print("[{s}] stack:\n{s}\n", .{ label, ss[0..slen] });
            c.JS_FreeCString(ctx, ss);
        }
    }
}

fn evalSrc(ctx: ?*c.JSContext, label: []const u8, src: []const u8) bool {
    const r = c.JS_Eval(ctx, src.ptr, src.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(r)) {
        complain(ctx, label);
        c.JS_FreeValue(ctx, r);
        return false;
    }
    c.JS_FreeValue(ctx, r);
    std.debug.print("[{s}] ok\n", .{label});
    return true;
}

/// 求值并把结果按字符串打印（返回 null 表示异常）
fn evalStr(ctx: ?*c.JSContext, label: []const u8, src: []const u8) ?bool {
    const r = c.JS_Eval(ctx, src.ptr, src.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(r)) {
        complain(ctx, label);
        c.JS_FreeValue(ctx, r);
        return null;
    }
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, r, false);
    if (s != null) {
        std.debug.print("[{s}] {s}\n", .{ label, s[0..len] });
        c.JS_FreeCString(ctx, s);
    }
    c.JS_FreeValue(ctx, r);
    return true;
}

fn drainJobs(rt: ?*c.JSRuntime, rounds: usize) usize {
    var ran: usize = 0;
    var i: usize = 0;
    while (i < rounds) : (i += 1) {
        var pctx: ?*c.JSContext = null;
        const rc = c.JS_ExecutePendingJob(rt, &pctx);
        if (rc < 0) {
            if (pctx != null) complain(pctx, "pending-job");
            break;
        }
        if (rc == 0) break;
        ran += 1;
    }
    std.debug.print("pending jobs executed = {d}\n", .{ran});
    return ran;
}

extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, f: ?*anyopaque) usize;
extern fn fseek(f: ?*anyopaque, off: c_long, whence: c_int) c_int;
extern fn ftell(f: ?*anyopaque) c_long;
extern fn fclose(f: ?*anyopaque) c_int;

const SEEK_END: c_int = 2;
const SEEK_SET: c_int = 0;

var g_path_buf: [512]u8 = undefined;

fn toCString(s: []const u8) [*:0]const u8 {
    const n = @min(s.len, g_path_buf.len - 1);
    @memcpy(g_path_buf[0..n], s[0..n]);
    g_path_buf[n] = 0;
    return @ptrCast(&g_path_buf[0]);
}

fn slurp(path: []const u8, out: []u8) ![]u8 {
    const f = fopen(toCString(path), "rb") orelse return error.OpenFailed;
    defer _ = fclose(f);
    if (fseek(f, 0, SEEK_END) != 0) return error.SeekFailed;
    const size = ftell(f);
    if (size < 0) return error.TellFailed;
    if (@as(usize, @intCast(size)) > out.len) return error.TooBig;
    if (fseek(f, 0, SEEK_SET) != 0) return error.SeekFailed;
    const got = fread(out.ptr, 1, @intCast(size), f);
    return out[0..got];
}

var g_react_buf: [2 * 1024 * 1024]u8 = undefined;
var g_reactdom_buf: [2 * 1024 * 1024]u8 = undefined;

pub fn main() !void {
    const react_src = try slurp(opts.react_js, &g_react_buf);
    const reactdom_src = try slurp(opts.react_dom_js, &g_reactdom_buf);
    std.debug.print("loaded react {d} B, react-dom {d} B\n", .{ react_src.len, reactdom_src.len });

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

    const html = "<html><head><title>event</title></head><body></body></html>";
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

    if (!evalSrc(ctx, "react", react_src)) return error.ReactFailed;
    if (!evalSrc(ctx, "react-dom", reactdom_src)) return error.ReactDomFailed;
    _ = drainJobs(rt, 32);

    // 计数器 App：button 点一下 +1，span 显示
    const app =
        \\var e = React.createElement;
        \\function App(){
        \\  var s = React.useState(0);
        \\  return e('div', null,
        \\    e('button', { style: { fontSize: '20px', padding: '4px 8px' },
        \\                  onClick: function(){ s[1](s[0] + 1); } }, 'inc'),
        \\    e('span', { style: { fontSize: '20px', color: '#CC0000' } }, 'Count: ' + s[0])
        \\  );
        \\}
        \\var rootEl = document.createElement('div');
        \\document.body.appendChild(rootEl);
        \\ReactDOM.createRoot(rootEl).render(e(App));
        \\'mounted'
    ;
    if (!evalSrc(ctx, "app", app)) return error.AppFailed;
    _ = drainJobs(rt, 64);

    var page_h = zf.fun_doc_render(doc, 800);
    std.debug.print("page height = {d}\n", .{@as(i32, @intFromFloat(page_h))});

    // 1) 命中测试：纵向扫一遍，打印每个不同结果（证明 ABI 能找到 button）
    _ = evalStr(ctx, "hit-scan",
        \\(function(){
        \\  var seen = {}, out = [];
        \\  for (var y = 0; y < 60; y += 4) {
        \\    var r = __fun_hit(30, y);
        \\    if (!seen[r]) { seen[r] = 1; out.push(y + ':' + r); }
        \\  }
        \\  return out.join(' ');
        \\})()
    );

    // 2) 发真 click（捕获 + 冒泡走一遍，React 的根委托应该接住）
    _ = evalStr(ctx, "click", "var clicked = __fun_click_tag('button'); clicked");
    _ = drainJobs(rt, 64);

    // 3) 更新后重新排版 + 绘制
    page_h = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    std.debug.print("page height after click = {d}\n", .{@as(i32, @intFromFloat(page_h))});

    _ = evalStr(ctx, "body-text", "document.body.textContent");
    _ = evalStr(ctx, "logs", "(globalThis.__logs || []).slice(-6).join(' || ')");
    _ = evalStr(ctx, "ops", "(globalThis.__ops || []).slice(-10).join(' ')");

    std.debug.print("draw_text count = {d}\n", .{g_txt_n});
    var i: usize = 0;
    var saw_one = false;
    while (i < g_txt_n) : (i += 1) {
        const s = g_txt[0..][i][0..g_txt_len[i]];
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, s });
        if (std.mem.eql(u8, s, "1")) saw_one = true;
    }

    if (!saw_one) {
        std.debug.print("T7-E event probe: FAIL (counter did not advance)\n", .{});
        std.process.exit(1);
    }
    std.debug.print("T7-E event probe: PASS (click -> useState -> re-render -> 1)\n", .{});
}
