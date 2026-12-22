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
const net = @import("net");
const url_join = net.url_join;

/// `FUN_JS_DUMP=1`：逐段打印「跑没跑、报什么错」（T26-A 查 module 用；默认关）。
fn jsDumpOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_JS_DUMP"), &wbuf, wbuf.len);
        S.cached = if (n > 0 and wbuf[0] != '0') 1 else 0;
    }
    return S.cached == 1;
}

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
        // T26-A：模块加载器（`<script type="module">` 的 import 走这两个回调）
        c.JS_SetModuleLoaderFunc(rt, &modNormalize, &modLoad, null);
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
        // UNINITIALIZED = 引擎内部已经把异常清掉了（模块解析失败常见）。
        // 这种值转字符串只会得到 "[uninitialized]"，比没有还误导人 —— 交给 noteErr 兜底。
        if (c.JS_IsNull(exc) or c.JS_IsUndefined(exc) or fun_qjs_value_tag(exc) == fun_qjs_tag_uninitialized()) {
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

    /// 错误文本兜底：引擎有时候不给字符串（模块解析失败就可能只留个 InternalError，
    /// 甚至异常已被内部吃掉），此时至少留下「哪个模块、哪一步」。
    fn noteErr(self: *Script, stage: []const u8, name: []const u8) void {
        if (self.err_len > 0) return;
        const s = std.fmt.bufPrint(&self.err, "{s}: {s}", .{ stage, name }) catch return;
        self.err_len = s.len;
    }

    /// 跑一段 ES module：编译 → 解析依赖（走 modLoad）→ 执行。
    /// `name` 必须是**绝对地址**（入口也一样），否则它里面的相对 import 没有基准。
    pub fn evalModuleCode(self: *Script, src: []const u8, name: [:0]const u8) bool {
        const ctx = self.ctx orelse return false;
        const heap = std.heap.page_allocator.allocSentinel(u8, src.len, 0) catch return false;
        defer std.heap.page_allocator.free(heap);
        @memcpy(heap[0..src.len], src);
        const fv = c.JS_Eval(ctx, heap.ptr, src.len, name.ptr, c.JS_EVAL_TYPE_MODULE | c.JS_EVAL_FLAG_COMPILE_ONLY);
        if (c.JS_IsException(fv)) {
            self.captureError(ctx);
            self.noteErr("module 编译失败", name);
            c.JS_FreeValue(ctx, fv);
            return false;
        }
        if (c.JS_ResolveModule(ctx, fv) < 0) {
            self.captureError(ctx);
            self.noteErr("module 依赖解析失败", name);
            c.JS_FreeValue(ctx, fv);
            return false;
        }
        const r = c.JS_EvalFunction(ctx, fv); // 吃掉 fv 的所有权
        if (c.JS_IsException(r)) {
            self.captureError(ctx);
            self.noteErr("module 求值失败", name);
            _ = self.drainJobs();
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
            if (jsDumpOn()) std.debug.print("scan: open={d} gt={d} close={d} body={d} head='{s}'\n", .{ open_rel, gt, close_rel, body.len, body });
            // T26-A：module 段走 evalModuleCode（有 import 解析），别当 classic 跑
            const is_mod = isModuleType(tag);
            if (!is_mod and isNonJsType(tag)) {
                self.skipped += 1;
                continue;
            }
            if (srcOf(tag)) |href| {
                self.external += 1;
                const load = loader.load orelse {
                    self.skipped += 1;
                    continue;
                };
                // module 一律按**绝对地址**取源码：modLoad 拿到的名字也是它，
                // 这样抓取层的 URL 缓存能命中，不会为同一个模块下两次。
                var zb: [1025]u8 = undefined;
                var mod_name: [:0]const u8 = "external.js";
                var src_key: []const u8 = href;
                if (is_mod) {
                    var nb: [1024]u8 = undefined;
                    const a = url_join.join(&nb, g_mod_doc[0..g_mod_doc_len], href) orelse href;
                    const n = @min(a.len, 1024);
                    @memcpy(zb[0..n], a[0..n]);
                    zb[n] = 0;
                    mod_name = zb[0..n :0];
                    src_key = mod_name;
                }
                const code = load(loader.ctx, src_key) orelse {
                    self.skipped += 1;
                    continue;
                };
                defer if (loader.free) |f| f(loader.ctx, code);
                const t_seg = nowNs();
                const ext_ok = if (is_mod) self.evalModuleCode(code, mod_name) else self.evalAs(code, "external.js");
                if (ext_ok) ran += 1;
                max_ns = @max(max_ns, nowNs() - t_seg);
                if (jsDumpOn()) std.debug.print("  ext mod={} ok={} err='{s}'\n", .{ is_mod, ext_ok, self.lastError() });
                continue;
            }
            const trimmed = std.mem.trim(u8, body, " \t\r\n");
            if (trimmed.len == 0) continue;
            const t_seg = nowNs();
            var ok_seg: bool = false;
            if (is_mod) {
                // 内联模块没有自己的地址：合成一个「文档地址#段偏移」当模块名，
                // normalize 拼相对 import 前会把 # 之后砍掉
                var mb: [1201]u8 = undefined;
                const nm: [:0]const u8 = blk: {
                    const t = std.fmt.bufPrint(mb[0..1200], "{s}#s{d}", .{ g_mod_doc[0..g_mod_doc_len], from }) catch break :blk "inline-module.js";
                    mb[t.len] = 0;
                    break :blk mb[0..t.len :0];
                };
                ok_seg = self.evalModuleCode(trimmed, nm);
            } else {
                ok_seg = self.eval(trimmed);
            }
            max_ns = @max(max_ns, nowNs() - t_seg);
            if (jsDumpOn()) std.debug.print("  seg ok={} err='{s}'\n", .{ ok_seg, self.lastError() });
            if (ok_seg) ran += 1;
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
    const v = typeOf(tag) orelse return false;
    if (std.mem.eql(u8, v, "module")) return false; // module 另有一条路（见 evalModuleCode）
    return !(std.mem.eql(u8, v, "text/javascript") or
        std.mem.eql(u8, v, "application/javascript"));
}

/// `type="module"`（含 `type="module" src=...`）。T26-A 之前这种段被当 classic 跑，
/// 一遇 `import`/`export` 必抛 SyntaxError —— GitHub 那 6 个脚本全栽在这。
fn isModuleType(tag: []const u8) bool {
    const v = typeOf(tag) orelse return false;
    return std.mem.eql(u8, v, "module");
}

// ---- T26-A：ES module 加载 ----
//
// 为什么必须自己写 loader：`<script type="module">` 里的 `import` 由引擎回调宿主解析，
// 不是一次 JS_Eval 能糊过去的。引擎给两个同步回调：
//   normalize(base, specifier) → 绝对模块名
//   load(name)                 → 编译好的 JSModuleDef*
// 我们两条都用同步抓取（`net/script.zig` 的闸门照旧生效），所以不需要异步化。

/// `JS_VALUE_GET_PTR` 是 C 宏，translate-c 不生成，用一条 C 口取 JSModuleDef*
/// （见 `src/js/qjs_mod.c`，跟引擎一起编进 quickjs-ng 静态库）。
extern fn fun_qjs_value_to_module(v: c.JSValue) ?*c.JSModuleDef;
extern fn fun_qjs_value_tag(v: c.JSValue) c_int;
extern fn fun_qjs_tag_uninitialized() c_int;

var g_mod_loader: Loader = .{};
var g_mod_doc: [512]u8 = @splat(0);
var g_mod_doc_len: usize = 0;

/// 每个文档进来时给出「取源码的嘴」与文档地址（相对 import 的兜底基准）。
/// 单线程宿主，一个全局够用；换页会覆盖。
pub fn setModuleContext(l: Loader, doc_url: []const u8) void {
    g_mod_loader = l;
    const n = @min(doc_url.len, g_mod_doc.len);
    @memcpy(g_mod_doc[0..n], doc_url[0..n]);
    g_mod_doc_len = n;
}

fn startsHttp(s: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(s, "http://") or
        std.ascii.startsWithIgnoreCase(s, "https://");
}

/// 砍掉 ?query / #fragment：内联模块的合成名带 `#`，拼相对地址前必须去掉。
fn cutQueryFrag(s: []const u8) []const u8 {
    const i = std.mem.indexOfAny(u8, s, "?#") orelse return s;
    return s[0..i];
}

fn modNormalize(
    ctx: ?*c.JSContext,
    base_p: [*c]const u8,
    name_p: [*c]const u8,
    op: ?*anyopaque,
) callconv(.c) [*c]u8 {
    _ = op;
    if (base_p == null or name_p == null) return null;
    const name = std.mem.span(@as([*:0]const u8, @ptrCast(name_p)));
    const base_raw = std.mem.span(@as([*:0]const u8, @ptrCast(base_p)));
    var buf: [1024]u8 = undefined;
    var abs: []const u8 = name;
    if (!url_join.hasScheme(name)) {
        const base = if (base_raw.len > 0) cutQueryFrag(base_raw) else g_mod_doc[0..g_mod_doc_len];
        if (base.len == 0) return null;
        abs = url_join.join(&buf, base, name) orelse return null;
    }
    if (!startsHttp(abs)) return null; // 裸模块名（npm 那种）不解析，交给引擎报错
    const mem = c.js_malloc(ctx, abs.len + 1) orelse return null;
    const p: [*]u8 = @ptrCast(mem);
    @memcpy(p[0..abs.len], abs);
    p[abs.len] = 0;
    return @ptrCast(mem);
}

fn modLoad(ctx: ?*c.JSContext, name_p: [*c]const u8, op: ?*anyopaque) callconv(.c) ?*c.JSModuleDef {
    _ = op;
    if (name_p == null) return null;
    const name = std.mem.span(@as([*:0]const u8, @ptrCast(name_p)));
    const load = g_mod_loader.load orelse return null;
    const code = load(g_mod_loader.ctx, name) orelse return null;
    defer if (g_mod_loader.free) |f| f(g_mod_loader.ctx, code);
    // 这一版构建里 JS_Eval 的 input_len 靠不住（按 strlen 走），统一补 \0 再交
    const heap = std.heap.page_allocator.allocSentinel(u8, code.len, 0) catch return null;
    defer std.heap.page_allocator.free(heap);
    @memcpy(heap[0..code.len], code);
    const fv = c.JS_Eval(ctx, heap.ptr, code.len, name_p, c.JS_EVAL_TYPE_MODULE | c.JS_EVAL_FLAG_COMPILE_ONLY);
    if (c.JS_IsException(fv)) {
        c.JS_FreeValue(ctx, fv);
        return null;
    }
    // 返回值所有权交给引擎的模块表：这里**不许** JS_FreeValue
    return fun_qjs_value_to_module(fv);
}

fn typeOf(tag: []const u8) ?[]const u8 {
    const i = indexOfNoCase(tag, 0, "type=") orelse return null;
    const rest = tag[i + 5 ..];
    if (rest.len == 0) return null;
    const q = rest[0];
    if (q != '"' and q != '\'') return null;
    const close = std.mem.indexOfScalar(u8, rest[1..], q) orelse return null;
    const v = std.mem.trim(u8, rest[1 .. 1 + close], " \t");
    if (v.len == 0) return null;
    return v;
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
