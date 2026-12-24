// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! fun 浏览器主程序（v1 壳）。
//!
//! 这一层只做三件事：**工具栏怎么画、点了怎么办、网页从哪来**。
//! 排版/绘制在 `page`，网络在 `net`，历史/收藏落盘在 `shell`——这里一条都不重写。
//!
//! 三条设计决定：
//!   1. **网络在工作线程**。UI 线程只要碰 WinHTTP 就会卡住整个窗口，慢站上分不清
//!      「慢」和「卡死」。所以：UI 发请求 → 工作线程抓 + 转码 → PostMessage 回来
//!      → UI 线程才调 `nav.go`（解析必须留在主线程，它要碰 litehtml 的文档树）。
//!   2. **导航复用 `page.Nav`**：历史栈、后退不重解包、前进砍历史都已验过，
//!      这里只负责把「下载好的 HTML」喂给它的 resolver。
//!   3. **按钮无历史时变灰**，不隐藏：位置固定，鼠标不用找。

const std = @import("std");
const gfx = @import("gfx");
const win32 = @import("win32");
const page = @import("page");
const net = @import("net");
const shell = @import("shell");

const drawlist = gfx.drawlist;
const text = gfx.text;

// ---------------------------------------------------------------- 外观常量

/// 画布尺寸 = 真实客户区（建窗后才知道；屏幕小于设计值时必须让步）
var canvas_w: u32 = 1000;
var canvas_h: u32 = 700;
const toolbar_h: i32 = 40;
const btn: f32 = 28;
const btn_gap: f32 = 4;
const pad: f32 = 8;

// ---------------------------------------------------------------- 主题（深色模式）
//
// 配色**不写在代码里**：底色要纯黑还是深灰、字要多白，都是用户改
//   %LOCALAPPDATA%\fun\theme.conf
// 的事，改完重启 fun 生效。第一次运行自动生成一份带注释的默认值。
//
// 两条线要一起改，否则会出现「黑底黑字」：
//   1) 这里的 bgPage()  -- 页面底色 / 空白区
//   2) adapter 的 to_color_role() -- 网页里那些白底块、黑字（参数由 fun_theme_set 灌进去）
// 所以 theme 只有一份，两边都从它取值。

// 文件读写走 C stdio：这版 Zig 的 std.fs 要 Io 实例（见 src/shell/bookmarks.zig 的说明）
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fread(ptr: [*c]u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fwrite(ptr: [*c]const u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn fclose(f: *anyopaque) c_int;

extern fn fun_theme_set(dark: i32, bg_r: i32, bg_g: i32, bg_b: i32, fg_r: i32, fg_g: i32, fg_b: i32, mid: i32) void;

const Theme = struct {
    dark: bool = true,
    /// 页面底色。纯黑 #000000 / 深灰 #141619 / 浅灰 #2A2D33 随便填
    bg: drawlist.Color = .{ .r = 0x00, .g = 0x00, .b = 0x00, .a = 255 },
    /// 页面文字色
    fg: drawlist.Color = .{ .r = 0xF2, .g = 0xF4, .b = 0xF8, .a = 255 },
    /// 中间层次强度 0..100：浅灰卡片/色块保留多少层次，0 = 全压成一个色
    mid: u8 = 12,
};

var theme: Theme = .{};

const bg_page_light = drawlist.Color{ .r = 0xFF, .g = 0xFF, .b = 0xFF, .a = 255 };

fn bgPage() drawlist.Color {
    return if (theme.dark) theme.bg else bg_page_light;
}

/// `#RRGGBB` / `RRGGBB` -> Color；认不出就是 null（配置写错不崩，保留默认）
fn hexColor(s: []const u8) ?drawlist.Color {
    var v = std.mem.trim(u8, s, " \t\r");
    if (v.len > 0 and v[0] == '#') v = v[1..];
    if (v.len != 6) return null;
    const n = std.fmt.parseInt(u32, v, 16) catch return null;
    return .{
        .r = @intCast((n >> 16) & 0xFF),
        .g = @intCast((n >> 8) & 0xFF),
        .b = @intCast(n & 0xFF),
        .a = 255,
    };
}

/// 首次运行写一份默认配置，用户直接改这个文件就行，不用问人也不用重编
fn writeDefaultTheme(path: [:0]const u8) bool {
    const body =
        \\# fun 主题配置。改完重启 fun 生效。这一份是自动生成的，删了会再生成。
        \\
        \\# dark = 1 深色（默认）；dark = 0 关掉，页面回原始配色（白底黑字）
        \\dark = 1
        \\
        \\# 页面底色。对比度想要多高就填多深：
        \\#   纯黑   #000000   （对比度最高）
        \\#   深灰   #141619
        \\#   浅灰   #2A2D33
        \\bg = #000000
        \\
        \\# 页面文字色。底色深就用亮字，底色浅就调暗
        \\fg = #F2F4F8
        \\
        \\# 中间层次强度 0..100：浅灰卡片、色块之类保留多少层次感。
        \\# 调大 -> 这些块更亮、层次更清楚；调 0 -> 全压成底色，最"平"
        \\mid = 12
        \\
    ;
    const f = fopen(path.ptr, "wb") orelse return false;
    const wrote = fwrite(body.ptr, 1, body.len, f);
    _ = fclose(f);
    // 不能"打开了就算成"：盘满 / 只读重定向都可能写不全，日志会变成撒谎。
    return wrote == body.len;
}

/// 读 theme.conf 并灌给 adapter。任何一步失败都保留默认值，绝不因为配置写错而崩。
fn loadTheme(dir: []const u8) void {
    var pb: [700]u8 = undefined;
    // 这版 Zig 没有 bufPrintZ（只有 bufPrint / bufPrintSentinel），自己补 0 结尾，
    // 再取 sentinel 切片 —— 项目里别的路径拼接也都走 bufPrint。
    const pathb = std.fmt.bufPrint(&pb, "{s}\\theme.conf", .{dir}) catch return;
    if (pathb.len + 1 >= pb.len) return;
    pb[pathb.len] = 0;
    const path = pb[0..pathb.len :0];

    const f = fopen(path.ptr, "rb") orelse {
        const ok = writeDefaultTheme(path);
        if (ok) {
            std.debug.print("[theme] 首次运行，已生成默认配置 {s}\n", .{path});
        } else {
            std.debug.print("[theme] 配置写不进去（目录只读 / 权限不足？）{s} —— 本次用内置默认值，不影响使用\n", .{path});
        }
        applyTheme();
        dumpTheme(path);
        return;
    };

    var buf: [8192]u8 = undefined;
    const n = fread(&buf, 1, buf.len, f);
    _ = fclose(f);

    var it = std.mem.splitScalar(u8, buf[0..n], '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, k, "dark")) {
            theme.dark = !(v.len > 0 and v[0] == '0');
        } else if (std.mem.eql(u8, k, "bg")) {
            if (hexColor(v)) |c| theme.bg = c;
        } else if (std.mem.eql(u8, k, "fg")) {
            if (hexColor(v)) |c| theme.fg = c;
        } else if (std.mem.eql(u8, k, "mid")) {
            if (std.fmt.parseInt(u8, v, 10)) |m| {
                theme.mid = if (m > 100) 100 else m;
            } else |_| {}
        }
    }

    applyTheme();
    dumpTheme(path);
}

/// 把最终生效的参数报一行 —— 首次生成、读成功、读失败三条路径都调它。
/// 用户改完配置重启，靠这一行核对「到底读到了没有、用的是哪份文件、最终是什么值」。
fn dumpTheme(path: []const u8) void {
    std.debug.print("[theme] dark={} bg=#{X:0>2}{X:0>2}{X:0>2} fg=#{X:0>2}{X:0>2}{X:0>2} mid={d} ({s})\n", .{
        theme.dark, theme.bg.r, theme.bg.g, theme.bg.b, theme.fg.r, theme.fg.g, theme.fg.b, theme.mid, path,
    });
}

fn applyTheme() void {
    fun_theme_set(
        if (theme.dark) 1 else 0,
        theme.bg.r, theme.bg.g, theme.bg.b,
        theme.fg.r, theme.fg.g, theme.fg.b,
        theme.mid,
    );
}
/// 工具栏旧底色。T27 之后工具栏跟 bgPage() 同源，这个常量只在 dark=0 时才有意义（留作参考）
const chrome_bg = drawlist.Color{ .r = 0x22, .g = 0x25, .b = 0x2C, .a = 255 };
const btn_bg = drawlist.Color{ .r = 0x2A, .g = 0x2D, .b = 0x35, .a = 255 };
const btn_bg_off = drawlist.Color{ .r = 0x20, .g = 0x22, .b = 0x28, .a = 255 };
const ink_on = drawlist.Color{ .r = 0xE6, .g = 0xE8, .b = 0xEC, .a = 255 };
const ink_off = drawlist.Color{ .r = 0x55, .g = 0x59, .b = 0x62, .a = 255 };

/// 页面里「我们自己画的文字」（加载失败提示之类）的前景色。
/// dark=0 时主题回白底，近白色文字会白底白字，所以浅色下换成深色。
fn inkBody(strong: bool) drawlist.Color {
    if (theme.dark) return if (strong) ink_on else ink_off;
    return if (strong) ink_body_dark else ink_body_muted;
}
const ink_body_dark = drawlist.Color{ .r = 0x1E, .g = 0x21, .b = 0x26, .a = 255 };
const ink_body_muted = drawlist.Color{ .r = 0x5A, .g = 0x5F, .b = 0x68, .a = 255 };
const ink_star = drawlist.Color{ .r = 0xFF, .g = 0xC8, .b = 0x3C, .a = 255 };
const accent = drawlist.Color{ .r = 0x4A, .g = 0x8C, .b = 0xD8, .a = 255 };

// ---------------------------------------------------------------- 网络：工作线程

/// 一次下载的产物。工作线程填，UI 线程消费，**所有权整体移交**。
const Load = struct {
    url: []u8,
    html: []u8,
    ok: bool,
    /// 失败原因（给人看的一句话）
    why: []u8,
    status: u32,
    // T24-0 取证：抓取那一段的墙钟（毫秒）。`[ttfp] net=` 就是它。
    fetch_ms: i64 = 0,
};

var g_mu: std.atomic.Mutex = .unlocked;

/// 只有两个线程在极短的临界区里争这把锁（放/取一个指针），自旋比内核锁便宜
fn lockMu() void {
    while (!g_mu.tryLock()) std.atomic.spinLoopHint();
}
/// 工作线程做完放这儿；UI 线程收到消息后取走
var g_done: ?*Load = null;
/// 有没有请求在飞（一次只跑一个）
var g_busy: bool = false;

extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
extern "kernel32" fn GetEnvironmentVariableA(name: [*:0]const u8, b: [*]u8, n: u32) callconv(.winapi) u32;

/// 读一个环境变量；没设就是空串
fn envStr(name: [*:0]const u8, buf: []u8) []const u8 {
    const n = GetEnvironmentVariableA(name, buf.ptr, @intCast(buf.len));
    if (n == 0 or n >= buf.len) return "";
    return buf[0..n];
}

/// `FUN_SHOT=<path.bmp>`：画完第一帧就存图退出（无桌面的机器上核对像素用）
fn shotPath(buf: []u8) []const u8 {
    return envStr("FUN_SHOT", buf);
}

extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]const u16;

/// 命令行解析：`fun.exe [--log <path>] [url]`
///   --log <path>  把 stderr（所有 [load]/[page]/[jsnav] 日志）落到文件，桌面双击/跨会话启动也能查
///   url           要打开的地址（不带就空窗口）
const Args = struct { url: [1024]u8 = undefined, url_len: usize = 0, log: [512]u8 = undefined, log_len: usize = 0 };

fn parseArgs() Args {
    var out = Args{};
    const wide = std.mem.span(GetCommandLineW());
    // 切词：最多 8 个，每个自己一份 buf（地址/路径都在里面）
    var toks: [8][1024]u8 = undefined;
    var lens: [8]usize = undefined;
    var ntok: usize = 0;

    var i: usize = 0;
    // 跳过程序名
    if (wide.len > 0 and wide[0] == '"') {
        i = 1;
        while (i < wide.len and wide[i] != '"') i += 1;
        i += 1;
    } else {
        while (i < wide.len and wide[i] != ' ') i += 1;
    }
    while (i < wide.len and ntok < toks.len) {
        while (i < wide.len and wide[i] == ' ') i += 1;
        if (i >= wide.len) break;
        var w: []const u16 = undefined;
        if (wide[i] == '"') {
            i += 1;
            const s0 = i;
            while (i < wide.len and wide[i] != '"') i += 1;
            w = wide[s0..i];
            if (i < wide.len) i += 1;
        } else {
            const s0 = i;
            while (i < wide.len and wide[i] != ' ') i += 1;
            w = wide[s0..i];
        }
        const t = utf16ToUtf8(&toks[ntok], w);
        lens[ntok] = t.len;
        ntok += 1;
    }

    var k: usize = 0;
    while (k < ntok) : (k += 1) {
        const t = toks[k][0..lens[k]];
        if (std.mem.eql(u8, t, "--log")) {
            if (k + 1 < ntok) {
                k += 1;
                @memcpy(out.log[0..lens[k]], toks[k][0..lens[k]]);
                out.log_len = lens[k];
            }
            continue;
        }
        if (out.url_len == 0 and !std.mem.startsWith(u8, t, "--")) {
            @memcpy(out.url[0..lens[k]], toks[k][0..lens[k]]);
            out.url_len = lens[k];
        }
    }
    return out;
}

extern "kernel32" fn CreateFileW(
    name: [*:0]const u16,
    access: u32,
    share: u32,
    sa: ?*anyopaque,
    disposition: u32,
    flags: u32,
    tmpl: ?*anyopaque,
) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetStdHandle(which: u32, h: ?*anyopaque) callconv(.winapi) c_int;

/// 把 stderr 接到文件：之后所有 std.debug.print 都落盘（桌面启动没有控制台也能查）
fn initLog(path: []const u8) void {
    if (path.len == 0) return;
    var wbuf: [1024]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], path) catch return;
    wbuf[n] = 0;
    const h = CreateFileW(
        @ptrCast(&wbuf),
        0x4000_0000, // GENERIC_WRITE
        3, // FILE_SHARE_READ | FILE_SHARE_WRITE
        null,
        2, // CREATE_ALWAYS
        0x80, // FILE_ATTRIBUTE_NORMAL
        null,
    ) orelse return;
    _ = SetStdHandle(@bitCast(@as(i32, -12)), h); // STD_ERROR_HANDLE
}

/// 命令行第一个参数（跳过 exe 路径），当成要打开的 URL；没有就空串。
/// 支持带引号/不带引号，非 ASCII 直接按 UTF-8 交回（地址栏入口本来就会做补全）。
fn argUrl(buf: []u8) []const u8 {
    const wide = std.mem.span(GetCommandLineW());
    var i: usize = 0;
    // 跳过程序名（可能带引号）
    if (wide.len > 0 and wide[0] == '"') {
        i = 1;
        while (i < wide.len and wide[i] != '"') i += 1;
        i += 1;
    } else {
        while (i < wide.len and wide[i] != ' ') i += 1;
    }
    while (i < wide.len and wide[i] == ' ') i += 1;
    if (i >= wide.len) return "";
    const start = i;
    if (wide[i] == '"') {
        i += 1;
        const s = i;
        while (i < wide.len and wide[i] != '"') i += 1;
        return utf16ToUtf8(buf, wide[s..i]);
    }
    while (i < wide.len and wide[i] != ' ') i += 1;
    return utf16ToUtf8(buf, wide[start..i]);
}

/// UTF-16 → UTF-8 写进 buf，返回写入的切片（失败就是空串）
fn utf16ToUtf8(buf: []u8, w: []const u16) []const u8 {
    const n = std.unicode.utf16LeToUtf8(buf, w) catch return "";
    return buf[0..n];
}

/// 出图模式下是否已经就位（抓完页才画第一帧）
var s_shot_pending = false;

// ---------------------------------------------------------------- T24-0 埋点：常驻内存
//
// 用 K32GetProcessMemoryInfo（kernel32 自 Win7 起就有），不额外链 psapi.lib。
// 报 PeakWorkingSetSize：`docs/PERF-口径.md` 的 34.2 MB 预算量的就是这个数。
const PROCESS_MEMORY_COUNTERS = extern struct {
    cb: u32,
    PageFaultCount: u32,
    PeakWorkingSetSize: usize,
    WorkingSetSize: usize,
    QuotaPeakPagedPoolUsage: usize,
    QuotaPagedPoolUsage: usize,
    QuotaPeakNonPagedPoolUsage: usize,
    QuotaNonPagedPoolUsage: usize,
    PagefileUsage: usize,
    PeakPagefileUsage: usize,
};

extern "kernel32" fn K32GetProcessMemoryInfo(h: ?*anyopaque, c: *PROCESS_MEMORY_COUNTERS, cb: u32) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;

fn printPeakMem() void {
    var mc: PROCESS_MEMORY_COUNTERS = std.mem.zeroes(PROCESS_MEMORY_COUNTERS);
    mc.cb = @sizeOf(PROCESS_MEMORY_COUNTERS);
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), &mc, mc.cb) == 0) return;
    std.debug.print("[mem] peak_rss={d} KB ws={d} KB\n", .{ mc.PeakWorkingSetSize / 1024, mc.WorkingSetSize / 1024 });
}

/// 当前常驻集（字节）。切页记账用：导航开始取一次、首帧取一次，差值就是这页的净增。
fn readWsBytes() usize {
    var mc: PROCESS_MEMORY_COUNTERS = std.mem.zeroes(PROCESS_MEMORY_COUNTERS);
    mc.cb = @sizeOf(PROCESS_MEMORY_COUNTERS);
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), &mc, mc.cb) == 0) return 0;
    return mc.WorkingSetSize;
}

/// T28-A：本次导航开始时的 ws。切页泄漏（旧页资源没释放）会让 delta 一直为正。
var g_page_ws0: usize = 0;

fn sleepMs(ms: u32) void {
    Sleep(ms);
}

extern "user32" fn PostMessageW(h: ?win32.HWND, m: u32, w: usize, l: isize) callconv(.winapi) i32;

const UserAgent = "fun/0.1 (Zig; +https://github.com/luckyme258/fun)";

fn fetchPage(alloc: std.mem.Allocator, url: []const u8) *Load {
    var target = alloc.dupe(u8, url) catch unreachable;
    var hop: usize = 0;
    while (true) {
        const out = fetchOnce(alloc, target);
        // `<meta http-equiv="refresh" content="0;url=...">`：老站点/JS 壳页的跳转方式，跟两跳为止
        if (out.ok and hop < 2) {
            var nb: [1024]u8 = undefined;
            if (metaRefresh(out.html, &nb)) |next| {
                var jb: [1024]u8 = undefined;
                const abs: ?[]const u8 = if (net.url_join.hasScheme(next))
                    next
                else
                    net.url_join.join(&jb, target, next);
                if (abs) |a| {
                    if (alloc.dupe(u8, a)) |next_owned| {
                        alloc.free(target);
                        target = next_owned;
                        hop += 1;
                        alloc.free(out.url);
                        if (out.html.len > 0) alloc.free(out.html);
                        if (out.why.len > 0) alloc.free(out.why);
                        alloc.destroy(out);
                        continue;
                    } else |_| {}
                }
            }
        }
        alloc.free(target);
        return out;
    }
}

/// 扫 raw HTML 里的 meta refresh，返回 URL（没有就 null）。只看前 4 KB，够壳页用
fn metaRefresh(html: []const u8, out: []u8) ?[]const u8 {
    const head = html[0..@min(html.len, 4096)];
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, head, i, "http-equiv")) |p| {
        i = p + 10;
        const seg = head[p..@min(head.len, p + 300)];
        if (std.mem.indexOf(u8, seg, "refresh") == null) continue;
        const ui = std.mem.indexOf(u8, seg, "url=") orelse blk: {
            const ui2 = std.mem.indexOf(u8, seg, "URL=") orelse continue;
            break :blk ui2;
        };
        var v = seg[ui + 4 ..];
        if (v.len > 0 and (v[0] == '"' or v[0] == '\'')) {
            const q = v[0];
            v = v[1..];
            const e = std.mem.indexOfScalar(u8, v, q) orelse v.len;
            v = v[0..e];
        } else {
            const e = std.mem.indexOfAny(u8, v, "\"' >") orelse v.len;
            v = v[0..e];
        }
        v = std.mem.trim(u8, v, " \t\r\n");
        if (v.len == 0 or v.len > out.len) return null;
        @memcpy(out[0..v.len], v);
        return out[0..v.len];
    }
    return null;
}

fn fetchOnce(alloc: std.mem.Allocator, url: []const u8) *Load {
    const out = alloc.create(Load) catch unreachable;
    out.* = .{
        .url = alloc.dupe(u8, url) catch unreachable,
        .html = &.{},
        .ok = false,
        .why = &.{},
        .status = 0,
    };

    var resp = net.http.fetch(alloc, url, .{ .user_agent = UserAgent }) catch |e| {
        out.why = std.fmt.allocPrint(alloc, "网络请求失败：{s}（系统码 {d}）", .{ @errorName(e), net.http.last_error }) catch &.{};
        return out;
    };
    defer resp.deinit();
    out.status = resp.status;

    // 字符集：先看响应头，再看 <meta>，都没有按 UTF-8。GBK 站全靠这一步
    const cs = net.encoding.decide(resp.bytes, resp.charset);
    out.html = net.encoding.toUtf8(alloc, resp.bytes, cs) catch |e| {
        out.why = std.fmt.allocPrint(alloc, "解码失败（{s}，按 {s} 解）", .{ @errorName(e), cs.label() }) catch &.{};
        return out;
    };
    out.ok = resp.status >= 200 and resp.status < 400 and out.html.len > 0;
    if (!out.ok and out.why.len == 0) {
        out.why = std.fmt.allocPrint(alloc, "服务器返回 {d}", .{resp.status}) catch &.{};
    }
    // 排障用：把解出来的 HTML 落盘看一眼（`FUN_DUMP=<path>`，产品路径不设就是空操作）
    {
        var dbuf: [1024]u8 = undefined;
        const dp = envStr("FUN_DUMP", &dbuf);
        if (dp.len > 0 and out.html.len > 0) {
            gfx.writeFile(dp, out.html) catch {};
        }
    }
    return out;
}

const Job = struct { hwnd: win32.HWND, url: []u8 };

fn worker(j: Job) void {
    const alloc = std.heap.page_allocator;
    const t_fetch = nowMs();
    const res = fetchPage(alloc, j.url);
    res.fetch_ms = nowMs() - t_fetch;
    std.debug.print("[perf] 抓取 {d} ms status={d} bytes={d}\n", .{ res.fetch_ms, res.status, res.html.len });
    alloc.free(j.url);

    lockMu();
    if (g_done) |old| { // 上一份还没被取走（不该发生）：丢掉，别泄漏
        alloc.free(old.url);
        if (old.html.len > 0) alloc.free(old.html);
        if (old.why.len > 0) alloc.free(old.why);
        alloc.destroy(old);
    }
    g_done = res;
    g_mu.unlock();

    _ = PostMessageW(j.hwnd, if (res.ok) win32.WM_APP_LOADED else win32.WM_APP_FAILED, 0, 0);
}

fn startLoad(alloc: std.mem.Allocator, s: *State, url: []const u8) void {
    // 复盘入口：日志里必须能看见「用户去了哪一页」。之前只有 [perf] 抓取耗时、
    // 没有 URL，事后完全无法还原他看过什么。
    std.debug.print("[nav] {s}\n", .{url});
    if (g_busy) return; // 一次只跑一个
    page.host_mod.setMeasurePhase(1); // 抓取/解析/布局都算 open
    const hwnd = s.hwnd orelse return;
    const copy = alloc.dupe(u8, url) catch return;
    g_busy = true;
    s.loading = true;
    s.load_t0 = nowMs();
    // T24-0：一次打开就是一段账。ttfp 的起点定在这里（用户按下去的那一刻），
    // 三个计数器同时清零，后面 [ttfp]/[dom]/[atlas] 报的都是这一次的数。
    g_ttfp_t0_ms = s.load_t0;
    g_page_ws0 = readWsBytes();
    g_ttfp_net_ms = 0;
    g_ttfp_js_ms = 0;
    g_ttfp_armed = false;
    page.resetDomStats();
    text.resetAtlasStats();
    s.progress = 0.08;
    s.progress_done_at = 0;
    s.hist_open = false;
    s.chrome_dirty = true;
    { s.content_dirty = true; s.scroll_only = false; }
    const t = std.Thread.spawn(.{}, worker, .{Job{ .hwnd = hwnd, .url = copy }}) catch {
        alloc.free(copy);
        g_busy = false;
        s.loading = false;
        return;
    };
    t.detach();
}

// ---------------------------------------------------------------- 状态

const State = struct {
    list: *drawlist.DrawList,
    r: *gfx.Renderer,
    host: *page.Host,
    nav: *page.Nav,
    addr: *page.Address,
    font: *text.TextSystem,
    small: *text.TextSystem,
    atlas: *text.Atlas,
    atlas_bound: bool = false,
    hwnd: ?win32.HWND = null,

    /// `FUN_FRAME=1`：每帧打印 build / submit / present 分段耗时（交互延迟归因用）
    frame_trace: bool = false,
    a3_flushed: bool = false,
    a3_last_flush_ns: i64 = 0,
    /// 窗口上当前显示的是哪个滚动位置（-1 = 没有可信的内容帧）。
    shown_scroll: i32 = -1,
    /// 滚动上屏用的 CPU 侧环形像素带（2 屏高）。**窗口像素的唯一真值就是它**。
    /// D3D 的 RT 只当刻录机：刻完立刻读回带里，RT 里剩什么内容从不被信任。
    shadow: []u8 = &.{},
    shadow_w: i32 = 0,
    /// 环形带总行数 = 2 × 内容区高
    shadow_h: i32 = 0,
    /// 已刻录的内容行区间 [shadow_lo, shadow_hi)；空区间时 shadow_valid = false
    shadow_lo: i32 = 0,
    shadow_hi: i32 = 0,
    shadow_valid: bool = false,
    /// 环形带里「可见第 0 行」落在哪一槽位（= (scroll - shadow_lo) mod shadow_h）
    shadow_top: i32 = 0,
    /// 上一次上屏的 scroll_y（-1 = 没有可信的内容帧）
    shadow_scroll: i32 = -1,
    /// 这一帧的脏只来自滚动（WG 滚轮）。只有它为真时才允许走「零 GPU 纯贴图」。
    scroll_only: bool = false,
    /// 本帧内容绘制的裁剪（null = 整个内容区）。
    /// 滚动帧把它收窄到「新露出的那一条」：litehtml/适配层会跳过条带外的元素，
    /// 绘制成本从 O(视口图元) 降到 O(条带图元) —— 面积比 H/|dy| ≈ 9 倍。
    draw_clip: ?page.zf.fun_rect = null,
    content_dirty: bool = true,
    chrome_dirty: bool = true,
    loading: bool = false,
    /// 历史下拉是否展开
    hist_open: bool = false,
    /// 悬停中的链接矩形（视口坐标 x/y/w/h）；null = 没悬停
    hover: ?[4]f32 = null,
    /// 点击反馈：落点 + 起始毫秒（0 = 无）
    flash_x: f32 = 0,
    flash_y: f32 = 0,
    flash_t0: i64 = 0,
    /// 首屏已经上屏、这页的脚本还没跑（主循环空闲时补上）
    script_pending: bool = false,
    /// 加载进度 0..1：按经过时间推进（不是假的阶段计数），完成后收起
    progress: f32 = 0,
    load_t0: i64 = 0,
    progress_done_at: i64 = 0,
    mode: enum { dxgi, gdi } = .gdi,
};

var st: State = undefined;
/// 建窗时消息会立刻打进来，那时 st 还没挂好
var g_ready = false;
/// 上一帧贴完的时刻（ns）。0 = 没有上一帧，下一帧不用等。
/// 只用来限帧：脏了也不能以 230 fps 空转画同一个画面（见 tickProgress 的注释）。
var g_last_frame_ns: i64 = 0;

/// 最近一条滚轮消息到达的单调时刻（ns）。0 = 没有待结算的交互。
/// 延迟只能这么量：量 total 是自欺，量「事件→像素」才是用户感知的那个数。
var g_msg_ns: i64 = 0;

/// `nav` 的 resolver：只认「刚下载好的这一份」
var g_pre: ?*Load = null;

fn resolver(ctx: ?*anyopaque, url: []const u8) ?[]const u8 {
    _ = ctx;
    const p = g_pre orelse return null;
    if (!std.mem.eql(u8, p.url, url)) return null;
    return p.html;
}

// ---------------------------------------------------------------- 工具栏几何

fn wf() f32 {
    return @floatFromInt(canvas_w);
}

fn chromeRect() drawlist.Rect {
    return .{ .x = 0, .y = 0, .w = wf(), .h = @floatFromInt(toolbar_h) };
}

/// 右起第 index 个按钮的 x（0 = 最右）
fn rightBtnX(index: usize) f32 {
    return wf() - pad - (btn + btn_gap) * @as(f32, @floatFromInt(index + 1)) + btn_gap;
}

fn backRect() drawlist.Rect {
    return .{ .x = pad, .y = (toolbar_h - btn) / 2, .w = btn, .h = btn };
}
fn forwardRect() drawlist.Rect {
    return .{ .x = pad + btn + btn_gap, .y = (toolbar_h - btn) / 2, .w = btn, .h = btn };
}
fn addressRect() drawlist.Rect {
    const x0 = pad + (btn + btn_gap) * 2;
    const x1 = rightBtnX(2);
    return .{ .x = x0, .y = 6, .w = @max(80, x1 - x0 - 8), .h = @floatFromInt(toolbar_h - 12) };
}
fn starRect() drawlist.Rect {
    return .{ .x = rightBtnX(2), .y = (toolbar_h - btn) / 2, .w = btn, .h = btn };
}
fn histRect() drawlist.Rect {
    return .{ .x = rightBtnX(1), .y = (toolbar_h - btn) / 2, .w = btn, .h = btn };
}
fn dlRect() drawlist.Rect {
    return .{ .x = rightBtnX(0), .y = (toolbar_h - btn) / 2, .w = btn, .h = btn };
}

fn contentRect() drawlist.Rect {
    return .{
        .x = 0,
        .y = @floatFromInt(toolbar_h),
        .w = wf(),
        .h = @as(f32, @floatFromInt(canvas_h)) - @as(f32, @floatFromInt(toolbar_h)),
    };
}

fn contentRectZ() page.zf.fun_rect {
    return .{ .x = 0, .y = toolbar_h, .w = @as(i32, @intCast(canvas_w)), .h = @as(i32, @intCast(canvas_h)) - toolbar_h };
}

fn inRect(r: drawlist.Rect, x: f32, y: f32) bool {
    return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h;
}

fn histPanelRect() drawlist.Rect {
    const w: f32 = 460;
    const h: f32 = 320;
    return .{ .x = wf() - pad - w, .y = @floatFromInt(toolbar_h + 4), .w = w, .h = h };
}

const hist_row_h: f32 = 26;
const hist_pad: f32 = 8;

/// 历史面板里第几行（点在面板外返回 null）
fn histRowAt(s: *State, x: f32, y: f32) ?usize {
    if (!s.hist_open) return null;
    const p = histPanelRect();
    if (!inRect(p, x, y)) return null;
    const inner_y = y - (p.y + hist_pad);
    if (inner_y < 0) return null;
    const row: usize = @intFromFloat(inner_y / hist_row_h);
    if (row >= shell.history.count()) return null;
    return row;
}

const Hit = enum { none, back, forward, star, hist, download, address, content };

fn hitTest(x: f32, y: f32) Hit {
    if (y < @as(f32, @floatFromInt(toolbar_h))) {
        if (inRect(backRect(), x, y)) return .back;
        if (inRect(forwardRect(), x, y)) return .forward;
        if (inRect(addressRect(), x, y)) return .address;
        if (inRect(starRect(), x, y)) return .star;
        if (inRect(histRect(), x, y)) return .hist;
        if (inRect(dlRect(), x, y)) return .download;
        return .none;
    }
    return .content;
}

// ---------------------------------------------------------------- 绘制

fn paintButton(s: *State, r: drawlist.Rect, glyph: []const u8, enabled: bool, ink_override: ?drawlist.Color) void {
    const bg = if (enabled) btn_bg else btn_bg_off;
    const ink = ink_override orelse if (enabled) ink_on else ink_off;
    s.list.fillRoundRect(r.x, r.y, r.w, r.h, 6, bg) catch {};
    const ascend = s.small.face.ascent();
    const tw = s.small.measure(glyph) catch 0;
    const bx = r.x + (r.w - tw) / 2;
    const by = r.y + (r.h - s.small.face.lineHeight()) / 2 + ascend;
    _ = s.small.appendRun(s.list, s.r.ctx, glyph, bx, by, ink) catch {};
}

fn currentUrl(s: *State) []const u8 {
    if (s.nav.entries.items.len == 0) return "";
    return s.nav.entries.items[s.nav.idx].url;
}

fn paintHistoryPanel(s: *State) void {
    const outer = histPanelRect();
    s.list.fillRoundRect(outer.x, outer.y, outer.w, outer.h, 8, btn_bg) catch {};
    s.list.strokeRoundRect(outer.x, outer.y, outer.w, outer.h, 8, 1, accent) catch {};

    const n = shell.history.count();
    if (n == 0) {
        const by = outer.y + 16 + s.small.face.ascent();
        _ = s.small.appendRun(s.list, s.r.ctx, "还没有历史记录", outer.x + 14, by, ink_off) catch {};
        return;
    }
    const max_rows: usize = @intFromFloat((outer.h - hist_pad * 2) / hist_row_h);
    const rows = @min(n, max_rows);
    var i: usize = 0;
    while (i < rows) : (i += 1) {
        const e = shell.history.at(i);
        var line = e.url.slice();
        if (line.len > 56) line = line[0..56];
        const y = outer.y + hist_pad + @as(f32, @floatFromInt(i)) * hist_row_h;
        const by = y + (hist_row_h - s.small.face.lineHeight()) / 2 + s.small.face.ascent();
        const ink = if (i == 0) ink_on else ink_off;
        _ = s.small.appendRun(s.list, s.r.ctx, line, outer.x + 14, by, ink) catch {};
    }
}

fn paintChrome(s: *State) void {
    const cr = chromeRect();
    // T27：工具栏底色跟页面底色同源 —— 三层（页面 / 工具栏 / 系统标题栏）一个色，
    // 才不会出现「黑页面 + 灰一条 + 灰标题栏」。按钮和地址栏自己带更亮的底，仍然分得清。
    s.list.fillRect(cr.x, cr.y, cr.w, cr.h, bgPage()) catch {};

    paintButton(s, backRect(), "\u{2190}", s.nav.canBack(), null);
    paintButton(s, forwardRect(), "\u{2192}", s.nav.canForward(), null);

    // 框和边由 Address 自己画（专注态还会换成强调色），这里只把它的位置给它
    s.addr.draw(s.list, s.font, s.r.ctx, addressRect(), s.addr.editing);

    const url = currentUrl(s);
    const starred = url.len > 0 and shell.bookmarks.has(url);
    paintButton(s, starRect(), if (starred) "\u{2605}" else "\u{2606}", true, if (starred) ink_star else null);
    paintButton(s, histRect(), "\u{2261}", true, null);
    paintButton(s, dlRect(), "\u{2193}", true, null);

    if (s.loading or s.progress_done_at != 0) {
        const bar = addressRect();
        const w = @max(3.0, bar.w * s.progress);
        s.list.fillRect(bar.x, @floatFromInt(toolbar_h - 2), w, 3, accent) catch {};
    }
    if (s.hist_open) paintHistoryPanel(s);
}

fn paintContent(s: *State) void {
    page.host_mod.setMeasurePhase(2);
    defer page.host_mod.setMeasurePhase(1);
    const cr = contentRect();
    const clip = s.draw_clip orelse contentRectZ();
    s.list.fillRect(
        @floatFromInt(clip.x),
        @floatFromInt(clip.y),
        @floatFromInt(clip.w),
        @floatFromInt(clip.h),
        bgPage(),
    ) catch {};
    if (s.nav.current()) |p| {
        _ = p.draw(clip);
        // 一个像素都没排出来：这页基本靠 JS 现算。别留白屏，说清楚
        if (p.maxScroll() <= 0) {
            const lh = s.small.face.lineHeight();
            var by = cr.y + 28 + s.small.face.ascent();
            _ = s.small.appendRun(s.list, s.r.ctx, "这一页没有可显示的内容", cr.x + 24, by, inkBody(true)) catch {};
            by += lh * 1.6;
            _ = s.small.appendRun(s.list, s.r.ctx, "常见原因：整页靠脚本现算、网站返回了验证页、或这页要登录才能看", cr.x + 24, by, inkBody(false)) catch {};
            by += lh * 1.5;
            _ = s.small.appendRun(s.list, s.r.ctx, "按 F5 重试；地址不对就 Ctrl+L 重输，或把这个标题丢进必应搜", cr.x + 24, by, inkBody(false)) catch {};
        }
    }
    paintHoverFlash(s);
}

/// 图集 SRV 是懒建的（第一次 flush 才有），所以每帧提交前补挂；挂上就不再动。
fn syncAtlas(s: *State) void {
    if (s.atlas_bound) return;
    if (s.atlas.srv) |srv| {
        s.r.attachTexture(0, srv);
        s.atlas_bound = true;
    }
}

/// 返回 present 本身的耗时（纳秒）。
/// GDI 分支没有 swapchain，真实成本是 readback + BitBlt；此前这里直接 return 0，
/// 导致 FUN_FRAME 的 present 恒为 0、8~9 ms 上屏成本被记到盲区。现改为实测。
fn presentShown(s: *State, rect: page.zf.fun_rect) i64 {
    switch (s.mode) {
        .dxgi => return s.r.present(),
        .gdi => {
            const t = gfx.nowNs();
            // 先夹到画布内：调用方给的可能越界（比如内容区比画布高）
            const cw: i32 = @intCast(canvas_w);
            const chh: i32 = @intCast(canvas_h);
            const rx0 = std.math.clamp(rect.x, 0, cw);
            const ry0 = std.math.clamp(rect.y, 0, chh);
            const rx1 = std.math.clamp(rect.x + rect.w, 0, cw);
            const ry1 = std.math.clamp(rect.y + rect.h, 0, chh);
            const rw = rx1 - rx0;
            const rh = ry1 - ry0;
            if (rw <= 0 or rh <= 0) return 0;

            // 整窗才值得整屏搬；否则只回读、只贴变化矩形
            const full = rw == cw and rh == chh;
            const buf: []u8 = if (full)
                (s.r.readback(std.heap.page_allocator) catch return 0)
            else
                (s.r.readbackRect(std.heap.page_allocator, rx0, ry0, rw, rh) catch return 0);
            const t_rb = gfx.nowNs();
            defer std.heap.page_allocator.free(buf);
            if (buf.len > 0) {
                const uw: u32 = @intCast(rw);
                const uh: u32 = @intCast(rh);
                if (s.hwnd) |hw| {
                    if (full) {
                        win32.blitRgba(hw, buf, uw, uh);
                    } else {
                        win32.blitRgbaAt(hw, buf, uw, uh, rx0, ry0);
                    }
                }
            }
            const t_bl = gfx.nowNs();
            if (s.frame_trace) {
                std.debug.print("[present] {s} readback={d:.2} blit={d:.2} ms\n", .{
                    if (full) "full" else "rect",
                    @as(f64, @floatFromInt(t_rb - t)) / 1_000_000.0,
                    @as(f64, @floatFromInt(t_bl - t_rb)) / 1_000_000.0,
                });
            }
            return t_bl - t;
        },
    }
}

/// `FUN_FRAME=1` 时打印一帧的分段耗时（build / submit / present / total，单位 ms）。
fn traceFrame(kind: []const u8, t0: i64, t1: i64, t2: i64, tp: i64, t3: i64) void {
    std.debug.print("[frame] {s} build={d:.2} submit={d:.2} present={d:.2} total={d:.2} ms\n", .{
        kind,
        @as(f64, @floatFromInt(t1 - t0)) / 1_000_000.0,
        @as(f64, @floatFromInt(t2 - t1)) / 1_000_000.0,
        @as(f64, @floatFromInt(tp)) / 1_000_000.0,
        @as(f64, @floatFromInt(t3 - t0)) / 1_000_000.0,
    });
}

// ---- [bin] 自证：三个输出目录并存（zig-out / zig-out-fast / zig-out-t24），
// 日志必须自己说明数据出自哪份二进制，不靠人去查目录。----
const FILETIME = extern struct { dwLowDateTime: u32, dwHighDateTime: u32 };
const SYSTEMTIME = extern struct {
    wYear: u16,
    wMonth: u16,
    wDayOfWeek: u16,
    wDay: u16,
    wHour: u16,
    wMinute: u16,
    wSecond: u16,
    wMilliseconds: u16,
};
extern "kernel32" fn GetModuleFileNameW(h: ?*anyopaque, buf: [*]u16, n: u32) u32;
extern "kernel32" fn GetFileTime(h: ?*anyopaque, c: ?*FILETIME, a: ?*FILETIME, w: *FILETIME) i32;
extern "kernel32" fn GetFileSize(h: ?*anyopaque, hi: ?*u32) u32;
extern "kernel32" fn FileTimeToSystemTime(ft: *const FILETIME, st: *SYSTEMTIME) i32;
extern "kernel32" fn CloseHandle(h: ?*anyopaque) i32;

fn printBinIdentity() void {
    var wbuf: [512]u16 = undefined;
    const n = GetModuleFileNameW(null, &wbuf, wbuf.len);
    if (n == 0) return;
    var ubuf: [1024]u8 = undefined;
    const un = std.unicode.utf16LeToUtf8(&ubuf, wbuf[0..@intCast(n)]) catch return;
    const path = ubuf[0..un];
    // 0x80000000 = GENERIC_READ, 1/3/3 = share all, 3 = OPEN_EXISTING, 0x80 = NORMAL
    var wpath: [512]u16 = undefined;
    const wn = std.unicode.utf8ToUtf16Le(wpath[0 .. wpath.len - 1], path) catch return;
    wpath[wn] = 0;
    const h = CreateFileW(@ptrCast(&wpath[0]), 0x80000000, 7, null, 3, 0x80, null) orelse {
        std.debug.print("[bin] path={s} mtime_utc=? bytes=?\n", .{path});
        return;
    };
    defer _ = CloseHandle(h);
    var bft: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };
    var bst: SYSTEMTIME = .{ .wYear = 0, .wMonth = 0, .wDayOfWeek = 0, .wDay = 0, .wHour = 0, .wMinute = 0, .wSecond = 0, .wMilliseconds = 0 };
    const size = GetFileSize(h, null);
    if (GetFileTime(h, null, null, &bft) != 0 and FileTimeToSystemTime(&bft, &bst) != 0) {
        std.debug.print("[bin] path={s} mtime_utc={d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2} bytes={d}\n", .{
            path, bst.wYear, bst.wMonth, bst.wDay, bst.wHour, bst.wMinute, bst.wSecond, size,
        });
    } else {
        std.debug.print("[bin] path={s} mtime_utc=? bytes={d}\n", .{ path, size });
    }
}

fn paintFull(s: *State) void {
    defer markTtfp(s); // T24-0：整帧（含内容）贴完就是「可读」
    const tr = s.frame_trace;
    const t0 = if (tr) gfx.nowNs() else 0;
    s.list.reset(bgPage());
    text.resetGlyphCount();
    paintContent(s);
    if (s.frame_trace) {
        text.printRasterStats();
        page.host_mod.printHostStats(); // [measure]/[host] 与 [glyph] 同一调用点
    }
    // A3：第一帧画出字形之后落盘一次，此后每 ≥2 s 空闲兜一次（契约 §6 R3：不许边栅格边写）
    if (text.diskPuts() > 0) {
        const now_ns = gfx.nowNs();
        if (!s.a3_flushed or now_ns - s.a3_last_flush_ns >= 2 * std.time.ns_per_s) {
            s.a3_flushed = true;
            s.a3_last_flush_ns = now_ns;
            _ = text.flushAllDisks();
        }
    }
    paintChrome(s);
    syncAtlas(s);
    const t1 = if (tr) gfx.nowNs() else 0;
    s.r.clear(bgPage());
    s.r.submitList(s.list);
    const t2 = if (tr) gfx.nowNs() else 0;
    const tp = presentShown(s, .{ .x = 0, .y = 0, .w = @intCast(canvas_w), .h = @intCast(canvas_h) });
    if (tr) traceFrame("full", t0, t1, t2, tp, gfx.nowNs());
    s.shown_scroll = if (s.nav.current()) |p| p.scroll_y else -1;
    shadowInvalidate(s); // 整帧重画过了，环形带作废（下次内容帧重新刻录）
    s.content_dirty = false;
    s.chrome_dirty = false;
}

fn paintChromeOnly(s: *State) void {
    const tr = s.frame_trace;
    const t0 = if (tr) gfx.nowNs() else 0;
    s.list.reset(bgPage());
    paintChrome(s);
    syncAtlas(s);
    const t1 = if (tr) gfx.nowNs() else 0;
    s.r.submitListClipped(s.list, chromeRect());
    const t2 = if (tr) gfx.nowNs() else 0;
    const tp = presentShown(s, .{ .x = 0, .y = 0, .w = @intCast(canvas_w), .h = @intCast(toolbar_h) });
    if (tr) traceFrame("chrome", t0, t1, t2, tp, gfx.nowNs());
    s.chrome_dirty = false;
}

fn paintContentOnly(s: *State) void {
    defer markTtfp(s); // T24-0：内容帧（纯贴带 / 刻录 / 兜底）任意一条出去都算可读
    const tr = s.frame_trace;
    const t0 = if (tr) gfx.nowNs() else 0;
    const cr = contentRectZ();
    const h: i32 = cr.h;
    const geo = ensureShadow(s, cr.w, cr.h);
    const cur = s.nav.current();
    const v: i32 = if (cur) |p| p.scroll_y else -1;
    const scroll_only = s.scroll_only;
    s.scroll_only = false;

    // 1) 纯滚动且环形带已覆盖窗口：**零 GPU**，只做 1~2 次 blit。
    //    这条是 10 倍口径的主体：9 个滚动帧里 8 个在这一支返回。
    if (s.mode == .gdi and geo and cur != null and scroll_only and
        s.hover == null and s.flash_t0 == 0 and !s.loading and shadowCovers(s, v, h))
    {
        const t1 = gfx.nowNs();
        presentShadow(s, cr, v);
        const t2 = gfx.nowNs();
        if (tr) traceBand(0, 0, t1 - t0, t2 - t0);
        traceLatency(t2);
        s.shown_scroll = v;
        s.shadow_scroll = v;
        s.content_dirty = false;
        return;
    }

    // 2) 缺像素：优先朝滚动方向「延伸一屏」（一次刻录覆盖 H 像素的滚动），
    //    覆盖不了再整屏重刻。刻录 = 以 anchor 为窗口顶画一次、提交一次、读回一屏。
    var ok = false;
    if (geo and cur != null and s.shadow_valid and s.shadow_hi > s.shadow_lo)
    {
        const down = v + h > s.shadow_hi;
        const up = v < s.shadow_lo;
        if (down or up) {
            // 环满时允许「滑」：丢掉离窗口最远的那一屏，把新刻的一屏顶上去。
            // 不变量：lo_e ≤ v、v + h ≤ hi_e、hi_e - lo_e ≤ shadow_h —— 三条一起保证窗口一定在带内。
            const anchor_e: i32 = if (down) s.shadow_hi else s.shadow_lo - h;
            const lo_e: i32 = if (down) @max(s.shadow_lo, anchor_e + h - s.shadow_h) else anchor_e;
            const hi_e: i32 = if (down) anchor_e + h else @min(s.shadow_hi, lo_e + s.shadow_h);
            const tp = tryBand(s, cr, anchor_e, lo_e, hi_e);
            if (tr) traceBand(tp.build, tp.read, tp.blit, tp.total);
            if (tp.total != 0) ok = true;
        }
    }
    if (ok and !shadowCovers(s, v, h)) ok = false;
    if (!ok) {
        const tp = tryBand(s, cr, v, v, v + h);
        if (tp.total != 0) ok = true;
        if (tr) traceBand(tp.build, tp.read, tp.blit, tp.total);
    }
    if (ok) {
        s.shown_scroll = v;
        s.shadow_scroll = v;
        s.content_dirty = false;
        traceLatency(gfx.nowNs());
        return;
    }

    // 3) 兜底（影子分配不出来等）：老路，整块提交 + 整块上屏。
    s.list.reset(bgPage());
    s.draw_clip = null;
    paintContent(s);
    syncAtlas(s);
    const t1 = if (tr) gfx.nowNs() else 0;
    s.r.submitListClipped(s.list, contentRect());
    const t2 = if (tr) gfx.nowNs() else 0;
    const tp = presentShown(s, cr);
    if (tr) traceFrame("content", t0, t1, t2, tp, gfx.nowNs());
    s.shown_scroll = v;
    s.shadow_scroll = v;
    s.content_dirty = false;
}

const BandTime = struct { build: i64 = 0, read: i64 = 0, blit: i64 = 0, total: i64 = 0 };

/// 刻录一屏：以内容行 anchor 当窗口顶画一次 → 提交一屏 → 读回进环形带 [lo, hi) →
/// 再把窗口 [v, v+H) 贴上去。返回全 0 = 这次没干成（调用方走兜底）。
/// 不变量：`lo + 2H >= hi`、读回的那一屏在环里**不跨行**（槽位起点 + H ≤ 2H）。
fn tryBand(s: *State, cr: page.zf.fun_rect, anchor: i32, lo: i32, hi: i32) BandTime {
    var bt: BandTime = .{};
    const cur = s.nav.current() orelse return bt;
    const t_b0 = gfx.nowNs();
    // 刻录：临时把滚动偏移挪到 anchor。scroll_y 只是绘制偏移（scrollBy 不重排），
    // 画完立刻还原，页面状态一点没动。
    const keep = cur.scroll_y;
    cur.scroll_y = anchor;
    s.draw_clip = null;
    s.list.reset(bgPage());
    paintContent(s);
    syncAtlas(s);
    s.r.submitListClipped(s.list, contentRect());
    cur.scroll_y = keep;
    const t_b1 = gfx.nowNs();
    // 读回：直接读进环形带的连续槽位（不跨环，所以不需要临时数组）
    const rb: usize = @as(usize, @intCast(cr.w)) * 4;
    const slot_row: i32 = @mod(anchor - lo, s.shadow_h);
    const off: usize = @as(usize, @intCast(slot_row)) * rb;
    s.r.readbackRectInto(s.shadow[off..], rb, cr.x, cr.y, cr.w, cr.h) catch return bt;
    const t_r1 = gfx.nowNs();
    s.shadow_lo = lo;
    s.shadow_hi = hi;
    s.shadow_valid = true;
    s.shadow_top = @mod(keep - lo, s.shadow_h);
    presentShadow(s, cr, keep);
    const t_p1 = gfx.nowNs();
    bt = .{ .build = t_b1 - t_b0, .read = t_r1 - t_b1, .blit = t_p1 - t_r1, .total = t_p1 - t_b0 };
    if (s.frame_trace) {
        std.debug.print("[present] band anchor={d} lo={d} hi={d}\n", .{ anchor, lo, hi });
    }
    return bt;
}

// ---------------------------------------------------------------- T24-0 埋点：首次可读
//
// 口径：open = `startLoad` 那一刻（用户按下去），pixel = 这一次加载的内容第一帧真的贴到窗口。
// 为什么要 armed 这一道闸：startLoad 之后马上会画一帧，但那一帧画的还是**上一页**的像素；
// 只有 `afterNavigate`（新文档已经建好）之后的第一帧才算数。
// 为什么 GUI 里第一个 [ttfp] 的 js 恒为 0：首屏是脚本之前画的（host.defer_scripts），
// 这正是要证的事 —— JS 一点都不能挡在可读性前面。脚本跑完再补一行 js-after-firstpixel。
var g_ttfp_t0_ms: i64 = 0;
var g_ttfp_net_ms: i64 = 0;
var g_ttfp_js_ms: i64 = 0;
var g_ttfp_armed: bool = false;

fn markTtfp(s: *State) void {
    _ = s; // 由 defer 调用，参数留着让调用点读起来直白
    if (!g_ttfp_armed) return;
    g_ttfp_armed = false;
    const t0 = g_ttfp_t0_ms;
    g_ttfp_t0_ms = 0;
    if (t0 == 0) return;
    std.debug.print("[ttfp] open->pixel={d} js={d} net={d} ms\n", .{ nowMs() - t0, g_ttfp_js_ms, g_ttfp_net_ms });
    // 字形缓存账跟第一帧同一时刻打：同一个页面、同一段账
    // （账在 gfx/text.zig 模块层：正文用的是 host 现建的 TextSystem，按实例记会漏）
    text.printAtlasStats();
    text.printBlankStats();
    // T28-A：这一页的净增常驻集。若每页都是正几万 KB 而降不下来，就是切页没释放。
    {
        const ws1 = readWsBytes();
        if (g_page_ws0 > 0 and ws1 > 0) {
            const d = @as(i64, @intCast(ws1)) - @as(i64, @intCast(g_page_ws0));
            std.debug.print("[mem] nav delta={d} KB ws={d} KB\n", .{ @divTrunc(d, 1024), ws1 / 1024 });
        }
    }
}

/// 结算「事件→像素」：滚轮消息进队 → 这一帧贴完的墙钟间隔。一个事件只结算一次。
fn traceLatency(t_pixel: i64) void {
    const t0 = g_msg_ns;
    if (t0 == 0) return;
    g_msg_ns = 0;
    std.debug.print("[lat] wheel->pixel={d:.2} ms\n", .{
        @as(f64, @floatFromInt(t_pixel - t0)) / 1_000_000.0,
    });
}

fn traceBand(paint: i64, rb: i64, blit: i64, total: i64) void {
    std.debug.print("[frame] content band paint={d:.2} rb={d:.2} blit={d:.2} total={d:.2} ms\n", .{
        @as(f64, @floatFromInt(paint)) / 1_000_000.0,
        @as(f64, @floatFromInt(rb)) / 1_000_000.0,
        @as(f64, @floatFromInt(blit)) / 1_000_000.0,
        @as(f64, @floatFromInt(total)) / 1_000_000.0,
    });
}

/// 整数矩形 → 提交用 f32 矩形。
fn rectF(r: page.zf.fun_rect) drawlist.Rect {
    return .{
        .x = @floatFromInt(r.x),
        .y = @floatFromInt(r.y),
        .w = @floatFromInt(r.w),
        .h = @floatFromInt(r.h),
    };
}

// ---------------------------------------------------------------- 环形像素带
//
// 模型（详见 docs/PERF-口径.md §4-F）：
//   · `shadow` 是 2H 行的环形像素带（H = 内容区高），是窗口像素的**唯一真值**。
//   · D3D 的 RT 只当刻录机：刻录时的滚动偏移记作 anchor，刻完立刻读回带里；
//     RT 里剩什么内容**从不被信任** —— 这样「显示」与「RT 状态」彻底解耦，
//     纯滚动帧也就完全不需要 GPU 了。
//   · 窗口 [v, v+H) ⊆ 已刻录区间 [lo, hi) 时，滚动帧零 GPU：1~2 次 blit 结束。
//   · 缺像素时朝滚动方向「延伸一屏」，一次刻录覆盖 H 像素滚动 —— 面积比 H/|dy| ≈ 9.2
//     这条法则在这里从「面积」推广到了「常数项」：Map 的定点开销被摊薄 9 倍。

fn shadowInvalidate(s: *State) void {
    s.shadow_valid = false;
    s.shadow_lo = 0;
    s.shadow_hi = 0;
    s.shadow_top = 0;
    s.shadow_scroll = -1;
}

/// 环形带覆盖住了窗口 [v, v+h) 吗。
fn shadowCovers(s: *State, v: i32, h: i32) bool {
    return s.shadow_valid and s.shadow.len > 0 and h > 0 and
        v >= s.shadow_lo and v + h <= s.shadow_hi;
}

/// 环形像素带按内容区尺寸（重）分配：**2 屏高**，尺寸不变就直接用。
fn ensureShadow(s: *State, w: i32, h: i32) bool {
    if (w <= 0 or h <= 0) return false;
    const sh: i32 = h * 2;
    const need: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(sh)) * 4;
    if (s.shadow_w == w and s.shadow_h == sh and s.shadow.len == need) return true;
    if (s.shadow.len > 0) std.heap.page_allocator.free(s.shadow);
    s.shadow = std.heap.page_allocator.alloc(u8, need) catch {
        s.shadow = &.{};
        s.shadow_w = 0;
        s.shadow_h = 0;
        shadowInvalidate(s);
        return false;
    };
    s.shadow_w = w;
    s.shadow_h = sh;
    shadowInvalidate(s);
    return true;
}

/// 把环形带里 [v, v+H) 这段贴到窗口：最多 2 次 blit，零搬运、零 GPU。
fn presentShadow(s: *State, cr: page.zf.fun_rect, v: i32) void {
    const hw = s.hwnd orelse return;
    if (s.shadow.len == 0) return;
    const dc = win32.dcBegin(hw) orelse return;
    defer win32.dcEnd(hw, dc);
    const rb: usize = @as(usize, @intCast(s.shadow_w)) * 4;
    const sh: usize = @intCast(s.shadow_h);
    const rows: usize = @intCast(cr.h);
    const top: usize = @intCast(@mod(v - s.shadow_lo, s.shadow_h));
    const uw: u32 = @intCast(s.shadow_w);
    const a = @min(rows, sh - top);
    win32.blitRgbaAtDc(dc, s.shadow[top * rb ..], uw, @intCast(a), cr.x, cr.y);
    if (a < rows) {
        win32.blitRgbaAtDc(dc, s.shadow[0..], uw, @intCast(rows - a), cr.x, cr.y + @as(i32, @intCast(a)));
    }
}


// ---------------------------------------------------------------- 导航

fn syncAddress(s: *State) void {
    if (s.addr.editing) return; // 用户正在改，别抢他的字
    s.addr.set(currentUrl(s));
}

fn updateTitle(s: *State) void {
    const hwnd = s.hwnd orelse return;
    var buf: [256]u16 = undefined;
    const cap = s.host.captionText();
    if (cap.len > 0) {
        var out: [192]u8 = undefined;
        const line = std.fmt.bufPrint(&out, "{s} · fun", .{cap}) catch cap;
        win32.setWindowText(hwnd, line, &buf);
    } else {
        win32.setWindowText(hwnd, "fun", &buf);
    }
}

// ---------------------------------------------------------------- 可用性反馈
// 老机器上「点了没反应」比「慢」更劝退：进度条、hover 高亮 + 手型、点击亮一下，都要有。

const k32 = struct {
    extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
};

fn nowMs() i64 {
    return @intCast(k32.GetTickCount64());
}

const user32c = struct {
    extern "user32" fn LoadCursorW(inst: ?*anyopaque, name: usize) callconv(.winapi) ?*anyopaque;
    extern "user32" fn SetCursor(cur: ?*anyopaque) callconv(.winapi) ?*anyopaque;
};
const IDC_ARROW: usize = 32512;
const IDC_HAND: usize = 32649;
var g_cur_arrow: ?*anyopaque = null;
var g_cur_hand: ?*anyopaque = null;

fn setHandCursor(on: bool) void {
    if (on) {
        if (g_cur_hand == null) g_cur_hand = user32c.LoadCursorW(null, IDC_HAND);
        _ = user32c.SetCursor(g_cur_hand);
    } else {
        if (g_cur_arrow == null) g_cur_arrow = user32c.LoadCursorW(null, IDC_ARROW);
        _ = user32c.SetCursor(g_cur_arrow);
    }
}

/// 这一点落在链接上吗？是则给出链接的盒子（视口坐标），只说「能点」，不拼地址、不打日志。
fn linkRectAt(s: *State, sx: f32, sy: f32) ?[4]f32 {
    const p = s.nav.current() orelse return null;
    const x: i32 = @intFromFloat(sx);
    const y: i32 = @as(i32, @intFromFloat(sy)) - p.content_top + p.scroll_y;
    if (x < 0 or y < 0) return null;
    var node = page.zf.fun_doc_hit_test(p.doc, x, y);
    var depth: usize = 0;
    while (node != 0 and depth < 64) : (depth += 1) {
        var tag: [16]u8 = undefined;
        const tn = page.zf.fun_node_tag(p.doc, node, &tag, tag.len);
        if (tn > 0 and std.ascii.eqlIgnoreCase(tag[0..@intCast(tn)], "a")) {
            var hb: [256]u8 = undefined;
            if (page.zf.fun_node_get_attr(p.doc, node, "href", &hb, hb.len) <= 0) return null;
            var xywh: [4]i32 = undefined;
            if (page.zf.fun_node_placement(p.doc, node, @ptrCast(&xywh[0])) == 0) return null;
            const bx: f32 = @floatFromInt(xywh[0]);
            const by: f32 = @floatFromInt(xywh[1] - p.scroll_y + p.content_top);
            return .{ bx, by, @floatFromInt(xywh[2]), @floatFromInt(xywh[3]) };
        }
        node = page.zf.fun_node_parent(p.doc, node);
    }
    return null;
}

const hover_bg = drawlist.Color{ .r = 0x4A, .g = 0x8C, .b = 0xD8, .a = 0x2E };
const flash_fg = drawlist.Color{ .r = 0x4A, .g = 0x8C, .b = 0xD8, .a = 0xFF };

fn paintHoverFlash(s: *State) void {
    const cr = contentRect();
    if (s.hover) |r| {
        const x = @max(r[0], cr.x);
        const y = @max(r[1], cr.y);
        const x2 = @min(r[0] + r[2], cr.x + cr.w);
        const y2 = @min(r[1] + r[3], cr.y + cr.h);
        if (x2 > x and y2 > y) s.list.fillRect(x, y, x2 - x, y2 - y, hover_bg) catch {};
    }
    if (s.flash_t0 != 0) {
        const t: f32 = @min(1.0, @as(f32, @floatFromInt(nowMs() - s.flash_t0)) / 170.0);
        const rad = 8.0 + 10.0 * t;
        const a: u8 = @intFromFloat(@max(0.0, 200.0 * (1.0 - t)));
        if (a > 0) {
            const c = drawlist.Color{ .r = flash_fg.r, .g = flash_fg.g, .b = flash_fg.b, .a = a };
            s.list.fillRoundRect(s.flash_x - rad, s.flash_y - rad, rad * 2, rad * 2, rad, c) catch {};
        }
    }
}

/// 每帧推进：加载中把进度条推着走，点完 170ms 收起亮斑
fn tickProgress(s: *State) void {
    const t = nowMs();
    // 置脏必须带「值真的变了」。原来这里每轮无条件置 chrome_dirty：
    // 进度条饱和在 0.9 之后就永远「脏」，主循环被钉死在 chrome 分支上（230 fps 空转）。
    if (s.loading) {
        const el: f32 = @floatFromInt(@max(0, t - s.load_t0));
        const p = @min(0.9, 0.08 + el / 1400.0 * 0.82);
        if (p != s.progress) {
            s.progress = p;
            s.chrome_dirty = true;
        }
    } else if (s.progress_done_at != 0) {
        if (t >= s.progress_done_at) {
            s.progress = 0;
            s.progress_done_at = 0;
            s.chrome_dirty = true;
        }
    }
    if (s.flash_t0 != 0) {
        if (t - s.flash_t0 >= 170) s.flash_t0 = 0;
        { s.content_dirty = true; s.scroll_only = false; }
    }
}

/// 一帧的全部工作：先结待办，再按脏画，最后更新帧闸。
///
/// 顺序纪律（T24-0 的前置修复，2026-12-22）：**任何「待办」都不许排在「重绘」后面**。
/// 原来 script_pending 是 else-if 链的最后一支，而 tickProgress 每轮无条件把 chrome 置脏，
/// 于是待办永远轮不到 → loadFinished 永不执行 → loading 永远为真 → 又每轮置脏：
/// 实测 230~265 fps、静置烧 6.5~9% CPU，全在画没变的外壳。
fn frameStep(s: *State) void {
    pollScriptNav(s);
    tickProgress(s);
    // 待办先干：脚本等首屏上屏后跑，跑完自然会置脏，后面的重绘才画得出新东西
    if (s.script_pending) {
        s.script_pending = false;
        if (s.nav.current()) |pg| {
            const t_js = nowMs();
            pg.runScripts(null);
            g_ttfp_js_ms = nowMs() - t_js;
            std.debug.print("[ttfp] js-after-firstpixel={d} ms\n", .{g_ttfp_js_ms});
            std.debug.print("[perf] 脚本 {d} ms 段数={d}/{d}跳{d} 超时={} 字节={d} 可滚高度={d}\n", .{
                nowMs() - t_js, pg.scripts_ran, pg.scripts_external, pg.scripts_skipped, pg.script.timed_out, pg.script_budget.bytes, pg.maxScroll(),
            });
            s.content_dirty = true;
            s.scroll_only = false;
            s.chrome_dirty = true;
        }
        loadFinished(s);
    }
    if (!s.content_dirty and !s.chrome_dirty) return;
    // 帧闸：一帧至少隔 8 ms（≈125 fps）。被清过 0 的交互帧不受限。
    // 兜底意义：以后任何一处「每轮置脏」都最多把 CPU 烧到 125 fps，不会再回到 265 fps。
    if (g_last_frame_ns != 0 and gfx.nowNs() - g_last_frame_ns < 8_000_000) return;
    if (s.content_dirty and s.chrome_dirty) {
        paintFull(s);
    } else if (s.content_dirty) {
        paintContentOnly(s);
    } else {
        paintChromeOnly(s);
    }
    g_last_frame_ns = gfx.nowNs();
}

/// 这一页真的完事了（脚本也跑完了）：进度条补满再收
fn loadFinished(s: *State) void {
    s.loading = false;
    s.progress = 1.0;
    s.progress_done_at = nowMs() + 240;
    s.chrome_dirty = true;
}

fn afterNavigate(s: *State) void {
    if (s.nav.current()) |p| {
        p.scroll_y = 0;
        std.debug.print("[page] 可滚高度={d} 宽={d} 内容顶={d}\n", .{ p.maxScroll(), p.width, p.content_top });
    }
    // T24-0：新文档已经建好，下一帧内容才算「这一次打开的像素」
    g_ttfp_armed = true;
    shell.history.record(currentUrl(s), s.host.captionText());
    syncAddress(s);
    updateTitle(s);
    { s.content_dirty = true; s.scroll_only = false; }
    s.chrome_dirty = true;
    s.hist_open = false;
}

/// 失败页：一句能看的话 + 怎么办，不做假页面
fn errorHtml(alloc: std.mem.Allocator, url: []const u8, why: []const u8) ?[]u8 {
    var b = std.Io.Writer.Allocating.init(alloc);
    defer b.deinit();
    const w = &b.writer;
    w.print(
        "<html><head><meta charset=\"utf-8\"><title>打不开</title>" ++
            "<style>body{{margin:0;padding:32px;font-family:Segoe UI;font-size:15px;color:#5A1E1E;background:#FBEFEF}}" ++
            "h2{{font-size:20px;margin:0 0 12px}}code{{background:#F3DEDE;padding:1px 6px;border-radius:4px}}" ++
            "p.hint{{color:#8A6A6A}}</style></head><body>" ++
            "<h2>这一页没能打开</h2><p><code>{s}</code></p><p>{s}</p>" ++
            "<p class=\"hint\">按 Ctrl+L 回地址栏重输，或按 F5 重试。</p></body></html>",
        .{ url, if (why.len > 0) why else "未知原因" },
    ) catch return null;
    return alloc.dupe(u8, b.written()) catch null;
}

fn onLoaded(s: *State, ok: bool) void {
    lockMu();
    const item = g_done;
    g_done = null;
    g_mu.unlock();
    g_busy = false;
    s.chrome_dirty = true;

    const p = item orelse return;
    g_ttfp_net_ms = p.fetch_ms;
    std.debug.print("[load] {s} status={d} bytes={d}\n", .{ p.url, p.status, p.html.len });
    const alloc = std.heap.page_allocator;
    defer {
        alloc.free(p.url);
        if (p.html.len > 0) alloc.free(p.html);
        if (p.why.len > 0) alloc.free(p.why);
        alloc.destroy(p);
    }

    // 4xx/5xx：抓取本身成功，但这就是一页「拒绝/故障」的错误页，照实说
    if (p.status >= 400) {
        var why_buf: [160]u8 = undefined;
        const why = std.fmt.bufPrint(&why_buf, "网站拒绝了这次请求（HTTP {d}）", .{p.status}) catch "网站拒绝了这次请求";
        const html = errorHtml(alloc, p.url, why) orelse return;
        var fake = Load{ .url = p.url, .html = html, .ok = true, .why = &.{}, .status = 0 };
        g_pre = &fake;
        defer g_pre = null;
        s.nav.go(p.url) catch {};
        alloc.free(html);
        afterNavigate(s);
        loadFinished(s);
        return;
    }

    if (!ok or !p.ok) {
        const html = errorHtml(alloc, p.url, p.why) orelse return;
        var fake = Load{ .url = p.url, .html = html, .ok = true, .why = &.{}, .status = 0 };
        g_pre = &fake;
        defer g_pre = null;
        s.nav.go(p.url) catch {};
        alloc.free(html);
        afterNavigate(s);
        loadFinished(s);
        return;
    }

    g_pre = p;
    defer g_pre = null;
    const t_open = nowMs();
    text.setPrewarmSource(p.html); // T24-P0-A2：布局前把本次 html 交给宽度预热
    s.nav.go(p.url) catch |e| {
        std.debug.print("[app] 解析失败 {s}：{s}\n", .{ p.url, @errorName(e) });
        return;
    };
    std.debug.print("[perf] 解析排版 {d} ms\n", .{nowMs() - t_open});
    afterNavigate(s);
    if (s.nav.current()) |pg| {
        if (pg.scripts_done) {
            loadFinished(s);
        } else {
            s.script_pending = true; // 首屏已经画得出来，脚本等主循环空闲时跑
        }
    } else {
        loadFinished(s);
    }
}

/// JS 侧发起的跳转：脚本不自己发网络请求，只把地址丢进待导航队列，这里接走。
/// 相对地址按当前页拼绝对（`location.href='/login'` 是站点最常见的写法）。
fn pollScriptNav(s: *State) void {
    const p = s.nav.current() orelse return;
    if (!p.hasNav()) return;
    var raw: [2048]u8 = undefined;
    const href = p.takeNav(&raw) orelse return;
    var abs_buf: [2048]u8 = undefined;
    const abs = net.url_join.join(&abs_buf, s.host.baseUrl(), href) orelse return;
    std.debug.print("[jsnav] {s}\n", .{abs});
    startLoad(std.heap.page_allocator, s, abs);
}

/// 地址栏提交：像网址就直连，否则交给国际版必应搜索（规则在 page/url.zig，有单测）
fn submitAddress(s: *State) void {
    var buf: [2048]u8 = undefined;
    const url = page.normalize(&buf, s.addr.text());
    if (url.len == 0) return;
    s.addr.blur();
    startLoad(std.heap.page_allocator, s, url);
}

fn goBack(s: *State) void {
    if (!s.nav.back()) return;
    s.addr.blur();
    syncAddress(s);
    updateTitle(s);
    { s.content_dirty = true; s.scroll_only = false; }
    s.chrome_dirty = true;
    s.hist_open = false;
}

fn goForward(s: *State) void {
    if (!s.nav.forward()) return;
    s.addr.blur();
    syncAddress(s);
    updateTitle(s);
    { s.content_dirty = true; s.scroll_only = false; }
    s.chrome_dirty = true;
    s.hist_open = false;
}

fn toggleStar(s: *State) void {
    const url = currentUrl(s);
    if (url.len == 0) return;
    if (shell.bookmarks.has(url)) {
        var i: usize = 0;
        while (i < shell.bookmarks.count()) : (i += 1) {
            if (std.mem.eql(u8, shell.bookmarks.at(i).url.slice(), url)) {
                shell.bookmarks.removeAt(i);
                break;
            }
        }
    } else {
        _ = shell.bookmarks.add(url, s.host.captionText());
    }
    shell.bookmarks.flush();
    s.chrome_dirty = true;
}

// ---------------------------------------------------------------- 事件

fn onClick(s: *State, x: f32, y: f32) void {
    var nav_buf: [1024]u8 = undefined;
    // 历史面板先判：它盖在内容区上面
    if (histRowAt(s, x, y)) |row| {
        const e = shell.history.at(row);
        var buf: [1024]u8 = undefined;
        const n = @min(e.url.slice().len, buf.len);
        @memcpy(buf[0..n], e.url.slice()[0..n]);
        s.hist_open = false;
        startLoad(std.heap.page_allocator, s, buf[0..n]);
        return;
    }

    switch (hitTest(x, y)) {
        .back => goBack(s),
        .forward => goForward(s),
        .address => {
            s.addr.focus();
            s.chrome_dirty = true;
        },
        .star => toggleStar(s),
        .hist => {
            s.hist_open = !s.hist_open;
            s.chrome_dirty = true;
            { s.content_dirty = true; s.scroll_only = false; }
        },
        .download => {
            std.debug.print("[app] 下载功能后置，v1 只留按钮\n", .{});
        },
        .content => {
            if (s.addr.editing) {
                s.addr.blur();
                s.chrome_dirty = true;
            }
            if (s.hist_open) {
                s.hist_open = false;
                s.chrome_dirty = true;
                { s.content_dirty = true; s.scroll_only = false; }
            }
            // 页面里的链接：命中测试往上找最近的 <a href>，相对地址按当前页 base 拼绝对
            if (linkAt(s, x, y, &nav_buf)) |href| {
                startLoad(std.heap.page_allocator, s, href);
            }
        },
        .none => {},
    }
}

/// 内容区这一点落在链接上吗？（litehtml 命中测试 → 往上爬 <a href>）
/// 返回拼好的绝对地址，写进 `out`；不是链接返回 null。
fn linkAt(s: *State, sx: f32, sy: f32, out: []u8) ?[]const u8 {
    const p = s.nav.current() orelse return null;
    const x: i32 = @intFromFloat(sx);
    const y: i32 = @as(i32, @intFromFloat(sy)) - p.content_top + p.scroll_y;
    if (x < 0 or y < 0) return null;

    var node = page.zf.fun_doc_hit_test(p.doc, x, y);
    if (node == 0) return null;
    var depth: usize = 0;
    while (node != 0 and depth < 64) : (depth += 1) {
        var tag: [16]u8 = undefined;
        const tn = page.zf.fun_node_tag(p.doc, node, &tag, tag.len);
        if (tn > 0 and std.ascii.eqlIgnoreCase(tag[0..@intCast(tn)], "a")) {
            var hb: [1024]u8 = undefined;
            const hn = page.zf.fun_node_get_attr(p.doc, node, "href", &hb, hb.len);
            if (hn <= 0) return null;
            const v = hb[0..@intCast(hn)];
            if (v.len == 0 or v[0] == '#') return null; // 页内跳转：v1 不处理
            if (!net.url_join.hasScheme(v)) {
                const abs = net.url_join.join(out, s.host.baseUrl(), v) orelse return null;
                std.debug.print("[link] {s} → {s}\n", .{ v, abs });
                return abs;
            }
            const n = @min(v.len, out.len);
            @memcpy(out[0..n], v[0..n]);
            std.debug.print("[link] {s}\n", .{out[0..n]});
            return out[0..n];
        }
        node = page.zf.fun_node_parent(p.doc, node);
    }
    return null;
}

/// 探针：网格扫链接，打印 (x,y) → href，去重后每 60 像素一条
fn linkGrid(s: *State) void {
    var buf: [1024]u8 = undefined;
    var y: u32 = toolbar_h + 10;
    while (y < canvas_h) : (y += 20) {
        var x: u32 = 5;
        while (x < canvas_w) : (x += 20) {
            if (linkAt(s, @floatFromInt(x), @floatFromInt(y), &buf)) |h| {
                var dup = false;
                for (seen_links[0..seen_len]) |*old| {
                    const o: []const u8 = old[0..old.len];
                    if (std.mem.indexOf(u8, o, h) != null and o.len == h.len) {
                        dup = true;
                        break;
                    }
                }
                if (!dup and seen_len < seen_links.len) {
                    @memcpy(seen_links[seen_len][0..h.len], h);
                    seen_len += 1;
                    std.debug.print("[grid] ({d},{d}) {s}\n", .{ x, y, h });
                }
            }
        }
    }
    std.debug.print("[grid] 共 {d} 个不同链接\n", .{seen_len});
}

var seen_links: [64][1024]u8 = undefined;
var seen_len: usize = 0;

fn onEvent(ctx: *anyopaque, ev: win32.Event) void {
    if (!g_ready) return;
    const s: *State = @ptrCast(@alignCast(ctx));
    switch (ev) {
        .paint => {},
        .size => |sz| {
            std.debug.print("[ev] size {d}x{d}\n", .{ sz.w, sz.h });
        },
        .close => {
            std.debug.print("[ev] close（用户关窗）\n", .{});
        },
        .timer => {},
        .loaded => |ok| onLoaded(s, ok),
        .wheel => |d| {
            g_msg_ns = gfx.nowNs(); // 事件时刻：滚轮→像素的起点
            g_last_frame_ns = 0; // 交互帧立刻画，帧闸只管「没有输入却一直脏」
            if (s.hist_open) {
                s.hist_open = false;
                s.chrome_dirty = true;
                { s.content_dirty = true; s.scroll_only = false; }
                std.debug.print("[ev] wheel d={d} -> 关闭历史面板\n", .{d});
            } else if (s.nav.current()) |p| {
                const dy = -@divTrunc(d, 120) * 72;
                if (dy != 0 and p.scrollBy(dy)) {
                    s.content_dirty = true;
                    s.scroll_only = true;
                    std.debug.print("[ev] wheel d={d} dy={d} 滚动了\n", .{ d, dy });
                } else if (dy != 0) {
                    std.debug.print("[ev] wheel d={d} dy={d} 没动（已到顶/到底/无滚动区）\n", .{ d, dy });
                }
            }
        },
        .lbutton => |pt| {
            const x: f32 = @floatFromInt(pt.x);
            const y: f32 = @floatFromInt(pt.y);
            // 按下先亮一下：不管点没点中东西，都要有反馈
            std.debug.print("[ev] click {d},{d}\n", .{ pt.x, pt.y });
            s.flash_x = x;
            s.flash_y = y;
            s.flash_t0 = nowMs();
            { s.content_dirty = true; s.scroll_only = false; }
            onClick(s, x, y);
        },
        .mousemove => |m| {
            const x: f32 = @floatFromInt(m.x);
            const y: f32 = @floatFromInt(m.y);
            const r = if (y >= @as(f32, @floatFromInt(toolbar_h))) linkRectAt(s, x, y) else null;
            const changed = (r == null) != (s.hover == null) or
                (r != null and s.hover != null and (r.?[0] != s.hover.?[0] or r.?[1] != s.hover.?[1]));
            s.hover = r;
            setHandCursor(r != null);
            if (changed) { s.content_dirty = true; s.scroll_only = false; }
        },
        .key => |vk| {
            // 只记功能键：普通字母由 char 处理，打一句话会刷满屏
            const fnkey = (vk >= 0x21 and vk <= 0x2F) or (vk >= 0x70 and vk <= 0x7B) or
                vk == 0x0D or vk == 0x1B or vk == 0x08 or vk == 0x09;
            if (fnkey) std.debug.print("[ev] key vk=0x{X}\n", .{vk});
            handleKey(s, vk);
        },
        .char => |cp| {
            if (s.addr.editing) {
                _ = s.addr.key(.{ .codepoint = @intCast(cp) });
                s.chrome_dirty = true;
            }
        },
        .paste => |t| {
            if (s.addr.editing) {
                _ = s.addr.key(.{ .text = t });
                s.chrome_dirty = true;
            }
        },
    }
}

fn handleKey(s: *State, vk: usize) void {
    if (vk == 0x74) { // F5：重抓当前页
        const url = currentUrl(s);
        if (url.len > 0) startLoad(std.heap.page_allocator, s, url);
        return;
    }
    if (vk == 0x4C and win32.keyDown(win32.VK_CONTROL)) { // Ctrl+L
        s.addr.focus();
        s.chrome_dirty = true;
        return;
    }
    if (win32.keyDown(win32.VK_MENU)) { // Alt+← / Alt+→
        if (vk == win32.VK_LEFT) {
            goBack(s);
            return;
        }
        if (vk == win32.VK_RIGHT) {
            goForward(s);
            return;
        }
    }

    if (vk == win32.VK_ESCAPE) {
        if (s.addr.editing) {
            _ = s.addr.key(.escape);
            syncAddress(s);
        } else if (s.hist_open) {
            s.hist_open = false;
            { s.content_dirty = true; s.scroll_only = false; }
        } else if (s.hwnd) |hw| {
            win32.postClose(hw);
        }
        s.chrome_dirty = true;
        return;
    }

    if (!s.addr.editing) return;

    var act: page.Action = .none;
    if (vk == win32.VK_RETURN) act = s.addr.key(.enter) //
    else if (vk == win32.VK_BACK) act = s.addr.key(.backspace) //
    else if (vk == win32.VK_LEFT) act = s.addr.key(.left) //
    else if (vk == win32.VK_RIGHT) act = s.addr.key(.right) //
    else if (vk == win32.VK_HOME) act = s.addr.key(.home) //
    else if (vk == win32.VK_END) act = s.addr.key(.end) //
    else if (vk == win32.VK_DELETE) act = s.addr.key(.del);

    if (act == .submit) submitAddress(s);
    s.chrome_dirty = true;
}

// ---------------------------------------------------------------- main

fn widen(buf: []u16, s: []const u8) [*:0]const u16 {
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], s) catch 0;
    buf[n] = 0;
    return buf[0..n :0];
}

/// 配置目录：`%LOCALAPPDATA%\fun`（历史/收藏都落在这里）
/// 配置目录不存在就建（只建一层：LOCALAPPDATA 一定在，缺的是它下面的 fun）
fn ensureDir(path: []const u8) void {
    if (path.len == 0 or path.len > 500) return;
    const K = struct {
        extern "kernel32" fn CreateDirectoryA(p: [*:0]const u8, sa: ?*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    };
    var z: [520]u8 = undefined;
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    _ = K.CreateDirectoryA(@ptrCast(&z[0]), null);
    const err = K.GetLastError();
    if (err != 0 and err != 183) std.debug.print("[app] 建配置目录失败（{s}）错误码 {d}\n", .{ path, err });
}

fn profileDir(buf: []u8) []const u8 {
    const S = struct {
        extern "kernel32" fn GetEnvironmentVariableA(name: [*:0]const u8, b: [*]u8, n: u32) callconv(.winapi) u32;
    };
    const n = S.GetEnvironmentVariableA("LOCALAPPDATA", buf.ptr, @intCast(buf.len - 8));
    if (n == 0 or n + 5 >= buf.len) return ".";
    const tail = "\\fun";
    @memcpy(buf[n .. n + tail.len], tail);
    return buf[0 .. n + tail.len];
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    // 参数最先解析：--log 要在任何 print 之前把 stderr 接到文件
    const cli = parseArgs();
    initLog(cli.log[0..cli.log_len]);

    var prof: [512]u8 = undefined;
    const pdir = profileDir(&prof);
    ensureDir(pdir);

    // 日志默认落盘：双击启动没有 --log，stderr 无人接收，诊断输出会全丢，
    // 事后无法复盘用户到底做了什么（2026-12-23 之前就是这样，一次操作零记录）。
    //   （不设）或 FUN_LOG=1  -> %LOCALAPPDATA%\fun\fun.log
    //   FUN_LOG=<path>      -> 该路径
    //   FUN_LOG=0           -> 不落盘
    // initLog 用 CREATE_ALWAYS：每次启动重写，只保留最后一次运行，不会无限增长。
    if (cli.log_len == 0) {
        var eb: [1024]u8 = undefined;
        const lv = envStr("FUN_LOG", &eb);
        if (!(lv.len == 1 and lv[0] == '0')) {
            if (lv.len > 1 and !(lv.len == 1 and lv[0] == '1')) {
                initLog(lv);
            } else {
                var lb: [600]u8 = undefined;
                const lp = std.fmt.bufPrint(&lb, "{s}\\fun.log", .{pdir}) catch "";
                if (lp.len > 0) initLog(lp);
            }
        }
    }
    shell.history.init(pdir);
    shell.bookmarks.init(pdir);

    // T27：主题必须在第一帧之前读到 —— 页面底色和 adapter 的调色都靠它
    loadTheme(pdir);
    // 兜底：loadTheme 内部任何一步早退（路径都拼不出来那种极端情况）都不会注入，
    // 而 bgPage() 这时已经是默认纯黑 —— 不补这一下就会「外壳黑、页面还是白底」。
    // applyTheme 是幂等的，正常路径重复调一次没有副作用。
    applyTheme();

    var class_buf: [32]u16 = undefined;
    var title_buf: [128]u16 = undefined;
    var win = try win32.Window.create(
        widen(&class_buf, "FunBrowserMain"),
        widen(&title_buf, "fun"),
        @intCast(canvas_w),
        @intCast(canvas_h),
        &st,
        onEvent,
    );
    st.hwnd = win.hwnd;

    // T27：窗口最上面那一行（最小化/最大化/关闭）是系统画的，只能靠 DWM 换色。
    // 和页面底色用同一个 theme.bg，不然会出现「黑页面 + 灰标题栏」的割裂。
    win.setCaptionTheme(
        theme.dark,
        (@as(u32, theme.bg.r) << 16) | (@as(u32, theme.bg.g) << 8) | @as(u32, theme.bg.b),
        (@as(u32, theme.fg.r) << 16) | (@as(u32, theme.fg.g) << 8) | @as(u32, theme.fg.b),
    );

    // 客户区说了算：屏幕小就让步（否则窗口被系统裁剪，客户区跟画布对不上）
    {
        const cs = win.clientSize();
        if (cs.w >= 640 and cs.h >= 480) {
            canvas_w = cs.w;
            canvas_h = cs.h;
        }
    }

    var r = try gfx.Renderer.init(canvas_w, canvas_h);
    defer r.deinit();
    r.attachWindow(win.hwnd, false) catch |e| {
        st.mode = .gdi;
        std.debug.print("[app] 挂 swapchain 失败（{s}）→ GDI 1:1 上屏\n", .{@errorName(e)});
    };
    if (r.sc != null) st.mode = .dxgi;

    // 图集 4096x4096 R8 = 16 MB：单页 shelf 装箱、只增不减，1 MB 只够约 3600 个汉字，
    // 中文长页必满仓，满仓即整页字形变空白（2026-12-23 实测：打开时正常、用一会儿全空）。
    // 脏行带上传，扩到 16 MB 不会让每帧多传数据，只有首帧多传实际用到的那几行。
    var atlas = try text.Atlas.init(alloc, r.device, 4096);
    defer atlas.deinit(alloc);

    var list = drawlist.DrawList.init(alloc, canvas_w, canvas_h);
    defer list.deinit();

    var host = page.Host.init(alloc, &r, &atlas, &list);
    defer host.deinit();
    host.setViewport(@as(i32, @intCast(canvas_w)), @as(i32, @intCast(canvas_h)) - toolbar_h);
    host.content_top = toolbar_h;
    // GUI：建页面时只解析+排版，脚本等首帧上屏之后在主循环里跑（先让你看到内容）
    host.defer_scripts = true;
    host.bind();

    var nav = page.Nav.init(alloc, &host, &resolver);
    defer nav.deinit();

    var addr = page.Address{};
    var font = try text.TextSystem.init(alloc, &atlas, std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"), 14);
    defer font.deinit();
    var small = try text.TextSystem.init(alloc, &atlas, std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"), 16);
    defer small.deinit();

    st.list = &list;
    st.r = &r;
    st.host = &host;
    st.nav = &nav;
    st.addr = &addr;
    st.font = &font;
    st.small = &small;
    st.atlas = &atlas;
    {
        var eb: [16]u8 = undefined;
        const fv = envStr("FUN_FRAME", &eb);
        // FUN_PAINT_SPLIT=1：拆「宿主回调 vs litehtml 遍历」，见 page.tracePaintDoc
        page.page_mod.setPaintSplit(envStr("FUN_PAINT_SPLIT", &eb).len > 0);
        st.frame_trace = fv.len > 0 and !std.mem.eql(u8, fv, "0");
        gfx.trace_rb = st.frame_trace;
    }
    g_ready = true;
    paintFull(&st);

    printBinIdentity();
    std.debug.print("[app] driver={d} 上屏={s} 画布 {d}x{d} · 配置目录 {s}\n", .{
        r.driver_type, @tagName(st.mode), canvas_w, canvas_h, pdir,
    });

    var shot_buf: [1024]u8 = undefined;
    const shot = shotPath(&shot_buf);

    // 只有「出图模式」才允许同步抓页：产品路径必须异步（见文件头第 1 条）
    if (shot.len > 0) {
        var open_buf: [1024]u8 = undefined;
        const target = envStr("FUN_OPEN", &open_buf);
        if (target.len > 0) {
            // T24-0：出图模式也是一次「打开」—— ttfp 从这一刻算起，计数器同时清零
            g_ttfp_t0_ms = nowMs();
            g_ttfp_net_ms = 0;
            g_ttfp_js_ms = 0;
            g_ttfp_armed = false;
            page.resetDomStats();
            text.resetAtlasStats();
            const t0 = gfx.nowNs();
            const p1 = fetchPage(alloc, target);
            const t1 = gfx.nowNs();
            g_ttfp_net_ms = @divTrunc(t1 - t0, 1_000_000);
            g_pre = p1;
            // `FUN_OPEN_TIMES=n`：同一份 HTML 连开 n 次。第 2 次起 = 「二次打开同页」，
            // 字形缓存是热的，这一格才量得准。默认 1（老行为）。
            var nbuf: [16]u8 = undefined;
            const ntxt = envStr("FUN_OPEN_TIMES", &nbuf);
            const reps: usize = if (ntxt.len > 0) (std.fmt.parseInt(usize, ntxt, 10) catch 1) else 1;
            var ok = false;
            var rep: usize = 0;
            while (rep < @max(reps, 1)) : (rep += 1) {
                if (rep > 0) {
                    // 重新算一次「打开」：新文档、新排版，字形缓存是热的
                    g_ttfp_t0_ms = nowMs();
                    g_ttfp_net_ms = 0;
                    g_ttfp_js_ms = 0;
                    g_ttfp_armed = false;
                    page.resetDomStats();
                    text.resetAtlasStats();
                }
                ok = if (p1.ok) blk: {
                    text.setPrewarmSource(p1.html); // T24-P0-A2
                    nav.go(p1.url) catch break :blk false;
                    break :blk true;
                } else false;
                const t2 = gfx.nowNs();
                std.debug.print("[app] 抓取 {d} ms / 解析 {d} ms / ok={} open#{d}/{d}\n", .{
                    @divTrunc(t1 - t0, 1_000_000), @divTrunc(t2 - t1, 1_000_000), ok, rep + 1, reps,
                });
                if (ok) afterNavigate(&st);
                paintFull(&st); // 第一帧画的是空页，抓完必须重画一帧再读像素
                // 出图模式也要跑脚本：以前这里不置 script_pending，
                // 探针页的 JS 一次都没跑过（[js]/[dom]/[dom4] 永远打不出来）
                if (ok) {
                    if (st.nav.current()) |pg| {
                        if (!pg.scripts_done) st.script_pending = true;
                    }
                }
            }
            g_pre = null;
            if (p1.html.len > 0) alloc.free(p1.html);
            alloc.free(p1.url);
            if (p1.why.len > 0) alloc.free(p1.why);
            alloc.destroy(p1);
            std.debug.print("[app] 形状数={d}\n", .{list.shapeCount()});

            // 探针：`FUN_LINKGRID=1` 扫一遍网格点，报每处链接的坐标与 href（找点击目标用）
            {
                var gb: [32]u8 = undefined;
                if (envStr("FUN_LINKGRID", &gb).len > 0) linkGrid(&st);
            }
            s_shot_pending = true;
        }
    }
    if (shot.len > 0) {
        // 先跑真实消息循环一段（外部可以往里投点击/按键），到点再出图
        var hold_buf: [32]u8 = undefined;
        const hold_txt = envStr("FUN_SHOT_HOLD", &hold_buf);
        const hold_ms: i64 = if (hold_txt.len > 0) (std.fmt.parseInt(i64, hold_txt, 10) catch 0) else 0;
        if (hold_ms > 0) {
            const t_end = gfx.nowNs() + hold_ms * 1_000_000;
            while (win.pump() and gfx.nowNs() < t_end) {
                frameStep(&st);
                if (st.content_dirty or st.chrome_dirty or st.script_pending) {
                    sleepMs(1);
                } else {
                    win32.Window.waitMsg(4);
                }
            }
            std.debug.print("[app] 循环结束：加载中={} 历史={d} 条 形状={d}\n", .{
                st.loading, shell.history.count(), list.shapeCount(),
            });
        }

        const px = r.readback(std.heap.page_allocator) catch return error.ReadbackFailed;
        defer std.heap.page_allocator.free(px);
        try gfx.saveBmp(shot, px, canvas_w, canvas_h, std.heap.page_allocator);
        std.debug.print("[app] 首帧已存 {s}（{d}x{d}）\n", .{ shot, canvas_w, canvas_h });
        printPeakMem();
        return;
    }

    // 命令行带 URL：`fun.exe [--log x.log] https://...` 直接打开
    if (cli.url_len > 0) startLoad(alloc, &st, cli.url[0..cli.url_len]);

    // FUN_MON=1：每秒一行 [mon] cpu/ws/priv/vram/fps，退出打峰值。关着时只有一次 bool 判断。
    var mon = shell.perfmon.Mon.init();
    while (win.pump()) {
        frameStep(&st);
        mon.tick();
        if (st.content_dirty or st.chrome_dirty or st.script_pending) {
            // 被帧闸挡住（或还有待办）：让出 1 ms 再来，别空转
            sleepMs(1);
        } else {
            // 无事：阻塞等事件。用 1 秒超时而不是 INFINITE —— 否则静止页面时主循环
            // 永远不回来，[mon] 就停在最后一行，看不出「放着不动会不会涨」。
            win32.Window.waitMsg(1000);
        }
    }

    mon.exit();
    printPeakMem();
    shell.history.flush();
    shell.bookmarks.flush();
}
