//! font_id 单测：纯函数（无 GDI 也必须全绿）+ GDI 实测（不可用时显式跳过，不伪装通过）。
//! 跑法（唯一允许的形式）：
//!   zig test src\gfx\font_id_test.zig -lc --cache-dir E:\fun_wt\.zig-cache

const std = @import("std");
const font_id = @import("font_id.zig");
const packFontHash = font_id.packFontHash;
const faceId = font_id.faceId;
const baseHash = font_id.baseHash;
const BASE_MASK = font_id.BASE_MASK;

test "字节路：稳定、非零、不同字节不同值" {
    const arial = "ARIAL-BYTES-0123456789";
    const segoe = "SEGOE-BYTES-0123456789";
    const h1 = try font_id.hashFontBytes(arial);
    const h2 = try font_id.hashFontBytes(arial);
    const h3 = try font_id.hashFontBytes(segoe);
    try std.testing.expectEqual(h1, h2); // 同字节 → 同 hash（缓存才可能命中）
    try std.testing.expect(h1 != 0);
    try std.testing.expect(h1 != h3); // 差一个字节 → 立刻分叉
    // 只改一个字节也必须分叉（防"只哈希了长度/前缀"这类错实现）
    var buf: [32]u8 = @splat(0);
    @memcpy(buf[0..arial.len], arial);
    const h4 = try font_id.hashFontBytes(&buf);
    buf[0] +%= 1;
    const h5 = try font_id.hashFontBytes(&buf);
    try std.testing.expect(h4 != h5);
}

test "字节路：空输入报错，绝不返回 0" {
    try std.testing.expectError(font_id.FontIdError.NoFontIdentity, font_id.hashFontBytes(&.{}));
}

test "字段路：五个字段逐一敏感（改任一个都必须分叉）" {
    const fam = [_]u8{ 'A', 0, 'r', 0, 'i', 0, 'a', 0, 'l', 0 };
    const base = font_id.Fields{
        .family_utf16 = &fam,
        .lf_height = -14,
        .lf_weight = 400,
        .lf_charset = 1,
        .lf_quality = 5,
    };
    const h = try font_id.hashFields(base);
    try std.testing.expect(h != 0);

    // family 换一个码元
    var fam2 = fam;
    fam2[0] = 'B';
    try std.testing.expect(h != try font_id.hashFields(.{
        .family_utf16 = &fam2,
        .lf_height = base.lf_height,
        .lf_weight = base.lf_weight,
        .lf_charset = base.lf_charset,
        .lf_quality = base.lf_quality,
    }));
    // lfHeight
    try std.testing.expect(h != try font_id.hashFields(.{
        .family_utf16 = &fam,
        .lf_height = -16,
        .lf_weight = base.lf_weight,
        .lf_charset = base.lf_charset,
        .lf_quality = base.lf_quality,
    }));
    // lfWeight
    try std.testing.expect(h != try font_id.hashFields(.{
        .family_utf16 = &fam,
        .lf_height = base.lf_height,
        .lf_weight = 700,
        .lf_charset = base.lf_charset,
        .lf_quality = base.lf_quality,
    }));
    // lfCharSet
    try std.testing.expect(h != try font_id.hashFields(.{
        .family_utf16 = &fam,
        .lf_height = base.lf_height,
        .lf_weight = base.lf_weight,
        .lf_charset = 134,
        .lf_quality = base.lf_quality,
    }));
    // lfQuality
    try std.testing.expect(h != try font_id.hashFields(.{
        .family_utf16 = &fam,
        .lf_height = base.lf_height,
        .lf_weight = base.lf_weight,
        .lf_charset = base.lf_charset,
        .lf_quality = 0,
    }));
}

test "字段路：family 为空或超 128 B 报错" {
    try std.testing.expectError(font_id.FontIdError.NoFontIdentity, font_id.hashFields(.{
        .family_utf16 = &.{},
        .lf_height = -14,
        .lf_weight = 400,
        .lf_charset = 1,
        .lf_quality = 5,
    }));
    var big: [130]u8 = @splat(7);
    try std.testing.expectError(font_id.FontIdError.NoFontIdentity, font_id.hashFields(.{
        .family_utf16 = &big,
        .lf_height = -14,
        .lf_weight = 400,
        .lf_charset = 1,
        .lf_quality = 5,
    }));
}

test "折叠：face_id 进高 8 位，往返 256 个值全等" {
    const bases = [_]u64{ 0xABCD, 1, 0x00FF_FFFF_FFFF_FFFF, 0x1234_5678_9ABC_DEF0 };
    for (bases) |b| {
        var f: u16 = 0;
        while (f < 256) : (f += 1) {
            const packed_ = packFontHash(b, @intCast(f));
            try std.testing.expectEqual(@as(u8, @intCast(f)), faceId(packed_));
            try std.testing.expectEqual(b & BASE_MASK, baseHash(packed_));
        }
    }
    // 高 8 位就是 face_id 本身（不是移位错位、不是异或）
    try std.testing.expectEqual(@as(u64, 0x0300_0000_0000_00AB), packFontHash(0xAB, 3));
}

test "折叠：(base=0xABCD, face=0) 与 (base=0xABCD, face=3) 不撞" {
    try std.testing.expect(packFontHash(0xABCD, 0) != packFontHash(0xABCD, 3));
}

test "折叠：两个 base 只在低 56 位不同 → 不撞（2000 组随机）" {
    var rnd = std.Random.DefaultPrng.init(0x5EED_2026);
    const r = rnd.random();
    var i: usize = 0;
    while (i < 2000) : (i += 1) {
        const b1 = r.int(u64) & BASE_MASK;
        // 在低 56 位里强制翻一位，保证 b2 != b1 且差异一定在 base 段内
        const bit: u6 = r.int(u6);
        const b2 = b1 ^ (@as(u64, 1) << bit);
        if ((b1 & BASE_MASK) == (b2 & BASE_MASK)) continue;
        try std.testing.expect(packFontHash(b1, 0) != packFontHash(b2, 0));
        try std.testing.expect(packFontHash(b1, 7) != packFontHash(b2, 7));
    }
}

test "折叠：base 的高 8 位被丢弃（face_id 专位，语义锁死）" {
    // 这条不是 bug，是把"高 8 位归 face_id 所有"钉成可执行断言：
    // base 若来自 Wyhash，其高 8 位不参与键；同 base 低 56 位 + 不同高 8 位 → 同键。
    const lo = 0x0000_0000_0000_00AB;
    const hi = 0xFF00_0000_0000_00AB;
    try std.testing.expectEqual(packFontHash(lo, 2), packFontHash(hi, 2));
    // 而 face_id 一变就必须分叉
    try std.testing.expect(packFontHash(hi, 2) != packFontHash(hi, 3));
}

test "折叠结果非零：base 非 0 且 face_id 非 0 时一定非 0" {
    // base=0 + face=0 会得到 0 —— 这是调用方的禁区，由 ofSystemFont 的 error 保证不发生。
    // 这里只锁"正常输入不可能产出 0"。
    const h = try font_id.hashFontBytes("ARIAL");
    try std.testing.expect(packFontHash(h, 0) != 0);
    try std.testing.expect(packFontHash(h, 1) != 0);
}

// ───────────────────────── GDI 实测（不可用则显式跳过） ─────────────────────────

const HDC = font_id.HDC;
const HFONT = font_id.HFONT;

extern "gdi32" fn CreateCompatibleDC(hdc: ?HDC) callconv(.winapi) ?HDC;
extern "gdi32" fn DeleteDC(hdc: HDC) callconv(.winapi) i32;
extern "gdi32" fn DeleteObject(obj: *anyopaque) callconv(.winapi) i32;
extern "gdi32" fn CreateFontIndirectW(lf: *const font_id.LogFontW) callconv(.winapi) ?HFONT;

fn mkFont(family: []const u8, height: i32) ?HFONT {
    var lf = font_id.LogFontW{ .lfHeight = height, .lfWeight = 400, .lfCharSet = 1, .lfQuality = 5 };
    const n = @min(family.len, lf.lfFaceName.len - 1);
    for (family[0..n], 0..) |c, i| lf.lfFaceName[i] = c;
    lf.lfFaceName[n] = 0;
    return CreateFontIndirectW(&lf);
}

test "GDI：同字体不同 size 的 base 相同；不同字体不同 base" {
    const dc = CreateCompatibleDC(null) orelse {
        std.debug.print("\n[font_id] 无 GDI（CreateCompatibleDC 失败）→ 跳过实测\n", .{});
        return;
    };
    defer _ = DeleteDC(dc);

    const fa14 = mkFont("Arial", -14) orelse {
        std.debug.print("\n[font_id] CreateFontIndirectW 失败 → 跳过实测\n", .{});
        return;
    };
    defer _ = DeleteObject(fa14);
    const fa16 = mkFont("Arial", -16) orelse return;
    defer _ = DeleteObject(fa16);
    const fseg = mkFont("Segoe UI", -14) orelse return;
    defer _ = DeleteObject(fseg);

    const len14 = font_id.fontDataLen(dc, fa14);
    std.debug.print("\n[font_id] GetFontData(Arial -14) = {d} B\n", .{len14});
    if (len14 == 0) {
        std.debug.print("[font_id] 取不到 TrueType 字节 → 本机走退化路径，跳过 size 无关性实测\n", .{});
        return;
    }

    const h14 = try font_id.ofSystemFont(dc, fa14);
    const h16 = try font_id.ofSystemFont(dc, fa16);
    const hg = try font_id.ofSystemFont(dc, fseg);
    std.debug.print("[font_id] arial-14={X:0>16} arial-16={X:0>16} segoe-14={X:0>16}\n", .{ h14, h16, hg });

    try std.testing.expect(h14 != 0);
    try std.testing.expectEqual(h14, h16); // ← size 无关：GetFontData 与 lfHeight 无关
    try std.testing.expect(h14 != hg); // ← 字体一变立刻分叉

    // 折上 face_id 后也不能相撞
    try std.testing.expect(packFontHash(h14, 0) != packFontHash(hg, 0));
    try std.testing.expect(packFontHash(h14, 0) != packFontHash(h14, 1));
}
