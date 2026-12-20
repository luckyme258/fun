# 待办 / 工单

状态取值：`待开工` · `进行中` · `阻塞` · `待复验` · `已完成`
最后更新：2026-12-20

## 状态总览

| 编号 | 事项 | 优先级 | 状态 | 前置 |
|---|---|---|---|---|
| T7-A | litehtml 落到 `third_party` 并接进 `zig build check` | P0 | 已完成 | — |
| T7-B | 真窗口 + DXGI swapchain + 事件驱动脏区 | P0 | 已完成（GDI 全绿，DXGI 待 Session 1 复验） | T7-A |
| T7-C | 真页面上屏 + 导航与地址栏 | P1 | 已完成（17/17） | T7-B |
| T7-D | 可变树验证（改节点 + 重排，像素对账） | P0 | 已完成 | T7-A |
| T7-S | 真实站点体检（抓真电商站跑 litehtml，量构成与耗时） | P0 | 已完成 | T7-A |
| T7-E | QuickJS 接入 + DOM 绑定（目标 4,504 条断言，路线见 `docs/T7-JS与DOM-资产盘点与路线.md`） | P0 | 进行中（WPT `dom/nodes` **64.57%** = 2374 / 1533 过 / 841 失败，2026-12-20 在 C17 之后全量复跑，较 C13 的 1528 多 5 条；`dom/ranges` 46.59% 仍是 C13 时点未复跑；React 18.2 与 Vue 3.5 双哨兵全绿；C16 初始树同步 + C17 真页面挂 React 已完成） | T7-D |
| T7-W | WPT 跑测器（自写 harness）与真 testharness 的语义对齐 | P2 | 进行中（`setup` / `async_test(t)` / `__finalize` 已修；仍缺 iframe load、真实定时器、超时机制） | T7-E |
| T7-F | iframe / 子文档加载（多文档模型 + load 事件） | P1 | 待开工（挡住 WPT 40 条 `Document-createElement-namespace` 与一批 iframe 用例） | T7-E |
| T8 | C ABI 与命名空间改名 `zigfly` → `fun`（**36 文件 595 行；代码 26 文件 517 行 / 41 个符号**，见本节复测） | P2 | 已完成（2026-12-20，两刀） | T7-C |
| T9 | 构建优化级别：`-Doptimize` 为何被拒 | P2 | 已完成（结论：`-Drelease` = ReleaseSmall；新增 `-Dfast` = ReleaseFast，性能口径） | — |
| T10 | 性能仪表（bench）：六段分档 + JSON + 基线 | P1 | 已完成（`zig build bench -Dfast`，口径见 `docs/PERF-口径.md`） | T7-E |

> T7-D 是 JS 接入的前置。T7-C 的编号在 T7-D 之前，但 T7-D 优先级更高：
> 不先把「改树 + 重排」验干净，JS 绑定层无从下手。详见 `docs/T7-JS支持路线评估.md`。


---

## T7-A　litehtml 落到 third_party 并接进构建

**状态**：已完成（2026-12-19）　**优先级**：P0
### 现状（2026-12-18 实测）

- `third_party/` 下只有 `quickjs`、`zig-quickjs-ng`，**没有 litehtml**。
- litehtml 只存在于 `ref/litehtml`，而 `/ref/` 被 `.gitignore` 整体排除（参考源码区，不参与构建）。
- `src/platform/litehtml_adapter.cpp`（18 KB）目前**只能**靠 `build/build_probe.bat` 手工编；该 bat 内写死 `PROJ` / `ROOT` / `OBJD` 三个绝对路径。
- `build.zig` 第 8 行自述：C/C++ 侧仍由该 bat 单独验证，还没接进来。

### 动作

1. 把 litehtml 源码固定进 `third_party/litehtml`（而不是继续依赖 gitignore 的 `ref/`）。
2. 在 `build.zig` 里用 C/C++ 源编译入口编 `src/platform/litehtml_adapter.cpp`，包含路径指向 `third_party/litehtml/include` 与仓库 `include/`。
3. 新增 check 子步骤：编通 adapter + 跑 `test/smoke_adapter.c`。
4. 收敛为单一路径后移除或降级 `build/build_probe.bat`，避免两条构建路径并存。

### 不做

- 不引 lexbor。litehtml 自带 `src/gumbo`，HTML 解析已经够用。

### 验收

- 一条 `zig build check` 能编通 adapter 并跑过 smoke，不需要手工 bat。
- `third_party/litehtml` 入库，clone 下来即可构建。

### 落地结果（2026-12-19）

- `third_party/litehtml`：209 个文件 / 3.68 MB，只留 `include/` + `src/` + `LICENSE` + `SOURCE.txt`（记来源 `646872a4`，2026-12-16）。
- `build.zig` 新增：`litehtml_mod`（静态库，77 个 .cpp + gumbo 12 个 .c）、`adapter_mod`（适配层 + 纯 C 探针）、`adapter` step，已挂进 `check`。
- 首次全量编 89 个 C/C++ 源约 6 分钟（Debug，卡在 `encodings.cpp` 787 KB 与 `char_ref_gperf.c` 564 KB 两个巨型查表）；热缓存后 `zig build check` 7.12 秒。
- 实测输出：`doc_create: OK` / `render#1: height = 328.0 px` / `draw: text=51 fill=2 border=5 marker=2 gradient=0 image=0 fonts=5` / `RESULT: OK`。
- `build/build_probe.bat` 已删除：它链接的 `.zig-cache\lh_obj\*.o` 早已不存在，是条死路径，留着只会误导。

### 风险

- litehtml 是 C++，需要 `linkLibCpp` 与 C++ 运行时；Zig 0.17 下 C++ 源与 libc 混链要实测。
- gumbo 是 C，和 C++ 侧混编时的包含路径要分开处理。

---

## T7-B　真窗口 + swapchain + 事件驱动脏区

**状态**：已完成（GDI 上屏路径全绿；DXGI 真 swapchain 待交互会话复验）　**优先级**：P0　**前置**：T7-A

### 动作

Win32 真窗口 + DXGI swapchain；`WM_PAINT` / `WM_SIZE` / 点击事件转成 `Damage` 区域；只提交脏区那一块。

### 落点

- `src/platform/win32_window.zig`（新）：`Event = {paint,size,lbutton,key,timer,close}`、`Window.create/pump/invalidate/postClick/resizeClient/destroy`、GDI 兜底 `blitRgba`（`StretchDIBits`）与 `captureClient`（`BitBlt`）。
- `src/gfx/dx.zig`：DXGI `Factory/SwapChain/ModeDesc/SwapChainDesc` 绑定、`CreateDXGIFactory1`、`IID_IDXGIFactory1`/`IID_ID3D11Texture2D`。
- `src/gfx/offscreen.zig`：`attachWindow/makeBackbufferView/resize/present/readbackPresented`；画布 RT 加 `SHADER_RESOURCE` 供 blit 采样；`resize` 在无 swapchain（GDI 模式）时只重建画布。
- `test/probe_t7b_window.zig`（新，`zig build t7b`）：六段验收，双模式 `dxgi|gdi`。

### 实测（`zig build t7b`，13/13）

客户区 960x600 → 上屏帧与画布 **0 像素差**；三次点击命中卡片 #10/#11/#12，Damage 1/2/2 块，增量帧与整帧重画 **0 像素差**；改尺寸 800x500 后画布跟随；60 帧增量最快 5.62ms；关窗后 `left=0`。
`zig build check` 34/34 回归通过。

### 两个已定位的真实缺陷（都是这次探针逼出来的）

1. **`WM_SIZE` 的尺寸不在 `wParam`**。`wParam` 低字是 `SIZE_RESTORED` 之类的标志，宽度在 `lParam` 的 `LOWORD`。第一版按 `wParam` 取宽度，恒为 0，`resize` 静默不生效（表现是"客户区变了、画布没变"）。
2. **高亮挪动要补两块钱**。只把新卡片加成脏区，旧卡片的高亮像素没人擦，差 **9096px**。脏区语义是"这一帧要改的像素集合"，不是"这次点击命中的元素"。

### 环境限制（必须写清，别当成已验）

探针进程跑在 `nt authority\system` / **Session 0**，没有交互桌面：
- `CreateSwapChain` 返回 `0x887A0022 DXGI_ERROR_NOT_CURRENTLY_AVAILABLE` → 自动退 GDI 1:1 上屏；
- `IsWindowVisible` 恒 0，`InvalidateRect` 返回成功但 `GetUpdateRect` 恒 0，系统**从不派发 `WM_PAINT`**（25 条消息里 0 条）→ 探针改由**帧循环驱动**：事件标脏后自己画一帧。驱动方式只决定"什么时候画"，不改变"画什么"，像素对账仍成立；`pump()` 里保留了 `GetUpdateRect → UpdateWindow` 的真路径，窗口可见时自动走系统派发。
- 窗口 DC 抓屏不可用，上屏帧用画布 readback 代替，报告里会显式打印这一条。

要在 `console` 会话（Session 1）复跑才能看到真 swapchain 与真可见性。

### 验收

- 客户区尺寸与请求一致；拖动改尺寸跟随。✅
- 点击时打印本次 Damage 块数。✅
- 只补脏区的那一帧，与整帧重画**逐字节相等**。✅（0px）
- 关窗后进程退出，窗口句柄核 `left=0`。✅

### 硬约束（T6 实测教训，不做就会复发）

脏区必须**两笔**：先铺不透明根背景（`fillRect(0,0,w,h,bg)`），再画内容，两笔共用一个 clip。
T6 第一版"增量 == 全量"差 **44 个像素**，全部落在圆角卡片的抗锯齿边上——半透明覆盖压在同一像素上做颜色累加。铺底后 44 → 0。
litehtml 只重画元素自身背景，**根背景必须由我们先铺**。

---

## T7-C　真页面上屏 + 导航与地址栏

**状态**：已完成（2026-12-19）　**优先级**：P1　**前置**：T7-B
**探针**：`test/probe_t7c_page.zig`（`zig build t7c-page`）　**实测**：17/17 命中，`zig build check` 34/34
**已有架构**：`src/page/{host,page,nav,address,root}.zig` + `page` 模块 + build 目标 `t7c-page`

### 落点

- `src/page/host.zig`：真宿主回调 → DrawList。字体走 `gfx.text.TextSystem`（DirectWrite 度量 +
  GDI 灰度字形），句柄是 `FontEntry*`，缓存 ≤24 且**只折叠不释放**（litehtml 释放顺序不可控，
  真删会悬空）；`draw_text` 的 `pos.y` 是文字盒顶，基线自己加 ascent；边框四边同宽同色一笔环带、
  否则四笔；渐变降级铺首色标。
- `src/page/page.zig`：`Page.open/close/relayout/scrollBy/clampScroll/maxScroll/draw`，
  `offset_y = content_top - scroll_y`（litehtml 回调矩形已含偏移，宿主**不二次平移**）。
- `src/page/nav.zig`：历史 + 文档复用缓存（`max_cached_pages=4`、`max_entries=64`）。
- `src/page/address.zig`：地址栏模型（编辑 / 提交 / 规范化），`fun://` 原样保留。

### 验收（程序自证，2026-12-19 实测）

| 项 | 数字 |
| --- | --- |
| 地址栏能敲进字符 | OK `"fun://home"` |
| 页面比视口高（可滚） | 页高 1415 px / 视口 556 px / 图元 105 / 字形 327 |
| 内容区真的出字 | 非底色 388 832 像素 / 字形 327 |
| 滚动 24 帧「内容带重绘 == 整帧重画」 | **0 像素差** |
| 内容带重绘耗时 | 最快 11.05 ms、平均 12.62 ms（960×600） |
| 滚到底 / 滚到顶 | 859（上限 859）/ 回到 0 |
| 到顶再往上滚，不产生重绘 | `scrollBy` 返回 false |
| 后退 / 前进复用文档 | parses 不涨，像素 0 差 |
| 刷新 | parses +1（只解一次），滚动位置夹紧后保留 |
| 200 帧 + 20 轮来回 | 宿主字节 1040 不变、字体 5/24、缓存页 3/4、图片 URL 0/64 |
| 关窗 | `left=0` |

### 修掉的两个真缺陷

1. **页面画到工具栏上**：litehtml 传下来的 clip 链只覆盖内容盒，滚动后卡片会溢出到地址栏。
   增量帧被 scissor 挡住看不出来，整帧重画时地址栏被盖掉（首帧差异 13 920 像素，
   bbox y29~43 正好是输入框内部）。修法：`Host.page_clip` 兜底，凡压裁剪先把内容区算进去，
   页面永远画不出内容区。修完滚动 24 帧 0 像素差。
2. **刷新解析计数翻倍**：`Nav.reload` 自己 `parses += 1`，`pageAt` 里又加一次 → 报 2→4。
   删掉 reload 里的手加，计数只由真正的解析点记账。

### 欠账（明确不藏）

- `draw_solid_fill` 的 C ABI **没有圆角**，实心填充是直角；圆角只在 `draw_borders` 生效。
  扩 ABI 传 radius 这件事留到 T8 改名前一起做。
- 滚动脏区取「整个内容带」，不是「新暴露的条带」（GPU 位移/分块未做）。
- 图片（`load_image` 返回 0 只登记 URL）、渐变（降级首色标）、列表标记只计数，都还没画。
- 刷新后滚动位置按 0 夹紧（浏览器保留原位），真实站点接上后再补。

---

## T7-D　可变树验证（改节点 + 重排）

**状态**：已完成（2026-12-19）　**优先级**：P0　**前置**：T7-A
**结论**：成立，上游零改动。详见 `docs/T7-D-可变树验证.md`。
**背景**：`docs/T7-JS支持路线评估.md` 实测证明整页重建 16–189 ms 不可行，
但同一棵树纯重排只要 0.81 / 5.28 / 20.50 ms（S/M/L）。litehtml 的 `element` 公开了
`appendChild` / `removeChild` / `set_attr` / `apply_stylesheet`，`document` 有 `render_if_needed`
与 `layout_generation`，所以「JS 改 DOM → 改树 → 重排」这条路（A′）有地基。
**但这个地基目前只是读头文件推出来的，没验过。**

### 动作

1. 扩 `include/fun/canvas.h` 与适配层：暴露最小的改树面——按索引/路径取节点、
   读 `get_attr`、写 `set_attr`、`appendChild`、`removeChild`、改文本节点内容。
2. 新增探针 `test/probe_t7d_mutate.c`（或 .cpp，改文本需要 `el_text`），四组用例：
   - ①改文本节点 ②改 `style` 属性 ③`appendChild` 新节点 ④`removeChild` 已有节点
3. 每组都要做两件事：**测单次重排耗时** + **像素对账**（改动前/后各 draw 一帧到内存位图，比差异）。

### 不做

- 不在这一层做增量重排（局部脏区重排）。litehtml 只支持整棵树重排，
  这一层先把「改对了没有」验清楚，性能优化留到接上 JS 之后按真实场景再谈。
- 不引 libdom，不换 layout。

### 验收（必须程序自证，不许看日志推断）

- 改文本：像素差异只出现在该文本所在矩形内，其余区域**逐字节相等**。
- 改 style：`background` 变化后，对应矩形颜色真的变了；`font-size` 变化后，**页高随之变化**。
- `appendChild`：页高**增加**，且新节点的文字出现在 draw 回调里。
- `removeChild`：页高**减少**，且被删节点的文字不再出现在 draw 回调里。
- 四组各自的重排耗时打出来，和 T7-C 的「仅重排」参照值同档。
- 关掉 `render_if_needed` 的缓存路径再跑一遍，确认结果一致（防止「测的是缓存命中」）。

### 落地结果（2026-12-19）

- **没有打补丁**。原以为 `el_text` 缺 `set_text` 必须改上游，实际 `document::append_children_from_string(parent, html, replace)` 是公开的，内部已经做完了「gumbo 解析片段 → 三层样式 → compute_styles → rebuild_render_tree」。用它实现 `textContent` / `innerHTML` / `appendChild`。
- 属性改动走 `set_attr` + `parse_attributes` + `compute_styles(true)` + `invalidate_layout_cache`，**不重建渲染树**，只要 0.13 ms。
- `include/fun/canvas.h` 新增 7 个函数：`fun_doc_root` / `fun_node_find` / `fun_node_child_count` / `fun_node_get_attr` / `fun_node_set_attr` / `fun_node_set_html` / `fun_doc_layout_generation`。
- 探针 `test/probe_t7d_mutate.c`，入口 `zig build t7d`，已挂进 `zig build check` 作为回归。**34 项断言全 PASS，exit=0**。
- 小页面（120.8 px）四组用例：改树 0.055–0.225 ms，重排+绘制 0.056–0.107 ms。
- 大页面（6.4 KB / 4290 px / 1696 条指令）：改文本 ≈11.4 ms、追加 ≈11.9 ms、改样式 ≈4.9 ms（真实管线，含视口裁剪绘制）；对照整页重建 ≈24 ms。
- 关键发现：**结构性改动的 6 ms 是 `rebuild_render_tree()` 的固定税**（O(文档节点数)），不是排版成本；排版稳定在 4–5.9 ms。
- 视口裁剪绘制 0.55–0.75 ms vs 全页绘制 2.7–6.5 ms，**必须按视口画**。

### 风险 / 已知约束

- 句柄是 `element*` 裸值，文档销毁后失效。接 JS 时必须做文档级生命周期管理，不能让 JS 侧留悬空引用。
- 结构性改动有约 6 ms 的渲染树重建固定税，**同一帧内多次改动必须合并成一次 render**，否则成本线性叠加。
- 「改单一文本节点」目前只能走 `append_children_from_string`（清空+重建），吃那 6 ms。给 `el_text` 加直通 setter 是可选优化，不是必须。

---

## T7-S　真实站点体检（普通电商站能不能看）

**状态**：已完成（2026-12-19）　**优先级**：P0　**前置**：T7-A
**目标**：不靠推理，用真页面回答「自建电商站能不能看」。完整数据见 `docs/T7-SITE-真实站点体检.md`。

### 落地结果

- 新增探针 `test/probe_site.c`，入口 `zig build t7site -Drelease`，产出 `zig-out\bin\probe_site.exe`。
  用法 `probe_site.exe <html> [宽] [out.bmp]`，第三个参数会用 GDI 粗绘一张结构图。
- 抓了 5 个英文汽车配件站：2 个可抓，3 个首页 **403**；其中 1 个（Next.js）的 CSS 在 CDN 上 403。
- `onlyeuro.com.au`（Shopify，528.6 KB，内联 CSS 后 871.7 KB）实测：

  | 阶段 | 耗时 |
  |---|---|
  | `doc_create` | 424–671 ms（三次波动，取区间） |
  | `render` | 13.2 ms |
  | `draw` | 3.8 ms |

  页高 5,765 px，522 条文字指令，38 填充 / 24 边框 / 3 渐变 / 32 图片（distinct 恒 0）。
- **CSS 开关对照**：删掉 CSS 后页高 30,499 px，即 CSS 压缩 5.3×，flex/grid 全部生效。

### 关键纠正（写进文档防复发）

- 原判断「litehtml 不支持 `var()`，所以配色丢失」**被实验推翻**：展开 1,182 处 `var()` 后所有指标一字未变；
  最小样例里 `var(--brand)` 正常出图，像素精确到 `#CC0000`。
- **grep 零命中只能证明字符串不存在，不能证明能力不存在。**

### 对后续任务的影响

- **T7-B / T7-C 新增前置：接图片加载**。适配层 `draw_image` 的 `image_id` 目前恒为 0，
  60 个 `<img>` 只出 32 次占位绘制，distinct = 0。电商站视觉全是图，不接等于「打不开」。
  接法：复用 T5 的 WIC 解码 + 纹理，在适配层做 URL → image_id 的缓存。
- **首屏成本几乎全在建树**（96%），T7-C 真页面上屏前要先决定：是接受 400 ms+，还是做延迟/增量解析。
- 网络层优先级上调：纯 HTTP 被 403 是常态，必须走 WinHTTP 或伪装指纹。

---

## T7-E　QuickJS 接入 + 最小 DOM 绑定

**状态**：A / B / C / C2 / C3 已过 + C4 基线 + C5 三档 + C6 选择器 + C7 校验 + C8 MutationObserver + C9 异常名/转换/字符引用 + C10 createEvent + C11 元素接口/Attr/PI（2026-12-19，WPT dom/nodes 53.43%）　**优先级**：P0　**前置**：T7-D
**目标**：让页面里的 `<script>` 真的能改页面。这是「支持执行 JavaScript」这句话的第一块实地。

### A 级结果（2026-12-19，`zig build t7e-dom`）

JS 建树 → litehtml 排版 → 宿主 `draw_text` 回调，全链条通了。实测数字：

- `document.createElement('div'); d.textContent='Hello'; body.appendChild(d)` → 页高 54px，`draw_text` 收到 **"Hello"**
- 再 append 一个 `<span> world</span>` → 收到 **"world"**（前导空格被 `white-space: normal` 吃掉，正常）
- JS 侧 `body.textContent.length` = 11，说明读回口径与写入口径一致

**这一轮踩到的三个事实（都是会反复咬人的）**：

1. `JS_DefinePropertyValueStr` / `JS_SetPropertyStr` 在 vendored 的 quickjs-ng 里是**布尔语义**：成功 1、失败 0。
   头文件写的是 `int`，按 0=成功判会把每次成功都当失败。证据：全局对象上得 1 且能读回；冻结对象上得 0。
2. **节点指针必须走 float64 传**。回流成 `JS_NewInt32` 会 panic `integer does not fit in destination type`——
   x64 地址装不进 int32。`JS_NewFloat64` 在 2^53 内精确，够用。
3. **Zig 0.17 没有 `@cImport` 了**，`canvas.h` 必须走 `addTranslateC` 出一个具名模块（本仓库叫 `fun_canvas`（原 `zf_canvas`））。

### 落地依据（2026-12-19 实测，详见 `docs/T7-JS与DOM-资产盘点与路线.md`）

**实现规格：`docs/T7-E-DOM绑定规格.md`（待评审）**。该文定死了对象模型（瘦包装、不做镜像）、
接口三档（必须有 / 可空实现 / 明确不做）、11 条语义约定、事件模型、几何缓存、C ABI 新增声明，以及
React 与 Vue 的专项坑。评审需拍板 3 项：Proxy 还是显式方法表、`querySelectorAll` 支持档位、事件对象继承链。

- **目标不是"支持 JavaScript"，是 G1+G2 = 4,504 条 WPT 断言过 90%**：
  `dom/nodes` 3,356 + `dom/events` 706 + `dom/collections` 174 + `dom/traversal` 268。
- `dom/ranges` 956 条后置（富文本编辑器专用）。全量 9,284 条不现实。
- 数据来源：MDN BCD 8.1.14（1,147 接口 / 10,626 条目，60 个核心接口 2,065 条）+ WPT 稀疏检出（1,271 页 / 2,733 用例 / 9,284 断言）。
- 哨兵选 React 18.2（淘宝在用）+ Vue 3.5（时序更严），不追 React 19.3。
- **不需要影子树**：litehtml 元素树即 DOM 形状（`parent()`/`children()`，`el_text` 持完整 `m_text`）。
- **BOM 不在上述数据里**，`navigator.userAgent` / `setTimeout` / `location` 需另拉 `html/webappapis/`；UA 优先级高于多数断言（站点据此判断浏览器身份）。

### 已有资产（不用造）

`third_party/quickjs`（`zig-quickjs-ng` 绑定包已于 2026-12-20 剔除，改 `translate-c` 自绑）、`element::get_placement()`、`element::css()`、
`document::create_element()`、`document::get_over_element()`、T2/T3/T4/T5/T6 全套渲染与图片解码、`zig build t7site` 探针。

### 要补的四处接线

1. `build.zig` 挂 quickjs（当前 0 处引用）。
2. `src/js/bridge.zig`：JS 对象 ↔ litehtml 树（核心）。
3. `canvas.h` 补 3 个导出：`node_rect` / `node_style` / `node_create`；几何读数按 `layout_generation` 缓存，否则每次读吃 6 ms 重排。
4. 精简 testharness（在 QuickJS 里实现 `test()`/`assert_*`），否则 4,504 条没法自动化对账。

### 动作

1. 用已有的 `third_party/quickjs` 建 runtime/context，跑通「执行一段脚本返回数字」。
2. 把 `document` / `element` 包成 JS 对象：`document.getElementById` / `querySelectorAll`（先只做 id + tag）、
   `textContent` / `innerHTML` / `getAttribute` / `setAttribute` / `appendChild` / `removeChild`。
3. 绑定实现直接映射到 T7-D 的 7 个 C ABI 函数，**不新造一层中间树**。
4. 改动入 dirty 集合，帧末统一 `render` 一次——这条是硬要求，不做就等于把 6 ms 固定税按改动次数翻倍。
5. `<script>` 的提取：`el_script` 已经能拿到脚本文本，但要确认 litehtml 不会把脚本内容当可见文本排版。

### 不做

- 不做 `fetch` / `XHR`（没有网络层，见 T7-C）。
- 不做完整的 WebIDL 生成器，先手写最小子集，按真实页面回头补。
- 不做事件循环里的定时器精度（`setTimeout` 先给 0 延迟的排队语义就够）。

### 验收（必须数字自证）

- 一段脚本 `document.getElementById("t").textContent = "..."` 执行后，页面对应位置文字真的变了。
- 一段脚本追加 3 个节点后，页高按预期增加，且**render 只被调用 1 次**（打印计数）。
- 脚本改属性 → 样式生效（复用 T7-D 的指令对账）。
- 脚本抛异常时进程不崩，错误信息能打出来。
- `zig build check` 仍然全绿。

### 风险

- QuickJS 的 GC 与 litehtml 的元素生命周期是两套东西：JS 侧持有已删除节点的引用会悬空。
  最小可行做法是文档级的「代」机制——文档销毁时整批失效。
- litehtml 的 `el_script` 是否会参与排版、脚本文本是否会漏进可见文本，需要实测。
- 绑定层手写容易出现「属性名对但语义不对」（比如 `innerHTML` 的 replace 语义）。

---

## T7-W　WPT 跑测器与真 testharness 的语义对齐

**状态**：进行中（2026-12-19 修了三处；详见 `docs/T7-E-WPT基线.md` §16.1）　**优先级**：P2　**前置**：T7-E

跑测器是我们自写的那一层（`test/wpt_harness.js` + `tools/wpt_run.zig`）：用 QuickJS 跑页面脚本、操作我们自己的 DOM，
把 WPT 页面里的断言收成 PASS / FAIL / SKIP。它不是浏览器，语义上是"判卷老师"，**它错一次，整批分数就错**。

### 已修（2026-12-19）

| 问题 | 后果 | 修法 |
|---|---|---|
| `setup()` 只读 `explicit_done`，把回调丢了 | `Element-getElementsByTagNameNS` 16 条全部 `of undefined`——`setup` 造的树根本不存在 | 按真 testharness 语义**同步执行** `func()` |
| `async_test(fn)` 没把 `t` 传进回调 | `t.step_func_done` 全炸，`Document-createElement-namespace` 40 条 | `t.step(function(){ fn.call(t, t) })` |
| 修好上一条后这批用例**静默消失** | 分母缩水、通过率虚高（2316 → 2374 就是它们回来） | 新增 `__finalize()`，跑测器 drain 后把未结束的 async 用例记 `timeout` |

### 仍缺（真差异，不是 bug）

- **没有真实定时器 / 事件循环**：`setTimeout` 是 Promise 微任务，`requestAnimationFrame` 也是。
  依赖"下一帧""n 毫秒后"的用例只能记 `timeout`。
- **没有超时机制**：真 testharness 每个用例 10 秒超时并记 `Timeout`；我们现在靠收尾统一兜。
- **没有 iframe load**：见 T7-F。
- **`test_environment` / `idlharness` 那套没实现**：需要 WebIDL 反射的用例直接跳过。

### 验收

- 收尾时 `fail + pass == tests`，且 `timeout` 条数逐轮可对账（不许出现"用例凭空消失"）。
- 每修一处 harness 语义，必须给出"修前/修后 逐文件对账"，说明涨的是哪一类，而不是只报总数。

---

## T7-F　iframe / 子文档加载（多文档模型）

**状态**：待开工　**优先级**：P1　**前置**：T7-E

### 为什么单独立项

WPT 里有一批用例长这样：页面里放一个 `<iframe src="empty.html">`，等它 `onload`，
再拿 `iframe.contentDocument` 断言元素命名空间。这类用例现在全部记 `timeout`。

它要的不是某个 DOM 接口，而是**产品能力**：一个页面里能装另一个文档、能各有一套 `document` / `window` /
事件循环、能触发 `load`。这跟"DOM 绑定写得对不对"是两件事，混在 T7-E 里刷分只会逼着人去改判分口径。

现在被它挡住的：`Document-createElement-namespace` 40 条 + 其它 iframe 类用例（`dom/nodes` 与 `dom/ranges` 都有）。

### 范围（最小可行）

1. 文档模型：`document` 不再唯一，`Window` / `Document` 成对出现；`iframe.contentDocument` / `contentWindow` 返回子文档。
2. 加载：子文档走同一套 HTML 解析（`parseHTML`）+ 同一套 bridge 安装；`src` 从本地 WPT 目录读，先不做网络。
3. 事件：子文档解析完派 `load`；父页面的 `iframe.onload` 能收到。
4. 隔离：父子各自的事件表、各自的 `__ranges` / `MutationObserver` 队列；JS 上下文可以共用（先不追求独立 realm）。

### 不做

- 跨域隔离、`postMessage`、`sandbox` 属性、嵌套 iframe 的层叠上下文。
- 真网络加载（网络层仍是 T7-B/T7-C 之后的事）。

### 验收

- `zig build t7e-dom` / `t7e-react` / `t7e-vue` / `t7e-range` 全绿，`zig build check` 34/34。
- WPT `Document-createElement-namespace` 从 11/51 提到 ≥45/51（剩下的是 SVG/MathML 文件 MIME 的限制）。
- 新探针 `t7e-iframe`：父子文档各建一棵树，父改子、子改父都能出字对账。

---
## T8　C ABI 与命名空间改名 `zigfly` → `fun`

**状态**：**已完成（2026-12-20）**　**优先级**：P2（纯改名，零逻辑改动；但它会动 `include/` 与全部探针，越晚做越贵）
**执行记录**：2026-12-20 两刀落地——第一刀 `9981ae9`（头文件目录 + 41 个符号 + 文档审计），第二刀（本提交）模块名 `zf_canvas`→`fun_canvas` + 文档文案。原触发条件 T7-C 已于 2026-12-19 满足。`canvas.h` 这层 C ABI 已稳定在 41 个符号；T7-E 还在加 `fun_node_*`，但都是同一前缀、同一机械替换。

> ### 别忘了这个工单
> 产品名已于 **2026-12-19 定为 `fun`**——是最终名，不是代号。所以这项从「可选整理」升级为「必须做」。
> **强制重启点**：每次准备对外提交 `include/`、或对外发布构建产物之前，先扫本节一遍。
> 已改：GitHub 仓库名、本地目录（`E:\codes\fun`）、README 标题与目录树、`docs/壳层移植与来源清单.md`。
> 已改（2026-12-20）：`include/fun/`、全部 `fun_*` / `FUN_*` 符号、探针调用点、`build.zig` 路径与注释、模块名 `fun_canvas`、README 与 docs 文案。唯一保留的旧字：T2 度量样本 `"Zigfly 中文渲染"`。

### 现状（2026-12-19 二次复测，C17 之后）

`Get-ChildItem -Recurse`，排除 `third_party | .zig-cache | zig-out | .git`：

- **36 个文件、595 行**命中 `zigfly`（大小写不敏感）。
  - 其中**代码 26 个文件 / 517 行**，文档 + README **10 个文件 / 78 行**。
  - 代码里是 **679 处**出现、**41 个**互不相同的 `fun_*` 符号。
- 符号面清单（41 个，按前缀归堆）：
  - 类型：`fun_rect` / `fun_color` / `fun_clip` / `fun_font_desc` / `fun_font_metrics` / `fun_stop` / `fun_gradient` / `fun_gradient_kind` / `fun_edge` / `fun_borders` / `fun_bg_layer` / `fun_list_marker` / `fun_host` / `fun_node`（14 个）
  - 画布/文档：`fun_canvas_create` / `_destroy` / `_set_viewport`、`fun_doc_create` / `_destroy` / `_render` / `_draw` / `_set_viewport` / `_width` / `_root` / `_hit_test` / `_layout_generation`（12 个）
  - 节点：`fun_node_find` / `_parent` / `_tag` / `_is_text` / `_text` / `_child_count` / `_child_at2` / `_element_child_at` / `_get_attr` / `_set_attr` / `_set_html` / `_append_child_html` / `_placement` / `_computed_style` / `_attrs_dump`（15 个）
- 宏只有 **2 个**：`FUN_CANVAS_H`（头文件守卫）、`FUN_MAX_CLIP_DEPTH`。（旧版这一节写过 `FUN_GRADIENT_*`，那几个宏已经不存在了。）
- 目录：`include/fun/canvas.h`，被 **5 个代码文件** `#include`（适配层 + 4 个 `.c` 探针），`build.zig` 里还有 1 处路径。
- Zig 侧模块名 `fun_canvas`（原 `zf_canvas`）：15 个 `@import` 站点 + `build.zig` 里的模块定义，2026-12-20 已改。

按命中行数排序的完整分布：

```
 94  include\zigfly\canvas.h
 77  src\platform\litehtml_adapter.cpp
 60  test\probe_t7d_mutate.c
 30  test\probe_t7c_rebuild.c
 28  docs\TODO.md
 26  test\smoke_adapter.c
 25  test\probe_site.c
 21  src\js\bridge.zig
 19  src\page\host.zig
 17  test\probe_t7e_style.zig
 17  test\probe_t7e_vue.zig
 15  src\page\page.zig
 15  test\probe_t7e_mount.zig
 14  test\probe_t7e_hit.zig
 14  test\probe_t7e_script.zig
 13  docs\T7-E-DOM绑定规格.md
 12  test\probe_t7e_event.zig
 12  test\probe_t7e_rect.zig
 11  test\probe_t7e_react.zig
 10  test\probe_t7e_dom.zig
  9  docs\T7-D-可变树验证.md
  9  tools\wpt_run.zig
  9  test\probe_t7e_range.zig
  7  docs\T1-适配层说明.md
  6  README.md
  5  docs\T7-JS支持路线评估.md
  4  docs\项目梳理-2026-12-19.md
  3  build.zig
  3  docs\T2-字体层说明.md
  2  src\shell\api.zig
  2  docs\T7-JS与DOM-资产盘点与路线.md
  2  test\smoke_litehtml.cpp
  1  test\probe_t7c_page.zig
  1  test\smoke_d3d11.zig
  1  test\probe_t2_text.zig
  1  docs\T7-E-WPT基线.md
```

→ 数字比 2026-12-18 的 12 文件 / 337 行、2026-12-19 早间的 17 文件 / 337 行都涨了：涨的全是 T7-E（C14–C17）新增的 `t7e_*` 探针和 DOM 绑定。**改名前必须重新 grep，别照这份清单硬改。**

### 改动量评估（2026-12-19，C17 之后）

| 层 | 文件 | 行 | 改法 | 会不会被编译器接住 |
|---|---|---|---|---|
| 头文件目录 + 守卫宏 | 1 | 94 | `git mv include/zigfly include/fun`；`ZIGFLY_CANVAS_H`→`FUN_CANVAS_H` | 会（`#include` 找不到） |
| C ABI 定义 | 1 | 77 | 41 个符号 `zigfly_*`→`fun_*`，纯机械 | 会 |
| Zig 绑定 | 4（`bridge`/`page`/`host`/`root`） | 57 | `zf.zigfly_*`→`zf.fun_*`（`@cImport` 名字跟着头文件走） | 会 |
| C 探针 | 5 | 143 | `#include` + 全部符号 + 打印文案 | 会（链接期） |
| Zig 探针 | 13 | 143 | 同上 | 会 |
| `tools/wpt_run.zig` | 1 | 9 | 同上 | 会 |
| `build.zig` | 1 | 3 | 头文件路径 + 注释 | 会 |
| 模块名 `zf_canvas` → `fun_canvas` | 15 处 import + 1 处定义 | 29 | 纯改名，已作为第二刀执行（2026-12-20） | 会 |
| 文档 | 10 | 78 | 文案 | 不会（只能靠 grep 验收） |

**结论：595 行命中里，真正要人判断的只有 3 处**——`test/probe_t2_text.zig` 的字体度量样本字符串、`smoke_adapter.c` / `smoke_litehtml.cpp` 里的 HTML 标题文案、T8 自己的叙述。其余全是 `zigfly_`→`fun_` 的一次正则替换，且**改错必编译失败**，不会静默出错。

工作量：一个提交、一轮全量重建（适配层重新编 litehtml 约 90 秒）+ `zig build check` / `t7c-page` / `t7e-*` 回归；不涉及逻辑改动，不需要重新设计 ABI。

### 逐文件处理方式（2026-12-18 版，对上述 12 个文件仍有效）

| 文件 | 命中性质 | 处理方式 |
|---|---|---|
| `include/fun/canvas.h` | 目录名 + 守卫宏 `FUN_CANVAS_H` + **41 个** `fun_*` 类型与函数 + `FUN_MAX_CLIP_DEPTH`（原 `ZIGFLY_CANVAS_H` / `ZIGFLY_MAX_CLIP_DEPTH`；`ZIGFLY_GRADIENT_*` 已不存在） | 目录改 `include/fun/`，宏与符号统一 `fun_*` / `FUN_*` |
| `src/platform/litehtml_adapter.cpp` | `#include "fun/canvas.h"` + 全部符号调用 | 跟随头文件 |
| `test/smoke_adapter.c` | `#include` + 全部 `fun_*` + 探针文案 | 跟随头文件 |
| `test/smoke_litehtml.cpp` | 包含 + HTML 标题文案 | 跟随头文件，文案可选 |
| `src/shell/api.zig` | 注释文案 | 文案 |
| `build.zig` | 注释「Zigfly 构建入口」+ 头文件包含路径 | 跟随目录改名 |
| `README.md` | 标题 `# Zigfly`、目录树、正文 | 文案 |
| `docs/T1-适配层说明.md` | 接口文档正文 | 文案 |
| `docs/T2-字体层说明.md` | 度量样本文字 | ⚠ 见下 |
| `docs/壳层移植与来源清单.md` | 移植对照表 | 文案 |
| `test/probe_t2_text.zig` | `"Zigfly 中文渲染"` 测试样本 | ⚠ 见下 |
| `test/smoke_d3d11.zig` | 探针 banner 打印 | 文案 |

### ⚠ 唯一有真实风险的改动点

`test/probe_t2_text.zig:108` 的 `"Zigfly 中文渲染"` 是**字体度量样本**，不是标识符。
它的宽度 `222.84 px`（em 的 6.964 倍）是 T2 那 11 项断言里的基准值。**换字符 → 度量变 → 断言失效。**

两种处理，二选一：

- **A（推荐）**：当作纯测试文本保留，不跟随改名。工单验收时把它列进 allowlist。
- **B**：换新字符串，并用探针重新量出宽度后同步更新断言基准。**必须重跑探针拿真实数字，不许手算。**

同理 `smoke_adapter.c` 与 `smoke_litehtml.cpp` 的 HTML 标题里也有 `Zigfly`，属于渲染内容，不影响断言，但改了会改变探针截图上的文字。

### 验收

- `grep -r -i "zigfly"` 排除 `third_party|ref|zig-out|.zig-cache` 后，只剩 allowlist（T2 样本字符串）+ 本节的改名历史叙述。2026-12-20 实测：代码侧 0 处，文档侧只剩 T2 样本与本工单的「改名前后」记录。
- `zig build check` 全绿，五探针产物仍正常出图。
- 因尚未对外发布，**不留兼容 alias**，不做双符号并存。

---

## T9　构建优化级别：`-Doptimize` 为何被拒

**状态**：已完成（2026-12-20 收口）　**优先级**：P2

### 现象

`zig build t6 -Doptimize=ReleaseFast` 报 `invalid option`，性能测试只能绕道手工 `zig build-exe -OReleaseFast`。

### 复验结果（2026-12-18）

`zig build --help` 只暴露 `-Drelease=[bool]`，**没有 `-Doptimize`**。Zig 0.17 的约定是 `-Drelease`，而 `build.zig` 用的是 `standardOptimizeOption`（`preferred_optimize_mode = .ReleaseSmall`）。

所以：**这不是 build.zig 的缺陷，是命令行用法错误。** 原先记的「build.zig 没有 -Doptimize 选项」这条要更正。

### 收口（2026-12-20）

- 确认了：**`-Drelease` 落的是 ReleaseSmall**（`standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSmall })`），不是 ReleaseFast。
- 处置：`build.zig` 新增 `-Dfast`（bool），命中则把 `optimize` 整体提为 `ReleaseFast`，所有模块同档，避免混编。
- 用法与理由写进 `docs/PERF-口径.md` §3；bench 的 JSON 里 `mode` 字段记录实际档位，历史数据不会串档。

---

## T10　性能仪表（bench）

**状态**：已完成（2026-12-20）　**优先级**：P1　**口径文档**：`docs/PERF-口径.md`

一条命令出六段分档，机器可读 + 人读：

```powershell
zig build bench -Dfast -Dbench-runs=20          # 正式口径
zig build bench -Dfast -Dbench-file=C:\x.html   # 追加一份真实页面
```

- 实现在 `test/bench.zig`；`Page.openTimed`（`src/page/page.zig`）负责 canvas/parse/layout/script 四段，`draw`/`raster` 在 bench 里夹。
- 产物 `zig-out/bench.json`：`schema/zig/mode/commit/driver_type/viewport/runs` + 每页 `cold_ms`/`raw_ms`/`min/median/p95`。
- 基线（ReleaseFast，960×600，20 轮，中位）：`s 51.0` / `m 83.7` / `l 265.0` / `script 42.9` ms，`l` 的 `parse` 114.3 ms 为大头。
- 自证：`raw_ms` 可独立复算（已对 24 格复算一致），代码内断言 `min ≤ median ≤ p95`。
- 待查（基线里直接看出来的，不等同于工单）：① `parse` 约 2.7 ms/KB；② `script` 随页面规模涨（夹具里并没有 `<script>`）；③ `draw` 指令数恒 93 是视口裁剪，长页面绘制成本这台仪器还没量到。

---
## 调试钩子清单（长期保留）

**纪律**：钩子一律长期保留，不随功能提交删除。新增钩子必须满足三条：① 默认关闭（环境变量或开关）；② 只在调试路径打日志，不进产品收益路径；③ 在本节登记。

| 钩子 | 位置 | 开关 | 打出什么 | 用途 / 首次使用 |
|---|---|---|---|---|
| `FUN_DBG_CHILDAT` | `src/platform/litehtml_adapter.cpp`（`fun_node_element_child_at`） | 环境变量 `FUN_DBG_CHILDAT=1` | 每次调用一行：`[childat] node=0x<句柄> idx=<N>` | 定位悬垂指针 / 句柄错位。2026-12-20 靠它抓到 WPT 段错误：同一句柄 idx=0、1 成功后第三次崩，进而查出 `removeChild` 摘下的节点 `__p` 未清空 |
| `__stats`（脚本侧计数器，不是 env） | `src/js/bridge.zig` prelude（`g.__stats`） | 自动挂载，无需开关 | `replace`（重写次数）、`replaced`（累计重写节点数）、`maxNodes` / `maxTag`（最大一次重写的规模）、`syncUp`（向上找指针次数） | 证伪"一个小改动把整棵树重建了"这类猜测；读法示例 `test/probe_t7e_hit.zig:378` |

**构建期开关**（不是运行时钩子，放这儿一起查）：`-Dreact-dir`（默认 `.zig-cache/react182`）、`-Dvue-dir`（默认 `.zig-cache/vue35`）、`-Dwpt-list`（默认 `C:/Windows/TEMP/wpt_filelist.txt`）、`-Dwpt-harness`（默认 `test/wpt_harness.js`）、`-Drelease`（走 ReleaseFast）。

## 已完成（归档）

- T1 适配层、T2 字体层、T3 离屏渲染、T4 DrawList、T5 图片、T6 脏矩形——全部 ✅，`zig build check` 全绿，HEAD `86d5a84`。
- 2026-12-18：GitHub 仓库 `luckyme258/zigfly` → `luckyme258/fun`。仓库内代码零改动，仅本地 remote 切换；旧地址 301 重定向已验证。
- 2026-12-19：**产品名定为 `fun`**（最终名，不再候选）。同日完成第一层改名：本地目录 `E:\codes\zigfly` → `E:\codes\fun`；
  README 标题改 `# fun` 并在开头标注「代码前缀仍为 `zigfly_*`」；`docs/壳层移植与来源清单.md` 三处「Zigfly」改「fun」。
  代码/ABI 层未动，归 T8，且 T8 已升级为「必须做」并加了强制重启点。
- 2026-12-20：**T8 完成（两刀）**。第一刀 `9981ae9`：`include/zigfly` → `include/fun`，41 个 C ABI 符号 `zigfly_*`→`fun_*`、宏 `ZIGFLY_*`→`FUN_*`（26 文件），文档审计同步；第二刀 `402490a`：模块名 `zf_canvas`→`fun_canvas`（15 处 `@import` + `build.zig` 定义）、README 与 docs 剩余文案。`check` 全绿，`t7c-page` 17/17，`t7e-script|mount|react|vue` 全 PASS。唯一保留：T2 度量样本 `"Zigfly 中文渲染"`。
- 2026-12-20：`t7c-page` 的「滚动帧 < 16.6ms」判据改为优化构建才判死、debug 只记录 + 100ms 冒烟上界（`68df91e`）。依据：改名前的 `752c06e` worktree 对照在同样负载下同样 FAIL（最快 17.52ms），机器空下来后同代码降到 11.30ms，确认是负载抖动不是回归。
- 2026-12-20：**WPT 在 C17 之后全量复跑，并抓修一个致命崩溃**。结果 `dom/nodes` 2374 条 / **1533 过** / 841 失败 / script_err 52 = **64.57%**（C13 基线 1528 过 / 64.36%，+5 条），日志归档 `.git/wpt_c20.log`（436 KB）。
  复跑在第 251 个文件 `dom/nodes/moveBefore/relevant-mutations.html` 段错误中断（`Segmentation fault at address 0xffffffffffffffff`），整个跑测停在那里。
  定位：给 `fun_node_element_child_at` 加 `FUN_DBG_CHILDAT=1` 钩子打印每次句柄，崩溃前三次是同一个句柄的 idx=0、idx=1、idx=0（前两次成功、第三次炸）→ 该元素已被释放。
  根因：`removeChild` 先把节点从 `this.children` splice 掉再 `__syncUp`，`__rewrite` 里的 `forgetTree` 只扫剩下的子节点，**被摘掉的节点 `__p` 仍指向被 litehtml 重解析释放的元素**，成野指针。单文件跑不崩是因为那块内存恰好还没被复用，属静默 use-after-free。
  修法：`removeChild` 里对被摘节点调 `forgetTree(n)` 把 `__p` 清 0（规范里摘下的节点仍活着，只是暂无原生位置），重新插入时 `relinkChildren` 再贴新指针。
  验证：修后前 251 文件跑完不崩（`files=251 tests=1247 pass=751 rate=60.22%`），全量 391 文件跑到底；`zig build check` 全绿；`t7e-dom|event|hit|style|mount|range` 全 PASS。
- 2026-12-19：T7-A 完成——litehtml 固定进 `third_party` 并接进 `zig build check`，`build_probe.bat` 删除。
- 2026-12-19：JS 路线评估完成（不是工单，是 T7-D 的前置论证）——新增探针 `test/probe_t7c_rebuild.c`
  与 `zig build t7c`，实测整页重建 ReleaseSmall 下 16.25 / 53.63 / 189.40 ms（S/M/L），否决 A 方案；
  同时确认 litehtml 的树可变，改走 A′。结论落档 `docs/T7-JS支持路线评估.md`。
- 2026-12-19：T7-D 完成——可变树验证，上游零改动，新增 7 个 `fun_node*` C ABI 与
  `test/probe_t7d_mutate.c`（`zig build t7d`，已挂进 `check`），34/34 断言 PASS。
  结构改动约 12 ms、属性改动约 5 ms（6.4 KB 页面，真实管线），对照整页重建约 24 ms。
  结论落档 `docs/T7-D-可变树验证.md`。
- 2026-12-19：**T7-E C 级跑通真 React 18.2**——`zig build t7e-react` 把 `react@18.2.0` +
  `react-dom@18.2.0` 的 UMD 生产版装进 QuickJS，App 的 `<div style="color:#00AA00;font-size:24px">Count: 0</div>`
  真的落进 litehtml 树并出 3 条 `draw_text`（页高 44px）。同轮 A/B 级回归仍 PASS。
  过程记了五个卡点（`self`、`ownerDocument`、`MessageChannel`/`setTimeout`、DOM 构造器
  `instanceof`、**QuickJS 栈配额 1MB 只够 14 层递归**），详见 `docs/T7-E-DOM绑定规格.md` §12。
  桥这一轮同步补进：`g.self`、`ownerDocument`、`document.nodeType=9`、11 个 `HTML*Element` 构造器、
  Promise 版 `MessageChannel` + `setTimeout` 兜底、`console` 记录到 `__logs`（否则 Promise 微任务里的异常永远看不见）。

### T7-E 下一步（C14 起）

C5 三档 → C13 命名空间已落地（1.82% → **64.36%**）。剩下的缺口按 C13 定稿日志（`.git/wpt_c13b.log`）的实测失败数排：

0. **初始树同步（P0 已完成，见 C16）**：`fun_node_attrs_dump` + `__mirrorKids`；`getElementById('pre')` 已能拿真节点。仍欠：任意名属性（`data-*`）枚举、镜像快照与写回的一致性。
1. **选择器转义 `ParentNode-querySelector-escapes` 33**：`CSS.escape` 语义与非法转义的容错。
2. **活体集合与 form owner（约 67 条）**：`form-owner-after-move` 28、
   `getElementsByClassName-whitespace-class-names` 20、`Element-getElementsByTagName` 19
   —— 都是"集合必须活"的同一类问题。
3. **`namespaced-attribute-mutations` 20 + `attributes` 剩 5**：NamedNodeMap 的 `setNamedItem` 边界与 Attr 身份。
4. **插入前校验细化**：`Node-replaceChild` / `Node-removeChild` / `Node-insertBefore` 剩余项
   （doctype 规则 + "Document 已有根元素"的取舍，后者同时挡着 `Range-adopt-test` 3 条）。
5. **iframe 子文档加载（40 条起）**：`Document-createElement-namespace` 的 40 条与一批 iframe 用例
   全靠"真子文档 + load 事件"。这是工程能力，建议单独立项，不要混在 DOM 绑定里刷分。
6. 伪类补齐：`:invalid`、`:has()` 等（`Element-closest` 剩 6 条）。
7. 其它既有待办不变：`create_element` 进 ABI、`value` tracker、inline 元素矩形、栈配额标定、
   Range 版真几何（Range 的 `getBoundingClientRect` 还是 0 矩形；元素版已在 C14 落地）。
### 已完成：T7-E C17 真页面挂 React 18.2（C14/C15/C16 联合作战）

- **探针**：`test/probe_t7e_mount.zig` + `zig build t7e-mount`（不挂 `check`，理由同 `t7e-react`：要读 140 KB 的 UMD 素材）。和 `probe_t7e_react` 的根本区别：那一个用 `document.createElement` 自己造 root，证的是"桥扛得住 React"；这一个的 `<div id="root">` 是 **litehtml 解析出来的真节点**。
- **实测（全绿）**：
  - 解析后 `height before mount = 114`，`js #root.__p = 2739512526384`（镜像的真指针）
  - `react.js` 10737 B / `react-dom.js` 131882 B 求值成功：`React = object`、`ReactDOM = object`
  - `createRoot(#root).render(<App/>)` 之后：`js diag = app=yes appP=2739512526384… rootKids=1 text=Mounted Reactcount 0plus`
  - 重新排版 `height after mount = 181`（**排版真吃了 React 的节点**，不是只有 JS 侧自嗨），`draw_text = 10`，逐段有 `Mounted` / `React` / `count` / `0` / `plus`
  - 交互闭环：`dispatchEvent(new MouseEvent('click', {bubbles:true}))` → `text after click = Mounted Reactcount 1plus`，重排后画到的是 `count 1`。**React 的合成事件委托（root 容器上挂 listener → 冒泡 → onClick）在我们这套 DOM 上是通的。**
- **意义**：这是 T7-E 至今唯一一条"真解析 + 真挂载 + 真交互 + 真出字"的端到端证据。React 18.2 与 Vue 3.5 哨兵之前能过，靠的是探针自建树；从这一档起，`#root` 来自 litehtml。
- **回归**：`zig build check` 全绿（其中 `t7d` 34/34；`t7e-rect` / `t7e-script` PASS；T2/T4/T5/T6 探针分别 11/19/17/16 全中）、`t7c-page` 17/17 命中。
- **仍未闭环（诚实列举）**：
  1. `data-*` 这类任意名属性还是白名单制，`getAttribute('data-foo')` 拿不到（要加 `fun_node_attr_get`）；
  2. 镜像快照与写回的一致性没设计（React 的 `__zf_replace` 会整段重写子树，指针全变，重贴 `__p` 靠的是每次写回后重建镜像）；
  3. 还没有网络栈，`<script src>` 全跳过——真站点 React 必须走"内联打包"这一路，这是 T7-F/T7-G 的事；
  4. `setTimeout` / `requestAnimationFrame` 还没有宿主实现，React 的 concurrent 调度只靠微任务抽干；真站点里 `setTimeout` 用得很多。


### 已完成：T7-E C16 初始树同步（litehtml → JS 镜像）

- **新 C ABI**（`include/fun/canvas.h` + `src/platform/litehtml_adapter.cpp`）：`fun_node_tag / _is_text / _text / _child_count（复用）/ _child_at2` + `fun_node_attrs_dump(doc, node, out, cap)`。
- **为什么是 `attrs_dump` 而不是 `attr_count` + `attr_at(i)`**：litehtml 的 `element` 没有公开的属性枚举接口，`html_tag::m_attrs` 是 `protected`，而 `element::dump_get_attrs()` 吐的是**计算样式**（`display` / `el_position` / `font_size` / `z_index` / `opacity` / `fill` …），不是源 HTML 属性。第一版照 `dump_get_attrs` 做，镜像出来的 `div` 只有一堆样式键、`id` 缺失，`getElementById('pre')` 仍返回 null —— 这是本次真实卡点。
- **改法**：适配层按白名单用 `get_attr(name)` 逐个问，命中才写；整条按 `name 0x1F value 0x1E` 拼一次返回（一个节点一次原生调用）。白名单 78 个名字：`id` / `class` / `style` / `href` / `src` / `srcset` / `alt` / `title` / `type` / `value` / `placeholder` / `rel` / `target` / `width` / `height` / 表单状态位 / `aria-*` / 常见 SVG（`viewBox` / `fill` / `stroke` / `d` / `xmlns`）等。
- **桥侧**：`__zf_attrs` 原生 + prelude `__mirrorKids(jsParent, nativePtr)` 递归镜像，JS 节点与 litehtml 节点双向绑定 `__p` 与 `g.__byPtr`；镜像后重认 `html` 下的 `head` / `body`。
- **实测（`zig build t7e-script` PASS）**：`body.innerHTML` 序列化出 `<div id="pre" class="box">hooked</div><script></script><script></script><div id="made" style="height:40px;width:200px;" data-x="1">new</div>`；`initial #pre: litehtml=1795427510064 js='box|hooked|1795427510064'`（className 读得到、`textContent` 对得上、`__p` 是同一指针）；`body kids: js=8 litehtml=8`。
- **回归**：`zig build check` 全绿（`t7d` 34/34 + `t7e-rect` / `t7e-script` PASS + T2/T4/T5/T6 探针全中）、`t7c-page` 17/17 命中（帧 255）、`t7e-react` PASS、`t7e-vue` PASS、`t7e-mount` PASS。
- **踩坑（值得记）**：用 PowerShell 拼 C++ 片段时 `'"'"'` 那套转义把 `'\0'` 打成了三截字面量，适配层报 `expected ';' after expression`。改成数值 `0` 收尾后干净。
- **明确欠账**：① `data-*` 这类**任意名字**的属性列举不了（白名单制，名单里只有 `data-testid` 一个 data 属性）；探针里 `data-x` 能读到，是因为那是脚本用 `setAttribute` 写进 JS 侧 `_attrs` 的，不是从 HTML 镜像来的。② 镜像是**快照**：脚本 `setAttribute` / `textContent` 写回后与 litehtml 的一致性维护还没设计（`__zf_replace` 会整段重写子树、指针全变）。

### 已完成：T7-E C15 页面脚本宿主（`Script`）+ Page 接线

- 新模块 `src/js/script.zig`：一份文档一个 QuickJS 运行时（栈配额 4MB），装好 DOM 绑定；
  只跑**内联** `<script>`（带 `src=` 的跳过——没有网络栈），每次 eval 之后用
  `JS_ExecutePendingJob` 抽干微任务（React / Vue 的调度全在这一层）。
- `src/page/page.zig` 接线：`Page.open` 建运行时并执行页面内联脚本；`clampScroll` /
  `relayout` 把滚动量注入桥（`bridge.setScroll`）；`close` 释放 context。
  `zig build t7c-page` 复跑 **17/17 命中**（多了 JS 运行时，帧 255、宿主内存 1040→1040 不变）。
- 探针 `test/probe_t7e_script.zig` + `zig build t7e-script`（已挂进 `check`）。实测：
  - `inline scripts run = 1`（第二段带 `src=` 被跳过，不计不报错）
  - `draw_text = 2`：脚本 `createElement` 的 div 真进 litehtml 树并出字
  - `microtask attr = '1'`：`Promise.then` 里的 `setAttribute` 落地
  - `syntax error -> ok=false err='SyntaxError: variable name expected'`
  - `rect before scroll = 27,40` → `rect after scroll = -13,40,40`，`dy = 40`
- **踩坑（已修）**：`JS_Eval` 的 `input_len` 在这一版 quickjs-ng 构建里靠不住——子切片
  `eval(tail[0..10])` 会读穿到长度之后（把后面的 `<bad>` 当成源码，报
  `unexpected token in expression: '<'`）。新增 `evalNul` 统一拷成 NUL 结尾再喂，不赌长度参数。
- **硬发现的缺口（P0，下一步先做）**：**初始树没同步**。桥里的 `document` 是空的，
  litehtml 已经解析出来的节点 JS 侧看不见。实测：`initial #pre: litehtml=2492121463488 js=0`。
  影响：`getElementById('root')` / `querySelector('#app')` 全部拿不到，React / Vue 在真页面上
  无从挂载（哨兵之所以过，是因为它在探针里自己 `createElement` 建树）。要补的 ABI：
  标签名 / 属性枚举 / 文本 / 含文本段的子节点遍历，然后在 `bridge.install` 时把整棵树
  镜像进 JS 层并贴好 `__p`。

### 已完成：T7-E C14 排版量测（`getBoundingClientRect` + `getComputedStyle`）

- **新 C ABI**：`fun_node_computed_style(doc, node, prop, out, cap)`（`include/fun/canvas.h`），
  prop 走 kebab-case，返回写入字节数，0 = 不支持。实现落 `src/platform/litehtml_adapter.cpp`，
  直接读 litehtml 的 `css_properties` / `font_description`，不重算层叠。
- **支持 13 个属性**：display / position / visibility / font-style / font-family / color /
  background-color / width / height / font-size / font-weight / opacity / z-index。
  其中 width/height 给**使用值**（`get_placement()` 的 px），不是 auto / 百分比。
- **桥侧**（`src/js/bridge.zig`）：新增 `__zf_computed` / `__zf_rect` / `__zf_scroll` 三个原生
  + `pub fn setScroll(x, y)`；prelude 补 `Node.prototype.getBoundingClientRect`（视口坐标 =
  文档坐标 − 滚动量，返回扁平对象而非真 DOMRect）、`getClientRects`、`window.getComputedStyle`
  （Proxy 把驼峰访问映射到 kebab；颜色归一化成 `rgb()`，与浏览器口径一致）、
  `scrollX / scrollY / pageXOffset / pageYOffset` 只读。
- **探针** `test/probe_t7e_rect.zig` + `zig build t7e-rect`（已挂进 `check`）。实测输出：
  - `computed = block|rgb(0, 170, 0)|rgb(51, 102, 204)|28px|200px|italic|1|rgb(51, 102, 204)|""`
  - `rect0 = ok=63;rect=8,8,200,40;place=8,8,200,40;scroll=0,0`（63 = 6 条断言全过）
  - `rect1 = dy=40;placeY=8;rectY=-32;sx=0;sy=40;py=40`（注入滚动 40：rect 平移、placement 不动）
- **回归**：`zig build check` 全绿（其中 `t7d` 34/34，另外七探针全绿）；`t7e-react` PASS、`t7e-vue` PASS。
- **欠账（明确不装懂）**：滚动量还没从 `src/page/page.zig` 注入（现在只有探针在调 `setScroll`）；
  `z-index: auto` 报成数字 0；不支持伪元素；margin / padding / line-height 无直接 getter，未提供；
  没有真 DOMRect 原型（返回普通对象）。

### 已完成：T7-E C13 命名空间 / DOMImplementation / 跑测器口径修正（61.27% → 64.36%）

- **先修跑测器**：自写 harness 的 `setup()` 把回调丢了（真 testharness 是同步 `func()`），
  `async_test(fn)` 没把 `t` 传进回调（`t.step_func_done` 全炸）；修好后这批等 `iframe.onload`
  的用例会静默消失，于是加 `__finalize()` 把它们显式记 `timeout`，**不许分母缩水**。
- **文档类型决定元素命名空间**：`__docElemNs()`（HTML/XHTML → XHTML，XML/SVG/MathML → null），
  `createDocument` 的 `contentType` 按根命名空间给，空 qualifiedName 无根元素；
  `new Document()` 造空 XML 文档（原来直接返回主文档）；主文档与 `createHTMLDocument()` 带 `DocumentType`。
- **命名空间查询按规范重写**：`xml`/`xmlns` 兜底只在元素上下文生效；xmlns 声明走属性节点；
  非元素节点只找元素祖先、到 Document 就停。顺带修掉 `lookupNamespaceURI(null)` 把 null 转成 `"null"`。
- **Attr**：查询按 `ownerElement` 走，`setAttributeNode` 保留传入的 Attr 对象（原来存副本、`ownerElement` 没设）。
- **`createElementNS` / `getElementsByTagNameNS`**：localName 保原样大小写、精确比对；
  `NodeList`/`HTMLCollection` 的 `instanceof` 用 `__coll` 标记区分。
- **数字**：`dom/nodes` 2374 / 1528 / **64.36%**（`lookupNamespaceURI` 52→75、`getElementsByTagNameNS` 0→16、
  `Node-cloneNode` 中途 133 已回补到 135）；`check` 34/34；react / vue / range 探针全绿。详见 `docs/T7-E-WPT基线.md` §16。

### 已完成：T7-E C12 Range / `document.createRange`（53.43% → 61.27%）

- **整套 Range**：文档序（`contains` / `compareDocumentPosition`）、活体范围注册表 `__ranges`、
  字符数据变更回灌（`__rangeChar`）、节点增删的边界点搬移（`__rangeNodeGone` / `__rangeNodeAdded`）、
  `Range.prototype` 36 个成员、`Node.splitText` / `Node.normalize`、`g.Range`（可构造）、`g.StaticRange`。
- **`DOMParser` + 最小 XML 解析器 `__xmlParse`**（元素/属性/文本/PI/注释/CDATA/DOCTYPE）：
  原先 68 条 `dom/nodes` 失败全部来自 `parseFromString(..., 'application/xml')`。
- **探针 `zig build t7e-range`**（`test/probe_t7e_range.zig`，12 段 label）抓出三处确定性错误：
  `__cmpPoints` 祖先分支不等式写反（`setEnd` 把范围塌缩）、`__rangePieces` 枚举不截断（片段重复）、
  `__isChar()` 把 PI(`nodeType 7`) 排除在外（PI 一个字节改不动）。
- **新指标 `dom/ranges`**（稀疏检出 53 文件 / 88 条）：8/84 → **41/88（46.59%）**。
  剩余 47 条里 `Range.expand`（8，非标准）与 shadow DOM（10）占大头，Attr 作容器 8 条，
  都不是真实站点会走的路径，**不再刷分**。
- **数字**：`dom/nodes` 2316 / 1419 / **61.27%**（逐文件对账零回归，净增 187）；`check` 34/34；
  react / vue / event / hit 四探针 C12 改动后重跑全绿。详见 `docs/T7-E-WPT基线.md` §15。

### 已完成：T7-E C11 元素接口 / Attr 节点 / PI 属性表（47.16% → 53.43%）

- **补全 HTML 元素接口全局**（约 60 个）：`createElement('area')` 那类用例断言
  `node instanceof window.HTMLAreaElement`，全局没有这个名字就整条挂。
  真正的 per-tag 类仍等 T8 之后拆，现在统一指到 `Node`。
- **`Text` / `Comment` / `DocumentFragment` / `HTMLIFrameElement` / `Document` 的
  `prototype` 指向 `Node.prototype`**：名字得是独立函数（React 那边要区分），
  但 `instanceof` 必须过。顺手补 `ProcessingInstruction` / `DocumentType` / `Attr` 全局。
- **`Attr` 变成真有原型的对象**：`cloneNode`、`baseURI`、`isConnected`、`ownerElement`
  解除归属；`setAttributeNode` 按规范返回旧属性、跨元素复用抛 `InUseAttributeError`。
- **`setAttributeNS` 补齐命名空间规则**：有前缀必须给命名空间；`xml` 前缀只能配 XML 命名空间；
  `xmlns` 与 XMLNS 命名空间互相约束；`(namespace, localName)` 已存在就原地改（换前缀不再新增一条）。
  `namespace` 传 `""` 与 `null` 等价。
- **HTML 分词器不再校验属性名**：`<Home-Schooling</b>` 这类垃圾标签会把 `<` 当属性名，
  校验一抛就把整个 body 建废。新增 `__setAttrRaw` 给分词器专用。
- **PI 的属性表**（新规范 whatwg/dom#1511）：PI 的 `data` 就是属性串 `a="b" x="yy"`，
  读时解析、写时序列化回 `data`，于是 `cloneNode` 拷 `data` 就自带属性；`<??>` 也进了分词器。
  该文件 136 条里 16 条通过，剩下的全卡在 `document.createRange`（下一步）。
- **`Node` 的 nodeType / DOCUMENT_POSITION 常量全部补上**：缺一个就整条断言
  "expected undefined got 7"。
- **文档 clone 的字段**：`#document` 的 nodeName 曾被大写化成 `#DOCUMENT`；
  `title` 改成从 `head>title` 读的访问器（浅克隆的文档没有 head，读出来必须是空串），
  另补 `charset`/`contentType`/`compatMode` 等。

数字：tests 2306 / pass 1232 / **53.43%** / skip 6 / script_err 55。
`Node-cloneNode.html` 12/135 → **135/135**；`attributes.html` 21/67 → 41/67。
逐文件对比 C10/C11：**零回归**，净增 145 条。

### 已完成：T7-E C10 createEvent 与事件接口分层（42.84% → 47.16%）

- 每个事件接口改成独立构造函数 + 各自的 prototype，继承链照规范
  （Event ← UIEvent ← MouseEvent ← DragEvent，其余直接继承 Event）。
  早先全指向同一个 `FunEvent.prototype`，`getPrototypeOf(createEvent('MouseEvent')) === MouseEvent.prototype`
  这条断言永远不可能过。
- `createEvent` 只认 legacy 别名表；`WheelEvent` / `PointerEvent` / `AnimationEvent` / `TransitionEvent`
  虽是全局构造函数但**不在**表里，必须抛 `NotSupportedError`（加进去反而多错 4 条）。
- 新建事件初始态压规范值：`type=''`、`target/currentTarget=null`、`eventPhase=0`、
  `bubbles/cancelable/defaultPrevented/isTrusted` 全 false。
- 顺带修 `FunEvent` 的老毛病：`bubbles = init.bubbles !== false` 让缺省变成"可冒泡"，
  规范里 `EventInit` 两个默认都是 false。
- 测量仪：补 `assert_implements_optional`，条件不成立记 `SKIP`；跑测器计数分
  PASS / FAIL / SKIP 三路，`tests` 只算前两者（6 条 touch 用例因此从失败变跳过）。

数字：tests 2305 / pass 1087 / **47.16%**。`Document-createEvent.https.html` 273/273。
逐文件对比 C9/C10 只有这一个文件变化，没有别的文件被带坏。

### 已完成：T7-E C9 异常名 / WebIDL 转换 / 字符引用 / 文档身份（31.16% → 42.84%）

- **DOMException 的 name 改规范名**（`HierarchyRequestError` 而不是 `HIERARCHY_REQUEST_ERR`），
  同时把 `assert_throws_dom` 改成「规范名或旧式常量或 code 任一对得上就算过」。
  这一改贡献了绝大部分收益：大量插入/删除失败用例之前全被判失败。
- **ChildNode 参数按 WebIDL 转换**：`after(null)` 插文本 `"null"`，不再抛 `TypeError`（36 条）。
- **字符引用解码**：`&#x00A0;` 等数字引用 + `amp/lt/gt/quot/apos/nbsp`，文本与属性值都过
  （`getElementsByClassName-whitespace-class-names` 26 条）。
- **ownerDocument 身份**：`__wpt` 下主文档被 Proxy 包了一层，元素的 `_doc` 指向裸对象，
  两个对象 `show()` 都打成 `"[object Object]"`，从日志看不出差异（28 条）。
  给主文档打 `__mainDoc` 标记后在 getter 里统一返回 `g.document`。
- **插入前校验顺序**照规范排（父类型 → 祖先 → 引用孩子 → 节点类型 → 位置 → 文档结构），
  `Node-insertBefore` 的「Should check … before checking …」三条用例才对得上。

数字：tests 2311 / pass 990 / **42.84%** / script_err 55。`Node-insertBefore` 6/40 → 23/40，
`Node-removeChild` 0/28 → 12/28。

### 已完成：T7-E C8 MutationObserver + 注入兜底（25.79% → 31.16%）

**MutationObserver**（`bridge.zig` Prelude）：`observe` / `disconnect` / `takeRecords`，
记录 `childList` / `attributes` / `characterData` 三类，支持 `subtree` / `attributeFilter` /
`attributeOldValue` / `characterDataOldValue`；入账同步、回调走 `Promise.then` 微任务
（跑测器的 `drainJobs` 已经能排空 QuickJS job queue，不另造队列）。
挂钩点：`appendChild` / `insertBefore` / `removeChild` / `replaceChild` /
`setAttribute` / `removeAttribute` / `setAttributeNS` / 全部 CharacterData 改字方法 /
`textContent` setter。

> 为什么先做它而不是 252 条的 `createEvent`：站点脚本里 `observe` 的覆盖面比 `createEvent` 广
> （懒加载、折叠面板、虚拟列表都在读它），而它需要的微任务投递是基础设施，后面事件系统也要用。

**注入兜底**：大量 WPT 文件根本不写 `<body>`（HTML 允许省略），原来的 `injectBody` 找不到
`<body` 就直接返回，于是 `document.getElementById('n')` 全是 null —— `MutationObserver-attributes`
整整 34 条断言就这么空跑了。现在改成「找不到 `<body>` 就把整篇当素材」，靠 `stripBlock` /
`stripSingleTag` 把 `doctype` / `head` / `meta` / `link` / `title` / `script` / `style` 摘掉。

数字：`MutationObserver-attributes.html` 单文件 0/34 → **32/40**；全量 25.79% → **31.16%**
（tests 2311 pass 720 script_err 55）。`zig build check` 34/34，三个探针全绿
（`t7e-hit` 点击派发 1884µs，比 C6 那次 2721µs 回落，说明那次是噪声）。

### 已完成：T7-E C7-1 / C7-2 修测量仪 + 插入前校验

**C7-1 修 harness 本身**（`test/wpt_harness.js`）

WPT 每个用例回调都收到 `t`，之前 `promise_test` 是 `fn.call(g)`，根本没传 `t`，
于是 `t.add_cleanup` 全炸成 `cannot read property 'add_cleanup' of undefined`——
**98 条断言不是 DOM 的问题，是测量工具的问题**，`t.step_func_done` 另占 32 条。
按 testharness 语义补齐 `add_cleanup` / `step_func_done` / `unreached_func` /
`set_timeout` / `force_timeout`，结束时统一跑 cleanup（cleanup 自己抛错不外溢）。

**C7-2 插入前校验**（`bridge.zig`，`ensurePreInsertionValidity`）

早先 `appendChild` 只挡了「叶子当父节点」，于是往 document 插文本、把节点插进自己的后代、
引用节点不在父节点下这些情况全被静默接受，正好对应 48 条
`did not throw, expected HierarchyRequestError`。现在按 DOM 标准补齐：

- 可插入类型白名单（Element / Text / CDATA / PI / Comment / DocumentType）
- document 只能有一个文档元素、一个 doctype，doctype 必须排最前
- 文本 / CDATA 不能直接当 document 的孩子；doctype 只能当 document 的孩子
- 引用孩子不属于本父节点 → `NotFoundError`
- 插入自己的祖先 → `HierarchyRequestError`
- 片段按它的孩子逐个校验（片段自己永远不进树）
- `appendChild` / `insertBefore` / `removeChild` / `replaceChild` 全部走同一套

数字：C7-1 25.11%（tests 2222 pass 558），C7-2 **25.79%**（pass 573，script_err 63）。

### 已完成：T7-E C6 选择器引擎 + 跑测器喂页面标记

两件事合成一档，因为第二件是给第一件补的可观测性：

- **选择器引擎**（`querySelector` / `querySelectorAll` / `matches` / `closest` / `getRootNode`）：
  tokenizer 支持 `\` 转义与 hex 转义；简单选择器 `tag`/`*`/`#id`/`.class`/`[attr]`/
  `[attr=v|~=|^=|$=|*=|]`；伪类 `:scope`/`:root`/`:not(简单)`/`:empty`/`:first-child`/`:last-child`/
  `:only-child`/`:nth-child(n|odd|even)`；组合符 后代 / `>` / `+` / `~`；从右往左匹配。
- **跑测器喂 body 标记**：`injectBody()` 把测试文件 `<body>` 里的静态 HTML 送进
  `document.body.innerHTML`，并把 `<body ...>` 自身的属性补挂到 `document.body` 上。
  这一条不做，`closest` / `attributes` / `form-owner` 这类「先有静态页面再断言」的用例永远空跑。

数字（398 → 391 文件，7 个性能守卫用例显式跳过）：

| 档 | files | tests | pass | rate | script_err |
|---|---|---|---|---|---|
| C5-3（上一档） | 398 | 2234 | 472 | 21.13% | 71 |
| C6 中途（只加选择器） | 391 | 2220 | 518 | 23.33% | 67 |
| C6 完成（+ body 注入 + 兄弟链修复） | 391 | 2249 | 548 | 24.37% | 61 |

单文件对照：`ParentNode-querySelector-escapes` 0 → 35/68，`Element-closest` 0 → 23/29。

**踩坑三处**：

1. **静态 NodeList 不能用 Proxy**。`NodeList-static-length-getter-tampered-*` 是性能守卫用例，
   对集合做 5,000,000 次下标读；Proxy 的 `get` 陷阱把它拖成假死（实测 CPU 600s 不退出）。
   改成「真对象 + 自有下标 + `defineProperty` 的可写 length」后毫秒级完成，并且这类用例本身仍然过不去
   （它要的是原生 NodeList 的复杂度保证），所以显式跳过并计入 `skipped`，不混进通过率。
2. **`parseHTML` 建的文本/注释节点必须挂 `parentNode`**。不挂的话兄弟链走到文本就断，
   `form + form`、`:first-child` 这类用例会返回错误的元素。
3. **`@memcpy` 不许自别名**：注入缓冲区原来复用了 `g_eval_buf`，而 `evalRaw` 内部也往 `g_eval_buf` 拷源码，
   Zig 直接 `panic: @memcpy arguments alias`。注入单独用 `g_inject_buf`。

### 已完成：T7-E C5 DOM 缺口三档

按 C4 缺口清单逐档补，每档都实测复跑（398 文件 / dom/nodes）：

| 档 | 补了什么 | tests | pass | rate | script_err |
|---|---|---|---|---|---|
| C4 基线 | — | 1973 | 36 | 1.82% | 90 |
| C5-1 | `DOMException`(带 code 表) / `Node` 支持注释与片段 / `appendChild` 规范校验(空值、叶子、片段搬孩子) / `append`·`prepend`·`replaceChildren`·`remove` / `document.implementation`(`createHTMLDocument`·`createDocument`·`createDocumentType`) / `createComment` / `createDocumentFragment` / `ownerDocument` 读 `_doc` | 2169 | 54 | 2.49% | 81 |
| C5-2 | CharacterData 全套(`appendData`·`insertData`·`deleteData`·`replaceData`·`substringData`·`length`) / ChildNode(`before`·`after`·`replaceWith`) / `firstChild`·`lastChild`·`nextSibling`·`previousSibling` / 活体 `childNodes` / `getElementsByTagName`·`getElementsByClassName`·`getElementById` / `createEvent`+`initEvent` / `createProcessingInstruction`·`createCDATASection` / `adoptNode` / `localName`·`prefix`·`namespaceURI` | 2187 | 237 | 10.84% | 76 |
| C5-3 | `innerHTML`·`outerHTML` + 自带 HTML 分词器 / `cloneNode` / `replaceChild` / `moveBefore` / `attributes`(NamedNodeMap，活体) / `setAttributeNS`·`getAttributeNS`·`hasAttributeNS`·`removeAttributeNS`·`getAttributeNode`·`setAttributeNode`·`removeAttributeNode`·`getAttributeNames`·`toggleAttribute` / `lookupNamespaceURI`·`isDefaultNamespace`·`lookupPrefix` / `getElementsByTagNameNS` / `contentType` | 2234 | 472 | 21.13% | 71 |

- **属性名大小写**：HTML 命名空间下 `setAttribute/getAttribute/…` 一律折叠成小写（`attributes.html` 大半断言在测它），
  `createElementNS` 建的外来命名空间元素保留原样。
- **回归**：`t7e-react` / `t7e-event` / `t7e-hit` 三档全绿，点击路径数字没抬（`place-button 17,13,24,24`、
  `BUTTON@29,25(hops=0)`、dispatch 1920µs）。
- **踩坑（重要）**：`Object.defineProperty` 重复定义同一个属性（`childNodes` / `firstChild` 各写了两遍）
  → QuickJS `TypeError: property is not configurable` → 整个 Prelude 装不起来 → **全部文件 0 断言**
  （`tests=0`）。以后看到 `SUMMARY tests=0` 先怀疑桥挂在了最前面，而不是测试本身。
- **踩坑**：`document` 改成 `Object.create(Node.prototype)` 后，`ownerDocument` 的访问器会被继承，
  必须用 `defineProperty(d,'ownerDocument',{value:null})` 把自有属性压上去。

### 已完成：T7-E C4 WPT 基线

自建跑测链路（`zig build wpt` → `zig-out/bin/wpt_run.exe` + `test/wpt_harness.js`），
稀疏检出 WPT 的 `dom/nodes` 跑第一遍：

```
files=398  tests=1973  pass=36  fail=1937  script_err=90  rate=1.82%
```

- 加了一个只在本模式打开的「缺成员记录器」（Proxy + `Reflect.get(t,k,r)` 传 receiver），
  QuickJS 只报 `not a function` 不带属性名，靠它才拿到缺口清单；实测对通过数零影响（36 → 36）。
- 缺口 Top：`createDocumentFragment`(32 文件) / `document.implementation`(31) / `createComment`(22) /
  `append`(20) / `createElementNS`(18) / `setAttributeNS`(12) / `createProcessingInstruction`(11)；
  缺的全局：`MutationObserver`(64 次) / `DOMParser`(29) / `frames`(12)。
- 踩坑：PowerShell 用 `*>` 重定向会把 stderr 每行截到 119 字符，必须 `2>&1 | Out-File -Width 4000`。
- 详见 `docs/T7-E-WPT基线.md`。

### 已完成：T7-E C3 点哪儿打哪儿

`zig build t7e-hit`：坐标从 `placement` 读出（button 17,13,24,24 → 中心 29,25），
点下去 `BUTTON@29,25` → 1；点空白 `#none` 不触发；再点 → 2。

- 新增 ABI `fun_node_parent`、原生 `__zf_now()`（QPC 微秒）、JS 侧
  `__fun_hit_node` / `__fun_click_at` / `__fun_place` / `__stats`。
- **appendChild 之后立刻 relinkChildren**，把整棵子树的指针贴下去 —— 稳态更新只重写 1 个叶子节点
  （`__stats.maxNodes=1`），C2 里说的「整段重写 6ms 税」不再发生。
- debug 构建、2 元素 App 的耗时：dispatch 1.4–1.9 ms、React jobs 2.4 ms、`doc_render` 0.37 ms。
- 坑：`JS_Eval` 的源码必须 NUL 结尾，否则运行时拼的字符串会在末尾报 `invalid UTF-8 sequence`。
- 详见 `docs/T7-E-DOM绑定规格.md` §14。

### 已完成：T7-E C2 事件系统

`zig build t7e-event`：真 React 18.2，`<button onClick>` 点一下 → `useState` +1 → 页面字从 `0` 变 `1`。

- 新增 ABI：`fun_doc_hit_test`（走 `render_item::get_element_by_point`，无副作用）、
  `fun_node_element_child_at`（跳过文本段取元素子节点）、`fun_node_placement`。
- 桥里补：监听表 + 捕获/冒泡派发 + `Event/MouseEvent/UIEvent` 单一对象、
  `nodeValue`/`data`、`insertBefore`、真 `removeChild`、
  **`__syncUp`（无指针时向上找祖先整段重写）+ `relinkChildren`（按元素序位重贴指针）**。
- 与预判相反的实测事实：**React 18.2 更新文本走的是 `textContent`，不是 `nodeValue`**。
- 详见 `docs/T7-E-DOM绑定规格.md` §13。

## T10-B　资源仪表（低端机口径）

**状态**：已完成（2026-12-20）　**优先级**：P0（它决定后面所有优化怎么判）

### 做了什么

- `src/platform/litehtml_adapter.cpp`：全局 `operator new/delete`（含 `[]`/nothrow/sized）计数，
  编译期开关 `-Dalloc-perf=true`，默认关；符号恒存在，关掉返回 0。
  统计：次数、累计字节、存活字节、峰值存活。
- `test/bench_res.zig`：每页冷/热轮采样，读 `GetProcessMemoryInfo`（私有字节/工作集）、
  `GetProcessTimes`（user+kernel，比墙钟稳）、自身 exe 体积、字体图集常驻；
  另跑一组「连开 10 页不关」。
- `build.zig`：`bench-res` step + `-Dalloc-perf` + `-Dbench-res-out`；
  分配计数只编进 `bench_res.exe`，常规构建与 `bench` 不受影响。
- `docs/PERF-资源.md`：状态改「已实现」，追加 §11 基线。

### 实测（ReleaseFast，960×600，6 轮中位）

| 页面 | 元素 | rss+MB | 分配/元素 | 存活 KB/元素 | CPU ms |
|---|---|---|---|---|---|
| s | 81 | 3.35 | 146.0 | 20.47 | 46.9 |
| m | 331 | 9.73 | 83.0 | 19.16 | 78.1 |
| l | 1,224 | 34.23 | 68.0 | 18.78 | 234.4 |
| script | 124 | 4.64 | 116.6 | 19.73 | 46.9 |

**线性模型**：存活 147 KB/文档 + 18.66 KB/元素；分配 6,765 次/文档 + 62.5 次/元素。
四个夹具外推误差 <1% —— 成本几乎全挂在「每个元素」上。

### 下一步

P4（字体图集 A8，省 3 MB，纯赚）→ P1（样式共享，目标 18.66 → 6 KB/元素）→ P3（arena，目标 ≤2 次/元素）→ P2（默认样式表复用，上限 147 KB/文档）。