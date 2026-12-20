// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 导航层：历史栈 + **已解析文档复用** + 前进/后退/刷新。
//!
//! 分工很清楚：
//!   - `Page`（page.zig）只管「一份文档 / 排版 / 画」；
//!   - `Nav` 管「去哪、能不能回去、回去时还用不用重新解包」。
//!
//! 复用是这一层唯一值得写代码的理由。litehtml 解析 + 建树一份页面要几十毫秒，
//! 后退一次再解析一遍等于把页面白等一次，所以历史项一旦解析过就把 `*Page` 挂住，
//! 只有缓存满了（默认 4 份）才按最旧的丢。`parses` 计数器是给探针证伪用的：
//! 后退/前进如果还涨，说明复用没生效。

const std = @import("std");
const gfx = @import("gfx");
const host_mod = @import("host.zig");
const page_mod = @import("page.zig");

pub const Page = page_mod.Page;

pub const Entry = struct {
    url: []u8,
    html: []u8,
};

/// 找 URL 对应的 HTML。返回 null = 404 / 不支持的 scheme。
pub const Resolver = *const fn (ctx: ?*anyopaque, url: []const u8) ?[]const u8;

pub const max_entries: usize = 64;

pub const Nav = struct {
    alloc: std.mem.Allocator,
    host: *host_mod.Host,
    resolve: Resolver,
    resolve_ctx: ?*anyopaque = null,

    entries: std.ArrayListUnmanaged(Entry) = .empty,
    /// 与 entries 同长；null 表示这一项还没解析（或已被挤出缓存）
    pages: std.ArrayListUnmanaged(?*Page) = .empty,
    idx: usize = 0,

    max_cached_pages: usize = 4,

    // ---- 计数（探针拿它证伪"后退没有重新解包"）----
    parses: u32 = 0,
    evictions: u32 = 0,
    loads: u32 = 0,

    pub fn init(alloc: std.mem.Allocator, host: *host_mod.Host, resolve: Resolver) Nav {
        return .{ .alloc = alloc, .host = host, .resolve = resolve };
    }

    pub fn deinit(self: *Nav) void {
        for (self.pages.items) |p| if (p) |pg| {
            pg.close();
            self.alloc.destroy(pg);
        };
        self.pages.deinit(self.alloc);
        for (self.entries.items) |e| {
            self.alloc.free(e.url);
            self.alloc.free(e.html);
        }
        self.entries.deinit(self.alloc);
    }

    pub fn current(self: *Nav) ?*Page {
        if (self.entries.items.len == 0) return null;
        return self.pageAt(self.idx) catch null;
    }

    pub fn canBack(self: *const Nav) bool {
        return self.idx > 0;
    }

    pub fn canForward(self: *const Nav) bool {
        return self.entries.items.len > 0 and self.idx + 1 < self.entries.items.len;
    }

    /// 去一个新地址。会砍掉当前项之后的前进历史（跟浏览器一样）。
    pub fn go(self: *Nav, url: []const u8) !void {
        const html = self.resolve(self.resolve_ctx, url) orelse {
            self.loads += 1;
            return error.NotFound;
        };
        self.loads += 1;

        // 砍前进历史
        while (self.entries.items.len > self.idx + 1) self.dropLast();

        if (self.entries.items.len >= max_entries) {
            // 超上限：丢最旧的一条，索引前移
            if (self.pages.items.len > 0) {
                if (self.pages.items[0]) |p| {
                    p.close();
                    self.alloc.destroy(p);
                }
                _ = self.pages.orderedRemove(0);
            }
            const e = self.entries.orderedRemove(0);
            self.alloc.free(e.url);
            self.alloc.free(e.html);
            if (self.idx > 0) self.idx -= 1;
        }

        const url_copy = try self.alloc.dupe(u8, url);
        errdefer self.alloc.free(url_copy);
        const html_copy = try self.alloc.dupe(u8, html);
        errdefer self.alloc.free(html_copy);

        try self.entries.append(self.alloc, .{ .url = url_copy, .html = html_copy });
        try self.pages.append(self.alloc, null);
        self.idx = self.entries.items.len - 1;

        _ = try self.pageAt(self.idx);
    }

    pub fn back(self: *Nav) bool {
        if (!self.canBack()) return false;
        self.idx -= 1;
        _ = self.pageAt(self.idx) catch return false;
        return true;
    }

    pub fn forward(self: *Nav) bool {
        if (!self.canForward()) return false;
        self.idx += 1;
        _ = self.pageAt(self.idx) catch return false;
        return true;
    }

    /// 刷新：丢掉这一项的文档，重新解析（跟浏览器 F5 一样）。
    pub fn reload(self: *Nav) bool {
        if (self.entries.items.len == 0) return false;
        if (self.pages.items[self.idx]) |p| {
            p.close();
            self.alloc.destroy(p);
            self.pages.items[self.idx] = null;
        }
        _ = self.pageAt(self.idx) catch return false;
        return true;
    }

    fn dropLast(self: *Nav) void {
        const last = self.entries.items.len - 1;
        if (self.pages.items[last]) |p| {
            p.close();
            self.alloc.destroy(p);
        }
        _ = self.pages.pop();
        const e = self.entries.pop().?;
        self.alloc.free(e.url);
        self.alloc.free(e.html);
    }

    /// 取第 i 项的页面；没有就解析一份，并保证缓存份数不超上限。
    fn pageAt(self: *Nav, i: usize) !*Page {
        if (self.pages.items[i]) |p| return p;
        const e = self.entries.items[i];
        const p = try self.alloc.create(Page);
        errdefer self.alloc.destroy(p);
        p.* = try Page.open(self.host, e.url, e.html, self.host.viewport_w, self.host.viewport_h);
        self.parses += 1;
        self.pages.items[i] = p;
        try self.enforceCacheLimit(i);
        return p;
    }

    fn enforceCacheLimit(self: *Nav, keep: usize) !void {
        var live: usize = 0;
        for (self.pages.items) |p| if (p != null) {
            live += 1;
        };
        var i: usize = 0;
        while (live > self.max_cached_pages and i < self.pages.items.len) : (i += 1) {
            if (i == keep) continue;
            if (self.pages.items[i]) |p| {
                p.close();
                self.alloc.destroy(p);
                self.pages.items[i] = null;
                live -= 1;
                self.evictions += 1;
            }
        }
    }
};
