# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""§4-J-8：P0-A（单字 measure 走宽度表）+ 仪表自身开销的实测教训。"""
import io

P = r"E:\codes\fun\docs\PERF-口径.md"
SEC = """
---

## §4-J-8 P0-A：measure 从 10673 次逐字散列到宽度表；仪表比被测对象重 60 倍的教训

### 改了什么
`measure()` 开头加一条：`if (n == 1) return self.advOf(cps[0]);`
单字调用直接查 `advs`（宽度表，全页共享，key=码点）；miss 时才走与原来快路径**逐字等价**的
`glyphIndices + glyphMetrics × scale`，并把结果写回表。第二次再问同一个字就是一次散列查找。

### 分母（先出数再动手）
```
[measure] calls=10678 distinct_cp=4710 ratio=2.27 by_phase=open:10673 paint:0 other:0
[glyph] drawn=749 rasterize=540 distinct=540 repeat=0 full=0 adv_hit=5968 adv_miss=4710 fb=4696
```
- `ratio=2.27` 不是"重复劳动"：4702 个不同码点被问了 10678 次，**是正文里同一个字本来就要出现多次**。
- `by_phase` 证明 measure 只发生在 **open（抓取/解析/布局）**，paint 阶段 0 次 —— 之前怀疑
  "预排版 + 正式布局各量一遍"不成立。
- `fb/miss = 4696/4710 = 99.7%`：汉字几乎全部走 GDI 回退链（`GetTextExtentPoint32W`），主 DWrite face 没有 CJK。

### 数字（ReleaseFast，`zig-out-fast`，idle 15–18%，绝对毫秒按上界看）
| 轮次 | 代码状态 | measure | 说明 |
|---|---|---|---|
| p0a3 | 单字查表 | **70.3 ms** / 7.7 μs per call | 表已命中，map 尚未引入 |
| p0a5 | 单字查表 + 指针 map | 118.1 ms / 11.1 μs | **仪表倒扣 31–48 ms** |
| p0a7 | 单字查表，map 删除，FUN_STATS=1 | **87.2 ms** / 8.2 μs | 机器负载波动大 |

`[paint] doc` 全程 132–156 ms 未变（本色：540 次光栅 × 245 μs）。

### 教训一：仪表的开销不得超过被测对象的 5%
`mptr_set` 用 `std.heap.page_allocator` 每次扩容都是 `VirtualAlloc` + 全表 rehash，
10673 次调用把表撑到 4700 条，十几轮倍增 —— 一条仪表就值 30–48 ms。
现在：per-call 记账全部进 `FUN_STATS=1` 门后（默认关），`distinct_cp` 不再自建 map，
直接读 `text.adv_miss`（同一帧内 `adv_miss` 就是"宽度表首次见该码点"）。
**规矩：任何埋点开销超过被测对象 5%，就是仪表错，不是代码慢。**

### 教训二：不要用别人的估算替代自己的分母
预估"measure 应落到 1.5–3 ms"，实测 87 ms。差距的原因是漏算了一件事：
**10673 次调用里 4710 次是 miss，而每次 miss 是 ~15 μs 的 GDI `GetTextExtentPoint32W`（含 Uniscribe 取形）**，
4710 × 15 μs ≈ 70 ms 就是地板。缓存只能消掉重复，消不掉首见。
要再降，必须**换掉 GDI 求宽这条路**（用 DWrite 回退字体面的 design metrics × scale），
而不是继续在缓存层做文章。

### 纪律落地
- 三个源文件首字节已核（`text.zig` / `main.zig` / `host.zig` 全 clean，无 BOM）。
  写盘一律 `encoding='utf-8'`，绝不用 PowerShell `Set-Content -Encoding UTF8`（PS 5.1 会写 BOM）。
- `[measure]` / `[host]` 两行接到 `frame_trace` 的同一调用点（`paintFull` 里跟 `[glyph]` 并排打印），
  不再只挂在 `FUN_PHASE` 上。
- 报数前先看 `Get-Process zig,msbuild,node,cargo,fun`：非空不许报绝对毫秒。
  p0a4 那次 `[paint] doc=240.32` 就是别人的 `likebox` zig 编译抢核造成的假账。

### 验收
`zig build t2` **11/11 命中**；`verify_ring_fast` → `diffpx=0 maxdiff=0 totalpx=700000`。
"""
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"
s = s + nl + SEC.replace("\n", nl)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("ok")
