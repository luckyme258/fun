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

const bg_page = drawlist.Color{ .r = 0xFF, .g = 0xFF, .b = 0xFF, .a = 255 };
const chrome_bg = drawlist.Color{ .r = 0x22, .g = 0x25, .b = 0x2C, .a = 255 };
const btn_bg = drawlist.Color{ .r = 0x2A, .g = 0x2D, .b = 0x35, .a = 255 };
const btn_bg_off = drawlist.Color{ .r = 0x20, .g = 0x22, .b = 0x28, .a = 255 };
const ink_on = drawlist.Color{ .r = 0xE6, .g = 0xE8, .b = 0xEC, .a = 255 };
const ink_off = drawlist.Color{ .r = 0x55, .g = 0x59, .b = 0x62, .a = 255 };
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
    const res = fetchPage(alloc, j.url);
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
    if (g_busy) return; // 一次只跑一个
    const hwnd = s.hwnd orelse return;
    const copy = alloc.dupe(u8, url) catch return;
    g_busy = true;
    s.loading = true;
    s.hist_open = false;
    s.chrome_dirty = true;
    s.content_dirty = true;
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

    content_dirty: bool = true,
    chrome_dirty: bool = true,
    loading: bool = false,
    /// 历史下拉是否展开
    hist_open: bool = false,
    mode: enum { dxgi, gdi } = .gdi,
};

var st: State = undefined;
/// 建窗时消息会立刻打进来，那时 st 还没挂好
var g_ready = false;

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
    s.list.fillRect(cr.x, cr.y, cr.w, cr.h, chrome_bg) catch {};

    paintButton(s, backRect(), "\u{2190}", s.nav.canBack(), null);
    paintButton(s, forwardRect(), "\u{2192}", s.nav.canForward(), null);

    // 框和边由 Address 自己画（专注态还会换成强调色），这里只把它的位置给它
    s.addr.draw(s.list, s.font, s.r.ctx, addressRect(), s.addr.editing);

    const url = currentUrl(s);
    const starred = url.len > 0 and shell.bookmarks.has(url);
    paintButton(s, starRect(), if (starred) "\u{2605}" else "\u{2606}", true, if (starred) ink_star else null);
    paintButton(s, histRect(), "\u{2261}", true, null);
    paintButton(s, dlRect(), "\u{2193}", true, null);

    if (s.loading) {
        const bar = addressRect();
        s.list.fillRect(bar.x, @floatFromInt(toolbar_h - 2), bar.w, 2, accent) catch {};
    }
    if (s.hist_open) paintHistoryPanel(s);
}

fn paintContent(s: *State) void {
    const cr = contentRect();
    s.list.fillRect(cr.x, cr.y, cr.w, cr.h, bg_page) catch {};
    if (s.nav.current()) |p| {
        _ = p.draw(contentRectZ());
        // 一个像素都没排出来：这页基本靠 JS 现算。别留白屏，说清楚
        if (p.maxScroll() <= 0) {
            const lh = s.small.face.lineHeight();
            var by = cr.y + 28 + s.small.face.ascent();
            _ = s.small.appendRun(s.list, s.r.ctx, "这页没有可渲染的内容", cr.x + 24, by, ink_on) catch {};
            by += lh * 1.6;
            _ = s.small.appendRun(s.list, s.r.ctx, "多半是整页由 JavaScript 现算，fun 目前只跑内联脚本", cr.x + 24, by, ink_off) catch {};
        }
    }
}

/// 图集 SRV 是懒建的（第一次 flush 才有），所以每帧提交前补挂；挂上就不再动。
fn syncAtlas(s: *State) void {
    if (s.atlas_bound) return;
    if (s.atlas.srv) |srv| {
        s.r.attachTexture(0, srv);
        s.atlas_bound = true;
    }
}

fn presentShown(s: *State) void {
    switch (s.mode) {
        .dxgi => _ = s.r.present(),
        .gdi => {
            const buf = s.r.readback(std.heap.page_allocator) catch return;
            defer std.heap.page_allocator.free(buf);
            if (s.hwnd) |hw| win32.blitRgba(hw, buf, canvas_w, canvas_h);
        },
    }
}

fn paintFull(s: *State) void {
    s.list.reset(bg_page);
    paintContent(s);
    paintChrome(s);
    syncAtlas(s);
    s.r.clear(bg_page);
    s.r.submitList(s.list);
    presentShown(s);
    s.content_dirty = false;
    s.chrome_dirty = false;
}

fn paintChromeOnly(s: *State) void {
    s.list.reset(bg_page);
    paintChrome(s);
    syncAtlas(s);
    s.r.submitListClipped(s.list, chromeRect());
    presentShown(s);
    s.chrome_dirty = false;
}

fn paintContentOnly(s: *State) void {
    s.list.reset(bg_page);
    paintContent(s);
    syncAtlas(s);
    s.r.submitListClipped(s.list, contentRect());
    presentShown(s);
    s.content_dirty = false;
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

fn afterNavigate(s: *State) void {
    if (s.nav.current()) |p| {
        p.scroll_y = 0;
        std.debug.print("[page] 可滚高度={d} 宽={d} 内容顶={d} 脚本={d}/{d}跳{d} 超时={} 脚本字节={d}\n", .{ p.maxScroll(), p.width, p.content_top, p.scripts_ran, p.scripts_external, p.scripts_skipped, p.script.timed_out, p.script_budget.bytes });
    }
    shell.history.record(currentUrl(s), s.host.captionText());
    syncAddress(s);
    updateTitle(s);
    s.content_dirty = true;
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
    s.loading = false;
    s.chrome_dirty = true;

    const p = item orelse return;
    std.debug.print("[load] {s} status={d} bytes={d}\n", .{ p.url, p.status, p.html.len });
    const alloc = std.heap.page_allocator;
    defer {
        alloc.free(p.url);
        if (p.html.len > 0) alloc.free(p.html);
        if (p.why.len > 0) alloc.free(p.why);
        alloc.destroy(p);
    }

    if (!ok or !p.ok) {
        const html = errorHtml(alloc, p.url, p.why) orelse return;
        var fake = Load{ .url = p.url, .html = html, .ok = true, .why = &.{}, .status = 0 };
        g_pre = &fake;
        defer g_pre = null;
        s.nav.go(p.url) catch {};
        alloc.free(html);
        afterNavigate(s);
        return;
    }

    g_pre = p;
    defer g_pre = null;
    s.nav.go(p.url) catch |e| {
        std.debug.print("[app] 解析失败 {s}：{s}\n", .{ p.url, @errorName(e) });
        return;
    };
    afterNavigate(s);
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
    s.content_dirty = true;
    s.chrome_dirty = true;
    s.hist_open = false;
}

fn goForward(s: *State) void {
    if (!s.nav.forward()) return;
    s.addr.blur();
    syncAddress(s);
    updateTitle(s);
    s.content_dirty = true;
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
            s.content_dirty = true;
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
                s.content_dirty = true;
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
        .size => {},
        .close => {},
        .timer => {},
        .loaded => |ok| onLoaded(s, ok),
        .wheel => |d| {
            if (s.hist_open) {
                s.hist_open = false;
                s.chrome_dirty = true;
                s.content_dirty = true;
            } else if (s.nav.current()) |p| {
                const dy = -@divTrunc(d, 120) * 72;
                if (dy != 0 and p.scrollBy(dy)) s.content_dirty = true;
            }
        },
        .lbutton => |pt| onClick(s, @floatFromInt(pt.x), @floatFromInt(pt.y)),
        .key => |vk| handleKey(s, vk),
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
            s.content_dirty = true;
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

    var prof: [512]u8 = undefined;
    const pdir = profileDir(&prof);
    shell.history.init(pdir);
    shell.bookmarks.init(pdir);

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

    var atlas = try text.Atlas.init(alloc, r.device, 1024);
    defer atlas.deinit(alloc);

    var list = drawlist.DrawList.init(alloc, canvas_w, canvas_h);
    defer list.deinit();

    var host = page.Host.init(alloc, &r, &atlas, &list);
    defer host.deinit();
    host.setViewport(@as(i32, @intCast(canvas_w)), @as(i32, @intCast(canvas_h)) - toolbar_h);
    host.content_top = toolbar_h;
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
    g_ready = true;
    paintFull(&st);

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
            const t0 = gfx.nowNs();
            const p1 = fetchPage(alloc, target);
            const t1 = gfx.nowNs();
            g_pre = p1;
            const ok = if (p1.ok) blk: {
                nav.go(p1.url) catch break :blk false;
                break :blk true;
            } else false;
            g_pre = null;
            const t2 = gfx.nowNs();
            std.debug.print("[app] 抓取 {d} ms / 解析 {d} ms / ok={}\n", .{
                @divTrunc(t1 - t0, 1_000_000), @divTrunc(t2 - t1, 1_000_000), ok,
            });
            if (p1.html.len > 0) alloc.free(p1.html);
            alloc.free(p1.url);
            if (p1.why.len > 0) alloc.free(p1.why);
            alloc.destroy(p1);
            if (ok) afterNavigate(&st);
            paintFull(&st); // 第一帧画的是空页，抓完必须重画一帧再读像素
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
                if (st.content_dirty and st.chrome_dirty) {
                    paintFull(&st);
                } else if (st.content_dirty) {
                    paintContentOnly(&st);
                } else if (st.chrome_dirty) {
                    paintChromeOnly(&st);
                }
                sleepMs(4);
            }
            std.debug.print("[app] 循环结束：加载中={} 历史={d} 条 形状={d}\n", .{
                st.loading, shell.history.count(), list.shapeCount(),
            });
        }

        const px = r.readback(std.heap.page_allocator) catch return error.ReadbackFailed;
        defer std.heap.page_allocator.free(px);
        try gfx.saveBmp(shot, px, canvas_w, canvas_h, std.heap.page_allocator);
        std.debug.print("[app] 首帧已存 {s}（{d}x{d}）\n", .{ shot, canvas_w, canvas_h });
        return;
    }

    // 命令行带 URL：`fun.exe https://...` 直接打开（桌面快捷方式/自测都方便）
    {
        var arg_buf: [1024]u8 = undefined;
        const arg = argUrl(&arg_buf);
        if (arg.len > 0) startLoad(alloc, &st, arg);
    }

    while (win.pump()) {
        // JS 侧跳转随时可能来（location.href / replace / 定时器里改地址），每帧查一次
        pollScriptNav(&st);
        if (st.content_dirty and st.chrome_dirty) {
            paintFull(&st);
        } else if (st.content_dirty) {
            paintContentOnly(&st);
        } else if (st.chrome_dirty) {
            paintChromeOnly(&st);
        }
        // 没事就小睡：不空转烧 CPU（这是老机器，空转很贵）
        if (!st.content_dirty and !st.chrome_dirty) sleepMs(8);
    }

    shell.history.flush();
    shell.bookmarks.flush();
}
