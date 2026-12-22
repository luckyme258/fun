# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""把 §4-J（T24-0 基线）与 §4-K（自持脏循环识别法）插进 docs/PERF-口径.md 的「## 5」之前。"""
import io
import sys

PATH = r"E:\codes\fun\docs\PERF-口径.md"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()
nl = "\r\n" if "\r\n" in src else "\n"

SEC = r'''
### 4-J　T24-0 基线（2026-12-22，`-Dfast` / ReleaseFast，commit `2aebce0`）

采集纪律（这一节每个数都必须带下面这行，缺行即无效）：

```
[env] fun=N(自身) zig=0 wsearch=Stopped idle=x/y/z%
```

* `zig=0`：机器只有 2 个逻辑核，任何别的 `zig` 编译在跑都会把 wall time 拖脏；
* `idle` 是 `\Processor(_Total)\% Processor Time` 的 3 次 1 s 采样（**这是占用率，不是空闲率**）；
* 采样前的机器级前置：WSearch 必须是 `Stopped/Disabled`（`E:\` 曾因 `.zig-cache` 8010 个文件被索引器
  追着扫，吃 15.4%），不许恢复。

#### 4-J-1　自持脏循环修复后的静置基线（三场景各 6 s）

```
[env] fun=1(自身) zig=0 wsearch=Stopped idle=1.6/0.0/1.2%
```

| 场景 | cpu% | 窗口内 `[frame]` 帧数 | `[perf] 脚本` | ttfp 首帧 |
|---|---|---|---|---|
| `about:blank`（不加载页） | **0.00** | **0** | —（无页面） | — |
| `tiny.html`（两行字） | **0.00** | **0** | 段数=0/0跳0 超时=false | 47 ms（net 17 / js 0） |
| `longscroll.html`（40 KB Latin） | **0.00** | **0** | 段数=0/0跳0 超时=false，滚高 13812 | 125 ms（net 19） |

修复前同一台机器：`tiny` 6.5% / 1602 帧（230 fps）、`longscroll` 9.1% / 3179 帧（265 fps），
且**一条 `[perf] 脚本` 都没有**。判据与识别法见 §4-K。

#### 4-J-2　解析四段与伸缩曲线（`zig build parse-split -Dfast`，reps=7 取中位）

探针页 `t24_zh_{q,h,f}.html` = 同一篇中文长文的 1/4、1/2、全长（8411 / 16501 / 32642 字节，
字节比 1 : 1.96 : 3.88）。A = 纯 gumbo，B = `fun_doc_create`（createFromString），C = 首次 `fun_doc_render`。

| 文件 | 字节 | A gumbo | B 建树 | C 首排 | 三项和 |
|---|---|---|---|---|---|
| q | 8411 | 0.36 | 13.20 | 6.65 | 20.20 |
| h | 16501 | 0.65 | 24.22 | 12.08 | 36.95 |
| f | 32642 | 1.40 | 48.47 | 24.39 | 74.26 |

折成每字节：A 恒 42.8 / 39.4 / 42.9 ns/B，B 恒 1.57 / 1.47 / 1.48 μs/B，C 恒 0.79 / 0.73 / 0.75 μs/B。

**结论：三段全部线性（比值 1 : 1.83 : 3.68），没有平方项。** gumbo 32 KB 只要 1.4 ms，
"解析慢" 不成立。另有一条固定成本：空文档 `createFromString` 就是 **6.04 ms**（`-- 合成夹具 --` 的 `empty`）。

#### 4-J-3　真凶：量宽度把字形光栅化了（`[host] measure`）

同样的三份 HTML 走 app 路径（GDI 上屏），`fun_doc_create` 的量级完全不同：

| 页 | bytes | measure 次数 | measure 耗时 | ns/B | `fun_doc_create` |
|---|---|---|---|---|---|
| `t24_zh_q` | 8000 量到 | 2688 | **395.8 ms** | 49479 | 412 ms |
| `t24_zh_f` | 31799 | 10673 | **1530.5 ms** | 48131 | 1589 ms |
| `longscroll`（Latin） | 39137 | 12888 | 11.2 ms | **287** | 73.5 ms |

```
[env] fun=0/1 zig=0 wsearch=Stopped idle=9.3/10.3/23.5%（采样时整机不空，绝对毫秒是上界）
```

中文 **48–52 μs/字节（≈150 μs/汉字）**，Latin **287 ns/字节**，差 **168 倍**；而 `fun_doc_create`
里 96% 就是这一段。q 与 f 两次独立采样每字节耗时一致（49479 vs 48131）→ 是**常数**问题，不是规模问题。

链条（每一环都有数，不是猜）：

```
text.zig:496  measure           快路径要求 glyphIndices 全命中；Segoe UI 没有汉字 -> 全 miss
text.zig:527  慢路径循环         const c = self.cellFor(cp)   # 只为了拿 c.adv 一个宽度
text.zig:456  cellFor           miss -> self.rasterize(fb.dc, cp)（沿回退链）
text.zig:365  rasterize         GetGlyphOutlineW(GGO_GRAY8_BITMAP) x4 超采样 -> 4x4 box -> atlas.addGray 上传
```

**排版为了知道一个字多宽，跑了一遍完整的字形光栅化 + 纹理上传。** 立 T24-E 修，验收见工单。

旁证：`[atlas]` 在 zh_f 是 hit=6641 miss=4716 —— miss 里很大一部分是 measure 阶段提前烧掉的；
`[paint] doc` 只有 3.5 ms，说明 "画" 本身从来不是问题。

### 4-K　自持脏循环的识别法（2026-12-22，插队修）

**症状**：页面加载完、画没变，CPU 却常年 6.5–20%，`[frame]` 里 99.8% 是 `chrome`，
每帧 `build=0.05 submit=0.04 present=2.5–8 ms` —— 在没变的外壳上转圈。

**三条判据**（缺一条就不算确诊）：

1. **帧率异常**：静置窗口 fps ≫ 60，且 `[frame] chrome` 占比 > 99%；
2. **该干的事没干**：日志里本该出现的那行（本例 `[perf] 脚本`）**一次都没有** ——
   说明"待办分支"从来没被执行过，而不是"执行了但很快"；
3. **因果闭环**：存在一条 `待办 -> 某状态位 -> 每轮无条件置脏 -> 重绘分支抢先 -> 待办仍没做`
   的环（本例：`scripts_done=false` → `script_pending` → `tickProgress` 每轮 `chrome_dirty`
   → 主循环 else-if 链里 chrome 排在 script_pending 之前 → `loadFinished` 永不执行 → `loading` 恒 true）。

**两条纪律（已进 AGENTS.md）**：

* **任何"待办"都不许排在"重绘"后面**：主循环先结待办、再按脏画；待办要么前置成独立 `if`，
  要么抽成 `frameStep()` 与出图循环共用，不许做成 else-if 链尾。
* **置脏必须带"值真的变了"**：`tickProgress` 里 `@min(0.9, …)` 饱和后每轮仍置 `chrome_dirty`，
  这就是自持的燃料。置脏前先比旧值。

兜底：即使 dirty，也过一道帧闸（距上一帧不足 8 ms 就等），防未来任何一种自持循环 ——
但**帧闸只是兜底，不是修法**；环没断，帧闸会把"白烧 CPU"变成"白等 8 ms"。

'''

anchor = "## 5　与 Chrome 的指标映射"
i = src.find(anchor)
if i < 0:
    print("FAIL: 找不到 ## 5")
    sys.exit(1)
sec = SEC.replace("\n", nl).lstrip("\n")
src = src[:i] + sec + nl + src[i:]
with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
