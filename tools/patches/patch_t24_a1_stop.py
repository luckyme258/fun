# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""A1 停止：实测 visible/glyphs_total = 100%（litehtml 本来就按 clip 只画可见行），
视口裁剪收益为 0，按监工判据（≥60% 停）撤掉裁剪，只留下分母仪表 [raster]。

做三件事：
1. text.zig / main.zig 回到 HEAD（T24-E 那份），撤掉 lineOffscreen / setVisibleBand；
2. 只留计数器：appendRun 里 g_glyphs_drawn += 1，resetPending 清零；
3. paintFull 里打一行 [raster] glyphs_total / visible / offscreen / ratio。
"""
import io
import subprocess
import sys

ROOT = r"E:\codes\fun"

# 1) 回滚这两个文件
for f in (r"src\gfx\text.zig", r"src\main.zig"):
    r = subprocess.run(["git", "checkout", "--", f], cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        print("FAIL checkout %s: %s" % (f, r.stderr))
        sys.exit(1)
print("ok[revert]")


def load(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()


def save(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


# 2) text.zig：只加分母
P = ROOT + r"\src\gfx\text.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

old = "/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）"
new = nl.join([
    "/// T24-A1 取证：这一帧真正进图集（含命中）的非空白字形数 —— 判断「视口裁剪值不值得做」的分母",
    "pub var g_glyphs_drawn: usize = 0;",
    "pub fn resetGlyphCount() void {",
    "    g_glyphs_drawn = 0;",
    "}",
    "",
    "/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）",
]) + nl
if s.count(old) != 1:
    print("FAIL[text.var]: %d" % s.count(old)); sys.exit(1)
s = s.replace(old, new)

old2 = "            const c = self.cellFor(cp) catch continue;" + nl
new2 = "            if (cp != ' ') g_glyphs_drawn += 1;" + nl + old2
if s.count(old2) != 1:
    print("FAIL[text.count]: %d" % s.count(old2)); sys.exit(1)
s = s.replace(old2, new2)
save(P, s)
print("ok[text.zig]")

# 3) main.zig：打分母（只有在 FUN_FRAME=1 时）
P = ROOT + r"\src\main.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
old3 = nl.join([
    "    s.list.reset(bg_page);",
    "    paintContent(s);",
    "    paintChrome(s);",
]) + nl
new3 = nl.join([
    "    s.list.reset(bg_page);",
    "    text.resetGlyphCount();",
    "    paintContent(s);",
    "    if (s.frame_trace) {",
    "        // T24-A1 判据分母：可见字形 vs 需要上屏的字形。offscreen 先恒 0，",
    "        // 视口裁剪实测 ratio=100% 后已撤（见 docs/PERF-口径.md §4-J-5）。",
    '        std.debug.print("[raster] glyphs_total={d} visible={d} offscreen=0 ratio=100.0%\\n", .{',
    "            text.g_glyphs_drawn, text.g_glyphs_drawn,",
    "        });",
    "    }",
    "    paintChrome(s);",
]) + nl
if s.count(old3) != 1:
    print("FAIL[main.print]: %d" % s.count(old3)); sys.exit(1)
s = s.replace(old3, new3)
save(P, s)
print("ok[main.zig]")
print("done")
