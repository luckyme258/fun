// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 文档级脚本注入登记表：只管"要注入什么"，不碰标签生命周期。
//!
//! 来源：**改造移植**自 QuickShark `zig/src/core/scripts.zig`
//! （E:\codes\QuickShark，Git 提交 fb1be4d）。
//!
//! 保留（语义未改）：`max_scripts = 8`、`max_len = 8192`、静态双缓冲、
//! `register` 对同样脚本去重并返回已有下标、`get` 取回切片。
//!
//! 丢弃：`AddScriptToExecuteOnDocumentCreated` 的 COM 回调（vtable + addedInvoke +
//! `lastIdOk`）。那部分是 WebView2 的注册确认，我们自己在文档创建时按序 Eval
//! 一遍即可。
//!
//! 注意语义（上游记下的 WebView2 官方行为，对我们同样成立）：
//!   - 注册后从**下一个文档**开始生效，当前已排版的页面不会立刻执行；
//!   - 注入是永久的，要撤得显式移除；
//!   - 每条标签是独立文档，所以每条标签建文档时都要 apply 一次。

const std = @import("std");

pub const log = std.debug.print;

pub const max_scripts = 8;
pub const max_len = 8192;

var g_buf: [max_scripts][max_len]u8 = undefined;
var g_len: [max_scripts]usize = undefined;
var g_count: usize = 0;

pub fn count() usize {
    return g_count;
}

/// 注册一条注入脚本（拷贝进静态缓冲，调用方的切片可以马上失效）。
/// 已存在同样的脚本就不重复注册，返回它的下标。
pub fn register(js: []const u8) ?usize {
    for (g_buf[0..g_count], 0..) |*b, i| {
        if (std.mem.eql(u8, b[0..g_len[i]], js)) return i;
    }
    if (g_count >= max_scripts) {
        log("[script] 注入表满了（{d} 条），忽略\n", .{max_scripts});
        return null;
    }
    const i = g_count;
    g_len[i] = @min(js.len, max_len);
    @memcpy(g_buf[i][0..g_len[i]], js[0..g_len[i]]);
    g_count += 1;
    return i;
}

pub fn get(i: usize) []const u8 {
    if (i >= g_count) return "";
    return g_buf[i][0..g_len[i]];
}

/// 清空登记表（单测与"关掉所有用户脚本"用）。
pub fn clearAll() void {
    g_count = 0;
}

// ---------------------------------------------------------------- 单测

test "脚本登记：去重、上限、越界读空" {
    clearAll();
    const a = register("console.log(1)").?;
    const b = register("console.log(1)").?;
    try std.testing.expectEqual(a, b); // 重复注册不该新增
    try std.testing.expectEqual(@as(usize, 1), count());
    try std.testing.expectEqualStrings("console.log(1)", get(a));
    try std.testing.expectEqualStrings("", get(77)); // 越界读空，不炸

    // 填满：每条内容不同，否则会被 register 去重（去重是刻意的，不是 bug）
    var i: usize = 0;
    while (i < max_scripts) : (i += 1) {
        var buf: [16]u8 = undefined;
        const js = try std.fmt.bufPrint(&buf, "n={d}", .{i});
        _ = register(js);
    }
    try std.testing.expectEqual(@as(usize, max_scripts), count());
    try std.testing.expect(register("y") == null); // 满了返回 null
    clearAll();
    try std.testing.expectEqual(@as(usize, 0), count());
}