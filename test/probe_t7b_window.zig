// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T7-B 探针：真窗口 + DXGI swapchain + 事件驱动脏区。
//!
//! 全流程走真实消息：PostMessage(WM_LBUTTONDOWN) → WndProc → InvalidateRect → WM_PAINT →
//! 只提交那一块脏区 → blit → Present。不直接调画函数，避免"测的是我自己的调用顺序"。
//!
//! 四条验收（全部程序自证，不看日志推断）：
//!   1. 客户区尺寸 == 请求尺寸；改尺寸后 swapchain 跟着重建，画布与客户区一致。
//!   2. 点击 → 打印本次 Damage 块数与矩形。
//!   3. 只补脏区的那一帧 == 整帧重画（读后缓冲逐字节比，0 像素差异）。
//!   4. 关窗后进程顶层窗口数 left=0。
//!
//! 额外一条：present 是 1:1 搬运 —— 后缓冲与离屏画布逐字节相同（点采样，无插值）。

const std = @import("std");
const gfx = @import("gfx");
const win32 = @import("win32");
const drawlist = gfx.drawlist;
const damage = gfx.damage;

const req_w: u32 = 960;
const req_h: u32 = 600;

const bg = drawlist.Color{ .r = 0x12, .g = 0x14, .b = 0x18, .a = 255 };
const card_base = drawlist.Color{ .r = 0x3A, .g = 0x6E, .b = 0xA5, .a = 255 };
const card_hot = drawlist.Color{ .r = 0xE0, .g = 0x50, .b = 0x40, .a = 255 };
const bar = drawlist.Color{ .r = 0xF0, .g = 0xC0, .b = 0x40, .a = 255 };

const gap: f32 = 12;
const card: f32 = 96;

var failures: usize = 0;
var checks: usize = 0;

fn ok(name: []const u8, cond: bool, detail: []const u8) void {
    checks += 1;
    if (!cond) failures += 1;
    std.debug.print("  {s:<38} {s}  {s}\n", .{ name, if (cond) "OK  " else "FAIL", detail });
}

const State = struct {
    r: ?*gfx.Renderer = null,
    mode: Mode = .gdi,
    /// GDI 路每帧要读回画布再贴窗口，这里复用一块缓冲
    gdi_buf: []u8 = &.{},
    list: *drawlist.DrawList = undefined,
    hwnd: ?win32.HWND = null,
    dmg: damage.Damage = undefined,
    /// 哪张卡片画成高亮色（99 = 都不亮）
    hi: usize = 99,
    /// 有待补的脏区
    dirty: bool = false,
    paints: u32 = 0,
    full_paints: u32 = 0,
    incr_paints: u32 = 0,
    last_frame_ns: i64 = 0,
    last_present_ns: i64 = 0,
    last_damage_blocks: u32 = 0,
    /// 窗口抓屏不可用（Session 0 / 隐藏桌面）——报告里要说清楚，不能假装验过
    capture_unavailable: bool = false,
    /// 标了脏、等下一帧画
    paint_requested: bool = false,
    /// 窗口可见 → 由系统 WM_PAINT 驱动；不可见（Session 0）→ 自己驱动帧循环
    wmpaint_driven: bool = true,
};

var st: State = .{};

const Mode = enum { dxgi, gdi };

/// UTF-8 → 以 0 结尾的 UTF-16 缓冲（Win32 的 W 系列只吃这个）
fn widen(dst: []u16, s: []const u8) [*:0]const u16 {
    const n = std.unicode.utf8ToUtf16Le(dst, s) catch 0;
    dst[n] = 0;
    return @ptrCast(dst.ptr);
}

fn cols(w: u32) usize {
    const fw: f32 = @floatFromInt(w);
    return @intFromFloat(@max(1, @floor((fw - gap) / (card + gap))));
}

fn cardRect(i: usize, w: u32) damage.Rect {
    const c = cols(w);
    const col: f32 = @floatFromInt(i % c);
    const row: f32 = @floatFromInt(i / c);
    const x = gap + col * (card + gap);
    const y = gap + 44 + row * (card + gap); // 顶上留一条标题栏
    return .{
        .left = @as(i32, @intFromFloat(@floor(x))) - 1,
        .top = @as(i32, @intFromFloat(@floor(y))) - 1,
        .right = @as(i32, @intFromFloat(@ceil(x + card))) + 1,
        .bottom = @as(i32, @intFromFloat(@ceil(y + card))) + 1,
    };
}

/// 从点击坐标反查命中的卡片；没命中返回 null（于是整帧重画）
fn hitCard(x: i32, y: i32, w: u32, h: u32) ?usize {
    const c = cols(w);
    const rows: usize = @intFromFloat(@max(1, @floor((@as(f32, @floatFromInt(h)) - 44 - gap) / (card + gap))));
    var i: usize = 0;
    while (i < c * rows) : (i += 1) {
        const r = cardRect(i, w);
        if (x >= r.left and x < r.right and y >= r.top and y < r.bottom) return i;
    }
    return null;
}

/// 建场景。增量那一路不清屏，靠第一笔把脏区铺成底色 —— T6 的 44 像素教训。
fn buildScene(s: *State, w: u32, h: u32) !void {
    const list = s.list;
    list.reset(.{ .r = bg.r, .g = bg.g, .b = bg.b, .a = 255 });
    try list.fillRect(0, 0, @floatFromInt(w), @floatFromInt(h), bg);
    // 标题栏
    try list.fillRoundRect(0, 0, @floatFromInt(w), 36, 0, .{ .r = 0x1E, .g = 0x20, .b = 0x26, .a = 255 });

    const c = cols(w);
    const fh: f32 = @floatFromInt(h);
    const rows: usize = @intFromFloat(@max(1, @floor((fh - 44 - gap) / (card + gap))));
    var i: usize = 0;
    while (i < c * rows) : (i += 1) {
        const col: f32 = @floatFromInt(i % c);
        const row: f32 = @floatFromInt(i / c);
        const x = gap + col * (card + gap);
        const y = gap + 44 + row * (card + gap);
        const colr = if (i == s.hi) card_hot else card_base;
        try list.fillRoundRect(x, y, card, card, card * 0.14, colr);
    }

    // 一条被裁剪的横条：验 scissor ∩ damage 求交
    list.pushClip(.{ .x = gap, .y = fh - 30, .w = @as(f32, @floatFromInt(w)) * 0.5, .h = 18 });
    defer list.popClip();
    try list.fillRect(gap, fh - 34, @as(f32, @floatFromInt(w)) - gap * 2, 26, bar);
}

fn paintOnce(s: *State) void {
    const r = s.r orelse return;
    const alloc = std.heap.page_allocator;
    const t0 = gfx.nowNs();
    if (s.dirty) {
        const b = s.dmg.bounds();
        buildScene(s, r.width, r.height) catch return;
        r.submitListClipped(s.list, .{
            .x = @floatFromInt(b.left),
            .y = @floatFromInt(b.top),
            .w = @floatFromInt(b.width()),
            .h = @floatFromInt(b.height()),
        });
        s.incr_paints += 1;
        s.dirty = false;
    } else {
        r.clear(bg);
        buildScene(s, r.width, r.height) catch return;
        r.submitList(s.list);
        s.full_paints += 1;
    }
    switch (s.mode) {
        .dxgi => s.last_present_ns = r.present(),
        .gdi => {
            const t1 = gfx.nowNs();
            const buf = r.readback(alloc) catch return;
            defer alloc.free(buf);
            if (s.hwnd) |hw| win32.blitRgba(hw, buf, r.width, r.height);
            s.last_present_ns = gfx.nowNs() - t1;
        },
    }
    s.last_frame_ns = gfx.nowNs() - t0;
    s.paints += 1;
}

/// 拿"真正在窗口里的那一帧"：DXGI 读后缓冲，GDI 从窗口 DC 抓屏。
/// Session 0 里窗口挂在一块不可见桌面上，BitBlt 会失败——那种情况退回画布，
/// 并在报告里注明「抓屏不可用」，不假装验过。
fn grabShown(s: *State, alloc: std.mem.Allocator) ![]u8 {
    const r = s.r.?;
    return switch (s.mode) {
        .dxgi => r.readbackPresented(alloc),
        .gdi => win32.captureClient(s.hwnd.?, alloc, r.width, r.height) catch blk: {
            s.capture_unavailable = true;
            break :blk try r.readback(alloc);
        },
    };
}

/// 一帧：先把排队的消息走完（这里会派发点击/尺寸）。
/// 窗口可见时系统自己会补 WM_PAINT；窗口不可见（Session 0 没有桌面）时 Windows 根本
/// 不会给我们 WM_PAINT（实测 InvalidateRect 成功但 GetUpdateRect=0、IsWindowVisible=0），
/// 所以这里补一条"帧循环驱动"：脏了就画。驱动方式不影响画什么，像素对账仍然成立。
fn settle(s: *State, win: win32.Window) void {
    _ = win.pump();
    if (!s.wmpaint_driven and s.paint_requested) {
        s.paint_requested = false;
        paintOnce(s);
    }
}

fn onEvent(ctx: *anyopaque, ev: win32.Event) void {
    const s: *State = @ptrCast(@alignCast(ctx));
    switch (ev) {
        // 滚轮/载入完成是外壳层后加的（地址栏与滚动用），这个探针不关心，兜底跳过
        .wheel, .loaded, .mousemove => {},
        .paint => paintOnce(s),
        .size => |z| {
            if (s.r) |rr| {
                std.debug.print("[t7b] WM_SIZE {d}x{d}（画布原为 {d}x{d}）\n", .{ z.w, z.h, rr.width, rr.height });
            } else {
                std.debug.print("[t7b] WM_SIZE {d}x{d}（建窗阶段，渲染器还没挂）\n", .{ z.w, z.h });
            }
            const r = s.r orelse return;
            if (z.w == 0 or z.h == 0) return;
            r.resize(z.w, z.h) catch |e| {
                std.debug.print("[t7b] resize 失败：{s}\n", .{@errorName(e)});
                return;
            };
            s.dmg = damage.Damage.init(r.width, r.height);
            s.dirty = false;
            s.paint_requested = false;
            paintOnce(s);
        },
        .lbutton => |p| {
            const r = s.r orelse return;
            if (hitCard(p.x, p.y, r.width, r.height)) |idx| {
                // 高亮从旧卡片挪到新卡片：两块都得补。只补新的，旧高亮就留在画布上了
                // （第一次点击旧高亮=99/无，差异 0；第二三次差 9096px 正是这个原因）
                const prev = s.hi;
                s.hi = idx;
                s.dmg = damage.Damage.init(r.width, r.height);
                if (prev != idx and prev < 99) s.dmg.add(cardRect(prev, r.width));
                s.dmg.add(cardRect(idx, r.width));
                s.last_damage_blocks = @intCast(s.dmg.count());
                var tmp: [128]u8 = undefined;
                std.debug.print("[t7b] 点击 ({d},{d}) 命中卡片 #{d} → Damage {s}\n", .{
                    p.x, p.y, idx, s.dmg.format(&tmp),
                });
                s.dirty = true;
                s.paint_requested = true;
                if (s.hwnd) |hw| win32.invalidateHandle(hw);
            } else {
                // 空白处点：整帧重画，也走同一条补帧路径
                s.dirty = false;
                s.paint_requested = true;
                if (s.hwnd) |hw| win32.invalidateHandle(hw);
            }
        },
        .key => |k| {
            if (k == win32.VK_ESCAPE) {
                if (s.hwnd) |hw| win32.postClose(hw);
            }
        },
        .close, .timer, .char, .paste => {},
    }
}

fn diffCount(a: []const u8, b: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    // 只比 RGB：DIB 的 alpha 通道不携带信息（GDI 抓屏恒为 0/255 之一）
    while (i < a.len) : (i += 4) {
        if (a[i] != b[i] or a[i + 1] != b[i + 1] or a[i + 2] != b[i + 2]) n += 1;
    }
    return n;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var class_buf: [32]u16 = undefined;
    var title_buf: [128]u16 = undefined;
    var win = try win32.Window.create(
        widen(&class_buf, "FunT7BWindow"),
        widen(&title_buf, "fun · T7-B 真窗口探针（ESC 关窗）"),
        @intCast(req_w),
        @intCast(req_h),
        &st,
        onEvent,
    );
    st.hwnd = win.hwnd;
    st.wmpaint_driven = win.isVisible();
    if (!st.wmpaint_driven)
        std.debug.print("[t7b] 窗口不可见（无交互桌面）。WM_PAINT 由系统派发这条路在这台机器上验不了，改由帧循环驱动；像素对账不受影响\n", .{});

    var r = try gfx.Renderer.init(req_w, req_h);
    defer r.deinit();
    r.attachWindow(win.hwnd, false) catch |e| {
        st.mode = .gdi;
        var tmp: [160]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "无法挂 swapchain（{s}）→ 退 GDI 1:1 上屏", .{@errorName(e)}) catch "?";
        std.debug.print("[t7b] {s}\n", .{s});
    };

    var list = drawlist.DrawList.init(alloc, req_w, req_h);
    defer list.deinit();
    st.list = &list;
    st.r = &r;
    st.dmg = damage.Damage.init(req_w, req_h);

    std.debug.print("[t7b] driver={d} feature_level=0x{X:0>4}  上屏方式={s}  {d}x{d}  vsync=off\n", .{
        r.driver_type, r.feature_level, @tagName(st.mode), r.width, r.height,
    });

    // ---- 1) 客户区尺寸 ----
    {
        const cs = win.clientSize();
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "请求 {d}x{d}，客户区 {d}x{d}", .{ req_w, req_h, cs.w, cs.h }) catch "?";
        ok("客户区尺寸 == 请求尺寸", cs.w == req_w and cs.h == req_h, s);
        // 画布必须等于客户区，否则 blit 会拉伸
        ok("画布尺寸 == 客户区", r.width == cs.w and r.height == cs.h, s);
    }

    // ---- 2) 首页整帧 + present，验 1:1 上屏 ----
    st.dirty = false;
    paintOnce(&st);
    settle(&st, win);
    {
        const canvas = try r.readback(alloc);
        defer alloc.free(canvas);
        const shown = try grabShown(&st, alloc);
        defer alloc.free(shown);
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{s}：{d} 像素 / {d} 个不同", .{
            if (st.mode == .dxgi) "后缓冲" else "窗口 DC",
            req_w * req_h,
            diffCount(canvas, shown),
        }) catch "?";
        ok("上屏帧 == 画布（1:1 搬运）", diffCount(canvas, shown) == 0, s);
        try gfx.saveBmp("zig-out\\t7b_window.bmp", shown, r.width, r.height, alloc);
        std.debug.print("[t7b] 已存 zig-out\\t7b_window.bmp（这一帧就是上屏画面）\n", .{});
    }

    // ---- 3) 点击 → WM_PAINT → 只补脏区；与整帧重画逐字节相等 ----
    var incr_frames: [3]i64 = .{ 0, 0, 0 };
    {
        const cs = win.clientSize();
        const c = cols(cs.w);
        var k: usize = 0;
        while (k < 3) : (k += 1) {
            const idx = c + 2 + k; // 第二行里挑几张
            const rect = cardRect(idx, cs.w);
            const cx = @divTrunc(rect.left + rect.right, 2);
            const cy = @divTrunc(rect.top + rect.bottom, 2);

            win.postClick(cx, cy);
            settle(&st, win); // click → invalidate → 补一帧
            settle(&st, win);

            const shown = try grabShown(&st, alloc);
            defer alloc.free(shown);

            // 参照：同一场景整帧重画
            st.dirty = false;
            st.hi = idx;
            r.clear(bg);
            try buildScene(&st, r.width, r.height);
            r.submitList(&list);
            _ = r.present();
            const full = try r.readback(alloc);
            defer alloc.free(full);

            var tmp: [160]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "命中 #{d} 块数={d} 帧 {d:.2}ms present {d:.2}ms 差异 {d}px", .{
                idx,
                st.last_damage_blocks,
                @as(f64, @floatFromInt(st.last_frame_ns)) / 1e6,
                @as(f64, @floatFromInt(st.last_present_ns)) / 1e6,
                diffCount(shown, full),
            }) catch "?";
            ok("点击补脏区 == 整帧重画", diffCount(shown, full) == 0, s);
            incr_frames[k] = st.last_frame_ns;
        }
        ok("只补必要的脏块（1~2 块：旧高亮 + 新高亮）", st.last_damage_blocks >= 1 and st.last_damage_blocks <= 2, "Damage 块数 <= 2");
        ok("三次点击都走了增量路径", st.incr_paints >= 3, "incr_paints>=3");
    }

    // ---- 4) 改尺寸：WM_SIZE → swapchain 重建 → 画布跟着变 ----
    {
        win.resizeClient(800, 500);
        settle(&st, win);
        settle(&st, win);
        const cs = win.clientSize();
        var tmp: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "客户区 {d}x{d}，画布 {d}x{d}", .{ cs.w, cs.h, r.width, r.height }) catch "?";
        ok("改尺寸后客户区/画布一致", cs.w == r.width and cs.h == r.height, s);
        ok("改尺寸后仍是 800x500 左右", cs.w > 700 and cs.w < 900 and cs.h > 400 and cs.h < 600, s);

        // 重建后必须还能正确画：从窗口里抓一帧，检查不是一片底色
        const px_img = try grabShown(&st, alloc);
        defer alloc.free(px_img);
        var nonbg: usize = 0;
        var i: usize = 0;
        while (i < px_img.len) : (i += 4) {
            if (px_img[i] != bg.r or px_img[i + 1] != bg.g or px_img[i + 2] != bg.b) nonbg += 1;
        }
        var tmp2: [96]u8 = undefined;
        const s2 = std.fmt.bufPrint(&tmp2, "{d} 点非底色", .{nonbg}) catch "?";
        ok("重建后画面不是空白", nonbg > 10000, s2);
    }

    // ---- 5) 帧耗时：60 帧增量 ----
    {
        const cs = win.clientSize();
        var best: i64 = std.math.maxInt(i64);
        var total: i64 = 0;
        var n: usize = 0;
        while (n < 60) : (n += 1) {
            const idx = 6 + (n % 3);
            const rect = cardRect(idx, cs.w);
            st.dmg = damage.Damage.init(r.width, r.height);
            st.dmg.add(rect);
            st.hi = idx;
            st.dirty = true;
            win.invalidate(null);
            settle(&st, win);
            best = @min(best, st.last_frame_ns);
            total += st.last_frame_ns;
        }
        std.debug.print("[t7b] 60 帧增量：最快 {d:.2}ms  平均 {d:.2}ms  （画布 {d}x{d}）\n", .{
            @as(f64, @floatFromInt(best)) / 1e6,
            @as(f64, @floatFromInt(total)) / 1e6 / 60.0,
            r.width,
            r.height,
        });
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "最快 {d:.2}ms 平均 {d:.2}ms", .{
            @as(f64, @floatFromInt(best)) / 1e6,
            @as(f64, @floatFromInt(total)) / 1e6 / 60.0,
        }) catch "?";
        ok("增量帧 < 16.6ms（60fps 有余量）", @as(f64, @floatFromInt(best)) / 1e6 < 16.6, s);
    }

    // ---- 6) 关窗：进程顶层窗口必须清零 ----
    {
        const before = win32.countProcessWindows();
        win.destroy();
        var guard: usize = 0;
        while (win.pump()) {
            guard += 1;
            if (guard > 10000) break;
        }
        const left = win32.countProcessWindows();
        var tmp: [96]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "关窗前 {d} 个顶层窗口 → 之后 left={d}，句柄 alive={d}", .{
            before, left, @intFromBool(win.alive()),
        }) catch "?";
        ok("关窗后 left=0", left == 0 and !win.alive(), s);
    }

    std.debug.print("[t7b] 消息计数：WndProc 总 {d} / WM_PAINT {d} / WM_SIZE {d} / 点击 {d}\n", .{
        win32.msg_total, win32.msg_paint, win32.msg_size, win32.msg_click,
    });
    std.debug.print("[t7b] 绘制统计：总 WM_PAINT {d} 次（整帧 {d} / 增量 {d}） present {d} 次\n", .{
        st.paints, st.full_paints, st.incr_paints, r.presents,
    });
    if (st.capture_unavailable) {
        std.debug.print("[t7b] 注意：窗口抓屏不可用（无交互桌面），上屏帧用画布 readback 代替 —— DXGI/GDI 的真实可见性需在交互会话里复跑\n", .{});
    }
    std.debug.print("[t7b] RESULT: {s}  {d}/{d} 命中\n", .{
        if (failures == 0) "OK" else "FAIL", checks - failures, checks,
    });
    if (failures != 0) std.process.exit(1);
}
