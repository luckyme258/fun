# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0 前置修复：主循环自持脏循环（230 fps 在画没变的外壳）。

三处：
  1. 结构性：待办（script_pending）挪到重绘之前 —— 任何待办都不许排在重绘后面。
  2. tickProgress：置脏必须带「值真的变了」。
  3. 兜底：脏而不画时限帧（8 ms/帧），输入事件把这道闸清零。

main.zig 是 CRLF，所以走 python 而不是 Edit。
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


# 1) 帧闸的全局
sub(
    "/// 最近一条滚轮消息到达的单调时刻（ns）。0 = 没有待结算的交互。",
    "/// 上一帧贴完的时刻（ns）。0 = 没有上一帧，下一帧不用等。\r\n"
    "/// 只用来限帧：脏了也不能以 230 fps 空转画同一个画面（见 tickProgress 的注释）。\r\n"
    "var g_last_frame_ns: i64 = 0;\r\n"
    "\r\n"
    "/// 最近一条滚轮消息到达的单调时刻（ns）。0 = 没有待结算的交互。",
    "g_last_frame_ns",
)

# 2) 输入事件把帧闸清零（交互帧不许被限帧挡住）
sub(
    "            g_msg_ns = gfx.nowNs(); // 事件时刻：滚轮→像素的起点\r\n",
    "            g_msg_ns = gfx.nowNs(); // 事件时刻：滚轮→像素的起点\r\n"
    "            g_last_frame_ns = 0; // 交互帧立刻画，帧闸只管「没有输入却一直脏」\r\n",
    "wheel.ungate",
)

# 3) tickProgress：只有值真的变了才置脏
sub(
    "    const t = nowMs();\r\n"
    "    if (s.loading) {\r\n"
    "        const el: f32 = @floatFromInt(@max(0, t - s.load_t0));\r\n"
    "        s.progress = @min(0.9, 0.08 + el / 1400.0 * 0.82);\r\n"
    "        s.chrome_dirty = true;\r\n"
    "    } else if (s.progress_done_at != 0) {\r\n"
    "        if (t >= s.progress_done_at) {\r\n"
    "            s.progress = 0;\r\n"
    "            s.progress_done_at = 0;\r\n"
    "        }\r\n"
    "        s.chrome_dirty = true;\r\n"
    "    }\r\n",
    "    const t = nowMs();\r\n"
    "    // 置脏必须带「值真的变了」。原来这里每轮无条件置 chrome_dirty：\r\n"
    "    // 进度条饱和在 0.9 之后就永远「脏」，主循环被钉死在 chrome 分支上（230 fps 空转）。\r\n"
    "    if (s.loading) {\r\n"
    "        const el: f32 = @floatFromInt(@max(0, t - s.load_t0));\r\n"
    "        const p = @min(0.9, 0.08 + el / 1400.0 * 0.82);\r\n"
    "        if (p != s.progress) {\r\n"
    "            s.progress = p;\r\n"
    "            s.chrome_dirty = true;\r\n"
    "        }\r\n"
    "    } else if (s.progress_done_at != 0) {\r\n"
    "        if (t >= s.progress_done_at) {\r\n"
    "            s.progress = 0;\r\n"
    "            s.progress_done_at = 0;\r\n"
    "            s.chrome_dirty = true;\r\n"
    "        }\r\n"
    "    }\r\n",
    "tickProgress.guard",
)

# 4) frameStep：把「结待办 + 按脏画 + 限帧」收进一处，主循环和出图循环共用
sub(
    "/// 这一页真的完事了（脚本也跑完了）：进度条补满再收\r\n",
    "/// 一帧的全部工作：先结待办，再按脏画，最后更新帧闸。\r\n"
    "///\r\n"
    "/// 顺序纪律（T24-0 的前置修复，2026-12-22）：**任何「待办」都不许排在「重绘」后面**。\r\n"
    "/// 原来 script_pending 是 else-if 链的最后一支，而 tickProgress 每轮无条件把 chrome 置脏，\r\n"
    "/// 于是待办永远轮不到 → loadFinished 永不执行 → loading 永远为真 → 又每轮置脏：\r\n"
    "/// 实测 230~265 fps、静置烧 6.5~9% CPU，全在画没变的外壳。\r\n"
    "fn frameStep(s: *State) void {\r\n"
    "    pollScriptNav(s);\r\n"
    "    tickProgress(s);\r\n"
    "    // 待办先干：脚本等首屏上屏后跑，跑完自然会置脏，后面的重绘才画得出新东西\r\n"
    "    if (s.script_pending) {\r\n"
    "        s.script_pending = false;\r\n"
    "        if (s.nav.current()) |pg| {\r\n"
    "            const t_js = nowMs();\r\n"
    "            pg.runScripts(null);\r\n"
    "            g_ttfp_js_ms = nowMs() - t_js;\r\n"
    '            std.debug.print("[ttfp] js-after-firstpixel={d} ms\\n", .{g_ttfp_js_ms});\r\n'
    '            std.debug.print("[perf] 脚本 {d} ms 段数={d}/{d}跳{d} 超时={} 字节={d} 可滚高度={d}\\n", .{\r\n'
    "                nowMs() - t_js, pg.scripts_ran, pg.scripts_external, pg.scripts_skipped, pg.script.timed_out, pg.script_budget.bytes, pg.maxScroll(),\r\n"
    "            });\r\n"
    "            s.content_dirty = true;\r\n"
    "            s.scroll_only = false;\r\n"
    "            s.chrome_dirty = true;\r\n"
    "        }\r\n"
    "        loadFinished(s);\r\n"
    "    }\r\n"
    "    if (!s.content_dirty and !s.chrome_dirty) return;\r\n"
    "    // 帧闸：一帧至少隔 8 ms（≈125 fps）。被清过 0 的交互帧不受限。\r\n"
    "    // 兜底意义：以后任何一处「每轮置脏」都最多把 CPU 烧到 125 fps，不会再回到 265 fps。\r\n"
    "    if (g_last_frame_ns != 0 and gfx.nowNs() - g_last_frame_ns < 8_000_000) return;\r\n"
    "    if (s.content_dirty and s.chrome_dirty) {\r\n"
    "        paintFull(s);\r\n"
    "    } else if (s.content_dirty) {\r\n"
    "        paintContentOnly(s);\r\n"
    "    } else {\r\n"
    "        paintChromeOnly(s);\r\n"
    "    }\r\n"
    "    g_last_frame_ns = gfx.nowNs();\r\n"
    "}\r\n"
    "\r\n"
    "/// 这一页真的完事了（脚本也跑完了）：进度条补满再收\r\n",
    "frameStep",
)

# 5) 主循环改调 frameStep
sub(
    "    while (win.pump()) {\r\n"
    "        // JS 侧跳转随时可能来（location.href / replace / 定时器里改地址），每帧查一次\r\n"
    "        pollScriptNav(&st);\r\n"
    "        tickProgress(&st);\r\n"
    "        if (st.content_dirty and st.chrome_dirty) {\r\n"
    "            paintFull(&st);\r\n"
    "        } else if (st.content_dirty) {\r\n"
    "            paintContentOnly(&st);\r\n"
    "        } else if (st.chrome_dirty) {\r\n"
    "            paintChromeOnly(&st);\r\n"
    "        } else if (st.script_pending) {\r\n"
    "            // 首屏已经在了，才轮到脚本：这是「先给你看内容，再让它活起来」\r\n"
    "            st.script_pending = false;\r\n"
    "            if (st.nav.current()) |pg| {\r\n"
    "                const t_js = nowMs();\r\n"
    "                pg.runScripts(null);\r\n"
    "                g_ttfp_js_ms = nowMs() - t_js;\r\n"
    '                std.debug.print("[ttfp] js-after-firstpixel={d} ms\\n", .{g_ttfp_js_ms});\r\n'
    '                std.debug.print("[perf] 脚本 {d} ms 段数={d}/{d}跳{d} 超时={} 字节={d} 可滚高度={d}\\n", .{\r\n'
    "                    nowMs() - t_js, pg.scripts_ran, pg.scripts_external, pg.scripts_skipped, pg.script.timed_out, pg.script_budget.bytes, pg.maxScroll(),\r\n"
    "                });\r\n"
    "                st.content_dirty = true;\r\n"
    "                    st.scroll_only = false;\r\n"
    "                st.chrome_dirty = true;\r\n"
    "            }\r\n"
    "            loadFinished(&st);\r\n"
    "        }\r\n"
    "        // 没事就小睡：不空转烧 CPU（这是老机器，空转很贵）\r\n"
    "        // 没事就阻塞等事件：不空转，也不白等（原来 sleepMs(8) 平均白等 4 ms）\r\n"
    "        if (!st.content_dirty and !st.chrome_dirty and !st.script_pending) win32.Window.waitMsg(win32.INFINITE);\r\n"
    "    }\r\n",
    "    while (win.pump()) {\r\n"
    "        frameStep(&st);\r\n"
    "        if (st.content_dirty or st.chrome_dirty or st.script_pending) {\r\n"
    "            // 被帧闸挡住（或还有待办）：让出 1 ms 再来，别空转\r\n"
    "            sleepMs(1);\r\n"
    "        } else {\r\n"
    "            // 无事：阻塞等事件。不空转，也不白等（原来 sleepMs(8) 平均白等 4 ms）\r\n"
    "            win32.Window.waitMsg(win32.INFINITE);\r\n"
    "        }\r\n"
    "    }\r\n",
    "mainloop",
)

# 6) 出图循环同样走 frameStep（原来这里根本没有脚本分支，探针页的 JS 永远不跑）
sub(
    "            while (win.pump() and gfx.nowNs() < t_end) {\r\n"
    "                if (st.content_dirty and st.chrome_dirty) {\r\n"
    "                    paintFull(&st);\r\n"
    "                } else if (st.content_dirty) {\r\n"
    "                    paintContentOnly(&st);\r\n"
    "                } else if (st.chrome_dirty) {\r\n"
    "                    paintChromeOnly(&st);\r\n"
    "                }\r\n"
    "                if (!st.content_dirty and !st.chrome_dirty) win32.Window.waitMsg(4);\r\n"
    "            }\r\n",
    "            while (win.pump() and gfx.nowNs() < t_end) {\r\n"
    "                frameStep(&st);\r\n"
    "                if (st.content_dirty or st.chrome_dirty or st.script_pending) {\r\n"
    "                    sleepMs(1);\r\n"
    "                } else {\r\n"
    "                    win32.Window.waitMsg(4);\r\n"
    "                }\r\n"
    "            }\r\n",
    "shotloop",
)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)

print("done")
