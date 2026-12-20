// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 字符集判定与转换。
//!
//! 后端直接用系统的 `MultiByteToWideChar` / `WideCharToMultiByte`：
//! 我们只做 Windows，所以 GBK/Big5 这类大表不用自己扛（能省几百 KB 常驻）。
//!
//! 顺序：HTTP 头的 charset 优先 → 再嗅 `<meta charset>` → 都没有才当 UTF-8。

const std = @import("std");

extern "kernel32" fn MultiByteToWideChar(
    cp: u32,
    flags: u32,
    src: [*]const u8,
    cb: i32,
    dst: ?[*]u16,
    cch: i32,
) callconv(.winapi) i32;
extern "kernel32" fn WideCharToMultiByte(
    cp: u32,
    flags: u32,
    src: [*]const u16,
    cch: i32,
    dst: ?[*]u8,
    cb: i32,
    def_char: ?[*]const u8,
    used: ?*i32,
) callconv(.winapi) i32;

pub const Charset = enum {
    utf8,
    gbk, // 936，含 GB2312
    gb18030, // 54936
    big5, // 950
    shift_jis, // 932
    euc_kr, // 949
    latin1, // 1252

    fn codepage(self: Charset) u32 {
        return switch (self) {
            .utf8 => 65001,
            .gbk => 936,
            .gb18030 => 54936,
            .big5 => 950,
            .shift_jis => 932,
            .euc_kr => 949,
            .latin1 => 1252,
        };
    }

    pub fn label(self: Charset) []const u8 {
        return switch (self) {
            .utf8 => "utf-8",
            .gbk => "gbk",
            .gb18030 => "gb18030",
            .big5 => "big5",
            .shift_jis => "shift_jis",
            .euc_kr => "euc-kr",
            .latin1 => "latin1",
        };
    }
};

/// 把 charset 标签（可能带引号、大小写混杂）翻译成枚举。
pub fn fromLabel(label: []const u8) ?Charset {
    var buf: [32]u8 = undefined;
    var s = std.mem.trim(u8, label, " \t\"'");
    if (std.mem.indexOfScalar(u8, s, ';')) |i| s = s[0..i];
    if (s.len == 0 or s.len > buf.len) return null;
    for (s, 0..) |c, i| buf[i] = std.ascii.toLower(c);
    const l = buf[0..s.len];

    if (std.mem.eql(u8, l, "utf-8") or std.mem.eql(u8, l, "utf8") or std.mem.eql(u8, l, "unicode-1-1-utf-8")) return .utf8;
    if (std.mem.eql(u8, l, "gbk") or std.mem.eql(u8, l, "gb2312") or std.mem.eql(u8, l, "x-gbk") or std.mem.eql(u8, l, "cp936")) return .gbk;
    if (std.mem.eql(u8, l, "gb18030")) return .gb18030;
    if (std.mem.eql(u8, l, "big5") or std.mem.eql(u8, l, "big5-hkscs") or std.mem.eql(u8, l, "cp950")) return .big5;
    if (std.mem.eql(u8, l, "shift_jis") or std.mem.eql(u8, l, "shift-jis") or std.mem.eql(u8, l, "sjis") or std.mem.eql(u8, l, "cp932")) return .shift_jis;
    if (std.mem.eql(u8, l, "euc-kr") or std.mem.eql(u8, l, "cp949")) return .euc_kr;
    if (std.mem.eql(u8, l, "iso-8859-1") or std.mem.eql(u8, l, "latin1") or std.mem.eql(u8, l, "windows-1252")) return .latin1;
    return null;
}

/// 从 HTML 前若干字节里嗅 `<meta charset>` / `<meta http-equiv content="...charset=...">`。
/// 只看 8 KB，够覆盖所有正常站点的 head。
pub fn sniff(html: []const u8) ?Charset {
    const head = html[0..@min(html.len, 8192)];
    var i: usize = 0;
    while (i < head.len) : (i += 1) {
        if (head[i] != '<') continue;
        if (i + 5 >= head.len) break;
        if (!std.ascii.eqlIgnoreCase(head[i + 1 .. i + 5], "meta")) continue;
        // <meta ... > 之间找 charset=
        var e = i + 5;
        while (e < head.len and head[e] != '>') : (e += 1) {}
        const tag = head[i..@min(e, head.len)];
        if (findCharsetInTag(tag)) |cs| return cs;
        i = e;
    }
    return null;
}

fn findCharsetInTag(tag: []const u8) ?Charset {
    const needle = "charset";
    var i: usize = 0;
    while (i + needle.len < tag.len) : (i += 1) {
        if (!std.ascii.eqlIgnoreCase(tag[i .. i + needle.len], needle)) continue;
        var j = i + needle.len;
        while (j < tag.len and (tag[j] == ' ' or tag[j] == '\t')) : (j += 1) {}
        if (j >= tag.len or tag[j] != '=') continue;
        j += 1;
        while (j < tag.len and (tag[j] == ' ' or tag[j] == '\t')) : (j += 1) {}
        if (j >= tag.len) continue;
        const q = tag[j];
        var s = j;
        var e = j;
        if (q == '"' or q == '\'') {
            s = j + 1;
            e = s;
            while (e < tag.len and tag[e] != q) : (e += 1) {}
        } else {
            while (e < tag.len and tag[e] != ';' and tag[e] != ' ' and tag[e] != '"' and tag[e] != '>') : (e += 1) {}
        }
        if (e > s) {
            if (fromLabel(tag[s..e])) |cs| return cs;
        }
    }
    return null;
}

/// 给定 body 与「HTTP 头里的 charset 标签」（可空），定一个字符集。
pub fn decide(body: []const u8, header_label: []const u8) Charset {
    if (header_label.len > 0) {
        if (fromLabel(header_label)) |cs| return cs;
    }
    if (sniff(body)) |cs| return cs;
    return .utf8;
}

fn mbToWide(cp: u32, bytes: []const u8, alloc: std.mem.Allocator) ![]u16 {
    if (bytes.len == 0) return alloc.alloc(u16, 0);
    const n = MultiByteToWideChar(cp, 0, bytes.ptr, @intCast(bytes.len), null, 0);
    if (n <= 0) return error.DecodeFailed;
    const out = try alloc.alloc(u16, @intCast(n));
    const got = MultiByteToWideChar(cp, 0, bytes.ptr, @intCast(bytes.len), out.ptr, n);
    if (got <= 0) {
        alloc.free(out);
        return error.DecodeFailed;
    }
    return out;
}

fn wideToUtf8(wide: []const u16, alloc: std.mem.Allocator) ![]u8 {
    if (wide.len == 0) return alloc.alloc(u8, 0);
    const n = WideCharToMultiByte(65001, 0, wide.ptr, @intCast(wide.len), null, 0, null, null);
    if (n <= 0) return error.EncodeFailed;
    const out = try alloc.alloc(u8, @intCast(n));
    const got = WideCharToMultiByte(65001, 0, wide.ptr, @intCast(wide.len), out.ptr, n, null, null);
    if (got <= 0) {
        alloc.free(out);
        return error.EncodeFailed;
    }
    return out;
}

/// 任意支持的字符集 → UTF-8。调用方负责 free 返回值。
pub fn toUtf8(alloc: std.mem.Allocator, bytes: []const u8, cs: Charset) ![]u8 {
    if (cs == .utf8) {
        if (std.unicode.utf8ValidateSlice(bytes)) return alloc.dupe(u8, bytes);
        // 头里说是 UTF-8 但字节不合法：按 latin1 兜底，总比渲染出替换符强
        const wide = try mbToWide(1252, bytes, alloc);
        defer alloc.free(wide);
        return wideToUtf8(wide, alloc);
    }
    const wide = try mbToWide(cs.codepage(), bytes, alloc);
    defer alloc.free(wide);
    return wideToUtf8(wide, alloc);
}

/// UTF-8 → 指定字符集（探针用它造 GBK 现场）。
pub fn fromUtf8(alloc: std.mem.Allocator, utf8: []const u8, cs: Charset) ![]u8 {
    const wide = try std.unicode.utf8ToUtf16LeAlloc(alloc, utf8);
    defer alloc.free(wide);
    if (cs == .utf8) return alloc.dupe(u8, utf8);
    if (wide.len == 0) return alloc.alloc(u8, 0);
    const n = WideCharToMultiByte(cs.codepage(), 0, wide.ptr, @intCast(wide.len), null, 0, null, null);
    if (n <= 0) return error.EncodeFailed;
    const out = try alloc.alloc(u8, @intCast(n));
    const got = WideCharToMultiByte(cs.codepage(), 0, wide.ptr, @intCast(wide.len), out.ptr, n, null, null);
    if (got <= 0) {
        alloc.free(out);
        return error.EncodeFailed;
    }
    return out;
}

test "标签识别" {
    try std.testing.expectEqual(Charset.gbk, fromLabel("GBK").?);
    try std.testing.expectEqual(Charset.gbk, fromLabel(" gb2312 ").?);
    try std.testing.expectEqual(Charset.utf8, fromLabel("\"UTF-8\"").?);
    try std.testing.expectEqual(Charset.big5, fromLabel("Big5").?);
    try std.testing.expect(fromLabel("no-such") == null);
}

test "meta 嗅探" {
    const a = "<html><head><meta charset=\"gbk\"></head></html>";
    try std.testing.expectEqual(Charset.gbk, sniff(a).?);
    const b = "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=gb2312\">";
    try std.testing.expectEqual(Charset.gbk, sniff(b).?);
    const c = "<meta charset=utf-8>";
    try std.testing.expectEqual(Charset.utf8, sniff(c).?);
    try std.testing.expect(sniff("<html><body>nothing</body></html>") == null);
}

test "decide：头优先于 meta" {
    const body = "<meta charset=gbk><p>x</p>";
    try std.testing.expectEqual(Charset.utf8, decide(body, "utf-8"));
    try std.testing.expectEqual(Charset.gbk, decide(body, ""));
}

test "GBK 往返" {
    const alloc = std.testing.allocator;
    const src = "中文测试：浏览器";
    const gbk = try fromUtf8(alloc, src, .gbk);
    defer alloc.free(gbk);
    // GBK 是双字节，一定比同文本的 UTF-8（中文 3 字节）短
    try std.testing.expect(gbk.len < src.len);
    try std.testing.expect(!std.mem.eql(u8, gbk, src));
    const back = try toUtf8(alloc, gbk, .gbk);
    defer alloc.free(back);
    try std.testing.expectEqualStrings(src, back);
}

test "非法 UTF-8 不炸" {
    const alloc = std.testing.allocator;
    const bad = [_]u8{ 0xFF, 0xFE, 0x41 };
    const out = try toUtf8(alloc, &bad, .utf8);
    defer alloc.free(out);
    try std.testing.expect(out.len > 0);
}
