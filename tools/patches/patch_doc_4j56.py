# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""§4-J-5：A1 判据实测（ratio=100%）→ 停 A1；[phase2] 已挪到真入口。"""
import io
import sys

PATH = r"E:\codes\fun\docs\PERF-口径.md"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()
nl = "\r\n" if "\r\n" in src else "\n"

SEC = r'''
#### 4-J-5　A1（视口优先光栅）判据实测：ratio=100%，**不做**

A1 的前提是「首屏可见字形只占少数」。实测推翻了它：

```
[env] fun=0 zig=0 wsearch=Stopped idle=2.7/3.7/1.8%
[raster] glyphs_total=749 visible=749 offscreen=0 ratio=100.0%
[paint] doc=131.54 shapes=749 glyphs=749     ← zh_f（32642 B，80 段中文）
[atlas] hit=218 miss=535
```

`zh_f` 全文 7687 个汉字，paint 只碰 **749** 个 —— **litehtml 本来就按 clip 只画可见行**，
屏幕外那一格从来没被画过。所以"视口裁剪"能省的是 0，裁剪代码已撤回（不留在树里当死代码）。

真正的账：**535 次冷光栅 = 131.5 ms → 245 μs/字形**。下一个靶子是「降单字光栅成本」
（不是裁视口）。可选方向：DWrite `GetGlyphRunOutline` 一次取整行轮廓、或按字号分级超采样
（后者改画质，属 A/B 议题，需另立）。

#### 4-J-6　`[phase2]` 已挪到真实入口（原来 8 个点位全是 0）

原来埋在 `append_children_from_string`（JS 改 DOM 那条路）——这页根本不走，所以永远是 0。
真入口是 `document::createFromString` 内部直接调的 `gumbo_parse_with_options`：

```
[phase2] gumbo=1.9 create=135.7 ms elems=88
```

* `gumbo` = `gumbo_parse_with_options` 累计（document.cpp，两处调用点各包一层）；
* `create` = `createFromString` 全程（adapter 的 `fun_doc_create` 里量，适配层自己的 now()）；
* `elems` = `create_element` 回调次数。

结论：gumbo 只占 1.9 ms（1.4%），create 的 135.7 ms = gumbo 1.9 + measure 84.9 + 建树 ~49。
"解析慢" 这句话到这里可以彻底退役了。

'''

anchor = "### 4-K　自持脏循环的识别法"
i = src.find(anchor)
if i < 0:
    print("FAIL: 找不到 4-K")
    sys.exit(1)
sec = SEC.replace("\n", nl).lstrip("\n")
src = src[:i] + sec + nl + src[i:]
with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
