# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""在 §4-J 里补 4-J-4：T24-E 改前/改后对照（含未达标的项，如实写）。"""
import io
import sys

PATH = r"E:\codes\fun\docs\PERF-口径.md"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()
nl = "\r\n" if "\r\n" in src else "\n"

SEC = r'''
#### 4-J-4　T24-E 之后（度量不再复用光栅化）

改法：`measure` 慢路径不再调 `cellFor`，宽度只走 DWrite `glyphMetrics`（设计单位 × scale），
回退链走 `extentAdv`（`GetTextExtentPoint32W`），另加一份 `cp -> 宽度` 度量缓存 `advs`；
`cellFor` 入口加 `FUN_ASSERT_MEASURE=1` 断言（measure 期内被调用直接 panic）。

```
[env] fun=1(自身) zig=0 wsearch=Stopped idle=8.1/11.2/15.9%（不空，绝对值是上界）
```

| 口径 | 改前 | 改后 | 判据 |
|---|---|---|---|
| `zh_f` measure | 48131 ns/B | **2759 / 4703 ns/B**（两次采样） | ≤5 μs/B ✅ |
| `zh_long`(36170 B) measure | — | **2246 ns/B** | ✅ |
| Latin `longscroll` measure | 287 ns/B | 323 ns/B | 不回退 ✅ |
| `zh_f` `fun_doc_create` | 1589 ms | **141 / 212 ms** | ≤80 ms ❌ |
| `zh_long` ttfp | 2156 ms | **359 ms** | ≤150 ms ❌ |
| Latin `longscroll` create / ttfp | 73.5 / 125 ms | 73.1 / 125 ms | 不回退 ✅ |
| `[atlas]` zh_f miss | 4716 | **554** | 旁证：measure 不再提前烧图集 |
| 像素 | — | `verify_ring` **diffpx=0 maxdiff=0 totalpx=700000** | ✅ 排版宽度逐像素一致 |
| 字形自证 | — | `zig build t2` **11/11** | ✅ |

**没达标的两项，原因已量出来，不是猜**（zh_f 一次带 `[paint]` 的采样）：

```
net 104 ms + create 212 ms（measure 149.5 / 建树 ~50）+ layout 23 ms + paint 135.3 ms  ≈ ttfp 469 ms
```

* `create` 还剩 ~50 ms 建树（与探针 B 段的 48 ms 一致）+ measure 首查 33 μs/字（DWrite 问缺字很慢，
  2688 个 distinct 汉字各付一次）；
* `ttfp` 的第二大头是 **paint 的冷光栅 135 ms**（2688 个汉字首次 `GetGlyphOutlineW` ×4 超采样）。
  这一项以前被 measure 掩盖着（measure 提前把字形画进图集，`[paint] doc` 只有 3.5 ms，
  miss 4716）；现在账变干净了，它才露出来。**这正是 T24-A（A1 视口优先 / A3 磁盘字形缓存）要吃的部分。**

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
