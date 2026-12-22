# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-E：度量不许复用光栅化。

真因（T24-0 取证，见 docs/PERF-口径.md §4-J-3）：measure 的慢路径调 cellFor，而 cellFor 在
缓存 miss 时直接 rasterize（GDI 轮廓 x4 超采样 + 4x4 box + 图集上传）。于是"排版想知道一个字
多宽"= 完整画一遍这个字。中文 48-52 us/字节（约 150 us/汉字），Latin 287 ns/字节，差 168 倍。

改法（照监工规格，不自创）：
1. measure 慢路径不走 cellFor，宽度只来自度量：主字体 DWrite glyphMetrics（设计单位 x scale），
   退路 GetTextExtentPoint32W（extentAdv，几微秒）；另加一份 cp -> 宽度 的度量缓存。
2. cellFor 入口加断言级检查：FUN_ASSERT_MEASURE=1 时若在 measure 期内被调用，直接 panic。
3. [host] measure 计数器保留，作为回归仪表。

宽度语义与旧路径逐字一致（同一个 fb.dc 的 extentAdv / 同一个 glyphMetrics x scale），
所以排版结果不变 —— 像素等价要靠 verify_ring 证明，不靠推断。
"""
import io
import sys

PATH = r"E:\codes\fun\src\gfx\text.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()
nl = "\r\n" if "\r\n" in src else "\n"
L = lambda xs: nl.join(xs) + nl


def rep(old_lines, new_lines, tag):
    global src
    old = L(old_lines)
    n = src.count(old)
    if n != 1:
        print("FAIL[%s]: 命中 %d" % (tag, n))
        sys.exit(1)
    src = src.replace(old, L(new_lines))
    print("ok[%s]" % tag)


# ---------- 1) 新字段 ----------
rep(
    [
        "    cache: std.AutoHashMapUnmanaged(u32, Cell) = .empty,",
        "    rasterized: usize = 0,",
    ],
    [
        "    cache: std.AutoHashMapUnmanaged(u32, Cell) = .empty,",
        "    /// T24-E：只存 advance 的度量缓存（cp -> 像素宽）。**不含位图**，",
        "    /// 所以量宽度永远不会把字形光栅化。",
        "    advs: std.AutoHashMapUnmanaged(u32, f32) = .empty,",
        "    /// T24-E：measure 期间 > 0 —— 此刻只准量、不准画（cellFor 会拿它自检）",
        "    measuring: u32 = 0,",
        "    rasterized: usize = 0,",
    ],
    "fields",
)

# ---------- 2) deinit 释放度量缓存 ----------
rep(
    [
        "        self.cache.deinit(self.alloc);",
        "        self.face.deinit();",
        "    }",
    ],
    [
        "        self.cache.deinit(self.alloc);",
        "        self.advs.deinit(self.alloc);",
        "        self.face.deinit();",
        "    }",
    ],
    "deinit",
)

# ---------- 3) 断言开关 + 度量函数（插在 cellFor 之前）----------
ANCHOR_LINES = [
    "    fn cellFor(self: *TextSystem, cp: u32) !Cell {",
    "        if (self.cache.get(cp)) |c| {",
]
NEW_LINES = [
    "    /// T24-E：`FUN_ASSERT_MEASURE=1` 时，measure 期内调 cellFor 直接炸。",
    "    /// 让程序自己抓违规，不靠人眼审代码（0/1 只读一次，避免每字一次 GetEnvironmentVariable）。",
    "    fn assertMeasureOn() bool {",
    "        if (g_assert_measure == 0) {",
    '            const name = std.unicode.utf8ToUtf16LeStringLiteral("FUN_ASSERT_MEASURE");',
    "            var buf: [8]u16 = undefined;",
    "            const n = GetEnvironmentVariableW(name, &buf, buf.len);",
    "            g_assert_measure = if (n > 0 and buf[0] != '0') 1 else 2;",
    "        }",
    "        return g_assert_measure == 1;",
    "    }",
    "",
    "    /// T24-E：只为「这个字有多宽」服务。主字体走 DWrite 设计单位，回退链走 GDI 度量，",
    "    /// 都不建位图。宽度语义与旧路径逐字一致（同 fb.dc 的 extentAdv / 同 glyphMetrics x scale）。",
    "    fn advOf(self: *TextSystem, cp: u32) f32 {",
    "        if (self.advs.get(cp)) |w| return w;",
    "        var w: f32 = 0;",
    "        var ids: [1]u16 = .{0};",
    "        const one: [1]u32 = .{cp};",
    "        self.face.glyphIndices(one[0..], ids[0..]) catch {};",
    "        if (ids[0] != 0) {",
    "            var mets: [1]dwrite.GlyphMetrics = undefined;",
    "            self.face.glyphMetrics(ids[0..1], mets[0..1]) catch {};",
    "            w = @as(f32, @floatFromInt(mets[0].advance_width)) * self.face.scale();",
    "        } else {",
    "            // 主字体没有这个字：沿回退链问宽度（GetTextExtentPoint32W，几微秒，不出位图）",
    "            for (self.fbs[0..self.fb_count]) |fb| {",
    "                const a = self.extentAdv(fb.dc, cp);",
    "                if (a > 0) {",
    "                    w = a;",
    "                    break;",
    "                }",
    "            }",
    "            if (w == 0) {",
    "                if (self.dc) |dc| w = self.extentAdv(dc, cp);",
    "            }",
    "        }",
    "        self.advs.put(self.alloc, cp, w) catch {};",
    "        return w;",
    "    }",
    "",
    "    fn cellFor(self: *TextSystem, cp: u32) !Cell {",
    '        if (self.measuring > 0 and assertMeasureOn()) @panic("measure 触发了 rasterize");',
    "        if (self.cache.get(cp)) |c| {",
]
rep(ANCHOR_LINES, NEW_LINES, "advOf")

# ---------- 4) measure：出入加 measuring 计数 ----------
rep(
    [
        "    pub fn measure(self: *TextSystem, text: []const u8) !f32 {",
        "        var cps: [1024]u32 = undefined;",
    ],
    [
        "    pub fn measure(self: *TextSystem, text: []const u8) !f32 {",
        "        // T24-E：这段里禁止出位图（cellFor 会自检并在 FUN_ASSERT_MEASURE=1 时 panic）",
        "        self.measuring += 1;",
        "        defer self.measuring -= 1;",
        "        var cps: [1024]u32 = undefined;",
    ],
    "measure-guard",
)

# ---------- 5) measure 慢路径：不许 cellFor ----------
rep(
    [
        "        var w: f32 = 0;",
        "        for (cps[0..n]) |cp| {",
        "            const c = self.cellFor(cp) catch continue;",
        "            w += c.adv;",
        "        }",
        "        return w;",
    ],
    [
        "        // T24-E：慢路径只量宽度。旧实现在这里调 cellFor —— 那是「为了知道多宽，先画一遍」，",
        "        // 中文每字约 150 us（GDI 轮廓 x4 超采样 + 图集上传），把 createFromString 拖到 1.6 s。",
        "        var w: f32 = 0;",
        "        for (cps[0..n]) |cp| {",
        "            w += self.advOf(cp);",
        "        }",
        "        return w;",
    ],
    "measure-slow",
)

# ---------- 6) 模块级断言开关 + kernel32 声明（放在 TextSystem 定义之前）----------
rep(
    [
        "pub const TextSystem = struct {",
    ],
    [
        "/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）",
        "var g_assert_measure: u8 = 0;",
        "extern \"kernel32\" fn GetEnvironmentVariableW(lpName: [*:0]const u16, lpBuffer: [*]u16, nSize: u32) u32;",
        "",
        "pub const TextSystem = struct {",
    ],
    "assert-flag",
)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("done")
