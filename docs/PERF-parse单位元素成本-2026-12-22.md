# parse 的单位元素成本（T21）

> 2026-12-22 深夜。起点：离线档下 `l` 页（42 KB / 1224 元素）parse 81.8 ms，比 104 KB 的必应页（26.7 ms）还贵 3 倍。
>
> 本文只记**已经量出来的数**，没量的一律写「待验」。

---

## 1　先关掉 T21-B：`shapes` 不是脏计数，它是「视口内」的量

T21-B 的原始怀疑是：s / m / l / script 四页 `shapes` **精确相等都是 413**，物理上不该发生，疑似计数器没按页重置。

**证伪。** `Page.draw` 返回的是 `self.host.list.shapeCount() - before`，而这个差值只在传进去的 `clip` 矩形内产生：

```zig
// src/page/page.zig:302-320
pub fn draw(self: *Page, clip: zf.fun_rect) usize {
    const before = self.host.list.shapeCount();
    ...
    zf.fun_doc_draw(self.doc, 0, self.content_top - self.scroll_y, &clip);   // 按 clip 裁剪
    ...
    return self.host.list.shapeCount() - before;
}
```

`shapes` 量的就是「960×600 视口里画一次」的图元数，**跟页面多长无关**。

决定性证据（`zig-out/bench.json`，`-Dfast`，3 轮）：

| 页面 | 字节 | **页面总高（px）** | shapes |
|---|---|---|---|
| s | 2,948 | 690 | 413 |
| m | 11,524 | 2,726 | 413 |
| l | 42,089 | **10,019** | 413 |
| script | 4,438 | 1,034 | 413 |

**页面总高差 14.5 倍，shapes 一模一样。** 因为 `test/fixtures.zig` 的 `buildPage` 是同一个模板循环出来的（`while (b.written().len < target)`），四页前 600 px 的内容逐字节相同 —— 413 相等是**定义正确的表现**，不是计数器坏。

**顺带作废一个用法**：`shapes` 对性能归因没有价值，它恒等于视口容量。要衡量页面规模，看 `height`；要衡量树规模，看下面的元素数 / 节点数。

（另注：`docs/PERF-口径.md` §4 写过「三种规模的页面指令数都锁在 93 条」，现在是 413。机制一致，数值不同 —— 多半是绘制粒度或夹具改过。不影响本节结论，但这两个数不该混用。）

---

## 2　真实的元素数（第一次数出来，不是除出来的）

来源：`zig build bench-res` → `zig-out/bench_res.json`，字段 `elements` = `fun_dbg_create_element_count()`（`g_calls_create_element`，**无条件累加**，不需要 `-Dalloc-perf`）；`nodes` = `fun_dbg_style_stats` 给的树节点数。

`debug` 档，19 轮：

| 页面 | 字节 | **元素** | **节点** | 样式对象 | 样式内存 |
|---|---|---|---|---|---|
| s | 2,948 | **81** | 585 | 150 | 0.65 MB |
| m | 11,524 | **331** | 2,624 | 630 | 2.7 MB |
| l | 42,089 | **1,224** | **9,825** | **2,340** | **10.2 MB** |
| script | 4,438 | **124** | 918 | 231 | 1.0 MB |

三个立刻要注意的点：

1. **`l` 页 1224 个元素，不是 413，也不是任何从总时间除出来的数。** 之前 `745 ÷ 94` 那种算法给出的「每元素成本」从来没存在过（见 `PERF-网络混入parse-2026-12-22.md` §5）。
2. **节点数是元素数的 8 倍**（9825 / 1224 = 8.03）。夹具每块是 `div > span + 文本 + b + i + a`，文本节点占大头。所以「树规模」应该看 nodes，不是 elements。
3. **样式对象 2340 个 = 元素的 1.91 倍**，说明每个元素的样式对象并非一一对应，存在中间态 / 继承链。

---

## 3　单位元素成本：parse 是严格线性的

用 `bench`（`-Dfast` 离线）的 parse 段 ÷ 上表的真实元素数：

| 页面 | parse（ms） | 元素 | μs/元素 |
|---|---|---|---|
| s | 11.2 | 81 | 138 |
| m | 23.6 | 331 | 71 |
| l | 81.8 | 1,224 | **67** |

`s` 页明显偏高是固定开销被 81 个元素摊不开。拿 `m`、`l` 两点做线性拟合：

```
斜率 = (81.8 − 23.6) / (1224 − 331) = 58.2 / 893 = 0.0652 ms/元素
截距 = 23.6 − 331 × 0.0652 = 2.0 ms
→ parse ≈ 2.0 ms + 0.0652 ms × 元素数
```

代回 `l` 页：`2.0 + 1224 × 0.0652 = 79.8 ms`，实测 81.8 ms，**误差 2.4%**。

**结论一：parse 没有超线性爆炸，就是「每个元素 65 μs」贵。** 之前担心的「大页面越滚越慢」在 parse 段不成立（`l` 页 120 ms 的 script 段才是内存压力，那是另一笔账，见 §4-B of 口径）。

**结论二：跟 Chrome 差一个数量级。** Chrome 量级约 5 μs/元素，我们 65 μs，**13 倍**。

---

## 4　结构体尺寸（第一个怀疑对象，但先别定罪）

`zig-out/bench_res.json`：

```
sizeof(css_properties) = 4360 B      # 4.26 KB
sizeof(element)        = 192 B
```

校验：`2340 对象 × 4360 B = 10.2 MB`，与 `style_bytes = 10,204,400` **分毫不差** —— 样式内存全是这个结构体。

**但 4.26 KB 的 memset 只有 200 ns 量级**（按 20 GB/s 估），而要解释 65 μs/元素需要 300 倍于它。所以：

> **memset 不可能是主因。** 真正要看的是「构造/初始化这个结构体要跑多少代码」和「每个元素要跑几遍选择器匹配」。

这一条**必须先量再改**，不许直接下手改 `css_properties` 布局 —— 那 4360 B 是 litehtml 的上游结构，动它等于改 vendored 库。

---

## 5　`parse:` 实测：l 页 90 ms 的拆解

**先说一个必须记住的前提：`-Dlh-perf=true` 会让程序变慢。** 每个 `LITEHTML_PERF_SCOPE` 都是一个对象构造 + 析构 + 一次 `unordered_map` 查找累加。实测代价：

| l 页 parse | 值 | 说明 |
|---|---|---|
| 无埋点（`-Dlh-perf=false`） | **81.8 ms** | 这是口径基线 |
| 有埋点（`-Dlh-perf=true`） | **90.3 ms** | 含约 +8.5 ms（约 10%）埋点开销 |

**所以 perf 档的绝对数字不能当性能基线用，只能看相对比例。**

### 5-1　顶层三段（并列，可以加总）

`document::createFromString` 里只埋了三段并列的 scope（`document.cpp:178/200/213`）：

| 阶段 | l 页 | s 页 | 占 l 页 parse |
|---|---|---|---|
| `parse: document::parse_html`（gumbo 解析） | **5 ms** | 0 ms | 6% |
| `parse: document::create_node`（建 1224 个 litehtml 元素） | **15 ms** | 1 ms | 17% |
| `parse: document::finalize_from_external_root`（收尾） | **66 ms** | 11 ms | **73%** |
| 三段合计 | 86 ms | 12 ms | |
| 实测 `ph.parse` | **90.3 ms** | 11.2 ms | |
| **未埋点差额**（`gumbo_destroy_output` + `document` 构造） | **~4 ms** | ~0 | 4% |

**两页都对得上，perf 埋点可信。** 剩下的 4 ms 在 `createFromString` 里唯一没埋点的两处：第 173 行 `make_shared<document>` 和第 210 行 `gumbo_destroy_output`。

**第一个结论：建元素只占 17%，钱在收尾（73%）。** 之前「每元素 65 μs 都花在建元素上」的假设**被推翻一半**。

### 5-2　finalize 的 66 ms 内部（子阶段，嵌套，不能与上面加总）

`finalize_from_external_root` 内部又埋了一批子 scope：

| 子阶段 | l 页 | s 页 | 占 l 页 finalize |
|---|---|---|---|
| `parse: rebuild_render_tree` | **29 ms** | 2 ms | **44%** |
| `parse: compute_styles`（选择器匹配 + 算样式） | **23 ms** | 2 ms | 35% |
| `parse: apply_parsed_styles` | 5 ms | 0 | 8% |
| `parse: apply_master_stylesheet` | 3 ms | 0 | 5% |
| `parse: parse_master_styles` | 3 ms | **5 ms** | 5% |
| `pa: html_tag::recursive` | 2 ms | 0 | 3% |
| `share_styles` / `sort_selectors` / `update_media_lists` / `collect_selection_styles` / `apply_user_styles` / `parse_attributes` / `parse_linked_styles` / `resolve_generated_quotes` / `parse_quirks_css` | 全 0 ms | 0 | 0% |
| 合计 | 65 ms | 11 ms | ✓ 与父 scope 吻合 |

**第二个结论：`rebuild_render_tree`（29 ms）比选择器匹配（23 ms）还贵，是 l 页 parse 的最大单项。**

**第三个结论（s 页专属）：`parse_master_styles` 5 ms 是每页固定成本。** s 页 finalize 才 11 ms，其中 5 ms 是它 —— 45% 花在解析 litehtml 内置默认样式表上。这跟页面大小无关，每页都付。

### 5-3　`rebuild_render_tree` 是怎么花的

`document.cpp:2758`：

```cpp
void document::rebuild_render_tree()
{
    invalidate_layout_cache();
    // 保存 scroll_view（首次为空，递归但无操作）
    m_root_render.reset();
    m_root->clear_renders();                                  // 递归清空 render 指针
    m_root_render = m_root->create_render_item(nullptr);      // ← 递归为 1224 个元素 new render_item
    fix_tables_layout();                                      // ← 遍历 table
    m_root_render = m_root_render->init();                    // ← 递归 init
}
```

首次 parse 时 `m_root_render` 为空、`scroll_views` 为空，所以 `reset` / `save` / `restore` 都是空操作。**29 ms 只能落在后面三行。**

`29 ms / 1224 元素 = 23.7 μs/元素` 用于建一棵 render 树 —— 正常实现应在 1–2 μs 量级，差一个数量级。

**待验（下一步，已加埋点）**：把 `create_render_item` / `fix_tables_layout` / `init` 拆成三段（`pa: create_render_item`、`pa: fix_tables_layout`、`pa: render_init`），定位到具体哪一步。数字见本文 §8。

---

## 6　怎么确认 perf 输出对应哪一页（踩过的坑）

`perf::print_all()` **不打印页名**，只打计数器，20 组输出（4 页 × 5 轮）靠位置猜极易搞错。

**本节的坑**：按 `run{page}` 的顺序去找 `l` 页，结果拿到的是 **s 页**的第 3 轮，得出「l 页 finalize 只有 10 ms、与 ph.parse 90 ms 差 79 ms」的错误结论。

**实际顺序是 `page{run}`** —— 页面在外层。所以：

| 组序号 | 页面 |
|---|---|
| 0–4 | s（5 轮） |
| 5–9 | m |
| 10–14 | **l** |
| 15–19 | script |

**可靠的判页办法**：看两个纯计数（不含时间，不受埋点影响）：

```
layout: line boxes: N
layout: block layouts: N
```

| 页面 | line boxes | block layouts |
|---|---|---|
| s | 25 | 13 |
| l | **364** | **157** |
| script | 78 | 38 |

**下次先认这两个数，再读数。** 这是「段落名要能被代码位置验证」的同类纪律：**输出的归属也要能被一个不随时间漂移的量验证**。

---

## 7　记账纪律（沿用 §9，这次补三条）

1. **元素数必须来自 `bench_res` 的 `elements` 字段**，不许再用「总时间 ÷ 调用次数」。
2. **`shapes` 不是元素数、不是页面规模，是视口内图元数。** 报它必须带视口尺寸。
3. **`-Dlh-perf=true` 的数字不是基线。** 报 perf 拆解时必须同时报「关闭埋点时的同一段耗时」，并说明埋点开销（当前约 10%）。

---

## 附：复现命令

```powershell
# 元素数 / 节点数 / 结构体尺寸（不需要 alloc-perf）
zig build bench-res
type zig-out\bench_res.json

# 六段耗时（离线，报 parse 用这个）
zig build bench -Dfast -Dbench-offline=true -Dbench-runs=5

# litehtml 内部 parse 阶段拆解（注意：有约 10% 埋点开销）
zig build bench -Dfast -Dlh-perf=true -Dbench-offline=true -Dbench-runs=5
```
