// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//!
//! 验的东西全有数字：
//!   1. WIC 真把文件解开了（尺寸、像素数、通道序 —— 红色象限取出来必须是 R 高 B 低）
//!   2. 1:1 贴图不偏不缩（四象限中心点采样值与源图一致）
//!   3. 半透明图按 straight-alpha 混合落地（alpha=128 的绿压在深底上，手算得出的那个数）
//!   4. 放大 4x 后象限中心仍然正确（双线性采样不乱串）
//!   5. JPEG（有损）在容差内
//!   6. `background-size` 的 cover/contain 几何是纯数字对账（不靠肉眼比比例）
//!   7. 换贴图真的切了批次（span 数 = 贴图切换次数），否则第二次 Draw 还用着上一张纹理

const std = @import("std");
const gfx = @import("gfx");
const drawlist = gfx.drawlist;
const image = gfx.image;

const canvas_w: u32 = 400;
const canvas_h: u32 = 300;

const bg = [3]u8{ 0x10, 0x10, 0x14 };
const c_white = drawlist.Color{ .r = 255, .g = 255, .b = 255, .a = 255 };

const png_path = "zig-out/t5_fixture.png";
const jpg_path = "test/fixtures/jpeg_quad.jpg";

var failures: usize = 0;
var checks: usize = 0;

fn ok(name: []const u8, cond: bool, detail: []const u8) void {
    checks += 1;
    if (!cond) failures += 1;
    std.debug.print("  {s:<34} {s}  {s}\n", .{ name, if (cond) "OK  " else "FAIL", detail });
}

const Px = [4]u8;

// ---- 夹具生成：自己写一个真 PNG（zlib 存储块，不压缩）---------------------
// 为什么不用工具生成：GDI+ 存这张 8x8 图时把「纯蓝」象限写成了全透明（A0），
// 图片编解码链路的怪癖不该混进探针。自己按 PNG 规范拼字节，像素值就是写死的，
// 顺便还把 WIC 的「真解码」也验了（不是读我们自己的内存格式）。
fn adler32(data: []const u8) u32 {
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |v| {
        a = (a + v) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

fn putU32(buf: []u8, v: u32) void {
    buf[0] = @truncate(v >> 24);
    buf[1] = @truncate(v >> 16);
    buf[2] = @truncate(v >> 8);
    buf[3] = @truncate(v);
}

fn writeChunk(out: []u8, pos: *usize, kind: []const u8, data: []const u8) void {
    putU32(out[pos.*..][0..4], @intCast(data.len));
    pos.* += 4;
    @memcpy(out[pos.*..][0..4], kind);
    pos.* += 4;
    @memcpy(out[pos.*..][0..data.len], data);
    pos.* += data.len;
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    putU32(out[pos.*..][0..4], crc.final());
    pos.* += 4;
}

/// 写 8x8 的 RGBA PNG：四象限红 / 半透明绿 / 蓝 / 白
fn writeQuadPng(path: []const u8) !void {
    const w: u32 = 8;
    const h: u32 = 8;
    var raw: [8 * (1 + 8 * 4)]u8 = undefined; // 每行 1 字节 filter + 8 像素 * 4
    @memset(&raw, 0);
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        const row_base: usize = @as(usize, y) * 33;
        raw[row_base] = 0; // filter = None
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            const top = y < 4;
            const left = x < 4;
            const p: Px = if (top and left)
                .{ 255, 0, 0, 255 } // 红
            else if (top and !left)
                .{ 0, 255, 0, 128 } // 半透明绿
            else if (!top and left)
                .{ 0, 0, 255, 255 } // 蓝
            else
                .{ 255, 255, 255, 255 }; // 白
            @memcpy(raw[row_base + 1 + @as(usize, x) * 4 ..][0..4], &p);
        }
    }

    // zlib 流：头 + 一个 stored 块 + adler32
    var z: [2 + 5 + raw.len + 4]u8 = undefined;
    z[0] = 0x78;
    z[1] = 0x01;
    z[2] = 0x01; // BFINAL=1, BTYPE=00 (stored)
    z[3] = @truncate(raw.len & 0xff);
    z[4] = @truncate((raw.len >> 8) & 0xff);
    z[5] = ~z[3];
    z[6] = ~z[4];
    @memcpy(z[7..][0..raw.len], &raw);
    putU32(z[7 + raw.len ..][0..4], adler32(&raw));

    var ihdr: [13]u8 = undefined;
    putU32(ihdr[0..4], w);
    putU32(ihdr[4..8], h);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type RGBA
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;

    var out: [8 + 25 + (12 + z.len) + 12]u8 = undefined;
    var pos: usize = 0;
    const sig = [8]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a };
    @memcpy(out[0..8], &sig);
    pos = 8;
    writeChunk(&out, &pos, "IHDR", &ihdr);
    writeChunk(&out, &pos, "IDAT", &z);
    writeChunk(&out, &pos, "IEND", "");

    try gfx.writeFile(path, out[0..pos]);
}
fn px(buf: []const u8, x: u32, y: u32) Px {
    return gfx.pixelAt(buf, canvas_w, x, y);
}

fn rgb(p: Px) [3]u8 {
    return .{ p[0], p[1], p[2] };
}

fn near(a: [3]u8, want: [3]u8, tol: i32) bool {
    const d0: i32 = @as(i32, a[0]) - @as(i32, want[0]);
    const d1: i32 = @as(i32, a[1]) - @as(i32, want[1]);
    const d2: i32 = @as(i32, a[2]) - @as(i32, want[2]);
    return @abs(d0) <= tol and @abs(d1) <= tol and @abs(d2) <= tol;
}

fn colorCheck(name: []const u8, buf: []const u8, x: u32, y: u32, want: [3]u8, tol: i32) void {
    var tmp: [96]u8 = undefined;
    const got = rgb(px(buf, x, y));
    const s = std.fmt.bufPrint(&tmp, "({d},{d}) 期望 #{X:0>2}{X:0>2}{X:0>2} 实得 #{X:0>2}{X:0>2}{X:0>2}", .{
        x, y, want[0], want[1], want[2], got[0], got[1], got[2],
    }) catch "?";
    ok(name, near(got, want, tol), s);
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(canvas_w, canvas_h);
    defer r.deinit();
    std.debug.print("[gfx] driver={d} feature_level=0x{X:0>4}  画布 {d}x{d}\n", .{
        r.driver_type, r.feature_level, canvas_w, canvas_h,
    });

    // ---- 1) 先造夹具再让 WIC 解（验的是真解码路径）----------------------
    try writeQuadPng(png_path);
    std.debug.print("[wic] 自建夹具 {s}（8x8 RGBA，四象限红/半透明绿/蓝/白）\n", .{png_path});

    var png = image.Image.loadFile(alloc, r.device, png_path) catch |e| {
        std.debug.print("[wic] 解 {s} 失败：{s}\n", .{ png_path, @errorName(e) });
        std.process.exit(1);
    };
    defer png.deinit();
    var jpg = image.Image.loadFile(alloc, r.device, jpg_path) catch |e| {
        std.debug.print("[wic] 解 {s} 失败：{s}\n", .{ jpg_path, @errorName(e) });
        std.process.exit(1);
    };
    defer jpg.deinit();
    std.debug.print("[wic] {s} → {d}x{d}，{s} → {d}x{d}\n", .{
        png_path, png.width, png.height, jpg_path, jpg.width, jpg.height,
    });
    {
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d}x{d} / {d}x{d}", .{ png.width, png.height, jpg.width, jpg.height }) catch "?";
        ok("PNG 解出 8x8、JPEG 解出 16x16", png.width == 8 and png.height == 8 and jpg.width == 16 and jpg.height == 16, s);
    }

    // ---- 2) 布图：1:1、4x 放大、JPEG 1:1、JPEG 按 contain 铺进 100x60 ----
    var list = drawlist.DrawList.init(alloc, canvas_w, canvas_h);
    defer list.deinit();
    list.reset(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });

    r.attachTexture(1, png.srv);
    r.attachTexture(2, jpg.srv);

    list.setTexture(1);
    try list.drawImage(20, 20, 8, 8, .{ 0, 0 }, .{ 1, 1 }, c_white); // 1:1
    try list.drawImage(60, 20, 32, 32, .{ 0, 0 }, .{ 1, 1 }, c_white); // 4x

    list.setTexture(2);
    try list.drawImage(20, 60, 16, 16, .{ 0, 0 }, .{ 1, 1 }, c_white); // 1:1

    const box = image.fitBox(jpg.width, jpg.height, 100, 60, .contain);
    std.debug.print("[fit] contain 16x16 → 100x60：x={d:.1} y={d:.1} w={d:.1} h={d:.1}\n", .{
        box.x, box.y, box.w, box.h,
    });
    try list.drawImage(140 + box.x, 60 + box.y, box.w, box.h, .{ 0, 0 }, .{ 1, 1 }, c_white);

    std.debug.print("[gfx] 图元={d} 顶点={d} 批次={d}\n", .{
        list.shapeCount(), list.verts.items.len, list.batchCount(),
    });
    {
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "批次 {d}", .{list.batchCount()}) catch "?";
        // PNG 两张连续 + JPEG 两张连续 → 只切一次纹理，2 个批次
        ok("换贴图切成 2 个批次", list.batchCount() == 2, s);
    }

    r.clear(.{ .r = bg[0], .g = bg[1], .b = bg[2], .a = 255 });
    r.submitList(&list);
    const buf = try r.readback(alloc);
    defer alloc.free(buf);

    std.debug.print("[t5] 像素对账：\n", .{});

    // ---- 3) PNG 1:1：四象限中心 ---------------------------------------
    // 左上 (22,22) 纯红 / 右上 (26,22) alpha=128 的绿压在 bg 上 / 左下 (22,26) 纯蓝 / 右下 (26,26) 纯白
    colorCheck("PNG 1:1 左上 纯红", buf, 22, 22, .{ 255, 0, 0 }, 3);
    colorCheck("PNG 1:1 左下 纯蓝", buf, 22, 26, .{ 0, 0, 255 }, 3);
    colorCheck("PNG 1:1 右下 纯白", buf, 26, 26, .{ 255, 255, 255 }, 3);
    // 手算：alpha=128 → a=128/255=0.502，src=纯绿(0,255,0)，dst=bg(16,16,20)
    //   out = a*src + (1-a)*dst = (7.97, 136.0, 9.96) → 取整 (8,136,10)
    colorCheck("PNG 1:1 右上 半透明绿", buf, 26, 22, .{ 8, 136, 10 }, 4);

    // ---- 4) PNG 4x：象限中心仍准（(66,26) 在左上象限内，(90,46) 在右下）----
    colorCheck("PNG 4x 左上 纯红", buf, 66, 26, .{ 255, 0, 0 }, 3);
    colorCheck("PNG 4x 右下 纯白", buf, 90, 46, .{ 255, 255, 255 }, 3);

    // ---- 5) JPEG 1:1（有损，容差 10）----------------------------------
    colorCheck("JPEG 1:1 左上", buf, 24, 64, .{ 200, 60, 30 }, 10);
    colorCheck("JPEG 1:1 右上", buf, 32, 64, .{ 30, 180, 90 }, 10);
    colorCheck("JPEG 1:1 左下", buf, 24, 72, .{ 40, 80, 220 }, 10);
    colorCheck("JPEG 1:1 右下", buf, 32, 72, .{ 240, 240, 240 }, 10);

    // ---- 6) background-size 几何（纯数字）-----------------------------
    {
        const cb = image.fitBox(200, 100, 300, 300, .cover);
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "cover 200x100→300x300：x={d:.1} y={d:.1} w={d:.1} h={d:.1}", .{
            cb.x, cb.y, cb.w, cb.h,
        }) catch "?";
        // 等比放大到盖满：scale = max(1.5, 3) = 3 → 600x300，居中 → x=-150
        ok("cover: 600x300 居中(-150,0)", cb.w == 600 and cb.h == 300 and cb.x == -150 and cb.y == 0, s);
    }
    {
        const cb = image.fitBox(200, 100, 300, 300, .contain);
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "contain 200x100→300x300：x={d:.1} y={d:.1} w={d:.1} h={d:.1}", .{
            cb.x, cb.y, cb.w, cb.h,
        }) catch "?";
        // 等比缩小到装进：scale = min(1.5,3) = 1.5 → 300x150，垂直居中 → y=75
        ok("contain: 300x150 居中(0,75)", cb.w == 300 and cb.h == 150 and cb.x == 0 and cb.y == 75, s);
    }
    {
        const cb = image.fitBox(200, 100, 300, 300, .stretch);
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "stretch → {d:.0}x{d:.0}", .{ cb.w, cb.h }) catch "?";
        ok("stretch: 铺满 300x300", cb.w == 300 and cb.h == 300 and cb.x == 0 and cb.y == 0, s);
    }

    // ---- 7) contain 真的按算出来的框贴（象限中心落在算好的位置）--------
    // 目标区域 (140,60) 100x60，contain 后图占 60x60、x 偏 20 → 图左上 (160,60)，每个象限 30x30
    colorCheck("contain 左上象限中心", buf, 175, 75, .{ 200, 60, 30 }, 10);
    colorCheck("contain 右下象限中心", buf, 205, 105, .{ 240, 240, 240 }, 10);

    try gfx.saveBmp("zig-out\\t5_image.bmp", buf, canvas_w, canvas_h, alloc);
    std.debug.print("[t5] 已存 zig-out\\t5_image.bmp\n", .{});
    std.debug.print("[t5] RESULT: {s}  {d}/{d} 命中\n", .{
        if (failures == 0) "OK" else "FAIL", checks - failures, checks,
    });
    if (failures != 0) std.process.exit(1);
}
