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
