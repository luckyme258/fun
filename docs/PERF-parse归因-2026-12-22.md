# parse 2.8 秒的归因（2026-12-22）

> 一句话：必应搜索页那 2.8 秒 `parse` 里，**gumbo 只占 7 ms、建 DOM 只占 24 ms、图片只占 56 ms**；
> 2.2 秒花在 `el_link::parse_attributes` 上 —— 94 个 `<link rel=stylesheet>` 逐个回调
> `container::import_css`，而适配层**每回调一次就新建并清零 512 KB 缓冲**。已改成复用缓冲，
> debug 档该段 2277 ms → 745 ms，整页 `parse` 2808 ms → 1392 ms。

> **⚠ 2026-12-22 当晚：本文的核心结论已被推翻，请先读 `docs/PERF-网络混入parse-2026-12-22.md`。**
>
> 推翻的部分：**那 2.2 秒不是「94 次回调 × 新建 512 KB 缓冲」，而是其中 6 个 `r.bing.com`
> 的绝对 URL 被 bench 真发出去的网络往返**（每次 114–177 ms，两轮合计 1677 ms）。
> Zig 侧 QPC 逐次计时实测：`import_css` 本体 **0.85 μs/次**，94 次合计 80 μs。
> 「6.5 ms/张」这个数从来没存在过；`745 ÷ 94` 是把网络的账摊到 94 次调用上。
>
> 仍然成立的部分：gumbo 只 7 ms、建 DOM 24 ms、图片 56 ms 这套拆解；
> 缓冲复用本身是好改动（不会更慢），但它的「2277 → 745」不能算作改动的功劳。
>
> 本文保留原文，因为**排查方法论**（怎么一步步把范围压到 `el_link`）仍然有效 —
> 只是最后一步归因错了。

本文只记「怎么问出来的」和「数字长什么样」，口径定义仍以 `PERF-口径.md` 为准。

---

## 1　起点：六段表说 parse 是最大头

`zig build bench -Dbench-file=C:\Windows\TEMP\pg_bing.html`（必应搜索页存盘，104 587 B，478 个元素）：

| 段 | 耗时 | 占比 |
|---|---|---|
| canvas | 0.003 ms | — |
| **parse** | **2729.6 ms** | **85%** |
| layout | 60.4 ms | 1.9% |
| script | 425.1 ms | 13% |
| draw | 5.3 ms | 0.2% |
| raster | 0.04 ms | — |
| 合计 | 3220 ms | 100% |

对照三档合成页：42 KB → parse 616 ms、11.5 KB → 208 ms、2.9 KB → 104 ms。
字节涨 2.5 倍、parse 涨 4.4 倍，**超线性**，所以第一反应是「adapter 里有 O(n²)」。

## 2　四刀排除，把范围压到 litehtml 内部

按「先证伪、再定位」的顺序，每一刀都留下可复现的命令：

| 刀 | 做法 | 结果 | 排除了什么 |
|---|---|---|---|
| 1 | 自写 gumbo 探针（`probe_gumbo.c`，12 个 .c 直接 `zig build-exe -O ReleaseFast`） | **7–8 ms**，478 元素，深 13 | HTML 扫描不是瓶颈 |
| 2 | `FUN_NOIMG=1`（`host.zig` 的 `cbLoadImage` 开头短路） | parse 2729 → 2673 ms，**只差 56 ms** | 图片同步抓不是瓶颈 |
| 3 | `-Dlh-perf=true` 打开 litehtml 自带埋点 | `parse_html` 7 ms、`create_node` 24 ms、`finalize` 2969 ms | 「建 478 个元素很慢」的假设被推翻 |
| 4 | `FUN_DBG_CSS=1` 打每次 `import_css` | 94 行全是 `bad_scheme`，**一次网络都没发** | 网络不是瓶颈 |

第 4 刀特别关键：bench 用的是 `bench://page` 假地址，相对路径的 CSS 在
`net/css.zig` 里一律走 `bad_scheme` 立即返回。**一次 HTTP 都没发，2.2 秒照样存在** ——
所以「94 次串行网络请求」这个看起来很合理的解释是错的。

## 3　`finalize` 内部再拆一层

litehtml 仓库自带 `LITEHTML_PERF_SCOPE`（`-Dlh-perf=true` 时生效），
`document.cpp` 已有 `parse_html` / `create_node` / `finalize_from_external_root` 三个点。
`finalize` 里再往下是：

| 内部段 | 耗时 |
|---|---|
| **`parse: parse_attributes`** | **2254 ms** |
| `parse: compute_styles` | 311 ms |
| `parse: parse_linked_styles` | 231 ms |
| `parse: parse_master_styles` | 57 ms |
| `parse: apply_parsed_styles` | 52 ms |
| `finalize` 合计 | 2969 ms |

`parse_attributes` 命中的是 `document.cpp:275` 的 `m_root->parse_attributes()` ——
一次全树递归。给三个候选各加一个临时埋点（**诊断用，事后要回退**）：

| 埋点 | 耗时 | 结论 |
|---|---|---|
| `pa: el_link` | **2277 ms** | 就是它 |
| `pa: el_style` | 0 ms | 内联 `<style>` 无关 |
| `pa: html_tag::recursive` | 7208 ms | 嵌套累加值，不是独立开销 |

## 4　为什么是 `el_link`

页面结构统计（`<link>` 108 个）：

| rel | 个数 |
|---|---|
| **stylesheet** | **94** |
| preconnect / dns-prefetch / prefetch | 11 |
| alternate | 2 |
| icon | 1 |

94 个样式表 URL **互不重复**（88 个同域相对路径 `/rp/xxx.css`，6 个 `r.bing.com`）——
必应把样式切成 90 多个小片，正是为了让「按需加载」失效。

`el_link::parse_attributes()` 对每个 `rel=stylesheet` 都同步调一次
`container::import_css()`，而适配层（`litehtml_adapter.cpp`）的实现是：

```cpp
std::vector<char> buf(512 * 1024);   // 值初始化 = 整块清零
std::vector<char> basebuf(2048);
```

`std::vector<char> v(n)` 不是「预留 n 字节」，而是**分配 + 全部写 0**。
94 次 = **48 MB 的重复分配与清零**，全在主线程上。

**2254 ÷ 94 ≈ 24 ms/次**，与「一次 512 KB 清零 + 一次大块堆分配」在 debug 档的量级吻合。

## 5　第一刀修复与实测

改成 `thread_local` 复用、且用 `new char[]`（**不初始化**）：

```cpp
static thread_local std::unique_ptr<char[]> css_rx;
if (!css_rx) css_rx.reset(new char[kCssRxBytes]);
```

| 指标 | 改前 | 改后 |
|---|---|---|
| `pa: el_link` | 2277 ms | **745–795 ms** |
| file 页 `parse` | 2808 ms | **1392 ms** |

降了约 2/3，但**没到预期**。剩下 745 ÷ 94 ≈ **8 ms/次**，说明还有第二个来源。
候选（尚未验证，不写结论）：

1. `text.assign` / `baseurl.assign` 在命中路径上的拷贝；
2. `get_attr("rel"/"media"/"href")` 的 string_id 查找（94 × 3 次）；
3. `get_document()` 每次构造 `shared_ptr`（原子增删）；
4. debug 档下每次跨 ABI 调用的固定开销（`import_css` 是虚函数 + `extern "C"` 边界）。

## 6　必须一起记住的两件事

**（一）这批数字是 debug 档，只能做归因，不能当产品性能。**
`-Dfast`（ReleaseFast）档的 bench 另跑；如果被「脚本后二次 render 崩溃」挡住，
那就是 #40 在阻塞全部性能验收，而不是优化没效果。

**（二）`net/css.zig` 的 `Caps.max_sheets = 8` 是个真实缺陷。**
必应一页 94 张样式表，真机（真实 `doc_url`、不是 `bench://`）只会抓前 8 张，
**后 86 张全部 `too_many` 丢弃** → 排版必然失真。这不是性能问题，是正确性问题，
要单独开单：要么把上限提到能覆盖现状，要么按「同域 + 体积预算」而不是「张数」限流。

## 7　怎么复现

```powershell
# 六段（产品口径）
zig build bench -Dbench-file=C:\Windows\TEMP\pg_bing.html -Dbench-runs=1

# litehtml 内部三段（会重编 litehtml 77 个文件，约 90 秒）
zig build bench -Dlh-perf=true -Dbench-file=C:\Windows\TEMP\pg_bing.html -Dbench-runs=1

# 每次 import_css 打一行
$env:FUN_DBG_CSS='1'; zig build bench -Dbench-file=... -Dbench-runs=1

# 关图片
$env:FUN_NOIMG='1'; zig build bench -Dbench-file=... -Dbench-runs=1

# gumbo 单测（不入仓库的一次性探针）
C:\Windows\TEMP\probe_gumbo.exe C:\Windows\TEMP\pg_bing.html 3
```

诊断埋点位置（**临时**，只在该文件里加了 `LITEHTML_PERF_SCOPE` + `#include "perf.h"`）：

- `third_party/litehtml/src/el_link.cpp` → `pa: el_link`
- `third_party/litehtml/src/el_style.cpp` → `pa: el_style`
- `third_party/litehtml/src/html_tag.cpp` → `pa: html_tag::recursive`

## 8　这一轮学到的

1. **「请求多所以慢」是最容易骗人的解释**：用假 base URL 跑一遍（网络全短路），
   2.2 秒照样在，直接证伪。先把网络摘出去，再看代码。
2. **`std::vector<char> v(512*1024)` 不是零成本的「一块缓冲」**，它是 512 KB 的 memset。
   一个每页被调几十上百次的回调里，这种写法就是几十 MB 的无谓写。
3. **litehtml 自己的埋点比我们猜的准**：`-Dlh-perf=true` 一次就把范围从「2.7 秒」
   压到「`parse_attributes` 2.25 秒」，再一格就是 `el_link`。以后怀疑 litehtml 内部，
   先开这个开关，别再自己加 `std::chrono`。

---

## 9　快档复测（同日，`-Dfast` ReleaseFast，10 轮，commit `8ee278a`）

改完缓冲复用之后又在 ReleaseFast 档跑了一遍（`-Dfast -Dbench-runs=10`）：

| 页面 | 字节 | parse | layout | script | draw | 合计 |
|---|---|---|---|---|---|---|
| s | 2,948 | 11.9 | 1.2 | 42.0 | 0.9 | 56.1 |
| m | 11,524 | 30.7 | 6.2 | 62.5 | 1.1 | 100.6 |
| l | 42,089 | 87.8 | 18.6 | 112.1 | 1.4 | 220.0 |
| **file（必应）** | **104,587** | **789.5** | **5.3** | **48.6** | 0.6 | **844.1** |

**结论一：慢不是 debug 档的假象。** 必应页快档 844 ms，其中 789.5 ms（94%）仍是 `parse`。

**结论二：`parse` 是唯一没被编译优化救到的段。**

| 段 | debug | fast | 提速 |
|---|---|---|---|
| layout | 78.9 | 5.3 | **15×** |
| script | 447.2 | 48.6 | **9×** |
| **parse** | **1392.5** | **789.5** | **1.76×** |

layout / script 拿到 9–15 倍，parse 只有 1.76 倍 —— 说明它剩下这 789 ms 的成本**不随指令数下降**，
买的是分配次数、系统调用、回调次数。后续要往下压，只能继续减少「每次回调的固定开销」，
换优化档位没用。这也解释了为什么 §3 那 512 KB 清零只砍掉 2/3：它只是「每次回调的固定开销」里最大的一项，
不是全部。

**结论三：T18 不是「O3 把 litehtml 编坏了」。**
同一套代码在 ReleaseFast 下把 bench 跑完 5 页 × 10 轮，**零崩溃**；
而桌面窗口在「脚本跑完的第二次 `fun_doc_render`」崩 0xC0000005。
两者的差别只剩桌面特有的部分：swapchain、窗口消息回调、`main.zig` 的 `script_pending` 分支。
这条线索把 T18 的排查面从「整个引擎」缩到了一小块。
排查边界、四个差异维度与二选一方案见 `docs/T18-发布档崩溃-2026-12-22.md`。

> 口径提醒：本节 `runs=10 < 20`，按 `PERF-口径.md` §9 **只入档、不进对比表**。
> 上述数字用于看段间比例与相对提速，不作为对外基线。
