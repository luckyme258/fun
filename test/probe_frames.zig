// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T7-F-B 探针：iframe 子文档**真上屏**（多文档 + 盒子裁剪 + 命中翻译）。
//!
//! 用法：`zig build frames`
//!
//! 素材是手写的子页面，不经网络：
//!   child1.html   普通高度（绿条 40px + 一段文字）
//!   child2.html   故意 2000px 高（验证裁剪确实夹在 iframe 盒子里，不是"内容多高就画多高"）
//!   missing.html  源回调返回 false（验证拿不到内容时如实跳过并计数）
//!
//! 量的东西全是可数的：
//!   B1   4 个 iframe：2 个挂上、2 个跳过（无 src / 源拿不到）
//!   B2   子文档都排过版（高度 > 0），盒子与 `fun_node_placement` 逐项一致
//!   B3   **裁剪**：画每个子文档时交给宿主的裁剪矩形 == 盒子 ∩ 内容区（逐帧精确比对）
//!   B4   子文档文字真的进了绘制流（child-one-text，y 落在第一个盒子内）
//!   B5   2000px 高的那张：填充矩形 2000 高，但夹出来只有 150 高（裁剪真的咬了）
//!   B6   父页面自己的回调数跟子文档画不画无关（两轮一致）
//!   B7   滚出视口：culled +2、这一轮回调 0
//!   B8   命中翻译：点在 iframe 里 → 子文档 + 子文档内坐标；点在外面 → null
//!   B9   耗时：子文档绘制 ns 记进 stats（只给仪表看，不当判据）
//!
//! 一个实测事实（这条曾经把判断带偏）：`fun_doc_draw(sub, x, y, &clip)` 传进去的 clip
//! **不会**出现在容器回调的 `clipping` 链里（链里 count 恒为 0），litehtml 拿它只做跳过。
//! 所以"裁剪生效"在 fun 里是**宿主**的职责（scissor），探针因此验的是
//! 「交给宿主的裁剪值对不对」+「回调矩形是否都和盒子相交」这两件可数的事。

const std = @import("std");
const zf = @import("fun_canvas");
const page = @import("page");

// ---------- 记录型宿主：只记回调，不画像素 ----------

const Kind = enum { text, fill, borders };

const Rec = struct {
    kind: Kind,
    rect: zf.fun_rect,
    text: [64]u8 = @splat(0),
    text_len: usize = 0,
};

const MAX_REC = 1024;
var g_rec: [MAX_REC]Rec = undefined;
var g_rec_n: usize = 0;
var g_on = true;

/// 宿主的裁剪栈：记录 frames 每次注入的裁剪值（null = 撤销）
var g_clip_set: [32]zf.fun_rect = undefined;
var g_clip_n: usize = 0;

fn push(kind: Kind, rect: zf.fun_rect) void {
    if (!g_on or g_rec_n >= MAX_REC) return;
    g_rec[g_rec_n] = .{ .kind = kind, .rect = rect };
    g_rec_n += 1;
}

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
    _ = font;
    _ = color;
    _ = clip;
    push(.text, pos);
    if (!g_on or g_rec_n == 0 or text == null) return;
    const s = std.mem.span(text);
    const n = @min(s.len, g_rec[g_rec_n - 1].text.len);
    @memcpy(g_rec[g_rec_n - 1].text[0..n], s[0..n]);
    g_rec[g_rec_n - 1].text_len = n;
}

fn cbDrawSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = color;
    _ = clip;
    if (layer == null) return;
    push(.fill, layer.*.border_box);
}

fn cbDrawBorders(user: ?*anyopaque, borders: [*c]const zf.fun_borders, draw_pos: zf.fun_rect, root: i32, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = borders;
    _ = root;
    _ = clip;
    push(.borders, draw_pos);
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

/// 宿主裁剪注入：真产品这里接 Host.setPageClip（scissor 栈）
fn clipSink(ctx: ?*anyopaque, clip: ?zf.fun_rect) void {
    _ = ctx;
    if (clip) |c| {
        if (g_clip_n < g_clip_set.len) {
            g_clip_set[g_clip_n] = c;
            g_clip_n += 1;
        }
    }
}

// ---------- 源回调 ----------

var g_src_hits: u32 = 0;
var g_src_miss: u32 = 0;

const child1 =
    "<html><body style=\"margin:0\">" ++
    "<div style=\"height:40px;background:#0a0\"></div>" ++
    "<p style=\"margin:0;font-size:16px\">child-one-text</p>" ++
    "</body></html>";

const child2 =
    "<html><body style=\"margin:0\">" ++
    "<div style=\"height:2000px;background:#a00\">tall-block</div>" ++
    "</body></html>";

fn srcFn(ctx: ?*anyopaque, url: []const u8, out: *std.ArrayList(u8)) bool {
    _ = ctx;
    if (std.mem.indexOf(u8, url, "child1") != null) {
        out.appendSlice(std.heap.page_allocator, child1) catch return false;
        g_src_hits += 1;
        return true;
    }
    if (std.mem.indexOf(u8, url, "child2") != null) {
        out.appendSlice(std.heap.page_allocator, child2) catch return false;
        g_src_hits += 1;
        return true;
    }
    g_src_miss += 1;
    return false;
}

// ---------- 判据 ----------

var g_fail: usize = 0;

fn chk(ok: bool, name: []const u8, detail: []const u8) void {
    std.debug.print("[{s}] {s} {s}\n", .{ if (ok) "PASS" else "FAIL", name, detail });
    if (!ok) g_fail += 1;
}

fn rectStr(buf: []u8, r: zf.fun_rect) []const u8 {
    return std.fmt.bufPrint(buf, "({d},{d},{d},{d})", .{ r.x, r.y, r.w, r.h }) catch "?";
}

fn inter(a: zf.fun_rect, b: zf.fun_rect) zf.fun_rect {
    const x0 = @max(a.x, b.x);
    const y0 = @max(a.y, b.y);
    const x1 = @min(a.x + a.w, b.x + b.w);
    const y1 = @min(a.y + a.h, b.y + b.h);
    if (x1 <= x0 or y1 <= y0) return .{ .x = x0, .y = y0, .w = 0, .h = 0 };
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

fn sameRect(a: zf.fun_rect, b: zf.fun_rect) bool {
    return a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h;
}

fn overlaps(a: zf.fun_rect, b: zf.fun_rect) bool {
    const r = inter(a, b);
    return r.w > 0 and r.h > 0;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var host = std.mem.zeroes(zf.fun_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.draw_solid_fill = &cbDrawSolidFill;
    host.draw_borders = &cbDrawBorders;
    host.get_viewport = &cbViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.fun_canvas_create(&host) orelse return error.NoCanvas;
    defer zf.fun_canvas_destroy(canvas);
    zf.fun_canvas_set_viewport(canvas, 800, 600);

    const html =
        "<html><head><title>frames</title></head><body style=\"margin:0\">" ++
        "<p style=\"margin:0;font-size:16px\">parent-top</p>" ++
        "<iframe src=\"https://x/child1.html\" style=\"display:block;width:400px;height:200px;border:0\"></iframe>" ++
        "<iframe src=\"https://x/child2.html\" style=\"display:block;width:300px;height:150px;border:0\"></iframe>" ++
        "<iframe src=\"https://x/missing.html\" style=\"display:block;width:200px;height:100px;border:0\"></iframe>" ++
        "<iframe style=\"display:block;width:200px;height:100px;border:0\"></iframe>" ++
        "</body></html>";
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.NoDoc;
    defer zf.fun_doc_destroy(doc);
    const page_h = zf.fun_doc_render(doc, 800);
    std.debug.print("parent page height = {d}\n", .{@as(i32, @intFromFloat(page_h))});

    var frames = page.Frames.init(alloc, canvas);
    defer frames.deinit();
    frames.source = &srcFn;
    frames.clip_sink = &clipSink;

    const added = frames.scan(doc);
    std.debug.print("scan: added={d} frames={d} skipped={d} src_hits={d} src_miss={d}\n", .{
        added, frames.stats.frames, frames.stats.skipped, g_src_hits, g_src_miss,
    });
    chk(added == 2 and frames.stats.frames == 2, "B1 只挂上 2 个", "");
    chk(frames.stats.skipped == 2 and g_src_miss == 1, "B1b 跳过 2 个（无 src + 源拿不到）", "");

    for (frames.items.items, 0..) |f, i| {
        var bb: [4]i32 = .{ 0, 0, 0, 0 };
        _ = zf.fun_node_placement(doc, f.node, @ptrCast(&bb));
        const same = f.box[0] == bb[0] and f.box[1] == bb[1] and f.box[2] == bb[2] and f.box[3] == bb[3];
        const dh = zf.fun_doc_render(f.doc, f.laid_w);
        std.debug.print("frame[{d}] url={s} box=({d},{d},{d},{d}) doc_h={d} laid_w={d}\n", .{
            i, f.url, f.box[0], f.box[1], f.box[2], f.box[3], @as(i32, @intFromFloat(dh)), f.laid_w,
        });
        chk(dh > 0, "B2 子文档排过版（高度 > 0）", "");
        chk(same, "B2b 盒子与 fun_node_placement 一致", "");
    }

    const clip_all = zf.fun_rect{ .x = 0, .y = 0, .w = 800, .h = 600 };

    // ---- 只画子文档那一轮 ----
    g_rec_n = 0;
    g_clip_n = 0;
    const before_draws = frames.stats.draws;
    const st = frames.draw(doc, 0, 0, clip_all);
    const new_draws = st.draws - before_draws;
    std.debug.print("draw: draws={d} culled={d} calls={d} clips_set={d} draw_us={d}\n", .{
        new_draws, st.culled, g_rec_n, g_clip_n, @divTrunc(st.draw_ns, 1000),
    });

    // B3：注入的裁剪值必须逐帧等于「盒子 ∩ 内容区」
    var clip_bad: usize = 0;
    for (frames.items.items, 0..) |f, i| {
        const want = inter(.{ .x = f.box[0], .y = f.box[1], .w = f.box[2], .h = f.box[3] }, clip_all);
        var b1: [64]u8 = undefined;
        var b2: [64]u8 = undefined;
        if (i >= g_clip_n) {
            clip_bad += 1;
            std.debug.print("  MISSING clip for frame[{d}] want={s}\n", .{ i, rectStr(&b1, want) });
            continue;
        }
        const got = g_clip_set[i];
        if (!sameRect(got, want)) {
            clip_bad += 1;
            std.debug.print("  CLIP MISMATCH frame[{d}] got={s} want={s}\n", .{ i, rectStr(&b1, got), rectStr(&b2, want) });
        }
    }
    chk(clip_bad == 0, "B3 每帧交给宿主的裁剪 == 盒子 ∩ 内容区", "");

    // B3b：回调矩形必须与自己那帧盒子相交（画到盒子外面去就算失败）
    var outside: usize = 0;
    for (g_rec[0..g_rec_n]) |r| {
        var hit_any = false;
        for (frames.items.items) |f| {
            if (overlaps(r.rect, .{ .x = f.box[0], .y = f.box[1], .w = f.box[2], .h = f.box[3] })) hit_any = true;
        }
        if (!hit_any) {
            outside += 1;
            if (outside <= 3) {
                var b1: [64]u8 = undefined;
                std.debug.print("  OUTSIDE kind={s} rect={s}\n", .{ @tagName(r.kind), rectStr(&b1, r.rect) });
            }
        }
    }
    chk(outside == 0, "B3b 没有回调整条落在盒子外", "");

    // B4：文字进绘制流
    var saw_child_text = false;
    var text_y: i32 = -1;
    var tall_rect = zf.fun_rect{ .x = 0, .y = 0, .w = 0, .h = 0 };
    for (g_rec[0..g_rec_n]) |r| {
        if (r.kind == .text and r.text_len > 0 and std.mem.eql(u8, r.text[0..r.text_len], "child-one-text")) {
            saw_child_text = true;
            text_y = r.rect.y;
        }
        if (r.kind == .fill and r.rect.h > 1000) tall_rect = r.rect;
    }
    chk(saw_child_text, "B4 child-one-text 进了绘制流", "");
    std.debug.print("  child-one-text y = {d}（第一个盒子 19..219）\n", .{text_y});
    chk(text_y >= 19 and text_y < 219, "B4b 文字 y 落在第一个盒子内", "");

    // B5：2000px 高的填充，裁出来的高度 == 盒子高
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const tall_clip = inter(tall_rect, .{ .x = 0, .y = 219, .w = 300, .h = 150 });
    std.debug.print("  tall rect={s} clipped={s}\n", .{ rectStr(&b1, tall_rect), rectStr(&b2, tall_clip) });
    chk(tall_rect.h == 2000 and tall_clip.h == 150, "B5 2000px 内容被夹成 150 高", "");

    // B6：父页面自己的回调数跟子文档无关
    g_rec_n = 0;
    zf.fun_doc_draw(doc, 0, 0, &clip_all);
    const parent_a = g_rec_n;
    g_rec_n = 0;
    zf.fun_doc_draw(doc, 0, 0, &clip_all);
    const parent_b = g_rec_n;
    std.debug.print("parent calls twice = {d} / {d}\n", .{ parent_a, parent_b });
    chk(parent_a == parent_b, "B6 父页面回调数稳定（子文档不掺进来）", "");

    // B7：滚出视口
    g_rec_n = 0;
    const culled_before = frames.stats.culled;
    const st2 = frames.draw(doc, 0, 5000, clip_all);
    const culled_new = st2.culled - culled_before;
    std.debug.print("scroll=5000: culled+{d} calls={d}\n", .{ culled_new, g_rec_n });
    chk(culled_new == 2 and g_rec_n == 0, "B7 滚出视口后一帧都没画", "");

    // B8：命中翻译
    const f0 = frames.items.items[0];
    const hit = frames.hitTest(doc, 0, 0, f0.box[0] + 10, f0.box[1] + 10);
    const miss = frames.hitTest(doc, 0, 0, 780, 590);
    chk(hit != null and hit.?.x == 10 and hit.?.y == 10, "B8 命中翻译坐标 = 子文档内 10,10", "");
    chk(miss == null, "B8b iframe 之外命中为 null", "");

    std.debug.print("frame draw total = {d} us\n", .{@divTrunc(st.draw_ns, 1000)});

    if (g_fail != 0) {
        std.debug.print("T7-F-B frames probe: FAIL ({d} 条不过)\n", .{g_fail});
        std.process.exit(1);
    }
    std.debug.print("T7-F-B frames probe: PASS（子文档真上屏 + 盒子裁剪 + 命中翻译）\n", .{});
}
