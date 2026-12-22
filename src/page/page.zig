// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 一个页面 = 一份 litehtml 文档 + 它的容器 + 滚动位置。
//!
//! 这里刻意不做「下载」「导航」「地址栏」——那些在 `nav.zig`。Page 只回答三件事：
//! 排版多高、这一帧往 DrawList 里画什么、滚动被夹到哪儿。
//!
//! 坐标再强调一次：`draw` 里 offset_y 传负数（-scroll），clip 是**视口坐标**
//! （litehtml 的 document::draw 期望 clip 在 hdc 空间），所以宿主不用再做平移。

const std = @import("std");
const gfx = @import("gfx");
const zf = @import("fun_canvas");
const host_mod = @import("host.zig");

/// 开关绘制拆分埋点（FUN_PAINT_SPLIT=1）。不直接 `pub const host = host_mod` ——
/// page.zig 里 `open(host: ...)`/`openTimed(host: ...)` 有形参同名，导出 `host` 会报 shadow。
pub fn setPaintSplit(on: bool) void {
    host_mod.trace_split = on;
}
const frames_mod = @import("frames.zig");
const script_mod = @import("script");
const net = @import("net");

const drawlist = gfx.drawlist;

extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;

pub const Page = struct {
    host: *host_mod.Host,
    canvas: *anyopaque,
    doc: *anyopaque,
    url: []u8,
    width: i32,
    height: i32,
    /// 页面内容区在画布上的顶边（地址栏/工具栏的高度）。0 = 内容顶到画布顶。
    content_top: i32 = 0,
    scroll_y: i32 = 0,
    /// 每次 render 都会变的排版代号（证伪"看到的是缓存旧布局"）
    layout_gen: u64 = 0,
    /// 这一页被重新排版的次数（改窗口宽度 / 刷新才会涨）
    renders: u32 = 0,
    /// 页面脚本宿主（一份文档一个 QuickJS 运行时）。doc 一建好就装上 DOM 绑定。
    script: script_mod.Script = .{},
    /// 这页的外链脚本预算账本（单脚本 512 KB / 总量 2 MB / 3 秒）
    script_budget: net.script.Budget = .{},
    /// 脚本段数：成功跑了几段 / 页里遇到几个外链 / 被挡了几段
    scripts_ran: u32 = 0,
    scripts_external: u32 = 0,
    scripts_skipped: u32 = 0,
    /// 还没跑脚本的 HTML（GUI 走「先出首屏」时留的底料）。跑完就放掉
    pending_html: ?[]u8 = null,
    /// 这一页的脚本是否已经跑过
    scripts_done: bool = false,
    /// 页面里没有 `<script`，整段 JS 被跳过（连运行时都没建）。
    /// 2026-12-22：这条路径给 l 页省掉 120.3 ms / 给纯静态页省 35 ms 底价。
    js_rt_skipped: bool = false,

    /// iframe 子文档（T7-F-B）：同一 canvas 上的第二份/第 N 份文档，画在父文档之后、裁到各自盒子里。
    /// 内容来源由宿主给（`Host.frame_source`）；没给就一个都不挂。
    frames: frames_mod.Frames = undefined,

    /// 一次 open 的分段耗时（纳秒）。只给性能仪表读，正常路径不填（全 0）。
    ///
    /// 口径（`docs/PERF-口径.md` §2）：
    ///   canvas = 建画布 + 设视口；parse = litehtml 建树（gumbo 解析 + DOM 对象）；
    ///   layout = 首次样式计算 + 布局；script = 建 QuickJS 运行时 + 跑内联脚本。
    pub const PhaseNs = struct {
        canvas: i64 = 0,
        parse: i64 = 0,
        layout: i64 = 0,
        script: i64 = 0,
    };

    pub fn open(host: *host_mod.Host, url: []const u8, html: []const u8, width: i32, height: i32) !Page {
        var sink: PhaseNs = .{};
        return openTimed(host, url, html, width, height, &sink);
    }

    /// 同 `open`，但把四段耗时写进 `out`。两条路径共用同一段实现，避免计量版和产品版跑出两种行为。
    pub fn openTimed(
        host: *host_mod.Host,
        url: []const u8,
        html: []const u8,
        width: i32,
        height: i32,
        out: *PhaseNs,
    ) !Page {
        var p = try openShell(host, url, html, width, height, out);
        // 探针/bench 要一次到位；GUI 传 defer_scripts=true，脚本等首屏画出去再跑
        if (!host.defer_scripts) p.runScripts(out);
        return p;
    }

    /// 只做「建画布 + 建树 + 首次排版」，脚本先留着。
    /// GUI 走这条路：先把首屏画出去，脚本等用户看到内容之后再跑（否则白屏三五秒）。
    pub fn openShell(
        host: *host_mod.Host,
        url: []const u8,
        html: []const u8,
        width: i32,
        height: i32,
        out: *PhaseNs,
    ) !Page {
        const alloc = host.alloc;
        // 相对 CSS / 相对链接的基准，以及这页的 CSS 预算，都必须在建文档之前定好：
        // litehtml 在解析到 <link> 时就会同步回来要样式表。
        host.setDocUrl(url);
        host.resetCssBudget();
        host.resetImageBudget();
        const t_canvas = gfx.nowNs();
        const canvas = zf.fun_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
        errdefer zf.fun_canvas_destroy(canvas);
        zf.fun_canvas_set_viewport(canvas, width, height);
        out.canvas += gfx.nowNs() - t_canvas;

        const t_parse = gfx.nowNs();
        const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;
        out.parse += gfx.nowNs() - t_parse;
        errdefer zf.fun_doc_destroy(doc);

        const t_layout = gfx.nowNs();
        const h = zf.fun_doc_render(doc, width);
        out.layout += gfx.nowNs() - t_layout;
        const url_copy = try alloc.dupe(u8, url);
        errdefer alloc.free(url_copy);

        var p = Page{
            .host = host,
            .canvas = canvas,
            .doc = doc,
            .url = url_copy,
            .width = width,
            .height = if (h > 0) @intFromFloat(@ceil(h)) else 0,
            .content_top = host.content_top,
            .layout_gen = zf.fun_doc_layout_generation(doc),
            .renders = 1,
        };
        // 子文档表先挂上（脚本改完 DOM 之后才 scan），这样 close() 任何时刻都安全
        p.frames = frames_mod.Frames.init(alloc, canvas);
        p.frames.source = host.frame_source;
        p.frames.source_ctx = host.frame_ctx;
        p.frames.clip_sink = &hostClipSink;
        p.frames.clip_ctx = host;
        // 脚本要用的 HTML 得留一份：调用方的缓冲在 onLoaded 里就被放掉了
        p.pending_html = try alloc.dupe(u8, html);
        return p;
    }

    /// 跑这一页的脚本 → 重排 → 重挂 iframe。`out` 可为 null（GUI 路径不计量）。
    pub fn runScripts(self: *Page, out: ?*PhaseNs) void {
        const html = self.pending_html orelse return;
        const alloc = self.host.alloc;
        defer {
            alloc.free(html);
            self.pending_html = null;
        }
        // 没有 <script> 就整段跳过：建 QuickJS 运行时 + eval 5900 行 prelude 是每页
        // 35~120 ms 的固定成本（2026-12-22 实测：l 页无脚本，script 段 120.3 ms），
        // 纯静态页不该白付这笔钱。iframe 扫描与脚本无关，照旧要跑。
        if (!Page.hasAnyScript(html)) {
            self.js_rt_skipped = true;
            _ = self.frames.scan(self.doc);
            self.scripts_done = true;
            return;
        }

        const t_script = gfx.nowNs();
        // prelude 要靠文档地址给 location.href 初值，必须在 init 之前塞进去
        script_mod.setDocUrl(self.url);
        self.script = script_mod.Script.init(self.doc);
        self.script_budget.reset();
        var lctx = LoaderCtx{
            .alloc = alloc,
            .budget = &self.script_budget,
            .doc_url = self.url,
        };
        const js_split = Page.jsSplitOn();
        const t_run: i64 = if (js_split) gfx.nowNs() else 0;
        self.scripts_ran = self.script.runAll(html, .{
            .ctx = &lctx,
            .load = &loadExternal,
            .free = &freeExternal,
        });
        self.scripts_external = self.script.external;
        self.scripts_skipped = self.script.skipped;
        if (out) |o| o.script += gfx.nowNs() - t_script;
        if (js_split) std.debug.print("[js] run={d}us ran={d}\n", .{
            @divTrunc(gfx.nowNs() - t_run, 1000),
            self.scripts_ran,
        });

        // 脚本改的 DOM 必须重排一次才上屏：以前少了这一步，内联脚本等于白跑
        if (self.scripts_ran > 0) self.rerender();
        self.script.setScroll(0, self.scroll_y);
        _ = self.frames.scan(self.doc);
        self.scripts_done = true;
    }

    /// `FUN_JS_SPLIT=1`：打印 script 段的三段拆解（T21-A）。
    fn jsSplitOn() bool {
        const S = struct {
            var cached: i8 = -1;
        };
        if (S.cached < 0) {
            var wbuf: [8]u16 = undefined;
            const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_JS_SPLIT"), &wbuf, wbuf.len);
            S.cached = if (n > 0 and wbuf[0] == '1') 1 else 0;
        }
        return S.cached == 1;
    }

    /// 页面上有没有 `<script`（大小写不敏感，宽松匹配：宁可多扫一遍也不误跳）。
    /// 只扫字节，42 KB 页面在微秒级；比建一个 JS 引擎便宜三个数量级。
    fn hasAnyScript(html: []const u8) bool {
        const pat = "<script";
        if (html.len < pat.len) return false;
        var i: usize = 0;
        while (i + pat.len <= html.len) : (i += 1) {
            if (html[i] != '<') continue;
            var k: usize = 1;
            while (k < pat.len) : (k += 1) {
                if (std.ascii.toLower(html[i + k]) != pat[k]) break;
            }
            if (k == pat.len) return true;
        }
        return false;
    }

    /// 在页面上下文里跑一段脚本（探针 / 调试入口）。失败时错因在 script.lastError()。
    pub fn evalScript(self: *Page, src: []const u8) bool {
        return self.script.eval(src);
    }

    pub fn close(self: *Page) void {
        if (self.pending_html) |h| self.host.alloc.free(h);
        self.pending_html = null;
        self.frames.deinit();
        self.script.deinit();
        zf.fun_doc_destroy(self.doc);
        zf.fun_canvas_destroy(self.canvas);
        self.host.alloc.free(self.url);
    }

    /// 视口变了（改窗口大小）：重新排版，滚动位置重新夹紧。
    pub fn relayout(self: *Page, width: i32, height: i32) void {
        if (width == self.width and height == self.viewportH()) return;
        zf.fun_canvas_set_viewport(self.canvas, width, height);
        zf.fun_doc_set_viewport(self.doc, width, height);
        const h = zf.fun_doc_render(self.doc, width);
        self.width = width;
        self.height = if (h > 0) @intFromFloat(@ceil(h)) else 0;
        self.layout_gen = zf.fun_doc_layout_generation(self.doc);
        self.renders += 1;
        _ = self.frames.relayout(self.doc);
        self.clampScroll();
    }

    /// 脚本跑完 / JS 改了 DOM 之后重排一次，并把新高度接回 Page。
    /// 幂等：同一个宽度重排两次只多花一次布局，不会错位。
    pub fn rerender(self: *Page) void {
        const h = zf.fun_doc_render(self.doc, self.width);
        self.height = if (h > 0) @intFromFloat(@ceil(h)) else 0;
        self.layout_gen = zf.fun_doc_layout_generation(self.doc);
        self.renders += 1;
        _ = self.frames.relayout(self.doc);
        self.clampScroll();
    }

    /// JS 侧 `location.href=…` / `replace` / `assign` 留下的跳转，取走一条（取完清空）。
    pub fn takeNav(self: *Page, buf: []u8) ?[]const u8 {
        _ = self;
        return script_mod.takeNav(buf);
    }

    /// 有未处理的跳转？主循环每帧问一次，没有就不做任何分配。
    pub fn hasNav(self: *Page) bool {
        _ = self;
        return script_mod.hasNav();
    }

    fn viewportH(self: *const Page) i32 {
        return self.host.viewport_h;
    }

    pub fn maxScroll(self: *const Page) i32 {
        const vh = self.viewportH();
        return @max(0, self.height - vh);
    }

    pub fn clampScroll(self: *Page) void {
        self.scroll_y = std.math.clamp(self.scroll_y, 0, self.maxScroll());
        // 视口换算的真值就在这一处注入，JS 侧只读
        self.script.setScroll(0, self.scroll_y);
    }

    /// 滚到某处（动多少像素），返回是否真的动了 —— 动没动决定要不要补帧。
    pub fn scrollBy(self: *Page, dy: i32) bool {
        const before = self.scroll_y;
        self.scroll_y += dy;
        self.clampScroll();
        return self.scroll_y != before;
    }

    /// 把页面画进 list（list 由调用方 reset）。`clip` 是画布坐标的内容区，
    /// 同时充当 litehtml 的绘制裁剪（litehtml 的 clip 就在 hdc 空间）。
    pub fn draw(self: *Page, clip: zf.fun_rect) usize {
        // 帧界：贴图槽只在帧内有效，缓存按帧做「正在用」钉住，都从这里翻页
        self.host.beginFrame();
        const before = self.host.list.shapeCount();
        // 视口兜底裁剪：litehtml 的 clip 链只覆盖内容盒，滚出/滚入的边角它不管，
        // 宿主统一把内容区夹进去，页面就不会画到工具栏上。
        self.host.setPageClip(.{
            .x = @floatFromInt(clip.x),
            .y = @floatFromInt(clip.y),
            .w = @floatFromInt(clip.w),
            .h = @floatFromInt(clip.h),
        });
        defer self.host.setPageClip(null);
        if (host_mod.trace_split) host_mod.traceReset();
        const gl0 = self.host.stats.glyphs;
        const run0 = self.host.stats.text_runs;
        const t_doc = gfx.nowNs();
        zf.fun_doc_draw(self.doc, 0, self.content_top - self.scroll_y, &clip);
        if (host_mod.trace_split) {
            tracePaintDoc(
                gfx.nowNs() - t_doc,
                self.host.list.shapeCount() - before,
                self.host.stats.glyphs - gl0,
                self.host.stats.text_runs - run0,
            );
        }
        // T7-F-B：子文档在父文档之后画（不参与父页面层叠上下文，见 frames.zig 第 3 条决定）。
        // frames 会自己切宿主裁剪（盒子 ∩ 内容区），画完复位。
        _ = self.frames.draw(self.doc, self.content_top, self.scroll_y, clip);
        return self.host.list.shapeCount() - before;
    }
};

fn nsToMs(ns: i64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
}

/// `FUN_PAINT_SPLIT=1`：一次文档绘制拆成「宿主回调合计」与「lh = 剩下的遍历开销」。
/// 判读纪律：`lh` 是 litehtml 走树 + 位置/裁剪判断 + 未计时的小回调（marker 等），
/// **不是 layout** —— `document::draw` 里没有 `ensure_layout()`，滚动帧一行都不重排。
fn tracePaintDoc(d_doc: i64, shapes: usize, glyphs: u32, runs: u32) void {
    const cb = host_mod.trace_cb_ns;
    var sum: i64 = 0;
    for (cb) |v| sum += v;
    const lh = d_doc - sum;
    const per_ns: f64 = if (shapes == 0) 0 else @as(f64, @floatFromInt(d_doc)) / @as(f64, @floatFromInt(shapes));
    std.debug.print(
        "[paint] doc={d:.2} cb=text {d:.2}|fill {d:.2}|bord {d:.2}|img {d:.2}|oth {d:.2} lh={d:.2} shapes={d} runs={d} glyphs={d} per={d:.2}us\n",
        .{
            nsToMs(d_doc), nsToMs(cb[0]), nsToMs(cb[1]), nsToMs(cb[2]),
            nsToMs(cb[3]), nsToMs(cb[4]), nsToMs(lh),    shapes,
            runs,          glyphs,        per_ns / 1000.0,
        },
    );
}

/// 把 frames 的整数裁剪矩形转成宿主 scissor（drawlist.Rect 是 f32）。
fn hostClipSink(ctx: ?*anyopaque, clip: ?zf.fun_rect) void {
    const h: *host_mod.Host = @ptrCast(@alignCast(ctx orelse return));
    if (clip) |c| {
        h.setPageClip(.{
            .x = @floatFromInt(c.x),
            .y = @floatFromInt(c.y),
            .w = @floatFromInt(c.w),
            .h = @floatFromInt(c.h),
        });
    } else {
        h.setPageClip(null);
    }
}

/// 外链脚本 loader 的上下文：Page 自己不做网络，额度与基准都从这里拿。
const LoaderCtx = struct {
    alloc: std.mem.Allocator,
    budget: *net.script.Budget,
    doc_url: []const u8,
};

fn loadExternal(ctx: ?*anyopaque, src: []const u8) ?[]u8 {
    const l: *LoaderCtx = @ptrCast(@alignCast(ctx.?));
    return (net.script.load(l.alloc, l.budget, l.doc_url, src, "") catch null) orelse null;
}

fn freeExternal(ctx: ?*anyopaque, code: []u8) void {
    const l: *LoaderCtx = @ptrCast(@alignCast(ctx.?));
    l.alloc.free(code);
}
