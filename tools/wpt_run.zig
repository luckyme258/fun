// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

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
const zf = @import("fun_canvas");
const opts = @import("opts");

const MAX_HTML = 512 * 1024;
const MAX_JS = 512 * 1024;
const MAX_LIST = 1024 * 1024;
/// 每个文件最多打印多少条失败明细。默认 40 是为了日志别爆；要聚某一批失败时用
/// 环境变量 FUN_WPT_FAILPRINT 临时放开（例如 2000），不必改代码重编两套。
const MAX_FAIL_PRINT_DEFAULT: usize = 40;
var g_fail_print: usize = MAX_FAIL_PRINT_DEFAULT;
/// FUN_WPT_STACK=1 时让 harness 把异常栈拼进失败消息（定位 `cannot read property 'x' of undefined`）。
var g_stack: usize = 0;

// --- T7-W-HANG 自证钩子（2026-12-22）--------------------------------------
// FUN_WPT_MEM=1：每个文件跑完打一行 `M <file> rss_kb=.. js_kb=.. js_obj=.. js_str=..`
//   目的：回答「跑 300 多个文件后内存是不是单调涨」，而不是靠猜。
// FUN_WPT_FILEWATCH=<秒>：单文件看门狗。超时打 `WATCH <file> #<序号> sec=.. rss_kb=..`
//   并用专用退出码 94 自杀，把「整轮挂住」变成一条可读记录。
var g_mem: usize = 0;
/// FUN_WPT_SELSTAT=1：开 prelude 的 querySelectorAll 计数器，每文件打一行 `P <file> sel=<c>|<t_ms>|<nodes>|<matches>`
var g_selstat: usize = 0;
var g_watch_s: usize = 0;
const WATCH_EXIT_CODE: u8 = 94;
var g_cur: [512]u8 = @splat(0);
var g_cur_len: usize = 0;
var g_cur_t0: u64 = 0;
var g_js_kb: i64 = 0;
var g_file_idx: usize = 0;

const ProcessMemoryCounters = extern struct {
    cb: u32 = 0,
    PageFaultCount: u32 = 0,
    PeakWorkingSetSize: usize = 0,
    WorkingSetSize: usize = 0,
    QuotaPeakPagedPoolUsage: usize = 0,
    QuotaPagedPoolUsage: usize = 0,
    QuotaPeakNonPagedPoolUsage: usize = 0,
    QuotaNonPagedPoolUsage: usize = 0,
    PagefileUsage: usize = 0,
    PeakPagefileUsage: usize = 0,
};

extern "kernel32" fn K32GetProcessMemoryInfo(h: ?*anyopaque, pmc: *ProcessMemoryCounters, cb: u32) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

/// Zig 0.17 里 std.time.milliTimestamp 已不存在（std.time 只剩 epoch 等），
/// 用 Win32 的单调毫秒计数，跨版本稳定。
fn nowMs() u64 {
    return GetTickCount64();
}

fn rssKb() usize {
    var pmc = ProcessMemoryCounters{};
    pmc.cb = @sizeOf(ProcessMemoryCounters); // 不写 cb 会直接失败
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), &pmc, @sizeOf(ProcessMemoryCounters)) == 0) return 0;
    return pmc.WorkingSetSize / 1024;
}

fn watchThread() void {
    while (true) {
        Sleep(1000);
        const lim = g_watch_s;
        if (lim == 0) continue;
        const n = g_cur_len;
        if (n == 0) continue;
        const el = nowMs() - g_cur_t0;
        if (el >= @as(u64, @intCast(lim)) * 1000) {
            std.debug.print("WATCH {s} #{d} sec={d} rss_kb={d} js_kb={d} exit={d}\n", .{
                g_cur[0..n], g_file_idx, el / 1000, rssKb(), g_js_kb, WATCH_EXIT_CODE,
            });
            std.process.exit(WATCH_EXIT_CODE);
        }
    }
}


/// 读环境变量当无符号十进制。本版 std 的 env API 已变（见 probe_net.zig:46 的注释），
/// 一律直接问内核，写法与本仓库其它探针一致。
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
fn envUsize(name: [*:0]const u16, dflt: usize) usize {
    var wbuf: [32]u16 = undefined;
    const got = GetEnvironmentVariableW(name, &wbuf, wbuf.len);
    if (got == 0 or got > wbuf.len) return dflt;
    // 2026-12-22 修正：原实现写 `len = got - 1`（按「got 含结尾 0」算），实测这台机器上
    // GetEnvironmentVariableW 的返回值已经是「不含结尾 0 的字符数」，于是最后一位被吃掉：
    // FUN_WPT_FILEWATCH=120 被解析成 12、FUN_WPT_MEM=1 被解析成 0（等于开关静默失效）。
    // 现在不猜语义：从头逐个读，遇到 0 或非数字即止。
    var v: usize = 0;
    var any = false;
    for (wbuf[0..@min(got, wbuf.len)]) |d| {
        if (d == 0) break;
        if (d < '0' or d > '9') return dflt;
        v = v * 10 + (d - '0');
        any = true;
    }
    if (!any) return dflt;
    return v;
}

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

// 性能守卫类用例：它们对集合做千万级下标读，靠的是浏览器原生 NodeList。
// 纯 JS 实现再快也过不去（实测把整轮拖成假死），所以显式跳过并计入 skipped，不混进通过率。
fn skipFile(path: []const u8) bool {
    const base = baseName(path);
    if (containsIgnoreCase(base, "static-length-getter-tampered")) return true;
    if (containsIgnoreCase(base, "NodeList-Iterable")) return true;
    return false;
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
var g_inject_buf: [MAX_JS + 64]u8 = undefined;
// T7-W-STYLE：给 litehtml 的「整篇文档」文本。只剥 <script>，<style> 必须留下——
// 样式规则只能在 document 创建时（parse 阶段 274-293 行）进 m_styles，
// 之后追加的 <style> 只会进 m_css 队列，没人解析。
var g_docbuf: [MAX_HTML]u8 = undefined;

// 小工具：raw[i..] 是不是 "<name" 且 name 后面跟的是属性分隔符或 '>'
fn tagAt(raw: []const u8, i: usize, name: []const u8) bool {
    if (i >= raw.len or raw[i] != '<') return false;
    const j = i + 1;
    if (j >= raw.len or raw[j] == '/') return false;
    if (j + name.len > raw.len) return false;
    if (!std.ascii.eqlIgnoreCase(raw[j .. j + name.len], name)) return false;
    if (j + name.len == raw.len) return true;
    const nx = raw[j + name.len];
    return nx == '>' or nx == ' ' or nx == '\t' or nx == '\n' or nx == '\r' or nx == '/';
}

fn findCloseTag(raw: []const u8, from: usize, name: []const u8) ?usize {
    var i = from;
    while (indexOfIgnoreCase(raw, i, "</")) |p| {
        const j = p + 2;
        if (j + name.len <= raw.len and std.ascii.eqlIgnoreCase(raw[j .. j + name.len], name)) {
            if (std.mem.indexOfScalarPos(u8, raw, p, '>')) |e| return e + 1;
        }
        i = p + 2;
    }
    return null;
}

// 整块要丢掉的元素（连同内容）：脚本、样式、标题、head 里的东西
fn stripBlock(raw: []const u8, i: usize) ?usize {
    const names = [_][]const u8{ "script", "style", "title", "head", "noscript" };
    for (names) |nm| {
        if (tagAt(raw, i, nm)) {
            if (findCloseTag(raw, i + 1, nm)) |e| return e;
            return raw.len;
        }
    }
    return null;
}

// 单个标签直接丢掉：meta/link/base/html/body 这些不该进 body
fn skipToGt(raw: []const u8, i: usize) usize {
    if (std.mem.indexOfScalarPos(u8, raw, i, '>')) |e| return e + 1;
    return raw.len;
}

// 只剥 <script>…</script>（那是单独执行的），<style> 原样保留：
// 计算样式要它，而 DOM 断言看的是 JS 侧自己那份（injectBody 那份仍然剥掉 style）。
// 环境层开关（AGENTS.md §8.2）：默认关，走老的空骨架。
// 开了才把整篇 HTML（含 <style>）交给 litehtml —— 那时计算样式才真的成立，
// 但它是「所有用例的地基」，必须由抽样/对账证明 DOWN=0 才能进主干。
fn fullDocEnabled() bool {
    // 2026-12-21 起默认开：391 文件全量实测 DOWN=0、UP=+4（3733 -> 3737），
    // 证据见 docs/T7-E-WPT基线.md §25-7。留反向开关，一行就能退回空骨架。
    // 环境变量名沿用 FUN_WPT_FULLDOC（=1 仍然表示「开」），另加 FUN_WPT_NOSTYLE=1 强制关。
    if (std.c.getenv("FUN_WPT_NOSTYLE") != null) return false;
    return true;
}

fn docHtml(raw: []const u8) []const u8 {
    // 只把「样式」搬进 head，body 留空。
    //
    // 为什么不整篇塞进去：body 的内容紧接着就会被 injectBody 那份替换掉
    // （__zf_replace 是 replace 语义），塞了也白塞；而 <style> 一旦落在 body 里，
    // 就会被这次替换**连带铲掉** —— 焦点批 focus-within 的样式用例正是这么失效的。
    // 放进 head 它才活到最后，并且 append_children_from_string 会给新节点 apply m_styles，
    // 规则对后建的 DOM 一样有效。
    const head_open = "<html><head>";
    var n: usize = 0;
    const cap = g_docbuf.len;
    @memcpy(g_docbuf[0..head_open.len], head_open);
    n = head_open.len;

    var i: usize = 0;
    while (i < raw.len and n + 32 < cap) {
        if (raw[i] == '<' and tagAt(raw, i, "style")) {
            const end = findCloseTag(raw, i + 1, "style") orelse break;
            const block = raw[i..end];
            if (n + block.len + 16 > cap) break;
            @memcpy(g_docbuf[n .. n + block.len], block);
            n += block.len;
            i = end;
            continue;
        }
        i += 1;
    }
    const tail = "</head><body></body></html>";
    if (n + tail.len > cap) return g_docbuf[0..head_open.len];
    @memcpy(g_docbuf[n .. n + tail.len], tail);
    n += tail.len;
    return g_docbuf[0..n];
}

fn startsWithAtIgnoreCase(s: []const u8, i: usize, p: []const u8) bool {
    if (i + p.len > s.len) return false;
    return std.ascii.eqlIgnoreCase(s[i .. i + p.len], p);
}

fn stripSingleTag(raw: []const u8, i: usize) ?usize {
    const self_closing = [_][]const u8{ "meta", "link", "base" };
    const closing = [_][]const u8{ "html", "head", "body", "title" };
    for (self_closing) |nm| {
        if (tagAt(raw, i, nm)) return skipToGt(raw, i);
    }
    if (startsWithAtIgnoreCase(raw, i, "</")) {
        for (closing) |nm| {
            if (startsWithAtIgnoreCase(raw, i + 2, nm)) return skipToGt(raw, i);
        }
    }
    if (startsWithAtIgnoreCase(raw, i, "<!doctype")) return skipToGt(raw, i);
    return null;
}

// 把 <body> 里的静态标记送进 document.body.innerHTML。
// 顺手剥掉 <script>…</script>（那是单独执行的）和 <style>（对 DOM 断言无意义）。
// 很多 WPT 文件根本不写 <body>（HTML 允许省略），这时候把整篇当 body 素材，
// 靠 strip* 把 doctype / head / meta / title 摘掉 —— 不这么做，那些文件的
// document.getElementById 全是 null，用例还没开始就空了。
// 返回送进去的字节数。
fn injectBody(ctx: ?*c.JSContext, html: []const u8) ?usize {
    var raw: []const u8 = html;
    var attrs: []const u8 = "";
    if (indexOfIgnoreCase(html, 0, "<body")) |open| {
        if (std.mem.indexOfScalarPos(u8, html, open, '>')) |open_end| {
            const close = indexOfIgnoreCase(html, open_end, "</body>") orelse html.len;
            raw = html[open_end + 1 .. close];
            attrs = html[open + 5 .. open_end];
        }
    }

    var n: usize = 0;
    const cap = g_inject_buf.len - 64;
    const head = "document.body.innerHTML=\"";
    @memcpy(g_inject_buf[0..head.len], head);
    n = head.len;

    var i: usize = 0;
    while (i < raw.len and n + 8 < cap) {
        if (raw[i] == '<') {
            if (stripBlock(raw, i)) |next| {
                i = next;
                continue;
            }
            if (stripSingleTag(raw, i)) |next| {
                i = next;
                continue;
            }
        }
        const ch = raw[i];
        switch (ch) {
            '"' => {
                g_inject_buf[n] = '\\';
                g_inject_buf[n + 1] = '"';
                n += 2;
            },
            '\\' => {
                g_inject_buf[n] = '\\';
                g_inject_buf[n + 1] = '\\';
                n += 2;
            },
            '\n' => {
                g_inject_buf[n] = '\\';
                g_inject_buf[n + 1] = 'n';
                n += 2;
            },
            '\r' => {
                g_inject_buf[n] = '\\';
                g_inject_buf[n + 1] = 'r';
                n += 2;
            },
            '\t' => {
                g_inject_buf[n] = '\\';
                g_inject_buf[n + 1] = 't';
                n += 2;
            },
            else => {
                g_inject_buf[n] = ch;
                n += 1;
            },
        }
        i += 1;
    }
    const tail = "\";";
    @memcpy(g_inject_buf[n .. n + tail.len], tail);
    n += tail.len;

    // <body id="body" class=…> 自己的属性也得落到 document.body 上，
    // 否则 `closest('body')` 这类断言比 id 时永远拿到空串。
    var ai: usize = 0;
    while (ai < attrs.len and n + 96 < cap) {
        while (ai < attrs.len and (attrs[ai] == ' ' or attrs[ai] == '\t' or attrs[ai] == '\n' or attrs[ai] == '\r' or attrs[ai] == '/')) ai += 1;
        if (ai >= attrs.len) break;
        var ks = ai;
        while (ai < attrs.len and attrs[ai] != '=' and attrs[ai] != ' ' and attrs[ai] != '\t') ai += 1;
        const key = attrs[ks..ai];
        var val: []const u8 = "";
        if (ai < attrs.len and attrs[ai] == '=') {
            ai += 1;
            if (ai < attrs.len and (attrs[ai] == '"' or attrs[ai] == '\'')) {
                const q = attrs[ai];
                ai += 1;
                ks = ai;
                while (ai < attrs.len and attrs[ai] != q) ai += 1;
                val = attrs[ks..@min(ai, attrs.len)];
                if (ai < attrs.len) ai += 1;
            } else {
                ks = ai;
                while (ai < attrs.len and attrs[ai] != ' ') ai += 1;
                val = attrs[ks..ai];
            }
        }
        if (key.len == 0) break;
        const pre = ";document.body.setAttribute(\"";
        @memcpy(g_inject_buf[n .. n + pre.len], pre);
        n += pre.len;
        for (key) |ch| {
            if (n + 8 >= cap) break;
            g_inject_buf[n] = ch;
            n += 1;
        }
        const mid = "\",\"";
        @memcpy(g_inject_buf[n .. n + mid.len], mid);
        n += mid.len;
        for (val) |ch| {
            if (n + 8 >= cap) break;
            g_inject_buf[n] = if (ch == '"' or ch == '\\') ' ' else ch;
            n += 1;
        }
        const end = "\")";
        @memcpy(g_inject_buf[n .. n + end.len], end);
        n += end.len;
    }

    g_inject_buf[n] = 0;

    if (!evalQuiet(ctx, g_inject_buf[0..n], &g_err_buf)) return null;
    return n;
}

// ---- T7-W-C：iframe 帧源 ----
// 按用例所在目录解析 iframe.src 并读文件。只认相对路径：拒 scheme、拒 //host、拒绝对路径与 ".."。
// 读不到打一行 FRAME-MISS（不发假 load —— 发假的会把 timeout 换成 assert 失败，掩盖真因）。
// 文件读法跟本文件其它地方一致：Zig 0.17 顶层 std.fs 没有 cwd()/readFileAlloc，直接走 libc stdio。
const FrameCtx = struct {
    dir: []const u8,
    // WPT 里 iframe 大量用根相对路径（"/common/dummy.xml"）：按用例目录拼一定读不到，
    // 必须按检出根拼。根由 FUN_WPT_ROOT 给，缺省退化成「拒绝根相对路径」。
    root: []const u8,
    path_buf: [4096]u8 = undefined,
};

var g_frame_file_buf: [4 * 1024 * 1024]u8 = undefined;

fn frameLoader(ctx: ?*anyopaque, url: []const u8, out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator) bool {
    const fc: *FrameCtx = @ptrCast(@alignCast(ctx orelse return false));
    var u = url;
    if (std.mem.indexOfScalar(u8, u, '?')) |q| u = u[0..q];
    if (std.mem.indexOfScalar(u8, u, '#')) |q| u = u[0..q];
    if (u.len == 0) return false;
    if (std.mem.indexOf(u8, u, "://") != null) return false;
    if (u.len > 1 and u[0] == '/' and u[1] == '/') return false;
    if (std.mem.indexOf(u8, u, "..") != null) return false;
    var p: []const u8 = undefined;
    if (u[0] == '/' or u[0] == '\\') {
        if (fc.root.len == 0) return false;
        p = joinPath(fc.root, u[1..], &fc.path_buf);
    } else {
        p = joinPath(fc.dir, u, &fc.path_buf);
    }
    const f = fopen(toCString(p), "rb") orelse {
        std.debug.print("L FRAME-MISS {s}\n", .{u});
        return false;
    };
    defer _ = fclose(f);
    const got = fread(g_frame_file_buf[0..].ptr, 1, g_frame_file_buf.len, f);
    out.clearRetainingCapacity();
    out.appendSlice(alloc, g_frame_file_buf[0..got]) catch return false;
    return true;
}

fn runOne(canvas: ?*anyopaque, harness_src: []const u8, path: []const u8, stat: *FileStat) void {
    const html = readFile(path, &g_html_buf) orelse {
        std.debug.print("F {s} cannot-read\n", .{path});
        return;
    };
    zf.fun_canvas_set_viewport(canvas, 800, 600);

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

    const doc_src = if (fullDocEnabled())
        docHtml(html)
    else
        "<html><head></head><body></body></html>";
    const doc = zf.fun_doc_create(canvas, doc_src.ptr, @intCast(doc_src.len));
    if (doc == null) return;
    defer zf.fun_doc_destroy(doc);

    if (!bridge.install(ctx, doc)) {
        const msg = excText(ctx, &g_err_buf);
        std.debug.print("F {s} bridge-failed: {s}\n", .{ path, msg });
        return;
    }

    // harness 本体（先把栈开关写进全局，harness 里 __errText 读它）
    if (g_stack != 0) _ = evalQuiet(ctx, "globalThis.__envStack = 1;", &g_err_buf);
    // FUN_WPT_SELFTEST=1：只测引擎基线（不动清单），用来把「引擎慢」和「选择器慢」分开
    if (envUsize(std.unicode.utf8ToUtf16LeStringLiteral("FUN_WPT_SELFTEST"), 0) != 0) {
        var sb: [512]u8 = undefined;
        const r = evalString(ctx,
            "(function(){var t0=Date.now(),s=0,i;" ++
            "for(i=0;i<1000000;i++)s+=i;var t1=Date.now();" ++
            "var o={x:1};for(i=0;i<500000;i++)s+=o.x;var t2=Date.now();" ++
            "var st='abc';for(i=0;i<200000;i++)s+=('a'+st).toLowerCase().length;var t3=Date.now();" ++
            "var re=/\\s/;for(i=0;i<200000;i++){if(re.test('x'))s++;}var t4=Date.now();" ++
            "return 'loop1M='+(t1-t0)+'ms prop0.5M='+(t2-t1)+'ms str0.2M='+(t3-t2)+'ms re0.2M='+(t4-t3)+'ms';})()",
            &sb,
        );
        std.debug.print("SELFTEST {s}\n", .{r});
        return;
    }
    if (g_selstat != 0) _ = evalQuiet(ctx, "globalThis.__selprof = 1; if (globalThis.__sel) __sel.on = 1;", &g_err_buf);
    if (!evalQuiet(ctx, harness_src, &g_err_buf)) {
        const msg = excText(ctx, &g_err_buf);
        std.debug.print("F {s} harness-failed: {s}\n", .{ path, msg });
        return;
    }

    // 把测试页面的 body 标记喂进 document —— 不做这一步，所有「先有一段静态 HTML 再断言」
    // 的用例（closest / attributes / form-owner …）永远看不到那些元素。
    if (injectBody(ctx, html)) |n| {
        std.debug.print("B {s} bytes={d}\n", .{ baseName(path), n });
    }

    const dir = dirOf(path, &g_dir_buf);
    // T7-W-C：把这一例的目录交给 bridge 的 iframe 帧源（runOne 返回前一直有效）
    const wpt_root: []const u8 = if (std.c.getenv("FUN_WPT_ROOT")) |r| std.mem.span(r) else "";
    var frame_ctx = FrameCtx{ .dir = dir, .root = wpt_root };
    bridge.setFrameLoader(@ptrCast(&frame_ctx), &frameLoader);
    defer bridge.setFrameLoader(null, null);
    var script_errors: usize = 0;

    // 扫 <script>
    var i: usize = 0;
    // 页面脚本执行前把带 id 的元素挂到全局（window.<id> 具名访问），此时树已镜像完
    _ = evalQuiet(ctx, "if (typeof __namedRescan === 'function') __namedRescan();", &g_err_buf);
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
    // WPT 的异步用例几乎都以 window.addEventListener('load', …) 起跑，而这里没有事件循环
    // 自动发 load —— 不显式派发，整篇就是 TypeError: not a function（window 上没有该方法）
    // 或 timeout: async test never completed。顺序照规范：iframe 先、document 后。
    _ = evalQuiet(ctx, "if (typeof __fireLoad === 'function') __fireLoad();", &g_err_buf);
    drainJobs(rt, 256);
    // 串行跑测试队列（2026-12-21）：test / promise_test 按声明顺序一条跑完再下一条，
    // 语义对齐真 WPT。驱动方式就是抽干微任务——rAF 是微任务垫片，抽一轮推进一帧。
    _ = evalQuiet(ctx, "if (typeof __runQueued === 'function') __runQueued();", &g_err_buf);
    var flag_buf: [8]u8 = undefined;
    var q_guard: usize = 0;
    while (q_guard < 400) : (q_guard += 1) {
        drainJobs(rt, 256);
        const f = evalString(ctx, "(typeof __ptAllDone !== 'undefined' && __ptAllDone) ? 'Y' : 'N'", &flag_buf);
        if (f.len == 1 and f[0] == 'Y') break;
    }
    drainJobs(rt, 64);
    // 收尾：没结束的 async_test（等 iframe.onload 之类）显式记 FAIL，
    // 不许静默消失——否则分母会缩水，通过率虚高。
    _ = evalQuiet(ctx, "if (typeof __finalize === 'function') __finalize();", &g_err_buf);

    // SKIP 单独数，不计进 tests/pass/fail（assert_implements_optional 用）
    var counts: [64]u8 = undefined;
    const cnt = evalString(ctx,
        "(function(){var p=0,f=0,s=0;for(var i=0;i<__results.length;i++){var st=__results[i].status;if(st==='PASS')p++;else if(st==='SKIP')s++;else f++;}return p+','+f+','+s;})()",
        &counts);
    var pass_n: usize = 0;
    var fail_n: usize = 0;
    var skip_n: usize = 0;
    if (std.mem.indexOfScalar(u8, cnt, ',')) |comma| {
        pass_n = std.fmt.parseInt(usize, cnt[0..comma], 10) catch 0;
        const rest = cnt[comma + 1 ..];
        if (std.mem.indexOfScalar(u8, rest, ',')) |comma2| {
            fail_n = std.fmt.parseInt(usize, rest[0..comma2], 10) catch 0;
            skip_n = std.fmt.parseInt(usize, rest[comma2 + 1 ..], 10) catch 0;
        } else {
            fail_n = std.fmt.parseInt(usize, rest, 10) catch 0;
        }
    }

    stat.tests += pass_n + fail_n;
    stat.pass += pass_n;
    stat.fail += fail_n;
    stat.errors += script_errors;

    std.debug.print("F {s} tests={d} pass={d} fail={d} skip={d} script_err={d}\n", .{
        baseName(path), pass_n + fail_n, pass_n, fail_n, skip_n, script_errors,
    });

    if (g_mem != 0) {
        var u: c.JSMemoryUsage = std.mem.zeroes(c.JSMemoryUsage);
        c.JS_ComputeMemoryUsage(rt.?, &u); // rt 在本文件内还在，延迟 free 在 return 时才执行
        g_js_kb = @intCast(@divTrunc(u.memory_used_size, 1024));
        std.debug.print("M {s} ms={d} rss_kb={d} js_kb={d} js_obj={d} js_str={d}\n", .{
            baseName(path), nowMs() - g_cur_t0, rssKb(), g_js_kb, u.obj_count, u.str_count,
        });
        if (g_selstat != 0) {
            var pb: [768]u8 = undefined;
            const ps = evalString(ctx,
                "(function(){var S=__sel; if(!S) return '0|0|0|0|0|0|0|0|0|-';var o=[S.c,S.t,S.n,S.m,S.p,S.pt,S.q,S.qe,S.sn,S.tt,S.at,S.ain,S.ak].join('|'); return o+'|'+JSON.stringify(S.pc);})()",
                &pb);
            std.debug.print("P {s} sel={s}\n", .{ baseName(path), ps });
        }
    }

    // 缺成员明细：__missing 是原型/document 上的记录器攒下来的
    var miss_buf: [2048]u8 = undefined;
    const miss = evalString(ctx,
        "(function(){var o=[],k;for(k in __missing)o.push(k+'='+__missing[k]);return o.slice(0,24).join(',');})()",
        &miss_buf);
    if (miss.len > 0) std.debug.print("X {s} MISS {s}\n", .{ baseName(path), miss });

    // 失败明细：逐条取（数量本就有限）。索引要覆盖 SKIP，否则会漏掉排在后半的 FAIL
    const total = pass_n + fail_n + skip_n;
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
                if (shown < g_fail_print) {
                    std.debug.print("R {s} {s}\n", .{ baseName(path), txt });
                    shown += 1;
                }
            }
        }
    }
}

pub fn main() !void {
    g_fail_print = envUsize(std.unicode.utf8ToUtf16LeStringLiteral("FUN_WPT_FAILPRINT"), MAX_FAIL_PRINT_DEFAULT);
    g_stack = envUsize(std.unicode.utf8ToUtf16LeStringLiteral("FUN_WPT_STACK"), 0);
    g_mem = envUsize(std.unicode.utf8ToUtf16LeStringLiteral("FUN_WPT_MEM"), 0);
    g_selstat = envUsize(std.unicode.utf8ToUtf16LeStringLiteral("FUN_WPT_SELSTAT"), 0);
    g_watch_s = envUsize(std.unicode.utf8ToUtf16LeStringLiteral("FUN_WPT_FILEWATCH"), 0);
    if (g_watch_s > 0) {
        const th = std.Thread.spawn(.{}, watchThread, .{}) catch null;
        if (th) |t| t.detach();
    }
    if (g_fail_print == 0) g_fail_print = MAX_FAIL_PRINT_DEFAULT;
    // 配置自证：跑测器一律先报自己这套开关，避免「以为开了其实没开」的空跑
    std.debug.print("[wpt] cfg mem={d} watch_s={d} failprint={d} stack={d} selstat={d}\n", .{ g_mem, g_watch_s, g_fail_print, g_stack, g_selstat });
    // 清单路径允许被环境变量覆盖（FUN_WPT_LIST）：这样一次编译就能并行跑多种清单，
    // 不必为每块重新编（-Dwpt-list 是编译期常量，改一次要重编 wpt_run）。
    const list_path: []const u8 = blk: {
        if (std.c.getenv("FUN_WPT_LIST")) |p| {
            const sp = std.mem.span(p);
            if (sp.len > 0) break :blk sp;
        }
        break :blk opts.list;
    };
    const list_raw = readFile(list_path, &g_list_buf) orelse {
        std.debug.print("SUMMARY files=0 tests=0 pass=0 fail=0 (list not found: {s})\n", .{list_path});
        return;
    };
    // PS 5.1 的 Set-Content -Encoding UTF8 会带 BOM，路径是 ASCII，直接跳过 3 字节
    var list = list_raw;
    if (list.len >= 3 and list[0] == 0xEF and list[1] == 0xBB and list[2] == 0xBF) list = list[3..];
    const harness_src = readFile(opts.harness, &g_harness_buf) orelse {
        std.debug.print("SUMMARY files=0 tests=0 pass=0 fail=0 (harness not found: {s})\n", .{opts.harness});
        return;
    };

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
    if (canvas == null) return;
    defer zf.fun_canvas_destroy(canvas);

    var stat = FileStat{};
    var files: usize = 0;
    var skipped: usize = 0;
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0) continue;
        if (line[0] == '#') continue;
        if (skipFile(line)) {
            skipped += 1;
            std.debug.print("S {s} (perf-guard)\n", .{baseName(line)});
            continue;
        }
        g_file_idx = files + 1;
        const bn = baseName(line);
        const bn_n = @min(bn.len, g_cur.len);
        @memcpy(g_cur[0..bn_n], bn[0..bn_n]);
        g_cur_t0 = nowMs();
        g_cur_len = bn_n; // 最后写长度：看门狗读到非零时，名字已经就位
        runOne(canvas, harness_src, line, &stat);
        g_cur_len = 0;
        files += 1;
    }

    const rate: f64 = if (stat.tests > 0) @as(f64, @floatFromInt(stat.pass)) * 100.0 / @as(f64, @floatFromInt(stat.tests)) else 0;
    std.debug.print("SUMMARY files={d} skipped={d} tests={d} pass={d} fail={d} script_err={d} rate={d:.2}%\n", .{
        files, skipped, stat.tests, stat.pass, stat.fail, stat.errors, rate,
    });
}
