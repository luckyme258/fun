// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 真页面宿主：把 litehtml 的 30 个容器回调翻成 DrawList 图元。
//!
//! 与探针里那些"只计数不画"的 stub host 的区别：
//!   - 字体走 DirectWrite 度量 + GDI 灰度字形（`gfx.text.TextSystem`），带**有界字体缓存**；
//!   - `draw_text` 真的往 DrawList 里落字形，`text_width` 真的量宽度（排版宽度就靠它）；
//!   - `draw_solid_fill` / `draw_borders` 真的出矩形与边框；
//!   - 图片真的抓、真的解码（解码即缩放）、真的贴上去（T16）；渐变、列表标记
//!     仍是**只计数不画**，并在 `stats` 里如实记下来，不假装支持。
//!
//! 坐标约定（跟 litehtml 对齐，别再自己推一遍）：
//!   `document::draw(hdc, x, y, clip)` 里 clip 是 **hdc 坐标**（= 我们的画布/视口坐标），
//!   回调里给的所有矩形也都已经加上 x/y 偏移。所以宿主拿到什么就直接用，
//!   垂直滚动只需把 offset_y 传成 -scroll_y，宿主不做二次平移。
//!
//! 裁剪：每个回调都带一条 `fun_clip` 栈（文档坐标，含 count 层）。宿主逐层压进
//! DrawList 的裁剪栈，画完再逐层弹掉 —— 保证一个图元不会污染下一个图元的裁剪。

const std = @import("std");
const gfx = @import("gfx");
const zf = @import("fun_canvas");
const net = @import("net");

// ---------------------------------------------------------------------------
// 诊断：把「一次文档绘制」拆成宿主回调 vs litehtml 遍历（FUN_PAINT_SPLIT=1）
//
// 为什么要有：刻录帧一直只看到一个 `paint=7.86 ms` 的总数，它到底是「litehtml 走树」还是
// 「我们的回调」，从来没量过。总数不能用来推结构 —— 结构只能靠分段量出来。
//
// 非重入：回调里还会调 pushClip 之类的子过程，如果不设深度守卫会被重复计入，
// 合计数就可能超过 doc 总数，lh 变负、整段结论作废。
// ---------------------------------------------------------------------------
pub var trace_split: bool = false;
/// 0 text / 1 fill / 2 border / 3 image / 4 other(marker+gradient)
pub var trace_cb_ns = [_]i64{ 0, 0, 0, 0, 0 };
var trace_depth: u32 = 0;

pub const TraceSlot = struct {
    pub const text: usize = 0;
    pub const fill: usize = 1;
    pub const border: usize = 2;
    pub const image: usize = 3;
    pub const other: usize = 4;
};

pub fn traceReset() void {
    trace_cb_ns = [_]i64{ 0, 0, 0, 0, 0 };
    trace_depth = 0;
}

inline fn traceEnter() i64 {
    if (!trace_split) return 0;
    if (trace_depth != 0) return 0; // 已在某个被计时回调内部，不重复计
    trace_depth += 1;
    return gfx.nowNs();
}

inline fn traceExit(slot: usize, t0: i64) void {
    if (t0 == 0) return;
    trace_depth -= 1;
    trace_cb_ns[slot] += gfx.nowNs() - t0;
}
const images = @import("images.zig");

const drawlist = gfx.drawlist;
const text = gfx.text;

pub const max_fonts: usize = 24;
const default_img_caps = images.Caps{};
/// 单页最多几张图（= 句柄上限 = 贴图槽预算）
pub const max_images: usize = default_img_caps.max_images;
/// 老名字留着：T7-S 探针里按「登记有界」写的断言，语义已换成「加载有界」
pub const max_image_urls: usize = max_images;

pub const Stats = struct {
    fonts_created: u32 = 0,
    font_evictions: u32 = 0,
    text_runs: u32 = 0,
    text_failures: u32 = 0,
    solid_fills: u32 = 0,
    borders: u32 = 0,
    /// litehtml 来要过几次图 / 真加载成功几张 / 真画了几张
    images_seen: u32 = 0,
    images_loaded: u32 = 0,
    images_drawn: u32 = 0,
    /// 想画但没有纹理或没有贴图槽（槽满 / 加载失败）
    image_slot_miss: u32 = 0,
    /// 句柄表满了（单页图片超过 max_images）
    image_handle_full: u32 = 0,
    image_skipped: u32 = 0,
    image_failed: u32 = 0,
    image_fetch_ms: i64 = 0,
    image_decode_ms: i64 = 0,
    /// 这页的下载字节
    image_bytes: usize = 0,
    gradients_skipped: u32 = 0,
    markers_skipped: u32 = 0,
    glyphs: u32 = 0,
    /// 收下的外链样式表张数 / UTF-8 字节数 / 被闸门挡下的次数 / 抓取失败次数
    css_sheets: u32 = 0,
    css_bytes: usize = 0,
    css_skipped: u32 = 0,
    css_failed: u32 = 0,
    /// 抓到了但装不进回调缓冲区（正常不该发生，发生了就得看见）
    css_dropped: u32 = 0,
    css_fetch_ms: i64 = 0,
    /// 宿主自己分配的字节（字体条目 + 图片 URL + 字符串），不含 litehtml/D3D 内部
    bytes_live: usize = 0,
};

const FontKey = struct {
    family: [40]u8 = @splat(0),
    family_len: u8 = 0,
    px2: u16 = 0, // 字号 ×2，半像素精度
    bold: bool = false,
    italic: bool = false,
};

const FontEntry = struct {
    key: FontKey,
    ts: text.TextSystem,
    ascent: f32,
    line_height: f32,
    size: f32,
};

/// iframe 子文档的内容来源（T7-F-B）。宿主给什么就渲染什么，网络语义留到后面。
pub const FrameSourceFn = @import("frames.zig").SourceFn;

pub const Host = struct {
    /// bench 离线档（`zig build bench -Dbench-offline`）：import_css 直接短路，不发网络。
    /// 产品路径永远是 false；这个开关只为把「纯解析」从「解析+网络等待」里剥出来。
    css_offline: bool = false,

    alloc: std.mem.Allocator,
    r: *gfx.Renderer,
    atlas: *text.Atlas,
    list: *drawlist.DrawList,

    fonts: std.ArrayListUnmanaged(*FontEntry) = .empty,

    /// 图片管线：跨页 LRU 缓存 + 单页预算 + 可注入抓取器（探针换成假的）
    img_cache: images.Cache = undefined,
    img_budget: images.Budget = .{},
    img_fetcher: images.Fetcher = .{},
    /// litehtml 手里的句柄 = 下标 + 1（0 = 没有图）。每页清空，句柄不跨文档复用
    img_handles: [max_images]?*images.Entry = @splat(null),
    /// 本帧的贴图槽占用（0 号是字形图集，1.. 是图片）。每帧清空
    img_slots: [gfx.max_textures]?*images.Entry = @splat(null),

    stats: Stats = .{},
    viewport_w: i32 = 800,
    viewport_h: i32 = 600,
    /// GUI 路径：建页面时只解析+排版，脚本留给主循环在首帧上屏之后跑
    defer_scripts: bool = false,
    /// 内容区顶边（工具栏高度）。新建的页面照这个把内容往下推。
    /// 内容区顶边（工具栏高度）。新建的页面照这个把内容往下推。
    content_top: i32 = 0,
    /// 页面视口裁剪（屏幕坐标），绘制期间临时设上，兜住 litehtml 的 clip 链。
    page_clip: ?drawlist.Rect = null,

    /// <title> / set_caption 收到的标题
    caption: [128]u8 = @splat(0),
    caption_len: usize = 0,

    /// base_url（<base href> 或文档自身 URL），给相对链接用
    base_url: [512]u8 = @splat(0),
    base_url_len: usize = 0,

    /// 文档自身 URL（页面打开时由 page.openTimed 灌进来）。
    /// 与上面的 `<base href>` 分开存：`<base href>` 是网页自己声明的覆盖值，
    /// 而相对 CSS / 相对链接的兜底要靠文档地址，不能被空值抹掉。
    doc_url: [512]u8 = @splat(0),
    doc_url_len: usize = 0,

    /// 外链 CSS 的预算账本（每页 reset）与抓取器（探针可换成假的）
    css_budget: net.css.Budget = .{},
    css_fetcher: net.css.Fetcher = .{},
    /// T17-C：页内资源缓存（预扫 + 并发抓的结果）。每页开头 clear，跨页不共享
    pf_cache: net.prefetch.Cache = .{},
    /// 绑了缓存的抓取器上下文；**地址必须稳定**，所以在 bind() 里指向 &self.pf_cache
    pf_ctx: net.prefetch.GrabCtx = undefined,
    /// 后台预热批（脚本 + 图片）。换页与退出前必须 join，否则线程还在往 cache 里写
    pf_jobs: std.ArrayListUnmanaged(*net.prefetch.Job) = .empty,
    /// iframe 子文档内容来源；null = 本页不挂子文档（T7-F-B 的开关）
    frame_source: ?FrameSourceFn = null,
    frame_ctx: ?*anyopaque = null,

    /// 最近一次点击的链接（on_anchor_click）。导航层每帧取走。
    pending_nav: [512]u8 = @splat(0),
    pending_nav_len: usize = 0,

    /// 最近一道 cursor 指示（暂不消费，但别丢：将来做 hover 态要用）
    cursor: [32]u8 = @splat(0),
    cursor_len: usize = 0,

    /// C 侧的 host 结构体。**必须固定住**：canvas 存的是这个地址，
    /// 所以只能在 Host 落到稳定内存之后（`bind`）再填，不能从 init 里返回临时值。
    abi_storage: zf.fun_host = std.mem.zeroes(zf.fun_host),

    pub fn init(alloc: std.mem.Allocator, r: *gfx.Renderer, atlas: *text.Atlas, list: *drawlist.DrawList) Host {
        return .{
            .alloc = alloc,
            .r = r,
            .atlas = atlas,
            .list = list,
            .img_cache = images.Cache.init(alloc, r.device),
        };
    }

    /// 把回调表绑到自己的地址上。`user` 指针 = Host 本身。
    pub fn bind(self: *Host) void {
        self.abi_storage = self.buildAbi();
        // T19-B：CSS 限额支持 `FUN_CSS_CAP` 覆盖（不改代码就能真站 A/B），不设就是默认
        self.css_budget.caps = net.css.capsFromEnv();
        // T17-C：解析期的 CSS 抓取先查页内缓存（预扫抓过的直接命中）
        self.pf_ctx = .{ .cache = &self.pf_cache };
        self.css_fetcher = .{ .ctx = &self.pf_ctx, .grab = &net.prefetch.grabCached };
    }

    pub fn abi(self: *Host) *zf.fun_host {
        return &self.abi_storage;
    }

    pub fn deinit(self: *Host) void {
        for (self.fonts.items) |f| {
            f.ts.deinit();
            self.alloc.destroy(f);
        }
        self.fonts.deinit(self.alloc);
        self.img_cache.deinit();
        self.pfJoinAll();
        self.pf_jobs.deinit(self.alloc);
        if (self.pf_cache.hits + self.pf_cache.misses + self.pf_cache.stored > 0) {
            std.debug.print("[pf] final stored={d} hits={d} misses={d} bytes={d}\n", .{ self.pf_cache.stored, self.pf_cache.hits, self.pf_cache.misses, self.pf_cache.bytes });
        }
        self.pf_cache.deinit();
    }

    /// 收掉所有后台预热线程（换页 / 退出前必调）。
    fn pfJoinAll(self: *Host) void {
        for (self.pf_jobs.items) |j| j.join();
        self.pf_jobs.clearRetainingCapacity();
    }

    pub fn setViewport(self: *Host, w: i32, h: i32) void {
        self.viewport_w = w;
        self.viewport_h = h;
    }

    pub fn takePendingNav(self: *Host) ?[]const u8 {
        if (self.pending_nav_len == 0) return null;
        const s = self.pending_nav[0..self.pending_nav_len];
        self.pending_nav_len = 0;
        return s;
    }

    /// 记下文档自身 URL（每打开一页一次）。相对 CSS、相对链接都靠它兜底。
    pub fn setDocUrl(self: *Host, url: []const u8) void {
        const n = @min(url.len, self.doc_url.len);
        @memcpy(self.doc_url[0..n], url[0..n]);
        self.doc_url_len = n;
        // `<base href>` 只对当前文档有效，换页就作废
        self.base_url_len = 0;
    }

    /// 相对地址的基准：网页声明的 `<base href>` 优先，否则文档自身 URL。
    /// 宿主注入 iframe 内容来源。传 null 关闭子文档（探针/无网时就是这条）。
    pub fn setFrameSource(self: *Host, f: ?FrameSourceFn, ctx: ?*anyopaque) void {
        self.frame_source = f;
        self.frame_ctx = ctx;
    }

    pub fn baseUrl(self: *const Host) []const u8 {
        if (self.base_url_len > 0) return self.base_url[0..self.base_url_len];
        return self.doc_url[0..self.doc_url_len];
    }

    /// 换页时清 CSS 预算（张数/字节/总时长都是从「这页第一次抓」重新算）。
    pub fn resetCssBudget(self: *Host) void {
        self.css_budget.reset();
        // T17-C：上一页的后台预热线程必须先收干净，再动缓存
        self.pfJoinAll();
        if (self.pf_cache.hits + self.pf_cache.misses + self.pf_cache.stored > 0) {
            std.debug.print("[pf] prev stored={d} hits={d} misses={d} keys={d}\n", .{ self.pf_cache.stored, self.pf_cache.hits, self.pf_cache.misses, self.pf_cache.count() });
        }
        // 页内资源缓存只活一页。跨页复用是 T17-D，不在这里偷做
        self.pf_cache.clear();
    }

    /// T17-C：预扫 html 里的外链（link[rel~=stylesheet] / script[src] / img[src]），
    /// 用最多 4 个线程并发抓进页内缓存。**阻塞**到抓完或失败为止：调用点在建文档之前，
    /// 抓完再解析，所以文档顺序与脚本执行序都不变，变的只是等网络的墙钟。
    /// `FUN_PREFETCH=0` 一键回退到老路（解析期逐张串行抓）。
    pub fn prefetch(self: *Host, html: []const u8, url: []const u8) void {
        if (!prefetchOn()) return;
        const a = self.alloc;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        defer {
            var it = seen.keyIterator();
            while (it.next()) |k| a.free(k.*);
            seen.deinit(a);
        }
        var sheets: std.ArrayListUnmanaged([]u8) = .empty;
        var rest: std.ArrayListUnmanaged([]u8) = .empty;
        defer {
            for (sheets.items) |u| a.free(u);
            for (rest.items) |u| a.free(u);
            sheets.deinit(a);
            rest.deinit(a);
        }
        net.prefetch.scan(a, html, url, &seen, &sheets, &rest);
        const caps = self.css_budget.caps;

        // ① 样式表在首屏关键路径上：同步抓完再建文档，解析期就只剩 memcpy
        if (sheets.items.len > 0) {
            const st = net.prefetch.warm(&self.pf_cache, sheets.items, caps.max_sheet_bytes, caps.timeout_ms, net.prefetch.max_workers);
            std.debug.print("[pf] css urls={d} threads={d} ok={d} fail={d} {d} ms err={d}:{s}\n", .{ st.urls, st.threads, st.ok, st.fail, st.ms, st.first_err, st.first_err_name });
        }

        // ② 脚本与图片不在首屏关键路径上：丢后台，**不许挡首屏**
        if (rest.items.len > 0) {
            const script_cap: usize = (net.script.Caps{}).max_script_bytes;
            if (net.prefetch.startBackground(&self.pf_cache, rest.items, script_cap, caps.timeout_ms, net.prefetch.max_workers)) |j| {
                self.pf_jobs.append(self.alloc, j) catch j.join();
                std.debug.print("[pf] bg urls={d} threads={d}\n", .{ rest.items.len, j.threads.len });
            }
        }
    }

    /// 换页时清图片预算 + 句柄表（句柄只在本文档内有意义，不跨文档复用）
    pub fn resetImageBudget(self: *Host) void {
        self.img_budget.reset();
        self.img_handles = @splat(null);
        self.img_slots = @splat(null);
    }

    /// 每帧开头：换缓存帧号 + 清贴图槽（槽位只在帧内有效，下一帧按绘制顺序重分）
    pub fn beginFrame(self: *Host) void {
        self.img_cache.beginFrame();
        self.img_slots = @splat(null);
    }

    fn entryOf(self: *Host, id: usize) ?*images.Entry {
        if (id == 0 or id > self.img_handles.len) return null;
        return self.img_handles[id - 1];
    }

    /// 图片 → 句柄（同一张图只占一个句柄；表满就如实记一笔）
    fn handleFor(self: *Host, e: *images.Entry) ?usize {
        for (self.img_handles, 0..) |h, i| {
            if (h == e) return i + 1;
        }
        for (self.img_handles, 0..) |h, i| {
            if (h == null) {
                self.img_handles[i] = e;
                return i + 1;
            }
        }
        self.stats.image_handle_full += 1;
        return null;
    }

    /// 帧内分配贴图槽（0 = 槽用完了）。同一张图一帧内只登记一次
    fn slotFor(self: *Host, e: *images.Entry) u32 {
        if (e.slot > 0 and e.slot < @as(u32, gfx.max_textures) and self.img_slots[e.slot] == e) return e.slot;
        var i: u32 = 1;
        while (i < @as(u32, gfx.max_textures)) : (i += 1) {
            if (self.img_slots[i] == null) {
                self.img_slots[i] = e;
                self.r.attachTexture(i, e.image.srv);
                e.slot = i;
                return i;
            }
        }
        return 0;
    }

    pub fn captionText(self: *const Host) []const u8 {
        return self.caption[0..self.caption_len];
    }

    pub fn buildAbi(self: *Host) zf.fun_host {
        var h = std.mem.zeroes(zf.fun_host);
        h.user = @ptrCast(self);
        h.create_font = &cbCreateFont;
        h.delete_font = &cbDeleteFont;
        h.text_width = &cbTextWidth;
        h.draw_text = &cbDrawText;
        h.draw_solid_fill = &cbSolidFill;
        h.draw_borders = &cbBorders;
        h.draw_image = &cbDrawImage;
        h.load_image = &cbLoadImage;
        h.get_image_size = &cbImageSize;
        h.draw_gradient = &cbGradient;
        h.draw_list_marker = &cbMarker;
        h.pt_to_px = &cbPtToPx;
        h.get_default_font_size = &cbDefaultFontSize;
        h.get_default_font_name = &cbDefaultFontName;
        h.get_viewport = &cbViewport;
        h.get_media_features = &cbMedia;
        h.get_language = &cbLanguage;
        h.transform_text = &cbTransform;
        h.import_css = &cbImportCss;
        h.set_caption = &cbCaption;
        h.set_base_url = &cbBaseUrl;
        h.on_anchor_click = &cbAnchor;
        h.on_mouse_event = &cbMouse;
        h.set_cursor = &cbCursor;
        h.create_element = &cbCreateElement;
        return h;
    }

    // ---- 字体 ---------------------------------------------------------------

    fn keyFrom(desc: *const zf.fun_font_desc) FontKey {
        var k = FontKey{};
        if (desc.family != null) {
            const fam = std.mem.span(desc.family);
            const n = @min(fam.len, k.family.len);
            @memcpy(k.family[0..n], fam[0..n]);
            k.family_len = @intCast(n);
        }
        const px: f32 = if (desc.size > 0.5) desc.size else 16.0;
        k.px2 = @intFromFloat(@round(px * 2.0));
        k.bold = desc.weight >= 600;
        k.italic = desc.style == 1;
        return k;
    }

    fn sameFamily(a: *const FontKey, b: *const FontKey) bool {
        if (a.family_len != b.family_len) return false;
        return std.mem.eql(u8, a.family[0..a.family_len], b.family[0..b.family_len]);
    }

    /// 字体句柄 = FontEntry 指针。生命周期由缓存管，`delete_font` 不真删。
    ///
    /// 缓存有界（`max_fonts`）：满了先按"同字号同粗细"折叠；再不行就复用最相近的一条
    /// ——**绝不释放**，因为 litehtml 的 style 里还攥着这个句柄，删了就悬空。
    fn fontFor(self: *Host, desc: *const zf.fun_font_desc) ?*FontEntry {
        const _t0 = gfx.nowNs();
        defer {
            hstat_font_n += 1;
            hstat_font_ns += @intCast(gfx.nowNs() - _t0);
        }
        const k = keyFrom(desc);
        for (self.fonts.items) |f| {
            if (f.key.px2 == k.px2 and f.key.bold == k.bold and f.key.italic == k.italic and sameFamily(&f.key, &k))
                return f;
        }
        if (self.fonts.items.len >= max_fonts) {
            // 折叠：同字号同粗细，只是字体族不同 → 直接复用
            for (self.fonts.items) |f| {
                if (f.key.px2 == k.px2 and f.key.bold == k.bold) {
                    self.stats.font_evictions += 1;
                    return f;
                }
            }
            if (self.fonts.items.len > 0) {
                self.stats.font_evictions += 1;
                return self.fonts.items[0];
            }
        }

        var fam_buf: [64]u16 = undefined;
        const family: [:0]const u16 = if (k.family_len == 0)
            std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI")
        else blk: {
            const n = std.unicode.utf8ToUtf16Le(fam_buf[0 .. fam_buf.len - 1], k.family[0..k.family_len]) catch
                break :blk std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI");
            fam_buf[n] = 0;
            break :blk fam_buf[0..n :0];
        };
        const px: f32 = @as(f32, @floatFromInt(k.px2)) / 2.0;

        var ts = text.TextSystem.init(self.alloc, self.atlas, family, px) catch {
            // 字体族不存在（网页里常见 "PingFang SC" 这种）：退默认字体，别把整页画崩
            var ts2 = text.TextSystem.init(self.alloc, self.atlas, std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"), px) catch return null;
            const e = self.alloc.create(FontEntry) catch {
                ts2.deinit();
                return null;
            };
            e.* = .{
                .key = k,
                .ts = ts2,
                .ascent = ts2.face.ascent(),
                .line_height = ts2.face.lineHeight(),
                .size = px,
            };
            self.fonts.append(self.alloc, e) catch {
                ts2.deinit();
                self.alloc.destroy(e);
                return null;
            };
            self.stats.fonts_created += 1;
            self.stats.bytes_live += @sizeOf(FontEntry);
            return e;
        };
        const e = self.alloc.create(FontEntry) catch {
            ts.deinit();
            return null;
        };
        e.* = .{
            .key = k,
            .ts = ts,
            .ascent = ts.face.ascent(),
            .line_height = ts.face.lineHeight(),
            .size = px,
        };
        self.fonts.append(self.alloc, e) catch {
            ts.deinit();
            self.alloc.destroy(e);
            return null;
        };
        self.stats.fonts_created += 1;
        self.stats.bytes_live += @sizeOf(FontEntry);
        return e;
    }


    // ---- 裁剪 ---------------------------------------------------------------
    /// 页面自己的视口裁剪（屏幕坐标）。litehtml 传下来的 clip 链不保证含它，
    /// 所以这里兜底：凡是压裁剪，先把视口算进去，页面永远画不出内容区。

    pub fn setPageClip(self: *Host, clip: ?drawlist.Rect) void {
        self.page_clip = clip;
    }

    fn pushClipFn(self: *Host, clip: [*c]const zf.fun_clip) usize {
        var pushed: usize = 0;
        if (self.page_clip) |pc| {
            self.list.pushClipRect(pc.x, pc.y, pc.w, pc.h);
            pushed += 1;
        }
        if (clip == null) return pushed;
        const c = clip[0];
        if (c.count <= 0) return pushed;
        const n: usize = @intCast(@min(c.count, @as(i32, @intCast(c.rects.len))));
        for (c.rects[0..n]) |r| {
            self.list.pushClipRect(
                @floatFromInt(r.x),
                @floatFromInt(r.y),
                @floatFromInt(r.w),
                @floatFromInt(r.h),
            );
        }
        return pushed + n;
    }

    fn popClipFn(self: *Host, n: usize) void {
        var i: usize = 0;
        while (i < n) : (i += 1) self.list.popClip();
    }

    fn colorOf(c: zf.fun_color) drawlist.Color {
        return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
    }

    fn rectOf(r: zf.fun_rect) drawlist.Rect {
        return .{
            .x = @floatFromInt(r.x),
            .y = @floatFromInt(r.y),
            .w = @floatFromInt(r.w),
            .h = @floatFromInt(r.h),
        };
    }
};

// ---------------------------------------------------------------------------
// C 回调（全部走 callconv(.c)，参数是 C ABI 类型）
// ---------------------------------------------------------------------------

fn cast(user: ?*anyopaque) *Host {
    return @ptrCast(@alignCast(user.?));
}

fn cbCreateFont(user: ?*anyopaque, desc: [*c]const zf.fun_font_desc, out: [*c]zf.fun_font_metrics) callconv(.c) usize {
    const self = cast(user);
    if (desc == null or out == null) return 0;
    const e = self.fontFor(@ptrCast(desc)) orelse return 0;
    const d = desc[0];
    var deco_line: i32 = 0;
    var deco_color = zf.fun_color{ .r = 0, .g = 0, .b = 0, .a = 255 };
    if (d.decoration_line != 0) {
        deco_line = d.decoration_line;
        deco_color = d.decoration_color;
    }
    out.* = .{
        .font_size = e.size,
        .height = e.line_height,
        .ascent = e.ascent,
        .descent = e.line_height - e.ascent,
        .x_height = e.size * 0.52,
        .ch_width = e.size * 0.5,
        .line_height = e.line_height,
        .sub_shift = e.size * 0.25,
        .super_shift = -e.size * 0.25,
        .draw_spaces = 1,
    };
    return @intFromPtr(e);
}

// ---- T24-0 诊断计数（只读，清零由 printHostStats 负责）----
pub var hstat_measure_n: u64 = 0;
pub var hstat_measure_ns: u64 = 0;
pub var hstat_measure_bytes: u64 = 0;
/// 调用长度分档（判「每字一次调用」还是「每段重解 utf8」）
pub var hstat_len_short: u64 = 0; // 1..3 B（单个 1-3 字节字，含 3 字节汉字）
pub var hstat_len_word: u64 = 0; // 4..24 B
pub var hstat_len_long: u64 = 0; // >24 B
pub var hstat_max_len: u64 = 0;
/// measure 的阶段归属：0=其他 1=open(抓取/解析/布局) 2=paint
pub var mphase: u8 = 0;
pub var hstat_m_open: u64 = 0;
pub var hstat_m_paint: u64 = 0;
pub var hstat_m_other: u64 = 0;
/// per-call 统计总闸：FUN_STATS=1 才记（默认关，仪表开销必须远小于被测对象）
var g_stats: ?bool = null;
pub fn statsOn() bool {
    if (g_stats) |v| return v;
    const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_STATS");
    var buf: [8]u16 = undefined;
    const n = GetEnvironmentVariableW(name, &buf, buf.len);
    const on = n > 0 and buf[0] != 0x30;
    g_stats = on;
    return on;
}

pub fn setMeasurePhase(p: u8) void {
    mphase = p;
}
pub var hstat_font_n: u64 = 0;
pub var hstat_font_ns: u64 = 0;

pub fn resetHostStats() void {
    hstat_measure_n = 0;
    hstat_measure_ns = 0;
    hstat_measure_bytes = 0;
    hstat_len_short = 0;
    hstat_len_word = 0;
    hstat_len_long = 0;
    hstat_max_len = 0;
    hstat_m_open = 0;
    hstat_m_paint = 0;
    hstat_m_other = 0;
    hstat_font_n = 0;
    hstat_font_ns = 0;
}

/// 一行打出「度量账」：次数 / 总耗时 / 每字节耗时 —— 用来判断是不是逐字符回退
pub fn printHostStats() void {
    const per_b: f64 = if (hstat_measure_bytes == 0) 0 else @as(f64, @floatFromInt(hstat_measure_ns)) / @as(f64, @floatFromInt(hstat_measure_bytes));
    std.debug.print("[host] measure n={d} bytes={d} {d:.1} ms ({d:.0} ns/B) fontFor n={d} {d:.1} ms stats={s}\n", .{
        hstat_measure_n, hstat_measure_bytes, @as(f64, @floatFromInt(hstat_measure_ns)) / 1e6, per_b,
        hstat_font_n, @as(f64, @floatFromInt(hstat_font_ns)) / 1e6,
        if (statsOn()) "on" else "off",
    });
    const per_call: f64 = if (hstat_measure_n == 0) 0 else @as(f64, @floatFromInt(hstat_measure_ns)) / @as(f64, @floatFromInt(hstat_measure_n));
    std.debug.print("[host] measure len<=3B={d} 4-24B={d} >24B={d} max={d}B ns_per_call={d:.0}\n", .{
        hstat_len_short, hstat_len_word, hstat_len_long, hstat_max_len, per_call,
    });
    // distinct_cp 直接读宽度表未命中数：同一帧内「adv_miss = 首次见该码点」，不再另建 map
    const dcp: u64 = gfx.text.adv_miss;
    const total_calls: u64 = gfx.text.adv_hit + dcp;
    const ratio: f64 = if (dcp == 0) 0 else @as(f64, @floatFromInt(total_calls)) / @as(f64, @floatFromInt(dcp));
    std.debug.print("[measure] calls={d} distinct_cp={d} ratio={d:.2} by_phase=open:{d} paint:{d} other:{d}\n", .{
        total_calls, dcp, ratio, hstat_m_open, hstat_m_paint, hstat_m_other,
    });
    gfx.text.printMeasureSplit(hstat_measure_ns, hstat_measure_n);
    gfx.text.printAdvDist();
}

fn cbDeleteFont(user: ?*anyopaque, font: usize) callconv(.c) void {
    // 缓存自己管生命周期：litehtml 释放顺序不可控，这里真删会悬空
    _ = user;
    _ = font;
}

fn cbTextWidth(user: ?*anyopaque, t: [*c]const u8, font: usize) callconv(.c) f32 {
    _ = user;
    if (t == null or font == 0) return 0;
    const e: *FontEntry = @ptrFromInt(font);
    const s = std.mem.span(t);
    if (s.len == 0) return 0;
    const st = statsOn();
    const t0 = if (st) gfx.nowNs() else 0;
    const w = e.ts.measure(s) catch 0;
    if (st) {
        hstat_measure_n += 1;
        hstat_measure_ns += @intCast(gfx.nowNs() - t0);
        hstat_measure_bytes += s.len;
        if (s.len <= 3) hstat_len_short += 1 else if (s.len <= 24) hstat_len_word += 1 else hstat_len_long += 1;
        if (s.len > hstat_max_len) hstat_max_len = s.len;
        switch (mphase) {
            1 => hstat_m_open += 1,
            2 => hstat_m_paint += 1,
            else => hstat_m_other += 1,
        }
    }

    return w;
}

fn cbDrawText(user: ?*anyopaque, t: [*c]const u8, font: usize, color: zf.fun_color, pos: zf.fun_rect, clip: [*c]const zf.fun_clip) callconv(.c) void {
    const self = cast(user);
    const t_tr = traceEnter();
    defer traceExit(TraceSlot.text, t_tr);
    self.stats.text_runs += 1;
    if (t == null or font == 0) {
        self.stats.text_failures += 1;
        return;
    }
    const e: *FontEntry = @ptrFromInt(font);
    const s = std.mem.span(t);
    if (s.len == 0) return;

    const depth = Host.pushClipFn(self, clip);
    defer Host.popClipFn(self, depth);

    // litehtml 给的 pos.y 是文字盒顶，基线要自己加 ascent
    const baseline: f32 = @as(f32, @floatFromInt(pos.y)) + e.ascent;
    const x: f32 = @floatFromInt(pos.x);
    _ = e.ts.appendRun(self.list, self.r.ctx, s, x, baseline, Host.colorOf(color)) catch {
        self.stats.text_failures += 1;
        return;
    };
    // 统计真正落到图集里的字形数（appendRun 内部逐字画，这里按码点粗算）
    var it = (std.unicode.Utf8View.init(s) catch return).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp != ' ' and cp != '\t' and cp != '\r' and cp != '\n') self.stats.glyphs += 1;
    }
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    const self = cast(user);
    const t_tr = traceEnter();
    defer traceExit(TraceSlot.fill, t_tr);
    self.stats.solid_fills += 1;
    if (layer == null) return;
    const r = Host.rectOf(layer[0].border_box);
    if (!(r.w > 0.0 and r.h > 0.0)) return;
    const depth = Host.pushClipFn(self, clip);
    defer Host.popClipFn(self, depth);
    self.list.fillRect(r.x, r.y, r.w, r.h, Host.colorOf(color)) catch {};
}

fn cbBorders(user: ?*anyopaque, b: [*c]const zf.fun_borders, draw_pos: zf.fun_rect, is_root: i32, clip: [*c]const zf.fun_clip) callconv(.c) void {
    const self = cast(user);
    const t_tr = traceEnter();
    defer traceExit(TraceSlot.border, t_tr);
    self.stats.borders += 1;
    if (b == null) return;
    _ = is_root;
    const depth = Host.pushClipFn(self, clip);
    defer Host.popClipFn(self, depth);

    const x: f32 = @floatFromInt(draw_pos.x);
    const y: f32 = @floatFromInt(draw_pos.y);
    const w: f32 = @floatFromInt(draw_pos.w);
    const h: f32 = @floatFromInt(draw_pos.h);
    if (!(w > 0 and h > 0)) return;

    const edge = [4]zf.fun_edge{ b[0].top, b[0].right, b[0].bottom, b[0].left };
    const radius = @max(b[0].radius_tl_x, b[0].radius_tr_x);

    // 四边同宽同色 → 一笔环带；否则四笔各画一条（先做对，再做圆角）
    var uniform = edge[0].width > 0 and edge[0].style != 0;
    for (edge[1..]) |e| {
        if (e.width != edge[0].width or e.style != edge[0].style) uniform = false;
        if (e.color.r != edge[0].color.r or e.color.g != edge[0].color.g or
            e.color.b != edge[0].color.b or e.color.a != edge[0].color.a) uniform = false;
    }
    if (uniform) {
        self.list.strokeRoundRect(x, y, w, h, radius, edge[0].width, Host.colorOf(edge[0].color)) catch {};
        return;
    }
    // top
    if (edge[0].width > 0 and edge[0].style != 0)
        self.list.fillRect(x, y, w, edge[0].width, Host.colorOf(edge[0].color)) catch {};
    // bottom
    if (edge[2].width > 0 and edge[2].style != 0)
        self.list.fillRect(x, y + h - edge[2].width, w, edge[2].width, Host.colorOf(edge[2].color)) catch {};
    // left
    if (edge[3].width > 0 and edge[3].style != 0)
        self.list.fillRect(x, y, edge[3].width, h, Host.colorOf(edge[3].color)) catch {};
    // right
    if (edge[1].width > 0 and edge[1].style != 0)
        self.list.fillRect(x + w - edge[1].width, y, edge[1].width, h, Host.colorOf(edge[1].color)) catch {};
}

/// 诊断用：FUN_NOIMG=1 让图片管线整体短路（量「图片同步抓」在 parse 里占多少）
var g_img_off: i8 = -1;
fn imgOff() bool {
    if (g_img_off < 0) {
        const K = struct {
            extern "kernel32" fn GetEnvironmentVariableA(name: [*:0]const u8, buf: [*]u8, n: u32) callconv(.winapi) u32;
        };
        var b: [8]u8 = undefined;
        const n = K.GetEnvironmentVariableA("FUN_NOIMG", &b, b.len);
        g_img_off = if (n > 0 and b[0] != '0') 1 else 0;
    }
    return g_img_off == 1;
}

fn cbLoadImage(user: ?*anyopaque, src: [*c]const u8, base: [*c]const u8, redraw: i32) callconv(.c) usize {
    if (imgOff()) return 0; // 诊断：FUN_NOIMG=1 时一张图都不抓
    const self = cast(user);
    self.stats.images_seen += 1;
    // 这一版是**同步**加载：回调返回时图已经解好、纹理已建，
    // 所以 `redraw_on_ready` 没有意义（没有「后到再重绘」这回事）
    _ = redraw;
    if (src == null) return 0;
    const s = std.mem.span(src);
    const b: []const u8 = if (base == null) "" else std.mem.span(base);

    // 预算与本页累计都是「每页 reset」的账本，这里取差值累进 stats，跨页不会被清掉
    const f0 = self.img_budget.fetch_ms_total;
    const d0 = self.img_budget.decode_ms_total;
    const sk0 = self.img_budget.skipped;
    const by0 = self.img_budget.bytes;
    const ld0 = self.img_budget.loaded;

    const entry = images.load(
        self.alloc,
        &self.img_cache,
        &self.img_budget,
        self.img_fetcher,
        self.baseUrl(),
        s,
        b,
    );

    self.stats.image_fetch_ms += self.img_budget.fetch_ms_total - f0;
    self.stats.image_decode_ms += self.img_budget.decode_ms_total - d0;
    self.stats.image_skipped += self.img_budget.skipped - sk0;
    self.stats.image_bytes += self.img_budget.bytes - by0;
    self.stats.images_loaded += self.img_budget.loaded - ld0;
    if (self.img_budget.last_skip == .fetch_failed or
        self.img_budget.last_skip == .decode_failed or
        self.img_budget.last_skip == .upload_failed)
        self.stats.image_failed += 1;

    if (imgDbgOn()) {
        // 日志里要看到**真正请求的那条**绝对地址，别拿「文档地址 + 原样 src」拼（会拼成 page.htmlq.png）
        var abuf: [512]u8 = undefined;
        if (entry) |e| {
            std.debug.print("[img] OK   {s} · {d} B · 抓 {d} ms · 解 {d} ms · 纹理 {d}x{d}（固有 {d}x{d}）\n", .{
                e.url,
                self.img_budget.bytes - by0,
                self.img_budget.fetch_ms_total - f0,
                self.img_budget.decode_ms_total - d0,
                e.image.width,
                e.image.height,
                e.natural_w,
                e.natural_h,
            });
        } else {
            std.debug.print("[img] SKIP {s} · {s}\n", .{
                images.resolve(&abuf, self.baseUrl(), s), self.img_budget.last_skip.label(),
            });
        }
    }

    const e = entry orelse return 0;
    return self.handleFor(e) orelse 0;
}

fn cbImageSize(user: ?*anyopaque, id: usize, out_w: [*c]i32, out_h: [*c]i32) callconv(.c) void {
    const self = cast(user);
    if (out_w != null) out_w.* = 0;
    if (out_h != null) out_h.* = 0;
    // 报给布局的是**原图**尺寸：纹理是缩过的，但页面上该占多大由原图决定
    const e = self.entryOf(id) orelse return;
    if (out_w != null) out_w.* = @intCast(e.natural_w);
    if (out_h != null) out_h.* = @intCast(e.natural_h);
}

fn cbDrawImage(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, id: usize, clip: [*c]const zf.fun_clip) callconv(.c) void {
    const self = cast(user);
    const t_tr = traceEnter();
    defer traceExit(TraceSlot.image, t_tr);
    self.stats.images_drawn += 1;
    if (layer == null) return;
    const e = self.entryOf(id) orelse {
        self.stats.image_slot_miss += 1;
        return;
    };
    const r = Host.rectOf(layer[0].border_box);
    if (!(r.w > 0 and r.h > 0)) return;

    const slot = self.slotFor(e);
    if (slot == 0) {
        self.stats.image_slot_miss += 1;
        return;
    }
    self.img_cache.pin(e);

    const depth = Host.pushClipFn(self, clip);
    defer Host.popClipFn(self, depth);
    // 顶点色给白：图片原色上屏（乘算留给 hover 遮罩/半透明这类后续用法）
    self.list.setTexture(slot);
    self.list.drawImage(r.x, r.y, r.w, r.h, .{ 0, 0 }, .{ 1, 1 }, .{ .r = 255, .g = 255, .b = 255, .a = 255 }) catch {};
}

fn cbGradient(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, g: [*c]const zf.fun_gradient, clip: [*c]const zf.fun_clip) callconv(.c) void {
    const self = cast(user);
    _ = clip;
    self.stats.gradients_skipped += 1;
    // 降级：用第一个色标铺底色，至少不是一块洞
    if (layer == null) return;
    const stops = g[0].stops;
    if (stops == null or g[0].stop_count <= 0) return;
    const r = Host.rectOf(layer[0].border_box);
    if (!(r.w > 0 and r.h > 0)) return;
    self.list.fillRect(r.x, r.y, r.w, r.h, Host.colorOf(stops[0].color)) catch {};
}

fn cbMarker(user: ?*anyopaque, marker: [*c]const zf.fun_list_marker, clip: [*c]const zf.fun_clip) callconv(.c) void {
    const self = cast(user);
    _ = marker;
    _ = clip;
    self.stats.markers_skipped += 1;
}

fn cbPtToPx(user: ?*anyopaque, pt: f32) callconv(.c) f32 {
    _ = user;
    return pt * 96.0 / 72.0;
}

fn cbDefaultFontSize(user: ?*anyopaque) callconv(.c) f32 {
    _ = user;
    return 16;
}

fn cbDefaultFontName(user: ?*anyopaque) callconv(.c) [*c]const u8 {
    _ = user;
    return "Segoe UI";
}

fn cbViewport(user: ?*anyopaque, out_w: [*c]i32, out_h: [*c]i32) callconv(.c) void {
    const self = cast(user);
    if (out_w != null) out_w.* = self.viewport_w;
    if (out_h != null) out_h.* = self.viewport_h;
}

fn cbMedia(user: ?*anyopaque, w: [*c]i32, h: [*c]i32, bits: [*c]i32, dpi: [*c]i32) callconv(.c) void {
    const self = cast(user);
    if (w != null) w.* = self.viewport_w;
    if (h != null) h.* = self.viewport_h;
    if (bits != null) bits.* = 24;
    if (dpi != null) dpi.* = 96;
}

fn cbLanguage(user: ?*anyopaque, lang: [*c]u8, lang_cap: i32, culture: [*c]u8, culture_cap: i32) callconv(.c) void {
    _ = user;
    copyZ(lang, lang_cap, "zh");
    copyZ(culture, culture_cap, "CN");
}

fn copyZ(dst: [*c]u8, cap: i32, s: []const u8) void {
    if (dst == null or cap <= 1) return;
    const n: usize = @min(s.len, @as(usize, @intCast(cap - 1)));
    @memcpy(dst[0..n], s[0..n]);
    dst[n] = 0;
}

fn cbTransform(user: ?*anyopaque, buf: [*c]u8, cap: i32, kind: i32) callconv(.c) i32 {
    _ = user;
    if (buf == null or cap <= 1) return 0;
    // kind: 见 litehtml text_transform（1 = capitalize, 2 = uppercase, 3 = lowercase）
    var n: usize = 0;
    while (n < @as(usize, @intCast(cap - 1)) and buf[n] != 0) : (n += 1) {
        const c = buf[n];
        if (kind == 2 and c >= 'a' and c <= 'z') buf[n] = c - 32;
        if (kind == 3 and c >= 'A' and c <= 'Z') buf[n] = c + 32;
        if (kind == 1) {
            // 词首大写：只处理 ASCII，够用且不会把中文弄坏
            const prev: u8 = if (n == 0) ' ' else buf[n - 1];
            if ((prev == ' ' or prev == '\t' or prev == '\n') and c >= 'a' and c <= 'z') buf[n] = c - 32;
        }
    }
    return @intCast(n);
}

/// 外链 CSS 入口：`<link rel=stylesheet>` 与 `@import` 都走这里。
///
/// litehtml 是**同步**调用它（解析到 `<link>` 当场就要文本），所以这一版是同步抓取。
/// 硬限额全在 `net.css` 里：张数、单张、总量、总预算。抓不到就返回 0 让它跳过，
/// 绝不让一张慢表把整页解析卡死。
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;

/// `FUN_PREFETCH=0`：关掉 T17-C 的预扫 + 并发抓，回到解析期逐张串行（A/B 用）。
fn prefetchOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_PREFETCH"), &wbuf, wbuf.len);
        S.cached = if (n > 0 and wbuf[0] == '0') 0 else 1;
    }
    return S.cached == 1;
}

/// 调试钩子（长期保留，默认关）：`FUN_DBG_IMG=1` 时每张图打一行。
/// 用途：分清「litehtml 没来要这张图」和「来了但被闸门/解码挡下」。
fn imgDbgOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_DBG_IMG"), &wbuf, wbuf.len);
        S.cached = if (n > 0 and wbuf[0] == '1') 1 else 0;
    }
    return S.cached == 1;
}

/// 调试钩子（长期保留，默认关）：`FUN_DBG_CSS=1` 时每次 import_css 打一行。
/// 用途：分清「litehtml 根本没来要这张表」和「来了但我们没给」。
fn cssDbgOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_DBG_CSS"), &wbuf, wbuf.len);
        S.cached = if (n > 0 and wbuf[0] == '1') 1 else 0;
    }
    return S.cached == 1;
}

/// `FUN_IA_TIME=1`：逐次打印 import_css 的三段耗时（ns）。
/// 专门绕开 C++ 的 lh-perf：那套框架每次 scope 自身要 ~0.6ms，会把被测对象淹没。
fn iaTimeOn() bool {
    const S = struct {
        var cached: i8 = -1;
    };
    if (S.cached < 0) {
        var wbuf: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_IA_TIME"), &wbuf, wbuf.len);
        S.cached = if (n > 0 and wbuf[0] == '1') 1 else 0;
    }
    return S.cached == 1;
}

fn cbImportCss(
    user: ?*anyopaque,
    out: [*c]u8,
    cap: i32,
    url: [*c]const u8,
    base_in: [*c]const u8,
    base_out: [*c]u8,
    base_out_cap: i32,
) callconv(.c) i32 {
    const self = cast(user);
    if (out == null or cap <= 1 or url == null) return 0;

    // 离线档（bench -Dbench-offline）：直接当跳过，绝不发网络。
    // 放在最前面，连 URL 解析都不做——要量的是「解析器本身」，不是「解析器+网络」。
    if (self.css_offline) {
        self.stats.css_skipped += 1;
        self.css_budget.last_skip = .offline;
        return 0;
    }

    const ia_on = iaTimeOn();
    const t0: i64 = if (ia_on) gfx.nowNs() else 0;
    var t_span: i64 = t0;
    var t_load: i64 = t0;
    // defer 在任何 return 路径上都会跑，所以三个提前返回口也能被记到
    defer if (ia_on) {
        const t_end = gfx.nowNs();
        const us = struct {
            fn f(a: i64, b: i64) i64 {
                return @divTrunc(b - a, 1000);
            }
        }.f;
        std.debug.print("[ia] span={d}us load={d}us rest={d}us total={d}us\n", .{
            us(t0, t_span), us(t_span, t_load), us(t_load, t_end), us(t0, t_end),
        });
    };

    const href = std.mem.span(url);
    const in_base = if (base_in == null) "" else std.mem.span(base_in);
    if (ia_on) t_span = gfx.nowNs();

    // 账本改成**累计增量**：Budget 每页 reset，stats 不 reset，
    // 探针拿前后差值就是「这页抓了几张」，不会出现负数
    const sheets0 = self.css_budget.sheets;
    const skipped0 = self.css_budget.skipped;
    const failed0 = self.css_budget.failed;
    const fetch0 = self.css_budget.fetch_ms_total;

    var res = net.css.load(self.alloc, &self.css_budget, self.css_fetcher, self.doc_url[0..self.doc_url_len], href, in_base) catch {
        if (ia_on) t_load = gfx.nowNs();
        self.stats.css_failed += 1;
        if (cssDbgOn()) std.debug.print("[css] href={s} → 内部错误\n", .{href});
        return 0;
    };
    if (ia_on) t_load = gfx.nowNs();
    defer if (res) |*o| o.deinit();

    self.stats.css_sheets += self.css_budget.sheets - sheets0;
    self.stats.css_skipped += self.css_budget.skipped - skipped0;
    self.stats.css_failed += self.css_budget.failed - failed0;
    const dms = self.css_budget.fetch_ms_total - fetch0;
    if (dms > 0) self.stats.css_fetch_ms += dms;

    const o = &(res orelse {
        if (cssDbgOn()) std.debug.print("[css] href={s} base={s} → 跳过（{s}）\n", .{ href, in_base, self.css_budget.last_skip.label() });
        return 0;
    });
    const cap_u: usize = @intCast(cap);
    if (o.css.len >= cap_u) {
        self.stats.css_dropped += 1;
        if (cssDbgOn()) std.debug.print("[css] href={s} → 装不下（{d} ≥ {d}）\n", .{ href, o.css.len, cap_u });
        return 0;
    }
    @memcpy(out[0..o.css.len], o.css);
    self.stats.css_bytes += o.css.len;

    // 回填这张表自己的绝对地址：litehtml 拿它当本表 baseurl，
    // 表里的 url(...) 与下一层 @import 才会相对到 CSS 自己的目录
    if (base_out != null and base_out_cap > 1) {
        const n = @min(o.base.len, @as(usize, @intCast(base_out_cap - 1)));
        @memcpy(base_out[0..n], o.base[0..n]);
        base_out[n] = 0;
    }
    return @intCast(o.css.len);
}

fn cbCaption(user: ?*anyopaque, s: [*c]const u8) callconv(.c) void {
    const self = cast(user);
    if (s == null) return;
    const v = std.mem.span(s);
    const n = @min(v.len, self.caption.len);
    @memcpy(self.caption[0..n], v[0..n]);
    self.caption_len = n;
}

fn cbBaseUrl(user: ?*anyopaque, s: [*c]const u8) callconv(.c) void {
    const self = cast(user);
    if (s == null) return;
    const v = std.mem.span(s);
    const n = @min(v.len, self.base_url.len);
    @memcpy(self.base_url[0..n], v[0..n]);
    self.base_url_len = n;
}

fn cbAnchor(user: ?*anyopaque, url: [*c]const u8) callconv(.c) void {
    const self = cast(user);
    if (url == null) return;
    var v: []const u8 = std.mem.span(url);
    // litehtml 递过来的 href 是原样的相对地址；导航层要的是绝对地址。
    // `#frag` 保持原样（那是页内跳转，不该当成同页重载）。
    if (v.len > 0 and v[0] != '#' and !net.url_join.hasScheme(v)) {
        var abs_buf: [512]u8 = undefined;
        if (net.url_join.join(&abs_buf, self.baseUrl(), v)) |abs| v = abs;
    }
    const n = @min(v.len, self.pending_nav.len);
    @memcpy(self.pending_nav[0..n], v[0..n]);
    self.pending_nav_len = n;
}

fn cbMouse(user: ?*anyopaque, el: usize, ev: i32) callconv(.c) void {
    _ = user;
    _ = el;
    _ = ev;
}

fn cbCursor(user: ?*anyopaque, s: [*c]const u8) callconv(.c) void {
    const self = cast(user);
    if (s == null) return;
    const v = std.mem.span(s);
    const n = @min(v.len, self.cursor.len);
    @memcpy(self.cursor[0..n], v[0..n]);
    self.cursor_len = n;
}

fn cbCreateElement(user: ?*anyopaque, tag: [*c]const u8, keys: [*c]const [*c]const u8, vals: [*c]const [*c]const u8, n: i32) callconv(.c) i32 {
    _ = user;
    _ = tag;
    _ = keys;
    _ = vals;
    _ = n;
    return 0; // 用 litehtml 默认元素实现
}
