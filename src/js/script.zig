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
    /// 最后一次异常的文本（ASCII 兜底，真错因以它为准）
    err: [512]u8 = undefined,
    err_len: usize = 0,

    pub fn init(doc: *anyopaque) Script {
        var self = Script{};
        const rt = c.JS_NewRuntime() orelse return self;
        self.rt = rt;
        // 默认 1MB 栈只够 14 层递归（React 的 fiber 会更深），给到 4MB。
        c.JS_SetMaxStackSize(rt, 4 * 1024 * 1024);
        const ctx = c.JS_NewContext(rt) orelse {
            c.JS_FreeRuntime(rt);
            self.rt = null;
            return self;
        };
        self.ctx = ctx;
        if (!bridge.install(ctx, doc)) {
            self.captureError(ctx);
            c.JS_FreeContext(ctx);
            self.ctx = null;
            return self;
        }
        self.ok = true;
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
            n += 1;
            if (n > 4096) break; // 站点死循环的话别把构建卡死
        }
        return n;
    }

    /// 跑一段脚本。成功 = 没有异常（返回值丢弃）。
    pub fn eval(self: *Script, src: []const u8) bool {
        const ctx = self.ctx orelse return false;
        const r = evalNul(self, src, "inline.js") orelse return false;
        if (c.JS_IsException(r)) {
            self.captureError(ctx);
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
        if (!self.ok) return 0;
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
            // 外链脚本跳过：没有网络栈，硬跑只会报错
            if (indexOfNoCase(tag, 0, "src=") != null) continue;
            const trimmed = std.mem.trim(u8, body, " \t\r\n");
            if (trimmed.len == 0) continue;
            const ev = self.eval(trimmed);
            if (dbg_dump) std.debug.print("  seg ok={} err='{s}'", .{ ev, self.lastError() });
            if (ev) ran += 1;
        }
        return ran;
    }
};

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
