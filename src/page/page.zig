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

/// `FUN_PHASE=1`：打印一次打开的三段（canvas / parse / layout）。
///
/// 为什么必须在模块层：Zig 的容器里字段声明不许出现在声明之后，插在结构体中间
/// 会直接报 "declarations are not allowed between container fields"。
fn phaseOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_PHASE"), &wbuf, wbuf.len);
        S.cached = if (n > 0 and wbuf[0] == '1') 1 else 0;
    }
    return S.cached == 1;
}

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
    extern fn fun_dbg_perf_start() void;
extern fn fun_dbg_perf_print() void;
// perf::print_all() 打去 stdout（GUI 程序无控制台，会丢）。adapter 把它转存进全局字符串，
// 这两个函数取出来，由下面 [ia] 段逐行打出去。
extern fn fun_perf_text() [*:0]const u8;
extern fn fun_perf_text_len() c_int;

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
        // T17-C：建文档之前先把外链抢下来（解析期就不会一张一张等网络）
        host.prefetch(html, url);
        const t_canvas = gfx.nowNs();
        const canvas = zf.fun_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
        errdefer zf.fun_canvas_destroy(canvas);
        zf.fun_canvas_set_viewport(canvas, width, height);
        out.canvas += gfx.nowNs() - t_canvas;

        const t_parse = gfx.nowNs();
        // T24-0：这一段要能再往下拆（gumbo+create_node vs rebuild_render_tree）
        const want_phase = phaseOn();
        if (want_phase) {
            zf.fun_stat_reset();
            host_mod.resetHostStats();
            // litehtml 自带 LITEHTML_ENABLE_PERF 埋点（20+ 个 scope：create_node /
            // compute_styles / parse_attributes / parse_linked_styles / sort_selectors …）。
            // 没开 -Dlh-perf=true 时宏展开为空，无条件调也零成本；开了才有明细 ——
            // 这是唯一能看清「create 里那 180 ms 花在哪」的办法。
            fun_dbg_perf_start();
        }
        const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;
        if (want_phase) {
            fun_dbg_perf_print();
            const pn = fun_perf_text_len();
            if (pn > 0) {
                const pt = fun_perf_text();
                var it = std.mem.splitScalar(u8, pt[0..@intCast(pn)], '\n');
                while (it.next()) |line| {
                    if (line.len == 0) continue;
                    std.debug.print("[ia] {s}\n", .{line});
                }
            }
        }
        out.parse += gfx.nowNs() - t_parse;
        errdefer zf.fun_doc_destroy(doc);

        const t_layout = gfx.nowNs();
        const h = zf.fun_doc_render(doc, width);
        out.layout += gfx.nowNs() - t_layout;
        // T28-B：排版完了元素到底落在哪。必应首页 elems=274 却只画出 19 个形状，
        // 没有这一行就只能猜「是排到视口外了」还是「压根没生成绘制指令」。
        if (want_phase) {
            zf.fun_doc_stat(doc, width, height);
            std.debug.print("[domstat] total={d} sized={d} inview={d} zero_h={d} zero_w={d} withtext={d} chars={d} txt_off={d} max_bottom={d} max_right={d} drawable={d} inj_vh={d}\n", .{
                zf.fun_stat_dom_get(0),  zf.fun_stat_dom_get(1),  zf.fun_stat_dom_get(2),
                zf.fun_stat_dom_get(3),  zf.fun_stat_dom_get(4),  zf.fun_stat_dom_get(5),
                zf.fun_stat_dom_get(6),  zf.fun_stat_dom_get(7),  zf.fun_stat_dom_get(8),
                zf.fun_stat_dom_get(9),  zf.fun_stat_dom_get(10), zf.fun_stat_dom_get(11),
            });
            var zi: i32 = 0;
            const zn = zf.fun_stat_zc_count();
            while (zi < zn) : (zi += 1) {
                const dp = zf.fun_stat_zc_desc(zi) orelse continue;
                std.debug.print("[domzero] {d}: {s}\n", .{ zi, std.mem.span(dp) });
            }
        }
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
        // T24-0：`FUN_PHASE=1` 把「建树 / 首排」拆开 —— ttfp 里那 800 ms 到底花在哪一段，
        // 没有这一行就只能靠猜（T23-e 的教训）。
        if (want_phase) {
            std.debug.print("[phase] canvas={d:.1} parse={d:.1} layout={d:.1} ms\n", .{
                nsToMs(out.canvas), nsToMs(out.parse), nsToMs(out.layout),
            });
            // 真实入口（T24-0 修正，见 §4-J）：gumbo 由 createFromString 内部直接调，
            // append_children_from_string 是 JS 改 DOM 那条路，量它永远是 0。
            std.debug.print("[phase2] gumbo={d:.1} create={d:.1} ms elems={d}\n", .{
                nsToMs(@intCast(zf.fun_stat_gumbo_ns_get())),
                nsToMs(@intCast(zf.fun_stat_create_ns_get())),
                zf.fun_stat_elems_get(),
            });
            // P1-CS：三段按页清零，直接读即可（不加和就是「其它」，即函数尾部与递归外开销）
            std.debug.print("[p1cs] inline={d:.1} vars={d:.1} css={d:.1} calls={d}\n", .{
                nsToMs(@intCast(zf.fun_stat_p1_cs_ns_get(0))),
                nsToMs(@intCast(zf.fun_stat_p1_cs_ns_get(1))),
                nsToMs(@intCast(zf.fun_stat_p1_cs_ns_get(2))),
                zf.fun_stat_p1_cs_calls_get(),
            });
            host_mod.printHostStats();
        }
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
            .cache = &self.host.pf_cache,
        };
        const js_split = Page.jsSplitOn();
        // T26-A：模块加载器要拿到「取源码的嘴」与文档地址，必须在 runAll 之前接上
        script_mod.setModuleContext(.{ .ctx = &lctx, .load = &loadExternal, .free = &freeExternal }, self.url);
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
        // T24-0：结构写的四段账（ser 来自 bridge，parse/rebuild/layout 来自 litehtml）
        printDomStats("after-js");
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
        const d_doc = gfx.nowNs() - t_doc;
        if (host_mod.trace_split) {
            gfx.text.resetPaintVis();
            tracePaintDoc(
                d_doc,
                self.host.list.shapeCount() - before,
                self.host.stats.glyphs - gl0,
                self.host.stats.text_runs - run0,
            );
        } else {
            // T24-0：不开拆分也要有干净的「文档绘制」这一格。
            // 只多一次 QPC 对，不量回调 —— FUN_PAINT_SPLIT 下 cb 的逐回调计时本身
            // 就值几毫秒（1250 个图元），拿它当「冷首帧 paint doc」会虚高。
            std.debug.print("[paint] doc={d:.2} shapes={d} glyphs={d} visible={d} total={d} ratio={d:.1}% clip={d:.1}%\n", .{
                nsToMs(d_doc),
                self.host.list.shapeCount() - before,
                self.host.stats.glyphs - gl0,
                gfx.text.p_vis,
                gfx.text.p_tot,
                if (gfx.text.p_tot == 0) 0.0 else @as(f64, @floatFromInt(gfx.text.p_vis)) * 100.0 / @as(f64, @floatFromInt(gfx.text.p_tot)),
                if (gfx.text.p_tot == 0) 0.0 else @as(f64, @floatFromInt(gfx.text.p_clipd)) * 100.0 / @as(f64, @floatFromInt(gfx.text.p_tot)),
            });
            gfx.text.resetPaintVis();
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

/// T24-0：一次打开 = 一段账，开页时把两侧计数器都清零
/// （bridge 的 ser/n/max + litehtml 的 parse/rebuild/layout）。
pub fn resetDomStats() void {
    script_mod.resetDomStats();
    zf.fun_stat_reset();
}

/// T24-0：一行打出结构写的四段账（ser / parse / rebuild / layout）。
///
/// 纪律两条：
///   1. `n=0` 就不打 —— 没有结构写的页面没这笔账，打 0 会诱导「这项已达标」。
///   2. `layout` 是**累计**（含开页那一次首排），所以后面跟 `layout_n`；
///      要算「每次写摊到多少次 layout」，用 layout/layout_n 和 n 对着看，别拿累计值下结论。
fn printDomStats(tag: []const u8) void {
    const n = zf.fun_stat_dom_n_get();
    if (n == 0) return;
    const ser: i64 = script_mod.domSerNs();
    const parse: i64 = @intCast(zf.fun_stat_parse_ns_get());
    const rebuild: i64 = @intCast(zf.fun_stat_rebuild_ns_get());
    const maxw: i64 = @intCast(zf.fun_stat_dom_max_ns_get());
    const layout: i64 = @intCast(zf.fun_stat_layout_ns_get());
    const layout_n = zf.fun_stat_layout_n_get();
    const wall = ser + parse + rebuild;
    std.debug.print("[dom] n={d} wall={d:.1} max={d:.1} denied={d} layout={d:.1} ms layout_n={d} {s}\n", .{
        n, nsToMs(wall), nsToMs(maxw), @as(u32, 0), nsToMs(layout), layout_n, tag,
    });
    std.debug.print("[dom4] ser={d:.1} parse={d:.1} rebuild={d:.1} layout={d:.1} ms {s}\n", .{
        nsToMs(ser), nsToMs(parse), nsToMs(rebuild), nsToMs(layout), tag,
    });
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
    /// T17-C：预扫抓过的脚本直接从这里取
    cache: ?*net.prefetch.Cache = null,
};

fn loadExternal(ctx: ?*anyopaque, src: []const u8) ?[]u8 {
    const l: *LoaderCtx = @ptrCast(@alignCast(ctx.?));
    return (net.script.load(l.alloc, l.budget, l.doc_url, src, "", l.cache) catch null) orelse null;
}

fn freeExternal(ctx: ?*anyopaque, code: []u8) void {
    const l: *LoaderCtx = @ptrCast(@alignCast(ctx.?));
    l.alloc.free(code);
}
