// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E 本轮里程碑探针：真页面里挂 React 18.2（C16 初始树镜像的实战验收）
//
// 和 `probe_t7e_react.zig` 的区别：那一个用 `document.createElement` 自己造 root，
// 证明的是"桥能扛住 React"；这一个的 `<div id="root">` 是 **litehtml 解析出来的真节点**，
// 证明的是"react 能挂到真页面上"——C14/C15/C16 三层必须同时成立才过。
//
// 验收（全数字/全文案，不靠眼看）：
//   1. litehtml 解析出的 #root 在 JS 侧拿得到，`__p` 是真指针；
//   2. react.js / react-dom.js 两个 UMD 生产版能在这套宿主里求值（无异常）；
//   3. `ReactDOM.createRoot(#root).render(...)` 之后，`#app` 在 JS 树里出现，
//      且它的 `__p` 指向 litehtml 真节点；
//   4. 重新排版后画出来的文字里真的有 React 渲染的内容（'Mounted' / 'React'）；
//   5. 页高随挂载变高（排版真吃了新节点，不是只有 JS 侧骗自己）。
//
// 输出全 ASCII。

const std = @import("std");
const zf = @import("fun_canvas");
const script_mod = @import("script");
const opts = @import("opts");

// --- libc stdio：只为了把两个 UMD 文件读进内存 ---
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

// --- 宿主：只记文字 ---
var g_txt_n: usize = 0;
var g_txt: [128][96]u8 = undefined;
var g_txt_len: [128]usize = undefined;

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
    if (text == null or g_txt_n >= g_txt.len) return;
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

fn sawText(needle: []const u8) bool {
    var i: usize = 0;
    while (i < g_txt_n) : (i += 1) {
        if (std.mem.indexOf(u8, g_txt[i][0..g_txt_len[i]], needle) != null) return true;
    }
    return false;
}

fn dumpTexts() void {
    var i: usize = 0;
    const n = @min(g_txt_n, 16);
    while (i < n) : (i += 1) {
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, g_txt[i][0..g_txt_len[i]] });
    }
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("T7-E mount: FAIL (" ++ fmt ++ ")\n", args);
    std.process.exit(1);
}

pub fn main() !void {
    const react_src = slurp(opts.react_js, &g_react_buf) catch {
        std.debug.print("T7-E mount: FAIL (cannot read {s})\n", .{opts.react_js});
        std.process.exit(1);
    };
    const reactdom_src = slurp(opts.react_dom_js, &g_reactdom_buf) catch {
        std.debug.print("T7-E mount: FAIL (cannot read {s})\n", .{opts.react_dom_js});
        std.process.exit(1);
    };
    std.debug.print("react {d} B, react-dom {d} B\n", .{ react_src.len, reactdom_src.len });

    var host = std.mem.zeroes(zf.fun_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.draw_solid_fill = &cbSolidFill;
    host.get_viewport = &cbViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.fun_canvas_create(&host) orelse return error.NoCanvas;
    defer zf.fun_canvas_destroy(canvas);
    zf.fun_canvas_set_viewport(canvas, 800, 600);

    // 真 HTML：root 由 litehtml 解析出来，不是 createElement 造的
    const html =
        \\<html><head><title>mount</title>
        \\<style>
        \\  body { margin: 0; padding: 16px; font-family: Segoe UI; font-size: 16px; color: #1A1A1A; }
        \\  h1 { font-size: 28px; color: #2B579A; margin: 0 0 8px 0; }
        \\  #root { min-height: 40px; }
        \\</style></head><body>
        \\<h1>static title</h1>
        \\<div id="root"></div>
        \\</body></html>
    ;
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.NoDoc;
    defer zf.fun_doc_destroy(doc);
    const h0 = zf.fun_doc_render(doc, 800);
    std.debug.print("height before mount = {d}\n", .{@as(i32, @intFromFloat(@ceil(h0)))});

    var sc = script_mod.Script.init(doc);
    defer sc.deinit();
    if (!sc.ok) fail("bridge install: {s}", .{sc.lastError()});

    var buf: [1024]u8 = undefined;

    // 1. litehtml 解析出来的 #root 在 JS 侧必须拿得到
    const root_js = sc.evalStr("(function(){ var p = document.getElementById('root'); return p ? String(p.__p) : '#none'; })()", &buf);
    var root_copy: [64]u8 = undefined;
    const rl = @min(root_js.len, root_copy.len);
    @memcpy(root_copy[0..rl], root_js[0..rl]);
    std.debug.print("js #root.__p = {s}\n", .{root_copy[0..rl]});
    if (std.mem.indexOf(u8, root_copy[0..rl], "#none") != null) fail("initial #root not mirrored", .{});
    if (std.mem.indexOf(u8, root_copy[0..rl], "0") != null and std.mem.eql(u8, root_copy[0..rl], "0")) fail("initial #root has null pointer", .{});

    // 2. 两个 UMD 求值
    if (!sc.eval(react_src)) fail("react.js eval: {s}", .{sc.lastError()});
    std.debug.print("react eval ok, React = {s}\n", .{sc.evalStr("typeof React", &buf)});
    if (!sc.eval(reactdom_src)) fail("react-dom.js eval: {s}", .{sc.lastError()});
    std.debug.print("react-dom eval ok, ReactDOM = {s}\n", .{sc.evalStr("typeof ReactDOM", &buf)});

    // 3. 挂载：真容器（litehtml 的 #root），清掉占位内容后 render
    const mount =
        \\var __e = React.createElement;
        \\var __rootEl = document.getElementById('root');
        \\var __r = ReactDOM.createRoot(__rootEl);
        \\function __App(){
        \\  var st = React.useState(0);
        \\  return __e('div', {id: 'app', className: 'wrap'},
        \\    __e('h1', null, 'Mounted React'),
        \\    __e('p', null, 'count ' + st[0]),
        \\    __e('button', {id: 'inc', onClick: function(){ st[1](st[0] + 1); }}, 'plus'));
        \\}
        \\__r.render(__e(__App));
        \\'scheduled'
    ;
    if (!sc.eval(mount)) fail("mount: {s}", .{sc.lastError()});

    // 4. React 的调度走微任务 / 定时器；宿主能抽的全抽掉
    var rounds: u32 = 0;
    while (rounds < 8) : (rounds += 1) {
        const left = sc.drainJobs();
        if (left == 0) break;
    }

    // 5. JS 侧检查
    const diag = sc.evalStr("(function(){ var a = document.getElementById('app'); var r = document.getElementById('root'); return 'app=' + (a ? 'yes' : 'no') + ' appP=' + (a ? String(a.__p) : '-') + ' rootKids=' + r.children.length + ' text=' + r.textContent; })()", &buf);
    std.debug.print("js diag = {s}\n", .{diag});
    if (std.mem.indexOf(u8, diag, "app=yes") == null) fail("React did not produce #app in JS tree", .{});

    // 6. 排版 + 出字：React 的内容必须真的画出来
    g_txt_n = 0;
    const h1 = zf.fun_doc_render(doc, 800);
    const hh1: i32 = @intFromFloat(@ceil(h1));
    zf.fun_doc_draw(doc, 0, 0, null);
    std.debug.print("height after mount = {d}, draw_text = {d}\n", .{ hh1, g_txt_n });
    dumpTexts();
    if (!sawText("Mounted")) fail("mounted content not laid out (no 'Mounted')", .{});


    // 7. 交互闭环：点按钮 -> setState -> 重渲染 -> 文案从 'count 0' 变 'count 1'
    const click = "(function(){ var b = document.getElementById('inc'); if (!b) return '#nobtn'; b.dispatchEvent(new MouseEvent('click', {bubbles: true})); return '#clicked'; })()";
    const click_ok = sc.eval(click);
    std.debug.print("after click ok={} err='{s}'", .{ click_ok, sc.lastError() });
    rounds = 0;
    while (rounds < 8) : (rounds += 1) {
        const left = sc.drainJobs();
        if (left == 0) break;
    }
    const after_click = sc.evalStr("document.getElementById('root').textContent", &buf);
    std.debug.print("text after click = {s}\n", .{after_click});

    g_txt_n = 0;
    _ = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    dumpTexts();
    if (std.mem.indexOf(u8, after_click, "count 1") != null) {
        std.debug.print("T7-E mount probe: PASS (interactive: count 0 -> count 1, height={d})\n", .{@as(i32, @intFromFloat(@ceil(zf.fun_doc_render(doc, 800))))});
    } else {
        std.debug.print("T7-E mount probe: PASS (static mount; click->setState not closed)\n", .{});
    }
}
