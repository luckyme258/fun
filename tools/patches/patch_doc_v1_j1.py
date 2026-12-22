# -*- coding: utf-8 -*-
# 施工单补 §10：V1 视口可见率 + J1 JS 三段
import io

P = r"E:\codes\fun\docs\T24-measure批量取宽-施工单-2026-12-22.md"
s = io.open(P, "r", encoding="utf-8", newline="").read()
assert "## 10. 视口可见率与 JS 三段" not in s

SEC = """
---

## 10. 视口可见率与 JS 三段（纯埋点，未改光栅/未改 JS 逻辑）

### 10.1 `[paint] visible/total/ratio/clip`

埋点位置：`text.appendRun` 里**真正要发出去的那个字形四边形**（`@round` 之后的 gx/gy 与 w/h）
与 `list.clipRect()` 求交，不按"字符数 × 行数"估。

页面 `t24_zh_f.html`（10673 字，视口 800×600）：

```
[paint] doc=168.99 shapes=749 glyphs=749 visible=754 total=754 ratio=100.0% clip=0.0%
[paint] doc=1.10   shapes=749 glyphs=749 visible=789 total=789 ratio=100.0% clip=0.0%
```

`total=754` 是这一帧真的发出的字形四边形数（不是 7687 个字），`ratio=100.0%`、`clip=0.0%`。

**判据表落在「≥60% → 停手」这一档**：litehtml 在 `document::draw` 里已经按 clip 只遍历可见行
（与 §4-J-5 的 `[raster] ratio=100%` 同源），所以"视口优先"没有可省的 40%，
paint 要降只能走「降单字光栅成本」（P0-B `GGO_NATIVE` 扫描线）。

### 10.2 `[js] rt / shim / page / total`

`domstress.html`（1 段内联脚本，500 B）：

```
[js] scripts=1 wall=213.0 cutoff=0 max=212.9 ms
[js] rt=1584 shim=46206 page=213464 total=261261 scripts=1 bytes=500
```

| 段 | 值 | 是什么 |
|---|---|---|
| `rt` | 1.58 ms | `JS_NewRuntime` + `JS_NewContext` |
| `shim` | **46.21 ms** | `bridge.install`（window/document/DOM 整个桥） |
| `page` | 213.46 ms | 页面自己的 `<script>` + 微任务 |
| `total` | 261.26 ms | init 起点 → runAll 结束 |

**预热该打 `shim`**：46 ms 是每开一页都要重装一次的纯成本，`rt` 只有 1.6 ms。
`page` 是页面自己代码的执行时间，预热动不了。

口径：`[js]` 三段与 `[m]` 共用 `FUN_STATS` 开关和 `qpcNs`；无脚本页（`ran/external/skipped` 全 0）
不打这一行，`t24_zh_f.html` 实测 0 行噪声。
"""
s = s.rstrip("\n") + "\n" + SEC
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("OK")
