# T7-J　已有资产盘点与 DOM 落地路线

日期：2026-12-19
状态：**已落地中**（2026-12-20 更新）。本文的路线已执行到 C17：WPT `dom/nodes` 64.62%（2,374 条 / 1,534 过），React 18.2 与 Vue 3.5 双哨兵全绿。进度以 `docs/TODO.md` §T7-E 为准。
一句话：**排版、绘制、字体、图片解码、JS 引擎全都在仓库里了；要自己写的只有一个 DOM 绑定层，加四处接线。**

---

## 1. 已有资产（不用造，只要接）

| 组件 | 位置 | 状态 | 谁提供 |
|---|---|---|---|
| HTML/CSS 解析 + 布局 | `third_party/litehtml`（BSD-3，646872a4） | 已进主构建，`zig build check` 覆盖 | litehtml |
| 节点几何 | `element::get_placement()` → `position{x,y,width,height}`（`types.h:142`） | **已导出**：`fun_node_placement`（T7-E） | litehtml |
| 计算样式 | `element::css()` → `const css_properties&`（`element.h:64`） | **已导出**：`fun_node_computed_style` | litehtml |
| 程序化建节点 | `document::create_element(tag, attrs)`（`document.h:303`） | **已接**：宿主回调 `create_element` + `fun_node_append_child_html` / `fun_node_set_html` | litehtml |
| **元素树本身就是 DOM 形状** | `element::parent()`（`element.h:98`）、`element::children()`（`element.h:105`）、`el_text` 为 `element` 子类且持有完整 `m_text`（`el_text.h:10`） | 现成 | litehtml |
| 命中测试 | `document::get_over_element()`（`document.h:312`） | **已导出**：`fun_doc_hit_test`；子文档命中走 `Frames.hitTest`（T7-F-B 已做，接入未做） | litehtml |
| 属性读写 | `get_attr` / `set_attr`（`element.h:129/131`） | **已进 ABI** | 我们（T1/T7-D） |
| JS 引擎 | `third_party/quickjs`（`zig-quickjs-ng` 绑定包已于 2026-12-20 剔除，改 `translate-c` 自绑） | 已进 `build.zig`（T7-E-0） | QuickJS-ng |
| 字体度量 | DirectWrite（T2，11/11 断言） | 完成 | 我们 |
| 绘制与脏区 | D3D11 + DrawList + damage（T3/T4/T6） | 完成 | 我们 |
| 图片解码 | 内存解码（T16：`imgdec.zig` + stb，弃 WIC 内存流） | 完成，**已接进页面绘制**（`src/page/images.zig` LRU 纹理槽 + 宿主 `load_image`/`get_image_size`/`draw_image` 三回调） | 我们 |
| 网络 | `src/net/`（`http.zig` WinHTTP + `encoding.zig` 字符集 + `url_join.zig` + `css.zig`） | **主文档抓取已完成**（T13，`zig build net` 7/7）；JS 侧 `fetch`/`XHR` 仍未做 | 我们 + MyZig |
| 窗口/地址栏 | `src/platform/win32_window.zig` + `src/page/nav.zig` / `address.zig` | **已移植**（T7-B 真窗口 / T7-C 上屏 / T12 地址栏真输入）；滚动仍未做 | 我们 |
| 探针骨架 | `test/probe_site.c` + `zig build t7site` | 完成 | 我们 |
| C ABI | `include/fun/canvas.h`（`fun_host` **27 个宿主回调** + **41 个 `fun_*` 符号**） | 完成，跑通 | 我们 |

---

## 2. 要自己写的（全部清单）

| 缺项 | 量 | 工时 |
|---|---|---|
| `build.zig` 挂 quickjs | 一段构建代码 | 0.5 天 |
| `src/js/bridge.zig`：JS 对象 ↔ litehtml 树（**核心工作量**） | 一个模块 | 2 周（含对账） |

> **更正（2026-12-19 核实）**：**不需要影子树**。litehtml 的元素树就是 DOM 形状：`element` 有 `parent()` / `children()`，
> 文本节点是 `el_text`（`element` 子类），`m_text` 存完整字符串，断行只发生在 render item 层，不改元素树。
> 所以 `textContent` 天然成立，`appendChild`/`insertBefore` 可以直接改这棵树。
> 前面口头说的「影子树要吞一周」作废，bridge 的工作量因此下调。
| `canvas.h` 补 3 个导出：`node_rect` / `node_style` / `node_create` | 3 个 C 函数 | 2 天 |
| 几何读数缓存（按 `layout_generation` 校验） | 1 个模块 | 1 天 |
| 精简 testharness（在 QuickJS 里跑 WPT 的 `test()`/`assert_*`） | 1 个模块 | 0.5 周 |
| 事件派发 + 冒泡 + 默认行为 | 1 层 | 1 周 |
| 网络接入（fetch/XHR 最小面） | 1 层 | 1 周 |
| 窗口 + 滚动 + 地址栏 + 历史 | 接 MyZig | 2 天 |
| ~~图片接进宿主~~ **已完成（T16-C，2026-12-20）**：三回调全接上，`src/page/images.zig` 做 LRU 纹理槽 | 2 个回调 | 0.5–1 天 |

**落实状态（2026-12-20 复核）**：上表九行里，**已落地 7 行**——挂 quickjs（T7-E-0）、`bridge.zig`（T7-E，
WPT `dom/nodes` 64.62%）、`canvas.h` 的三个导出（现名 `fun_node_placement` / `fun_node_computed_style` /
`fun_node_append_child_html`）、几何读数缓存（`layout_generation`）、精简 testharness（`test/wpt_harness.js`）、
事件派发（T7-E，`probe_t7e_event`）、窗口+地址栏+历史（T7-B/T7-C/T12）。**仍缺 2 行**：JS 侧
`fetch`/`XMLHttpRequest`（`src/net/` 目前只服务主文档抓取与 CSS/图片，没接进 JS 全局）、以及滚动
（`page.zig` 有滚动位置，但 wheel 事件与滚动条还没接）。

---

## 3. 规范面的实测数据（决定"补到什么程度"）

工具与数据（本机实测，2026-12-19）：

- **MDN browser-compat-data 8.1.14**：`data.json` 20.3 MB
  - API 接口 **1,147 个**，文档化条目 **10,626 条**
  - 选定的 60 个 DOM 核心接口：命中 60/60，共 **2,065 条**
  - 最大的三个：`Element` 244 成员/319 条、`Document` 158/203、`Window` 147/181
- **WPT 稀疏检出**（`dom/` + `html/dom/`）：1,418 文件，**1,271 个测试页面**
  - `test()` 用例 **2,733 个**，`assert_*` 调用 **9,284 次**，35 种断言
  - 最多的三种：`assert_equals` 5,571、`assert_true` 1,191、`assert_array_equals` 784

### 断言按目录分布（决定优先级）

| 组 | 目录 | 断言 | 对站点的意义 | 优先级 |
|---|---|---|---|---|
| G1 | `dom/nodes` | **3,356** | createElement / appendChild / 属性 / 文本 / 克隆 | **P0** |
| G2 | `dom/events` | 706 | 点击、冒泡、事件委托 | **P0** |
| G2 | `dom/collections` + `dom/traversal` | 442 | 活集合、`querySelectorAll` | **P0** |
| G3 | `html/dom/documents` | 826 | `document.*` 级操作 | P1 |
| G4 | `dom/ranges` | 956 | 富文本编辑器专用 | **P2 后置** |
| — | `html/dom/elements` / `partial-updates` / `render-blocking` | 560 | 边角 | P2 |

**结论：目标不是 6,805 条全过，是 G1+G2 = 4,504 条过 90%。**

### 一个必须补的空白

这批 WPT 数据里 **BOM 一条都没有**。`setTimeout` / `Promise` 微任务 / `location` / `history` / `navigator` 在 `html/webappapis/` 等目录，需另拉。

其中 `navigator.userAgent` 优先级高于很多断言——**站点靠它判断浏览器身份**，写错会直接给降级页或"版本过低"提示。

---

## 4. 哨兵：用哪个框架当验收

| 包 | 当前最新 | 三个实测站用的 |
|---|---|---|
| react / react-dom | 19.3.1 | 淘宝 **18.2.0**、知乎 **17.0.2** |
| vue | 3.5.48 | B 站未检出（自家 jinkela） |

**选 React 18.2 当主哨兵**：部署量最大，真站在用，DOM 面典型；React 19 的 DOM 面与 18 基本同套，先不管。
**Vue 3.5 当第二哨兵**：它会用 `Proxy` 和 `nextTick`（微任务时序），能压出别的问题。
两个都跑通，DOM + 微任务时序这块基本成立。

---

## 5. 三个非 DOM 门禁（补 DOM 解决不了）

今天 7 站实测（PC 端）的结论：

| 站点 | 卡点 | 补 DOM 能否解决 |
|---|---|---|
| B 站、淘宝 | 内容靠 JS 在客户端拼 | **能**，C 档 → B 档 |
| 微博 | 「Sina Visitor System」设备指纹门禁（9.4 KB，0 字） | 不能，需真浏览器指纹 |
| 知乎 | 302 到 `/signin` | 不能，需登录态 |
| 网易 | CSS 在 `static.ws.126.net` 被 openresty **403**（UA+Referer+Sec-Fetch 全带、curl/WinHTTP 三种栈均被拒） | 不能，需换 TLS 指纹 |

**因此产品口径必须写准**：能跑通"静态 / 服务端渲染 / 轻交互站点，以及 JS 渲染型 SPA 的骨架"；不能宣称"绝大多数网站"。

---

## 6. 排期（4 周口径）

| 周 | 目标 | 验收线 |
|---|---|---|
| W1 | build.zig 挂 quickjs + bridge 骨架 + 5 个 API | `getElementById('a').textContent='hi'` 真改到页面 |
| W2 | G1 主面（建树/属性/文本/克隆）+ 几何导出 | React 18 `createRoot().render()` 出内容 |
| W3 | G2（事件/集合/查询）+ 微任务时序 + harness | 一个 `useState` 计数器点击 +1；WPT 子集跑出通过率 |
| W4 | 真站压测（B 站/淘宝/知乎）+ 修崩溃 | 三站里至少一站出主体内容 |

其余接线（窗口 2 天、图片 1 天、网络 1 周、地址栏 2 天）可在 W2–W4 穿插。

---

## 7. 口径局限

1. BCD / WPT 是**规范面**，不等于站点实际使用面；站点还会用大量非标准写法。
2. 断言通过率 ≠ 站点可用率。真实可用的判据是第 5 节的站点矩阵。
3. litehtml 的计算样式只覆盖它支持的属性（CSS 2.1 + 部分 CSS3）。`getComputedStyle` 对不支持属性只能返回空串，用到 `transform` / `animation` / `aspect-ratio` 的库会降级或报错。
4. `get_placement()` 读的是**上一次排版**的结果。JS 期望"写完立刻读"，必须做布局代次缓存（复用 `fun_doc_layout_generation`），否则每次读都触发 6 ms 重排。
5. 上表工时为估算，未含调试长尾；W1 是硬闸门，跑不通说明卡点比 DOM 更靠底层。

---

## 8. 怎么复现本次测量

```powershell
# BCD
curl -s https://registry.npmjs.org/@mdn/browser-compat-data/latest   # 取 tarball
tar -xzf bcd.tgz   # 得 package/data.json（20.3 MB）

# WPT 稀疏检出（不拉全仓库）
git clone --depth 1 --filter=blob:none --sparse https://github.com/web-platform-tests/wpt.git
cd wpt; git sparse-checkout set dom html/dom
```

统计口径：`assert_*` 用正则 `\bassert_[a-z_]+` 计次，`test()` 用 `\btest\s*\(` 计次。
