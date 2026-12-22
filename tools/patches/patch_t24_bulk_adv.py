# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
# T24-P0-A2：bulk advance 预热（GetTextExtentExPointW）
# 1) 主字体：一次 glyphIndices + 一次 glyphMetrics 把整页非 ASCII 码点填进 advs
# 2) 回退链：一次 GetTextExtentExPointW，lpnDx 差分成每字 advance
# 3) 回退开关 FUN_ADV_GDI=1；自证开关 FUN_ADV_ASSERT=1（bulk 与逐字对账，不等即 panic）
# 注意：src/*.zig 是 CRLF
import io

TP = r"E:\codes\fun\src\gfx\text.zig"
MP = r"E:\codes\fun\src\main.zig"


def rd(p):
    return io.open(p, "r", encoding="utf-8", newline="").read()


def wr(p, s):
    io.open(p, "w", encoding="utf-8", newline="").write(s)


def sub1(s, old, new):
    assert s.count(old) == 1, "anchor hit=%d for %r" % (s.count(old), old[:60])
    return s.replace(old, new, 1)


t = rd(TP)

# ---------- A. extern + 全局状态 ----------
anchor_a = 'extern "kernel32" fn GetEnvironmentVariableW(lpName: [*:0]const u16, lpBuffer: [*]u16, nSize: u32) u32;\r\n'
block_a = anchor_a + (
    '\r\n'
    '// ---- T24-P0-A2：bulk advance 预热 ----\r\n'
    'extern "gdi32" fn GetTextExtentExPointW(dc: HDC, s: [*]const u16, n: i32, max_extent: i32, fit: ?*i32, dx: ?[*]i32, sz: *GdiSize) i32;\r\n'
    'var g_pre_src: ?[]const u8 = null;\r\n'
    'var g_pre_gen: u32 = 0;\r\n'
    'pub var m_ns_prewarm: u64 = 0;\r\n'
    'var g_bulk_n: u64 = 0;\r\n'
    'var g_bulk_fail: u64 = 0;\r\n'
    'var g_bulk_calls: u64 = 0;\r\n'
    'var g_bulk_fails: [5]u32 = .{ 0, 0, 0, 0, 0 };\r\n'
    'var g_bulk_fail_cnt: usize = 0;\r\n'
    '\r\n'
    '/// 每次开页前把 html 交给这里：下一个 measure 会用同一次源做一次全量预热\r\n'
    'pub fn setPrewarmSource(src: []const u8) void {\r\n'
    '    g_pre_src = src;\r\n'
    '    g_pre_gen +%= 1;\r\n'
    '}\r\n'
    '\r\n'
    'var g_adv_gdi: u8 = 0;\r\n'
    'fn advGdi() bool { // FUN_ADV_GDI=1 → 回退到逐字 GetTextExtentPoint32W\r\n'
    '    if (g_adv_gdi == 0) {\r\n'
    '        const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_ADV_GDI");\r\n'
    '        var buf: [8]u16 = undefined;\r\n'
    '        const n = GetEnvironmentVariableW(name, &buf, buf.len);\r\n'
    '        g_adv_gdi = if (n > 0 and buf[0] != \'0\') 1 else 2;\r\n'
    '    }\r\n'
    '    return g_adv_gdi == 1;\r\n'
    '}\r\n'
    '\r\n'
    'var g_adv_assert: u8 = 0;\r\n'
    'fn advAssertOn() bool { // FUN_ADV_ASSERT=1 → bulk 与逐字对账\r\n'
    '    if (g_adv_assert == 0) {\r\n'
    '        const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_ADV_ASSERT");\r\n'
    '        var buf: [8]u16 = undefined;\r\n'
    '        const n = GetEnvironmentVariableW(name, &buf, buf.len);\r\n'
    '        g_adv_assert = if (n > 0 and buf[0] != \'0\') 1 else 2;\r\n'
    '    }\r\n'
    '    return g_adv_assert == 1;\r\n'
    '}\r\n'
)
t = sub1(t, anchor_a, block_a)

# ---------- B. struct 字段 ----------
anchor_b = '    /// 超采样倍数（4x 光栅 → 4x4 box 平均回逻辑像素）\r\n    ss: u32 = 1,\r\n'
block_b = anchor_b + '    /// 预热代数：与 g_pre_gen 不等就说明是「新一页」，要再做一次 bulk 预热\r\n    pre_gen: u32 = 0,\r\n'
t = sub1(t, anchor_b, block_b)

# ---------- C. prewarm / bulkAdvs 方法（插在 measure 之前）----------
anchor_c = '    /// 量一行文字的宽度（像素）\r\n    pub fn measure('
methods = '''    /// 一次 GetTextExtentExPointW 量一整串：lpnDx 差分得到每字 advance。
    /// adv[i] 写 0 表示「这个 dc 量不出来」（随后交给下一个回退字体）。
    /// 约束：nMaxExtent=0 + lpnFit=NULL = 不限制、全量算；串里不能有 NUL（cps 已在调用侧过滤控制符）。
    fn bulkAdvs(self: *TextSystem, dc: HDC, cps: []const u32, adv: []f32) void {
        const alloc = self.alloc;
        if (cps.len == 0 or adv.len != cps.len) return;
        const wbuf = alloc.alloc(u16, cps.len * 2) catch return;
        defer alloc.free(wbuf);
        const off = alloc.alloc(u32, cps.len) catch return;
        defer alloc.free(off);
        var wn: usize = 0;
        for (cps, 0..) |cp, k| {
            off[k] = @intCast(wn);
            if (cp <= 0xFFFF) {
                wbuf[wn] = @intCast(cp);
                wn += 1;
            } else {
                const v = cp - 0x10000;
                wbuf[wn] = @intCast(0xD800 + (v >> 10));
                wbuf[wn + 1] = @intCast(0xDC00 + (v & 0x3FF));
                wn += 2;
            }
        }
        if (wn == 0) return;
        const dx = alloc.alloc(i32, wn) catch return;
        defer alloc.free(dx);
        var sz = GdiSize{ .cx = 0, .cy = 0 };
        g_bulk_calls += 1;
        if (GetTextExtentExPointW(dc, wbuf.ptr, @intCast(wn), 0, null, dx.ptr, &sz) == 0) {
            for (adv) |*a| a.* = 0;
            return;
        }
        for (cps, 0..) |_, k| {
            const o = off[k];
            const can_end: usize = if (cps[k] <= 0xFFFF) o else o + 1;
            if (can_end >= wn) {
                adv[k] = 0;
                continue;
            }
            const last = dx[can_end];
            const prev: i32 = if (o == 0) 0 else dx[o - 1];
            const d = last - prev;
            adv[k] = if (d > 0) @as(f32, @floatFromInt(d)) / @as(f32, @floatFromInt(self.ss)) else 0;
        }
    }

    /// 全页预热：把本次 html 里出现过的非 ASCII 码点一次性填进 advs。
    /// 主字体走 DWrite 批量；主字体没有的走回退链的批量 GDI。填不出来的留给逐字 miss 路径。
    fn prewarm(self: *TextSystem) void {
        const src = g_pre_src orelse return;
        if (advGdi()) return; // 回退开关：完全不预热 = 老的逐字路径
        const alloc = self.alloc;
        var cps: std.ArrayListUnmanaged(u32) = .empty;
        defer cps.deinit(alloc);
        var i: usize = 0;
        while (i < src.len) {
            if (src[i] < 0x80) {
                i += 1;
                continue;
            }
            const need: usize = std.unicode.utf8ByteSequenceLength(src[i]) catch {
                i += 1;
                continue;
            };
            if (i + need > src.len) break;
            const cp: u32 = std.unicode.utf8Decode(src[i .. i + need]) catch {
                i += need;
                continue;
            };
            i += need;
            if (cp < 0x20) continue;
            if (self.advs.contains(cp)) continue;
            if (cps.items.len >= 20000) break;
            cps.append(alloc, cp) catch break;
        }
        if (cps.items.len == 0) return;
        const n = cps.items.len;
        const ids = alloc.alloc(u16, n) catch return;
        defer alloc.free(ids);
        @memset(ids, 0);
        self.face.glyphIndices(cps.items, ids) catch {};

        // 主字体有这个字：一次批量 glyphMetrics（设计单位 x scale，与 advOf 逐字同式）
        var mid: std.ArrayListUnmanaged(u16) = .empty;
        defer mid.deinit(alloc);
        var mcp: std.ArrayListUnmanaged(u32) = .empty;
        defer mcp.deinit(alloc);
        for (ids, 0..) |gid, k| {
            if (gid == 0) continue;
            mid.append(alloc, gid) catch continue;
            mcp.append(alloc, cps.items[k]) catch continue;
        }
        if (mid.items.len > 0) {
            const mets = alloc.alloc(dwrite.GlyphMetrics, mid.items.len) catch return;
            defer alloc.free(mets);
            self.face.glyphMetrics(mid.items, mets) catch return;
            for (mets, 0..) |mt, k| {
                const w = @as(f32, @floatFromInt(mt.advance_width)) * self.face.scale();
                if (w <= 0) continue;
                self.advs.put(alloc, mcp.items[k], w) catch continue;
                g_bulk_n += 1;
            }
        }

        // 主字体没有的字：沿回退链批量量，回退字体也都画不出的最后问主 dc
        var rest: std.ArrayListUnmanaged(u32) = .empty;
        defer rest.deinit(alloc);
        for (ids, 0..) |gid, k| {
            if (gid == 0) rest.append(alloc, cps.items[k]) catch {};
        }
        if (rest.items.len == 0) return;
        var dcs: [8]HDC = undefined;
        var ndc: usize = 0;
        for (self.fbs[0..self.fb_count]) |fb| {
            if (ndc < dcs.len) {
                dcs[ndc] = fb.dc;
                ndc += 1;
            }
        }
        if (self.dc) |dc| {
            if (ndc < dcs.len) {
                dcs[ndc] = dc;
                ndc += 1;
            }
        }
        for (dcs[0..ndc]) |dc| {
            if (rest.items.len == 0) break;
            const adv = alloc.alloc(f32, rest.items.len) catch break;
            self.bulkAdvs(dc, rest.items, adv);
            var next: std.ArrayListUnmanaged(u32) = .empty;
            for (adv, 0..) |a, k| {
                if (a <= 0) {
                    next.append(alloc, rest.items[k]) catch {};
                    continue;
                }
                if (advAssertOn()) {
                    const one = self.extentAdv(dc, rest.items[k]);
                    if (@abs(one - a) > 0.01) {
                        std.debug.print("[adv] ASSERT bulk!=gdi cp=U+{X} bulk={d:.2} gdi={d:.2} n={d}\\n", .{ rest.items[k], a, one, rest.items.len });
                        @panic("bulk advance 与逐字 GetTextExtentPoint32W 不一致");
                    }
                }
                self.advs.put(alloc, rest.items[k], a) catch {};
                g_bulk_n += 1;
            }
            alloc.free(adv);
            rest.deinit(alloc);
            rest = next;
        }
        for (rest.items) |cp| {
            g_bulk_fail += 1;
            if (g_bulk_fail_cnt < g_bulk_fails.len) {
                g_bulk_fails[g_bulk_fail_cnt] = cp;
                g_bulk_fail_cnt += 1;
            }
        }
    }

''' + anchor_c
t = sub1(t, anchor_c, methods)

# ---------- D. measure 里的预热触发 ----------
anchor_d = '        self.measuring += 1;\r\n        defer self.measuring -= 1;\r\n'
block_d = anchor_d + (
    '        // T24-P0-A2：新一页的第一次 measure 先做一次全量 bulk 预热（只在有源时触发）\r\n'
    '        if (self.pre_gen != g_pre_gen and g_pre_src != null) {\r\n'
    '            self.pre_gen = g_pre_gen;\r\n'
    '            if (statsOn()) {\r\n'
    '                const _w0 = qpcNs();\r\n'
    '                self.prewarm();\r\n'
    '                m_ns_prewarm += qpcNs() - _w0;\r\n'
    '            } else {\r\n'
    '                self.prewarm();\r\n'
    '            }\r\n'
    '        }\r\n'
)
t = sub1(t, anchor_d, block_d)

# ---------- E. [m] 加 prewarm ----------
old_e = ('    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} other={d} sum={d} total={d} gap={d:.2}%\\n", .{\r\n'
         '        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, other, sum, total_ns,\r\n')
new_e = ('    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} other={d} sum={d} total={d} gap={d:.2}% prewarm={d} known={d}\\n", .{\r\n'
         '        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, other, sum, total_ns,\r\n')
t = sub1(t, old_e, new_e)
old_e2 = ('        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),\r\n'
          '    });\r\n')
new_e2 = ('        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),\r\n'
          '        m_ns_prewarm, known,\r\n'
          '    });\r\n')
t = sub1(t, old_e2, new_e2)

# ---------- F. [adv] bulk 自证行 ----------
old_f = '    std.debug.print("\\n", .{});\r\n}\r\n\r\npub fn printMeasureSplit'
new_f = ('    std.debug.print("\\n", .{});\r\n'
         '    // T24-P0-A2 自证：bulk 填了多少、失败多少、前 5 个失败码点\r\n'
         '    std.debug.print("[adv] bulk n={d} fail={d} calls={d}", .{ g_bulk_n, g_bulk_fail, g_bulk_calls });\r\n'
         '    var fi: usize = 0;\r\n'
         '    while (fi < g_bulk_fail_cnt) : (fi += 1) {\r\n'
         '        std.debug.print(" fail_cp=U+{X}", .{g_bulk_fails[fi]});\r\n'
         '    }\r\n'
         '    std.debug.print("\\n", .{});\r\n'
         '}\r\n\r\npub fn printMeasureSplit')
t = sub1(t, old_f, new_f)

wr(TP, t)

# ---------- G. main.zig：开页前交源 ----------
m = rd(MP)
old_g = '    g_pre = p;\r\n    defer g_pre = null;\r\n    const t_open = nowMs();\r\n    s.nav.go(p.url) catch |e| {'
new_g = ('    g_pre = p;\r\n    defer g_pre = null;\r\n    const t_open = nowMs();\r\n'
         '    text.setPrewarmSource(p.html); // T24-P0-A2：布局前把本次 html 交给宽度预热\r\n'
         '    s.nav.go(p.url) catch |e| {')
m = sub1(m, old_g, new_g)

old_h = '                ok = if (p1.ok) blk: {\r\n                    nav.go(p1.url) catch break :blk false;'
new_h = ('                ok = if (p1.ok) blk: {\r\n'
         '                    text.setPrewarmSource(p1.html); // T24-P0-A2\r\n'
         '                    nav.go(p1.url) catch break :blk false;')
m = sub1(m, old_h, new_h)
wr(MP, m)

print("OK patched text.zig + main.zig")
