# -*- coding: utf-8 -*-
# 给施工单补一节「实测结果」（只写文档，不改代码）
import io

P = r"E:\codes\fun\docs\T24-measure批量取宽-施工单-2026-12-22.md"
s = io.open(P, "r", encoding="utf-8", newline="").read()
assert "## 9. 实测结果" not in s

SEC = """
---

## 9. 实测结果（2026-12-22 二次施工，最终采用方案）

页面 `t24_zh_f.html`（32642 B / 7687 汉字），机器干净（`Get-Process zig,maker,fun` 为空），
ReleaseFast `zig-out-fast\\bin\\fun.exe`。

### 9.1 三个数

| 指标 | 改前（逐字 `GetTextExtentPoint32W`） | 改后（bulk 预热） |
|---|---|---|
| `[host] measure` | 86.4 ms | **22.8 ms** |
| `[m] adv_miss` | 88.22 ms | **6.94 ms** |
| `[m] of_which_extent` | 84.19 ms | **6.66 ms** |
| `[m] prewarm` | — | **18.01 ms（3 个 TextSystem）** |
| `[measure] calls` | 10678 | 10678（不变） |

prewarm 按实例报，**不按累计报**：每个 TextSystem 有独立 `advs` 表和独立 px，三份本来就不能共用。

| 实例 | collect | DWrite indices | DWrite metrics | GDI bulk | n |
|---|---|---|---|---|---|
| #1 | 0.99 ms | 0.05 ms | 0.01 ms | 4.50 ms | 4693 |
| #2 | 0.94 ms | 0.03 ms | 0.01 ms | 4.76 ms | 4693 |
| #3 | 0.94 ms | 0.03 ms | 0.01 ms | 4.25 ms | 4693 |

GDI bulk 的 1.0 μs/字已是 GDI 真价，不再压。collect 从 1.1–2.5 ms 降到 ~0.95 ms（一次预分配），
剩下的 ~0.9 ms 是 3.2 万字节的 UTF-8 扫描 + 4693 元素排序去重，属真实工作量。

### 9.2 去重是这一轮的关键

第一版把**每次调用**的码点（含重复）都拼进 bulk 串：`bulk n=31701`，31701 字 × ~100 μs = **3191 ms**，
`[host] measure` 反而从 86.4 涨到 3197.4 ms（35 倍恶化）。
按 distinct 去重后每实例 n=4693，`[adv] bulk n=14079 = 3 × 4693`，`fail=0`。
**教训：bulk 型 API 的计价单位是"串里的字符数"，不是"要填的槽位数"，重复必须在进串之前消掉。**

### 9.3 仪表自己把证据吃掉了一次（静默崩溃）

16:27 那版每次开页都只打到 `[m]` 一行就退，`[adv]` 永不出现，退出码 0。
真因在 `printAdvDist()`：首帧 `adv_nv == 0` 时 `idx[]` 还没初始化，`adv_vals[idx[0]]` 用栈上垃圾当下标，
ReleaseFast 无边界检查 → 越界读 → 进程直接消失；`cmd` 里 `%ERRORLEVEL%` 在解析期展开，把
非零退出码吞成 0，于是"看起来是干净退出"。
**教训：① 打印函数必须对"零样本"显式短路；② 判断进程是否正常退出，不要用 `cmd` 的 `%ERRORLEVEL%`。**

### 9.4 gap 的窗口换了

原来 `[m]` 的 total 取 `cbTextWidth` 外层（`hstat_measure_ns`），而 `extentAdv` 有两个入口
（`text.zig:652/659` 在 `advOf`，`text.zig:702/706` 在 `cellFor`），
`[measure] calls=10678` 与 `hstat n=10673` 也不一致 —— 有 measure 不经宿主回调。

现在窗口搬进 `measure()` 自己：`m_ns_all` + `m_calls`，decode/hit/miss/prewarm 全是它的子项，
残差 `other` 是同一窗口内未埋点的部分；`host` 单独打出来对账。

实测：`all=28.23 ms`、`host=22.76 ms`、`calls=10678/10673` —— **5.47 ms（19%）的 measure 工作量发生在宿主回调之外**，
这部分过去全被算进"gap"，现在能指出来是哪一类了。窗口内残差 `other=1.85 ms`（6.5%，含 qpcNs 自身开销）。

### 9.5 判据

| 判据 | 结果 |
|---|---|
| `[adv] bulk n` = 源 distinct | ✅ 4693/实例 |
| `[m] of_which_extent` | ✅ 84.19 → 6.66 ms |
| `[host] measure` ≤ 10 ms | ❌ 22.8 ms（三个 TextSystem 各一份 prewarm 之和） |
| `diffpx=0 maxdiff=0 totalpx=700000` | ✅ |
| `t2` 11/11 | ✅ |
| `FUN_ADV_ASSERT=1` 全页零 panic | ✅ 零 ASSERT，`fail=0` |

### 9.6 回退开关

- `FUN_ADV_GDI=1`：完全跳过 prewarm，回到逐字 `GetTextExtentPoint32W`（可一键二分）
- `FUN_ADV_ASSERT=1`：bulk 结果与逐字结果逐字对账，不等即 panic 并打码点 + 两个值
"""
s = s.rstrip("\n") + "\n" + SEC
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("OK")
