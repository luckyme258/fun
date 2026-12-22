# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0：给 main.zig 加 [ttfp] / [mem] 两个埋点（文件是 CRLF，Edit 工具按 LF 匹配会失败）。

一次性的补丁脚本，跑完即弃；所有替换都断言「恰好命中一次」，命中数不对就直接报错退出，
不会留下改了一半的文件。
"""
import io
import sys

PATH = r"E:\codes\fun\src\main.zig"

with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()


def sub(old, new, why):
    global src
    n = src.count(old)
    if n != 1:
        print("FAIL[%s]: 命中 %d 次" % (why, n))
        sys.exit(1)
    src = src.replace(old, new, 1)
    print("ok[%s]" % why)


# (a) Load 加 fetch_ms
sub(
    "    status: u32,\r\n};",
    "    status: u32,\r\n"
    "    // T24-0 取证：抓取那一段的墙钟（毫秒）。`[ttfp] net=` 就是它。\r\n"
    "    fetch_ms: i64 = 0,\r\n};",
    "Load.fetch_ms",
)

# (b) worker 记抓取耗时
sub(
    '    std.debug.print("[perf] 抓取 {d} ms status={d} bytes={d}\\n", .{ nowMs() - t_fetch, res.status, res.html.len });',
    '    res.fetch_ms = nowMs() - t_fetch;\r\n'
    '    std.debug.print("[perf] 抓取 {d} ms status={d} bytes={d}\\n", .{ res.fetch_ms, res.status, res.html.len });',
    "worker.fetch_ms",
)

# (c) startLoad：一次打开 = 一段账
sub(
    "    s.load_t0 = nowMs();\r\n",
    "    s.load_t0 = nowMs();\r\n"
    "    // T24-0：一次打开就是一段账。ttfp 的起点定在这里（用户按下去的那一刻），\r\n"
    "    // 三个计数器同时清零，后面 [ttfp]/[dom]/[atlas] 报的都是这一次的数。\r\n"
    "    g_ttfp_t0_ms = s.load_t0;\r\n"
    "    g_ttfp_net_ms = 0;\r\n"
    "    g_ttfp_js_ms = 0;\r\n"
    "    g_ttfp_armed = false;\r\n"
    "    page.resetDomStats();\r\n"
    "    s.font.resetStats();\r\n"
    "    s.small.resetStats();\r\n",
    "startLoad.reset",
)

# (d) ttfp 全局 + markTtfp
sub(
    "/// 结算「事件→像素」：滚轮消息进队 → 这一帧贴完的墙钟间隔。一个事件只结算一次。",
    "// ---------------------------------------------------------------- T24-0 埋点：首次可读\r\n"
    "//\r\n"
    "// 口径：open = `startLoad` 那一刻（用户按下去），pixel = 这一次加载的内容第一帧真的贴到窗口。\r\n"
    "// 为什么要 armed 这一道闸：startLoad 之后马上会画一帧，但那一帧画的还是**上一页**的像素；\r\n"
    "// 只有 `afterNavigate`（新文档已经建好）之后的第一帧才算数。\r\n"
    "// 为什么 GUI 里第一个 [ttfp] 的 js 恒为 0：首屏是脚本之前画的（host.defer_scripts），\r\n"
    "// 这正是要证的事 —— JS 一点都不能挡在可读性前面。脚本跑完再补一行 js-after-firstpixel。\r\n"
    "var g_ttfp_t0_ms: i64 = 0;\r\n"
    "var g_ttfp_net_ms: i64 = 0;\r\n"
    "var g_ttfp_js_ms: i64 = 0;\r\n"
    "var g_ttfp_armed: bool = false;\r\n"
    "\r\n"
    "fn markTtfp(s: *State) void {\r\n"
    "    if (!g_ttfp_armed) return;\r\n"
    "    g_ttfp_armed = false;\r\n"
    "    const t0 = g_ttfp_t0_ms;\r\n"
    "    g_ttfp_t0_ms = 0;\r\n"
    "    if (t0 == 0) return;\r\n"
    "    std.debug.print(\"[ttfp] open->pixel={d} js={d} net={d} ms\\n\", .{ nowMs() - t0, g_ttfp_js_ms, g_ttfp_net_ms });\r\n"
    "    // 字形缓存账跟第一帧同一时刻打：同一个页面、同一段账\r\n"
    "    const hit = s.font.hit + s.small.hit;\r\n"
    "    const miss = s.font.miss + s.small.miss;\r\n"
    "    const disk = s.font.disk + s.small.disk;\r\n"
    "    std.debug.print(\"[atlas] hit={d} miss={d} disk={d}\\n\", .{ hit, miss, disk });\r\n"
    "}\r\n"
    "\r\n"
    "/// 结算「事件→像素」：滚轮消息进队 → 这一帧贴完的墙钟间隔。一个事件只结算一次。",
    "ttfp.globals",
)

# (e) paintFull / paintContentOnly 出口处结算 ttfp
sub(
    "fn paintFull(s: *State) void {\r\n",
    "fn paintFull(s: *State) void {\r\n    defer markTtfp(s); // T24-0：整帧（含内容）贴完就是「可读」\r\n",
    "paintFull.defer",
)

sub(
    "fn paintContentOnly(s: *State) void {\r\n",
    "fn paintContentOnly(s: *State) void {\r\n    defer markTtfp(s); // T24-0：内容帧（纯贴带 / 刻录 / 兜底）任意一条出去都算可读\r\n",
    "paintContentOnly.defer",
)

# (f) afterNavigate：新文档就位，arm
sub(
    "    shell.history.record(currentUrl(s), s.host.captionText());\r\n",
    "    // T24-0：新文档已经建好，下一帧内容才算「这一次打开的像素」\r\n"
    "    g_ttfp_armed = true;\r\n"
    "    shell.history.record(currentUrl(s), s.host.captionText());\r\n",
    "afterNavigate.arm",
)

# (g) onLoaded：把抓取耗时接进 ttfp
sub(
    '    std.debug.print("[load] {s} status={d} bytes={d}\\n", .{ p.url, p.status, p.html.len });',
    '    g_ttfp_net_ms = p.fetch_ms;\r\n'
    '    std.debug.print("[load] {s} status={d} bytes={d}\\n", .{ p.url, p.status, p.html.len });',
    "onLoaded.net",
)

# (h) 脚本段：记 js 耗时并补一行
sub(
    "                const t_js = nowMs();\r\n"
    "                pg.runScripts(null);\r\n",
    "                const t_js = nowMs();\r\n"
    "                pg.runScripts(null);\r\n"
    "                g_ttfp_js_ms = nowMs() - t_js;\r\n"
    "                std.debug.print(\"[ttfp] js-after-firstpixel={d} ms\\n\", .{g_ttfp_js_ms});\r\n",
    "scripts.js",
)

# (i) 退出前打内存峰值
sub(
    "    shell.history.flush();\r\n    shell.bookmarks.flush();\r\n}",
    "    printPeakMem();\r\n"
    "    shell.history.flush();\r\n    shell.bookmarks.flush();\r\n}",
    "exit.mem",
)

# (j) 内存峰值实现（放在 sleepMs 之前）
sub(
    "fn sleepMs(ms: u32) void {",
    "// ---------------------------------------------------------------- T24-0 埋点：常驻内存\r\n"
    "//\r\n"
    "// 用 K32GetProcessMemoryInfo（kernel32 自 Win7 起就有），不额外链 psapi.lib。\r\n"
    "// 报 PeakWorkingSetSize：`docs/PERF-口径.md` 的 34.2 MB 预算量的就是这个数。\r\n"
    "const PROCESS_MEMORY_COUNTERS = extern struct {\r\n"
    "    cb: u32,\r\n"
    "    PageFaultCount: u32,\r\n"
    "    PeakWorkingSetSize: usize,\r\n"
    "    WorkingSetSize: usize,\r\n"
    "    QuotaPeakPagedPoolUsage: usize,\r\n"
    "    QuotaPagedPoolUsage: usize,\r\n"
    "    QuotaPeakNonPagedPoolUsage: usize,\r\n"
    "    QuotaNonPagedPoolUsage: usize,\r\n"
    "    PagefileUsage: usize,\r\n"
    "    PeakPagefileUsage: usize,\r\n"
    "};\r\n"
    "\r\n"
    "extern \"kernel32\" fn K32GetProcessMemoryInfo(h: ?*anyopaque, c: *PROCESS_MEMORY_COUNTERS, cb: u32) callconv(.winapi) i32;\r\n"
    "extern \"kernel32\" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;\r\n"
    "\r\n"
    "fn printPeakMem() void {\r\n"
    "    var mc: PROCESS_MEMORY_COUNTERS = std.mem.zeroes(PROCESS_MEMORY_COUNTERS);\r\n"
    "    mc.cb = @sizeOf(PROCESS_MEMORY_COUNTERS);\r\n"
    "    if (K32GetProcessMemoryInfo(GetCurrentProcess(), &mc, mc.cb) == 0) return;\r\n"
    "    std.debug.print(\"[mem] peak_rss={d} KB ws={d} KB\\n\", .{ mc.PeakWorkingSetSize / 1024, mc.WorkingSetSize / 1024 });\r\n"
    "}\r\n"
    "\r\n"
    "fn sleepMs(ms: u32) void {",
    "printPeakMem",
)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)

print("done")
