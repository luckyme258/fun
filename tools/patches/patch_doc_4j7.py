# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""追加 §4-J-7：字形光栅账（distinct/repeat/full）+ measure 调用长度分布 + [bin] 自证。"""
import io

P = r"E:\codes\fun\docs\PERF-口径.md"
SEC = """
---

## §4-J-7 字形光栅账：540 次全是 distinct，缓存策略零收益（2026-12-22 15:5x）

### 为什么先出这个分母
首屏 paint 剩 `131.5–159.5 ms`（535–540 次冷光栅，约 245 μs/字形）是 T24-E 之后最大的一块。
动手前必须知道这 540 次里有多少是"同一个字被重复光栅"。判据（0 号定）：
`repeat + full > 20%` → 先修缓存策略；`全是 distinct` → 才轮到降单字成本（整行取轮廓 / 分级超采样）。

### 仪表（替换掉恒等式那行）
`[raster] glyphs_total=N visible=N offscreen=0 ratio=100.0%` 的 total 与 visible 传的是同一个变量、
offscreen 与 ratio 是字面量 —— 永远输出 100% 的仪表与全 0 的仪表是同一种死法，**已整行删除**
（选项 A：结论只留在本文件 §4-J-5）。

新仪表 `[glyph]`（`src/gfx/text.zig` 的 `printRasterStats()`，唯一光栅入口 `rasterize()` 里记账，打完即清零）：
- `drawn` = 本帧进图集的非空白字形数（含命中）；
- `rasterize` = 本帧真跑了 `GetGlyphOutlineW` 的次数；
- `distinct` = `rasterize` 里本进程**首次见到**该码点的次数；
- `repeat` = 同一码点第二次及以后被光栅的次数（另一个 TextSystem 或本实例缓存未命中）；
- `full` = 图集装不下（`addGray` 返回 null / `error.AtlasFull`）的次数，即"被挤掉"。

### 实测（zh_f.html，7687 汉字，80 段，ReleaseFast，`zig-out-fast`）

```
[bin] path=E:\\codes\\fun\\zig-out-fast\\bin\\fun.exe mtime_utc=2026-12-22 07:44:34 bytes=5559296
[paint] doc=159.51 shapes=749 glyphs=749
[glyph] drawn=749 rasterize=540 distinct=540 repeat=0 full=0 repeat+full=0.0%
[paint] doc=1.34  shapes=749 glyphs=749          ← 第二帧（同页重绘）
[glyph] drawn=749 rasterize=19  distinct=18 repeat=1 full=0 repeat+full=5.3%
[atlas] hit=239 miss=554 disk=0 hit%=30.1
[env] fun=0 zig=0 wsearch=Stopped/Disabled idle=19.6–23.8%
```

`idle` 不干净（`piizig_debug` 常驻 11%），所以 `159.51 ms` 是**上界**；结构结论（比例）不受负载影响。

### 结论
1. **首帧 540 次冷光栅：distinct 540 / repeat 0 / full 0 → 100% 是首次见。**
   缓存策略（A3 之前那类"先修缓存"）在这条路径上**收益为零**，一个字节都不用改。
2. 第二帧只补 19 次（18 新 + 1 重复），说明每帧复用的是 `cellFor` 的 cell 缓存，
   **重绘不重栅** —— 540 这个数字是"首帧代价"，不是"每帧代价"。
3. 540 × 245 μs ≈ 132 ms 与 `paint doc` 对得上。要砍这块，只剩**降单字成本**一条路：
   245 μs 花在 `GetGlyphOutlineW` 4× 超采样 + 4×4 box 降采样 + `addGray` 逐字上传，
   Latin 同路径约 8 μs —— 差 30 倍，说明贵在"每字一次 GDI 取轮廓 + 一次上传"，不是贵在 box 滤波。
   候选：按字号分级超采样（大字号不必 4×）、整行一次取轮廓（`GetGlyphRunOutline`）。
   **画质相关，须另开 A/B，不许在这条线上顺手降倍数。**

### 顺带：`[host] measure` 按调用长度拆
新增 `[host] measure len<=3B= 4-24B= >24B= max=B ns_per_call=`：

```
[host] measure n=10673 bytes=31799 82.5 ms (2596 ns/B) fontFor n=3 0.3 ms
[host] measure len<=3B=10673 4-24B=0 >24B=0 max=3B ns_per_call=7734
```

**10673 次调用，每一次都恰好是 1 个汉字（3 字节），最长调用 3 字节。**
所以"每段都在重解 utf8"不成立 —— litehtml 是**按字符**回调 `cbTextWidth`，
没有段落级重复解码。要再降 measure，靶子是 7.7 μs/次的单次成本（DWrite `glyphMetrics` 查询 + 缓存查找），
不是"减少解码"。
10673 / 7687 ≈ 1.39 次/字：同一批字被量了两遍左右（布局阶段重复取宽），这 39% 是另一条可选优化，
但量级只有 ~30 ms，排在 paint 之后。

### 新增纪律：程序自报二进制身份
三个输出目录并存（`zig-out` / `zig-out-fast` / `zig-out-t24`），日志必须自证数据出自哪份 exe。
`[app] driver=` 之前由程序自己打一行：

```
[bin] path=<exe 绝对路径> mtime_utc=<yyyy-MM-dd HH:mm:ss> bytes=<n>
```

用 `GetModuleFileNameW` + `CreateFileW`/`GetFileTime`/`GetFileSize` 取，**UTC 时间**（本地 = UTC+8）。
日志里没有 `[bin]` 行 = 不知道是哪份包，数据一律不进对比表。
"""
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"
s = s + nl + SEC.replace("\n", nl)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("ok doc")
