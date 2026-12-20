// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 地址栏：一个能编辑、能提交、能画的输入框模型。
//!
//! 故意不碰窗口/键盘/导航——它只吃 `Key`，吐 `Action`，所以能脱离 GUI 单元测，
//! 探针里也就能用"模拟敲键"验它，而不是靠人敲。
//!
//! URL 规范化放在这里：没写 scheme 的补 `https://`，只剩域名的补 `/`。
//! 目前没有网络层，所以 `fun://` 这种本地 scheme 原样保留（探针用它喂离线页面）。

const std = @import("std");
const gfx = @import("gfx");
const drawlist = gfx.drawlist;
const text = gfx.text;

pub const Key = union(enum) {
    char: u8,
    /// 一个完整码点（WM_CHAR 的 BMP 字符，或输入法合成结果）
    codepoint: u21,
    /// 一整段文本（剪贴板粘贴）
    text: []const u8,
    backspace,
    del,
    left,
    right,
    home,
    end,
    enter,
    escape,
    ctrl_l,
};

pub const Action = enum { none, submit, cancel };

pub const Address = struct {
    buf: [1024]u8 = @splat(0),
    len: usize = 0,
    cursor: usize = 0,
    /// 是否处于"编辑态"（聚焦）。点一下地址栏就进编辑态，回车退出。
    editing: bool = false,

    pub fn set(self: *Address, url: []const u8) void {
        const n = @min(url.len, self.buf.len);
        @memcpy(self.buf[0..n], url[0..n]);
        self.len = n;
        self.cursor = n;
    }

    pub fn text(self: *const Address) []const u8 {
        return self.buf[0..self.len];
    }

    /// 在光标处插入一段 UTF-8（码点插入与剪贴板粘贴都走这里）
    pub fn insert(self: *Address, s: []const u8) void {
        if (s.len == 0) return;
        if (self.len >= self.buf.len - 1) return;
        const room = self.buf.len - 1 - self.len;
        const n = @min(s.len, room);
        if (n == 0) return;
        var i = self.len;
        while (i > self.cursor) : (i -= 1) {
            self.buf[i - 1 + n] = self.buf[i - 1];
        }
        @memcpy(self.buf[self.cursor..][0..n], s[0..n]);
        self.len += n;
        self.cursor += n;
    }

    pub fn focus(self: *Address) void {
        self.editing = true;
        self.cursor = self.len; // 浏览器行为：聚焦时光标落尾
    }

    pub fn blur(self: *Address) void {
        self.editing = false;
    }

    pub fn key(self: *Address, k: Key) Action {
        switch (k) {
            .char => |c| {
                if (c < 0x20) return .none;
                if (self.len >= self.buf.len - 1) return .none;
                var i = self.len;
                while (i > self.cursor) : (i -= 1) self.buf[i] = self.buf[i - 1];
                self.buf[self.cursor] = c;
                self.len += 1;
                self.cursor += 1;
                return .none;
            },
            .codepoint => |cp| {
                if (cp < 0x20) return .none;
                var tmp: [4]u8 = undefined;
                const n = utf8Encode(cp, &tmp);
                if (n == 0) return .none;
                self.insert(tmp[0..n]);
                return .none;
            },
            .text => |s| {
                self.insert(s);
                return .none;
            },
            .backspace => {
                if (self.cursor == 0) return .none;
                var i = self.cursor - 1;
                while (i + 1 < self.len) : (i += 1) self.buf[i] = self.buf[i + 1];
                self.len -= 1;
                self.cursor -= 1;
                return .none;
            },
            .del => {
                if (self.cursor >= self.len) return .none;
                var i = self.cursor;
                while (i + 1 < self.len) : (i += 1) self.buf[i] = self.buf[i + 1];
                self.len -= 1;
                return .none;
            },
            .left => {
                if (self.cursor > 0) self.cursor -= 1;
                return .none;
            },
            .right => {
                if (self.cursor < self.len) self.cursor += 1;
                return .none;
            },
            .home => {
                self.cursor = 0;
                return .none;
            },
            .end => {
                self.cursor = self.len;
                return .none;
            },
            .ctrl_l => {
                self.editing = true;
                self.cursor = self.len;
                return .none;
            },
            .enter => {
                self.editing = false;
                return .submit;
            },
            .escape => {
                self.editing = false;
                return .cancel;
            },
        }
    }

    /// 画进 list：底色 + 内边框 + 文字 +（编辑态）光标竖线。
    pub fn draw(
        self: *const Address,
        list: *drawlist.DrawList,
        ts: *gfx.text.TextSystem,
        ctx: *gfx.dx.Context,
        r: drawlist.Rect,
        focused: bool,
    ) void {
        const bg = if (focused)
            drawlist.Color{ .r = 0x22, .g = 0x24, .b = 0x2B, .a = 255 }
        else
            drawlist.Color{ .r = 0x1A, .g = 0x1C, .b = 0x22, .a = 255 };
        const edge = if (focused)
            drawlist.Color{ .r = 0x4A, .g = 0x8C, .b = 0xD8, .a = 255 }
        else
            drawlist.Color{ .r = 0x33, .g = 0x36, .b = 0x3E, .a = 255 };
        const ink = drawlist.Color{ .r = 0xE6, .g = 0xE8, .b = 0xEC, .a = 255 };

        if (!(r.w > 2 and r.h > 2)) return;
        list.fillRoundRect(r.x, r.y, r.w, r.h, 6, bg) catch {};
        list.strokeRoundRect(r.x, r.y, r.w, r.h, 6, 1, edge) catch {};

        const ascent = ts.face.ascent();
        const baseline = r.y + (r.h - ts.face.lineHeight()) * 0.5 + ascent;
        const pad: f32 = 10;

        // 只画能放得下的部分：超宽时按字符宽度往左裁（简单版：从 0 开始量，
        // 超出就截断，不做横向滚动 —— 地址栏在第一版够用）
        const avail = r.w - pad * 2;
        var shown = self.len;
        while (shown > 0) {
            const w = ts.measure(self.buf[0..shown]) catch 0;
            if (w <= avail) break;
            shown -= 1;
        }
        if (shown > 0) {
            _ = ts.appendRun(list, ctx, self.buf[0..shown], r.x + pad, baseline, ink) catch {};
        }

        if (focused) {
            const upto = @min(self.cursor, shown);
            const cx = r.x + pad + (ts.measure(self.buf[0..upto]) catch 0);
            list.fillRect(cx, r.y + 8, 1.5, r.h - 16, ink) catch {};
        }
    }
};

/// 规范化：给没写 scheme 的补 `https://`；`fun://` 这类本地 scheme 原样保留。
/// 结果写进 `out`，返回切片。
/// 码点 → UTF-8，返回字节数（0 = 非法码点）。代理项单独传进来会得到 0。
fn utf8Encode(cp: u21, out: *[4]u8) usize {
    if (cp < 0x80) {
        out[0] = @intCast(cp);
        return 1;
    } else if (cp < 0x800) {
        out[0] = @intCast(0xC0 | (cp >> 6));
        out[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        if (cp >= 0xD800 and cp <= 0xDFFF) return 0; // 孤立代理项
        out[0] = @intCast(0xE0 | (cp >> 12));
        out[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        out[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    } else if (cp <= 0x10FFFF) {
        out[0] = @intCast(0xF0 | (cp >> 18));
        out[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
        out[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        out[3] = @intCast(0x80 | (cp & 0x3F));
        return 4;
    }
    return 0;
}

pub fn normalize(out: []u8, input: []const u8) []const u8 {
    var s = input;
    while (s.len > 0 and (s[0] == ' ' or s[0] == '\t')) s = s[1..];
    while (s.len > 0 and (s[s.len - 1] == ' ' or s[s.len - 1] == '\t')) s = s[0 .. s.len - 1];
    if (s.len == 0) return out[0..0];

    if (std.mem.indexOf(u8, s, "://") != null) {
        const n = @min(s.len, out.len);
        @memcpy(out[0..n], s[0..n]);
        return out[0..n];
    }
    // 看起来像域名就别加路径；否则补 '/'
    const looks_domain = std.mem.indexOfScalar(u8, s, '.') != null and std.mem.indexOfScalar(u8, s, ' ') == null;
    const need_slash = !looks_domain;
    const n = std.fmt.bufPrint(out, "https://{s}{s}", .{ s, if (need_slash) "/" else "" }) catch return out[0..0];
    return n;
}


// ---------------------------------------------------------------------------
// 单元测试：输入模型不依赖窗口，所以这里就能把"打字"验干净
// ---------------------------------------------------------------------------

test "地址栏：ASCII 逐字符输入" {
    var a = Address{};
    _ = a.key(.{ .char = 'h' });
    _ = a.key(.{ .char = 't' });
    _ = a.key(.{ .char = 't' });
    _ = a.key(.{ .char = 'p' });
    try std.testing.expectEqualStrings("http", a.text());
    try std.testing.expectEqual(@as(usize, 4), a.cursor);
}

test "地址栏：码点插入（中文）" {
    var a = Address{};
    _ = a.key(.{ .codepoint = 0x4E2D });
    _ = a.key(.{ .codepoint = 0x6587 });
    try std.testing.expectEqualStrings("中文", a.text());
    try std.testing.expectEqual(@as(usize, 6), a.len);
    try std.testing.expectEqual(@as(usize, 6), a.cursor);
}

test "地址栏：四字节码点（emoji）" {
    var a = Address{};
    _ = a.key(.{ .codepoint = 0x1F600 });
    try std.testing.expectEqual(@as(usize, 4), a.len);
}

test "地址栏：粘贴落在光标处，不是尾部" {
    var a = Address{};
    _ = a.key(.{ .text = "https://a.b/c" });
    _ = a.key(.left);
    _ = a.key(.left);
    _ = a.key(.{ .text = "XY" });
    try std.testing.expectEqualStrings("https://a.b/XYc", a.text());
    try std.testing.expectEqual(@as(usize, 13), a.cursor);
}

test "地址栏：超长粘贴被截断且后续插入不越界" {
    var a = Address{};
    const big: [2048]u8 = @splat('x');
    _ = a.key(.{ .text = &big });
    try std.testing.expectEqual(@as(usize, a.buf.len - 1), a.len);
    _ = a.key(.{ .text = "more" });
    try std.testing.expectEqual(@as(usize, a.buf.len - 1), a.len);
}

test "地址栏：控制码点被丢弃" {
    var a = Address{};
    _ = a.key(.{ .codepoint = 0x0A });
    _ = a.key(.{ .codepoint = 0x09 });
    _ = a.key(.{ .codepoint = 0x00 });
    try std.testing.expectEqual(@as(usize, 0), a.len);
}

test "地址栏：孤立代理项不插入" {
    var a = Address{};
    _ = a.key(.{ .codepoint = 0xD800 });
    _ = a.key(.{ .codepoint = 0xDFFF });
    try std.testing.expectEqual(@as(usize, 0), a.len);
}