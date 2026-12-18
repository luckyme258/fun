# T7-D　可变树验证（改节点 + 重排）

记录日期：2026-12-19
探针：`test/probe_t7d_mutate.c`，入口 `zig build t7d`（加 `-Drelease=true` 看出货形态）
接口：`include/zigfly/canvas.h` 新增的 `zigfly_node*` 一组（T7-D 落地）
**结论：改树 + 重排 成立，且没有改动 litehtml 上游一行代码。**

---

## 1. 要回答什么

`docs/T7-JS支持路线评估.md` 已经否决了「整页重建」（16–189 ms），并确认同一棵树纯重排只要
0.81 / 5.28 / 20.50 ms。但那条结论只说明**重排便宜**，没说明**改完树重排认不认**。

于是本工单要证死四件事：

1. 改文本节点 → 重排后文字真的变
2. 改 `style` 属性 → 重排后样式真的生效，且不动别的
3. `appendChild` → 新节点真的被排版进来、页高增加
4. `removeChild` / 清空 → 页高减少、被删文字彻底退出绘制

---

## 2. 用的是哪几个 API（全部公开，无补丁）

最初担心「文本节点没有公开 setter，必须给上游打补丁」。实际翻到的公开入口足够用：

| 需求 | 公开 API | 说明 |
|---|---|---|
| 改子树内容（≈ innerHTML / textContent） | `document::append_children_from_string(parent, html, replace)` | 内部 gumbo 解析片段 → 应用 master/文档/user 三层样式 → `parse_attributes` → `compute_styles` → `rebuild_render_tree` |
| 改属性（`setAttribute`） | `element::set_attr` + `parse_attributes` + `compute_styles(true)` + `document::invalidate_layout_cache` | `set_attr` 自己**不重算样式、不 invalidate**，后三步必须手动补 |
| 找节点 | `document::root()` + `element::children()` + `get_tagName()` | 探针里做成「第 N 个某标签」 |
| 读属性 | `element::get_attr(name, def)` | |
| 统计 | `document::layout_generation()` | 用来证伪「测到的是缓存」 |

`rebuild_render_tree()` 本身是 private，但 `append_children_from_string` 内部已经调用了它，
所以不需要动可见性。**上游零改动**，`third_party/litehtml/SOURCE.txt` 无需追加补丁记录。

新增的 C ABI（`include/zigfly/canvas.h`）：

```c
zigfly_node zigfly_doc_root(void* doc);
zigfly_node zigfly_node_find(void* doc, zigfly_node node, const char* tag, int32_t index);
int32_t     zigfly_node_child_count(void* doc, zigfly_node node);
int32_t     zigfly_node_get_attr(void* doc, zigfly_node node, const char* name, char* out, int32_t cap);
int32_t     zigfly_node_set_attr(void* doc, zigfly_node node, const char* name, const char* value);
int32_t     zigfly_node_set_html(void* doc, zigfly_node node, const char* html, int32_t replace);
uint64_t    zigfly_doc_layout_generation(void* doc);
```

句柄是 `element*` 裸值，**文档销毁后立即失效**——这一点写在头文件注释里，将来接 JS 时要靠
文档级生命周期管理兜住（JS 手里持有的节点引用在文档销毁后必须变 null，不能悬空）。

---

## 3. 小页面：四组用例（120.8 px 高、22 条绘制指令）

ReleaseSmall，视口 800×600。

| 用例 | 改树 | 重排 + 绘制 | 页高 | 结果 |
|---|---|---|---|---|
| ① 改文本 | 0.138 ms | 0.097 ms | 120.8 → 120.8 | 文本指令 22→29 条，差异包围盒 y 8..59 |
| ② 改 style 背景色 | 0.055 ms | 0.066 ms | 120.8 → 120.8 | 只改 1 条 fill，**text 一条没动** |
| ③ 追加 2 个段落 | 0.225 ms | 0.105 ms | 120.8 → 180.0 | text 29→43，新文字出现，原文字仍在 |
| ④ 清空容器 | 0.080 ms | 0.056 ms | 180.0 → 91.2 | 子节点 3→0，被删文字一条不剩 |

30 项断言全 PASS（`generation` 每次都自增，排除缓存命中）。

---

## 4. 大页面：真实体量（6.4 KB / 4290 px 高 / 1696 条指令）

这一节才是决策依据。ReleaseSmall，视口 800×600，分段计时：

| 动作 | 改树 | 重排 | 全页绘制 | **视口裁剪绘制** | 真实管线合计 |
|---|---|---|---|---|---|
| 基线（不改） | — | 3.06 | 2.80 | 0.57 | — |
| (a) 改一个文本节点 | **6.55** | 4.07 | 6.48 | 0.75 | **≈ 11.4 ms** |
| (b) 追加两个段落 | **5.96** | 5.30 | 3.11 | 0.66 | **≈ 11.9 ms** |
| (c) 改一个 style 属性 | **0.13** | 4.20 | 2.70 | 0.55 | **≈ 4.9 ms** |
| 对照：整份 HTML 整页重建 | 19.18（仅 create） | — | — | — | **≈ 24 ms** |

注：全页绘制抖动较大（2.7–6.5 ms 跨轮次），视口裁剪绘制稳定在 0.55–0.75 ms。长页面别用全页绘制那个数。

### 4.1 关键发现：结构性改动的钱花在重建渲染树，不是排版

- 改属性：`set_attr + compute_styles` 只要 **0.13 ms**——不动树结构，不重建渲染树。
- 改文本 / 追加：**5.96–6.55 ms**，几乎全在 `append_children_from_string` 内部的
  `rebuild_render_tree()`——它是 **O(整份文档节点数)** 的，分配一棵新的 `render_item` 树。
  跟「只改了一个段落」的直觉不符，但这就是 litehtml 的架构事实。
- 重排本身（整棵树 layout）稳定在 **4–5.9 ms**，与改什么无关。

所以：**结构性改动 ≈ 6 ms 固定税（渲染树重建）+ 5 ms 排版；属性改动只有 5 ms 排版。**

### 4.2 相对整页重建的收益

整页重建 ≈ 24 ms（create 19.2 + 重排 + 绘制）。
改树 + 重排 = 5（属性）～ 12 ms（结构），**省 2–4.6×**。这个收益是真的，但**不是数量级**。

---

## 5. 工程约束（接 JS 前必须写进设计）

1. **同一帧内的多次 DOM 改动必须合并成一次 render。**
   一次改动 5–12 ms，10 次改动串起来就是 50–120 ms。
   绑定层要攒一个 dirty 集合，在帧末统一 `render` 一次（等价于 rAF 语义）。
2. **绘制必须按视口裁剪。** 全页绘制 2.7–6.5 ms vs 视口绘制 0.55–0.75 ms，差 5–9×。
   T6 的脏区正是为此存在，T7-B 接窗口时要确保 clip 一路传下去。
3. **长页面要做节流。** 6.4 KB 就 11 ms；>50 KB 的页面结构性改动会到 30–50 ms，
   输入框实时回显这类高频场景必须限流（否则打字会一顿一顿）。
4. **属性改动优先于结构改动。** `textContent` 若能走「改单一文本节点」而不是
   「清空 + 重建子树」，可以省掉那 6 ms 的渲染树重建。这需要给 `el_text` 一个直通路径
   （目前没有公开 setter，只能靠 `append_children_from_string` 走全量重建）。
   这是**下一步值得啃的优化点**，不是必须。

---

## 6. 对账方法与它的边界

本探针比的是**绘制指令流**：每条 text/fill/border/marker 的精确矩形 + 内容哈希，
含前缀/后缀相同条数、差异包围盒、按类型的条数变化。

- 为什么不是像素：像素级要接 T3 离屏 + T4 光栅器，属于 T7-B/T7-C 的活；
  本层要回答的是「布局与树认不认改动」，指令级已经能证死，而且坐标是精确浮点值，不是估算。
- 这一点必须写明，避免以后有人把「指令对账通过」误当「像素对账通过」。

### 踩到的两个坑（下一版别再犯）

1. **「前缀指令相同」这个判据对追加/删除天然不成立。**
   body 的背景填充覆盖整个页高，页高一变，第 0 条指令必变，前缀相同条数恒为 0。
   改成「按内容子串查找」才判得对。
2. **一段文字会被拆成多条 text 指令**（按空白/断行切）。
   所以不能用「整串哈希查找」，必须存截断文本做子串匹配。

---

## 7. 结论

- A′（改树 + 重排）**成立**，比整页重建省 2–4.6×，且不碰解析器。
- 单次改动的真实成本：属性 5 ms、结构 12 ms（6.4 KB 页面）。
- 拿到这个能力的代价极小：7 个 C ABI 函数 + 一套「找节点」的遍历，上游零改动。
- 剩下的不是可行性问题，是**调度问题**：合并改动、按视口画、高频场景限流。

---

## 8. 口径

- 单机、ReleaseSmall、800×600 视口、合成页面；绝对值别跨机器横向比较。
- `text_width` 是「码点 × 8 px」，真实 DirectWrite 有字形缓存，绝对值会偏，量级不会。
- 全页绘制抖动大，只用视口裁剪绘制那一列。
- 没测 ReleaseFast（`-Drelease` 固定落 ReleaseSmall，见 T9）。
