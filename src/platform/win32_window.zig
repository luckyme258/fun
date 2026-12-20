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

/// 窗口事件。`close` 之后窗口就没了，别再往里发消息。
pub const Event = union(enum) {
    paint,
    size: struct { w: u32, h: u32 },
    lbutton: struct { x: i32, y: i32 },
    key: usize,
    timer: usize,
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
            handler(ctx, .{ .key = wp });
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
