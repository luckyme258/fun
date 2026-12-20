// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 夹具（合成页面）生成器：bench 与 parse 对照实验共用一份，
//! 免得「测量用的页面」在两处各写一遍然后慢慢长歪。
//!
//! 字节目标对齐 T7-D 整页重建的 2.8 / 11.5 / 41.9 KB。

const std = @import("std");

pub const Fixture = struct {
    name: []const u8,
    target: usize,
    script: bool,
};

pub const fixtures = [_]Fixture{
    .{ .name = "s", .target = 2_800, .script = false },
    .{ .name = "m", .target = 11_500, .script = false },
    .{ .name = "l", .target = 41_900, .script = false },
    .{ .name = "script", .target = 4_200, .script = true },
};

/// 按字节目标撑一页。返回的切片挂在 page_allocator 上，进程退出前不回收（探针够用）。
pub fn buildPage(target: usize, with_script: bool) ![]const u8 {
    var b = std.Io.Writer.Allocating.init(std.heap.page_allocator);
    const w = &b.writer;

    try w.writeAll("<html><head><meta charset=\"utf-8\"><title>fun bench</title>");
    try w.writeAll(
        \\<style>
        \\  body { margin: 0; padding: 16px; font-family: Segoe UI; font-size: 16px; color: #1A1A1A; }
        \\  h1 { font-size: 26px; color: #23395B; margin: 0 0 12px 0; }
        \\  .card { border: 1px solid #C9CED8; background: #F4F6FA; padding: 10px; margin: 8px 0; }
        \\  .k { color: #7A4E00; font-weight: bold; }
        \\  .row { padding: 4px 0; border-bottom: 1px solid #E1E5EC; }
        \\  table { border-collapse: collapse; }
        \\  td { border: 1px solid #C9CED8; padding: 4px 8px; }
        \\</style></head><body>
        \\<h1>fun 性能夹具</h1>
        \\
    );

    var i: usize = 0;
    while (b.written().len < target and i < 20_000) : (i += 1) {
        if (i % 8 == 0) {
            try w.print(
                "<div class=\"card row\"><span class=\"k\">块 {d}</span> 这一块带表格，让布局有分层：</div>" ++
                    "<table><tr><td>列 A</td><td>列 B</td><td>列 C</td></tr><tr><td>{d}</td><td>{d}</td><td>{d}</td></tr></table>\n",
                .{ i, i, i * 3, i * 7 },
            );
        } else {
            try w.print(
                "<div class=\"card row\"><span class=\"k\">行 {d}</span> 一段用于测量的正文，混入 <b>粗体</b> 与 <i>斜体</i>，以及一个 <a href=\"#x{d}\">锚点</a>，模拟真实段落节奏。</div>\n",
                .{ i, i },
            );
        }
    }

    if (with_script) {
        try w.writeAll("<script>var s = 0; for (var i = 0; i < 20000; i++) { s += i; } window.__bench = s;</script>\n");
    }
    try w.writeAll("</body></html>\n");
    return b.written();
}
