// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 脏矩形（damage region）：把「这一帧哪些地方变了」攒成尽量少的矩形。
//!
//! 为什么不搞保留场景树：现在图元是 litehtml 每次 paint 回调现发的（immediate mode），
//! 再来一棵保留树等于把页面描述存两遍，还得和 litehtml 的 region 对账。
//! litehtml 自己就能 `render(x, y, w, h)` 只重排重画一块，所以这一层只需要回答两个问题：
//!   1. 变了的地方合起来是几个矩形（合并得越少，提交次数越少）；
//!   2. 这块区域能不能直接当 scissor 用（整数像素、半开区间）。
//!
//! 矩形用整数像素（跟 D3D11 的 scissor 一致），半开区间 [left, right) × [top, bottom)。

const std = @import("std");
const drawlist = @import("drawlist.zig");

/// 最多攒这么多个互不重叠的矩形；超了就退化成「整屏脏」，宁可多画也不漏画。
pub const max_rects = 8;

pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn width(self: Rect) i32 {
        return self.right - self.left;
    }
    pub fn height(self: Rect) i32 {
        return self.bottom - self.top;
    }
    pub fn area(self: Rect) i64 {
        return @as(i64, self.width()) * @as(i64, self.height());
    }
    pub fn isEmpty(self: Rect) bool {
        return self.right <= self.left or self.bottom <= self.top;
    }

    /// 相交（半开区间：贴着边不算重叠，避免把两个相邻矩形无谓地并成一大块）
    pub fn intersects(self: Rect, o: Rect) bool {
        return self.left < o.right and o.left < self.right and
            self.top < o.bottom and o.top < self.bottom;
    }

    pub fn unionRect(self: Rect, o: Rect) Rect {
        return .{
            .left = @min(self.left, o.left),
            .top = @min(self.top, o.top),
            .right = @max(self.right, o.right),
            .bottom = @max(self.bottom, o.bottom),
        };
    }

    pub fn intersect(self: Rect, o: Rect) Rect {
        return .{
            .left = @max(self.left, o.left),
            .top = @max(self.top, o.top),
            .right = @min(self.right, o.right),
            .bottom = @min(self.bottom, o.bottom),
        };
    }
};

pub const Damage = struct {
    width: i32,
    height: i32,
    rects: [max_rects]Rect = undefined,
    n: usize = 0,
    /// 脏满整屏：要么并太多块，要么有人显式要求
    full: bool = false,

    pub fn init(width: u32, height: u32) Damage {
        return .{ .width = @intCast(width), .height = @intCast(height) };
    }

    pub fn clear(self: *Damage) void {
        self.n = 0;
        self.full = false;
    }

    pub fn isEmpty(self: *const Damage) bool {
        return !self.full and self.n == 0;
    }

    pub fn count(self: *const Damage) usize {
        return if (self.full) 1 else self.n;
    }

    pub fn setFull(self: *Damage) void {
        self.full = true;
        self.n = 0;
    }

    /// 整屏矩形（半开）
    pub fn canvas(self: *const Damage) Rect {
        return .{ .left = 0, .top = 0, .right = self.width, .bottom = self.height };
    }

    pub fn add(self: *Damage, r: Rect) void {
        if (self.full) return;
        // 先裁进画布：越界的部分本来也画不到
        const c = r.intersect(self.canvas());
        if (c.isEmpty()) return;

        if (self.n < max_rects) {
            self.rects[self.n] = c;
            self.n += 1;
        } else if (self.mergeInto(c)) {
            return;
        } else {
            self.setFull();
            return;
        }
        self.compact();
    }

    /// 浮点矩形（UI 层用的那种）→ 脏矩形。外扩取整，保证边缘的半个像素也被重画。
    pub fn addF(self: *Damage, x: f32, y: f32, w: f32, h: f32) void {
        if (!(w > 0 and h > 0)) return;
        self.add(.{
            .left = @intFromFloat(@floor(x)),
            .top = @intFromFloat(@floor(y)),
            .right = @intFromFloat(@ceil(x + w)),
            .bottom = @intFromFloat(@ceil(y + h)),
        });
    }

    /// 尝试把 r 并进已有的某块（能并就并，然后继续合并可能被连成一串的块）
    fn mergeInto(self: *Damage, r: Rect) bool {
        var i: usize = 0;
        while (i < self.n) : (i += 1) {
            if (self.rects[i].intersects(r)) {
                self.rects[i] = self.rects[i].unionRect(r);
                self.compact();
                return true;
            }
        }
        return false;
    }

    /// 反复合并直到没有相交对（n 很小，O(n²) 无所谓；块数才是要省的）
    fn compact(self: *Damage) void {
        var changed = true;
        while (changed) {
            changed = false;
            var i: usize = 0;
            outer: while (i < self.n) : (i += 1) {
                var j = i + 1;
                while (j < self.n) : (j += 1) {
                    if (self.rects[i].intersects(self.rects[j])) {
                        self.rects[i] = self.rects[i].unionRect(self.rects[j]);
                        // 用尾元素填洞，顺序无所谓
                        self.n -= 1;
                        self.rects[j] = self.rects[self.n];
                        changed = true;
                        break :outer;
                    }
                }
            }
        }
    }

    /// 所有脏矩形的外接矩形（整屏脏时就是画布）
    pub fn bounds(self: *const Damage) Rect {
        if (self.full) return self.canvas();
        var b = self.rects[0];
        for (self.rects[1..self.n]) |r| b = b.unionRect(r);
        return b;
    }

    /// 转成 DrawList 的浮点矩形，直接喂给 `Renderer.submitListClipped`
    pub fn toDrawListRect(self: *const Damage) drawlist.Rect {
        const b = self.bounds();
        return .{
            .x = @floatFromInt(b.left),
            .y = @floatFromInt(b.top),
            .w = @floatFromInt(b.width()),
            .h = @floatFromInt(b.height()),
        };
    }

    /// 打印用：把每块矩形列出来，验收时看数字
    pub fn format(self: *const Damage, buf: []u8) []const u8 {
        if (self.full) return std.fmt.bufPrint(buf, "整屏", .{}) catch "?";
        var off: usize = 0;
        const head = std.fmt.bufPrint(buf[off..], "{d} 块:", .{self.n}) catch return "?";
        off += head.len;
        for (self.rects[0..self.n]) |r| {
            const s = std.fmt.bufPrint(buf[off..], " [{d},{d}..{d},{d}]", .{ r.left, r.top, r.right, r.bottom }) catch return buf[0..off];
            off += s.len;
        }
        return buf[0..off];
    }
};

test "相邻矩形不合并、相交合并" {
    var d = Damage.init(200, 200);
    d.add(.{ .left = 0, .top = 0, .right = 10, .bottom = 10 });
    d.add(.{ .left = 10, .top = 0, .right = 20, .bottom = 10 }); // 贴边不算相交
    try std.testing.expectEqual(@as(usize, 2), d.count());

    d.add(.{ .left = 5, .top = 5, .right = 15, .bottom = 15 }); // 同时压住两块 → 并成一块
    try std.testing.expectEqual(@as(usize, 1), d.count());
    const b = d.bounds();
    try std.testing.expectEqual(@as(i32, 0), b.left);
    try std.testing.expectEqual(@as(i32, 20), b.right);
}

test "越界裁剪与整屏退化" {
    var d = Damage.init(100, 100);
    d.add(.{ .left = -50, .top = -50, .right = 10, .bottom = 10 });
    const b = d.bounds();
    try std.testing.expectEqual(@as(i32, 0), b.left);
    try std.testing.expectEqual(@as(i32, 10), b.bottom);

    var d2 = Damage.init(100, 100);
    var i: i32 = 0;
    while (i < 20) : (i += 1) {
        // 20 个互相不挨着的 1x1 → 超过 max_rects 就该退化成整屏
        d2.add(.{ .left = i * 4, .top = 0, .right = i * 4 + 1, .bottom = 1 });
    }
    try std.testing.expect(d2.full);
    try std.testing.expectEqual(@as(i32, 100), d2.bounds().right);
}
