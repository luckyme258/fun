// T7-E C4：WPT 跑测器
//
// 一句话：把 WPT 的 .html 测试文件拆出 <script>，在 fun 的 DOM 桥上跑，
// 用 self写的 harness 子集收结果，输出逐文件通过率 + 全量汇总。
//
// 为什么不用官方 runner：官方 runner 依赖真浏览器协议（wptrunner 起 webdriver），
// 我们是自己的引擎，只能用「自己读文件、自己建 context、自己跑」的方式。
//
// 输入（都从 build 选项来，见 build.zig 的 wpt 步骤）：
//   opts.list     每行一个 .html 绝对路径的清单文件（由 PowerShell 生成）
//   opts.harness  test/wpt_harness.js
//
// 输出（stdout，UTF-8）：
//   F <file> tests=N pass=P fail=F
//   R <file> FAIL <name> <msg>            （每个失败一行，最多 40 条/文件）
//   SUMMARY files=.. tests=.. pass=.. fail=..
//
// 退出码：始终 0（这是度量工具，不是门禁）。收口门禁等通过率真上来了再加。
//
// 已知不做的：
//   - <script type=module>（无模块加载器）
//   - iframe / frames（没有多文档）
//   - 任何依赖网络、定时器真实时序、布局像素的用例

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");
const zf = @import("zf_canvas");
const opts = @import("opts");

const MAX_HTML = 512 * 1024;
const MAX_JS = 512 * 1024;
const MAX_LIST = 1024 * 1024;
const MAX_FAIL_PRINT = 40;

extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, f: ?*anyopaque) usize;
extern fn fseek(f: ?*anyopaque, off: c_long, whence: c_int) c_int;
extern fn ftell(f: ?*anyopaque) c_long;
extern fn fclose(f: ?*anyopaque) c_int;

const SEEK_END: c_int = 2;
const SEEK_SET: c_int = 0;

var g_path_buf: [1024]u8 = undefined;
var g_html_buf: [MAX_HTML]u8 = undefined;
var g_js_buf: [MAX_JS]u8 = undefined;
var g_harness_buf: [128 * 1024]u8 = undefined;
var g_eval_buf: [MAX_JS + 1]u8 = undefined;
var g_list_buf: [MAX_LIST]u8 = undefined;

fn toCString(s: []const u8) [*:0]const u8 {
    const n = @min(s.len, g_path_buf.len - 1);
    @memcpy(g_path_buf[0..n], s[0..n]);
    g_path_buf[n] = 0;
    return @ptrCast(&g_path_buf[0]);
}

fn readFile(path: []const u8, out: []u8) ?[]u8 {
    const f = fopen(toCString(path), "rb") orelse return null;
    defer _ = fclose(f);
    if (fseek(f, 0, SEEK_END) != 0) return null;
    const size = ftell(f);
    if (size < 0) return null;
    const n: usize = @intCast(size);
    if (n > out.len) return null;
    if (fseek(f, 0, SEEK_SET) != 0) return null;
    const got = fread(out.ptr, 1, n, f);
    return out[0..got];
}

// ---- 宿主回调：只提供最小可用实现，跑测不需要真的画 ----
fn cbCreateFont(user: ?*anyopaque, desc: [*c]const zf.zigfly_font_desc, out: [*c]zf.zigfly_font_metrics) callconv(.c) usize {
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

fn cbDrawText(user: ?*anyopaque, text: [*c]const u8, font: usize, color: zf.zigfly_color, pos: zf.zigfly_rect, clip: [*c]const zf.zigfly_clip) callconv(.c) void {
    _ = user;
    _ = text;
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.zigfly_bg_layer, color: zf.zigfly_color, clip: [*c]const zf.zigfly_clip) callconv(.c) void {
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

// ---- JS 求值 ----
fn evalRaw(ctx: ?*c.JSContext, src: []const u8) c.JSValue {
    if (src.len + 1 > g_eval_buf.len) return c.JS_NewInt32(ctx, 0);
    @memcpy(g_eval_buf[0..src.len], src);
    g_eval_buf[src.len] = 0; // quickjs-ng 要求源码 NUL 结尾（C3 踩过）
    return c.JS_Eval(ctx, &g_eval_buf[0], src.len, "wpt.js", c.JS_EVAL_TYPE_GLOBAL);
}

fn excText(ctx: ?*c.JSContext, buf: []u8) []const u8 {
    const exc = c.JS_GetException(ctx);
    defer c.JS_FreeValue(ctx, exc);
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, exc, false);
    if (s == null) return "";
    const n = @min(len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    c.JS_FreeCString(ctx, s);
    // 压成一行，便于后面按前缀聚合
    for (buf[0..n]) |*b| {
        if (b.* == '\n' or b.* == '\r' or b.* == '\t') b.* = ' ';
    }
    return buf[0..n];
}

fn evalQuiet(ctx: ?*c.JSContext, src: []const u8, errbuf: []u8) bool {
    const r = evalRaw(ctx, src);
    if (c.JS_IsException(r)) {
        _ = excText(ctx, errbuf);
        c.JS_FreeValue(ctx, r);
        return false;
    }
    c.JS_FreeValue(ctx, r);
    return true;
}

fn evalString(ctx: ?*c.JSContext, src: []const u8, out: []u8) []const u8 {
    const r = evalRaw(ctx, src);
    if (c.JS_IsException(r)) {
        c.JS_FreeValue(ctx, r);
        return "";
    }
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, r, false);
    if (s == null) {
        c.JS_FreeValue(ctx, r);
        return "";
    }
    const n = @min(len, out.len);
    @memcpy(out[0..n], s[0..n]);
    c.JS_FreeCString(ctx, s);
    c.JS_FreeValue(ctx, r);
    return out[0..n];
}

fn drainJobs(rt: ?*c.JSRuntime, rounds: usize) void {
    var i: usize = 0;
    while (i < rounds) : (i += 1) {
        var pctx: ?*c.JSContext = null;
        const rc = c.JS_ExecutePendingJob(rt, &pctx);
        if (rc <= 0) break;
    }
}

// ---- 路径工具（只处理 / 与 \ 混用 + ".."）----
fn dirOf(path: []const u8, out: []u8) []const u8 {
    var i = path.len;
    while (i > 0) {
        i -= 1;
        if (path[i] == '/' or path[i] == '\\') {
            const n = @min(i, out.len);
            @memcpy(out[0..n], path[0..n]);
            return out[0..n];
        }
    }
    return out[0..0];
}

fn joinPath(dir: []const u8, rel: []const u8, out: []u8) []const u8 {
    var n: usize = 0;
    // 拼起来
    for (dir) |b| {
        if (n >= out.len) break;
        out[n] = b;
        n += 1;
    }
    if (n < out.len) {
        out[n] = '/';
        n += 1;
    }
    var i: usize = 0;
    while (i < rel.len and n < out.len) : (i += 1) {
        var b = rel[i];
        if (b == '\\') b = '/';
        out[n] = b;
        n += 1;
    }
    // 反复消掉 "x/../"
    var changed = true;
    while (changed) {
        changed = false;
        var k: usize = 0;
        while (k + 3 <= n) : (k += 1) {
            if (out[k] == '/' and k + 3 <= n and std.mem.eql(u8, out[k + 1 .. k + 4], "../")) {
                // 往前找上一段的起点
                var s = k;
                while (s > 0) {
                    s -= 1;
                    if (out[s] == '/') break;
                }
                const from = if (out[s] == '/') s else 0;
                std.mem.copyForwards(u8, out[from .. n - 4], out[k + 4 .. n]);
                n -= (k + 4 - from);
                changed = true;
                break;
            }
        }
    }
    return out[0..n];
}

fn baseName(path: []const u8) []const u8 {
    var i = path.len;
    while (i > 0) {
        i -= 1;
        if (path[i] == '/' or path[i] == '\\') return path[i + 1 ..];
    }
    return path;
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (hay.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        var ok = true;
        for (needle, 0..) |ch, j| {
            const a = std.ascii.toLower(hay[i + j]);
            const b = std.ascii.toLower(ch);
            if (a != b) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

fn indexOfIgnoreCase(hay: []const u8, from: usize, needle: []const u8) ?usize {
    if (needle.len == 0 or hay.len < needle.len) return null;
    var i = from;
    while (i + needle.len <= hay.len) : (i += 1) {
        var ok = true;
        for (needle, 0..) |ch, j| {
            if (std.ascii.toLower(hay[i + j]) != std.ascii.toLower(ch)) {
                ok = false;
                break;
            }
        }
        if (ok) return i;
    }
    return null;
}

fn skipScript(src: []const u8) bool {
    const base = baseName(src);
    if (containsIgnoreCase(base, "testharness.js")) return true;
    if (containsIgnoreCase(base, "testharnessreport.js")) return true;
    if (containsIgnoreCase(base, "idlharness.js")) return true;
    return false;
}

// 从 <script ...> ... </script> 里抽 src 属性
fn attrSrc(attrs: []const u8, out: []u8) []const u8 {
    var i: usize = 0;
    while (i + 4 <= attrs.len) : (i += 1) {
        if (std.ascii.toLower(attrs[i]) == 's' and i + 4 <= attrs.len and
            std.mem.eql(u8, attrs[i .. i + 4], "src="))
        {
            var k = i + 4;
            if (k < attrs.len and (attrs[k] == '"' or attrs[k] == '\'')) {
                const q = attrs[k];
                k += 1;
                var n: usize = 0;
                while (k < attrs.len and attrs[k] != q and n < out.len) : (k += 1) {
                    out[n] = attrs[k];
                    n += 1;
                }
                return out[0..n];
            }
            var n: usize = 0;
            while (k < attrs.len and attrs[k] != ' ' and attrs[k] != '>' and n < out.len) : (k += 1) {
                out[n] = attrs[k];
                n += 1;
            }
            return out[0..n];
        }
    }
    return out[0..0];
}

const FileStat = struct {
    tests: usize = 0,
    pass: usize = 0,
    fail: usize = 0,
    errors: usize = 0,
};

var g_src_buf: [1024]u8 = undefined;
var g_dir_buf: [1024]u8 = undefined;
var g_full_buf: [1024]u8 = undefined;
var g_err_buf: [2048]u8 = undefined;

fn runOne(canvas: ?*anyopaque, harness_src: []const u8, path: []const u8, stat: *FileStat) void {
    const html = readFile(path, &g_html_buf) orelse {
        std.debug.print("F {s} cannot-read\n", .{path});
        return;
    };
    zf.zigfly_canvas_set_viewport(canvas, 800, 600);

    const rt = c.JS_NewRuntime();
    if (rt == null) return;
    defer c.JS_FreeRuntime(rt);
    c.JS_SetMaxStackSize(rt, 4 * 1024 * 1024);
    const ctx = c.JS_NewContext(rt);
    if (ctx == null) return;
    defer c.JS_FreeContext(ctx);

    // 必须在 bridge.install 之前置位：预置脚本靠它决定要不要开「缺成员记录器」
    if (!evalQuiet(ctx, "var __wpt = 1;", &g_err_buf)) {
        std.debug.print("F {s} wpt-flag-failed\n", .{path});
        return;
    }

    const empty = "<html><head></head><body></body></html>";
    const doc = zf.zigfly_doc_create(canvas, empty.ptr, @intCast(empty.len));
    if (doc == null) return;
    defer zf.zigfly_doc_destroy(doc);

    if (!bridge.install(ctx, doc)) {
        const msg = excText(ctx, &g_err_buf);
        std.debug.print("F {s} bridge-failed: {s}\n", .{ path, msg });
        return;
    }

    // harness 本体
    if (!evalQuiet(ctx, harness_src, &g_err_buf)) {
        const msg = excText(ctx, &g_err_buf);
        std.debug.print("F {s} harness-failed: {s}\n", .{ path, msg });
        return;
    }

    const dir = dirOf(path, &g_dir_buf);
    var script_errors: usize = 0;

    // 扫 <script>
    var i: usize = 0;
    while (i + 7 <= html.len) {
        if (!containsIgnoreCase(html[i .. @min(i + 7, html.len)], "<script")) {
            i += 1;
            continue;
        }
        const open_end = std.mem.indexOfScalarPos(u8, html, i, '>') orelse break;
        const attrs = html[i + 7 .. open_end];
        const close = indexOfIgnoreCase(html, open_end, "</script>") orelse break;
        const body = html[open_end + 1 .. close];

        const src = attrSrc(attrs, &g_src_buf);
        if (src.len > 0) {
            if (!skipScript(src)) {
                const full = joinPath(dir, src, &g_full_buf);
                if (readFile(full, &g_js_buf)) |js| {
                    // 外部脚本：出错记一笔，但不打印源码
                    if (!evalQuiet(ctx, js, &g_err_buf)) {
                        script_errors += 1;
                    }
                }
            }
        } else if (body.len > 0) {
            if (!evalQuiet(ctx, body, &g_err_buf)) {
                script_errors += 1;
                if (script_errors <= 3) {
                    const msg = excText(ctx, &g_err_buf);
                    std.debug.print("E {s} <inline> {s}\n", .{ baseName(path), msg });
                }
            }
        }
        i = close + 9;
    }

    drainJobs(rt, 256);

    var counts: [64]u8 = undefined;
    const cnt = evalString(ctx,
        "(function(){var p=0,f=0;for(var i=0;i<__results.length;i++){if(__results[i].status==='PASS')p++;else f++;}return p+','+f;})()",
        &counts);
    var pass_n: usize = 0;
    var fail_n: usize = 0;
    if (std.mem.indexOfScalar(u8, cnt, ',')) |comma| {
        pass_n = std.fmt.parseInt(usize, cnt[0..comma], 10) catch 0;
        fail_n = std.fmt.parseInt(usize, cnt[comma + 1 ..], 10) catch 0;
    }

    stat.tests += pass_n + fail_n;
    stat.pass += pass_n;
    stat.fail += fail_n;
    stat.errors += script_errors;

    std.debug.print("F {s} tests={d} pass={d} fail={d} script_err={d}\n", .{
        baseName(path), pass_n + fail_n, pass_n, fail_n, script_errors,
    });

    // 缺成员明细：__missing 是原型/document 上的记录器攒下来的
    var miss_buf: [2048]u8 = undefined;
    const miss = evalString(ctx,
        "(function(){var o=[],k;for(k in __missing)o.push(k+'='+__missing[k]);return o.slice(0,24).join(',');})()",
        &miss_buf);
    if (miss.len > 0) std.debug.print("X {s} MISS {s}\n", .{ baseName(path), miss });

    // 失败明细：逐条取（数量本就有限）
    const total = pass_n + fail_n;
    if (total > 0) {
        var shown: usize = 0;
        var k: usize = 0;
        var line: [512]u8 = undefined;
        var src_buf: [256]u8 = undefined;
        while (k < total) : (k += 1) {
            const s = std.fmt.bufPrint(
                &src_buf,
                "(function(){{var r=__results[{d}]; return r.status+'|'+r.name+'|'+r.msg;}})()",
                .{k},
            ) catch break;
            const txt = evalString(ctx, s, &line);
            if (std.mem.startsWith(u8, txt, "FAIL|")) {
                if (shown < MAX_FAIL_PRINT) {
                    std.debug.print("R {s} {s}\n", .{ baseName(path), txt });
                    shown += 1;
                }
            }
        }
    }
}

pub fn main() !void {
    const list_raw = readFile(opts.list, &g_list_buf) orelse {
        std.debug.print("SUMMARY files=0 tests=0 pass=0 fail=0 (list not found: {s})\n", .{opts.list});
        return;
    };
    // PS 5.1 的 Set-Content -Encoding UTF8 会带 BOM，路径是 ASCII，直接跳过 3 字节
    var list = list_raw;
    if (list.len >= 3 and list[0] == 0xEF and list[1] == 0xBB and list[2] == 0xBF) list = list[3..];
    const harness_src = readFile(opts.harness, &g_harness_buf) orelse {
        std.debug.print("SUMMARY files=0 tests=0 pass=0 fail=0 (harness not found: {s})\n", .{opts.harness});
        return;
    };

    var host = std.mem.zeroes(zf.zigfly_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.draw_solid_fill = &cbSolidFill;
    host.get_viewport = &cbViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.zigfly_canvas_create(&host);
    if (canvas == null) return;
    defer zf.zigfly_canvas_destroy(canvas);

    var stat = FileStat{};
    var files: usize = 0;
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0) continue;
        if (line[0] == '#') continue;
        runOne(canvas, harness_src, line, &stat);
        files += 1;
    }

    const rate: f64 = if (stat.tests > 0) @as(f64, @floatFromInt(stat.pass)) * 100.0 / @as(f64, @floatFromInt(stat.tests)) else 0;
    std.debug.print("SUMMARY files={d} tests={d} pass={d} fail={d} script_err={d} rate={d:.2}%\n", .{
        files, stat.tests, stat.pass, stat.fail, stat.errors, rate,
    });
}
