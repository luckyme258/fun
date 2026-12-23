// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 外壳层出口。外部只通过这里看 `src/shell/`，不直接点文件名。
//!
//! 分层（照 QuickShark 定下的规矩）：
//!   api.zig       契约：Bounded / ChromeMetrics / Tab / Command / Listener
//!   history.zig   历史记录（TSV 落盘）
//!   bookmarks.zig 收藏夹（TSV 落盘）
//!   downloads.zig 下载项表（数据模型 + 进度，不含网络）
//!   scripts.zig   文档级脚本注入登记表
//!
//! 这一层**不认识** litehtml / QuickJS / D3D11，只认识 api.zig 里的类型；
//! 内核接上以后通过 `Command` 收指令、通过 `Listener` 回报状态。

pub const api = @import("api.zig");
pub const history = @import("history.zig");
pub const bookmarks = @import("bookmarks.zig");
pub const downloads = @import("downloads.zig");
pub const scripts = @import("scripts.zig");
pub const perfmon = @import("perfmon.zig");

test {
    _ = @import("api.zig");
    _ = @import("history.zig");
    _ = @import("bookmarks.zig");
    _ = @import("downloads.zig");
    _ = @import("scripts.zig");
    _ = @import("perfmon.zig");
}