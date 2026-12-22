# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""三件事：

1. 删掉恒等式仪表 `[raster] ... offscreen=0 ratio=100.0%`（两个字段是字面量，判不出任何事）。
2. 换成能判事的 `[glyph] rasterize n= distinct= repeat= full=`：distinct = 本进程首次光栅的码点，
   repeat = 同一码点被光栅第二次（另一个 TextSystem 或本实例缓存未命中），
   full = 图集装不下（AtlasFull，等同"被挤掉"）。
   顺带把 [host] measure 的调用长度分布打出来（判断是不是每段都在重解 utf8）。
3. `[bin] path= mtime_utc= bytes=` 自证跑的是哪个包（三个输出目录并存，不靠人查）。
"""
import io
import sys

ROOT = r"E:\codes\fun"


def load(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()


def save(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def rep(src, old, new, tag):
    n = src.count(old)
    if n != 1:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    print("ok[%s]" % tag)
    return src.replace(old, new)


# ================= 1) text.zig：真仪表 =================
P = ROOT + r"\src\gfx\text.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s,
    nl.join([
        "/// T24-A1 取证：这一帧真正进图集（含命中）的非空白字形数 —— 判断「视口裁剪值不值得做」的分母",
        "pub var g_glyphs_drawn: usize = 0;",
        "pub fn resetGlyphCount() void {",
        "    g_glyphs_drawn = 0;",
        "}",
    ]) + nl,
    nl.join([
        "/// 这一帧真正进图集（含命中）的非空白字形数",
        "pub var g_glyphs_drawn: usize = 0;",
        "/// 光栅账：distinct = 本进程首次光栅的码点；repeat = 同一码点第二次光栅；",
        "/// full = 图集装不下（AtlasFull）。判据：repeat+full > 20% 先修缓存策略，否则才谈降单字成本。",
        "pub var g_ras_n: usize = 0;",
        "pub var g_ras_repeat: usize = 0;",
        "pub var g_ras_full: usize = 0;",
        "var g_seen: std.AutoHashMapUnmanaged(u32, void) = .empty;",
        "var g_seen_alloc: ?std.mem.Allocator = null;",
        "",
        "pub fn resetGlyphCount() void {",
        "    g_glyphs_drawn = 0;",
        "}",
        "",
        "/// 一行打出光栅账（只在 FUN_FRAME=1 时由 main 调）",
        "/// 注意：`distinct` 用进程级 seen 表算，所以它是「本进程首次见」而不是「本页首次见」。",
        "pub fn printRasterStats() void {",
        "    const distinct = g_ras_n - g_ras_repeat;",
        "    const ratio: f64 = if (g_ras_n == 0) 0 else @as(f64, @floatFromInt(g_ras_repeat + g_ras_full)) * 100.0 / @as(f64, @floatFromInt(g_ras_n));",
        '    std.debug.print("[glyph] drawn={d} rasterize={d} distinct={d} repeat={d} full={d} repeat+full={d:.1}%\\n", .{',
        "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio,",
        "    });",
        "}",
    ]) + nl,
    "text.stats")

# rasterize 入口记账
s = rep(s,
    nl.join([
        "    fn rasterize(self: *TextSystem, dc: HDC, cp: u32) !CachedGlyph {",
        "        const ss = self.ss;",
    ]) + nl,
    nl.join([
        "    fn rasterize(self: *TextSystem, dc: HDC, cp: u32) !CachedGlyph {",
        "        const ss = self.ss;",
        "        // T24-A1 取证：这里是所有光栅的唯一入口，distinct / repeat 就在这里判",
        "        g_ras_n += 1;",
        "        {",
        "            if (g_seen_alloc == null) g_seen_alloc = self.alloc;",
        "            const gop = g_seen.getOrPut(g_seen_alloc.?, cp) catch null;",
        "            if (gop) |e| {",
        "                if (e.found_existing) g_ras_repeat += 1;",
        "            } else g_ras_repeat += 1;",
        "        }",
    ]) + nl,
    "text.raster.count")

# AtlasFull 记账（addGray 返回 null 那条）
s = rep(s,
    "        const rect = self.atlas.addGray(dw, dh, out, dw) orelse return error.AtlasFull;",
    nl.join([
        "        const rect = self.atlas.addGray(dw, dh, out, dw) orelse {",
        "            g_ras_full += 1; // T24-A1 取证：图集装不下 = 等于被挤掉",
        "            return error.AtlasFull;",
        "        };",
    ]) + nl,
    "text.atlas.full")

save(P, s)

# ================= 2) main.zig：换打印 + [bin] 自证 =================
P = ROOT + r"\src\main.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

s = rep(s,
    nl.join([
        "    if (s.frame_trace) {",
        "        // T24-A1 判据分母：可见字形 vs 需要上屏的字形。offscreen 先恒 0，",
        "        // 视口裁剪实测 ratio=100% 后已撤（见 docs/PERF-口径.md §4-J-5）。",
        '        std.debug.print("[raster] glyphs_total={d} visible={d} offscreen=0 ratio=100.0%\\n", .{',
        "            text.g_glyphs_drawn, text.g_glyphs_drawn,",
        "        });",
        "    }",
    ]) + nl,
    nl.join([
        "    if (s.frame_trace) text.printRasterStats();",
    ]) + nl,
    "main.glyph")

# [bin] 自证：放在 [app] driver= 那行之前
s = rep(s,
    nl.join([
        '    std.debug.print("[app] driver={d} 上屏={s} 画布 {d}x{d} · 配置目录 {s}\\n", .{',
    ]) + nl,
    nl.join([
        "    printBinIdentity();",
        '    std.debug.print("[app] driver={d} 上屏={s} 画布 {d}x{d} · 配置目录 {s}\\n", .{',
    ]) + nl,
    "main.bin.call")

BIN_FN = nl.join([
    "// ---- [bin] 自证：三个输出目录并存（zig-out / zig-out-fast / zig-out-t24），",
    "// 日志必须自己说明数据出自哪份二进制，不靠人去查目录。----",
    "const FILETIME = extern struct { dwLowDateTime: u32, dwHighDateTime: u32 };",
    "const SYSTEMTIME = extern struct {",
    "    wYear: u16,",
    "    wMonth: u16,",
    "    wDayOfWeek: u16,",
    "    wDay: u16,",
    "    wHour: u16,",
    "    wMinute: u16,",
    "    wSecond: u16,",
    "    wMilliseconds: u16,",
    "};",
    'extern "kernel32" fn GetModuleFileNameW(h: ?*anyopaque, buf: [*]u16, n: u32) u32;',
    'extern "kernel32" fn CreateFileW(path: [*:0]const u16, access: u32, share: u32, sa: ?*anyopaque, disp: u32, flags: u32, tmpl: ?*anyopaque) ?*anyopaque;',
    'extern "kernel32" fn GetFileTime(h: ?*anyopaque, c: ?*FILETIME, a: ?*FILETIME, w: *FILETIME) i32;',
    'extern "kernel32" fn GetFileSize(h: ?*anyopaque, hi: ?*u32) u32;',
    'extern "kernel32" fn FileTimeToSystemTime(ft: *const FILETIME, st: *SYSTEMTIME) i32;',
    'extern "kernel32" fn CloseHandle(h: ?*anyopaque) i32;',
    "",
    "fn printBinIdentity() void {",
    "    var wbuf: [512]u16 = undefined;",
    "    const n = GetModuleFileNameW(null, &wbuf, wbuf.len);",
    "    if (n == 0) return;",
    "    var ubuf: [1024]u8 = undefined;",
    "    const un = std.unicode.utf16LeToUtf8(&ubuf, wbuf[0..@intCast(n)]) catch return;",
    "    const path = ubuf[0..un];",
    "    // 0x80000000 = GENERIC_READ, 1/3/3 = share all, 3 = OPEN_EXISTING, 0x80 = NORMAL",
    "    var wpath: [512]u16 = undefined;",
    "    const wn = std.unicode.utf8ToUtf16Le(&wpath[0 .. wpath.len - 1], path) catch return;",
    "    wpath[wn] = 0;",
    "    const h = CreateFileW(@ptrCast(&wpath[0]), 0x80000000, 7, null, 3, 0x80, null) orelse {",
    '        std.debug.print("[bin] path={s} mtime_utc=? bytes=?\\n", .{path});',
    "        return;",
    "    };",
    "    defer _ = CloseHandle(h);",
    "    var ft: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };",
    "    var st: SYSTEMTIME = .{ .wYear = 0, .wMonth = 0, .wDayOfWeek = 0, .wDay = 0, .wHour = 0, .wMinute = 0, .wSecond = 0, .wMilliseconds = 0 };",
    "    const size = GetFileSize(h, null);",
    "    if (GetFileTime(h, null, null, &ft) != 0 and FileTimeToSystemTime(&ft, &st) != 0) {",
    '        std.debug.print("[bin] path={s} mtime_utc={d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2} bytes={d}\\n", .{',
    "            path, st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, size,",
    "        });",
    "    } else {",
    '        std.debug.print("[bin] path={s} mtime_utc=? bytes={d}\\n", .{ path, size });',
    "    }",
    "}",
    "",
]) + nl

# 插在 paintFull 之前（模块层）
s = rep(s, "fn paintFull(s: *State) void {", BIN_FN + "fn paintFull(s: *State) void {", "main.bin.fn")
save(P, s)

print("done")
