// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E 诊断探针：Vue 3.5 能不能在我们这套东西上起来（**只诊断，不改主线**）
//
// 用法：probe_t7e_vue.exe  （vue.global.prod.js 的路径由 build option 编进二进制）
// 素材来源（2026-12-19）：
//   https://unpkg.com/vue@3.5.13/dist/vue.global.prod.js
//
// 为什么单独做这一档：React 18 只碰"建元素 / 插孩子 / 设属性 / 事件委托"这一小撮，
// Vue 走的是另一批路径 —— 模板编译、注释节点占位、Fragment、keyed 列表的成对 insertBefore。
// 这个探针不追求"跑通"，追求**把第一个卡点及其调用栈原样打出来**。
//
// 输出全 ASCII。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("fun_canvas");
const opts = @import("opts");

const MAX_TXT = 256;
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

var g_vue_buf: [3 * 1024 * 1024]u8 = undefined;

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
    const vue_path = opts.vue_js;
    std.debug.print("vue file = {s}\n", .{vue_path});
    const vue_src = try slurp(vue_path, &g_vue_buf);
    std.debug.print("loaded vue {d} B\n", .{vue_src.len});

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

    const html = "<html><head><title>vue</title></head><body></body></html>";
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
    std.debug.print("bridge installed\n", .{});

    // 0. 先把 Vue 依赖的那批原语单独点一遍：如果常量级 API 就缺，后面不用猜
    dump(ctx, "primitives",
        \\(function(){
        \\  var d = document, out = [];
        \\  function t(k, v){ out.push(k + '=' + v); }
        \\  t('createComment', typeof d.createComment);
        \\  t('createTextNode', typeof d.createTextNode);
        \\  t('createElement', typeof d.createElement);
        \\  t('createElementNS', typeof d.createElementNS);
        \\  t('querySelector', typeof d.querySelector);
        \\  t('head', d.head ? 'obj' : 'null');
        \\  t('body.parentNode', d.body.parentNode ? 'obj' : 'null');
        \\  var el = d.createElement('div');
        \\  t('insertBefore', typeof el.insertBefore);
        \\  t('addEventListener', typeof el.addEventListener);
        \\  t('getAttribute', typeof el.getAttribute);
        \\  t('el.nodeType', el.nodeType);
        \\  t('el.firstChild', el.firstChild === null ? 'null' : 'x');
        \\  t('el.childNodes', el.childNodes ? el.childNodes.length : 'none');
        \\  var cm = d.createComment('c');
        \\  t('comment.nodeType', cm.nodeType);
        \\  t('comment.data', JSON.stringify(cm.data));
        \\  el.appendChild(cm);
        \\  t('insertBefore(comment-anchor)', (function(){
        \\    try {
        \\      var t2 = d.createTextNode('t');
        \\      el.insertBefore(t2, cm);
        \\      return el.childNodes.length === 2 ? 'ok' : ('len=' + el.childNodes.length);
        \\    } catch (e) { return 'threw ' + e; }
        \\  })());
        \\  t('template.el', (function(){ try { return typeof d.createElement('template').content; } catch (e) { return 'threw'; } })());
        \\  return out.join(' ');
        \\})()
    );

    // 1. Vue 本体
    if (!evalSrc(ctx, "vue", vue_src)) return error.VueFailed;
    dump(ctx, "vue-globals",
        \\'version=' + Vue.version + ' h=' + typeof Vue.h + ' createApp=' + typeof Vue.createApp +
        \\ ' nextTick=' + typeof Vue.nextTick + ' ref=' + typeof Vue.ref
    );

    // 2. 挂一个真模板（含 v-if 注释占位 + v-for keyed 列表），这是 React 碰不到的路径
    if (!evalSrc(ctx, "app", 
        \\var state = { show: true, items: [{id:1,t:'A'},{id:2,t:'B'},{id:3,t:'C'}] };
        \\var mountEl = document.createElement('div');
        \\document.body.appendChild(mountEl);
        \\var app = Vue.createApp({
        \\  template: '<div class="root"><span>Head</span><p v-if="show">Shown</p>' +
        \\            '<ul><li v-for="it in items" :key="it.id">{{ it.t }}</li></ul></div>',
        \\  data: function(){ return state; }
        \\});
        \\app.mount = app.mount;
        \\window.__vm = app.mount(mountEl);
        \\'mounted'
    )) return error.MountFailed;
    _ = drainJobs(rt, 64);

    dump(ctx, "after-mount",
        \\(function(){
        \\  var s = 'kids=' + mountEl.children.length;
        \\  try { s += ' html=' + document.body.__serialize(); } catch (e) { s += ' serializeThrew=' + e; }
        \\  if (globalThis.__logs && globalThis.__logs.length) s += ' logs=' + globalThis.__logs.join(' || ');
        \\  return s;
        \\})()
    );

    // 3. 改状态：注释占位（v-if=false）+ keyed 反序（成对 insertBefore 移动）
    //    必须改 vm 上的代理，改原始 state 对象不会触发（Vue 的响应式挂在 proxy 上）。
    if (!evalSrc(ctx, "mutate",
        \\(function(){
        \\  window.__vm.show = false;
        \\  window.__vm.items = [{id:3,t:'C'},{id:1,t:'A'},{id:2,t:'B'}];
        \\  return 'mutated';
        \\})()
    )) return error.MutateFailed;
    _ = drainJobs(rt, 128);

    dump(ctx, "after-mutate",
        \\(function(){
        \\  var s = 'kids=' + mountEl.children.length;
        \\  try { s += ' html=' + document.body.__serialize(); } catch (e) { s += ' serializeThrew=' + e; }
        \\  if (globalThis.__logs && globalThis.__logs.length) s += ' logs=' + globalThis.__logs.join(' || ');
        \\  return s;
        \\})()
    );

    // 4. 排版 + 绘制：真出字才算过
    const page_h = zf.fun_doc_render(doc, 800);
    std.debug.print("page height = {d}\n", .{@as(i32, @intFromFloat(page_h))});
    zf.fun_doc_draw(doc, 0, 0, null);

    // 5（放在最后，先保留上面这次干净的顺序）强制把 ul 整段重写一遍，再画一次。
    std.debug.print("draw_text count = {d}\n", .{g_txt_n});
    var i: usize = 0;
    var has_head = false;
    var has_c = false;
    var has_shown = false;
    while (i < g_txt_n) : (i += 1) {
        const s = g_txt[0..][i][0..g_txt_len[i]];
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, s });
        if (std.mem.indexOf(u8, s, "Head") != null) has_head = true;
        if (std.mem.indexOf(u8, s, "C") != null) has_c = true;
        if (std.mem.indexOf(u8, s, "Shown") != null) has_shown = true;
    }
    std.debug.print("check: head={} c={} shown_removed={}\n", .{ has_head, has_c, !has_shown });

    // 5. 强制把 ul 整段重写后再画：区分"增量同步没跟上"和"DOM 本身错"
    dump(ctx, "force-rewrite",
        \\(function(){
        \\  var out = [];
        \\  var ul = document.getElementsByTagName ? document.getElementsByTagName('ul')[0] : null;
        \\  out.push('ul=' + (ul ? 'yes' : 'NO'));
        \\  if (ul) {
        \\    out.push('hasP=' + (ul.__p ? 1 : 0));
        \\    out.push('rewriteFn=' + typeof ul.__rewrite);
        \\    out.push('order=' + ul.__serialize());
        \\  }
        \\  return out.join(' ');
        \\})()
    );
    if (evalSrc(ctx, "force-rewrite2",
        \\(function(){
        \\  var ul = document.getElementsByTagName ? document.getElementsByTagName('ul')[0] : null;
        \\  if (ul && ul.__rewrite) ul.__rewrite();
        \\  return 'done';
        \\})()
    )) {
        _ = drainJobs(rt, 16);
        g_txt_n = 0;
        const page_h2 = zf.fun_doc_render(doc, 800);
        zf.fun_doc_draw(doc, 0, 0, null);
        std.debug.print("force: page h={d} order:", .{@as(i32, @intFromFloat(page_h2))});
        var fj: usize = 0;
        while (fj < g_txt_n) : (fj += 1) {
            std.debug.print(" [{s}]", .{g_txt[0..][fj][0..g_txt_len[fj]]});
        }
        std.debug.print("\n", .{});
    } else {
        std.debug.print("force-rewrite eval failed\n", .{});
    }
    // 6. 再试最狠的：从 body 整棵树重写（等价于整页 innerHTML 重建）
    if (evalSrc(ctx, "force-body",
        \\(function(){
        \\  if (document.body.__rewrite) document.body.__rewrite();
        \\  return 'ok';
        \\})()
    )) {
        _ = drainJobs(rt, 16);
        g_txt_n = 0;
        const page_h3 = zf.fun_doc_render(doc, 800);
        zf.fun_doc_draw(doc, 0, 0, null);
        std.debug.print("body-rewrite: page h={d} order:", .{@as(i32, @intFromFloat(page_h3))});
        var bj: usize = 0;
        while (bj < g_txt_n) : (bj += 1) {
            std.debug.print(" [{s}]", .{g_txt[0..][bj][0..g_txt_len[bj]]});
        }
        std.debug.print("\n", .{});
    }
    // 7. 验证「注释导致指针错位」猜想：把 v-if 留下的注释摘掉再重写同一棵 ul
    if (evalSrc(ctx, "drop-comment",
        \\(function(){
        \\  var ul = document.getElementsByTagName('ul')[0];
        \\  var root = ul.parentNode;
        \\  var cm = null;
        \\  for (var i = 0; i < root.children.length; i++) if (root.children[i].nodeType === 8) cm = root.children[i];
        \\  if (cm) root.removeChild(cm);
        \\  root.__rewrite();
        \\  return cm ? 'removed' : 'no comment';
        \\})()
    )) {
        _ = drainJobs(rt, 16);
        g_txt_n = 0;
        const page_h4 = zf.fun_doc_render(doc, 800);
        zf.fun_doc_draw(doc, 0, 0, null);
        std.debug.print("after-drop-comment: page h={d} order:", .{@as(i32, @intFromFloat(page_h4))});
        var dj: usize = 0;
        while (dj < g_txt_n) : (dj += 1) {
            std.debug.print(" [{s}]", .{g_txt[0..][dj][0..g_txt_len[dj]]});
        }
        std.debug.print("\n", .{});
    }
    if (!(has_head and has_c and !has_shown)) {
        std.debug.print("T7-E vue probe: FAIL\n", .{});
        std.process.exit(1);
    }
    std.debug.print("T7-E vue probe: PASS\n", .{});
}
