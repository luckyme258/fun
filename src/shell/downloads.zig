// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 下载项表：只维护"有哪些下载、进度多少、落哪"，不碰网络。
//!
//! 来源：**改造移植**自 QuickShark `zig/src/core/downloads.zig`
//! （E:\codes\QuickShark，Git 提交 fb1be4d）。
//! 原文件里约六成是 WebView2 的 COM 事件接收器（DownloadStartingHandler /
//! BytesReceivedChangedHandler / StateChangedHandler + 三张 vtable），那些全部丢弃。
//!
//! 保留下来的是与引擎无关的那部分，且语义未改：
//!   - `Dl` 记录字段、`max_dl = 16` 上限、`progressOf`（总量未知返回 -1）
//!   - `nameFromUri`（从 URL 末段取文件名，不 URL 解码——上游就这么做的，够用）
//!   - `dismiss` / `clearFinished` 的摘除策略（顺序不敏感，拿最后一个填坑）
//!   - `emit` 回调 + `count` / `at` 快照接口
//!
//! 与上游的差异（逐条可核对）：
//!   - 入口从 COM 回调改成三个显式函数 `begin` / `update` / `finish`。
//!     上游靠 `ICoreWebView2DownloadOperation` 指针认领事件，我们没有 COM，
//!     改成按 `id` 认领；表里存的不是 COM 指针而是纯计数器。
//!   - `dismiss` 里取消下载的 `op.lpVtbl.Cancel` 换成置 `canceled` 标记，
//!     真正的取消动作由内核（HTTP 层）在下一轮 pump 时读标记执行。
//!   - 不弹保存对话框、不猜默认目录：路径由调用方传入。

const std = @import("std");
const api = @import("api.zig");

pub const log = std.debug.print;

/// 同时跟踪的下载上限。超了只报事件不进步表（上游同上）。
pub const max_dl = 16;

const Dl = struct {
    used: bool = false,
    id: u32 = 0,
    name: api.Bounded(256) = .{},
    path: api.Bounded(1024) = .{},
    total: i64 = -1,
    got: i64 = 0,
    done: bool = false,
    canceled: bool = false,
};

/// 整齐的初始表（不用 `**` 展开：这个 Zig 版本对 `[N]T{x} ** N` 的空白解析很挑）
fn zeroTable() [max_dl]Dl {
    var t: [max_dl]Dl = undefined;
    for (&t) |*e| e.* = .{};
    return t;
}

var g_dl: [max_dl]Dl = zeroTable();
var g_used: usize = 0;
var g_next_id: u32 = 1;

/// 外壳装进来的回调。`null` 时只打日志，方便最小内核自测。
pub var emit: ?*const fn (d: api.Download) void = null;

pub fn pendingCount() usize {
    return g_used;
}

/// 下载表快照。外壳按 `count()/at(i)` 自己决定怎么展示，内核不认 UI 类型。
pub fn count() usize {
    return g_used;
}

pub fn at(i: usize) api.Download {
    const d = &g_dl[i];
    var out = api.Download{
        .id = d.id,
        .progress = progressOf(d),
        .done = d.done,
        .canceled = d.canceled,
    };
    out.name.set(d.name.slice());
    out.path.set(d.path.slice());
    return out;
}

/// 起一条下载，返回内核分配的 id（0 表示表满，调用方自己下但别指望进度）。
pub fn begin(name: []const u8, path: []const u8, total: i64) u32 {
    if (g_used >= max_dl) {
        log("[dl] 下载表满了（{d}），只放行不跟踪\n", .{max_dl});
        return 0;
    }
    const d = &g_dl[g_used];
    g_used += 1;
    d.* = .{ .used = true, .id = g_next_id, .total = total };
    g_next_id +%= 1;
    if (g_next_id == 0) g_next_id = 1; // 0 保留给"没跟踪"
    if (name.len == 0) d.name.set(nameFromUri(path)) else d.name.set(name);
    d.path.set(path);
    push(d);
    return d.id;
}

/// 进度更新。找不到 id 就静默（该条可能已被 dismiss）。
pub fn update(id: u32, got: i64, total: i64) void {
    const d = slotFor(id) orelse return;
    if (d.done) return;
    d.got = got;
    if (total > 0) d.total = total;
    push(d);
}

/// 结束。`ok = false` 时按"取消/中断"处理（上游把暂停、用户取消、断网统一归这里）。
pub fn finish(id: u32, ok: bool) void {
    const d = slotFor(id) orelse return;
    d.done = true;
    if (!ok) d.canceled = true;
    push(d);
}

/// 请求取消（外壳点了 ×）。真正的 I/O 中止由内核读这个标记。
pub fn cancel(id: u32) void {
    const d = slotFor(id) orelse return;
    if (d.done) return;
    d.canceled = true;
}

/// 从表里摘掉一项（UI 上点了 × 之后）。没结束的先打取消标记。
pub fn dismiss(id: u32) bool {
    for (g_dl[0..g_used], 0..) |*d, i| {
        if (d.id != id) continue;
        if (!d.done) d.canceled = true;
        // 顺序不敏感（UI 认 id 不认下标），所以直接拿最后一个填坑
        g_used -= 1;
        if (i != g_used) g_dl[i] = g_dl[g_used];
        g_dl[g_used] = .{};
        return true;
    }
    return false;
}

/// 清掉所有已结束（完成/失败）的项，正在下的留着。返回删了几条。
pub fn clearFinished() usize {
    var removed: usize = 0;
    var i: usize = 0;
    while (i < g_used) {
        const d = &g_dl[i];
        if (!d.done) {
            i += 1;
            continue;
        }
        g_used -= 1;
        if (i != g_used) g_dl[i] = g_dl[g_used];
        g_dl[g_used] = .{};
        removed += 1;
    }
    return removed;
}

/// 单测用：清空整表（上游没有这个函数，是我们加的最小清理口）。
pub fn reset() void {
    g_dl = zeroTable();
    g_used = 0;
}

fn slotFor(id: u32) ?*Dl {
    if (id == 0) return null;
    for (g_dl[0..g_used]) |*d| {
        if (d.id == id) return d;
    }
    return null;
}

fn push(d: *const Dl) void {
    const out = api.Download{
        .id = d.id,
        .progress = progressOf(d),
        .done = d.done,
        .canceled = d.canceled,
    };
    var o = out;
    o.name.set(d.name.slice());
    o.path.set(d.path.slice());
    if (emit) |f| f(o);
    log("[dl] id={d} {s} {d}/{d} done={} canceled={} path={s}\n", .{
        d.id, d.name.slice(), d.got, d.total, d.done, d.canceled, d.path.slice(),
    });
}

fn progressOf(d: *const Dl) f32 {
    if (d.done) return 1;
    if (d.total <= 0) return -1;
    const p = @as(f64, @floatFromInt(d.got)) / @as(f64, @floatFromInt(d.total));
    return @floatCast(@min(@max(p, 0), 1));
}

/// 从 uri 里取最后一段当文件名（没解码，够用）。
pub fn nameFromUri(uri: []const u8) []const u8 {
    var start: usize = 0;
    for (uri, 0..) |ch, i| {
        if (ch == '/' or ch == '\\' or ch == '?') start = i + 1;
    }
    return uri[start..];
}

// ---------------------------------------------------------------- 单测

test "下载：起一条、报进度、完成" {
    reset();
    emit = null;
    const id = begin("", "https://example.com/f.zip", 1000);
    try std.testing.expect(id != 0);
    try std.testing.expectEqualStrings("f.zip", at(0).name.slice());
    try std.testing.expectEqual(@as(f32, 0), at(0).progress);

    // 上游语义：`?` 也算分隔符，所以带查询串的 URL 只会取到最后一段（故意保留，未"修"）
    try std.testing.expectEqualStrings("a=1", nameFromUri("https://example.com/f.zip?a=1"));

    update(id, 500, 1000);
    try std.testing.expectEqual(@as(f32, 0.5), at(0).progress);

    finish(id, true);
    try std.testing.expect(at(0).done);
    try std.testing.expectEqual(@as(f32, 1), at(0).progress);
    try std.testing.expectEqual(@as(usize, 1), clearFinished());
    try std.testing.expectEqual(@as(usize, 0), count());
}

test "下载：总量未知返回 -1，摘除按 id 认不按顺序" {
    reset();
    emit = null;
    const a = begin("a.bin", "C:\\dl\\a.bin", -1);
    const b = begin("b.bin", "C:\\dl\\b.bin", 200);
    try std.testing.expectEqual(@as(f32, -1), at(0).progress);

    // 摘掉前面的 a，b 应该还在
    try std.testing.expect(dismiss(a));
    try std.testing.expectEqual(@as(usize, 1), count());
    try std.testing.expectEqual(b, at(0).id);
    update(b, 100, 200);
    try std.testing.expectEqual(@as(f32, 0.5), at(0).progress);

    // 不认识 id 不该炸
    _ = dismiss(9999);
    update(9999, 1, 2);
    finish(9999, true);
    try std.testing.expectEqual(@as(usize, 1), count());
}