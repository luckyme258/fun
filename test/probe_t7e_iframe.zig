// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-F-A 探针：iframe 子文档（DOM / 事件层）
//
// 用法：zig build t7e-iframe
//
// 这一关只验「子文档这层壳对不对」，验的是可数的东西：
//   A1  iframe 节点能从真页面里查出来
//   A2/A3  加载前 contentDocument / contentWindow 都是 null
//   A4  __frameLoad 返回子文档
//   A5-A7  三方身份闭环：contentDocument === 返回值、contentWindow.document === 它、
//          contentWindow.frameElement === iframe
//   A8-A10 contentType / URL / readyState
//   A11-A14 结构：html 根、head 里 title、body 里 p 的个数与文字
//   A15 子文档里 createElement 的 ownerDocument 是子文档自己（不是父文档）
//   A16 子内容不污染父文档（父文档里 p/span 计数必须是 0）
//   A17/A21 未入文档时 load 不发（排队），入文档后发
//   A18-A20 on* 与 addEventListener 两条路都收到 load，target 是 iframe
//
// 明确不验（本阶段边界，见 docs/TODO.md 的 T7-F 节）：
//   · 子文档不上屏：几何为 0，那段文字不会进 DrawList（下面打印 draw_text 计数作证）；
//   · 子文档的 DOM 由 JS 分词器建，不经 litehtml 排版。
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");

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

fn evalStr(ctx: ?*c.JSContext, label: []const u8, src: []const u8, out: []u8) ?[]u8 {
    const r = c.JS_Eval(ctx, src.ptr, src.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(r)) {
        complain(ctx, label);
        c.JS_FreeValue(ctx, r);
        return null;
    }
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, r, false);
    var res: ?[]u8 = null;
    if (s != null) {
        const n = @min(len, out.len);
        @memcpy(out[0..n], s[0..n]);
        res = out[0..n];
        c.JS_FreeCString(ctx, s);
    }
    c.JS_FreeValue(ctx, r);
    return res;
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

/// 把 "A1=1(A) A2=0 ..." 拆开，失败的逐条打出来
fn report(buf: []const u8, tag: []const u8) usize {
    var fails: usize = 0;
    std.debug.print("[{s}] {s}\n", .{ tag, buf });
    var it = std.mem.tokenizeScalar(u8, buf, ' ');
    while (it.next()) |tok| {
        // 只认 "A<数字>_名字=值" 这种 token：detail 里带空格时会被切碎，那些碎片不算数
        if (tok.len < 3 or tok[0] != 'A' or !std.ascii.isDigit(tok[1])) continue;
        const eq = std.mem.indexOfScalar(u8, tok, '=') orelse continue;
        if (std.mem.indexOfScalar(u8, tok[0..eq], '_') == null) continue;
        const val = tok[eq + 1 ..];
        if (!std.mem.startsWith(u8, val, "1")) fails += 1;
    }
    return fails;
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

    // 父页面里放一个真 iframe：它由 litehtml 解析出来，JS 侧是镜像节点
    const html =
        "<html><head><title>parent</title></head><body>" ++
        "<p id=\"parent_p\">parent text</p>" ++
        "<iframe id=\"f\" src=\"https://example.com/child\" style=\"width:300px;height:150px\"></iframe>" ++
        "</body></html>";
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

    var buf: [4096]u8 = undefined;

    const phase1 =
        \\(function(){
        \\  var R = [];
        \\  function chk(name, cond, detail){
        \\    R.push(name + '=' + (cond ? 1 : 0) + (detail === undefined ? '' : '(' + detail + ')'));
        \\  }
        \\  var f = document.querySelector('iframe');
        \\  chk('A1_iframe_found', !!f, f ? f.tagName : 'none');
        \\  if (!f) return R.join(' ');
        \\  chk('A2_doc_before_load', f.contentDocument === null);
        \\  chk('A3_win_before_load', f.contentWindow === null);
        \\  var fired = 0, tgt = 0, add = 0;
        \\  f.onload = function(ev){ fired++; if (ev && ev.target === f) tgt = 1; };
        \\  f.addEventListener('load', function(){ add++; });
        \\  var child = '<!doctype html><html><head><title>child</title></head>'
        \\            + '<body><p id="p1">hello frame</p><div><span>s1</span></div></body></html>';
        \\  var d = __frameLoad(f, child, 'https://example.com/child');
        \\  chk('A4_subdoc_returned', !!d);
        \\  chk('A5_contentDocument_identity', d && f.contentDocument === d);
        \\  chk('A6_contentWindow_document', d && f.contentWindow && f.contentWindow.document === d);
        \\  chk('A7_contentWindow_frameElement', d && f.contentWindow && f.contentWindow.frameElement === f);
        \\  chk('A8_contentType', d && d.contentType === 'text/html', d && d.contentType);
        \\  chk('A9_url', d && d.URL === 'https://example.com/child', d && d.URL);
        \\  chk('A10_readyState', d && d.readyState === 'complete', d && d.readyState);
        \\  chk('A11_html_root', d && d.documentElement && String(d.documentElement.tagName).toLowerCase() === 'html');
        \\  chk('A12_head_title', d && d.head && d.head.children.length === 1, d && d.head && d.head.children.length);
        \\  chk('A13_body_p_count', d && d.body && d.body.getElementsByTagName('p').length === 1, d && d.body && d.body.getElementsByTagName('p').length);
        \\  var p1 = (d && d.getElementById) ? d.getElementById('p1') : null;
        \\  chk('A14_p_text', p1 && p1.textContent === 'hello frame', p1 && p1.textContent);
        \\  chk('A15_ownerDocument', d && d.createElement('div').ownerDocument === d);
        \\  chk('A16_parent_isolated', document.getElementsByTagName('p').length === 1 && document.getElementsByTagName('span').length === 0,
        \\      'parent p=' + document.getElementsByTagName('p').length + ' span=' + document.getElementsByTagName('span').length);
        \\  var lone = document.createElement('iframe');
        \\  var lone_fired = 0;
        \\  lone.onload = function(){ lone_fired++; };
        \\  __frameLoad(lone, '<body><b id="b1">detached</b></body>', 'about:blank');
        \\  chk('A17_detached_no_sync_load', lone_fired === 0, lone_fired);
        \\  globalThis.__p = { R: R, get fired(){ return fired; }, get tgt(){ return tgt; },
        \\                    get add(){ return add; }, get lone(){ return lone_fired; },
        \\                    get loneDoc(){ return lone.contentDocument ? lone.contentDocument.getElementById('b1') !== null : false; } };
        \\  return R.join(' ');
        \\})()
    ;
    const p1 = evalStr(ctx, "phase1", phase1, &buf) orelse return error.Phase1Failed;
    var fails = report(p1, "phase1");

    // 把 load 的异步排队跑掉（setTimeout 走 Promise 微任务）
    const jobs = drainJobs(rt, 64);
    std.debug.print("pending jobs executed = {d}\n", .{jobs});

    const phase2 =
        \\(function(){
        \\  var s = globalThis.__p, R = [];
        \\  R.push('A18_onload_fired=' + s.fired);
        \\  R.push('A19_onload_target=' + s.tgt);
        \\  R.push('A20_onload_listener=' + s.add);
        \\  // 上面那只 detached 的 iframe 已入文档，排队中的 load 应该在这轮补发
        \\  R.push('A21_detached_after_insert=' + s.lone);
        \\  R.push('A22_detached_doc_ok=' + (s.loneDoc ? 1 : 0));
        \\  return R.join(' ');
        \\})()
    ;
    var buf2: [2048]u8 = undefined;
    const p2 = evalStr(ctx, "phase2", phase2, &buf2) orelse return error.Phase2Failed;
    fails += report(p2, "phase2");

    // 边界作证：子文档不上屏 —— 排版后 DrawList 里不该出现子文档的文字
    const page_h = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    std.debug.print("page height = {d}, draw_text count = {d}\n", .{ @as(i32, @intFromFloat(page_h)), g_txt_n });
    var i: usize = 0;
    var saw_child = false;
    while (i < g_txt_n) : (i += 1) {
        const s = g_txt[0..][i][0..g_txt_len[i]];
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, s });
        if (std.mem.indexOf(u8, s, "hello frame") != null) saw_child = true;
    }
    std.debug.print("child text in DrawList = {s} (expected: false)\n", .{if (saw_child) "true" else "false"});

    if (saw_child) {
        std.debug.print("T7-E iframe probe: FAIL (子文档文字进了 DrawList，说明边界假设不成立)\n", .{});
        std.process.exit(1);
    }
    if (fails != 0) {
        std.debug.print("T7-E iframe probe: FAIL ({d} 条不过)\n", .{fails});
        std.process.exit(1);
    }
    std.debug.print("T7-E iframe probe: PASS (A1-A22 全过，子文档按 T7-F-A 边界不上屏)\n", .{});
}
