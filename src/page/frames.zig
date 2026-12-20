// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T7-F-B：iframe 子文档**真上屏**。
//!
//! T7-F-A 把子文档的 DOM / 事件做出来了，但子文档只有脖子以上——几何全 0、不进 DrawList。
//! 这个模块补的就是下半截：给每个 `<iframe src=...>` 建**第二份 litehtml 文档**，
//! 按 iframe 盒子的宽度排版，然后把它画进父页面的同一帧里，裁剪夹死在 iframe 盒子上。
//!
//! 三个刻意的决定：
//!
//!  1. **不新增 C ABI**。`fun_doc_create` / `fun_doc_render` / `fun_doc_draw` 本来就都以
//!     `doc` 为首参（T7-F 立项时摸清的事实），同一个 canvas 上可以并存多份文档，
//!     `fun_doc_draw(doc, x, y, clip)` 的 x/y 就是平移、clip 就是 hdc 空间的裁剪。
//!     所以子文档上屏是「宿主层多调一次」，不是引擎层改造。
//!  2. **子文档画在父文档之后**，裁剪/视口双重夹紧。代价是不参与父页面的层叠上下文
//!     （绝对定位元素盖在 iframe 上时顺序会错），收益是零侵入、可随时关掉——
//!     这一版就要这个。真层叠要么 litehtml 支持 iframe 绘制回调，要么自己做绘制排序。
//!  3. **内容由宿主提供**（`source` 回调）。网络层还没接，这一版不猜 URL 语义：
//!     宿主给什么就渲染什么，找不到内容就记 `skipped` 并如实不画。
//!
//! 预算（都是硬上限，超了跳过并计数，不悄悄退化成「全画」）：最多 8 帧、
//! 单个 HTML ≤ 1 MB、子文档宽度夹在 [64, 2048]。

const std = @import("std");
const gfx = @import("gfx");
const zf = @import("fun_canvas");

/// 硬上限。改这些数字要有实测支撑（见 docs/TODO.md 的 T7-F-B 节）。
pub const Cap = struct {
    /// 一个页面最多挂几个 iframe 子文档
    max_frames: usize = 8,
    /// 单个 iframe 的 HTML 上限（字节）
    max_html_bytes: usize = 1 << 20,
    /// 子文档排版宽度夹紧区间
    min_w: i32 = 64,
    max_w: i32 = 2048,
    /// 父文档里一次最多扫几个 `<iframe>`（超出部分连扫都不扫，记 `skipped`）
    max_scan: usize = 64,
};

/// 取 iframe 内容的回调。宿主（网络层 / 探针）实现它；
/// 返回 false 表示拿不到（没网、没文件、被预算挡了），本帧不画。
pub const SourceFn = *const fn (ctx: ?*anyopaque, url: []const u8, out: *std.ArrayList(u8)) bool;

pub const Frame = struct {
    /// 父文档里的 `<iframe>` 元素指针（用来每次重新问几何，窗口改宽后不会画在旧位置上）
    node: zf.fun_node,
    url: []u8,
    doc: *anyopaque,
    /// 上次排版用的宽度；和盒子宽不一致就重排
    laid_w: i32 = 0,
    renders: u32 = 0,
    /// 这一帧的文档坐标盒子（x, y, w, h），每次 draw 前刷新
    box: [4]i32 = .{ 0, 0, 0, 0 },
    /// 上一帧是否真的画了（被裁空 / 滚出视口时是 false，用来做「没画就别算它耗时」的对账）
    painted: bool = false,
};

pub const Stats = struct {
    /// 已经挂上的子文档数
    frames: u32 = 0,
    /// 扫到但没挂的（超预算 / 没 src / 没内容）
    skipped: u32 = 0,
    /// 子文档重排版次数（宽度变了才涨）
    renders: u32 = 0,
    /// 真正调 fun_doc_draw 的次数（被裁空的不算）
    draws: u32 = 0,
    /// 因为盒子与视口不相交而跳过的次数
    culled: u32 = 0,
    /// 子文档绘制耗时（纳秒，只算 fun_doc_draw 调用本身）
    draw_ns: i64 = 0,
};

pub const Frames = struct {
    alloc: std.mem.Allocator,
    canvas: *anyopaque,
    items: std.ArrayListUnmanaged(Frame) = .empty,
    cap: Cap = .{},
    stats: Stats = .{},

    source: ?SourceFn = null,
    source_ctx: ?*anyopaque = null,
    /// 裁剪注入点。宿主（Page → Host.setPageClip）拿它在画子文档前后切换 scissor。
    /// 之所以要注入而不是指望 litehtml：`document::draw` 的 clip 参数只用来跳过，
    /// **不会**进到容器回调的 clipping 链里（实测：子文档回调的 clip.count 恒为 0），
    /// 真正把图元夹住的是宿主这一层——所以这里必须显式交给宿主。
    clip_sink: ?*const fn (ctx: ?*anyopaque, clip: ?zf.fun_rect) void = null,
    clip_ctx: ?*anyopaque = null,
    /// source 写内容用的暂存区（复用，避免每次 mount 都分配）
    buf: std.ArrayListUnmanaged(u8) = .empty,

    pub fn init(alloc: std.mem.Allocator, canvas: *anyopaque) Frames {
        return .{ .alloc = alloc, .canvas = canvas };
    }

    pub fn deinit(self: *Frames) void {
        for (self.items.items) |*f| {
            zf.fun_doc_destroy(f.doc);
            self.alloc.free(f.url);
        }
        self.items.deinit(self.alloc);
        self.buf.deinit(self.alloc);
    }

    pub fn count(self: *const Frames) usize {
        return self.items.items.len;
    }

    /// 扫父文档里所有 `<iframe>`：带 `src`、还没挂过、预算没满的，建子文档。
    /// 返回这次新挂上的数量。可以在每次 render 之后调，重复调也不会重复挂。
    pub fn scan(self: *Frames, parent_doc: *anyopaque) usize {
        var added: usize = 0;
        var idx: usize = 0;
        while (idx < self.cap.max_scan) : (idx += 1) {
            const node = zf.fun_node_find(parent_doc, 0, "iframe", @intCast(idx));
            if (node == 0) break;
            if (self.has(node)) continue;
            if (self.items.items.len >= self.cap.max_frames) {
                self.stats.skipped += 1;
                continue;
            }
            var url_buf: [512]u8 = undefined;
            const n = zf.fun_node_get_attr(parent_doc, node, "src", &url_buf, @intCast(url_buf.len));
            if (n <= 0) {
                self.stats.skipped += 1;
                continue;
            }
            const url = url_buf[0..@intCast(n)];

            const fn_source = self.source orelse {
                self.stats.skipped += 1;
                continue;
            };
            self.buf.clearRetainingCapacity();
            if (!fn_source(self.source_ctx, url, &self.buf)) {
                self.stats.skipped += 1;
                continue;
            }
            if (self.buf.items.len > self.cap.max_html_bytes) {
                self.stats.skipped += 1;
                continue;
            }

            const box = self.boxOf(parent_doc, node);
            if (box[2] <= 0) {
                self.stats.skipped += 1;
                continue;
            }
            const sub = zf.fun_doc_create(self.canvas, self.buf.items.ptr, @intCast(self.buf.items.len)) orelse {
                self.stats.skipped += 1;
                continue;
            };
            const w = std.math.clamp(box[2], self.cap.min_w, self.cap.max_w);
            zf.fun_doc_set_viewport(sub, w, @max(1, box[3]));
            _ = zf.fun_doc_render(sub, w);

            const url_copy = self.alloc.dupe(u8, url) catch {
                zf.fun_doc_destroy(sub);
                self.stats.skipped += 1;
                continue;
            };
            const fr = Frame{ .node = node, .url = url_copy, .doc = sub, .laid_w = w, .renders = 1, .box = box };
            self.items.append(self.alloc, fr) catch {
                zf.fun_doc_destroy(sub);
                self.alloc.free(url_copy);
                self.stats.skipped += 1;
                continue;
            };
            self.stats.frames += 1;
            self.stats.renders += 1;
            added += 1;
        }
        return added;
    }

    fn has(self: *const Frames, node: zf.fun_node) bool {
        for (self.items.items) |f| {
            if (f.node == node) return true;
        }
        return false;
    }

    /// 窗口改宽 / 滚动之后：按当前盒子重排需要的子文档。返回重排了几个。
    pub fn relayout(self: *Frames, parent_doc: *anyopaque) usize {
        var done: usize = 0;
        for (self.items.items) |*f| {
            const box = self.boxOf(parent_doc, f.node);
            f.box = box;
            if (box[2] <= 0) continue;
            const w = std.math.clamp(box[2], self.cap.min_w, self.cap.max_w);
            if (w == f.laid_w) continue;
            zf.fun_doc_set_viewport(f.doc, w, @max(1, box[3]));
            _ = zf.fun_doc_render(f.doc, w);
            f.laid_w = w;
            f.renders += 1;
            self.stats.renders += 1;
            done += 1;
        }
        return done;
    }

    /// 把子文档画进父页面这一帧。必须在父文档 `fun_doc_draw` **之后**调。
    ///
    /// `content_top` / `scroll_y` 与 Page 的口径一致：屏幕 y = 文档 y + content_top - scroll_y。
    /// `page_clip` 是内容区（画布坐标），再与 iframe 盒子求交，所以子文档既画不出 iframe，
    /// 也画不出内容区。
    pub fn draw(self: *Frames, parent_doc: *anyopaque, content_top: i32, scroll_y: i32, page_clip: zf.fun_rect) Stats {
        var out = self.stats;
        for (self.items.items) |*f| {
            f.painted = false;
            const box = self.boxOf(parent_doc, f.node);
            f.box = box;
            if (box[2] <= 0 or box[3] <= 0) continue;

            const sy = box[1] + content_top - scroll_y;
            var clip = zf.fun_rect{
                .x = box[0],
                .y = sy,
                .w = box[2],
                .h = box[3],
            };
            // 与内容区求交（整数，右/下都是开区间）
            const x0 = @max(clip.x, page_clip.x);
            const y0 = @max(clip.y, page_clip.y);
            const x1 = @min(clip.x + clip.w, page_clip.x + page_clip.w);
            const y1 = @min(clip.y + clip.h, page_clip.y + page_clip.h);
            if (x1 <= x0 or y1 <= y0) {
                out.culled += 1;
                continue;
            }
            clip = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };

            if (self.clip_sink) |sink| sink(self.clip_ctx, clip);
            const t0 = gfx.nowNs();
            zf.fun_doc_draw(f.doc, box[0], sy, &clip);
            out.draw_ns += gfx.nowNs() - t0;
            if (self.clip_sink) |sink| sink(self.clip_ctx, null);
            out.draws += 1;
            f.painted = true;
        }
        self.stats = out;
        return out;
    }

    /// 命中测试：屏幕坐标点在哪个子文档里。返回子文档 doc + 子文档内的文档坐标；
    /// 不在任何子文档里返回 null。父页面自己的 `fun_doc_hit_test` 不认 iframe 内部。
    pub const Hit = struct {
        doc: *anyopaque,
        /// 子文档内的坐标（文档坐标，已减掉 iframe 原点与滚动）
        x: i32,
        y: i32,
    };

    pub fn hitTest(self: *const Frames, parent_doc: *anyopaque, content_top: i32, scroll_y: i32, px: i32, py: i32) ?Hit {
        for (self.items.items) |f| {
            const box = self.boxOf(parent_doc, f.node);
            if (box[2] <= 0) continue;
            const sy = box[1] + content_top - scroll_y;
            if (px < box[0] or py < sy or px >= box[0] + box[2] or py >= sy + box[3]) continue;
            return .{ .doc = f.doc, .x = px - box[0], .y = py - sy };
        }
        return null;
    }

    /// 父文档里 iframe 的盒子（文档坐标）。`fun_node_placement` 已经含了 content_top 之外的一切，
    /// 屏幕 y 的换算留给 `draw` / `hitTest` 自己加（它们本来就要那个偏移）。
    fn boxOf(self: *const Frames, parent_doc: *anyopaque, node: zf.fun_node) [4]i32 {
        _ = self;
        var box: [4]i32 = .{ 0, 0, 0, 0 };
        if (zf.fun_node_placement(parent_doc, node, @ptrCast(&box[0])) == 0) return .{ 0, 0, 0, 0 };
        return box;
    }
};
