// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 网络层出口：只提供 `fetch` 与字符集转换，不认识 HTML/窗口/图形。

pub const http = @import("http.zig");
pub const encoding = @import("encoding.zig");

test {
    _ = @import("http.zig");
    _ = @import("encoding.zig");
}
