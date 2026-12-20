// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 收藏夹：只管"存/删/查 + 落盘"，不认 UI 类型。
//!
//! 来源：**原样移植**自 QuickShark `zig/src/core/bookmarks.zig`
//! （E:\codes\QuickShark，Git 提交 fb1be4d），逻辑与单测一条未改。
//! 唯一改动：`@import("qs-api")` → `@import("api.zig")`。
//!
//! 布局约定（外壳依赖它）：
//!   - `at(0)` 是**最新**收藏的一条，往后越老（新收藏的排在最前，符合"刚收藏就看见"）；
//!   - 同一 URL 只存一条，重复收藏会把它挪到最前并刷新标题；
//!   - 只收 http/https。
//!
//! 存盘是 `<profile 目录>\bookmarks.tsv`，一行一条 `url\ttitle`——和历史同一套格式，
//! 少一层解析就少一处能炸的地方。

const std = @import("std");
const api = @import("api.zig");

const log = std.debug.print;

pub const max_entries = 256;
const max_file = 1 << 20;

// 文件读写走 C 的 stdio（这版 Zig 已经没有 @cImport，fs 也换成了要 Io 实例的新接口）
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fclose(f: *anyopaque) c_int;
extern "c" fn fread(ptr: [*c]u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fwrite(ptr: [*c]const u8, size: usize, n: usize, f: *anyopaque) usize;

const Ent = struct {
    url: api.Bounded(1024) = .{},
    title: api.Bounded(256) = .{},
};

var g_e: [max_entries]Ent = undefined;
var g_n: usize = 0;
var g_path_z: [512:0]u8 = undefined;
var g_path_len: usize = 0;
var g_dirty: usize = 0;

pub fn init(profile_dir: []const u8) void {
    g_n = 0;
    g_dirty = 0;
    g_path_len = 0;
    const p = std.fmt.bufPrint(g_path_z[0 .. g_path_z.len - 1], "{s}\\bookmarks.tsv", .{profile_dir}) catch return;
    g_path_z[p.len] = 0;
    g_path_len = p.len;
    load();
    log("[bm] 载入 {d} 条（{s}）\n", .{ g_n, p });
}

pub fn count() usize {
    return g_n;
}

pub fn at(i: usize) api.BookmarkEntry {
    var out = api.BookmarkEntry{};
    if (i >= g_n) return out;
    out.url.set(g_e[i].url.slice());
    out.title.set(g_e[i].title.slice());
    return out;
}

fn isWeb(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "http://") or std.mem.startsWith(u8, url, "https://");
}

/// 这个地址收过没有（外壳用它把按钮画成"已收藏"）
pub fn has(url: []const u8) bool {
    for (g_e[0..g_n]) |*e| {
        if (std.mem.eql(u8, e.url.slice(), url)) return true;
    }
    return false;
}

/// 收一条。已经在里面的会挪到最前并刷新标题（当作"重新收藏"）。
pub fn add(url: []const u8, title: []const u8) bool {
    if (url.len == 0 or !isWeb(url)) return false;

    var i: usize = 0;
    while (i < g_n) : (i += 1) {
        if (!std.mem.eql(u8, g_e[i].url.slice(), url)) continue;
        // 已经在最前就只刷新标题
        g_e[i].title.set(title);
        if (i != 0) {
            const keep = g_e[i];
            var k = i;
            while (k > 0) : (k -= 1) g_e[k] = g_e[k - 1];
            g_e[0] = keep;
        }
        g_dirty += 1;
        flush();
        return true;
    }

    if (g_n < max_entries) g_n += 1;
    var j = g_n - 1;
    while (j > 0) : (j -= 1) g_e[j] = g_e[j - 1];
    g_e[0] = .{};
    g_e[0].url.set(url);
    g_e[0].title.set(title);
    g_dirty += 1;
    flush();
    log("[bm] 收藏 {s}（共 {d} 条）\n", .{ url, g_n });
    return true;
}

/// 按下标删（外壳点卡片上的 ×）。
pub fn removeAt(i: usize) void {
    if (i >= g_n) return;
    var k = i;
    while (k + 1 < g_n) : (k += 1) g_e[k] = g_e[k + 1];
    g_n -= 1;
    g_dirty += 1;
    flush();
    log("[bm] 删除第 {d} 条（剩 {d}）\n", .{ i, g_n });
}

pub fn clear() void {
    g_n = 0;
    g_dirty += 1;
    flush();
    log("[bm] 已清空\n", .{});
}

pub fn flush() void {
    if (g_path_len == 0 or g_dirty == 0) return;
    g_dirty = 0;
    const path = g_path_z[0..g_path_len];
    const f = fopen(&g_path_z, "wb") orelse {
        log("[bm] 写盘失败（打不开 {s}）\n", .{path});
        return;
    };
    defer _ = fclose(f);
    for (g_e[0..g_n]) |*e| {
        var line: [1400]u8 = undefined;
        const l = std.fmt.bufPrint(&line, "{s}\t{s}\n", .{ e.url.slice(), e.title.slice() }) catch continue;
        if (fwrite(l.ptr, 1, l.len, f) != l.len) {
            log("[bm] 写入中断\n", .{});
            return;
        }
    }
}

fn load() void {
    if (g_path_len == 0) return;
    const f = fopen(&g_path_z, "rb") orelse return;
    defer _ = fclose(f);

    var buf: [max_file]u8 = undefined;
    const n = fread(&buf, 1, buf.len, f);
    var it = std.mem.splitScalar(u8, buf[0..n], '\n');
    while (it.next()) |raw| {
        var end = raw.len;
        while (end > 0 and raw[end - 1] == 13) end -= 1;
        const line = raw[0..end];
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const url = line[0..tab];
        if (!isWeb(url)) continue;
        if (g_n >= max_entries) break;
        g_e[g_n] = .{};
        g_e[g_n].url.set(url);
        g_e[g_n].title.set(line[tab + 1 ..]);
        g_n += 1;
    }
}

// ---------------------------------------------------------------- 单测

test "收藏：新收在最前、重复只留一条" {
    g_n = 0;
    g_path_len = 0;
    try std.testing.expect(add("https://a.example/", "A"));
    try std.testing.expect(add("https://b.example/", "B"));
    try std.testing.expectEqual(@as(usize, 2), count());
    try std.testing.expectEqualStrings("https://b.example/", at(0).url.slice());
    try std.testing.expect(has("https://a.example/"));

    // 再收 A：挪到最前，不新增，标题刷新
    try std.testing.expect(add("https://a.example/", "A2"));
    try std.testing.expectEqual(@as(usize, 2), count());
    try std.testing.expectEqualStrings("https://a.example/", at(0).url.slice());
    try std.testing.expectEqualStrings("A2", at(0).title.slice());
}

test "收藏：删除与非 web 地址" {
    g_n = 0;
    g_path_len = 0;
    try std.testing.expect(!add("about:blank", ""));
    try std.testing.expect(!add("", ""));
    try std.testing.expectEqual(@as(usize, 0), count());

    _ = add("https://a.example/", "A");
    _ = add("https://b.example/", "B");
    removeAt(0);
    try std.testing.expectEqual(@as(usize, 1), count());
    try std.testing.expectEqualStrings("https://a.example/", at(0).url.slice());
    removeAt(99); // 越界不该炸
    try std.testing.expectEqual(@as(usize, 1), count());
}