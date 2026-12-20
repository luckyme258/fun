// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 地址栏输入的解析：网址 → 网址；不像网址 → 当关键词扔给搜索引擎。
//!
//! 为什么需要这一步：MVP 明确不做表单输入，百度/谷歌首页的搜索框都用不了，
//! 所以「输入关键词就能搜」是唯一的搜索入口，不是锦上添花。

const std = @import("std");

/// 关键词交给谁。Bing 的搜索结果页不用 JS 也能读，适合我们这种纯排版引擎。
pub const search_prefix = "https://www.bing.com/search?q=";

pub const Kind = enum { url, search, empty };

pub const Resolved = struct {
    kind: Kind,
    /// 指向调用方传进来的缓冲区
    text: []const u8,
};

/// 判断“这看起来是网址，不是搜索词”。
/// 规则保守：有协议头、或以已知主机形态出现（含点、无空格、点不在结尾）。
pub fn looksLikeUrl(s: []const u8) bool {
    if (std.mem.indexOf(u8, s, "://") != null) return true;
    if (std.mem.indexOfScalar(u8, s, ' ') != null) return false;
    if (std.mem.indexOfScalar(u8, s, '\t') != null) return false;

    // 去掉路径/查询后再看主机部分
    var host_end = s.len;
    if (std.mem.indexOfAny(u8, s, "/?#")) |i| host_end = i;
    var host = s[0..host_end];
    // 端口不算主机名的一部分
    if (std.mem.indexOfScalar(u8, host, ':')) |c| host = host[0..c];
    if (host.len == 0) return false;
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;

    // 主机必须有点，且点不在首尾，且点后至少两个字符（够区分 "1.5" 这类）
    const dot = std.mem.lastIndexOfScalar(u8, host, '.') orelse return false;
    if (dot == 0 or dot + 2 >= host.len) return false;
    return true;
}

fn isUnreserved(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~';
}

/// 把任意 UTF-8 关键词写进 out：字母数字保留，空格转 '+'，其余按字节 %XX。
/// 返回写出的字节数；缓冲区不够返回 null（调用方应当报错，不要截断成半个 URL）。
pub fn percentEncode(out: []u8, src: []const u8) ?usize {
    var n: usize = 0;
    for (src) |c| {
        if (c == ' ') {
            if (n + 1 > out.len) return null;
            out[n] = '+';
            n += 1;
        } else if (isUnreserved(c)) {
            if (n + 1 > out.len) return null;
            out[n] = c;
            n += 1;
        } else {
            if (n + 3 > out.len) return null;
            const hex = "0123456789ABCDEF";
            out[n] = '%';
            out[n + 1] = hex[c >> 4];
            out[n + 2] = hex[c & 0xF];
            n += 3;
        }
    }
    return n;
}

/// 解析地址栏输入。out 只是**临时**存放编码后的关键词用的草稿区，
/// 返回的切片可能指向 out，也可能指向常量字符串，调用方都不要再 free。
pub fn resolve(out: []u8, input: []const u8) Resolved {
    var s = std.mem.trim(u8, input, " \t\r\n");
    if (s.len == 0) return .{ .kind = .empty, .text = out[0..0] };

    if (looksLikeUrl(s)) {
        if (std.mem.indexOf(u8, s, "://") != null) {
            const n = @min(s.len, out.len);
            @memcpy(out[0..n], s[0..n]);
            return .{ .kind = .url, .text = out[0..n] };
        }
        // 裸主机：补协议；主机后面直接跟路径的（例：github.com/a）也一样
        const n = std.fmt.bufPrint(out, "https://{s}", .{s}) catch return .{ .kind = .url, .text = out[0..0] };
        return .{ .kind = .url, .text = n };
    }

    // 关键词：写进 out 的尾部（前半段留给前缀，避免再要一块缓冲）
    const prefix_len = search_prefix.len;
    if (out.len <= prefix_len) return .{ .kind = .search, .text = out[0..0] };
    @memcpy(out[0..prefix_len], search_prefix);
    const enc_len = percentEncode(out[prefix_len..], s) orelse return .{ .kind = .search, .text = out[0..0] };
    return .{ .kind = .search, .text = out[0 .. prefix_len + enc_len] };
}

// ---------------------------------------------------------------------------

test "网址：带协议原样通过" {
    var buf: [512]u8 = undefined;
    const r = resolve(&buf, "  https://example.com/a?b=1  ");
    try std.testing.expectEqual(Kind.url, r.kind);
    try std.testing.expectEqualStrings("https://example.com/a?b=1", r.text);
}

test "网址：裸域名补协议" {
    var buf: [512]u8 = undefined;
    const r = resolve(&buf, "github.com/luckyme258/fun");
    try std.testing.expectEqual(Kind.url, r.kind);
    try std.testing.expectEqualStrings("https://github.com/luckyme258/fun", r.text);
}

test "网址：localhost 不当作关键词" {
    var buf: [512]u8 = undefined;
    const r = resolve(&buf, "localhost:8080/x");
    try std.testing.expectEqual(Kind.url, r.kind);
    try std.testing.expectEqualStrings("https://localhost:8080/x", r.text);
}

test "关键词：中文走搜索引擎并百分号编码" {
    var buf: [512]u8 = undefined;
    const r = resolve(&buf, "zig d3d11 教程");
    try std.testing.expectEqual(Kind.search, r.kind);
    try std.testing.expectEqualStrings(
        "https://www.bing.com/search?q=zig+d3d11+%E6%95%99%E7%A8%8B",
        r.text,
    );
}

test "关键词：像小数的不算域名" {
    var buf: [512]u8 = undefined;
    const r = resolve(&buf, "1.5");
    try std.testing.expectEqual(Kind.search, r.kind);
}

test "关键词：有空格一律当关键词" {
    var buf: [512]u8 = undefined;
    const r = resolve(&buf, "example.com 是什么");
    try std.testing.expectEqual(Kind.search, r.kind);
}

test "空输入" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqual(Kind.empty, resolve(&buf, "   ").kind);
}

test "编码：缓冲区不够时返回 null 而不是截断" {
    var tiny: [4]u8 = undefined;
    try std.testing.expect(percentEncode(&tiny, "中文中文中文") == null);
}
