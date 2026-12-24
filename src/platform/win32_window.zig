// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 最小 Win32 窗口（T7-B）。手写 extern，不用 @cImport（0.17.1 已移除）。
//!
//! 只做一件事：把系统消息翻译成 Event 交给调用方。
//! 不认识的消息一律 DefWindowProcW；画笔刷子一概不建（我们整帧自己画）。
//!
//! 三条必须遵守的 Win32 细节，踩过一次就够：
//!   1. WM_ERASEBKGND 返回 1（不回 0），否则系统会先刷一遍白底再让 D3D 画，闪一下。
//!   2. WM_PAINT 处理完必须 ValidateRect，不然这个区域永远"脏"，Windows 会疯狂重发 WM_PAINT，
//!      CPU 直接吃满（而且看起来像"帧率很高"）。
//!   3. WM_CLOSE 里 DestroyWindow，WM_DESTROY 里 PostQuitMessage —— 顺序反了消息泵不会退出。

const std = @import("std");

pub const HWND = *anyopaque;
pub const HINSTANCE = *anyopaque;

pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
pub const POINT = extern struct { x: i32, y: i32 };
pub const MSG = extern struct {
    hwnd: ?HWND,
    message: u32,
    wParam: usize,
    lParam: isize,
    time: u32,
    pt: POINT,
    private: u32 = 0,
};
const WndProcFn = *const fn (?HWND, u32, usize, isize) callconv(.winapi) isize;

pub const WNDCLASSEXW = extern struct {
    cbSize: u32,
    style: u32,
    lpfnWndProc: WndProcFn,
    cbClsExtra: i32,
    cbWndExtra: i32,
    hInstance: ?HINSTANCE,
    hIcon: ?*anyopaque,
    hCursor: ?*anyopaque,
    hbrBackground: ?*anyopaque,
    lpszMenuName: ?[*:0]const u16,
    lpszClassName: [*:0]const u16,
    hIconSm: ?*anyopaque,
};

pub const WM_DESTROY: u32 = 0x0002;
pub const WM_SIZE: u32 = 0x0005;
pub const WM_PAINT: u32 = 0x000F;
pub const WM_CLOSE: u32 = 0x0010;
pub const WM_ERASEBKGND: u32 = 0x0014;
pub const WM_KEYDOWN: u32 = 0x0100;
pub const WM_CHAR: u32 = 0x0102;
pub const WM_UNICHAR: u32 = 0x0109;
pub const WM_TIMER: u32 = 0x0113;
pub const WM_MOUSEMOVE: u32 = 0x0200;
pub const WM_LBUTTONDOWN: u32 = 0x0201;
pub const WM_LBUTTONUP: u32 = 0x0202;
pub const WM_MOUSEWHEEL: u32 = 0x020A;
pub const WM_QUIT: u32 = 0x0012;

pub const WS_OVERLAPPEDWINDOW: u32 = 0x00CF_0000;
pub const WS_VISIBLE: u32 = 0x1000_0000;
pub const CS_HREDRAW: u32 = 0x0002;
pub const CS_VREDRAW: u32 = 0x0001;
pub const SW_SHOW: u32 = 5;
pub const PM_REMOVE: u32 = 0x0001;
pub const VK_ESCAPE: usize = 0x1B;
pub const VK_RETURN: usize = 0x0D;
pub const VK_BACK: usize = 0x08;
pub const VK_LEFT: usize = 0x25;
pub const VK_RIGHT: usize = 0x27;
pub const VK_HOME: usize = 0x24;
pub const VK_END: usize = 0x23;
pub const VK_DELETE: usize = 0x2E;
pub const CW_USEDEFAULT: i32 = -2147483648;

extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?HINSTANCE;
extern "user32" fn RegisterClassExW(c: *const WNDCLASSEXW) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(
    ex_style: u32,
    class_name: [*:0]const u16,
    window_name: [*:0]const u16,
    style: u32,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    parent: ?HWND,
    menu: ?*anyopaque,
    inst: ?HINSTANCE,
    param: ?*anyopaque,
) callconv(.winapi) ?HWND;
extern "user32" fn DefWindowProcW(h: ?HWND, m: u32, w: usize, l: isize) callconv(.winapi) isize;
extern "user32" fn ShowWindow(h: HWND, cmd: u32) callconv(.winapi) i32;
extern "user32" fn UpdateWindow(h: HWND) callconv(.winapi) i32;
extern "user32" fn GetUpdateRect(h: HWND, r: ?*RECT, erase: i32) callconv(.winapi) i32;
extern "user32" fn IsWindowVisible(h: HWND) callconv(.winapi) i32;
extern "user32" fn SetForegroundWindow(h: HWND) callconv(.winapi) i32;
extern "user32" fn PeekMessageW(msg: *MSG, h: ?HWND, min: u32, max: u32, remove: u32) callconv(.winapi) i32;
extern "user32" fn TranslateMessage(msg: *const MSG) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(msg: *const MSG) callconv(.winapi) isize;
extern "user32" fn MsgWaitForMultipleObjectsEx(n: u32, hs: ?*const anyopaque, ms: u32, mask: u32, flags: u32) callconv(.winapi) u32;

/// MsgWaitForMultipleObjectsEx 的返回值
pub const WAIT_TIMEOUT: u32 = 258;
pub const INFINITE: u32 = 0xFFFFFFFF;
/// 队列里有任何输入（键盘/鼠标/重绘/定时器/投递消息）就醒
const QS_ALLINPUT: u32 = 0x04FF;
extern "user32" fn PostMessageW(h: HWND, m: u32, w: usize, l: isize) callconv(.winapi) i32;
extern "user32" fn GetClientRect(h: HWND, r: *RECT) callconv(.winapi) i32;
extern "user32" fn AdjustWindowRectEx(r: *RECT, style: u32, menu: i32, ex_style: u32) callconv(.winapi) i32;
extern "user32" fn InvalidateRect(h: ?HWND, r: ?*const RECT, erase: i32) callconv(.winapi) i32;
extern "user32" fn ValidateRect(h: ?HWND, r: ?*const RECT) callconv(.winapi) i32;
extern "user32" fn DestroyWindow(h: HWND) callconv(.winapi) i32;
extern "user32" fn PostQuitMessage(code: i32) callconv(.winapi) void;
extern "user32" fn IsWindow(h: ?HWND) callconv(.winapi) i32;
extern "user32" fn SetTimer(h: HWND, id: usize, ms: u32, proc: ?*anyopaque) callconv(.winapi) usize;
extern "user32" fn KillTimer(h: HWND, id: usize) callconv(.winapi) i32;
extern "user32" fn LoadCursorW(inst: ?HINSTANCE, name: usize) callconv(.winapi) ?*anyopaque;
extern "user32" fn SetWindowPos(
    h: HWND,
    after: ?HWND,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    flags: u32,
) callconv(.winapi) i32;
extern "user32" fn EnumWindows(proc: *const fn (HWND, isize) callconv(.winapi) i32, param: isize) callconv(.winapi) i32;
extern "user32" fn GetWindowThreadProcessId(h: HWND, pid: *u32) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

// 剪贴板（Ctrl+V 粘贴用；自绘窗口没有编辑控件，得自己读）
extern "user32" fn OpenClipboard(h: ?HWND) callconv(.winapi) i32;
extern "user32" fn CloseClipboard() callconv(.winapi) i32;
extern "user32" fn GetClipboardData(fmt: u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn IsClipboardFormatAvailable(fmt: u32) callconv(.winapi) i32;
extern "user32" fn GetKeyState(vk: i32) callconv(.winapi) i16;
extern "kernel32" fn GlobalLock(h: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(h: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn GlobalAlloc(flags: u32, bytes: usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalFree(h: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "user32" fn EmptyClipboard() callconv(.winapi) i32;
extern "user32" fn SetClipboardData(fmt: u32, mem: ?*anyopaque) callconv(.winapi) ?*anyopaque;

/// 自定义消息：请求粘贴（真实 Ctrl+V 之外，探针也能走同一条路径）
pub const WM_APP_PASTE: u32 = 0x8001;
/// 后台线程下载完成（成功 / 失败）。主程序的网络线程用它把结果还给 UI 线程。
pub const WM_APP_LOADED: u32 = 0x8002;
pub const WM_APP_FAILED: u32 = 0x8003;

pub const CF_UNICODETEXT: u32 = 13;
pub const VK_CONTROL: usize = 0x11;
pub const VK_V: usize = 0x56;

/// 粘贴缓冲：`Event.paste` 指向这里。够长（4 KB）能装下任何正常 URL。
var g_paste_buf: [4096]u8 = undefined;
pub var paste_count: u32 = 0;
pub var char_count: u32 = 0;

/// 一个码点编码成 UTF-8，返回字节数（0 表示非法码点）。
fn encodeUtf8(cp: u21, out: []u8) usize {
    if (cp < 0x80) {
        out[0] = @intCast(cp);
        return 1;
    } else if (cp < 0x800) {
        out[0] = @intCast(0xC0 | (cp >> 6));
        out[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        out[0] = @intCast(0xE0 | (cp >> 12));
        out[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        out[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    } else if (cp <= 0x10FFFF) {
        out[0] = @intCast(0xF0 | (cp >> 18));
        out[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
        out[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        out[3] = @intCast(0x80 | (cp & 0x3F));
        return 4;
    }
    return 0;
}

/// 读剪贴板的 CF_UNICODETEXT 并转成 UTF-8。没有文本返回 null。
/// 代理对按 UTF-16 规则合成一个码点；孤立代理项替换成 U+FFFD。
pub fn pasteFromClipboard() ?[]const u8 {
    if (IsClipboardFormatAvailable(CF_UNICODETEXT) == 0) return null;
    if (OpenClipboard(null) == 0) return null;
    defer _ = CloseClipboard();
    const h = GetClipboardData(CF_UNICODETEXT) orelse return null;
    const raw = GlobalLock(h) orelse return null;
    defer _ = GlobalUnlock(h);

    const src: [*]const u16 = @ptrCast(@alignCast(raw));
    var i: usize = 0;
    var o: usize = 0;
    while (i < 0x10000) : (i += 1) {
        const cu: u16 = src[i];
        if (cu == 0) break;
        var cp: u21 = @intCast(cu);
        if (cu >= 0xD800 and cu <= 0xDBFF) {
            const lo = src[i + 1];
            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                const hi32: u32 = @as(u32, cu) - 0xD800;
                const lo32: u32 = @as(u32, lo) - 0xDC00;
                cp = @intCast(0x10000 + (hi32 << 10) + lo32);
                i += 1;
            } else {
                cp = 0xFFFD;
            }
        } else if (cu >= 0xDC00 and cu <= 0xDFFF) {
            cp = 0xFFFD;
        }
        if (o + 4 > g_paste_buf.len) break;
        const n = encodeUtf8(cp, g_paste_buf[o..]);
        if (n == 0) break;
        o += n;
    }
    if (o == 0) return null;
    paste_count += 1;
    return g_paste_buf[0..o];
}

fn ctrlDown() bool {
    return keyDown(VK_CONTROL);
}

/// 某个虚拟键此刻是否按着（给主程序判 Ctrl+L / Alt+左 这类组合用）
pub fn keyDown(vk_raw: usize) bool {
    return (@as(u16, @bitCast(GetKeyState(@intCast(vk_raw)))) & 0x8000) != 0;
}

pub const VK_MENU: usize = 0x12; // Alt

/// 剪贴板 → 事件。成功返回 true。
fn emitPaste(ctx: *anyopaque, handler: Handler) bool {
    if (pasteFromClipboard()) |t| {
        handler(ctx, .{ .paste = t });
        return true;
    }
    return false;
}

/// 写剪贴板（UTF-8 → UTF-16）。探针用它造 Ctrl+V 的现场。
pub fn setClipboardUtf8(text: []const u8) bool {
    const dec = std.unicode.Utf8View.init(text) catch return false;
    var it = dec.iterator();
    var wbuf: [4096]u16 = undefined;
    var n: usize = 0;
    while (it.nextCodepoint()) |cp| {
        if (n + 2 >= wbuf.len) break;
        if (cp < 0x10000) {
            wbuf[n] = @intCast(cp);
            n += 1;
        } else {
            const v: u32 = cp - 0x10000;
            wbuf[n] = @intCast(0xD800 + (v >> 10));
            wbuf[n + 1] = @intCast(0xDC00 + (v & 0x3FF));
            n += 2;
        }
    }
    wbuf[n] = 0;

    if (OpenClipboard(null) == 0) return false;
    defer _ = CloseClipboard();
    _ = EmptyClipboard();
    const bytes: usize = (n + 1) * @sizeOf(u16);
    const h = GlobalAlloc(0x0042, bytes) orelse return false; // GMEM_MOVEABLE
    const p = GlobalLock(h) orelse return false;
    @memcpy(@as([*]u8, @ptrCast(p))[0..bytes], std.mem.sliceAsBytes(wbuf[0 .. n + 1]));
    _ = GlobalUnlock(h);
    if (SetClipboardData(CF_UNICODETEXT, h) == null) {
        _ = GlobalFree(h);
        return false;
    }
    return true;
}

/// 测试用：投递一条 WM_CHAR（走真实 WndProc 路径）
pub fn postChar(h: HWND, ch: u32) void {
    _ = PostMessageW(h, WM_CHAR, @intCast(ch), 0);
}

/// 测试用：投递一条"请粘贴"（真实 Ctrl+V 需要物理按键状态，探针造不出来）
pub fn postPaste(h: HWND) void {
    _ = PostMessageW(h, WM_APP_PASTE, 0, 0);
}

/// 测试用：投递一条 WM_KEYDOWN
pub fn postKey(h: HWND, vk: usize) void {
    _ = PostMessageW(h, WM_KEYDOWN, vk, 0);
}

/// 窗口事件。`close` 之后窗口就没了，别再往里发消息。
///
/// `char` 来自 WM_CHAR（真实的、已经过键盘布局/大小写/输入法处理的字符），
/// `key` 只用于控制键（VK_*）——**别再用 VK 值冒充字符**，那条老捷径在
/// 大写、符号、中文三种情况下都是错的。
/// `paste` 来自 Ctrl+V，切片指向模块内的静态缓冲，**下一次粘贴或下一次消息前有效**。
pub const Event = union(enum) {
    paint,
    size: struct { w: u32, h: u32 },
    lbutton: struct { x: i32, y: i32 },
    key: usize,
    char: u32,
    paste: []const u8,
    timer: usize,
    /// 鼠标移动（客户区坐标）。悬停高亮/手型光标靠它
    mousemove: struct { x: i32, y: i32 },
    /// 滚轮：一格 = 120，正数往上滚（跟 Win32 一致）
    wheel: i32,
    /// 后台下载回来了（true = 抓到内容，false = 失败）。结果本身在调用方自己的全局里。
    loaded: bool,
    close,
};

pub const Handler = *const fn (ctx: *anyopaque, ev: Event) void;

// 单窗口进程：WndProc 是 C 回调，拿不到闭包，只能走全局。
var g_ctx: ?*anyopaque = null;
var g_handler: ?Handler = null;

/// 诊断计数：走到 WndProc 的各消息条数（探针打出来看"消息到底来没来"）
pub var msg_paint: u32 = 0;
pub var msg_size: u32 = 0;
pub var msg_click: u32 = 0;
pub var msg_total: u32 = 0;

fn wndProc(h: ?HWND, msg: u32, wp: usize, lp: isize) callconv(.winapi) isize {
    msg_total += 1;
    if (msg == WM_PAINT) msg_paint += 1;
    if (msg == WM_SIZE) msg_size += 1;
    if (msg == WM_LBUTTONDOWN) msg_click += 1;
    const ctx = g_ctx orelse return DefWindowProcW(h, msg, wp, lp);
    const handler = g_handler orelse return DefWindowProcW(h, msg, wp, lp);
    switch (msg) {
        WM_PAINT => {
            handler(ctx, .paint);
            _ = ValidateRect(h, null);
            return 0;
        },
        WM_ERASEBKGND => return 1, // 自己画，别让系统刷底色
        WM_SIZE => {
            // 注意：wParam 低字是 SIZE_RESTORED/MINIMIZED 之类的标志，不是宽度！
            // 客户区尺寸在 lParam 里：LOWORD = cx，HIWORD = cy。
            const w: u32 = @intCast(@as(u16, @truncate(@as(usize, @bitCast(lp)))));
            const hh: u32 = @intCast(@as(u16, @truncate(@as(usize, @bitCast(lp)) >> 16)));
            handler(ctx, .{ .size = .{ .w = w, .h = hh } });
            return 0;
        },
        WM_LBUTTONDOWN => {
            const x: i32 = @intCast(@as(u16, @truncate(@as(usize, @bitCast(lp)))));
            const y: i32 = @intCast(@as(u16, @truncate(@as(usize, @bitCast(lp)) >> 16)));
            handler(ctx, .{ .lbutton = .{ .x = x, .y = y } });
            return 0;
        },
        WM_KEYDOWN => {
            // Ctrl+V：读剪贴板，交给上面做插入（没有编辑控件可转发 WM_PASTE）
            if (wp == VK_V and ctrlDown()) {
                if (emitPaste(ctx, handler)) return 0;
            }
            handler(ctx, .{ .key = wp });
            return 0;
        },
        WM_APP_PASTE => {
            _ = emitPaste(ctx, handler);
            return 0;
        },
        WM_CHAR => {
            // wParam 是 UTF-16 码元（BMP 内即码点）
            const cu: u32 = @intCast(@as(u16, @truncate(wp)));
            char_count += 1;
            handler(ctx, .{ .char = cu });
            return 0;
        },
        WM_UNICHAR => {
            if (wp == 0xFFFF) return 1; // 被问"支持 UNICHAR 吗"，答支持
            char_count += 1;
            handler(ctx, .{ .char = @intCast(wp & 0x1F_FFFF) });
            return 0;
        },
        WM_MOUSEMOVE => {
            const x: i32 = @intCast(@as(u16, @truncate(@as(usize, @bitCast(lp)))));
            const y: i32 = @intCast(@as(u16, @truncate(@as(usize, @bitCast(lp)) >> 16)));
            handler(ctx, .{ .mousemove = .{ .x = x, .y = y } });
            return 0;
        },
        WM_MOUSEWHEEL => {
            // 高字是带符号的滚动量（一格 120），低字是按键状态
            const raw: u16 = @truncate(wp >> 16);
            const delta: i16 = @bitCast(raw);
            handler(ctx, .{ .wheel = delta });
            return 0;
        },
        WM_APP_LOADED => {
            handler(ctx, .{ .loaded = true });
            return 0;
        },
        WM_APP_FAILED => {
            handler(ctx, .{ .loaded = false });
            return 0;
        },
        WM_TIMER => {
            handler(ctx, .{ .timer = wp });
            return 0;
        },
        WM_CLOSE => {
            handler(ctx, .close);
            if (h) |hw| _ = DestroyWindow(hw);
            return 0;
        },
        WM_DESTROY => {
            PostQuitMessage(0);
            return 0;
        },
        else => return DefWindowProcW(h, msg, wp, lp),
    }
}

// ---- DWM：把系统标题栏切成深色并对齐到主题（T27）--------------------------
// 原生标题栏（最小化/最大化/关闭）不归我们画，只能靠 DWM 属性改：
//   20 / 19 = DWMWA_USE_IMMERSIVE_DARK_MODE（Win11 / 20H1 用 20，1809 用 19）
//   35      = DWMWA_CAPTION_COLOR（COLORREF，Win11 22H2+）
//   36      = DWMWA_TEXT_COLOR
// 老系统上这些属性会被拒（返回非 0），拒了就当没这回事，窗口本身不受影响。
extern "dwmapi" fn DwmSetWindowAttribute(hwnd: HWND, attr: u32, pv: *const anyopaque, cb: u32) callconv(.winapi) i32;

pub const Window = struct {
    hwnd: HWND,

    /// 客户区恰好是 w×h（外框按 WS_OVERLAPPEDWINDOW 补边）。
    pub fn create(class_name: [*:0]const u16, title: [*:0]const u16, w: i32, h: i32, ctx: *anyopaque, handler: Handler) !Window {
        const inst = GetModuleHandleW(null) orelse return error.NoInstance;
        const cursor = LoadCursorW(null, 32512); // IDC_ARROW

        const wc = WNDCLASSEXW{
            .cbSize = @sizeOf(WNDCLASSEXW),
            .style = CS_HREDRAW | CS_VREDRAW,
            .lpfnWndProc = wndProc,
            .cbClsExtra = 0,
            .cbWndExtra = 0,
            .hInstance = inst,
            .hIcon = null,
            .hCursor = cursor,
            .hbrBackground = null, // 不设背景刷子：WM_ERASEBKGND 已经拦住
            .lpszMenuName = null,
            .lpszClassName = class_name,
            .hIconSm = null,
        };
        if (RegisterClassExW(&wc) == 0) {
            // 已经注册过（同一进程第二次建窗）不算错
        }

        var rect = RECT{ .left = 0, .top = 0, .right = w, .bottom = h };
        _ = AdjustWindowRectEx(&rect, WS_OVERLAPPEDWINDOW, 0, 0);

        g_ctx = ctx;
        g_handler = handler;

        const hwnd = CreateWindowExW(
            0,
            class_name,
            title,
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            rect.right - rect.left,
            rect.bottom - rect.top,
            null,
            null,
            inst,
            null,
        ) orelse return error.CreateWindowFailed;

        _ = ShowWindow(hwnd, SW_SHOW);
        _ = UpdateWindow(hwnd);
        return .{ .hwnd = hwnd };
    }

    /// 标题栏跟随主题（T27）。bg/fg 是普通 RGB（0xRRGGBB），内部转成 COLORREF(0x00BBGGRR)。
    /// 只在 dark=true 时改颜色；关掉深色就把标题栏交回系统。
    pub fn setCaptionTheme(self: Window, dark: bool, bg: u32, fg: u32) void {
        var on: i32 = if (dark) 1 else 0;
        if (DwmSetWindowAttribute(self.hwnd, 20, &on, @sizeOf(i32)) != 0) {
            _ = DwmSetWindowAttribute(self.hwnd, 19, &on, @sizeOf(i32));
        }
        if (!dark) return;
        // RGB -> COLORREF：0x00BBGGRR
        const cap: u32 = ((bg & 0xFF) << 16) | (bg & 0x00FF00) | ((bg >> 16) & 0xFF);
        const txt: u32 = ((fg & 0xFF) << 16) | (fg & 0x00FF00) | ((fg >> 16) & 0xFF);
        _ = DwmSetWindowAttribute(self.hwnd, 35, &cap, @sizeOf(u32));
        _ = DwmSetWindowAttribute(self.hwnd, 36, &txt, @sizeOf(u32));
    }

    pub fn clientSize(self: Window) struct { w: u32, h: u32 } {
        var r = RECT{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        _ = GetClientRect(self.hwnd, &r);
        return .{ .w = @intCast(@max(r.right - r.left, 0)), .h = @intCast(@max(r.bottom - r.top, 0)) };
    }

    /// 处理掉当前排队的所有消息。返回 false 表示收到 WM_QUIT。
    ///
    /// 注意：PeekMessage 在带 hWnd 过滤时不一定会替我们合成 WM_PAINT（实测 25 条消息里 0 条 WM_PAINT，
    /// InvalidateRect 标了脏也不来）。所以队列排空后自己查一次更新区，非空就 UpdateWindow 直接把
    /// WM_PAINT 送进 WndProc —— 这样"点一下 → 重画一帧"不依赖消息合成行为。
    pub fn pump(self: Window) bool {
        var msg: MSG = undefined;
        while (PeekMessageW(&msg, self.hwnd, 0, 0, PM_REMOVE) != 0) {
            if (msg.message == WM_QUIT) return false;
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
        var rc: RECT = undefined;
        if (GetUpdateRect(self.hwnd, &rc, 0) != 0) _ = UpdateWindow(self.hwnd);
        return true;
    }

    /// 阻塞到「队列里有事」或超时（INFINITE = 一直等）。**不消费消息**，醒来仍由 pump 处理。
    ///
    /// 为什么要有这个：原来是「非阻塞取消息 + 没事 sleepMs(8)」。消息到达时刻在休眠窗口里
    /// 均匀分布，按 M/D/1 的轮询等待，每次交互平均白等 τ/2 = 4 ms、最坏 8 ms —— 而一帧滚动
    /// 只要 0.2 ms。也就是说交互延迟的九成在「等醒」，不在算。改成事件驱动后这段直接归零。
    /// 异步完成走的是 PostMessageW（WM_APP_LOADED / WM_APP_FAILED），同样会把它唤醒。
    pub fn waitMsg(timeout_ms: u32) void {
        _ = MsgWaitForMultipleObjectsEx(0, null, timeout_ms, QS_ALLINPUT, 0);
    }

    pub fn isVisible(self: Window) bool {
        return IsWindowVisible(self.hwnd) != 0;
    }

    pub fn invalidate(self: Window, r: ?*const RECT) void {
        _ = InvalidateRect(self.hwnd, r, 0);
    }

    /// 只对测试有用：往自己队列里塞一条鼠标消息，走真实的 WndProc → WM_PAINT 路径。
    pub fn postClick(self: Window, x: i32, y: i32) void {
        const lp: isize = @bitCast(@as(usize, @as(u16, @intCast(x))) | (@as(usize, @as(u16, @intCast(y))) << 16));
        _ = PostMessageW(self.hwnd, WM_LBUTTONDOWN, 0, lp);
    }

    pub fn setTimer(self: Window, id: usize, ms: u32) void {
        _ = SetTimer(self.hwnd, id, ms, null);
    }

    pub fn killTimer(self: Window, id: usize) void {
        _ = KillTimer(self.hwnd, id);
    }

    /// 改客户区尺寸（测试 WM_SIZE → swapchain 重建那条路）
    pub fn resizeClient(self: Window, w: i32, h: i32) void {
        var rect = RECT{ .left = 0, .top = 0, .right = w, .bottom = h };
        _ = AdjustWindowRectEx(&rect, WS_OVERLAPPEDWINDOW, 0, 0);
        _ = SetWindowPos(self.hwnd, null, 0, 0, rect.right - rect.left, rect.bottom - rect.top, 0x0002 | 0x0004); // NOMOVE | NOZORDER
    }

    pub fn destroy(self: Window) void {
        _ = DestroyWindow(self.hwnd);
    }

    pub fn alive(self: Window) bool {
        return IsWindow(self.hwnd) != 0;
    }
};

// ---------- GDI 兜底上屏 + 窗口抓屏 --------------------------------------
// 为什么需要：Session 0（服务会话）里 DXGI 的 CreateSwapChain 会返回
// DXGI_ERROR_NOT_CURRENTLY_AVAILABLE(0x887A0022)——那不是代码错，是没有交互桌面。
// 于是留一条 GDI 路：把画布用 StretchDIBits 1:1 贴到窗口 DC 上。
// 抓屏也走 GDI：从窗口 DC 里 BitBlt 出来，拿到的是**真正显示在窗口里的像素**，
// 这比读后缓冲更硬——它连窗口系统这一层也一起验了。

const BITMAPINFOHEADER = extern struct {
    biSize: u32,
    biWidth: i32,
    biHeight: i32,
    biPlanes: u16,
    biBitCount: u16,
    biCompression: u32,
    biSizeImage: u32,
    biXPelsPerMeter: i32,
    biYPelsPerMeter: i32,
    biClrUsed: u32,
    biClrImportant: u32,
};
const BITMAPINFO = extern struct {
    bmiHeader: BITMAPINFOHEADER,
    bmiColors: [1]u32,
};

extern "user32" fn GetDC(h: ?HWND) callconv(.winapi) ?*anyopaque;
extern "user32" fn ReleaseDC(h: ?HWND, dc: ?*anyopaque) callconv(.winapi) i32;
extern "gdi32" fn StretchDIBits(
    dc: ?*anyopaque,
    x_dst: i32,
    y_dst: i32,
    w_dst: i32,
    h_dst: i32,
    x_src: i32,
    y_src: i32,
    w_src: i32,
    h_src: i32,
    bits: ?*const anyopaque,
    bmi: *const BITMAPINFO,
    usage: u32,
    rop: u32,
) callconv(.winapi) i32;
extern "gdi32" fn CreateCompatibleDC(dc: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteDC(dc: ?*anyopaque) callconv(.winapi) i32;
extern "gdi32" fn CreateDIBSection(
    dc: ?*anyopaque,
    bmi: *const BITMAPINFO,
    usage: u32,
    bits: *?*anyopaque,
    section: ?*anyopaque,
    offset: u32,
) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn SelectObject(dc: ?*anyopaque, obj: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteObject(obj: ?*anyopaque) callconv(.winapi) i32;
extern "gdi32" fn BitBlt(
    dst: ?*anyopaque,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    src: ?*anyopaque,
    sx: i32,
    sy: i32,
    rop: u32,
) callconv(.winapi) i32;

fn makeBmi(w: u32, h: u32) BITMAPINFO {
    return .{
        .bmiHeader = .{
            .biSize = @sizeOf(BITMAPINFOHEADER),
            .biWidth = @intCast(w),
            .biHeight = -@as(i32, @intCast(h)), // 负 = 自上而下，和画布内存顺序一致
            .biPlanes = 1,
            .biBitCount = 32,
            .biCompression = 0, // BI_RGB
            .biSizeImage = w * h * 4,
            .biXPelsPerMeter = 3780,
            .biYPelsPerMeter = 3780,
            .biClrUsed = 0,
            .biClrImportant = 0,
        },
        .bmiColors = .{0},
    };
}

/// 把 RGBA 画布 1:1 贴到窗口客户区（GDI 路的 present）
pub fn blitRgba(h: HWND, buf: []const u8, w: u32, hgt: u32) void {
    if (w == 0 or hgt == 0) return;
    const dc = GetDC(h) orelse return;
    defer _ = ReleaseDC(h, dc);
    var bmi = makeBmi(w, hgt);
    _ = StretchDIBits(
        dc,
        0,
        0,
        @intCast(w),
        @intCast(hgt),
        0,
        0,
        @intCast(w),
        @intCast(hgt),
        buf.ptr,
        &bmi,
        0, // DIB_RGB_COLORS
        0x00CC0020, // SRCCOPY
    );
}

    /// 把一块行紧凑的 RGBA（w×hgt）贴到窗口客户区的 (dx,dy)。
    /// 与 blitRgba 的区别：不重画整窗，只搬变化矩形——配合 readbackRect 使用。
    pub fn blitRgbaAt(h: HWND, buf: []const u8, w: u32, hgt: u32, dx: i32, dy: i32) void {
        if (w == 0 or hgt == 0) return;
        const dc = GetDC(h) orelse return;
        defer _ = ReleaseDC(h, dc);
        var bmi = makeBmi(w, hgt);
        _ = StretchDIBits(
            dc,
            dx,
            dy,
            @intCast(w),
            @intCast(hgt),
            0,
            0,
            @intCast(w),
            @intCast(hgt),
            buf.ptr,
            &bmi,
            0, // DIB_RGB_COLORS
            0x00CC0020, // SRCCOPY
        );
    }

/// 一帧里要贴多次时：先 dcBegin，反复 blitRgbaAtDc，最后 dcEnd。
/// 每次 GetDC/ReleaseDC 在本机（SESSION 0 窗口 DC）是 ~0.5 ms 级的往返，别按块取。
pub fn dcBegin(h: HWND) ?*anyopaque {
    return GetDC(h);
}

pub fn dcEnd(h: HWND, dc: ?*anyopaque) void {
    if (dc != null) _ = ReleaseDC(h, dc);
}

/// 同 blitRgbaAt，但用调用方给的 DC（配合 dcBegin/dcEnd 批量贴）。
pub fn blitRgbaAtDc(dc: ?*anyopaque, buf: []const u8, w: u32, hgt: u32, dx: i32, dy: i32) void {
    if (dc == null or w == 0 or hgt == 0 or buf.len == 0) return;
    var bmi = makeBmi(w, hgt);
    _ = StretchDIBits(
        dc,
        dx,
        dy,
        @intCast(w),
        @intCast(hgt),
        0,
        0,
        @intCast(w),
        @intCast(hgt),
        buf.ptr,
        &bmi,
        0,
        0x00CC0020,
    );
}

/// 从窗口客户区抓一帧，返回 RGBA（行紧凑）。调用方 free。
pub fn captureClient(h: HWND, alloc: std.mem.Allocator, w: u32, hgt: u32) ![]u8 {
    const src = GetDC(h) orelse return error.NoDC;
    defer _ = ReleaseDC(h, src);
    const mem = CreateCompatibleDC(src) orelse return error.NoDC;
    defer _ = DeleteDC(mem);

    var bmi = makeBmi(w, hgt);
    var bits_op: ?*anyopaque = null;
    const bmp = CreateDIBSection(src, &bmi, 0, &bits_op, null, 0) orelse return error.NoDib;
    defer _ = DeleteObject(bmp);
    const old = SelectObject(mem, bmp);
    defer _ = SelectObject(mem, old);

    if (BitBlt(mem, 0, 0, @intCast(w), @intCast(hgt), src, 0, 0, 0x00CC0020) == 0)
        return error.BitBltFailed;

    const n: usize = @as(usize, w) * @as(usize, hgt) * 4;
    const out = try alloc.alloc(u8, n);
    const p: [*]const u8 = @ptrCast(bits_op.?);
    // DIB 是 BGRA，alpha 常常是 0 —— 统一补成 255，比的时候只看 RGB
    var i: usize = 0;
    while (i < n) : (i += 4) {
        out[i + 0] = p[i + 2];
        out[i + 1] = p[i + 1];
        out[i + 2] = p[i + 0];
        out[i + 3] = 255;
    }
    return out;
}

extern "user32" fn SetWindowTextW(h: ?HWND, s: [*:0]const u16) callconv(.winapi) i32;

/// 改窗口标题（把网页 <title> 显示到标题栏上）
pub fn setWindowText(h: HWND, text: []const u8, buf: []u16) void {
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], text) catch return;
    buf[n] = 0;
    _ = SetWindowTextW(h, buf[0..n :0]);
}

/// 直接按句柄把一个窗口标脏（handler 里拿不到 Window 值时的入口）
pub fn invalidateHandle(h: HWND) void {
    _ = InvalidateRect(h, null, 0);
}

/// 给窗口塞一条 WM_CLOSE（探针里模拟用户点叉）
pub fn postClose(h: HWND) void {
    _ = PostMessageW(h, WM_CLOSE, 0, 0);
}

/// 本进程还剩几个顶层窗口（验收用：关窗后必须是 0）
pub fn countProcessWindows() u32 {
    const Ctx = struct {
        var pid: u32 = 0;
        var n: u32 = 0;
        fn cb(h: HWND, _: isize) callconv(.winapi) i32 {
            var p: u32 = 0;
            _ = GetWindowThreadProcessId(h, &p);
            if (p == pid) n += 1;
            return 1;
        }
    };
    Ctx.pid = GetCurrentProcessId();
    Ctx.n = 0;
    _ = EnumWindows(&Ctx.cb, 0);
    return Ctx.n;
}
