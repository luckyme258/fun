// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//!
//! 验的东西全有数字：
//!   1. 脏矩形合并：相交的并成一块、离得远的两块留着、越界裁进画布、块数超限退化整屏
//!   2. 裁剪区外一个像素都不碰：先刷一层哨兵色，带裁剪提交后来看，框外必须还是哨兵色
//!   3. 空脏区（w=0）一次 Draw 都不发，帧缓冲一个像素都不变
//!   4. 增量重绘 == 全量重绘：屏上已有旧画面，只补画变色的那张卡片，
//!      读回来跟「从头整帧重画新画面」**逐字节**相同
//!   5. 图片按路径去重：同一张取三次只解码一次、只占一张纹理
//!
//! 为什么敢用「逐字节相同」当判据：两次走的是同一条光栅化路径、同一个像素中心采样点，
//! 差别只在 scissor 范围。只要几何没被移动，结果就必须完全一致 —— 有任何一个字节不同，
//! 就说明裁剪把该画的东西也剪掉了（或者坐标换算错了）。

const std = @import("std");
const gfx = @import("gfx");
const drawlist = gfx.drawlist;
const image = gfx.image;
const damage = gfx.damage;

const canvas_w: u32 = 320;
const canvas_h: u32 = 240;

const bg = drawlist.Color{ .r = 0x10, .g = 0x10, .b = 0x14, .a = 255 };
const white = drawlist.Color{ .r = 255, .g = 255, .b = 255, .a = 255 };
const sentinel = drawlist.Color{ .r = 255, .g = 0, .b = 255, .a = 255 }; // #FF00FF，正常画面里绝不出现
const jpg_path = "test/fixtures/jpeg_quad.jpg";

/// 第 5 张卡片（col1,row1）的矩形，也就是要改色的那块
const card5 = damage.Rect{ .left = 84, .top = 68, .right = 148, .bottom = 116 };

var failures: usize = 0;
var checks: usize = 0;

fn ok(name: []const u8, cond: bool, detail: []const u8) void {
    checks += 1;
    if (!cond) failures += 1;
    std.debug.print("  {s:<34} {s}  {s}\n", .{ name, if (cond) "OK  " else "FAIL", detail });
}

const Px = [4]u8;

fn px(buf: []const u8, x: u32, y: u32) Px {
    const i = (@as(usize, y) * canvas_w + x) * 4;
    return .{ buf[i], buf[i + 1], buf[i + 2], buf[i + 3] };
}

fn isSentinel(p: Px) bool {
    return p[0] == sentinel.r and p[1] == sentinel.g and p[2] == sentinel.b;
}

/// 两个缓冲在给定位图矩形内是否逐字节相同
fn sameRegion(a: []const u8, b: []const u8, rx: i32, ry: i32, rw: i32, rh: i32) bool {
    const x0: u32 = @intCast(rx);
    const y0: u32 = @intCast(ry);
    const w: u32 = @intCast(rw);
    const h: u32 = @intCast(rh);
    var y = y0;
    while (y < y0 + h) : (y += 1) {
        const off = (@as(usize, y) * canvas_w + x0) * 4;
        const n = @as(usize, w) * 4;
        if (!std.mem.eql(u8, a[off..][0..n], b[off..][0..n])) return false;
    }
    return true;
}

/// 两块缓冲差异像素个数（报告里当数字看）
fn diffCount(a: []const u8, b: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < a.len) : (i += 4) {
        if (!std.mem.eql(u8, a[i..][0..4], b[i..][0..4])) n += 1;
    }
    return n;
}

/// 造场景：4x3 圆角卡片 + 一张图 + 一段被裁剪的横条。
/// `hi` 指定哪张卡片画成红色（改色的只有这一张）。
fn buildScene(list: *drawlist.DrawList, hi: usize) !void {
    list.reset(.{ .r = bg.r, .g = bg.g, .b = bg.b, .a = 255 });

    // 脏区重绘的第一笔：先把「这一层的底色」铺满，再画内容。
    // 不铺会怎样：圆角边缘的抗锯齿像素是半透明覆盖，增量画会盖在上一次画的同一个
    // 边缘上，颜色累加 —— 实测漏出 44 个像素跟整帧重画不一样。见 docs/T6 说明。
    try list.fillRect(0, 0, @floatFromInt(canvas_w), @floatFromInt(canvas_h), bg);

    var i: usize = 0;
    while (i < 12) : (i += 1) {
        const col: f32 = @floatFromInt(i % 4);
        const row: f32 = @floatFromInt(i / 4);
        const c = if (i == hi)
            drawlist.Color{ .r = 255, .g = 0, .b = 0, .a = 255 }
        else
            drawlist.Color{ .r = 0x3A, .g = 0x6E, .b = 0xA5, .a = 255 };
        try list.fillRoundRect(12 + col * 72, 12 + row * 56, 64, 48, 8, c);
    }

    // 裁剪栈里的一条：横条实际 200 宽，被裁到 120 宽。验 scissor ∩ damage 求交
    list.pushClip(.{ .x = 12, .y = 180, .w = 120, .h = 24 });
    defer list.popClip();
    try list.fillRect(12, 176, 200, 32, .{ .r = 0xF0, .g = 0xC0, .b = 0x40, .a = 255 });
}

// Zig 0.17 的 std.time 只剩常量（Timer/nanoTimestamp 都没了），计时直接问系统：
// QPC 是 Windows 上唯一稳定的高精度计数器，频率开机固定，用它算纳秒。
extern "kernel32" fn QueryPerformanceCounter(v: *i64) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceFrequency(v: *i64) callconv(.winapi) i32;

fn nowNs() i64 {
    var c: i64 = 0;
    var f: i64 = 0;
    _ = QueryPerformanceCounter(&c);
    _ = QueryPerformanceFrequency(&f);
    // c 可能已经很大（开机计数），c*1e9 会溢出 i64，所以走浮点
    return @intFromFloat(@as(f64, @floatFromInt(c)) * 1_000_000_000.0 / @as(f64, @floatFromInt(@max(f, 1))));
}

/// 性能对账用的场景：铺满画布的圆角卡片网格（纯形状，不走贴图，避免读盘干扰计时）。
/// 返回「第 k 张卡片」的脏矩形，增量那一路就拿它当脏区。
fn buildGrid(list: *drawlist.DrawList, w: u32, h: u32, card: f32, gap: f32, k: usize) damage.Rect {
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const cols: usize = @intFromFloat(@max(1, @floor((fw - gap) / (card + gap))));
    const rows: usize = @intFromFloat(@max(1, @floor((fh - gap) / (card + gap))));

    list.reset(.{ .r = bg.r, .g = bg.g, .b = bg.b, .a = 255 });
    // 增量那一路不清屏，靠这一笔把脏区铺成底色（整帧渲染时它等同于清屏）
    list.fillRect(0, 0, fw, fh, bg) catch {};

    var i: usize = 0;
    var hit = damage.Rect{ .left = 0, .top = 0, .right = 1, .bottom = 1 };
    while (i < cols * rows) : (i += 1) {
        const col: f32 = @floatFromInt(i % cols);
        const row: f32 = @floatFromInt(i / cols);
        const x = gap + col * (card + gap);
        const y = gap + row * (card + gap);
        list.fillRoundRect(x, y, card, card, card * 0.15, .{
            .r = @truncate(64 + (i * 37) % 160),
            .g = @truncate(64 + (i * 71) % 160),
            .b = @truncate(64 + (i * 113) % 160),
            .a = 255,
        }) catch {};
        if (i == k) hit = .{
            .left = @as(i32, @intFromFloat(x)),
            .top = @as(i32, @intFromFloat(y)),
            .right = @as(i32, @intFromFloat(@ceil(x + card))) + 1,
            .bottom = @as(i32, @intFromFloat(@ceil(y + card))) + 1,
        };
    }
    return hit;
}

/// 量一帧多少钱：N 帧连着跑，最后读回一次逼 GPU 把活干完，总时长 / N = 吞吐。
/// 两条路量的东西一样（同样的 list、同样的画布），差别只在「整帧提交」还是「只提交脏区」。
/// 这台机器抖得厉害（同一份代码两次能差 2 倍），所以跑 3 轮取最小值 —— 最小值才是最接近
/// 「没有被打断时这帧要多久」的那个数，平均值会被后台任务带跑。
fn benchSize(alloc: std.mem.Allocator, w: u32, h: u32, iters: usize, card: f32) !void {
    var r = try gfx.Renderer.init(w, h);
    defer r.deinit();

    var list = drawlist.DrawList.init(alloc, w, h);
    defer list.deinit();
    const patch = buildGrid(&list, w, h, card, 12, 5);

    const pixels_total: u64 = @as(u64, w) * @as(u64, h);
    const pixels_patch: u64 = @as(u64, @intCast(patch.width())) * @as(u64, @intCast(patch.height()));

    var full_ns: i64 = std.math.maxInt(i64);
    var incr_ns: i64 = std.math.maxInt(i64);
    var round: usize = 0;
    while (round < 3) : (round += 1) {
        const t0 = nowNs();
        var n: usize = 0;
        while (n < iters) : (n += 1) {
            r.clear(bg); // 全量：整屏清 + 整帧提交
            r.submitList(&list);
        }
        const sink = try r.readback(alloc); // 逼同步
        alloc.free(sink);
        full_ns = @min(full_ns, nowNs() - t0);

        const t1 = nowNs();
        n = 0;
        while (n < iters) : (n += 1) {
            // 增量：不清屏（底色那笔在图元里，带同一个 clip 只刷脏区），只提交脏区
            r.submitListClipped(&list, .{
                .x = @floatFromInt(patch.left),
                .y = @floatFromInt(patch.top),
                .w = @floatFromInt(patch.width()),
                .h = @floatFromInt(patch.height()),
            });
        }
        const sink2 = try r.readback(alloc);
        alloc.free(sink2);
        incr_ns = @min(incr_ns, nowNs() - t1);
    }

    const full_us = @as(f64, @floatFromInt(full_ns)) / @as(f64, @floatFromInt(iters)) / 1000.0;
    const incr_us = @as(f64, @floatFromInt(incr_ns)) / @as(f64, @floatFromInt(iters)) / 1000.0;

    std.debug.print("[perf] {d}x{d}  图元={d} 顶点={d} 批次={d}  脏区 {d}x{d} = {d:.2}% 像素\n", .{
        w, h, list.shapeCount(), list.verts.items.len, list.batchCount(),
        patch.width(), patch.height(),
        @as(f64, @floatFromInt(pixels_patch)) * 100.0 / @as(f64, @floatFromInt(pixels_total)),
    });
    std.debug.print("[perf] {d}x{d}  全量 {d:.1}us/帧   增量 {d:.1}us/帧   提速 {d:.2}x  ({d} 帧/轮)\n", .{
        w, h, full_us, incr_us, full_us / @max(incr_us, 0.001), iters,
    });
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(canvas_w, canvas_h);
    defer r.deinit();
    std.debug.print("[gfx] driver={d} feature_level=0x{X:0>4}  画布 {d}x{d}\n", .{
        r.driver_type, r.feature_level, canvas_w, canvas_h,
    });

    // ================= 1) Damage 结构（纯数字，不碰 GPU）=================
    std.debug.print("[t6] 脏矩形合并：\n", .{});
    {
        var d = damage.Damage.init(canvas_w, canvas_h);
        var tmp: [192]u8 = undefined;
        d.add(.{ .left = 10, .top = 10, .right = 50, .bottom = 50 });
        d.add(.{ .left = 40, .top = 40, .right = 80, .bottom = 80 }); // 相交 → 并
        const b = d.bounds();
        ok("相交两块并成 1 块", d.count() == 1 and b.left == 10 and b.right == 80 and b.bottom == 80, d.format(&tmp));

        d.add(.{ .left = 100, .top = 10, .right = 120, .bottom = 20 }); // 离得远 → 独立
        ok("远处新增 → 2 块", d.count() == 2, d.format(&tmp));

        d.add(.{ .left = 0, .top = 0, .right = 200, .bottom = 200 }); // 吞掉前两块
        const b2 = d.bounds();
        ok("大矩形吞掉全部 → 1 块", d.count() == 1 and b2.right == 200 and b2.bottom == 200, d.format(&tmp));
    }
    {
        var d = damage.Damage.init(canvas_w, canvas_h);
        var tmp: [96]u8 = undefined;
        d.add(.{ .left = -40, .top = -40, .right = 20, .bottom = 20 });
        const b = d.bounds();
        const s = std.fmt.bufPrint(&tmp, "→ [{d},{d}..{d},{d}]", .{ b.left, b.top, b.right, b.bottom }) catch "?";
        ok("越界矩形裁进画布", b.left == 0 and b.top == 0 and b.right == 20 and b.bottom == 20, s);

        var d2 = damage.Damage.init(canvas_w, canvas_h);
        var i: i32 = 0;
        while (i < 30) : (i += 1) d2.add(.{ .left = i * 8, .top = 0, .right = i * 8 + 2, .bottom = 2 });
        const s2 = std.fmt.bufPrint(&tmp, "30 块互不相交 → {s}", .{if (d2.full) "整屏" else "还有空洞"}) catch "?";
        ok("超过 8 块退化整屏", d2.full and d2.bounds().right == canvas_w, s2);

        var d3 = damage.Damage.init(canvas_w, canvas_h);
        d3.addF(10.4, 20.6, 30, 40); // 外扩取整：10.4→10、20.6→21、40.4→41、60.6→61
        const b3 = d3.bounds();
        const s3 = std.fmt.bufPrint(&tmp, "→ [{d},{d}..{d},{d}]", .{ b3.left, b3.top, b3.right, b3.bottom }) catch "?";
        ok("浮点脏区外扩取整", b3.left == 10 and b3.top == 20 and b3.right == 41 and b3.bottom == 61, s3);

        var d4 = damage.Damage.init(canvas_w, canvas_h);
        d4.addF(1000, 1000, 10, 10);
        ok("画布外脏区被丢弃", d4.isEmpty(), if (d4.isEmpty()) "空" else "没丢");
    }

    // ================= 2) 图片按路径去重 ==================================
    var cache = image.Cache.init(alloc, r.device);
    defer cache.deinit();
    const img = cache.get(jpg_path) catch |e| {
        std.debug.print("[t6] 解 {s} 失败：{s}\n", .{ jpg_path, @errorName(e) });
        std.process.exit(1);
    };
    _ = try cache.get(jpg_path);
    const again = try cache.get(jpg_path);
    std.debug.print("[img] {s} → {d}x{d}\n", .{ jpg_path, img.width, img.height });
    {
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "取 3 次 → 解码 {d} 次 / 缓存 {d} 张 / {d} 字节", .{
            cache.decodes, cache.count(), cache.decoded_bytes,
        }) catch "?";
        ok("同路径只解码 1 次", cache.decodes == 1 and cache.count() == 1, s);
        ok("命中缓存返回同一张纹理", again.srv == img.srv, "srv 指针相同");
    }
    r.attachTexture(1, img.srv);

    // ================= 3) 场景 v1 全量渲染 ================================
    var list = drawlist.DrawList.init(alloc, canvas_w, canvas_h);
    defer list.deinit();

    try buildScene(&list, 99); // 没有红卡
    list.setTexture(1);
    try list.drawImage(210, 20, 48, 48, .{ 0, 0 }, .{ 1, 1 }, white);

    std.debug.print("[t6] 场景 v1：图元={d} 顶点={d} 批次={d}\n", .{
        list.shapeCount(), list.verts.items.len, list.batchCount(),
    });

    r.clear(bg);
    r.submitList(&list);
    const full_v1 = try r.readback(alloc);
    defer alloc.free(full_v1);

    // ================= 4) 哨兵验证：框外一个像素都不许碰 =================
    var dmg = damage.Damage.init(canvas_w, canvas_h);
    dmg.add(card5);
    {
        var tmp: [192]u8 = undefined;
        ok("脏区 = 1 块", dmg.count() == 1, dmg.format(&tmp));
    }

    r.clear(sentinel);
    r.submitListClipped(&list, dmg.toDrawListRect());
    const sent = try r.readback(alloc);
    defer alloc.free(sent);

    {
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d}x{d} 区域内 0 字节差异", .{ card5.width(), card5.height() }) catch "?";
        ok("裁剪区内 == 全量渲染", sameRegion(sent, full_v1, card5.left, card5.top, card5.width(), card5.height()), s);
    }
    {
        var bad: usize = 0;
        var checked: usize = 0;
        var y: u32 = 0;
        while (y < canvas_h) : (y += 7) {
            var x: u32 = 0;
            while (x < canvas_w) : (x += 7) {
                const in_patch = x >= card5.left and x < card5.right and y >= card5.top and y < card5.bottom;
                if (!in_patch) {
                    checked += 1;
                    if (!isSentinel(px(sent, x, y))) bad += 1;
                }
            }
            y += 7;
        }
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "抽 {d} 点在框外，{d} 点被污染", .{ checked, bad }) catch "?";
        ok("裁剪区外保持哨兵色", bad == 0, s);
    }

    // ================= 5) 空脏区：一次 Draw 都不发 ========================
    {
        r.clear(sentinel);
        // 0 宽矩形走 Renderer 里「空区域直接 return」那条分支
        r.submitListClipped(&list, .{ .x = 10, .y = 10, .w = 0, .h = 40 });
        const e = try r.readback(alloc);
        defer alloc.free(e);
        var bad: usize = 0;
        var i: usize = 0;
        while (i < e.len) : (i += 4) {
            if (!std.mem.eql(u8, e[i..][0..4], &[_]u8{ sentinel.r, sentinel.g, sentinel.b, sentinel.a })) bad += 1;
        }
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "整帧 {d} 点，{d} 点被画", .{ canvas_w * canvas_h, bad }) catch "?";
        ok("空脏区整帧不画", bad == 0, s);
    }

    // ================= 6) 增量重绘 == 全量重绘（真实用例）==================
    // 场景 v2：第 5 张卡片变红，脏区就是那张卡片。两次读数：
    //   incremental：屏上先有 v1（整帧画），不清屏，只带脏区补画 v2
    //   full_v2    ：清屏，整帧画 v2
    // 两者必须逐字节相同 —— 这才是「增量重绘真的等价」。
    {
        // 屏上先有 v1
        try buildScene(&list, 99);
        list.setTexture(1);
        try list.drawImage(210, 20, 48, 48, .{ 0, 0 }, .{ 1, 1 }, white);
        r.clear(bg);
        r.submitList(&list);

        // 不清屏，只补 v2 的脏区
        try buildScene(&list, 5);
        list.setTexture(1);
        try list.drawImage(210, 20, 48, 48, .{ 0, 0 }, .{ 1, 1 }, white);
        r.submitListClipped(&list, dmg.toDrawListRect());
        const inc = try r.readback(alloc);
        defer alloc.free(inc);

        // 参照：清屏整帧画 v2
        try buildScene(&list, 5);
        list.setTexture(1);
        try list.drawImage(210, 20, 48, 48, .{ 0, 0 }, .{ 1, 1 }, white);
        r.clear(bg);
        r.submitList(&list);
        const full_v2 = try r.readback(alloc);
        defer alloc.free(full_v2);

        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d} 像素中有 {d} 个不同", .{ canvas_w * canvas_h, diffCount(inc, full_v2) }) catch "?";
        ok("增量重绘 == 全量重绘", diffCount(inc, full_v2) == 0, s);

        // 顺带证明这次补画真的改了东西：脏区内 v1 与 v2 必须不同（否则上面的相等是白给）
        const s2 = std.fmt.bufPrint(&tmp, "脏区内差异 {d} 像素", .{diffCount(full_v1, full_v2)}) catch "?";
        ok("同一块在 v1/v2 间确实变了", diffCount(full_v1, full_v2) > 0, s2);

        // 且变化全部落在脏区内：把脏区当掩码，外面不许有变化
        var outside_diff: usize = 0;
        var y: u32 = 0;
        while (y < canvas_h) : (y += 1) {
            var x: u32 = 0;
            while (x < canvas_w) : (x += 1) {
                const in_patch = x >= card5.left and x < card5.right and y >= card5.top and y < card5.bottom;
                if (!in_patch) {
                    const i = (@as(usize, y) * canvas_w + x) * 4;
                    if (!std.mem.eql(u8, full_v1[i..][0..4], full_v2[i..][0..4])) outside_diff += 1;
                }
            }
            y += 1;
        }
        const s3 = std.fmt.bufPrint(&tmp, "脏区外变化 {d} 像素", .{outside_diff}) catch "?";
        ok("变化全在脏区内", outside_diff == 0, s3);
    }

    // ================= 7) 性能：增量到底省了多少 ==========================
    // 判据是吞吐：N 帧连着跑、最后读回一次逼 GPU 干完，总时长 / N。
    // 两条路用同一张 list，唯一差别是「整屏清 + 整帧提交」还是「只提交脏区」。
    std.debug.print("[perf] 计时口径：{s}\n", .{"N 帧连跑 + 一次读回同步，取 总时长/N"});
    try benchSize(alloc, 320, 240, 400, 64);
    try benchSize(alloc, 1280, 720, 120, 96);
    try benchSize(alloc, 1920, 1080, 60, 120);

    try gfx.saveBmp("zig-out\\t6_damage.bmp", sent, canvas_w, canvas_h, alloc);
    std.debug.print("[t6] 已存 zig-out\\t6_damage.bmp（哨兵帧：只有一块被画过）\n", .{});
    std.debug.print("[t6] RESULT: {s}  {d}/{d} 命中\n", .{
        if (failures == 0) "OK" else "FAIL", checks - failures, checks,
    });
    if (failures != 0) std.process.exit(1);
}
