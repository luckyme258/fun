// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 历史记录：只管"记下来 + 存盘"，不认任何 UI 类型。
//!
//! 来源：**原样移植**自 QuickShark `zig/src/core/history.zig`
//! （E:\codes\QuickShark，Git 提交 fb1be4d），逻辑、数据结构、存盘格式、单测一条未改。
//! 唯一改动：`@import("qs-api")` → `@import("api.zig")`。
//!
//! 布局约定（外壳依赖它）：
//!   - `at(0)` 是**最新**一条，往后的下标越老；
//!   - 同一条 URL 只会出现一次，重复访问会把旧的挪到最前并刷新标题；
//!   - 只记 http/https，`about:blank`、`data:`、`file:` 这些不进来。
//!
//! 存盘是 `<profile 目录>\history.tsv`，一行一条 `url\ttitle`。为什么不用 JSON：
//! 这里不需要嵌套也不需要转义，TSV 少一层解析就少一处能炸的地方（标题里的
//! 反斜杠、引号都不用管；URL 里不会出现 tab）。

const std = @import("std");
const api = @import("api.zig");

// 文件读写走 C 的 stdio，不走 std.fs：这个 Zig 版本把 fs 换成了需要 Io 实例的新接口，
// 为了两个 fopen 去牵一整套 Io 不划算（也少一处跟着上游变的地方）。
// 这版 Zig 已经没有 @cImport 了（C 头要靠 translate-c 生成 .zig），
// 这里只有四个函数，直接 extern 声明比翻一个 8MB 的绑文件划算。
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fclose(f: *anyopaque) c_int;
extern "c" fn fread(ptr: [*c]u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fwrite(ptr: [*c]const u8, size: usize, n: usize, f: *anyopaque) usize;

const log = std.debug.print;

pub const max_entries = 512;
const max_file = 1 << 20;

const Ent = struct {
    url: api.Bounded(1024) = .{},
    title: api.Bounded(256) = .{},
};

var g_e: [max_entries]Ent = undefined;
var g_n: usize = 0;
/// 存盘路径（拼好一次，后面都用它；C 接口要 0 结尾，所以多留一个字节）
var g_path_z: [512:0]u8 = undefined;
var g_path_len: usize = 0;
/// 攒够几条再落盘，别每翻一页都写 100KB
var g_dirty: usize = 0;

pub fn init(profile_dir: []const u8) void {
    g_n = 0;
    g_dirty = 0;
    g_path_len = 0;
    const p = std.fmt.bufPrint(g_path_z[0 .. g_path_z.len - 1], "{s}\\history.tsv", .{profile_dir}) catch return;
    g_path_z[p.len] = 0;
    g_path_len = p.len;
    load();
    log("[hist] 载入 {d} 条（{s}）\n", .{ g_n, p });
}

pub fn count() usize {
    return g_n;
}

pub fn at(i: usize) api.HistoryEntry {
    var out = api.HistoryEntry{};
    if (i >= g_n) return out;
    out.url.set(g_e[i].url.slice());
    out.title.set(g_e[i].title.slice());
    return out;
}

fn isWeb(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "http://") or std.mem.startsWith(u8, url, "https://");
}

/// 记一次访问。`title` 可能还是空的（标题事件晚于导航完成），
/// 所以标题变了会再调一次，这里按 URL 去重、就地刷新。
pub fn record(url: []const u8, title: []const u8) void {
    if (url.len == 0 or !isWeb(url)) return;

    if (g_n > 0 and std.mem.eql(u8, g_e[0].url.slice(), url)) {
        if (!std.mem.eql(u8, g_e[0].title.slice(), title)) {
            g_e[0].title.set(title);
            g_dirty += 1;
            maybeSave();
        }
        return;
    }

    // 老条目先摘掉，免得同一个站点在列表里出现好几遍
    var i: usize = 1;
    while (i < g_n) : (i += 1) {
        if (!std.mem.eql(u8, g_e[i].url.slice(), url)) continue;
        var k = i;
        while (k + 1 < g_n) : (k += 1) g_e[k] = g_e[k + 1];
        g_n -= 1;
        break;
    }

    if (g_n < max_entries) g_n += 1;
    var j = g_n - 1;
    while (j > 0) : (j -= 1) g_e[j] = g_e[j - 1];
    g_e[0] = .{};
    g_e[0].url.set(url);
    g_e[0].title.set(title);
    g_dirty += 1;
    maybeSave();
}

pub fn clear() void {
    g_n = 0;
    g_dirty += 1;
    flush();
    log("[hist] 已清空\n", .{});
}

pub fn flush() void {
    if (g_path_len == 0 or g_dirty == 0) return;
    g_dirty = 0;
    const path = g_path_z[0..g_path_len];
    const f = fopen(&g_path_z, "wb") orelse {
        log("[hist] 写盘失败（打不开 {s}）\n", .{path});
        return;
    };
    defer _ = fclose(f);
    for (g_e[0..g_n]) |*e| {
        var line: [1400]u8 = undefined;
        const l = std.fmt.bufPrint(&line, "{s}\t{s}\n", .{ e.url.slice(), e.title.slice() }) catch continue;
        const wrote = fwrite(l.ptr, 1, l.len, f);
        if (wrote != l.len) {
            log("[hist] 写入中断（{d}/{d}）\n", .{ wrote, l.len });
            return;
        }
    }
}

fn maybeSave() void {
    if (g_dirty >= 5) flush();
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

test "记录去重与最新在前" {
    g_n = 0;
    g_path_len = 0;
    record("https://a.example/", "A");
    record("https://b.example/", "B");
    try std.testing.expectEqual(@as(usize, 2), count());
    try std.testing.expectEqualStrings("https://b.example/", at(0).url.slice());

    // 再访问 A：应该挪到最前，不新增
    record("https://a.example/", "A2");
    try std.testing.expectEqual(@as(usize, 2), count());
    try std.testing.expectEqualStrings("https://a.example/", at(0).url.slice());
    try std.testing.expectEqualStrings("A2", at(0).title.slice());
}

test "非 web 的地址不记" {
    g_n = 0;
    g_path_len = 0;
    record("about:blank", "");
    record("data:text/html,x", "");
    try std.testing.expectEqual(@as(usize, 0), count());
}