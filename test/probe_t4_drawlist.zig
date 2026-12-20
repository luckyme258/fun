// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T4 探针：DrawList → 一次提交 → 读回 → 逐点像素对账。
//!
//! 验的是「T4 新增的四件事」，每件都有能翻车的具体坐标，不靠肉眼：
//!   1. 圆角真的圆了（角上那点是背景，边中那点是实心）
//!   2. 边框是空心环带（中心透明、环上实心、内边界外一格就没了）
//!   3. 裁剪生效且是"求交"语义（外层裁一次、内层再裁一次，只有交集能看见）
//!   4. alpha 混合正确（半透明白盖在深底上 ≈ 136）
//! 另外顺带验抗锯齿：圆角上边界那一行应该是 50% 混合，而不是硬跳变。

const std = @import("std");
const gfx = @import("gfx");
const drawlist = gfx.drawlist;

const canvas_w: u32 = 640;
const canvas_h: u32 = 480;

// ---- 颜色（探针自己定，别去引用渲染层的）---------------------------------
const bg = [3]u8{ 0x10, 0x10, 0x14 };
const c_rect = [3]u8{ 0xE0, 0x60, 0x30 }; // 实心矩形
const c_round = [3]u8{ 0x30, 0xA0, 0xE0 }; // 圆角矩形
const c_border = [3]u8{ 0x50, 0xE0, 0x80 }; // 圆角边框
const c_clip = [3]u8{ 0xF0, 0xC0, 0x40 }; // 裁剪测试
const c_nest = [3]u8{ 0xB0, 0x60, 0xE0 }; // 嵌套裁剪
const c_alpha = [3]u8{ 0xFF, 0xFF, 0xFF }; // 半透明白

fn col(c: [3]u8) drawlist.Color {
    return .{ .r = c[0], .g = c[1], .b = c[2], .a = 255 };
}

// ---- 对账 ----------------------------------------------------------------
var failures: usize = 0;
var checks: usize = 0;

fn near(a: u8, b: u8, tol: u8) bool {
    const d: i32 = @as(i32, a) - @as(i32, b);
    return @abs(d) <= @as(i32, tol);
}

fn check(name: []const u8, buf: []const u8, x: u32, y: u32, want: [3]u8, tol: u8) void {
    checks += 1;
    const p = gfx.pixelAt(buf, canvas_w, x, y);
    const ok = near(p[0], want[0], tol) and near(p[1], want[1], tol) and near(p[2], want[2], tol);
    if (!ok) failures += 1;
    std.debug.print("  {s:<26} ({d:>3},{d:>3})  期望 #{X:0>2}{X:0>2}{X:0>2}  实得 #{X:0>2}{X:0>2}{X:0>2}  {s}\n", .{
        name, x, y,
        want[0], want[1], want[2],
        p[0],   p[1],   p[2],
        if (ok) "OK" else "FAIL",
    });
}

// ---- 场景 ----------------------------------------------------------------
fn buildScene(list: *drawlist.DrawList) !void {
    try list.fillRect(20, 20, 120, 80, col(c_rect));
    try list.fillRoundRect(180, 20, 120, 120, 28, col(c_round));
    try list.strokeRoundRect(340, 20, 120, 120, 28, 6, col(c_border));

    // 单层裁剪
    list.pushClipRect(20, 180, 120, 100);
    try list.fillRect(0, 160, 400, 400, col(c_clip));
    list.popClip();

    // 嵌套裁剪：两次 push 求交，只有交集可见
    list.pushClipRect(180, 180, 160, 120);
    list.pushClipRect(240, 220, 160, 120);
    try list.fillRect(180, 180, 160, 120, col(c_nest));
    list.popClip();
    list.popClip();

    // alpha 混合
    try list.fillRect(380, 340, 80, 80, .{ .r = c_alpha[0], .g = c_alpha[1], .b = c_alpha[2], .a = 128 });

    // 抗锯齿专用：左边界故意落在 500.25（不在像素边界上），
    // 第 500 列像素占 [500,501)，边界切在 1/4 处 → 覆盖率 0.75，能算出来慢慢比。
    try list.fillRect(500.25, 200, 30, 30, col(c_rect));
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(canvas_w, canvas_h);
    defer r.deinit();
    std.debug.print("[gfx] driver={d}  feature_level=0x{X:0>4}  画布 {d}x{d}\n", .{
        r.driver_type, r.feature_level, canvas_w, canvas_h,
    });

    var list = drawlist.DrawList.init(alloc, canvas_w, canvas_h);
    defer list.deinit();
    list.reset(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });
    try buildScene(&list);

    std.debug.print("[t4] 图元={d}  顶点={d}  批次={d}（裁剪切换各起一批）\n", .{
        list.shapeCount(), list.verts.items.len, list.batchCount(),
    });

    r.submit(&list);

    const buf = try r.readback(alloc);
    defer alloc.free(buf);

    std.debug.print("[t4] 像素对账：\n", .{});

    // 1. 实心矩形：边界内一格实心、边界外一格背景
    check("矩形 中心", buf, 80, 60, c_rect, 1);
    check("矩形 右下内一格", buf, 139, 99, c_rect, 1);
    check("矩形 右边界外", buf, 140, 60, bg, 1);

    // 2. 圆角矩形：角被切掉、边中实心
    check("圆角 上边中内一格", buf, 240, 21, c_round, 1);
    check("圆角 上边中(整数对齐)", buf, 240, 20, c_round, 1);
    check("圆角 左上角被切", buf, 182, 22, bg, 2);

    // 3. 圆角边框：环上实心、中心空心、内边界外一格就没
    check("边框 上边中(环上)", buf, 400, 22, c_border, 1);
    check("边框 中心(空心)", buf, 400, 80, bg, 1);
    check("边框 下环上", buf, 400, 135, c_border, 1);
    check("边框 下环内一格外", buf, 400, 133, bg, 2);

    // 4. 裁剪：里面实心，四个方向外面都是背景
    check("裁剪 内部", buf, 30, 190, c_clip, 1);
    check("裁剪 右外", buf, 150, 190, bg, 1);
    check("裁剪 上外", buf, 30, 170, bg, 1);
    check("裁剪 下外", buf, 30, 290, bg, 1);

    // 5. 嵌套裁剪：交集内可见，交集外（但仍然在外层内）不可见
    check("嵌套 交集内", buf, 250, 230, c_nest, 1);
    check("嵌套 交集外", buf, 200, 200, bg, 1);

    // 6. alpha 混合：255*0.502 + 16*0.498 ≈ 136
    check("混合 白50%", buf, 420, 380, .{ 136, 136, 137 }, 3);

    // 7. 抗锯齿：左边界落在 500.25，第 500 列像素覆盖 0.75（像素占 [500,501)）
    //    0.75*#E06030 + 0.25*#101014 = (0xAC, 0x4C, 0x29)
    check("抗锯齿 3/4 覆盖", buf, 500, 215, .{ 0xAC, 0x4C, 0x29 }, 4);
    check("抗锯齿 右边外侧", buf, 531, 215, bg, 2);

    try gfx.saveBmp("zig-out\\t4_drawlist.bmp", buf, canvas_w, canvas_h, alloc);
    std.debug.print("[t4] 已存 zig-out\\t4_drawlist.bmp\n", .{});

    std.debug.print("[t4] RESULT: {s}  {d}/{d} 命中\n", .{
        if (failures == 0) "OK" else "FAIL", checks - failures, checks,
    });
    if (failures != 0) std.process.exit(1);
}
