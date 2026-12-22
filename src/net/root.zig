// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 网络层出口：只提供 `fetch` / 字符集转换 / 相对地址合并 / 外链 CSS 抓取，
//! 不认识 HTML、窗口、图形。

pub const http = @import("http.zig");
pub const encoding = @import("encoding.zig");
pub const url_join = @import("url_join.zig");
pub const css = @import("css.zig");
pub const script = @import("script.zig");
pub const prefetch = @import("prefetch.zig");

test {
    _ = @import("http.zig");
    _ = @import("encoding.zig");
    _ = @import("url_join.zig");
    _ = @import("css.zig");
    _ = @import("script.zig");
    _ = @import("prefetch.zig");
}
