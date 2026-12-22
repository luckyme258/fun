# -*- coding: utf-8 -*-
# 文档：把 J2（prelude 编译/执行拆分）的实测写进施工单 §10.3
import io

P = r"E:\codes\fun\docs\T24-measure批量取宽-施工单-2026-12-22.md"
s = io.open(P, "r", encoding="utf-8", newline="").read()

add = """
### 10.3 `shim` 再拆：`shim_c`（compile）/ `shim_e`（exec）

`JS_Eval` 拆两步：`JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY` 拿函数对象 → 记 compile 终点 →
`JS_EvalFunction(ctx, fnv)`（吃掉引用）→ 记 exec 终点。`COMPILE_ONLY` 是唯一正确入口：
对已执行的函数对象做 `JS_WriteObject` 会撞 `p->class_id` 白名单（`quickjs.c:39672-39678`）。
异常路径 `JS_FreeValue(fnv)`、成功路径 `JS_FreeValue(r)`。
时钟用 `bridge.zig` 里**已有**的 `QueryPerformanceCounter/Frequency` extern（Zig 0.17 无
`std.time.nanoTimestamp`，重复声明会报 duplicate struct member），i128 换算成 ns。

`domstress.html`，两次同一二进制（`mtime 17:07:33`，5638656 B）：

```
run1: [js] rt=1662 shim_c=38462 shim_e=3961 shim=42518 page=159722 total=203908 scripts=1 bytes=500
run2: [js] rt=1022 shim_c=29901 shim_e=1706 shim=31636 page=155294 total=187958 scripts=1 bytes=500
```

| 段 | run1 | run2 | 占比（shim 内） |
|---|---|---|---|
| `shim_c` | 38.46 ms | 29.90 ms | **91% / 95%** |
| `shim_e` | 3.96 ms | 1.71 ms | 9% / 5% |
| `shim` | 42.52 ms | 31.64 ms | — |

**结论：T26（bytecode 落盘）的天花板就是 `shim_c`，`shim_e` 只有 1.7–4.0 ms。**
$3 号 的静态分析（正文 261,118 B / 6,010 行、整段一个 IIFE、反 bytecode 构造 0 处、字节 100% 可 parse）
与这里一致：IIFE 的 exec 只是把 692 个函数对象挂到 window 上，parse+codegen 才是 30–38 ms 的主体。
所以 T26 的收益上界 ≈ `shim_c`（29–38 ms），`shim_e` 打不掉。

**口径与回归**：`shim` 仍是 `t2-t1`（外层窗口），`shim_c + shim_e` 是它的子项（同窗口内，
差值 ≤1–3 ms 为 `defineFn`×22 的落位与 qpc 自身开销）。拆前后 `total` 波动来自 `page` 段
（页面自己的 DOM 重建 132 ms，与本次改动无关）：拆前 261.3 ms / 拆后 203.9、188.0 ms；
`page` 段 213.5 → 159.7/155.3 ms 同向变化，说明是整机噪声而非语义变化。
`diffpx=0 maxdiff=0 totalpx=700000` ✅、`t2 11/11` ✅、`t24_zh_f.html` `[paint] doc=152.75 / 1.29`
`ratio=100.0% clip=0.0%` ✅（与 §10.1 同档）。
"""

tail = "不打这一行，`t24_zh_f.html` 实测 0 行噪声。\n"
assert s.count(tail) == 1
s = s.replace(tail, tail + add, 1)
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("OK")
