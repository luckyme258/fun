// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! fun 外壳契约层：外壳（UI/渲染）与内核（litehtml 文档 + QuickJS）之间唯一的公共面。
//!
//! 来源：移植自 QuickShark `zig/src/api.zig`（E:\codes\QuickShark，提交 fb1be4d）。
//! 原始设计意图（照抄它的规矩，因为它们是对的）：
//!   1. `src/shell/` 只 import 本文件和 core 暴露的接口，不直接碰内核内部类型；
//!   2. 内核侧不认识 Scene/Node/任何 UI 类型；
//!   3. 改结构先改接口，两边一起编译通过才算数。
//! 字符串一律用 `Bounded`（定长 + 长度）而不是切片：跨层传递时不牵扯谁负责释放。
//!
//! 与上游的差异（逐条可核对）：
//!   - `Command.switch_profile` 删除：那是 WebView2「一个进程只认一个 user data
//!     目录」的补丁接口，fun 自己管 profile 目录，不需要换进程。
//!   - `TabState.crashed` 改名为 `failed`：我们没有渲染子进程，崩的是文档加载/脚本。
//!   - `TabState.discarded` 保留但语义改成「标签存在、文档已卸载」。
//!   - 新增 `Command.scroll` / `hit_test`？没有——事件分发属于 T6，契约等 T6 再扩。
//!   - 其余（ChromeMetrics 数值、Bounded、Tab/HistoryEntry/BookmarkEntry/Download
//!     字段、Listener 三个回调）与上游一致，未做「优化」。

const std = @import("std");

/// 标签页句柄。0 保留给"无标签"。
pub const TabId = u32;

/// chrome 各段高度（设备像素，已乘 DPI）。网页区从 `total()` 之下开始。
/// 数值来自 QuickShark 在 1024×768 / 100% 缩放下的实调结果，别随手改。
pub const ChromeMetrics = struct {
    title_bar: i32 = 32,
    tab_strip: i32 = 36,
    toolbar: i32 = 44,

    pub fn total(self: ChromeMetrics) i32 {
        return self.title_bar + self.tab_strip + self.toolbar;
    }
};

pub const TabState = enum {
    /// 已发出导航，文档还没排版完
    loading,
    ready,
    /// 加载失败（网络错误、解析失败、脚本超时）
    failed,
    /// 被丢弃：标签还在，文档已卸载，切回来要重载
    discarded,
};

/// 一条标签的对外视图。字段都是值类型，UI 随便拷。
pub const Tab = struct {
    id: TabId = 0,
    url: Bounded(1024) = .{},
    title: Bounded(256) = .{},
    state: TabState = .ready,
    /// 能不能后退/前进（内核每次导航后回写）
    can_back: bool = false,
    can_forward: bool = false,

    /// 注意：必须取指针——`Tab` 按值传进来时，返回的切片会指向函数栈帧里的那份拷贝，
    /// 出去就变成悬垂指针（表现是标签标题全是乱码）。这条是 QuickShark 踩过的坑。
    pub fn displayTitle(self: *const Tab) []const u8 {
        if (self.title.slice().len > 0) return self.title.slice();
        if (self.url.slice().len > 0) return self.url.slice();
        return "新标签页";
    }
};

/// 一条历史记录。内核保证 `at(0)` 最新、同 URL 只出现一次，UI 直接按下标画。
pub const HistoryEntry = struct {
    url: Bounded(1024) = .{},
    title: Bounded(256) = .{},
};

/// 一条收藏。内核保证 `at(0)` 最新、同 URL 只出现一次。
pub const BookmarkEntry = struct {
    url: Bounded(1024) = .{},
    title: Bounded(256) = .{},
};

/// 下载项。`id` 由内核递增分配，UI 只用它来认领进度更新。
pub const Download = struct {
    id: u32 = 0,
    name: Bounded(256) = .{},
    /// 0..1，未知总量时为 -1
    progress: f32 = 0,
    done: bool = false,
    canceled: bool = false,
    path: Bounded(1024) = .{},
};

/// 定长字符串：写满即截断，永不分配。
pub fn Bounded(comptime cap: usize) type {
    return struct {
        const Self = @This();
        pub const capacity = cap;

        buf: [cap]u8 = undefined,
        len: usize = 0,

        pub fn set(self: *Self, s: []const u8) void {
            const n = @min(s.len, cap);
            @memcpy(self.buf[0..n], s[0..n]);
            self.len = n;
        }

        pub fn slice(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }
    };
}

/// UI 发给内核的动作。内核执行完不回值，状态变化走 `Listener` 回调。
pub const Command = union(enum) {
    navigate: []const u8,
    back,
    forward,
    reload,
    stop,
    new_tab: ?[]const u8,
    close_tab: TabId,
    select_tab: TabId,
};

/// 内核通知 UI 的回调。全部在 UI 线程上同步调用，可以直接 requestFrame。
pub const Listener = struct {
    ctx: ?*anyopaque = null,
    /// 标签集合或某条标签的标题/URL/状态变了
    on_tabs_changed: ?*const fn (ctx: ?*anyopaque) void = null,
    /// 下载开始或进度更新
    on_download: ?*const fn (ctx: ?*anyopaque, d: Download) void = null,
    /// 内核彻底起不来（初始化失败、内存不够）
    on_fatal: ?*const fn (ctx: ?*anyopaque, reason: []const u8) void = null,
};

test "Bounded 截断而不越界" {
    var b = Bounded(4){};
    b.set("abcdef");
    try std.testing.expectEqual(@as(usize, 4), b.slice().len);
    try std.testing.expectEqualStrings("abcd", b.slice());
}

test "chrome 高度求和" {
    const m = ChromeMetrics{};
    try std.testing.expectEqual(@as(i32, 112), m.total());
}