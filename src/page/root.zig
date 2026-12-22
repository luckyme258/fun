// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 页面层模块根：宿主回调、页面、导航、地址栏。
//!
//! 为什么单独一层：`src/gfx` 只认 DrawList（不认 HTML），`src/js` 只认 DOM（不认像素）。
//! 这一层是两者之间唯一该知道「litehtml 文档长什么样」的地方。

const std = @import("std");

pub const zf = @import("fun_canvas");

pub const host_mod = @import("host.zig");
pub const page_mod = @import("page.zig");
pub const nav_mod = @import("nav.zig");
pub const address = @import("address.zig");
pub const images = @import("images.zig");
pub const frames_mod = @import("frames.zig");

pub const Host = host_mod.Host;
pub const Page = page_mod.Page;
pub const Nav = nav_mod.Nav;
pub const Address = address.Address;
pub const Action = address.Action;
pub const normalize = address.normalize;

/// T24-0：结构写账清零（bridge 的 ser/n + litehtml 的 parse/rebuild/layout）
pub const resetDomStats = page_mod.resetDomStats;

pub const Frames = frames_mod.Frames;

pub const max_fonts = host_mod.max_fonts;
pub const max_image_urls = host_mod.max_image_urls;
pub const max_images = host_mod.max_images;

test {
    std.testing.refAllDecls(@This());
}
