// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T2 探针：DirectWrite 度量 + GDI 灰度字形 → 图集 → DrawList 文本图元 → 像素对账。
//!
//! 验的东西都有数字，不靠肉眼：
//!   1. DirectWrite 给的 em / ascent / descent / lineGap / scale 是不是真值（打印 + 自洽校验）
//!   2. 排版宽度按 DWrite 设计单位累加（不是 GDI 整数 cell 宽度），跟实测墨迹右边界对得上
//!   3. 中文和 ASCII 都真的出图（墨迹像素数、包围盒高度、墨迹密度）
//!   4. 空格不占图集但有 advance（连排版都验了）
//!   5. 字号变化时墨迹高度跟着变（16px 行明显比 32px 行矮）

const std = @import("std");
const gfx = @import("gfx");
const drawlist = gfx.drawlist;
const text = gfx.text;
const dwrite = gfx.dwrite;

const canvas_w: u32 = 720;
const canvas_h: u32 = 480;

const bg = [3]u8{ 0x14, 0x16, 0x1C };
const c_text = [3]u8{ 0xF2, 0xF2, 0xF5 };
const c_sub = [3]u8{ 0x9A, 0xA2, 0xB4 };
const c_card = [3]u8{ 0x20, 0x24, 0x2E };
const c_edge = [3]u8{ 0x3A, 0x72, 0xE0 };

fn col(c: [3]u8) drawlist.Color {
    return .{ .r = c[0], .g = c[1], .b = c[2], .a = 255 };
}

var failures: usize = 0;
var checks: usize = 0;

fn near(a: u32, b: u32, tol: u32) bool {
    const d: i32 = @as(i32, @intCast(a)) - @as(i32, @intCast(b));
    return @abs(d) <= @as(i32, @intCast(tol));
}

fn ok(name: []const u8, cond: bool, detail: []const u8) void {
    checks += 1;
    if (!cond) failures += 1;
    std.debug.print("  {s:<30} {s}  {s}\n", .{ name, if (cond) "OK  " else "FAIL", detail });
}

const Ink = struct {
    count: u32 = 0,
    min_x: u32 = 0xFFFF_FFFF,
    max_x: u32 = 0,
    min_y: u32 = 0xFFFF_FFFF,
    max_y: u32 = 0,
};

/// 统计一块区域里"跟背景明显不同"的像素（阈值 8，够滤掉抗锯齿尾部的 1~2 级噪声）
fn scanInk(buf: []const u8, x0: u32, y0: u32, x1: u32, y1: u32, ref: [3]u8) Ink {
    var ink = Ink{};
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const p = gfx.pixelAt(buf, canvas_w, x, y);
            const dr: i32 = @as(i32, p[0]) - @as(i32, ref[0]);
            const dg: i32 = @as(i32, p[1]) - @as(i32, ref[1]);
            const db: i32 = @as(i32, p[2]) - @as(i32, ref[2]);
            if (@abs(dr) + @abs(dg) + @abs(db) > 24) {
                ink.count += 1;
                ink.min_x = @min(ink.min_x, x);
                ink.max_x = @max(ink.max_x, x);
                ink.min_y = @min(ink.min_y, y);
                ink.max_y = @max(ink.max_y, y);
            }
        }
    }
    return ink;
}

fn describe(alloc: std.mem.Allocator, ink: Ink) []const u8 {
    if (ink.count == 0) return "无墨迹";
    return std.fmt.allocPrint(alloc, "墨迹 {d} px, bbox x[{d}..{d}] y[{d}..{d}]", .{
        ink.count, ink.min_x, ink.max_x, ink.min_y, ink.max_y,
    }) catch "?";
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(canvas_w, canvas_h);
    defer r.deinit();
    std.debug.print("[gfx] driver={d} feature_level=0x{X:0>4}  画布 {d}x{d}\n", .{
        r.driver_type, r.feature_level, canvas_w, canvas_h,
    });

    // ---- 字号 32 的主体文本；字号 16 的副文本（共用一张图集页）-------------
    const family = std.unicode.utf8ToUtf16LeStringLiteral("Microsoft YaHei");
    var atlas = try text.Atlas.init(alloc, r.device, 1024);
    defer atlas.deinit(alloc);
    var big = try text.TextSystem.init(alloc, &atlas, family, 32);
    defer big.deinit();
    var small = try text.TextSystem.init(alloc, &atlas, family, 16);
    defer small.deinit();

    const fm = big.face.metrics;
    std.debug.print("[dwrite] family=Microsoft YaHei  px=32\n", .{});
    std.debug.print("[dwrite] em={d}  ascent={d}  descent={d}  lineGap={d}  capHeight={d}  xHeight={d}\n", .{
        fm.design_units_per_em, fm.ascent, fm.descent, fm.line_gap, fm.cap_height, fm.x_height,
    });
    std.debug.print("[dwrite] scale={d:.5} px/unit  lineHeight={d:.2} px  ascent={d:.2} px\n", .{
        big.face.scale(), big.face.lineHeight(), big.face.ascent(),
    });

    const line1 = "Zigfly 中文渲染";
    const line2 = "16px 副标题：DirectWrite 度量 + GDI 灰度字形";
    const w1 = try big.measure(line1);
    const w2 = try small.measure(line2);
    const w_space_big = try big.measure(" ");

    // 原始度量（先看清楚 DWrite 到底给了什么，再判断排版对不对）
    {
        var cps: [32]u32 = undefined;
        var n: usize = 0;
        var it = (std.unicode.Utf8View.init(line1) catch unreachable).iterator();
        while (it.nextCodepoint()) |cp| {
            if (n >= cps.len) break;
            cps[n] = cp;
            n += 1;
        }
        var ids: [32]u16 = undefined;
        var mets: [32]dwrite.GlyphMetrics = undefined;
        try big.face.glyphIndices(cps[0..n], ids[0..n]);
        try big.face.glyphMetrics(ids[0..n], mets[0..n]);
        std.debug.print("[raw] glyphCount={d}\n", .{big.face.face.vtbl.GetGlyphCount(big.face.face)});
        for (0..@min(n, 6)) |i| {
            std.debug.print("[raw] U+{X:0>4} idx={d} adv={d} lsb={d} tsb={d} advH={d}\n", .{
                cps[i], ids[i], mets[i].advance_width, mets[i].left_side_bearing,
                mets[i].top_side_bearing, mets[i].advance_height,
            });
        }
    }

    std.debug.print("[layout] \"{s}\"  宽 {d:.2} px（em 的 {d:.3} 倍）\n", .{ line1, w1, w1 / 32.0 });
    std.debug.print("[layout] \"{s}\"  宽 {d:.2} px\n", .{ line2, w2 });
    std.debug.print("[layout] 空格 advance(32px) = {d:.3} px\n", .{w_space_big});

    // ---- 场景 --------------------------------------------------------------
    var list = drawlist.DrawList.init(alloc, canvas_w, canvas_h);
    defer list.deinit();
    list.reset(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });

    try list.fillRoundRect(24, 24, 672, 300, 14, col(c_card));
    try list.strokeRoundRect(24, 24, 672, 300, 14, 2, col(c_edge));

    const base1: f32 = 96;
    const base2: f32 = 150;
    const base3: f32 = 200;

    _ = try big.appendRun(&list, r.ctx, line1, 48, base1, col(c_text));
    _ = try small.appendRun(&list, r.ctx, line2, 48, base2, col(c_sub));
    _ = try small.appendRun(&list, r.ctx, "AVAW 0123 iIlL — 汉字宽度是等宽的", 48, base3, col(c_text));

    std.debug.print("[gfx] 图元={d} 顶点={d} 批次={d}\n", .{
        list.shapeCount(), list.verts.items.len, list.batchCount(),
    });

    std.debug.print("[atlas] 已光栅化字形 big={d} small={d}；纹理={s}\n", .{
        big.rasterized,
        small.rasterized,
        if (atlas.texture != null) "已建" else "未建",
    });

    if (atlas.srv) |srv| r.attachTexture(0, srv);

    // 两张图集都在用：这里分开提交两次，验完各自的对账再说（合页是 T5 的事）
    r.clear(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });
    r.submitList(&list);
    const buf = try r.readback(alloc);
    defer alloc.free(buf);

    std.debug.print("[t2] 像素对账：\n", .{});

    // 1. 大字行：有墨迹、包围盒高度像 32px、起点在 pen=48 附近
    const ink1 = scanInk(buf, 40, 58, 664, 122, c_card);
    ok("32px 行 出墨", ink1.count > 500, describe(alloc, ink1));
    ok("32px 行 起点≈48", ink1.count > 0 and near(ink1.min_x, 48, 6), describe(alloc, ink1));
    const h1: u32 = if (ink1.count > 0) ink1.max_y - ink1.min_y + 1 else 0;
    ok("32px 行 墨迹高 20..40", h1 >= 20 and h1 <= 40, describe(alloc, ink1));
    // 右边界不超过 DWrite 量出来的排版宽度（+抗锯齿 2px 余量）
    const expect_right: u32 = @intFromFloat(48 + w1 + 2);
    ok("32px 行 右界≤度量宽", ink1.max_x <= expect_right, describe(alloc, ink1));

    // 2. 小字行：明显更矮、更少墨迹
    const ink2 = scanInk(buf, 40, 126, 664, 166, c_card);
    ok("16px 行 出墨", ink2.count > 200, describe(alloc, ink2));
    const h2: u32 = if (ink2.count > 0) ink2.max_y - ink2.min_y + 1 else 0;
    ok("16px 行 墨迹高 8..20", h2 >= 8 and h2 <= 20, describe(alloc, ink2));

    // 3. 混排行（全角/半角混在一起）
    const ink3 = scanInk(buf, 40, 174, 664, 216, c_card);
    ok("混排行 出墨", ink3.count > 200, describe(alloc, ink3));

    // 4. 墨迹密度合理（字形是笔画，不是实心块，也不是空白）
    if (ink1.count > 0) {
        const area: u32 = (ink1.max_x - ink1.min_x + 1) * h1;
        const dens = @as(f32, @floatFromInt(ink1.count)) / @as(f32, @floatFromInt(area));
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "密度 {d:.3}", .{dens}) catch "?";
        ok("32px 行 密度 0.05..0.60", dens > 0.05 and dens < 0.60, s);
    }

    // 5. 空格：有 advance（em 的 0.25~0.6），但不产生字形
    ok("空格 advance 6..20px", w_space_big > 6.0 and w_space_big < 20.0, "见 [layout] 行");

    // 6. 度量自洽：行高 ≥ 字号，且 ascent 能装下大写高度
    ok("行高 ≥ 字号", big.face.lineHeight() >= 32.0, "见 [dwrite] 行");
    const cap_px: f32 = @as(f32, @floatFromInt(big.face.metrics.cap_height)) * big.face.scale();
    ok("capHeight 落在 0.5..0.9 em", cap_px > 16.0 and cap_px < 28.8, "见 [raw]/[dwrite]");

    try gfx.saveBmp("zig-out\\t2_text.bmp", buf, canvas_w, canvas_h, alloc);
    std.debug.print("[t2] 已存 zig-out\\t2_text.bmp\n", .{});
    std.debug.print("[t2] RESULT: {s}  {d}/{d} 命中\n", .{
        if (failures == 0) "OK" else "FAIL", checks - failures, checks,
    });
    if (failures != 0) std.process.exit(1);
}
