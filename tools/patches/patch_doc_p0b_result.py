# -*- coding: utf-8 -*-
# 施工单加 §11：P0-B 取证结论（GDI 取轮廓这条路不可达 15us，判据要改）
import io

P = r"E:\codes\fun\docs\T24-measure批量取宽-施工单-2026-12-22.md"
s = io.open(P, "r", encoding="utf-8", newline="").read()

tail = "个整机噪声/调度，不是 prelude 路径造成".encode().decode()
anchor = "- 结论：§10.2 里 261 ms 那次与 188 ms 那次的差，就是这层双峰噪声，不能当作回退证据\n"
assert s.count(anchor) == 1

add = """
---

## 11. P0-B 取证：GDI 取轮廓这条路到不了 15 μs（结论：换实现，不换判据方向）

### 11.1 落地了什么

`src/gfx/text.zig` 新增一条完整的 native 光栅：`GGO_NATIVE` 轮廓 → `TTPOLYGONHEADER`/`TTPOLYCURVE` 解析
（`TT_PRIM_LINE` / `TT_PRIM_QSPLINE` 每段展 4 段线性、16.16 定点、`POINTFX` 是 **fract 在前**）
→ bitmap q8 空间建边 → 按起始子扫描行计数排序 + 活动边表 + 非零环绕 → 4x4 子采样 → 0..255 覆盖率 → 同一张图集。

开关（同一二进制内可切）：

| 环境变量 | 作用 |
|---|---|
| `FUN_GLYPH_NATIVE=1` | 启用 native 路径（**当前默认仍是 GDI**） |
| `FUN_GLYPH_GDI=1` | 强制 GDI（优先级高于 native） |
| `FUN_GLYPH_AB=1` | 前 24 个字形与 GDI `GGO_GRAY8` 位图逐像素对账（mean/max/`>16` 计数/±1 整列偏移），并把前 6 个字形打成 ASCII 双图 |
| `FUN_GLYPH_TRACE=1` | 逐字形打 `bb / origin / need / 点数 / 轮廓 bbox / 越界点数` |

### 11.2 几何自证（对的）

- `[nat] cp=U+4E2D bb=26x30 org=(3,26) bbox=(0.00,0.00)..(26.00,30.00)` —— 轮廓严格落在 black_box 里
- `U+2261 bb=7x7 org=(2,8) bbox=(0.00,0.00)..(7.00,7.00)`，ASCII 双图三横位置与 GDI 逐行对齐（row 0/3/6）
- 96,16 定点、`POINTFX{fract,value}` 字段序、「bitmap 左边缘 = origin + origin.x、上边缘 = baseline + origin.y」三条都对上了
  （先按 `value,fract` 读，bbox 飞到 ±32768px；先按 `x - origin.x` 算，整字右移 3px —— 都是靠 dump 抓出来的）

### 11.3 但时间不成立：瓶颈在 GDI，不在我们的填充

`t24_zh_f.html`（540 distinct 字形，脏机两轮采样，绝对值只作量级）：

```
[raster] native_n=539 per=271us parse=86963us(q1=85026 q2=122) fill=58088us atlas=1026us total=146115us
[raster] native_n=539 per=390us parse=127369us(q1=121280 q2=78) fill=81987us atlas=1038us total=210623us
```

拆开看（每字）：

| 段 | 成本 | 说明 |
|---|---|---|
| `q1` GDI `GGO_NATIVE` 调用 | **158–225 μs** | 一次调用就要这么多；「先问大小」那次更贵（238 μs），已改成直接给 4KB 一次过 |
| `q2` 自身占比 | 0.2 μs | 去掉第二次调用后基本为 0 |
| 我们的 parse（建边） | 15–30 μs | 还要优化，但不是主项 |
| 我们的 fill（扫描线） | 108–152 μs | 每像素 4 个子采样列逐个累加，可换成解析覆盖率，能降一个量级 |
| atlas 上传 | ~2 μs | 不是瓶颈 |

对比基线：`GGO_GRAY8_BITMAP` **整条**光栅（含 GDI 生成灰度位图 + 4x4 box + 上传）= **245 μs/字**（540 字 → 132 ms）。
也就是说：**只要还在用 `GetGlyphOutlineW`，GDI 自己就要 158–225 μs，15 μs 这个判据在这条实现路线上不可达。**

### 11.4 还有一条更硬的问题：`GGO_NATIVE` 是未 hinting 的

`U+2261` 三横：GDI 位图是 1px 实心（`#######`），我们的是 0.65px 覆盖（`+++++++`）。
24 字形对账：`mean=22.86–88.78/255`、`max=255`、`px>16` 占 20–45%，`shift=0`（不是整列偏移，就是笔画变细）。
汉字 `U+4E2D mean=65.75/255 px>16=238/780`。

**所以「4× 与原 1× 平均灰度差 ≤2/255」这条判据，对任何未 hinting 的光栅器都不可能成立**（stb_truetype/FreeType
灰度同样如此）。要么接受"字变细"的外观变化，要么不用自己光栅。

### 11.5 下一步（三选一，需拍板）

1. **自解析 TTF**：vendoring `stb_truetype.h`（现在 `third_party/stb` 只有 `stb_image.h`），
   `stbtt_GetGlyphBitmapBox` + `stbtt_MakeGlyphBitmapSubpixel`。轮廓解析+覆盖率是它自己干的，
   单字 5–20 μs 可达；代价：新增第三方头、竖直度量要和 `advOf` 的 DWrite 度量对齐、hinting 依旧没有。
2. **A3 磁盘字形缓存优先**（**推荐**）：540 次冷光栅直接变 540 次位图读盘，缓存的是 GDI 生成的位图，
   **像素与现在 100% 一致 → `diffpx=0` 天然满足**，也不需要动 hinting/观感。它和 P0-B 改同一段 `rasterize`，
   现在 native 已默认关闭、`rasterize` 入口干净，接线不会互相踩。
3. 停 P0-B，paint 只做 A3 + `atlas` 批量上传，把 `doc ≤40 ms` 的判据改成"A3 之后 ≤40 ms"。
"""
s = s.replace(anchor, anchor + add, 1)
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("ok")
