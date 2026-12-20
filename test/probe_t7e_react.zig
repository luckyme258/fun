// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E 哨兵探针：真 React 18.2 能不能在我们这套东西上起来
//
// 用法：probe_t7e_react.exe <react.js> <react-dom.js>
// 两个文件是 UMD 生产版（unpkg 上 react@18.2.0 / react-dom@18.2.0 的 umd/*.production.min.js）。
//
// 这个探针的用途不是"证明能跑"，是**把第一个卡点找出来**：
// 每执行一段就单独报异常，异常信息原样打印，不吞。
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");
const opts = @import("opts");

// --- 宿主：只记录文字，够判定出不出字 ---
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

// ---------------------------------------------------------------------------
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
    // 光有消息不够，要调用链。QuickJS 的 Error 有 stack 属性（含文件行号与函数名）。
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

// Zig 0.17 的 std.fs 顶层已经没有 cwd()/readFileAlloc（改成 std.Io.Dir 那套了），
// 而探针只需要"把两个文件读进内存"，直接用 libc 的 stdio，别为这点事去搭 Io 实例。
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
    const react_path = opts.react_js;
    const reactdom_path = opts.react_dom_js;
    std.debug.print("react file = {s}\nreact-dom file = {s}\n", .{ react_path, reactdom_path });

    const react_src = try slurp(react_path, &g_react_buf);
    const reactdom_src = try slurp(reactdom_path, &g_reactdom_buf);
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

    const html = "<html><head><title>react</title></head><body></body></html>";
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len));
    if (doc == null) return error.NoDoc;
    defer zf.fun_doc_destroy(doc);

    const rt = c.JS_NewRuntime();
    if (rt == null) return error.NoRuntime;
    defer c.JS_FreeRuntime(rt);
    // 默认 JS_DEFAULT_STACK_SIZE 是 1MB，但在我们这个宿主里实测只够 14 层递归
    // （React 的 commit 一进去就 RangeError）。显式给 4MB，线程栈由 build.zig 放到 16MB。
    c.JS_SetMaxStackSize(rt, 4 * 1024 * 1024);
    const ctx = c.JS_NewContext(rt);
    if (ctx == null) return error.NoContext;
    defer c.JS_FreeContext(ctx);

    if (!bridge.install(ctx, doc)) {
        complain(ctx, "bridge");
        return error.BridgeFailed;
    }
    std.debug.print("bridge installed\n", .{});

    // 1. 先看环境探测：哪些 API 有、哪些没有（这是最有价值的一行清单）
    const probe_env =
        \\(function(){
        \\  var need = ['Promise','queueMicrotask','MessageChannel','performance',
        \\              'WeakMap','Reflect','Symbol','Object','Array','Map','Set'];
        \\  var out = [];
        \\  for (var i = 0; i < need.length; i++) {
        \\    out.push(need[i] + '=' + (typeof globalThis[need[i]]));
        \\  }
        \\  return out.join(' ');
        \\})()
    ;
    const env_v = c.JS_Eval(ctx, probe_env.ptr, probe_env.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (!c.JS_IsException(env_v)) {
        var len: usize = 0;
        const s = c.JS_ToCStringLen2(ctx, &len, env_v, false);
        if (s != null) {
            std.debug.print("env: {s}\n", .{s[0..len]});
            c.JS_FreeCString(ctx, s);
        }
    } else {
        complain(ctx, "env-probe");
    }
    c.JS_FreeValue(ctx, env_v);

    // 2. react 本体
    if (!evalSrc(ctx, "react", react_src)) return error.ReactFailed;
    // 3. react-dom
    if (!evalSrc(ctx, "react-dom", reactdom_src)) return error.ReactDomFailed;
    _ = drainJobs(rt, 32);

    // 4. 硬编码 App
    const app =
        \\var e = React.createElement;
        \\function App(){
        \\  var s = React.useState(0);
        \\  return e('div', {style:{color:'#00AA00', fontSize:'24px'}}, 'Count: ' + s[0]);
        \\}
        \\var rootEl = document.createElement('div');
        \\document.body.appendChild(rootEl);
        \\var r = ReactDOM.createRoot(rootEl);
        \\r.render(e(App));
        \\'scheduled'
    ;
    if (!evalSrc(ctx, "app", app)) return error.AppFailed;
    _ = drainJobs(rt, 64);

    // 2 个 job 跑完就没活了，但树是空的 —— 先看 React 到底改了什么、报了什么
    const diag =
        \\(function(){
        \\  var s = 'rootP=' + rootEl.__p + ' rootKids=' + rootEl.children.length +
        \\          ' bodyP=' + document.body.__p + ' bodyKids=' + document.body.children.length +
        \\          ' logs=' + (globalThis.__logs ? globalThis.__logs.length : -1);
        \\  try { s += ' bodyHTML=' + document.body.__serialize(); } catch (e) { s += ' serializeThrew=' + e; }
        \\  // 1) 空格式 regexp replace 在顶层还能不能跑
        \\  try { s += ' | re=' + 'fontSize'.replace(/[A-Z]/g, function(ch){ return '-' + ch.toLowerCase(); }); }
        \\  catch (e) { s += ' | reThrew=' + e; }
        \\  // 2) 我们自己的 __cssName 在顶层还能不能跑
        \\  try { s += ' | cssName=' + document.createElement('div').__cssName('fontSize'); }
        \\  catch (e) { s += ' | cssNameThrew=' + e; }
        \\  // 3) 同一个 div 的 style 赋值在顶层还能不能跑
        \\  try {
        \\    var probeEl = document.createElement('div');
        \\    probeEl.style.color = '#00AA00';
        \\    s += ' | styleOK=' + probeEl._attrs['style'];
        \\  } catch (e) { s += ' | styleThrew=' + e; }
        \\  // 4) 还能递多少层（看栈配额）
        \\  var d = 0;
        \\  function down(){ d++; down(); }
        \\  try { down(); } catch (e) { s += ' | maxDepth=' + d; }
        \\  if (globalThis.__logs && globalThis.__logs.length) s += ' | ' + globalThis.__logs.join(' || ');
        \\  return s;
        \\})()
    ;
    const dv = c.JS_Eval(ctx, diag.ptr, diag.len, "diag.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(dv)) {
        complain(ctx, "diag");
    } else {
        var dlen: usize = 0;
        const ds = c.JS_ToCStringLen2(ctx, &dlen, dv, false);
        if (ds != null) {
            std.debug.print("diag: {s}\n", .{ds[0..dlen]});
            c.JS_FreeCString(ctx, ds);
        }
    }
    c.JS_FreeValue(ctx, dv);

    // 5. 排版 + 绘制
    const page_h = zf.fun_doc_render(doc, 800);
    std.debug.print("page height = {d}\n", .{@as(i32, @intFromFloat(page_h))});
    zf.fun_doc_draw(doc, 0, 0, null);

    std.debug.print("draw_text count = {d}\n", .{g_txt_n});
    var i: usize = 0;
    var found = false;
    while (i < g_txt_n) : (i += 1) {
        const s = g_txt[0..][i][0..g_txt_len[i]];
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, s });
        if (std.mem.indexOf(u8, s, "Count:") != null) found = true;
    }
    if (!found) {
        std.debug.print("T7-E react probe: FAIL (no Count text)\n", .{});
        std.process.exit(1);
    }
    std.debug.print("T7-E react probe: PASS\n", .{});
}
