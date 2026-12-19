//! 一个页面 = 一份 litehtml 文档 + 它的容器 + 滚动位置。
//!
//! 这里刻意不做「下载」「导航」「地址栏」——那些在 `nav.zig`。Page 只回答三件事：
//! 排版多高、这一帧往 DrawList 里画什么、滚动被夹到哪儿。
//!
//! 坐标再强调一次：`draw` 里 offset_y 传负数（-scroll），clip 是**视口坐标**
//! （litehtml 的 document::draw 期望 clip 在 hdc 空间），所以宿主不用再做平移。

const std = @import("std");
const gfx = @import("gfx");
const zf = @import("zf_canvas");
const host_mod = @import("host.zig");
const script_mod = @import("script");

const drawlist = gfx.drawlist;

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

    pub fn open(host: *host_mod.Host, url: []const u8, html: []const u8, width: i32, height: i32) !Page {
        const alloc = host.alloc;
        const canvas = zf.zigfly_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
        errdefer zf.zigfly_canvas_destroy(canvas);
        zf.zigfly_canvas_set_viewport(canvas, width, height);

        const doc = zf.zigfly_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;
        errdefer zf.zigfly_doc_destroy(doc);

        const h = zf.zigfly_doc_render(doc, width);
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
            .layout_gen = zf.zigfly_doc_layout_generation(doc),
            .renders = 1,
        };
        // 页面脚本：真站点全靠它，探针也走这条路径，不另开一条假路。
        p.script = script_mod.Script.init(doc);
        _ = p.script.runInline(html);
        p.script.setScroll(0, p.scroll_y);
        return p;
    }

    /// 在页面上下文里跑一段脚本（探针 / 调试入口）。失败时错因在 script.lastError()。
    pub fn evalScript(self: *Page, src: []const u8) bool {
        return self.script.eval(src);
    }

    pub fn close(self: *Page) void {
        self.script.deinit();
        zf.zigfly_doc_destroy(self.doc);
        zf.zigfly_canvas_destroy(self.canvas);
        self.host.alloc.free(self.url);
    }

    /// 视口变了（改窗口大小）：重新排版，滚动位置重新夹紧。
    pub fn relayout(self: *Page, width: i32, height: i32) void {
        if (width == self.width and height == self.viewportH()) return;
        zf.zigfly_canvas_set_viewport(self.canvas, width, height);
        zf.zigfly_doc_set_viewport(self.doc, width, height);
        const h = zf.zigfly_doc_render(self.doc, width);
        self.width = width;
        self.height = if (h > 0) @intFromFloat(@ceil(h)) else 0;
        self.layout_gen = zf.zigfly_doc_layout_generation(self.doc);
        self.renders += 1;
        self.clampScroll();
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
    pub fn draw(self: *Page, clip: zf.zigfly_rect) usize {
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
        zf.zigfly_doc_draw(self.doc, 0, self.content_top - self.scroll_y, &clip);
        return self.host.list.shapeCount() - before;
    }
};
