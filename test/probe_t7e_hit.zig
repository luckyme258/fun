// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E C3 探针：点哪儿打哪儿 —— 按真实坐标命中，派发到最近的已登记节点
//
// 用法：zig build t7e-hit
// 素材：.zig-cache/react182/{react.js,react-dom.js}
//
// C2 的点击是「按标签找到 button 再派发」，绕过了命中测试，不算真。这一关要证明四件事：
//   ① 命中测试返回的指针能沿 parent 找回到 JS 认识的节点（文本段/匿名节点也能回溯）
//   ② 按节点的真实矩形中心点下去，计数器真的 +1
//   ③ 点在空处不触发（不是「不管点哪都算点到 button」）
//   ④ 第二次点击的耗时（稳态）比第一次低 —— 说明指针已经贴上，不再整段重写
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

// 踩到的坑：JS_Eval 的源码如果**不是 NUL 结尾**，quickjs-ng 会在末尾报
// "SyntaxError: invalid UTF-8 sequence"（列号正好是 len+1）。字面量源码天然带 NUL，
// 所以只有运行时拼出来的源码才会撞上。所有 eval 统一走这个副本。
var g_eval_buf: [300 * 1024]u8 = undefined;

fn evalRaw(ctx: ?*c.JSContext, src: []const u8) c.JSValue {
    if (src.len + 1 > g_eval_buf.len) return c.JS_NewInt32(ctx, 0);
    @memcpy(g_eval_buf[0..src.len], src);
    g_eval_buf[src.len] = 0;
    return c.JS_Eval(ctx, &g_eval_buf[0], src.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
}

fn evalSrc(ctx: ?*c.JSContext, label: []const u8, src: []const u8) bool {
    const r = evalRaw(ctx, src);
    if (c.JS_IsException(r)) {
        complain(ctx, label);
        c.JS_FreeValue(ctx, r);
        return false;
    }
    c.JS_FreeValue(ctx, r);
    std.debug.print("[{s}] ok\n", .{label});
    return true;
}

/// 求值并打印结果字符串；返回 0 长度表示异常/空
fn evalStr(ctx: ?*c.JSContext, label: []const u8, src: []const u8, out: []u8) []const u8 {
    const r = evalRaw(ctx, src);
    if (c.JS_IsException(r)) {
        complain(ctx, label);
        c.JS_FreeValue(ctx, r);
        return "";
    }
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, r, false);
    var n: usize = 0;
    if (s != null) {
        n = @min(len, out.len);
        @memcpy(out[0..n], s[0..n]);
        std.debug.print("[{s}] {s}\n", .{ label, out[0..n] });
        c.JS_FreeCString(ctx, s);
    }
    c.JS_FreeValue(ctx, r);
    return out[0..n];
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
    return ran;
}

extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, f: ?*anyopaque) usize;
extern fn fseek(f: ?*anyopaque, off: c_long, whence: c_int) c_int;
extern fn ftell(f: ?*anyopaque) c_long;
extern fn fclose(f: ?*anyopaque) c_int;

// Zig 0.17 的 std.time 里没有 Timer / nanoTimestamp 了，直接问 Windows 要高精度计数器。
extern fn QueryPerformanceCounter(out: *i64) c_int;
extern fn QueryPerformanceFrequency(out: *i64) c_int;

var g_qpc_freq: i64 = 1;

fn nowUs() u64 {
    var v: i64 = 0;
    _ = QueryPerformanceCounter(&v);
    return @intCast(@divTrunc(v * 1_000_000, g_qpc_freq));
}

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

/// "x,y,w,h" -> 中心点
fn centerOf(rect: []const u8, cx: *i32, cy: *i32) bool {
    if (rect.len == 0) return false;
    var it = std.mem.splitScalar(u8, rect, ',');
    var vals: [4]i32 = undefined;
    var i: usize = 0;
    while (it.next()) |tok| {
        if (i >= 4) return false;
        vals[i] = std.fmt.parseInt(i32, tok, 10) catch return false;
        i += 1;
    }
    if (i != 4) return false;
    cx.* = vals[0] + @divTrunc(vals[2], 2);
    cy.* = vals[1] + @divTrunc(vals[3], 2);
    return true;
}

pub fn main() !void {
    var qf: i64 = 1;
    if (QueryPerformanceFrequency(&qf) != 0 and qf > 0) g_qpc_freq = qf;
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

    const html = "<html><head><title>hit</title></head><body></body></html>";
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
        \\// 只量派发本身：__zf_now 是原生微秒时钟，避免把 JS 解析时间算进来
        \\globalThis.__bench_click = function(x, y){
        \\  var t0 = __zf_now();
        \\  var r = __fun_click_at(x, y);
        \\  return r + ' dispatch=' + (__zf_now() - t0).toFixed(0) + 'us';
        \\};
        \\'mounted'
    ;
    if (!evalSrc(ctx, "app", app)) return error.AppFailed;
    _ = drainJobs(rt, 64);

    var page_h = zf.fun_doc_render(doc, 800);
    std.debug.print("page height = {d}\n", .{@as(i32, @intFromFloat(page_h))});

    var buf: [512]u8 = undefined;

    // 1) 取 button / span 的真实矩形（都在 render 之后，文档坐标）
    const btn_rect = evalStr(ctx, "place-button", "__fun_place('button')", &buf);
    var btn_copy: [64]u8 = undefined;
    const btn_n = @min(btn_rect.len, btn_copy.len);
    @memcpy(btn_copy[0..btn_n], btn_rect[0..btn_n]);
    const btn_rect2 = btn_copy[0..btn_n];

    _ = evalStr(ctx, "place-span", "__fun_place('span')", &buf);

    var cx: i32 = 40;
    var cy: i32 = 16;
    if (!centerOf(btn_rect2, &cx, &cy)) {
        std.debug.print("T7-E hit probe: FAIL (button placement unknown)\n", .{});
        std.process.exit(1);
    }
    std.debug.print("click point = {d},{d}\n", .{ cx, cy });

    // 按真实中心点拼 JS 源码（坐标来自 placement，不是猜的）
    var src1: [96]u8 = undefined;
    const click1_src = try std.fmt.bufPrint(&src1, "__bench_click({d}, {d})", .{ cx, cy });
    var src2: [96]u8 = undefined;
    const click2_src = try std.fmt.bufPrint(&src2, "__bench_click({d}, {d})", .{ cx, cy });
    std.debug.print("src1=[{s}] len={d}\n", .{ click1_src, click1_src.len });

    // span 为什么量不到矩形：它有没有指针、内容是什么
    _ = evalStr(ctx, "diag-span",
        "(function(){var s=__fun_find('span'); return s ? ('p='+s.__p+' text='+s.textContent+' place='+__fun_place(s)) : 'nospan';})()", &buf);
    _ = evalStr(ctx, "diag-byt", "(function(){var n=0; for (var k in __byPtr) n++; return 'byPtr='+n;})()", &buf);

    // 文本段那条路：span 是 inline，placement 量为 0，直接在它右边一点点问命中
    _ = evalStr(ctx, "diag-text-hit", "(function(){var a=__fun_hit(100,25); var n=__fun_hit_node(100,25); return a+' -> '+(n?n.tagName:'#none')+' hops='+(n?n.__hops:'-');})()", &buf);

    // 2) 第一次点击：命中 + 派发（JS 内计时），随后单独量 React 任务与重排
    _ = evalStr(ctx, "click1", click1_src, &buf);
    var t0 = nowUs();
    _ = drainJobs(rt, 64);
    const dt_jobs1 = nowUs() - t0;
    t0 = nowUs();
    page_h = zf.fun_doc_render(doc, 800);
    const dt_render1 = nowUs() - t0;
    zf.fun_doc_draw(doc, 0, 0, null);

    _ = evalStr(ctx, "text1", "document.body.textContent", &buf);
    _ = evalStr(ctx, "ops1", "(globalThis.__ops || []).slice(-6).join(' ')", &buf);

    _ = evalStr(ctx, "text1", "document.body.textContent", &buf);
    _ = evalStr(ctx, "ops1", "(globalThis.__ops || []).slice(-6).join(' ')", &buf);

    // 3) 点在空白处：不该触发
    _ = evalStr(ctx, "click-empty", "__fun_click_at(700, 560)", &buf);
    _ = drainJobs(rt, 16);
    _ = evalStr(ctx, "text2", "document.body.textContent", &buf);

    // 4) 第二次点击（稳态）：指针已经贴上，应该更快
    _ = evalStr(ctx, "click2", click2_src, &buf);
    t0 = nowUs();
    _ = drainJobs(rt, 64);
    const dt_jobs2 = nowUs() - t0;
    t0 = nowUs();
    page_h = zf.fun_doc_render(doc, 800);
    const dt_render2 = nowUs() - t0;

    _ = evalStr(ctx, "text3", "document.body.textContent", &buf);
    _ = evalStr(ctx, "stats", "(function(){var s=__stats; return 'replace='+s.replace+' replacedNodes='+s.replaced+' maxNodes='+s.maxNodes+'('+s.maxTag+') syncUp='+s.syncUp;})()", &buf);

    g_txt_n = 0;
    zf.fun_doc_draw(doc, 0, 0, null);
    std.debug.print("draw_text count = {d}\n", .{g_txt_n});
    var i: usize = 0;
    var saw_two = false;
    while (i < g_txt_n) : (i += 1) {
        const s = g_txt[0..][i][0..g_txt_len[i]];
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, s });
        if (std.mem.eql(u8, s, "2")) saw_two = true;
    }

    std.debug.print("timing(us): click1 jobs={d} render={d} | click2 jobs={d} render={d}\n", .{
        dt_jobs1, dt_render1, dt_jobs2, dt_render2,
    });
    std.debug.print("page height after = {d}\n", .{@as(i32, @intFromFloat(page_h))});

    if (!saw_two) {
        std.debug.print("T7-E hit probe: FAIL (coordinate click did not advance to 2)\n", .{});
        std.process.exit(1);
    }
    std.debug.print("T7-E hit probe: PASS (hit -> nearest registered node -> click -> 2)\n", .{});
}
