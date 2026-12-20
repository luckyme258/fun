// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T3 探针：D3D11 离屏渲染 → 读回 → 像素对账 → 存 BMP。
//!
//! 验收逻辑（数字说话，不靠眼睛）：
//!   1. 建 1024×768 渲染目标（硬件优先，失败退 WARP），把驱动类型 / 特性级别打出来；
//!   2. 清屏成背景色 A；
//!   3. 画一个矩形，色 B，坐标 (100,80)-(400,300)；
//!   4. 读回 CPU，取 6 个探针点，逐点比对期望值；
//!   5. 存 BMP 供肉眼复核。
//!
//! 任何一步的 HRESULT / 期望值 / 实际值都打出来，失败时能直接定位到哪一环。

const std = @import("std");
const offscreen = @import("gfx");

const W: u32 = 1024;
const H: u32 = 768;

const bg = offscreen.Color{ .r = 0x20, .g = 0x20, .b = 0x28 };
const fg = offscreen.Color{ .r = 0xE0, .g = 0x60, .b = 0x30 };

const rect_x: f32 = 100;
const rect_y: f32 = 80;
const rect_w: f32 = 300;
const rect_h: f32 = 220;

fn hex(c: [4]u8) [7]u8 {
    const digits = "0123456789ABCDEF";
    return .{
        digits[(c[0] >> 4) & 0xF], digits[c[0] & 0xF],
        digits[(c[1] >> 4) & 0xF], digits[c[1] & 0xF],
        digits[(c[2] >> 4) & 0xF], digits[c[2] & 0xF],
        '#',
    };
}

pub fn main() !void {
    // 0.17.1 起 std.heap.GeneralPurposeAllocator 已移除；探针只用临时缓冲，page_allocator 足够
    const alloc = std.heap.page_allocator;

    std.debug.print("=== fun T3 探针（D3D11 离屏）===\n", .{});

    var r = offscreen.Renderer.init(W, H) catch |e| {
        std.debug.print("FATAL: 渲染器初始化失败: {s}\n", .{@errorName(e)});
        return e;
    };
    defer r.deinit();

    std.debug.print("driver = {s}（{d}），feature_level = 0x{X:0>4}\n", .{
        if (r.driver_type == 1) "HARDWARE" else "WARP",
        r.driver_type,
        r.feature_level,
    });

    r.clear(bg);
    r.fillRect(rect_x, rect_y, rect_w, rect_h, fg);

    const buf = try r.readback(alloc);
    defer alloc.free(buf);

    if (buf.len != @as(usize, W) * @as(usize, H) * 4) {
        std.debug.print("FATAL: 读回长度不对，得到 {d}，期望 {d}\n", .{ buf.len, W * H * 4 });
        return error.BadReadbackSize;
    }

    // 探针点：矩形内 2 个、矩形外 3 个、四角 1 个
    const Probe = struct {
        name: []const u8,
        x: u32,
        y: u32,
        want: offscreen.Color,
    };
    const probes = [_]Probe{
        .{ .name = "矩形中心", .x = 250, .y = 190, .want = fg },
        .{ .name = "矩形左上角内一格", .x = 101, .y = 81, .want = fg },
        .{ .name = "矩形右边界外", .x = 401, .y = 190, .want = bg },
        .{ .name = "矩形下边界外", .x = 250, .y = 301, .want = bg },
        .{ .name = "矩形上方界外", .x = 250, .y = 79, .want = bg },
        .{ .name = "画布右下角", .x = W - 1, .y = H - 1, .want = bg },
    };

    var fail: u32 = 0;
    for (probes) |p| {
        const got = offscreen.pixelAt(buf, W, p.x, p.y);
        const ok = got[0] == p.want.r and got[1] == p.want.g and got[2] == p.want.b;
        std.debug.print("  [{s}] ({d},{d}) 期望 #{X:0>2}{X:0>2}{X:0>2} 实得 #{X:0>2}{X:0>2}{X:0>2} {s}\n", .{
            p.name,
            p.x,
            p.y,
            p.want.r,
            p.want.g,
            p.want.b,
            got[0],
            got[1],
            got[2],
            if (ok) "OK" else "MISMATCH",
        });
        if (!ok) fail += 1;
    }

    // 存 BMP 供肉眼复核
    offscreen.saveBmp("zig-out\\t3_offscreen.bmp", buf, W, H, alloc) catch |e| {
        std.debug.print("WARN: BMP 写盘失败: {s}\n", .{@errorName(e)});
    };

    _ = hex; // 备用
    std.debug.print("---\n", .{});
    if (fail == 0) {
        std.debug.print("RESULT: OK（{d} 个探针全部命中，{d}x{d}）\n", .{ probes.len, W, H });
    } else {
        std.debug.print("RESULT: FAIL（{d}/{d} 个探针不符）\n", .{ fail, probes.len });
        return error.PixelMismatch;
    }
}