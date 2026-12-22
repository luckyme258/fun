// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 页面脚本宿主：一份文档配一个 QuickJS 运行时 + 一个装好 DOM 绑定的 context。
//!
//! 为什么不建在 `page.zig` 里：Page 还扛着 gfx / 宿主窗口，而「跑脚本」这件事
//! 只需要 litehtml 文档和 DOM 桥。拆出来之后探针可以不起 D3D11、不开窗口，
//! 直接把 `<script>` 跑在真文档上对账。
//!
//! 三条口径，别混：
//!   - 只跑**内联**脚本（`<script>...</script>`）。带 `src=` 的跳过——现在没有网络栈，
//!     外链脚本归 T7-F 之后再说。
//!   - 每次 eval 之后把微任务抽干（`JS_ExecutePendingJob`）。React / Vue 的调度全在
//!     微任务里，不抽干就看不出它们干了什么。
//!   - 异常不抛给宿主，抄进 `err` 供探针打印：真站点一个脚本炸了不能把整页拖死。

const std = @import("std");
const c = @import("quickjs_c");
const bridge = @import("bridge");

const dbg_dump = false;

extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn QueryPerformanceCounter(cnt: *i64) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceFrequency(freq: *i64) callconv(.winapi) i32;

fn nowMs() i64 {
    return @intCast(GetTickCount64());
}

/// QPC 纳秒。分段计时用毫秒不够：rt / install 都在 10~40ms 量级，差几毫秒就分不出来。
fn nowNs() i64 {
    const S = struct {
        var freq: i64 = 0;
    };
    if (S.freq == 0) {
        var f: i64 = 0;
        _ = QueryPerformanceFrequency(&f);
        S.freq = if (f == 0) 1 else f;
    }
    var cnt: i64 = 0;
    _ = QueryPerformanceCounter(&cnt);
    return @intCast(@divTrunc(@as(i128, cnt) * 1_000_000_000, S.freq));
}

fn nsToMs(ns: i64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
}

/// `FUN_JS_SPLIT=1`：把 script 段拆成 rt / install / run 三段打印（T21-A）。
fn splitOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        // 同一套统计开关：FUN_STATS 打开就出 [js] 三段（FUN_JS_SPLIT=1 仍然单独可用）
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_JS_SPLIT"), &wbuf, wbuf.len);
        var w2: [8]u16 = undefined;
        const n2 = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_STATS"), &w2, w2.len);
        const on = (n > 0 and wbuf[0] == '1') or (n2 > 0 and w2[0] != '0');
        S.cached = if (on) 1 else 0;
    }
    return S.cached == 1;
}

/// 单页脚本总执行预算。百度那种页面光跑脚本能烧掉 100 秒（实测 103 s），
/// 老机器上这不是"慢"，是"打不开"。抓取有闸门，执行也必须有。
pub const exec_budget_ms: i64 = 1500;

/// 现场的预算（`FUN_JS_MS=3000` 可以现场试更宽的闸；不设就用默认）。
var g_budget_ms: i64 = exec_budget_ms;

extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, n: u32) callconv(.winapi) u32;

fn readBudgetEnv() i64 {
    // 名字就地转 UTF-16（"FUN_JS_MS" 9 个字符），不引分配器
    const name = [_]u16{ 'F', 'U', 'N', '_', 'J', 'S', '_', 'M', 'S', 0 };
    var buf: [32]u16 = undefined;
    const n = GetEnvironmentVariableW(@ptrCast(&name), &buf, buf.len);
    if (n == 0 or n >= buf.len) return exec_budget_ms;
    var ms: i64 = 0;
    for (buf[0..n]) |ch| {
        if (ch < '0' or ch > '9') return exec_budget_ms;
        ms = ms * 10 + @as(i64, @intCast(ch - '0'));
    }
    return if (ms > 0) ms else exec_budget_ms;
}

/// 当前这一轮的截止时刻（0 = 不设限）。单线程串行 eval，所以一个全局够用。
var g_deadline: i64 = 0;

fn onInterrupt(ctx: ?*c.JSContext, o: ?*anyopaque) callconv(.c) c_int {
    _ = ctx;
    _ = o;
    if (g_deadline == 0) return 0;
    return if (nowMs() > g_deadline) -1 else 0;
}

/// 把源码拷成 NUL 结尾再交给 quickjs。
///
/// 这条是实测踩出来的，不是保险：eval(tail[0..10]) 里 tail 是
/// "var q = 1; <bad>"，长度只给 10，quickjs 却把后面的 <bad> 也吃进源码，
/// 报 SyntaxError: unexpected token in expression: '<' —— 这一版构建里
/// input_len 靠不住（按 strlen 走）。所以不赌长度参数，统一补 \0。
fn evalNul(self: *Script, src: []const u8, filename: [:0]const u8) ?c.JSValue {
    const ctx = self.ctx orelse return null;
    const stack_cap = 16 * 1024;
    if (src.len < stack_cap) {
        var buf: [stack_cap]u8 = undefined;
        @memcpy(buf[0..src.len], src);
        buf[src.len] = 0;
        return c.JS_Eval(ctx, &buf, src.len, filename.ptr, c.JS_EVAL_TYPE_GLOBAL);
    }
    const heap = std.heap.page_allocator.allocSentinel(u8, src.len, 0) catch return null;
    defer std.heap.page_allocator.free(heap);
    @memcpy(heap[0..src.len], src);
    return c.JS_Eval(ctx, heap.ptr, src.len, filename.ptr, c.JS_EVAL_TYPE_GLOBAL);
}

pub const Script = struct {
    rt: ?*c.JSRuntime = null,
    ctx: ?*c.JSContext = null,
    /// context 建起来并装好 DOM 绑定才算 ok；否则 eval 一律返回 false。
    ok: bool = false,
    /// 成功执行过的脚本段数（失败的不算）
    ran: u32 = 0,
    /// 页里遇到的 `<script src>` 个数（含后面被闸门挡下的）
    external: u32 = 0,
    /// 被跳过/被挡的脚本段数
    skipped: u32 = 0,
    /// 这一页有脚本被时间闸门打断（页面通常只渲染了一半）
    timed_out: bool = false,
    /// T24-0 取证：上一轮 `runAll` 的实测。只给仪表读，产品路径不看。
    last_wall_ms: f64 = 0,
    last_max_ms: f64 = 0,
    last_scripts: u32 = 0,
    /// T24-J1：三段预热判据（ns）。rt/shim 在 init 里定，page 每轮 runAll 定
    init_t0: i64 = 0,
    seg_rt_ns: i64 = 0,
    seg_shim_ns: i64 = 0,
    /// T24-J2：shim 内部再分编译/执行两段
    seg_shim_c_ns: i64 = 0,
    seg_shim_e_ns: i64 = 0,
    /// 被闸门切断的次数（cutoff 计数，不只是 bool）
    cutoffs: u32 = 0,
    /// 最后一次异常的文本（ASCII 兜底，真错因以它为准）
    err: [512]u8 = undefined,
    err_len: usize = 0,

    pub fn init(doc: *anyopaque) Script {
        var self = Script{};
        const split = splitOn();
        const t0: i64 = if (split) nowNs() else 0;
        self.init_t0 = t0;
        const rt = c.JS_NewRuntime() orelse return self;
        self.rt = rt;
        // 默认 1MB 栈只够 14 层递归（React 的 fiber 会更深），给到 4MB。
        c.JS_SetMaxStackSize(rt, 4 * 1024 * 1024);
        // 执行闸门：超预算就让引擎自己抛 interrupt，把页面还回来
        c.JS_SetInterruptHandler(rt, &onInterrupt, null);
        const ctx = c.JS_NewContext(rt) orelse {
            c.JS_FreeRuntime(rt);
            self.rt = null;
            return self;
        };
        self.ctx = ctx;
        const t1: i64 = if (split) nowNs() else 0;
        if (!bridge.install(ctx, doc)) {
            self.captureError(ctx);
            c.JS_FreeContext(ctx);
            self.ctx = null;
            return self;
        }
        self.ok = true;
        if (split) {
            const t2 = nowNs();
            self.seg_rt_ns = t1 - t0;
            self.seg_shim_ns = t2 - t1;
            self.seg_shim_c_ns = bridge.shim_compile_ns;
            self.seg_shim_e_ns = bridge.shim_exec_ns;
        }
        return self;
    }

    pub fn deinit(self: *Script) void {
        if (self.ctx) |ctx| c.JS_FreeContext(ctx);
        if (self.rt) |rt| c.JS_FreeRuntime(rt);
        self.ctx = null;
        self.rt = null;
        self.ok = false;
    }

    pub fn lastError(self: *const Script) []const u8 {
        return self.err[0..self.err_len];
    }

    fn captureError(self: *Script, ctx: ?*c.JSContext) void {
        self.err_len = 0;
        const exc = c.JS_GetException(ctx);
        if (c.JS_IsNull(exc) or c.JS_IsUndefined(exc)) {
            c.JS_FreeValue(ctx, exc);
            return;
        }
        var len: usize = 0;
        const s = c.JS_ToCStringLen2(ctx, &len, exc, false);
        c.JS_FreeValue(ctx, exc);
        if (s == null) return;
        defer c.JS_FreeCString(ctx, s);
        const n = @min(len, self.err.len);
        @memcpy(self.err[0..n], s[0..n]);
        self.err_len = n;
    }

    /// 抽干微任务。返回执行了几个 job（探针靠这个数证明 Promise 真的跑了）。
    pub fn drainJobs(self: *Script) u32 {
        const rt = self.rt orelse return 0;
        var n: u32 = 0;
        var pctx: ?*c.JSContext = null;
        while (c.JS_ExecutePendingJob(rt, &pctx) > 0) {
            if (g_deadline != 0 and nowMs() > g_deadline) self.timed_out = true;
            n += 1;
            if (n > 4096) break; // 站点死循环的话别把构建卡死
        }
        return n;
    }

    /// 跑一段脚本。成功 = 没有异常（返回值丢弃）。
    pub fn eval(self: *Script, src: []const u8) bool {
        return self.evalAs(src, "inline.js");
    }

    /// 同 `eval`，但给探针/外链脚本一个可辨认的文件名（异常里能看出是哪一段）。
    pub fn evalAs(self: *Script, src: []const u8, name: [:0]const u8) bool {
        const ctx = self.ctx orelse return false;
        const r = evalNul(self, src, name) orelse return false;
        if (c.JS_IsException(r)) {
            self.captureError(ctx);
            if (std.mem.indexOf(u8, self.lastError(), "interrupt") != null) {
                self.timed_out = true;
                self.cutoffs += 1;
            }
            c.JS_FreeValue(ctx, r);
            return false;
        }
        c.JS_FreeValue(ctx, r);
        _ = self.drainJobs();
        self.ran += 1;
        return true;
    }

    /// 跑一段脚本并把结果当 int32 取回来（探针用）。
    pub fn evalInt(self: *Script, src: []const u8) i32 {
        const ctx = self.ctx orelse return -1;
        const r = evalNul(self, src, "probe.js") orelse return -1;
        if (c.JS_IsException(r)) {
            self.captureError(ctx);
            c.JS_FreeValue(ctx, r);
            return -1;
        }
        var v: i32 = 0;
        _ = c.JS_ToInt32(ctx, &v, r);
        c.JS_FreeValue(ctx, r);
        _ = self.drainJobs();
        return v;
    }

    /// 跑一段脚本并把结果当字符串抄进 out（探针用）。
    pub fn evalStr(self: *Script, src: []const u8, out: []u8) []const u8 {
        const ctx = self.ctx orelse return out[0..0];
        const r = evalNul(self, src, "probe.js") orelse return out[0..0];
        if (c.JS_IsException(r)) {
            self.captureError(ctx);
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
        _ = self.drainJobs();
        return out[0..n];
    }

    /// 滚动量注入：`getBoundingClientRect` 的视口换算靠它。
    pub fn setScroll(self: *Script, x: i32, y: i32) void {
        _ = self;
        bridge.setScroll(x, y);
    }

    /// 扫出页面里的内联 `<script>` 并逐段执行。返回执行成功的段数。
    pub fn runInline(self: *Script, html: []const u8) u32 {
        return self.runAll(html, .{});
    }

    /// 扫 `<script>` 并**按文档顺序**执行：内联的直接跑，外链的交给 loader 取回来再跑。
    ///
    /// 顺序这条必须守住：站点几十个脚本互相挂单例（工具包在前、业务在后），
    /// 乱序跑等于把站点拆了。`async` 也按文档顺序跑——老机器上并发只会更慢。
    /// loader 里已经带了单脚本/总量/耗时三道闸门（见 `net/script.zig`）。
    /// 返回执行成功的段数。
    pub fn runAll(self: *Script, html: []const u8, loader: Loader) u32 {
        if (!self.ok) return 0;
        g_budget_ms = readBudgetEnv();
        g_deadline = nowMs() + g_budget_ms;
        defer g_deadline = 0;
        const t_all0 = nowNs();
        var max_ns: i64 = 0;
        var ran: u32 = 0;
        var from: usize = 0;
        while (true) {
            const open_rel = indexOfNoCase(html, from, "<script") orelse break;
            const gt = std.mem.indexOfScalarPos(u8, html, open_rel, '>') orelse break;
            const tag = html[open_rel .. gt + 1];
            const close_rel = indexOfNoCase(html, gt + 1, "</script>") orelse break;
            const body = html[gt + 1 .. close_rel];
            from = close_rel + "</script>".len;
            if (dbg_dump) std.debug.print("scan: open={d} gt={d} close={d} body={d} head='{s}'\n", .{ open_rel, gt, close_rel, body.len, body });
            // type="module" / 非 JS 类型：没有 import 解析，跳过（但计数，别静默）
            if (isNonJsType(tag)) {
                self.skipped += 1;
                continue;
            }
            if (srcOf(tag)) |href| {
                self.external += 1;
                const load = loader.load orelse {
                    self.skipped += 1;
                    continue;
                };
                const code = load(loader.ctx, href) orelse {
                    self.skipped += 1;
                    continue;
                };
                defer if (loader.free) |f| f(loader.ctx, code);
                const t_seg = nowNs();
                if (self.evalAs(code, "external.js")) ran += 1;
                max_ns = @max(max_ns, nowNs() - t_seg);
                continue;
            }
            const trimmed = std.mem.trim(u8, body, " \t\r\n");
            if (trimmed.len == 0) continue;
            const t_seg = nowNs();
            const ev = self.eval(trimmed);
            max_ns = @max(max_ns, nowNs() - t_seg);
            if (dbg_dump) std.debug.print("  seg ok={} err='{s}'", .{ ev, self.lastError() });
            if (ev) ran += 1;
        }
        // T24-0：一行出全部 JS 口径。cutoff=1 表示这一页有过被闸门切断的执行。
        self.last_wall_ms = nsToMs(nowNs() - t_all0);
        self.last_max_ms = nsToMs(max_ns);
        self.last_scripts = ran;
        std.debug.print("[js] scripts={d} wall={d:.1} cutoff={d} max={d:.1} ms\n", .{
            ran,
            self.last_wall_ms,
            @intFromBool(self.timed_out),
            self.last_max_ms,
        });
        // T24-J1：三段预热判据。无脚本页不打噪声（三段本来就全是 0）
        if (splitOn() and (ran > 0 or self.external > 0 or self.skipped > 0)) {
            const t_end = nowNs();
            std.debug.print("[js] rt={d} shim_c={d} shim_e={d} shim={d} page={d} total={d} scripts={d} bytes={d}\n", .{
                @divTrunc(self.seg_rt_ns, 1000),
                @divTrunc(self.seg_shim_c_ns, 1000),
                @divTrunc(self.seg_shim_e_ns, 1000),
                @divTrunc(self.seg_shim_ns, 1000),
                @divTrunc(t_end - t_all0, 1000),
                @divTrunc(t_end - self.init_t0, 1000),
                ran,
                html.len,
            });
        }
        return ran;
    }
};

/// 告诉桥「这一页的地址」：prelude 建 location 时拿它当 href 初值。
/// 必须在 `Script.init` 之前调用（prelude 在 install 里就跑了）。
pub fn setDocUrl(url: []const u8) void {
    bridge.setUrl(url);
}

// ---- T24-0：结构写账里 JS 侧那一半（ser）的读数口 ----
// page 层只依赖 script 模块，不直接 import bridge（bridge 很重，且它不知道自己被谁用）。
pub fn resetDomStats() void {
    bridge.resetDomStats();
}

pub fn domSerNs() i64 {
    return bridge.dom_ser_ns;
}

pub fn domWriteCount() u64 {
    return bridge.dom_n;
}

pub fn domWriteMaxNs() i64 {
    return bridge.dom_max_ns;
}

/// 取走一条 JS 侧发起的跳转（location.href / replace / assign）。
pub fn takeNav(buf: []u8) ?[]const u8 {
    return bridge.takeNav(buf);
}

pub fn hasNav() bool {
    return bridge.hasNav();
}

/// 宿主提供的外链脚本加载器：取回 UTF-8 源码，用完由 `free` 还。
/// 取不回来返回 null（被闸门挡、抓取失败都算），原因记在 `net/script.zig` 的 Budget 里。
pub const Loader = struct {
    ctx: ?*anyopaque = null,
    load: ?*const fn (ctx: ?*anyopaque, src: []const u8) ?[]u8 = null,
    free: ?*const fn (ctx: ?*anyopaque, code: []u8) void = null,
};

/// `type="module"` 之外的非 JS 类型不跑。
fn isNonJsType(tag: []const u8) bool {
    const i = indexOfNoCase(tag, 0, "type=") orelse return false;
    const rest = tag[i + 5 ..];
    if (rest.len == 0) return false;
    const q = rest[0];
    if (q != '"' and q != '\'') return false;
    const close = std.mem.indexOfScalar(u8, rest[1..], q) orelse return false;
    const v = std.mem.trim(u8, rest[1 .. 1 + close], " \t");
    if (v.len == 0) return false;
    return !(std.mem.eql(u8, v, "text/javascript") or
        std.mem.eql(u8, v, "application/javascript") or
        std.mem.eql(u8, v, "module"));
}

/// 从开标签里取 `src` 的值。属性顺序任意，值可带引号。
fn srcOf(tag: []const u8) ?[]const u8 {
    const i = indexOfNoCase(tag, 0, "src=") orelse return null;
    const rest = tag[i + 4 ..];
    if (rest.len == 0) return null;
    if (rest[0] == '"' or rest[0] == '\'') {
        const close = std.mem.indexOfScalar(u8, rest[1..], rest[0]) orelse return null;
        const v = rest[1 .. 1 + close];
        return if (v.len == 0) null else v;
    }
    var e: usize = 0;
    while (e < rest.len and rest[e] != ' ' and rest[e] != '>') : (e += 1) {}
    const v = rest[0..e];
    return if (v.len == 0) null else v;
}

fn indexOfNoCase(hay: []const u8, from: usize, needle: []const u8) ?usize {
    if (needle.len == 0 or hay.len < needle.len) return null;
    var i = from;
    while (i + needle.len <= hay.len) : (i += 1) {
        var k: usize = 0;
        while (k < needle.len) : (k += 1) {
            if (std.ascii.toLower(hay[i + k]) != std.ascii.toLower(needle[k])) break;
        }
        if (k == needle.len) return i;
    }
    return null;
}
