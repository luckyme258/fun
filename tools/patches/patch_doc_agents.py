# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""AGENTS.md 追加 9.23 / 9.24 两条纪律（自持脏循环）。"""
import io

PATH = r"E:\codes\fun\AGENTS.md"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()
nl = "\r\n" if "\r\n" in src else "\n"

SEC = r'''
### 9.23　任何「待办」都不许排在「重绘」后面（2026-12-22，自持脏循环）

事故：主循环是 `full -> content -> chrome -> script_pending` 的 else-if 链，而 `tickProgress` 在
`loading == true` 时**每轮无条件**置 `chrome_dirty`。于是 chrome 分支永远抢先，`script_pending`
处理块里的 `loadFinished()` 永不执行 → `loading` 永远 true → 回到开头。实测 230–267 fps
空转外壳，6.5–9.1%（用户机 17.8–20%），日志里连一条 `[perf] 脚本` 都没有。

规矩：

* 主循环**先结待办、再按脏画**；待办要么前置成独立 `if`，要么抽成 `frameStep()` 与出图循环共用，
  **不许做成 else-if 链尾**；
* 加完埋点先看"该出现的那一行出没出现"，**没出现说明分支没执行过**，不是"执行得很快"；
* 兜底帧闸（本例 8 ms/帧）可以有，但它是兜底不是修法：环没断，帧闸只是把"白烧 CPU"换成"白等 8 ms"。

三判据（帧率异常 / 该干的事没干 / 因果闭环）与完整链条见 `docs/PERF-口径.md` §4-K。

### 9.24　置脏必须带「值真的变了」（2026-12-22）

`tickProgress` 里 `progress = @min(0.9, …)` 饱和之后，每轮仍然 `chrome_dirty = true` ——
这就是 9.23 那个环的燃料。规矩：

* **置脏前先比旧值**，值没变就不置；状态机里的"每帧无条件动作"一律当成疑似 bug 处理；
* 进度条这类衰减量，饱和/静止后必须完全停止产生新帧（判据：静置窗口 CPU ≤ 1%、帧数 ≤ 5）；
* 所有脏标志的写入点，都要能回答"这次是谁让它变脏的"——答不出来就是自持。

'''

src = src.rstrip("\r\n") + (nl + nl if src.strip() else "") + SEC.replace("\n", nl).lstrip("\n")
with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
