# T7 前置：JS 支持路线评估与整页重建实测

记录日期：2026-12-19
探针：`test/probe_t7c_rebuild.c`，构建入口 `zig build t7c`（Debug）／`zig build t7c -Drelease=true`（ReleaseSmall）
结论一句话：**「JS 改 DOM 就整页重建」不可行；但 litehtml 的树本身可变，走「改节点 + 重排」可行。**

---

## 1. 为什么要测这个

litehtml 对外只有 `document::createFromString` 一个入口。最初的判断是：
JS 一旦修改 DOM，就只能把整份 HTML 重新解析一遍、整棵树重建。

如果这个判断成立，那么「litehtml 当排版引擎 + QuickJS + 手写薄绑定」这条路（下称 A 方案）
能不能用，完全取决于**一次整页重建要多久**：

| 单次重建 p95 | 判定 |
|---|---|
| < 10 ms | 可接受，60fps 单帧预算 16.7 ms |
| < 50 ms | 只够低频交互（点击换页、展开折叠），不能做动画与连续输入 |
| > 50 ms | 不可接受，A 方案放弃 |

---

## 2. 测法

单进程、无窗口，纯 C 驱动（`zigfly/canvas.h` 的 C ABI），宿主回调只计数不做真实绘制。

- 计时源 `QueryPerformanceCounter`（频率 10 MHz）。
- 每个用例：同一份 HTML 反复 `create → render → draw → destroy` N 次，丢弃第 0 次（首次会分配内部池，不代表稳态），取 p50 / p95。
- 另外单独测「同一棵树反复 `render`」（只重排、不重新解析），作为参照。
- 视口固定 1280×800，排版宽度 1280。
- 页面由探针生成：带 `<style>` 表、header/nav、h1/h2、段落（含 b/i/code/a）、圆角卡片、blockquote、列表、6×4 表格、footer。块数线性放大，结构不重复塌陷。

三个尺寸：

| 用例 | 块数 | HTML | 排版后页高 | 末次 draw 回调 |
|---|---|---|---|---|
| S | 8 | 2.8 KB | 1152.5 px | text=440 fill=4 border=32 marker=8 |
| M | 60 | 11.5 KB | 5761.9 px | text=2609 fill=14 border=53 marker=60 |
| L | 240 | 41.9 KB | 21745.9 px | text=10205 fill=50 border=125 marker=240 |

四个计时段与适配层一一对应：

| 段 | 调用 | 内部做的事 |
|---|---|---|
| create | `zigfly_doc_create` | `createFromString`：gumbo 解析 + CSS 解析 + 建元素树 |
| render | `zigfly_doc_render` | `document::render`：样式计算 + 块/行盒排版 |
| draw | `zigfly_doc_draw` | 遍历树、逐节点回调宿主（不含 D3D11 提交） |
| destroy | `zigfly_doc_destroy` | 释放整棵树 |

---

## 3. 实测数字（单位 ms，p50 / p95）

### ReleaseSmall（`zig build t7c -Drelease=true`，接近出货形态）

| 用例 | create | render | draw | destroy | **合计** | 仅重排 render |
|---|---|---|---|---|---|---|
| S | **12.31 / 14.03** | 1.29 / 1.39 | 0.65 / 0.73 | 2.01 / 2.88 | **16.25 / 18.07** | 0.81 / 0.90 |
| M | **35.04 / 35.97** | 7.07 / 7.34 | 4.80 / 4.95 | 6.83 / 9.01 | **53.63 / 56.34** | 5.28 / 6.60 |
| L | **119.80 / 123.27** | 27.41 / 28.85 | 18.22 / 18.73 | 21.38 / 25.90 | **189.40 / 195.38** | 20.50 / 21.67 |

### Debug（`zig build t7c`，默认 `-O0`，最悲观）

| 用例 | create | render | draw | destroy | **合计** | 仅重排 render |
|---|---|---|---|---|---|---|
| S | 97.39 / 100.00 | 11.09 / 11.53 | 5.17 / 5.66 | 3.33 / 4.12 | 117.02 / 119.65 | 8.69 / 8.82 |
| M | 220.55 / 551.17 | 62.45 / 228.10 | 31.06 / 104.25 | 12.13 / 38.69 | 326.48 / 857.02 | 76.36 / 96.90 |
| L | 699.00 / 729.06 | 253.53 / 307.61 | 129.66 / 138.86 | 43.78 / 49.86 | 1129.38 / 1181.00 | 199.72 / 201.74 |

Debug → ReleaseSmall 的加速比：**7.2× / 6.1× / 6.0×**。Debug 的绝对值不能当结论引用，只用来确认量级。

---

## 4. 三个结论

### 4.1 整页重建不可行（A 方案原形态否决）

Release 下 2.8 KB 的小页就要 **16.25 ms**，已经吃满 16.7 ms 的单帧预算；
中等页面 **53.6 ms**（≈18 fps）；长页面 **189 ms**（≈5 fps）。
而且成本随 HTML 体积严格线性（合计 ≈4.5–5.8 ms/KB），没有靠优化翻盘的空间。

### 4.2 最贵的一段是解析建树，不是排版

`create` 占合计的 **63–76%**（S 75.7% / M 65.3% / L 63.3%），单独约 **2.9–4.4 ms/KB** 线性增长。
同一棵树的纯重排 `render` 只要 **0.81 / 5.28 / 20.50 ms**，便宜一个数量级。

**而 JS 改 DOM 时，解析器本来就没必要跑**——HTML 早已解析完。整页重建最贵的那 2/3，是白付的钱。

### 4.3 draw 的数被高估了

上表 `draw` 是**全页无裁剪**遍历（L 页 21746 px、10205 个文本节点）。真实管线按 800 px 视口裁剪，
只覆盖 3.7% 的高度，约 **0.7 ms**。这段不进「重建成本」的口径。

另外 `draw` 只反映 litehtml 的树遍历，不含 D3D11 提交；后者取决于图元数量而非页高，且 T6 脏区已解耦。

---

## 5. 关键发现：litehtml 的树是可变的

原本以为 litehtml 只进不出，实际它的 `element` 公开了完整的改树接口：

```
include/litehtml/element.h:115  virtual bool appendChild(const ptr& el);
include/litehtml/element.h:116  virtual bool removeChild(const ptr& el);
include/litehtml/element.h:129  virtual void set_attr(const char* name, const char* val);
include/litehtml/element.h:131  virtual const char* get_attr(const char* name, const char* def = nullptr) const;
include/litehtml/element.h:132  virtual void apply_stylesheet(const litehtml::css& stylesheet);

include/litehtml/document.h:165 pixel_t render(pixel_t max_width, render_type rt = render_all);
include/litehtml/document.h:169 pixel_t render_if_needed(pixel_t max_width, ...);
include/litehtml/document.h:304 std::shared_ptr<element> root();
```

`render_if_needed` 的注释写明它会跟踪「render 宽度、视口高度、样式、DOM、media、字体」是否变化，
没变直接返回上次结果；`document.h` 另有 `layout_generation()` 与 `layout_has_transforms()` 之类的失效判定。
也就是说 litehtml 内部**本来就有失效跟踪机制**，只是没被我们用到。

于是有第四条路（记作 **A′**）：不重建树，改节点后直接重新排版。成本落在
**0.81 / 5.28 / 20.50 ms** 这一档，而不是 16 / 54 / 189 ms。

---

## 6. 路线对比

| 路线 | 组成 | 得到什么 | 代价 |
|---|---|---|---|
| A（原） | litehtml + QuickJS + 薄绑定，DOM 写 → `createFromString` 整页重建 | 简单 JS | **实测否决**：16–189 ms，线性恶化 |
| **A′（推荐）** | litehtml + QuickJS + 薄绑定，DOM 写 → 改树 + `render` | DOM 语义真实（`textContent`/`setAttribute`/`appendChild` 落到真树），保住自研渲染与 litehtml 排版 | 需写绑定层（几百到两千行）；重排 0.8–20 ms，长页面仍超帧，需合并到空闲期 |
| B | libdom + libcss + QuickJS + **自写 layout** | 规范级可变 DOM | layout 从零写，等于换掉 litehtml，浏览器最难的 1/3 |
| C | Ultralight / Sciter | 全都有 | 放弃自研渲染，授权受限 |

A′ 相对 A 的实质差别：**解析器退出热路径，layout 继续白用 litehtml 的，DOM 语义不降级。**

---

## 7. 尚未验证（T7-D 要验的事）

数字只证明了「重排便宜」，**没证明「改完树重排结果是对的」**。litehtml 有失效跟踪不等于改树一定生效，
必须用像素对账让程序自证。T7-D 探针要覆盖：

1. 改一个文本节点（`el_text` 内容）→ 重排 → 像素真的变
2. 改一个 `style` 属性 → 重排 → 样式真的生效
3. `appendChild` 新节点 → 重排 → 新节点真的被排版进来、页高增加
4. `removeChild` → 重排 → 页高减少、无残留
5. 四种改动各自的单次重排耗时

只有这五条过了，A′ 才从「看起来可行」变成「地基已立」。

---

## 8. 口径与局限（别拿这些数当基准跑分）

- 只测了 ReleaseSmall，**没测 ReleaseFast**，理论上还有 1.3–2× 空间，但改不了量级结论。
- `text_width` 用「码点 × 8 px」估算，不是 DirectWrite 实测；真实字体层有字形宽度缓存，单次成本同阶，但绝对值会偏。
- `draw` 只计 litehtml 遍历，不含 D3D11 提交与 T6 脏区合并。
- 页面是探针生成的合成页（结构完整但语义简单），真实站点会有更深的嵌套、更多图片与表格，成本只会更高。
- 一次测量、单机、单次会话；跨机器不要横向比较绝对值，只比同机内部的相对关系。
