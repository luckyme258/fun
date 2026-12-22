# 待办 / 工单

状态取值：`待开工` · `进行中` · `阻塞` · `待复验` · `已完成`
最后更新：2026-12-22

> **体量提示**：本文件已到 **163 KB / 1,858 行**（2026-12-22 实测），早已超过"能读"的限度。规则：
> **状态总览（顶部表）必须留在这里**；已完成条目整段搬到 `docs/TODO-归档.md` 并留一行指针，
> 详细条目超过 ~15 KB 的按 T 段拆到 `docs/TODO-T1x.md`。**下一步动作（未做）**：把已完成条目迁走，目标压到 600 行内。
>
> 文档地图见 [`docs/README.md`](README.md)：谁权威、哪些只归档、哪些还没实施。

## 状态总览

| 编号 | 事项 | 优先级 | 状态 | 前置 |
|---|---|---|---|---|
| T7-A | litehtml 落到 `third_party` 并接进 `zig build check` | P0 | 已完成 | — |
| T7-B | 真窗口 + DXGI swapchain + 事件驱动脏区 | P0 | 已完成（GDI 全绿，DXGI 待 Session 1 复验） | T7-A |
| T7-C | 真页面上屏 + 导航与地址栏 | P1 | 已完成（17/17） | T7-B |
| T7-D | 可变树验证（改节点 + 重排，像素对账） | P0 | 已完成 | T7-A |
| T7-S | 真实站点体检（抓真电商站跑 litehtml，量构成与耗时） | P0 | 已完成 | T7-A |
| T7-E | QuickJS 接入 + DOM 绑定（WPT 全量清单 407 文件） | P0 | 进行中（**7371 / 8187 = 90.04%**，逐文件 DOWN 0，2026-12-22 `wfull38`；开工基线 2868 / 1480 / 65.96%，累计 **+4503 过**。最近五批：Q20 classList+window 事件、Q21 iframe 帧源三处断点、Q22 名字与命名空间校验、Q23 XMLDocument 一家、Q24 无 src iframe 与文档工厂方法上原型。`dom/ranges` 仍是 C13 时点未复跑；React 18.2 / Vue 3.5 双哨兵全绿） | T7-D |
| T7-W | WPT 跑测器（自写 harness）与真 testharness 的语义对齐 | P2 | 进行中（`setup` / `async_test(t)` / `__finalize` 已修；**iframe 的 `load` 派发 JS 侧已有（T7-F-A）**，缺的是 harness 侧把 iframe 文档接进来；仍缺真实定时器、超时机制） | T7-E |
| T7-F | iframe / 子文档加载（多文档模型 + 上屏） | P1 | **T7-F-A / T7-F-B 都已完成（2026-12-20）**：DOM/事件（`contentDocument`/`contentWindow`/`load`）+ 真上屏（同一 canvas 第二份文档、画在父文档之后、裁到 iframe 盒子）；`t7e-iframe` A1–A22、`frames` B1–B9 全过，check exit=0。未做：层叠顺序、点击穿透、嵌套、网络内容来源 | T7-E |
| T7-F-C | iframe 跨文档对账 + 点击穿透 + 嵌套 | P2 | 待开工（父改子/子改父出字对账、shell 命中接 `Frames.hitTest`、嵌套一层） | T7-F |
| T7-W-B | `__missing` 记录器判定修正（已知名集合 + `_`/`__` 黑名单） | **完成**（2026-12-20） | 已修并全量复测：命中 **11,005→264 次**、名字 62→**45**、`parentNode`/`_attrNodes`/`_ln`/`_prefix`/`toJSON` **全归零**，真缺项次数分毫未变（`attachShadow` 45、`focus`/`form` 16、`firstElementChild`/`parentElement` 15），WPT 成绩逐条一致 1,534/840/64.62%。实现＝三层判据（`k in t` + `__noteOwn` 登记实例自有属性 + `_`/`NON_API` 黑名单），详见 `docs/T7-E-WPT基线.md` §18-3b、`docs/T7-E-失败聚类-2026-12-20.md` §3。原判断仍成立：**不是「改 `k in t` 沿链判」——`t` 本来就是 `Node.prototype`，`in` 已沿链；真因是 `parentNode` 等成员是**实例自有属性**、从不在原型上，加上 `_attrNodes`/`_ln` 等内部字段被当成「缺 API」记。**11,005 次命中里 10,741 次（97.6%）是噪音，真缺只有 37 个名字 264 次。** 判据：`parentNode`/`_attrNodes`/`_ln`/`toJSON` 命中归零，`attachShadow`(45)/`focus`(16)/`firstElementChild`(15) 等真缺项仍在榜 | T7-E |
| T7-W-C | iframe 帧源接线（DOM 层） | **P1**（设计已出 2026-12-20） | 见 `docs/T7-W-C-帧源接线设计.md`。**结论更正：不动 C ABI** —— 跑测器 `wpt_run.zig:29` 直接 `@import("bridge")`、`runOne:533` 用 `bridge.install(ctx, doc)` 装 JS，所以钩子接在 Zig 层（`bridge.setFrameLoader` + 原生函数 `__zf_frame_fetch`）即可，`canvas.h` 一个符号不加、`fun_host` 一条回调不加。真因是三处缺口：① `g.__frameLoad` 全仓调用方 **0 个**（能力有、没人触发）② `bridge.zig:2864` 把 `sub.contentType` 写死 `text/html`（.xhtml/.xml/.svg 必判错）③ `createElement` 的命名空间没按文档类型走。判据：`Document-createElement-namespace.html` 的 **40 条 timeout 归零**、该文件 pass ≥ 20/51、全量 rate +≥1.6 个百分点（若 rate 不动而 timeout 归零，说明只是 timeout 变 fail，不算修好）。实现 2026-12-20 已落地并**单文件验证 51/51**（40 条 `timeout` 全消），全量复测：目标文件 51/51 ✅、其余 389 文件逐条一致 ✅；**判据③（rate +1.6pp）作废**——分母 2374→4348 是 `ParentNode-querySelector-All.html` 由 1 条变 1975 条造成，跨轮比 rate 会把收益读成退步（64.62 → 64.44），改看 pass 绝对值 1534→2802。详见 `docs/T7-E-WPT基线.md` §19。首次全量复测**静默无效**的根因：用例是 IDL 赋值 `f.src = ...`，桩不做属性反射，只读 `getAttribute('src')` 永远拿到 `null` → 钩子直接 return，连 `FRAME-MISS` 都不打。修法＝先读 `node.src`，空再回退属性 | T7-W |
| T7-W-E | `querySelector(All)` 选择器覆盖面（帧源通了以后新暴露的一块） | **P2**（2026-12-20 立单） | **单文件已做满：1975/1975（100.00%）**，2026-12-21。路径：1228/747 → 加 `FUN_WPT_FAILPRINT` 可配后全量归因 → 五轮语法严格化（1338→1718）→ 伪类全套 + 帧文档属性 + NodeList 身份 + 组合器祖先截断（1946→1955→1967→1975）。详见 `docs/T7-E-WPT基线.md` §22-7 ~ §22-10。全量 391 文件对账**已完成**（`wfull2`）：**84.25% = 4348 / 3663 过 / 685 失败，回退文件 0 个**，见 §23-1。剩余：`escapes` 余 33 条（NUL / 代理对 / 越界码点应替换成 U+FFFD / 结尾反斜杠） | T7-W-C |
| T7-W-F | IDL 属性反射缺失（`el.src` / `el.href` 赋值不落属性） | **P1**（2026-12-20 立单） | 我们这层桩只在 `setAttribute` 时写 `_attrs`，`el.src = 'x'` 只落成实例自有属性：① 真站点里 JS 建的 `<img>` 设了 `.src` 不会触发取图（`__serialize` 里没 src，litehtml 也就不会来要图）；② WPT 记录器把这类读取记成缺 API（批 1 那轮全量里 `Node.src` 出现 **31 次**，其中相当一部分是 T7-W-C 自己 `__frameStart` 读 `node.src` 读出来的噪音）。修法：给 URL 类属性（`src`/`href`/`action`/`poster`）建一张反射表，`defineProperty` 成 get/set 对；`__frameStart` 改 `hasOwnProperty` 判断，别让自家读取进噪音统计 | T7-W-C |
| T7-W-D | DOM 缺 API 补齐（按族分批，元素兄弟族优先） | **P1**（2026-12-20 立单） | **批 1（A 族六件）已完成 2026-12-20**：`firstElementChild`/`lastElementChild`/`childElementCount`/`parentElement`/`previousElementSibling`/`nextElementSibling` 全挂上（走 `nodeType === 1` 过滤），全量 `pass` **2802→2848（+46）**、19 个文件全涨零回退、`tests` 分母不变、A 族名字在缺名表里**归零**（45 个名字→35 个，727 次→671 次）。批 2（`isEqualNode`/`isSameNode`/`defaultView`/`hasAttributes`）2026-12-20 已落地（§21）；**批 3（`insertAdjacent*`）2026-12-21 已落地并测过**：`Element-insertAdjacentElement` 6/6、`Element-insertAdjacentText` 6/6、老文件 `insert-adjacent` 1→14，见 §23。剩批 4（`form`→`focus`）：**`form` 已完成**（`form-owner-after-move` 0→12，具名访问 + `Node.form` getter）；**`focus` 首批 11/23**（`fire-focusin-focusout` 4/5、`focus-within` 3/5、两个 fieldset blur 各 1/1、`listed-form-element-reset` 2/6、`focus-preserve` 0/5），余项按三类：① 样式/inert 造成的焦点修复（含 `focus-preserve` 5 条）② `attachShadow`（建议单独立批）③ `getSelection`。详见 `docs/T7-E-WPT基线.md` §20、§24 | T7-W-B、T7-W-C |
| T9 | 构建优化级别：`-Doptimize` 为何被拒 | P2 | 已完成（结论：`-Drelease` = ReleaseSmall；新增 `-Dfast` = ReleaseFast，性能口径） | — |
| T10 | 性能仪表（bench）：六段分档 + JSON + 基线 | P1 | 已完成（`zig build bench -Dfast`，口径见 `docs/PERF-口径.md`） | T7-E |
| T10-B | 资源仪表（bench-res）：内存/分配/CPU/体积 + 样式拆解 | P0 | 已完成（`zig build bench-res -Dfast -Dalloc-perf=true`，见 `docs/PERF-资源.md`、`docs/P1-样式拆解实测.md`） | T10 |
| T10-C | 性能验收 v1（四条线：rss/元素内存/分配/CPU 时间） | **P0**（2026-12-22 立单） | 进行中（口径见 `docs/PERF-资源.md` §2，拆解见 `docs/P1-样式拆解实测.md`；当前 l 页 34.2 MB / 234 ms / 18.78 KB 每元素 / 68 次分配每元素，四条线全部超线，优化未开工） | T10-B |
| T11 | 下载：点链接即存（MVP）+ aria2 集成（后续） | P2 | 待开工 | T7-C |
| T12 | 地址栏真输入（WM_CHAR 字符通路 + 剪贴板粘贴） | P0 | 已完成（`zig build t7c-page` 21/21，`check` exit=0） | T7-C |
| T13 | 网络第一刀：WinHTTP 主文档 + 字符集解码 | P0 | 已完成（`zig build net -Dfast` 7/7；example.com 200 / 577 B / 1026 ms / utf-8） | T12 |
| T14 | 地址栏关键词搜索（不做表单，关键词转搜索引擎） | P0 | 已完成（`zig test src/page/url.zig` 8/8） | T12 |
| T15 | 外链 CSS（`<link rel=stylesheet>` + `@import`，限量限时） | P0 | 已完成（zig build css 离线 7/7；163.com 真站 2 张 / 84 KB / 173 ms） | T13 |
| T16 | 图片：抓取 + 解码即缩放 + 64 MB LRU | P0 | 已完成 | T15 |
| T16-B | 大图解码代价（stb 全解+box 缩 vs WIC 解码器降采样）：加进资源仪表 | P2 | 待开工 | T16 |
| T17 | 外壳体验四件（进度条 / 手型与链接底纹 / 点击涟漪 / 分段日志） | P1 | 已完成（2026-12-22，代码在工作区，**未 commit**） | T12 |
| T17-A | 首屏先出（脚本前先上屏一帧） | P0 | 已完成（`openShell` / `runScripts` 拆分；必应页 `可滚高度` 早于脚本打印） | T17 |
| T17-B | 导航失败页说人话（403 / 壳页 / 需登录） | P1 | 已完成（4xx 单独出错误页；空白页三行文案；**未在真机复验**） | T17 |
| T17-C | 跨域资源并发抓（外链脚本 / 样式表 / 图片，预扫 + 4 路并发 + 缓存） | **P0** | 待开工。**2026-12-22 晚升级**：跨域资源是**串行阻塞解析**的，必应页 6 个跨域样式表就吃掉 840 ms 且全挡在首屏前；Notion 54 个 script 里 47 个外链，同理。真正的主线提速点在这里，不在 CPU（见 `docs/PERF-网络混入parse-2026-12-22.md` §7） | T19 |
| T17-D | 外链脚本跨页缓存（LRU） | P2 | 待开工 | T17-C |
| T17-E | 页面没变就不重排 | P2 | 待开工 | T17-A |
| T18 | **发布档崩溃**：脚本跑完后的第二次 `fun_doc_render` 崩 0xC0000005 | **P0 阻塞** | 排查中（WER 偏移 `0x69b42`，两次一致；debug 不崩）。**2026-12-22 复核**：`bench -Dfast` 跑 5 页 ×10 轮**零崩溃**，且 bench 走的是同一条 `runScripts → rerender` 链 → 「litehtml 二次 render 在 O3 必崩」的旧结论**被证伪**，改为「只在桌面路径触发」。四个差异维度与二选一方案见 `docs/T18-发布档崩溃-2026-12-22.md` | — |
| T19 | **parse 慢的真因归因**（六段表说 85% 在 parse，但 gumbo 只 7 ms） | **P0** | **已定性：parse 里 86%+ 是网络等待，不是解析**（`import_css` 本体 0.85 μs；必应页 6 个 `r.bing.com` 绝对 URL 被 bench 真发出去，每次 114–177 ms）。原归因文档 `docs/PERF-parse归因-2026-12-22.md` 的核心结论**已被推翻**，改看 `docs/PERF-网络混入parse-2026-12-22.md` | T10 |
| T19-A | `import_css` 每回调一次新建并清零 512 KB 缓冲 → 改复用 | **P0** | 已完成（2026-12-22）：`pa: el_link` 2277 → 745 ms，file 页 parse 2808 → 1392 ms（debug 档）。**注意：这两个数都含 6 次真实网络往返，成绩不能算改动的功劳**，要 `-Dbench-offline=true` 重测才有效 | T19 |
| T19-B | `Caps.max_sheets = 8` 太小（必应一页 94 张样式表，真机只抓 8 张，86 张被丢） | **P0 正确性** | 待开工（改成按体积/同域限流，而不是张数） | T19 |
| T19-C | ~~`parse_attributes` 剩余 8 ms/次（745 ÷ 94）的第二来源~~ | — | **作废（前提不成立，2026-12-22 晚）**：`745 ÷ 94` 是把 6 次真实 HTTP 往返（合计 1677 ms / 2 轮）摊到 94 次调用上的假象。实测 `import_css` 本体 **0.85 μs/次**，94 次合计 80 μs。见 `docs/PERF-网络混入parse-2026-12-22.md` §5 | — |
| T21 | **parse 的单位元素成本**（离线档 l 页 81.8 ms） | **P1 进行中** | **三步已走完两步（2026-12-22）**：① **真实元素数已数出**（`bench_res`：s 81 / m 331 / **l 1224** / script 124；节点数 9825）；② `-Dlh-perf=true` **顶层三段**：`parse_html` 5 / `create_node` 15 / **`finalize` 66**（+未埋点 4 = 90 ms，与 `ph.parse` 对得上）；③ **线性已验**：`parse ≈ 2.0 ms + 0.0652 ms × 元素数`，`l` 页拟合 79.8 vs 实测 81.8（误差 2.4%），**无超线性**。**当前瓶颈（l 页）**：`finalize` 66 ms 内 `rebuild_render_tree` **29 ms（44%）** > `compute_styles` **23 ms（35%）**。**下一步**：`rebuild_render_tree` 已加三段埋点（`pa: create_render_item` / `pa: fix_tables_layout` / `pa: render_init`），待测。**注意**：`-Dlh-perf=true` 有约 10% 埋点开销（81.8 → 90.3 ms），perf 档不能当基线。数据见 `docs/PERF-parse单位元素成本-2026-12-22.md` | T19 |
| T21-A | **`script` 段在无脚本页上花 120.3 ms**（l 页 `.script = false`，却比真有脚本的 `script` 页贵 2.4 倍） | — | **已完成（2026-12-22 深夜）**：`FUN_JS_SPLIT=1` 拆出三段 —— `rt`(NewRuntime..NewContext) **0.36–0.95 ms**、`install`(22 个 defineFn + 5900 行 prelude eval) **35.0–35.6 ms**、`run` **2.5 ms**（`ran=1`）。即 script 段 **97% 是 prelude**，与页面是否含 `<script>` 无关（`l` 页的 120.3 是其上叠加堆压力，非线性）。**修法**：`Page.hasAnyScript` 大小写不敏感扫 `<script`，无则整段跳过 → `l` 页 script 段 120.3 → **0**，合计 213.8 → **105.9 ms**（−107.9，−50%）；s 页 48.8 → 14.3。残留成本见 T21-C | T10 |
| T21-B | ~~**`shapes` 统计疑似不按页重置**~~ | — | **已证伪（2026-12-22）**：`Page.draw` 返回 `shapeCount()` 差值，只在传入的 `clip` 内统计，**量的是「960×600 视口内一次绘制」的图元数，与页面长度无关**。证据：四页总高 690 / 2726 / **10019** / 1034，shapes 全 413 —— 差 14.5 倍仍相等，是定义正确的表现。**另：shapes 对性能归因无价值，页面规模看 `height`，树规模看 `elements`/`nodes`** | — |
| T21-C | **prelude 每页重编 = `shim_c` 30–38 ms**（2026-12-22 实测拆出；`shim_e` 仅 1.7–4.0 ms，占 5–9%） | **P0**（原 P2 已升级，并入 T26） | 方案就是 bytecode 缓存，见 T26 与 `docs/T24-measure批量取宽-施工单-2026-12-22.md` §10.3 |
| T22 | **交互帧口径**（bench 六段之外的第二台仪器，`FUN_FRAME=1`） | P1 | 已完成 2026-12-22：逐帧 `[frame] full/chrome/content build·submit·present·total`；真页首帧 44.59 ms（build 35.31，主因 layout）、稳态滚动 7.8–10.1 ms，并量出 present 里 96% 是 GPU→CPU 回读而非 BitBlt。`docs/PERF-口径.md` §4-C | T21 |
| T23 | **把滚动从 GPU 路径里整个搬出去**（b 条带 / c 环形像素带 / d 轮询改阻塞） | P0 | 已完成 2026-12-22（每步都过 `diffpx=0 maxdiff=0`）：典型滚动帧 9.9–12.1 → **0.19–0.25 ms**、事件→像素 0.25–0.26 ms、零 GPU 帧 7/9。`docs/PERF-口径.md` §4-D~§4-G | T22 |
| T23-f | **图集脏行上传**（`dirty: bool` → `dirty_y0/dirty_y1` + `D3D11_BOX`） | P0 | 已完成 2026-12-22 `39dd84f`：每个文字 run 都整页重传 1 MB 图集；只传脏行后冷绘制中位 27.7 → 10.8 ms、`text` 26.4 → 10.1 ms、`full` 首帧 44.59 → 21.3 ms，`diffpx=0` / `t2` 11/11。`docs/PERF-口径.md` §4-I | T23 |
| T24 | **JS 能力上限抬升**（这台 2 核机器上的上限 + 硬预算） | P1 | 立单 2026-12-22 `4ded2eb`：A 光栅离开关键路径 / B `class` 类脱离全文档 / C JS 时间控制 / D 能力阶梯 D1–D6。`docs/T24-JS能力上限抬升-2026-12-22.md` | T23 |
| T24-0 | **静置自持重绘环**（静置 17.8% CPU 的真因）取证 + 修复 | P0 | 已完成 2026-12-22 `2aebce0`：`scripts_done` 恒 false → `script_pending`，但主循环 chrome 分支永远抢先 + `tickProgress` 在 `loading` 时每轮无条件置脏 → `loadFinished()` 永不执行 → `loading` 永真。修后三场景静置 **0.00% / 0 帧**（修前 tiny 230 fps / 6.5%、长页 265 fps / 9.1%），另加六个埋点与 measure 计数器。`docs/PERF-口径.md` §4-K | T24 |
| T24-E | **度量不许复用光栅化**（`measure` 慢路径曾调 `cellFor`→`rasterize`） | P0 | 已完成 `a07bf84`：宽度改走 `advOf`（DWrite 设计单位 + GDI `GetTextExtentPoint32W` 退路）+ `cp→宽度` 表，`FUN_ASSERT_MEASURE=1` 让违规 panic。中文 48131 → 2759/4703 ns/B、`create` 1589 → 141/212 ms、`ttfp` 2156 → 359 ms、`[atlas] miss` 4716 → 554。**验收未达线**（create ≤80 / ttfp ≤150），差额拆账：建树 ~50 + paint 冷光栅 135 ms → 交 T24-A。`docs/PERF-口径.md` §4-J | T24-0 |
| T24-A | 光栅离开关键路径（A1 视口优先 / A3 磁盘字形缓存） | P0 | **A1 已证否（2026-12-22 `f8a2620`）**：`[paint] visible=754 total=754 ratio=100.0% clip=0.0%` —— litehtml 在 `document::draw` 里已按 clip 只遍历可见行，「视口优先」没有那 40% 可省，判据 ≥60% → 停手。**A3 进行中**：契约已定（`E:\fun_wt\docs\glyphcache-接线契约.md` 8,612 B），`diffpx=0` 四条必要条件已钉死；实测 `ss` 恒为 1、真键是 `round(px)`、`bulkAdvs` 已落地 | T24-E | **A3 已落地（2026-12-22 深夜）**：同页第二次打开 `[paint] doc` 145.79 → **19.62 ms**、`rasterize` 540 → 11、像素 `diffpx=0`（六组）；**P0-B（`GGO_NATIVE` 自绘）判死**——`GetGlyphOutlineW` 一次就 158–225 µs/字，15 µs 不可达。 |
| T25 | **站点级 JS 策略**（`full` / `read` / `off` 三档 + 自动判别） | P2 | **已降级为备选（2026-12-22）**。用户重新定方向「JS 我们肯定避不了的」，主线转 T26。判别器本体已做完并冻结：混淆矩阵 `full→off=0` / `off→full=0`，17 站一致率 **16/17**（唯一 miss 是 GitHub：前 200 KB 只装下全页 9% 文本、`p=0` 无结构 → 能力边界，代价只是多跑一次 JS，白屏 0）。资产保留 `C:\Windows\TEMP\t25_profile\`：`vectors.csv` 17×15、`vectors.md`、`discriminator.py` 314 行、`T25-判别器规格.md` 20,003 B。可复用方法论：①截断页判 `off` 必须 `p ≥ 15`（`maxdiv` 在截断页虚高）；②兜底用「inline ≥3 KB 或 refs ≥3」布尔，不用字节阈值 | — |
| **T26** | **JS 预热 / 预编译（新主线）**：每页 255 KB prelude 重编 `shim_c` 30–38 ms 能否省掉 | **P0** | 进行中，2026-12-22 立单。**四问已钉死行号**：①一页一 Runtime+Context，进程级**零复用**（`script.zig:144`/`:150`，创建 `page.zig:209`，销毁 `:175-176`）；②源码直喂 `JS_Eval`，bytecode **从未产生**（`script.zig:109`/`:114`）；③`bridge.install`（`bridge.zig:6429`）= 22 个 `__zf_*` 注册（`:6435-6456`） + **`JS_Eval(Prelude)`，prelude 实测 **6,010 行 / 255.0 KB / 692 个函数对象**（229 命名 + 463 匿名、箭头 0）/ `shim_c` 30–38 ms + `shim_e` 1.7–4.0 ms**——**靶心是这块，不是站点脚本**（内联可预编译 97% 但只占脚本字节 0.6–9.8%）；④**一个缓存都没有**（`net/script.zig:117`）。**能力已核**：quickjs-ng 0.18.0 / `BC_VERSION 30`，`COMPILE_ONLY`→`WriteObject`→`ReadObject`→`EvalFunction` 齐备，**可跨进程**（`bc_put_atom` 写索引、`BC_TAG_STRING`，盘上无指针），版本不匹配抛错不静默；**坑**：`BC_VERSION` 不随补丁版变 → 缓存键必须自带 `QJS_VERSION`（共五项键）。**实测反直觉**：跨站内容去重只省 **1.0%**（171 脚本 / 157 唯一 / 14 组，12 组是 Bing↔必应中国，唯一真跨站是 Notion↔澎湃 `polyfills` 112,594 B），**不能按「公共库大量重复」估收益**。**埋点已补齐（`ba67d66`）**：prelude eval 已拆 `COMPILE_ONLY` + `JS_EvalFunction`，两轮 `shim_c`=38.46/29.90、`shim_e`=3.96/1.71 ms → **上限就是 `shim_c` 30–38 ms**，bytecode 只省 parse+codegen，**exec 一分不省**。产物暂存 `C:\Windows\TEMP\t26_jswarm\`（规格 372 行 + 附页 9,965 B + `jswarm_sites.csv` 17×23 + `ext_scripts.csv` 181 URL），待迁入 `docs/` | — |
| T26-A | **`type="module"` 被当 classic 脚本跑**（GitHub 的 JS 从来没跑起来过） | **P0 正确性** | 待开工。`script.zig:395-400` 的 `isNonJsType()` 把 `"module"` 算进 JS 白名单 → 模块脚本被 `JS_Eval(..., JS_EVAL_TYPE_GLOBAL)` 执行，遇 `import`/`export` 必抛 SyntaxError。实测 GitHub 6 个脚本**全是 module**。修则须 `JS_ResolveModule`（`quickjs.h:1340-1342`）+ `JS_SetModuleLoaderFunc`（`quickjs.h:1270-1282`）。**不修则给 GitHub 预热等于预热一堆必然抛错的码** | T26 |
| T26-B | **ESM 闭包边界**（GitHub 能否吃到 bytecode） | P1 | 已量化，结论「**只缓存一个文件不可行**」：`core-31ac`（461,355 B）静态 import 6 条，三个相对依赖全是 **d1 叶**（`96683`=469,085 / `app-runtime`=113,744 / `react-core`=300,397），闭包 **1,344,581 B**；但两个裸名走 **import map**（9 条键），而 `third_party/quickjs` grep `importmap` **0 命中** → 引擎没这机器，默认 normalizer 对非 `.` 开头说明符原样返回（`quickjs.c:30921-30923`）；另有一条 `react-router/dom` 连 map 都没有，即便实现 import map 仍会在 `JS_ResolveModule` 断掉；还有 `await import(e.module)` 计算型动态导入无法预编译。**缺任一条，整块失败、收益为 0** | T26-A |
| T26-C | **bytecode 缓存的安全边界**（`JS_ReadObject` 吃可信输入） | **P0 安全** | 待拍板。威胁模型：单进程无沙箱，JS 与渲染器同地址空间。三条按成本排：**a. 缓存目录只读**（别放 TEMP）——成本最低、17/17 全站覆盖、对准真实攻击面（多用户/共享机/被投毒共享目录），挡不住同 SID 进程；**b. sha256 白名单**——覆盖极低（跨站去重仅 1.0%，白名单化把 99% 可缓存字节挡在门外），只能当功能裁剪开关；**c. HMAC 签名**——成本最高，key 编进 exe 则逆向即 dump，只在跨机器分发缓存时才值。**负结论：无沙箱前提下，只要缓存目录可被攻击者写，三条都拦不住 RCE** —— 没有一条能替代「缓存目录与 exe 同信任域」这一前提 | T26 |

### 2026-12-22 晚收口（T10-C / T26 系）

- **T10-C 冻结**：$S(1-1/d)\ge50\%$ 在 `S=43%` 时上限就是 −43%，永远到不了 −50%；执行单补完两处出处（`value_distinct` 是上界 / `S=43%` 出自 `docs/P1-样式拆解实测.md:28/50`）后封存。
- **T21-C 并入 T26 并升 P0**：prelude 每页重编已实测拆成 `shim_c`(compile) **30–38 ms** / `shim_e`(exec) **1.7–4.0 ms**，靶子就是 `shim_c`（表格行已改）。
- **T26 天花板已量出（`ba67d66`）**：`bridge.install` 的 prelude eval 拆成 `JS_EVAL_FLAG_COMPILE_ONLY` + `JS_EvalFunction`；`domstress.html` 两轮同一二进制 `shim_c`=38.46/29.90、`shim_e`=3.96/1.71、`shim`=42.52/31.64 ms → **T26 收益上界 ≈ `shim_c` 30–38 ms，`shim_e` 打不掉**（差值 1–3 ms 是 22 次 `defineFn` 落位与 qpc 自身开销）。
  静态侧复核（prelude 正文 261,118 B / 6,010 行 / 692 函数 / 69 张表 / 整段一个 IIFE）：反 bytecode 构造 **0 处**（`eval(` / `new Function(` / 裸 `Function(` / `with(` / `import(` 五模式全 0）、字节 **100% 可 parse**（纯逻辑 94.6% / 声明性 5.4% / 动态 0%）、闭包只写元数据不写捕获值（`quickjs.c:39304-39316`）、`__zf_*` 全查名（32 次 / 20 名 / 0 处赋给局部）。
- **T26-A 新增机制约束**：`COMPILE_ONLY` 对 module 会**整图 resolve**（`quickjs.c:38724-38728`，注释 *"Could add a flag to avoid resolution if necessary"*），所以 module 侧只能整图缓存，修 module 支持时别指望「先编译再说」。
- **T26-B 升级为「机制上不成立」**：`COMPILE_ONLY` 整图 resolve 决定了「只缓存 core.js」不可行；且缺 import map 键时 `JS_ResolveModule` **整块失败**（`quickjs.c:38840-38848`，非逐条），GitHub 整行不能计入 T26 收益。
- **T24-A 判 A1 已证否（`f8a2620`）**：`[paint] visible=754 total=754 ratio=100.0% clip=0.0%` —— litehtml 在 `document::draw` 已按 clip 只遍历可见行，「视口优先」那 40% 可省空间不存在，判据 ≥60% → 停手；paint 132 ms 只能走「降单字光栅成本」（`GGO_NATIVE` 扫描线，单字 ≤15 μs）。**A3 磁盘字形缓存仍在推进**：契约 `E:\fun_wt\docs\glyphcache-接线契约.md`（8,612 B），`diffpx=0` 四条必要条件已钉死。

### 2026-12-22 深夜收口（A3 字形磁盘缓存 / P0-B 判死 / 实测台账）

- **P0-B（`GGO_NATIVE` 自绘光栅）判死，默认关**：`src/gfx/text.zig` +595 行（595 增 / 0 删），单字 **271–390 µs**，其中 `q1`＝GDI 取轮廓一次就 **158–225 µs/字**（`GGO_GRAY8` 整条才 245 µs/字）；`fill` 优化到 0 也只到 225。即使不改默认，像素零变化（`diffpx=0`、`t2 11/11`）。触发开关 `FUN_GLYPH_NATIVE=1`，一键回退 `FUN_GLYPH_GDI=1`。
- **A3 字形磁盘缓存落地**：`font_id.zig`（7220 B，10/10 单测）+ `glyphcache.zig`（22811 B）+ `text.zig` 接线 +258 行、`main.zig` +6 行。**同页第二次打开 `[paint] doc` 145.79 → 19.62 ms（7.4×）**、`rasterize` 540 → 11、`[glyphcache] hits=529/540`、`[ttfp]` 484 → 359 ms；四张 BMP 六组两两 `diffpx=0 maxdiff=0`（70 万像素）。缓存一个页面 3 个 `.bin` / 137.9 KB。
- **`font_id` 的键口径被 GDI 实测钉死**：`GetFontData` 与 `lfHeight` 无关 → `arial-14 = arial-16 = 737665C9EAAFA895`，`segoe-14 = 0E1225A01DA32280`。同一 `.ttc` 的两个 face 返回同一份字节，**只有 `face_id` 能分开**（折进高 8 位）。
- **新增 `docs/PERF-实测台账.md`（唯一数字账本）**：四要素齐全（时间 / 提交或 `[bin]` mtime+bytes / 机器状态 / 原文），新的在上。以后施工单只写「结论 + 台账 §N」，数字不再散在 30 份文档里；两份文档冲突时以台账原文为准。
- **三条未清的账（写死在台账 §1.6）**：① A3 之后 `[m] all` = 38.18 / 33.04 / 30.94 / 30.74 ms vs 历史基线 **28.23 ms**，本轮与编译并发，**必须在干净机复测**才能判回归；② `flush_fail=6 / reject=write-fail` 的成因（权限 / 两实例争同一 `.bin` / `tmp→rename`）未排除；③ `zig build t2` 在 A3 之后尚未报 11/11。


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

### 批 1 落地结果（2026-12-20）

- 六个访问器全部挂上，共用 `Node.prototype.__elementKids()`（按 `nodeType === 1` 过滤；本仓库 `children` 混着文本/注释节点，直接取下标必错）。
- 全量（`bg_wd1.log`）：`tests` 4348 不变 / `pass` **2802 → 2848（+46）** / `fail` 1546 → 1500 / `script_err` 52 不变 / `rate` 64.44% → 65.50%。
- **19 个文件有变化，全部是涨，零回退**（`Node-parentElement.html` 0→12、`ParentNode-properties.html` 0→9、`NonDocumentTypeChildNode-sibling-element.html` 0→6 ……完整表在 `docs/T7-E-WPT基线.md` §20-1）。
- 缺名表 A 族**归零**：45 个名字 → 35 个，727 次 → 671 次。
- 副产物：`Node.attachShadow` 45 → 47（新跑通的用例里读到的，不是回退）。

### 不做

- 不引 lexbor。litehtml 自带 `src/gumbo`，HTML 解析已经够用。

### 实测结论（2026-12-21，订正了「只要调 fun_doc_render」的旧判断）

**根因是两件事叠加，不是「少调一次 render」：**

1. 跑测器给 litehtml 的文档是**空骨架** `"<html><head></head><body></body></html>"`（`tools/wpt_run.zig` 的 `runOne`）；
2. 源文件的 `<style>` 被 `stripBlock()`（`tools/wpt_run.zig:415`）连同 `script/title/head` **一起剥掉**，
   注释里写的是「对 DOM 断言无意义」—— 对 DOM 确实无意义，对计算样式是全灭。

**litehtml 侧的机制（读 `third_party/litehtml/src/document.cpp` 得到）：**

- 样式只能进 `m_styles` 一次：文档解析阶段的 274–293 行把 `m_css` 队列逐条 `parse_css_stylesheet`；
- `append_children_from_string()`（片段插入）只 `apply_stylesheet(m_styles)`，**不再解析**新来的 `<style>`；
- `el_style` 只是把文本塞进 `m_css` 队列（`el_style.cpp:17` → `add_stylesheet`），**没人消费**。

所以「运行时 `document.head.appendChild(<style>)`」在我们这里永远不生效，除非给上游打补丁（属 §8.2 的环境层改动，暂不做，
`third_party/litehtml/SOURCE.txt` 记着「上游零改动」的约定）。

**探针矩阵（`probe_style.html`，四变体一次跑完）：**

| 变体 | 做法 | 开关关 | 开关开 |
|---|---|---|---|
| V1 | 源文件顶层 `<style>` | 红（`block`） | **绿（`none`）** |
| V2 | 运行时 `createElement('style')` 进 head | 红 | 红 |
| V3 | 内联 `el.style.display='none'` | 绿 | 绿 |
| V4 | 运行时 style 进 body | 红 | 红 |
| V0 | 无规则对照应 `block` | 绿 | 绿 |

V3 一直是绿的，这条本身就是证据：**计算样式这条路是通的**（`getComputedStyle` → `__zf_computed(el.__p)` → litehtml），
缺的只是「样式规则从哪进来」。

**落地方式：开关 `FUN_WPT_FULLDOC`（默认关）**

- 关：走老空骨架，主干分数不动；
- 开：`docHtml()` 只剥 `<script>`、保留 `<style>`，整篇交给 `fun_doc_create`。

**为什么还不能默认开（§8.3 / §8.4 的实测数据）：**

- chunk1 抽样：**700/842、script_err 21，与上一轮逐字一致 —— 零变化**，纯 DOM 用例不受影响；
- 但焦点批 `focus-within` **4/5 → 2/5**（三条失败全是「样式改了要让 `:focus-within` 集合跟着变」），
  净 −2，按门槛不许进主干。

### 状态：已收（2026-12-21）

- 样式走 `<head>`、默认开、反向开关 `FUN_WPT_NOSTYLE=1`；全量 391 文件 **DOWN 0、+4**（3733 -> 3737，85.92%）。
- 仍挂 2 条（`focus-within` / `fire-focusin-focusout` 各 1），卡在同一处：插入后 litehtml 不重算**祖先**的
  `:has()`，容器 computed 一直是 `block`。要修得上游，已从本工单拆出，见 `T7-W-RESTYLE`。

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

'### 已修（2026-12-21）：`test` / `promise_test` 串行执行

真 testharness 是**按声明顺序、一条跑完再跑下一条**（每条结束时跑 `add_cleanup`）。我们一直是「声明时就立刻启动」，
于是同一文件里多条 `promise_test` **并发**跑，前一条的焦点/选区/挂载状态串进后一条的断言：

- `focus-preserve.html` 实测：第 2 条 `setSelectionRange` 缺失提前抛错，它已经 `input.focus()` 过了，
  于是第 1 条的「两帧后焦点还在 button 上」看到的是 input —— 报 `expected [object Object] got [object Object]`，
  看着像对象同一性问题，实际是并发污染（探针把 5 个场景单独串起来跑，焦点一直是保住的）。
- 修法：`test` / `promise_test` 一律入队，`__runQueued()` 逐条 await；runner 在脚本跑完后驱动队列
  （抽微任务，rAF 是微任务垫片，抽一轮推进一帧），`__ptAllDone` 置位再 `__finalize()`。
- 收益：`focus-preserve.html` 从 **1/5 → 5/5**（其中 4 条另需焦点修复与选区 API，见 `docs/T7-E-DOM绑定规格.md` §16）。

**仍缺**：`async_test` 还是声明时立即启动（它的完成点靠 `step_func_done`，串行化要等 iframe load 那套稳定后再做）。

### 已修（2026-12-19）'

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

**状态**：T7-F-A（DOM/事件层）与 T7-F-B（子文档真上屏）**都已完成（2026-12-20）**　**优先级**：P1　**前置**：T7-E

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

### 落地记录（T7-F-A，2026-12-20）

**做了什么**（全在 `src/js/bridge.zig` 的 prelude 里；没动 C ABI，没动 Zig 侧代码）：

1. **`on*` 事件属性**（前提项，原来只有 `addEventListener`）：
   - `fireAll` 里加一段：冒泡相位先取 `target.__on[ev.type]` 调，再走监听器数组，`__stopNow` 照样能截住后面的监听器。
   - `Node.prototype` 上挂 12 个访问器：`onload` / `onerror` / `onabort` / `onunload` / `onbeforeunload` / `onmessage` /
     `onreadystatechange` / `onscroll` / `onresize` / `onfocus` / `onblur` / `onhashchange`。
     没做「任意 `onxxx`」是因为 Node 上没有统一的属性拦截口，逐个 `defineProperty` 更可控。
2. **`contentDocument` / `contentWindow`**：挂在 `Node.prototype` 上按 `tagName === 'iframe'` 判，非 iframe 读到 `undefined`。
   不做成实例独有属性，是因为**页面里解析出来的** `<iframe>` 是 litehtml 镜像节点，不走 `createElement`，拿不到 per-instance 访问器。
3. **`createElement('iframe')` 走接口工厂**：`newDocument()` 里的 `createElement` 对 iframe 返回带子文档槽的实例，其余标签仍是裸 `Node`。
4. **`g.__frameLoad(iframe, html, url)`**：宿主拿到 `src` 内容后调它（本版探针直接调），做四件事——
   建子文档骨架（`newDocument()`，`contentType='text/html'`，`URL`/`documentURI` 用传入 url）、用 `parseHTML` 把 HTML 建进一个游离 `div`、
   按 `<html>/<head>/<body>` 拆开搬到子文档骨架上、挂回 `contentDocument`/`contentWindow` 并**异步**派 `load`。
5. **`load` 两条纪律**：不同步发（`setTimeout` 走微任务排队）；这一帧还没入文档就排队重来（最多 32 轮），入文档后才发。
   `g.__stats.frameLoad` 记次数。

**为什么子文档用 JS 分词器而不是 litehtml**：能吃真 HTML 的解析器只有 litehtml，它只对挂在真树上、有 `__p` 的元素生效。
借一个 `display:none` 真容器去解析，意味着每个 iframe 在真树里多一层子树、搬走时还要整树 `forgetTree` 加反复 `__syncUp` 重写，
代价比这一版高一个量级；而它换来的「子文档也排版」要等 T7-F-B 子文档真上屏才兑现。所以这一步先用 `parseHTML`，上屏整体留给 T7-F-B。

**踩坑（记下来省下一次）**：给 `fireAll` 加 `on*` 派发时，替换锚点把函数头 `function fireAll(target, ev, capture){` 一起吃掉；
症状是 `Script.init` 返回 false，探针只报 `error: BridgeFailed`，**看不出是哪一行**。
定位手段：写两行 python 把 prelude 从 Zig 多行字符串里剥出来（每行去 `\\` 前缀）落成 `.js`，`node --check` 一次就指到具体行。
**这条以后常备**：prelude 改动先过 `node --check`，再花几十秒编译。

**实测（2026-12-20，本机 AMD A4-5300 / 7.19 GB）**：

| 项 | 结果 |
| --- | --- |
| `zig build t7e-iframe` | PASS，A1–A22 全过 |
| 其中 A17/A21（未入文档不发 load、入文档后补发） | 计数 0 → 1，排队重试生效 |
| 其中 A16（父文档隔离） | 父文档 `p=1 span=0`，子内容没漏进父文档 |
| 边界作证（子文档不上屏） | 排版后 `draw_text` 只有父页面 3 条，`hello frame` 不在 DrawList |
| `zig build check` | exit=0（86 s，含新挂的 `t7e-iframe`） |
| `t7e-dom` / `t7e-react` / `t7e-vue` / `t7e-range` | 全 exit=0（`fireAll` 改动没伤到框架哨兵） |

**已知限制（明写的，不是 bug）**：

- ~~子文档不上屏：几何全 0~~ —— **已被 T7-F-B 覆盖**（`src/page/frames.zig` 把子文档真画出来，几何来自 `fun_doc_render` 的排版高）。仍然成立的部分：`contentWindow` 只是最小对象（`document` / `frameElement` / `parent` / `top` / 事件三件套），**没有独立 realm、没有 `postMessage`**。
- `instanceof HTMLIFrameElement` 仍不区分标签（所有 `HTML*Element.prototype` 都指 `Node.prototype`，T7-E 遗留）。
- 嵌套 iframe 没探针（同一套代码理论上能用）。
- 一次 `__frameLoad` 重建整个子文档，不做增量导航（本阶段没有导航语义）。

### T7-F-B 落地记录（2026-12-20，同日完成）

**做了什么**：新增 `src/page/frames.zig`（子文档表 + 排版 + 裁剪绘制 + 命中翻译），接进 `Page`，**没有动 C ABI 一行**——
`fun_doc_create` / `fun_doc_render` / `fun_doc_draw` 本来就以 `doc` 为首参，同一个 canvas 上能并存多份文档。

- `Frames.scan(parent_doc)`：遍历父文档里所有 `<iframe>`，带 `src` 的向宿主要内容（`Host.frame_source`），
  在同一 canvas 上建第二份文档，按 iframe 盒子宽排版。
- `Frames.draw(parent_doc, content_top, scroll_y, page_clip)`：屏幕 y = 文档 y + content_top − scroll，
  裁剪 = 盒子 ∩ 内容区，画在父文档**之后**。
- `Frames.hitTest(...)`：屏幕坐标 → (子文档, 子文档内坐标)，父页面自己的 `fun_doc_hit_test` 不认 iframe 内部。
- `Host` 加 `setFrameSource(fn, ctx)`：内容来源由宿主给，没给就一个都挂不上（默认行为不变）。
- 预算（都在 `Frames.Cap` 里）：最多 8 帧、单帧 HTML ≤ 1 MB、子文档宽夹在 [64, 2048]、一次最多扫 64 个 `<iframe>`，
  超了一条都不画并记 `skipped`。

**顺手纠正的一个实测事实（会误导以后所有帧相关工作）**：`fun_doc_draw(doc, x, y, &clip)` 传进去的 clip
**不会**进到容器回调的 `clipping` 链里（实测子文档回调的 `clip.count` 恒为 0），litehtml 拿它只做可见性跳过。
所以「裁剪生效」在 fun 里一直是**宿主**的事（scissor / `Host.setPageClip`）。子文档要裁，就必须显式把裁剪
交给宿主——`Frames.clip_sink` 就是为这个留的注入点，别指望引擎。

**实测（2026-12-20，本机 AMD A4-5300）**：`zig build frames` 全过（B1–B9），`zig build check` exit=0。

| 项 | 数字 |
| --- | --- |
| 父页面 4 个 iframe | 挂上 2、跳过 2（无 src 1 + 源拿不到 1） |
| 子文档盒子 | `(0,19,400,200)` / `(0,219,300,150)`，与 `fun_node_placement` 逐项一致 |
| 子文档排版高度 | 59 / 2000（后者故意超高） |
| 每帧交给宿主的裁剪 | 逐帧等于「盒子 ∩ 内容区」，不匹配 0 次 |
| 2000px 高的填充 | 矩形 `(0,219,300,2000)`，裁出来 `(0,219,300,150)` —— 正好等于盒子高 |
| 子文档文字 | `child-one-text` 进绘制流，y=59（盒子 19..219 内） |
| 父页面自己的回调 | 两轮都是 1 条（子文档不掺进来） |
| 滚到 5000px 后 | culled +2、回调 0（没画就不算） |
| 命中翻译 | 盒子内 (10,10) → 子文档内 (10,10)；盒子外 → null |
| 子文档绘制耗时 | 两帧合计 727 µs（400×200 + 300×150） |

**已知限制（明写）**：

- **不参与父页面层叠上下文**：子文档统一画在父文档之后。绝对定位元素盖在 iframe 上是错的（顺序反了）。
  真要修得么让 litehtml 支持 iframe 绘制回调，要么自己排绘制顺序——不在本阶段。
- **内容来源是宿主回调**，没有网络：尚未把 `net` 接到 `Host.frame_source`（网络层是 T13 的活）。
- **点击还没穿透**：`Frames.hitTest` 有了，但 shell 的命中路径还没接（点进 iframe 目前仍是父文档的元素）。
- **嵌套 iframe 不支持**：子文档里的 `<iframe>` 不扫（`scan` 只扫父文档，且没有深度参数）。
- 改窗口宽度会重排所有子文档（没有按需/节流），单帧重排成本没量过。
### 验收

- `zig build t7e-dom` / `t7e-react` / `t7e-vue` / `t7e-range` 全绿，`zig build check` exit=0。
  （注：`34/34` 是 T7-D 可变树探针的**断言条数**，不是 check 的 step 数；check 现在挂 16 个 step。）
- WPT `Document-createElement-namespace` 从 11/51 提到 ≥45/51（剩下的是 SVG/MathML 文件 MIME 的限制）。
- 新探针 `t7e-iframe`：父子文档各建一棵树，父改子、子改父都能出字对账。**（只做到「各建一棵树 + 边界作证」；
  「父改子、子改父出字对账」没做，转 **T7-F-C**）**

### T7-F-C　跨文档对账 + 点击穿透（待开工）

**状态**：待开工　**优先级**：P2　**前置**：T7-F-B（已完成）

1. **父改子 / 子改父对账**：父文档 `iframe.contentDocument` 里 `appendChild` 一个字 → 子文档重排后进 DrawList；
   子文档里改节点 → 父文档重排时盒子高跟着变（现在子文档排版高是死的 2000/59，不回收给父布局）。
   判据：两向各一条 `[PASS]`，且父页面回调条数在子文档改动前后一致（不掺流）。
2. **点击穿透**：shell 命中路径先问 `Frames.hitTest`（返回子文档 + 子文档内坐标），命不中再落到父文档。
   现在 `hitTest` 有了但没接线——点进 iframe 仍是父文档的元素。判据：探针里模拟点击 `(10,10)` 落到子文档元素，
   `(780,590)` 落到父文档；shell 侧一次真窗口点击打进子文档的 `addEventListener`。
3. **嵌套 iframe**：`scan` 只扫父文档一层。要支持得给 `Frames` 加深度（或递归建），并防环。
   判据：两层嵌套各画一次，第 3 层被 `max_frames` 挡住并记 `skipped`。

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
## T11　下载：点链接即存（MVP）＋ aria2 集成（后续）

**状态**：待开工　**优先级**：P2（MVP 阶段的底线只是「能存下来」）

### MVP 范围（2026-12-20 定）

- 点链接**直接下载**，不弹「打开/保存」询问
- 是「下载」还是「跳转」的判定：响应头 `Content-Disposition: attachment`，或 `Content-Type` 不是 `text/html` → 存盘不渲染
- 存到默认下载目录；文件名优先取 `Content-Disposition` 的 `filename`，否则取 URL 尾段
- 一个极简列表：文件名 / 大小 / 状态。**不做**暂停、续传、分类、多线程、限速

### aria2 集成（后续，不在 MVP）

- **方式**：起 `aria2c --enable-rpc --rpc-listen-port=<随机>` 子进程，用 JSON-RPC 驱动（推荐，进程隔离干净）
- 备选：调命令行解析输出（简单但进度粗糙）；链接 libaria2（不推荐，依赖重、体积大）
- **许可证**：aria2 为 GPLv2+，与项目 `GPL-3.0-or-later` 兼容；仍须登记 `THIRD-PARTY.md`；「独立进程 + RPC」不涉及静态链接
- **体积**：`aria2c.exe` 约 5 MB，比当前整个 exe（4.89 MB）还大
- **进程管理**：启动前探测端口占用；退出时确保带走子进程；浏览器崩溃后残留的 aria2c 要能识别并清理（优雅退出，禁止 `Stop-Process -Force`）

### 现在就要留的口子

- `src/shell/downloads.zig` 把「真正取字节」抽成**后端接口**（函数指针 / vtable），队列、进度、列表都不感知实现
- 以后换 aria2 只换后端，上层不动
- 验收：MVP 能存下 zip / pdf；后端接口另有一个内存假实现跑通单测

---

## T12　地址栏真输入（WM_CHAR 字符通路 + 剪贴板粘贴）

**状态**：已完成（2026-12-20）　**优先级**：P0（MVP 第一块）

### 改了什么

- `src/platform/win32_window.zig`
  - 新增 `WM_CHAR` / `WM_UNICHAR` → `Event.char`（wParam 是 UTF-16 码元）
  - `Ctrl+V` 与 `WM_APP_PASTE` → `Event.paste`；`pasteFromClipboard()` 把 `CF_UNICODETEXT` 的 UTF-16 转 UTF-8（代理对合成一个码点、孤立代理项换 U+FFFD、4 KB 截断）
  - `setClipboardUtf8()` / `postChar()` / `postPaste()` / `postKey()` 供探针造真实现场
  - 诊断计数：`char_count`、`paste_count`
- `src/page/address.zig`
  - `Key` 增 `.codepoint: u21`（输入法/中文）与 `.text: []const u8`（整段粘贴）
  - 新增 `insert()`：光标处插入、按剩余容量截断、绝不越界；`utf8Encode()` 拒绝孤立代理项
  - 追加 7 条单元测试（ASCII / 中文 / emoji / 光标处粘贴 / 超长截断 / 控制码点 / 孤立代理项）
- `test/probe_t7c_page.zig`：键盘改走真字符路径，并**删掉「VK 0x20..0x7F 冒充字符」的旧捷径**

### 硬规矩（写下来防复发）

**VK 值不是字符。** `WM_KEYDOWN` 的 wParam 是虚拟键码，只该用于控制键；字母、符号、中文一律走 `WM_CHAR`。
老捷径在三种情况下都是错的：大写（VK 不区分大小写）、符号（VK 码与 ASCII 不一致，比如 `VK_OEM_1`）、中文（VK 根本没有对应值）。

### 实测（`zig build t7c-page`，debug，GDI 上屏）

| 断言 | 结果 |
|---|---|
| WM_CHAR 大写与符号原样落进地址栏 | OK `"ABC:/"`（5 字节） |
| WM_CHAR 计数与投递数一致 | OK `char_count=5` |
| WM_CHAR 中文按 UTF-8 存 | OK `"ABC:/中文"`（11 字节） |
| Ctrl+V 粘贴整段落进地址栏 | OK `"ABC:/中文fun://docs"`（`paste=1`） |

合计 **21/21**，关窗后 `left=0`；`zig build check` exit=0（含 address 7 条新单测）。

### 没做（留给 T12-B）

- 输入法（IMM32 / TSF）：现在中文只能靠粘贴，靠 IME 直接打字还没接
- 地址栏横向滚动、框选、双击选词
- 页面内 `input` / `textarea` 复用这条字符通路

---

## T13　网络第一刀：WinHTTP 主文档 + 字符集解码

**状态**：已完成（2026-12-20）　**优先级**：P0　**提交**：`a8052e7`

### 做了什么

| 文件 | 内容 |
|---|---|
| `src/net/http.zig` | WinHTTP 同步 GET：只认 http/https，默认 443/80，路径补 `/`；读状态码与 `Content-Type`；请求头显式 `Accept-Encoding: identity`（还没有解压器）；正文上限 8 MB；`Options{timeout_ms, max_bytes, user_agent}` |
| `src/net/encoding.zig` | 字符集判定链：HTTP 头 → `<meta charset>` 嗅探（前 8 KB）→ 默认 UTF-8；转换走系统 `MultiByteToWideChar` / `WideCharToMultiByte`（936/950/932/949/1252），**不手写 GBK 大表**；头里说 UTF-8 但字节非法时按 latin1 兜底，不吐替换符 |
| `src/net/root.zig` | 模块出口 |
| `test/probe_net.zig` | 7 条断言：拿到响应、字符集有出处、转码后是合法 UTF-8、GBK 往返、真页进 litehtml 排版、画面非空、不存在的域名必须报错 |
| `build.zig` | 新增 `net` step（**需要联网，不挂 check**）；`net` 单测挂 check |

### 实测（example.com，ReleaseFast，视口 1000×700）

```
HTTP 200 · 577 B · 1026.6 ms · (无 Content-Type 字符集)
字符集 (空) → utf-8；577 B → UTF-8 577 B
GBK 往返：UTF-8 28 B / GBK 20 B，回到原文
排版：高 316px · 图元 132 · 字形 132 · canvas/parse/layout = 0.0/23.7/0.4 ms
负例 no-such-host.invalid → HttpSendFailed，GetLastError=12007
```

### 两个真 bug（写进提交信息了）

1. **`WinHttpSendRequestW` 的 `dwHeadersLength` 是字符数，不是字节数。** 传字节数会让它读过缓冲区尾巴，直接 `ERROR_INVALID_PARAMETER(87)`。缓冲区自带 NUL，改传 `0xFFFFFFFF` 让 WinHTTP 自己算。
2. **排版完成 ≠ 有图元。** 探针只调 `openTimed` 不调 `p.draw`，图元恒 0，会把“页面是空的”误判成排版失败。

### 没做（留给后面）

- gzip/deflate 解压（现在靠 `identity`，遇到不听话的服务器会拿到压缩字节）
- 重定向跟随以外的网络细节：代理、Cookie、超时重试、TLS 证书错误分类
- `fetch`/XHR 暴露给 JS：第二档，跟异步化一起做

---

## T14　地址栏关键词搜索

**状态**：已完成（2026-12-20）　**优先级**：P0

MVP 明确不做表单输入，所以百度/谷歌首页的搜索框都用不了；**“输入关键词就能搜”是唯一的搜索入口**。

- `src/page/url.zig`：`resolve(out, input)` → `{kind: url|search|empty, text}`。
  - 有 `://` 原样通过；裸主机补 `https://`（端口不算主机名，`localhost:8080` 认；`1.5` 这种不认）
  - 有空格、或看不出主机形态 → 当关键词，`percentEncode` 后拼 `https://www.bing.com/search?q=`
  - 缓冲区不够时返回空，**绝不截断成半个 URL**
- `address.zig` 的 `normalize` 改为委托 `url.resolve`，探针/产品路径一处生效
- 单测 8 条，`zig test src/page/url.zig` 8/8；同时挂进 `check`

### 待定

- 搜索引擎是否改成可配置（现在写死 Bing）：Bing 的结果页不用 JS 也能读，换 Google 会白屏
- 输入 `fun://` 这类本地 scheme 仍走“网址”分支（探针靠它喂离线页面）

---

## T15　外链 CSS

**状态**：已完成（2026-12-20）　**优先级**：P0　**前置**：T13

真网页此前全是「裸奔」：`<link rel=stylesheet>` 一条都没加载，没有版式可言。

### 做了什么

- `src/net/url_join.zig`（新）：RFC3986 §5.2 相对地址合并。绝对 / 协议相对 `//host` /
  根相对 `/x` / 路径相对 `../x` / `?query` 都支持；`.`、`..`、重复斜杠一律规范化；
  超 64 段或缓冲不够返回 null，**绝不返回半截 URL**
- `src/net/css.zig`（新）：抓取 + 四道闸。抓取器可注入（探针用假的，产品走 WinHTTP），
  所以「限额逻辑」有确定性单测，不必联网
  1. `max_sheets=8`：单页最多 8 张（`@import` 也算一张，递归深度自然被压住）
  2. `max_sheet_bytes=480 KB`：单张上限（**抓的时候就限**，不是抓完再判）
  3. `max_total_bytes=1.5 MB`：单页总量
  4. `budget_ms=12000`：从第一张开始算的总预算，超了一张都不再发请求
  - 跳过原因分 9 类（`no_base` / `bad_url` / `bad_scheme` / `too_many` / `over_budget` /
    `sheet_too_big` / `total_too_big` / `fetch_failed` / `decode_failed`），计数给探针读
- `host.zig`：`cbImportCss` 真接网络；新增 `doc_url` + `baseUrl()`（`<base href>` 优先，
  否则文档 URL）、`resetCssBudget()`；`stats` 新增 css 五项，语义是**累计增量**
  （Budget 每页 reset，stats 不 reset，探针拿差值就是「这页抓了几张」）
- `page.zig`：`openTimed` 在建文档**之前**先 `setDocUrl(url)` + `resetCssBudget()`。
  litehtml 解析到 `<link>` 时是同步回来要表的，晚一步就取不到基准
- **C ABI 变更**（`include/fun/canvas.h`）：`import_css` 增加 `base_out` / `base_out_cap`。
  原签名只有一个只读 `base_url`，适配层还写着 `(void)baseurl` 把它丢掉，于是表内 `url()`
  与下一层 `@import` 无处相对。现在宿主回填**这张表自己的绝对地址**，litehtml 拿它当本表
  baseurl；适配层接收缓冲 256 KB → 512 KB；三个 C 探针（`smoke_adapter.c` /
  `probe_t7c_rebuild.c` / `probe_t7d_mutate.c`）同步跟签
- 顺带修一处「真站点了没反应」的老账：`cbAnchor` 收到的 href 是**原样相对地址**，
  现在先按 `baseUrl()` 解成绝对地址再交给导航层（`#frag` 保持原样，页内跳转不该变成整页重载）

### 实测（`zig build css`，视口 900×600）

离线段（假抓取器，确定性，已挂 `check`）**7/7**：

| 用例 | 数字 |
|---|---|
| A1 外链表生效 | 无表高 38px → 有表高 316px，抓 1 张 51 B，请求 `https://a.test/sub/a.css` |
| A2 `@import` 链 | 高 276px，抓 2 张，第二个请求 `https://a.test/sub/sub/imp.css`（按**表**目录而非文档目录解析） |
| A3 张数闸 | 10 条 `<link>` → 抓 8 张 / 挡 2 次（`too_many`） |
| A3 单张闸 | 600 KB 表 → 抓 0 张（`sheet_too_big`） |
| A3 预算闸 | `budget_ms=0` → 抓 0 张、**请求次数 0**（`over_budget`，真的没发请求） |
| A3 全失败 | 高 54px，页面照开，失败 1 次（`fetch_failed`） |
| A4 基准 | `baseUrl() == https://a.test/sub/page.html` |

联网段（环境变量 `FUN_CSS_URL` 触发，不进 check）：

| 站点 | 数字 |
|---|---|
| `https://cn.bing.com/` | 1 张 · 3381 B · 抓取共 141 ms · 页面高 600px |
| `https://www.163.com/` | 2 张 · 84051 B · 抓取共 173 ms · 页面高 8323px |

`zig build check` exit=0（`合计：PASS 34 · FAIL 0`；`net` 单测 20 条含 url_join 5 条 + css 5 条）。

### 待定 / 已知限制（不藏）

- **同步抓取**：`import_css` 天生同步，这一版在解析线程上阻塞等网络。163 两张表 173 ms
  可接受；接异步化时要把这条改成「先给空、到了再重排」
- 8 张 / 1.5 MB 是 MVP 口味，大站尾部几张会被截掉；数字都收在 `Caps` 里，改一处生效
- `@import` 的**循环引用**没有单独检测，靠 `max_sheets` 兜住（8 张封顶）
- 内联 `<style>` 里的 `url()` 仍没有 base（litehtml 给的是空 baseurl），
  等 T16 在 `load_image` 里用 `baseUrl()` 兜底

---

## T16　图片：抓取 + 解码即缩放 + 64 MB LRU

**状态**：已完成（2026-12-20）　**优先级**：P0　**前置**：T15

一条新闻页 20–50 张图，按原图解码成 RGBA 一张 4000×3000 就是 48 MB，够顶爆整机内存。

### 做了什么

- `src/gfx/imgdec.zig`（新）：内存解图 + 解码即缩放，**照 myzig 的 `decode.zig` 移植**
  - `peekSize` 只读头部量尺寸（`stbi_info_from_memory`，不解像素）
  - `decodeScaledRGBA8` 解到 RGBA8 后按 `max_side` 等比缩（只缩不放）
  - `scaleRGBA8` 是 **alpha 加权 box**：RGB 按 alpha 加权平均、alpha 取算术平均。
    直接平均半透明边缘会把透明像素里的黑/白掺进来，看起来一圈脏边
  - 防护：`max_side=8192`、`max_pixels=24M`、`max_input_bytes=32 MB`；
    像素所有权跟 myzig 一致（`scaled=false` 归 stb，必须 `stbi_image_free`；`scaled=true` 归 allocator）
- `third_party/stb/`：`stb_image.h` / `stb_c.h` / `stb_impl.c`（从 myzig 转抄，未改源码）
- `build.zig`：新增 `addStbImage()` —— C 源编译单元 + include 路径 + `translate-c` 出的
  `stb` 模块三件套都挂在 `gfx` 模块上，并 `link_libc = true`（stb 内部走 malloc；
  改成进程堆会让 PNG 解码静默 outofmem，myzig 的坑 80）
- **为什么不用 WIC 的内存流**（这一版原本写的是 IStream/HGLOBAL + `IWICBitmapSourceTransform`，已废弃）：
  1. `CreateStreamOnHGlobal` 是把字节**再拷一份**进 HGLOBAL，多一次整图拷贝
  2. `Transform` 只有 JPEG 认，PNG/BMP 要退回缩放器，两条路产物尺寸/质量还不一样，探针口径分叉
  3. stb 是纯 C、无 COM、无线程约束，将来挪工作线程解码最省事
- `src/gfx/image.zig`：新增 `fromRgba()`（`R8G8B8A8_UNORM`），省掉一次全图 R/B 倒通道；
  `fromBgra` 与它共用 `fromPixels`
- `src/page/images.zig`（新）：三层账
  1. **单页预算** `Budget`（每页 reset）：`max_images=24` / `max_image_bytes=3 MB` /
     `max_total_bytes=12 MB` / `timeout_ms=4000` / `budget_ms=6000`；
     跳过原因 11 类（`no_base` `bad_url` `bad_scheme` `too_many` `over_budget` `cached_failed`
     `image_too_big` `total_too_big` `fetch_failed` `decode_failed` `upload_failed`）
  2. **跨页缓存** `Cache`：按 URL 去重 + LRU（`cache_bytes=64 MB`，按纹理字节算）、
     `dead` 表记住失败 URL（一条坏图不许每帧重试）、`pin_frame` 钉住本帧在画的不许淘汰
  3. **解码即缩放**：纹理边长封顶 `max_side=1024`，**固有尺寸照原图**报给布局（`cbImageSize`）
- `src/page/host.zig`：图片三回调全实现（`cbLoadImage` 同步抓取+解码+上传、
  `cbImageSize` 回原图尺寸、`cbDrawImage` 分配贴图槽 + `setTexture` + `drawImage` + `pin`）；
  stats 新增 8 项（`images_loaded` / `image_slot_miss` / `image_handle_full` / `image_skipped` /
  `image_failed` / `image_fetch_ms` / `image_decode_ms` / `image_bytes`），语义同 CSS：
  **累计增量**，探针取前后差值
- `src/gfx/offscreen.zig`：贴图槽 `max_textures` 8 → 32（一页 24 张图要够分）
- `src/page/page.zig`：`openTimed` 里 `resetImageBudget()`、`draw` 开头 `beginFrame()`
- `test/probe_images.zig`（新）：A1–A7 + B 段真站，`zig build images` 一条命令，离线挂 `check`
- `test/fixtures/jpeg_big.jpg`（33929 B，1600×1200 四象限）+ `make_big_jpeg.ps1`
  （GDI+ 生成；**.ps1 必须存 UTF-8 with BOM**，PS 5.1 按 ANSI 读会吃掉引号）

### 实测（`zig build images`，视口 900×600，debug）**14/14**

| 用例 | 数字 |
|---|---|
| A1 固有尺寸参与布局 | 有图页高 **8px**（= 图固有高）· 文本行对照 22px · 请求 `https://a.test/sub/q.png` |
| A2 像素对账（8×8 四象限） | (1,1) #FF0000 · (1,5) #0000FF · (5,5) #FFFFFF · (5,1) 半透明绿混出 #08880A（straight alpha） |
| A3 内联 `style` 的 `url()` | base 为空 → 按文档地址解到 `https://a.test/sub/bg.png`，画 2 次 |
| A4 解码即缩放（真 JPEG） | 1600×1200 → 纹理 **1024×768**，像素 **3145728 B**（全尺寸要 7680000 B，省 59%）· 400×400 上限 → 400×300（比例不歪）· 四象限 #C73C1D/#1EB45A/#2950DC/#F0F0F0 |
| A5 LRU | 上限压到 1.5 MB：第二张进来把第一张真淘汰（`evictions=2`，存活 1048832 ≤ 1573376） |
| A6 张数闸 | `max_images=1`：第一张拿到，第二张 `too_many` 且**请求数 1→1（没发）** |
| A7 30 张图一页 | 本页加载 **24/24** · 跳过 **6** · 画 **24** 次 · 槽位没分到 **0** 次 · 请求 24 |
| 缓存总账 | 条目 27 · 纹理 1055232 B · 解码 29 次 · 失败 0 · 淘汰 2 |

`zig build test` exit=0（含 `images.zig` 3 条单测：坏地址只请求一次 / `bad_scheme` 不发请求 / 张数闸与预算闸不发请求）。

### 踩过的坑（写下来防复发）

- **双重释放**：`Entry.url` 与 `StringHashMap` 的 key 是**同一块 dupe 内存**，`Cache.deinit`
  先 free 了 `url` 又遍历 key 再 free 一次 → 退出时崩在 `Allocator.free`，探针 `exit=3`。
  现在只 free 一次（map 只 free 表本身）
- Zig 0.17 顶层 `std.fs` 已无 `cwd()`/`readFileAlloc`：探针读夹具改用 libc `fopen/fread`，
  或 `all(1..)` 那种新写法；`std.process.getEnvVarOwned` 也不存在，抄 `probe_css.zig` 的
  `GetEnvironmentVariableW + pickEnv`

### 待定 / 已知限制（不藏）

- **同步抓取**：`load_image` 天生同步，一页 20–50 张图会把解析线程按住。
  CSS 两张表 173 ms 可接受，图片多了必须异步（工作线程解码 + 主线程上传 + 到达后局部重绘）
- 只支持 **PNG / JPEG**（stb 白名单；WebP/GIF/BMP 一律 `decode_failed`，不假装支持）
- `max_side=1024` 是拍的值：用户更在意 RAM/CPU 而非极限清晰度，先按这个跑
- 上传格式用 `R8G8B8A8_UNORM`（非 sRGB）；myzig 那边是 `..._SRGB`，色彩管理接上时再统一
- 图片到达**不会**触发局部重绘（同步回调的副作用：解析时就已经在了），
  等异步化之后才需要与 T6 脏矩形对接

---

## T16-B　大图解码代价（把这项并进资源仪表）

**状态**：待开工（用户 2026-12-20 定：先记工单，不着急做）　**优先级**：P2　**前置**：T16、T10-B

### 要回答的问题

同一张大 JPEG（4000×3000 量级），两条路谁更省：

| 路 | 做法 | 已知代价 |
|---|---|---|
| 现在（stb） | 全解成 RGBA8 = 48 MB，再 alpha 加权 box 缩到 1024 长边 | 解码量按原图算；瞬时峰值 48 MB + 输出 3 MB |
| WIC | `IWICBitmapSourceTransform` 让 JPEG 解码器直接出 1/4、1/8（DCT 块级降采样） | 只解 1/4 的块，CPU 和峰值都低；但只有 JPEG 认，PNG 要退回缩放器；且解码器带 COM 单元亲和性 |

T16 目前**没有**选 WIC：不是为了省 CPU，而是它只覆盖 JPEG 一种、会把管线拆成两条路、还把解码钉在主线程（见 T16 节）。所以这里要量的是「这个取舍到底丢了多少钱」——
丢了很少就彻底结案；丢了很大（比如大图解码时间差 3 倍以上、峰值内存差 30 MB+）再考虑给 stb 加「按需精细解码」，而不是回头引 WIC。

### 怎么量（沿用 T10-B 的口径，不新造一套）

1. `test/fixtures/` 加两张图：`jpeg_4k.jpg`（4000×3000 四象限）、`png_4k.png`（同尺寸带 alpha）
2. `bench_res` 增一档 img-decode：环境变量 `FUN_BENCH_IMG=1` 触发（本版 Build 没有 `b.args`，参数一律走 env，跟 `FUN_IMG_URL` 同一套），每张图跑 6 轮取中位，报四个数
   - `wall_ms`（解 + 缩总耗时）
   - `peak_bytes`（解码期峰值分配，走已有 `fun_dbg_alloc_snapshot`）
   - `out_desc`（输出尺寸，确认真缩到 1024×768）
   - `bytes_out`（输出缓冲，对齐 T16-A4 的 3145728 B）
3. 同一台机器上再跑一次 WIC 版（临时探针，不进主构建），把两行数字并排放进 `docs/PERF-资源.md`
4. 结论写回本节：**留 stb** 或 **给 stb 加降采样**，二选一，不留第三条

### 顺手要一起看的

- 24 张图连续解码时的**累计**分配峰值（T16 只量了单张）
- `max_side=1024` 这个拍的值：如果 1024 的纹理在 900×600 视口里已经够，就没有理由放大

---

## T7-W-D　DOM 缺 API 补齐（按族分批，元素兄弟族优先）

**状态**：**批 1 已完成（2026-12-20）**，批 2–4 待开工　**优先级**：P1（WPT 上分最便宜的活）　**前置**：T7-W-B（记录器已修）、T7-W-C（实现已落地）

### 现状（真数字，不是猜）

`__missing` 记录器修好后（T7-W-B），全量 391 文件只剩 **45 个名字 / 264 次**（修前 11,005 次）。按族并起来如下。「语料命中 / 失败文件」= 在 398 行清单里含该名字的文件数，以及其中 `fail>0` 的个数（2026-12-20 实测）：

| 族 | 名字与次数 | 记录次数 | 语料命中 | 其中失败文件 | 备注 |
|---|---|---|---|---|---|
| **A 元素兄弟父子** | `firstElementChild` 14、`parentElement` 14、`lastElementChild` 12、`previousElementSibling` 5、`childElementCount` 5、`nextElementSibling` 4（另有 `document.parentElement` / `document.firstElementChild` / `document.lastElementChild` / `document.childElementCount` 各 1） | 58 | 31 | **28** | 全是「从 `children` 里筛元素节点」，一段共同过滤能一次盖住六个 |
| B `insertAdjacent*` | `insertAdjacentElement` 14、`insertAdjacentText` 12 | 26 | 3 | 3 | 同一套 beforebegin / afterbegin / beforeend / afterend 定位 |
| C Shadow DOM | `attachShadow` 45、`shadowRoot` 1 | 46 | 39 | 25 | 量最大，但要把「影子树不进 `children`、样式作用域、slot」整套接上，**另立单** |
| D 表单控制 | `focus` 16、`form` 16 | 32 | 21 | 13 | `form` 要沿祖先找 `<form>`；`focus` 要引入 `document.activeElement` |
| E 节点比较 | `isEqualNode` 9、`isSameNode` 8 | 17 | 2 | 2 | 十几行能完事，性价比第二 |
| F 视图 | `defaultView` 8（+`document.defaultView` 3） | 11 | 3 | 2 | 主文档的 `defaultView` 就是 `window` 自己 |
| G TreeWalker | `createTreeWalker` 5（+`document.createTreeWalker` 5） | 10 | 1 | 1 | 要 `nextNode` / `currentNode` / `whatToShow` 一整套，另立单 |
| 零散 | `offsetTop` 9、`close` 7、`content` 5、`setHTMLUnsafe` 4、`wholeText` 3、`options` 3、`fullscreenElement` 3+3、`hasAttributes` 2、`selected`/`offsetHeight`/`name`/`type`/`selectedIndex`/`animate`/`open`/`showPopover`/`showModal`/`src`/`location`/`createNodeIterator` 各 1 | ≈48 | — | — | 逐个看，不打包 |

**`Node.pic` 12 次（已复核，2026-12-20）**：不是错名，也**不是 DOM 标准 API**。来源是 `dom/forms/form-owner-after-move.html:174/177/188` 的 `form.pic`——**表单元素的具名属性访问**（`HTMLFormElement` 的 named getter，按控件 `name`/`id` 索引）。归 **D 族（表单）**，不在"待复核"里。

### 动作（一批一提交，一批一复测）

1. **批 1 ＝ A 族（本单主体）**：先加内部过滤 `__elementKids()`（取 `children` 里 `nodeType === 1` 的），六个 API 全部基于它；规范细节别记错——`document.parentElement` 永远是 `null`，`document.firstElementChild` 就是 `documentElement`，`childElementCount` 数的是元素不是节点。
2. **批 2 ＝ E + F + `hasAttributes`**：三个都是十几行级，一次做完。
3. **批 3 ＝ B 族**：先查 `insertAdjacentHTML` 在不在（若在，直接复用它的定位逻辑），四个共用一套。
4. **批 4 ＝ D 族**：`form` 先做（纯向上找祖先），`focus` 后做（要引入 `document.activeElement` 与 `focus`/`blur` 事件，牵扯面大）。
5. C（Shadow DOM）与 G（TreeWalker）**不塞本单**，各自另开。
6. **批 4 的焦点收尾（2026-12-21 记录）**：`__isConnectedJs` 与 `__focusDirty` 目前只有定义、无生效调用点，是**留给下一批（样式/inert 触发的焦点修复）的接口**，不要当垃圾删——`__focusFixup` 已改成走同步的 `__dropFocusIfInside`，等 inert 那批接上 `__focusDirty` 再启用；届时清理与重测必须同一批做（删代码会改二进制，数字必须跟着重跑）。

### 验收（必须数字自证）

- 每批跑完：`__missing` 里**该族名字归零**（不是变少）；全量 `rate` **不许下降**（降了立即回退，说明动坏了别的语义）。
- 批 1 单独给一张「修前/修后逐文件对账」表：28 个失败文件里哪些翻了、哪些没动，没动的写出原因（大概率是「还缺别的 API」，那是后面批次的事，不算本批失败）。
- 四批全做完再报一次总账：45 个名字剩几个、264 次剩几次、`rate` 从 66.3%（T7-W-C 修好后）到多少。

### 不做

- 不做 per-tag 接口拆分（`HTMLDivElement` 等仍指 `Node.prototype`，T7-E 遗留）。
- 不为了归零而返回假值：`offsetTop` / `offsetHeight` 这类必须真去问 litehtml 排版，问不到就宁可继续缺，不做成 `0`。

---

## T7-W-SHADOW　`attachShadow` / 影子树（批 1 已收，批 2/3 待做）

**状态**：批 1 已收（`b43d680`，29 文件 47→63，全量 +16，DOWN 0）；批 2 = `<slot>` 分配 / flat tree，批 3 = 影子 id / form 关联　**优先级**：P1　**前置**：已无（批 1 已落地）

### 语料规模（2026-12-21，`wchunks4` 全量实测）

按「`__missing` 记录里出现 `attachShadow`」筛：

| 项 | 数 |
|---|---|
| 命中文件 | **27** |
| 其中有失败的文件 | **21** |
| 这些文件的断言总数 | 124 |
| 其中失败 | **98** |
| `attachShadow` 调用记录总数 | 56 |

典型分布：`dialog-moveBefore-shadow-root` 7 次、`form-owner-after-move` 4 次、`listed-form-element-reset` 4 次、
`moveBefore-id-map` 3 次，其余多为 1–2 次。

### 为什么不能塞进 focus 批

影子树要把四件事同时改对，缺一件就只涨一两条：

1. **`attachShadow({mode})` + `shadowRoot`**，`closed` 模式下 host 上读不到；
2. **影子树不能污染 `children` / `childNodes` / `querySelectorAll`**——影子内容挂在 ShadowRoot 自己的 `children` 上，
   现有遍历天然看不到。（原稿写的是「一挂上就得重写遍历入口」，读码后已推翻，见下一节；批 1 实测也证实没动遍历就 DOWN 0。）
3. **样式作用域**：影子树里的 `<style>` 不外泄、外部 `#id` 规则打不进去（跟 `T7-W-STYLE` 是同一片地基）；
4. **`<slot>` 分配**：`assignedNodes` / `assignedSlot` / flat tree 顺序，`moveBefore` 一族用例正是按 flat tree 判父子关系。

### 改动点清单（2026-12-21 读码结论，修正了原判断）

**好消息：不需要重写遍历入口。**

`children` 是每个节点上的**普通数组**（`src/js/bridge.zig:95` 的 `this.children = []`），`childNodes` / `firstChild` /
`querySelectorAll` 都只是「顺着 `children` 走」（`bridge.zig:605-641`）。影子树挂在 **ShadowRoot 自己的 `children`** 上，
所以现有遍历天然看不到影子内容——原先担心的「全家遍历重写」不成立。

**要做的四件事，按依赖排：**

1. `attachShadow({mode})` + `host.shadowRoot`：`mode === 'closed'` 时 host 上读到 `null`；重复 attach 抛 `NotSupportedError`。
2. `ShadowRoot` 节点：`nodeType === 11`、`host` 指回宿主、`getRootNode({composed})` 返回影子根或文档。
3. `__serialize` 决策：影子内容要不要进 litehtml（本引擎是「litehtml 排版 + JS 镜像」，影子树没有对应节点就只能纯 JS 存在，
   那就先只保证 DOM 侧语义，不追求上屏）。
4. `<slot>` 分配：`slot` / `assignedNodes` / `assignedSlot` / flat tree 顺序——`moveBefore` 一族用例正是按 flat tree 判父子。

**风险点（比遍历更该盯）：**
- `__syncUp` / `__rewrite`（`bridge.zig:772`）：影子树的指针根和宿主不同，重写时别把影子子树的 `__p` 冲掉；
- `__dropFocusIfInside` 与 `__isConnectedJs`：影子树里的焦点元素，`parentNode` 链到 ShadowRoot 就断了（`nodeType 11` 不是 9），
  「是否还在文档里」的判据要加上「经 host 到 document」。

### 验收

- 27 个文件里 21 个有失败的，先做「`attachShadow` 能挂上 + 影子树不进 `children`」，再看这 21 个文件翻几个；
- 每步都要逐文件对账，`DOWN` 必须为空——影子树最容易把 `childNodes` 口径搞坏，那是全量通吃的风险点。

### 批 1 已落地（2026-12-21，最小闭环，DOWN 0）

范围：`attachShadow` / `shadowRoot` / `ShadowRoot` 节点（`nodeType 11`）/ `getRootNode()` / `isConnected` 走 host。
`<slot>` 分配、flat tree、影子树 id 映射、form 关联留批 2/3。

29 文件清单（`wpt_shadow1.txt`，含 `rootNode.html`）三巡实测：

| 轮次 | 通过 | 相对上一巡 |
|---|---|---|
| 基线（`wfull1` 里这 29 个文件） | 47 | — |
| `sh1`（attachShadow + shadowRoot + ShadowRoot） | 59 | +12 |
| `sh2`（`isConnected` 经 host） | 61 | DOWN 0 / UP 2 |
| `sh3`（`getRootNode` 第一版补丁） | 61 | DOWN 0 / UP 0 |
| `sh4`（`getRootNode` 改回 JS 层 `document`） | **63** | DOWN 0 / UP 2（`rootNode.html` 3→5） |

合计 **47 → 63 = +16**，DOWN 始终为 0。

**`rootNode.html` 两版补丁的教训（值得记一笔）**：第一版按「爬到 `html` 且 `parentNode` 为空」判，
但实测 `document.documentElement.parentNode` **就是那个裸 doc 节点**（不是 `null`），条件永不成立，
所以 3/5 一动不动。第二版用 `probe_root.html` 打出身份才看清：`getRootNode()` 返回的是**裸 doc**，
而 WPT 比较的是 JS 里那个被 `__wrapRec` 包过的 `document`——`el.getRootNode() === document` 为 false。
改法是收尾一句「裸 doc === `g.__rawDoc` 就换回 `g.document`」，两处（普通 + composed）共用。

**探针踩坑**：探针自己的 `id()` 辅助函数对 document 取 `.id` 会抛 `TypeError: cannot read property 'id' of undefined`
（`document.id` 走 Node 原型的 getter，裸 doc 上没有 `__p`）。探针里一切取属性都得 `try/catch` 包起来，
否则探针报的错和被测代码无关，白跑一轮。

**批 1 之后哨兵复验（`sent3`）**：`t7e-event` PASS（click → useState → re-render → 1）、
`t7e-vue` PASS、`t7e-mount` PASS（count 0 → 1，height 181）。三个哨兵都是在批 1 改动**之后**重跑的，
说明影子树这批没碰坏真实框架路径。

---

## T7-W-MO　MutationObserver（批 1 / 批 2 已收，2026-12-21）

**诊断结论（推翻路线图旧判断「回调不派发」）**：4 个 MO 文件单跑 63/88，25 条失败 = 13 条 timeout + 12 条记录不匹配。
`tools/wpt_run.zig` 主流程是 `drainJobs(256)` → `__runQueued()` → 循环 drain → `drainJobs(64)` → `__finalize()`，
而 `g.__moFlush` 挂在 `Promise.resolve().then` 上，所以**回调确实会到**；真因是**记录没生成 / 字段不全 / 粒度不对**
（最典型：`textContent` 设值只写 `_text`，不产生 addedNodes → 没有 `__moNotify` → 不调度 → async_test 永不 done）。

**批 1（提交 `d06bbdb`，全点层）**
- `__moNotify`：attributes 记录就地查 `_attrNodes`，报真 `localName` 与 `namespaceURI`（之前 `attributeNamespace` 恒 null、名字恒 qname）
- `Attr.value`：普通数据属性 → 访问器（写 `_value`、同步 `ownerElement._attrs`、上屏、发 attributes 记录）
- `classList`：空串 `SyntaxError`、含 `\t\n\f\r` 或空格 `InvalidCharacterError`（**写之前**抛）、`toggle(x, force)` 支持 force 且无变化不写、补 `length`/`item`、类名按 `[\t\n\f\r ]+` 切
- 抽样 9 文件 194 断言 125 pass；全量 `wfull5` **3767/4350 = 86.60%**（`wfull4→wfull5` DOWN 0 / UP 4 文件 **+6**）

**批 2（提交 `8f909ec`，记录粒度）**
- `g.__moMute` 静音闸：内层逐个搬孩子时不发记录
- 片段整体搬运：片段上一条 `removedNodes`、父节点上一条 `addedNodes`（带 prev/next），不再是「一个孩子一条」
- `replaceChild(n, n)`：先 `removed` 再 `added` 两条（之前直接 return，什么都不发）
- `replaceChildren`：折成一条 replace all（`removed` = 全部旧孩子，`added` = 新参数，参数里本就是这个父节点的孩子时两边都出现）
- 抽样 132/194（`MutationObserver-childList` 31→38）；全量 `wfull6` **3774/4350 = 86.76%**（DOWN 0 / UP 1 文件 **+7**）；哨兵 `sent4` 三绿（event/vue/mount，mount count 0→1 height=181）

**批 5（提交 `aa1bbb1` 之后，classList 同一对象 + 同值也写）**
- `classList` getter 缓存同一个 token 列表对象（`SameObject`）：`el.classList === el.classList` 之前恒 false
- `add` / `remove` 的 update steps 改成**无条件写回** class 属性：同值 add、删不存在的 token 浏览器都会留一条记录（`toggle` 的 force 命中现状仍然真不动）
- 抽样 145/194（`MutationObserver-attributes` 41/42、`Element-classlist` 3/3）；全量 `wfull9` **3789/4350 = 87.10%**（DOWN 0 / UP 2 文件 +3）
- **踩坑（已修，未入库）**：第一版补丁把「缓存 + `var api = {`」插到了 `__adjTarget` 的第一个 `return {` 上（同文件里有多个 `return {`，只凭缩进不唯一），
  `insertAdjacent*` 的 beforebegin/afterend 直接退化成返回 undefined；是 `classList` 仍不同一 + 读码才发现的。教训记进 `AGENTS.md` §8.9 的姐妹条：**锚点必须带唯一上下文**。

**批 3 起的待办（按条数）**
- `textContent` 设值要留一个真 Text 子节点（4 条 timeout + childList 2 条）：等于改「元素文本存储模型」，面/环境层，必须开关 + 抽样
- `Element.attributes.value` 记录重复（expected 1 got 3 / got 2）：`Attr.value` 与 `setAttribute` 两条路都在发
- `setAttributeNS` 的 `attributeNamespace` 仍 null：记录出口只补了「查 `_attrNodes`」，命名空间在 `setAttributeNS` 自己那条路上没传下去
- `relevant-mutations` 2 条（`<img>` / `<picture>` / `<source>` 的 relevant mutation）未分析

## T7-W-Q　批次队列（2026-12-21 立，按 `wfull7` 的 568 条失败排）

口径：一行 = 一批 = 一次编译 + 一次抽样 + 一次全量 + 一次对账 + 一次提交推送（`AGENTS.md` §7.5）。
「预估」是该簇当前失败条数的上限，**不当收益承诺**；层按 §8.1 判。**同一时刻只允许一批在飞**（一个 `zig build`）。

| # | 批次 | 预估 | 层 | 风险 | 备注 |
|---|---|---|---|---|---|
| Q0 | `T7-W-HANG` bisect | 0（止损） | 环境 | 低 | **已收（2026-12-21）**：单文件 1975/1975、322 前缀 315 文件、161 前缀全跑完，**挂死不可复现** → 降级「留观」，分母是真的 |
| Q1 | 类名/标签名匹配 | 44 | 点 | 低 | **已收（`wfull10` +41，DOWN 0）**：ASCII 空白切词（20 条全消）+ 命名空间分口径比 qualifiedName + `createElement` 走 ASCII 小写；`wfull10` 3830/4350 = 88.05% |
| Q1b | `HTMLCollection` 属性语义（`listProxy` 承重墙） | ~8 | 共享件 | 中 | **半收（`wfull11` +2）**：只读 `set` 陷阱已入（严格模式抛 TypeError）；**故意留下** `item`/`namedItem` 遮蔽 + `ownPropertyNames`（两文件各 2 条），等后续批次 |
| Q2 | `Node-replaceChild` 15 / `insertBefore` 13 / `removeChild` 10 的异常与顺序 | **26~28**（原 38，扣 9 条 `frames`） | 点 | 中 | **探针已跑（2026-12-21），真根因三项**：① `createHTMLDocument`/`createDocument(doctype)` 不建 doctype 节点（`doc.doctype` null、`kids=[1]`），先做这个；② `replaceChild` 的 child-is-child 检查跑在 `ensurePreInsertionValidity` 之前（5 条 order 类）；③ doctype 相对顺序校验依赖 ① |
| Q3 | `attributes` 有序 NamedNodeMap + `getAttributeNames` 顺序 + own property names（`attributes` 20 / `namednodemap` 5 / `are-nodes` 1） | 26 | 面 | 中高 | **已收（`wfull18` +18，`attributes` 47→65/67）**：own property 语义（索引可枚举/名字不可枚举/小写过滤/去重）+ 查找口径改走 **qualified name**（含 `__keyByQName`）+ `makeAttr` 无命名空间不拆前缀 + `__htmlCase` 加文档类型判据 |
| Q4 | `ChildNode.before/after/replaceWith` | 12 | 点 | 低 | **已收（`wfull12` +21）**：改规范算法（viable 兄弟 + 参数整体收进片段 + 一次插回）；`after` 33→45、`replaceWith` 24→33 |
| Q5 | `createTreeWalker`（10 次调用 / 4 文件）+ 最小 `Selection` | 16 | 点 | 低 | **已收（2026-12-21）**：`Document-createTreeWalker` **4 败 → 5/5 全绿**；Selection 只做 API 面（不造视觉选区），`selection-preserve` 6 条改由环境层承担，另立 `T7-W-NAMED`（Window 命名访问）+ 指针命中测试，见 §25-15 |
| Q6 | 命名空间属性隔离：`namespaced-attribute-mutations` 20（带命名空间的同名 `style`/事件/`slot`/`src`/`type`/`selected` 不该影响 HTML 语义） | 20 | 面 | 中 | **已收（与 Q3 合批，`wfull18` +17，4→21/24）**：合成键 `\1ns\|<ns>\|<local>` 隔离 + `.style` 反解补 CSSOM + `on*` 补 60+ 类型；**余 3 条挂账**（slot / iframe src / option selected 属别的批） |
| Q7 | form 关联（`form-owner-after-move` 15） | 15 | 面 | 中 | |
| Q8 | realm 一族：未连接 iframe 的 `contentWindow.document`（34，6 文件） | 34 | 环境 | 高 | 带开关，先抽 6 文件 |
| Q9 | SHADOW 批 2：`<slot>` 分配 / flat tree | 7+ | 面 | 中 | 牵扯选择器与序列化 |
| Q10 | `relevant-mutations`（`<img>` / `<picture>` / `<source>`） | 2 | 面 | 低 | 要引入 relevant mutation |
| Q11 | `HTMLInputElement.type` 反射与净化 | 1 | 点 | 低 | **已收（`wfull12` +1）**：get/set + 22 个已知类型净化，MO 记录能发出来 |

### 下一批排序（按 `wfull18` 实测重排，2026-12-21）

口径：全量 391 文件 **3930/4350 = 90.34%**（`wfull19`，DOWN 0），剩余 **420 条**失败，其中 289 条集中在下面 8 个批次，131 条散在 240 个文件里（长尾）。
排序不是"条数最大的先做"，而是 **条数 ÷ 风险 ÷ 依赖**：先把"点层、低风险、单文件就能验"的吃掉，
把"面层、要动共享件"的按依赖串联，把"环境层"压到最后并带开关。

| 顺序 | 批次 | 实测失败 | 文件数 | 层 | 风险 | 依赖 | 为什么排这里 |
|---|---|---|---|---|---|---|---|
| 1 | **Q5** `getSelection` + `createTreeWalker` | **10** | 2 | 点 | 低 | 无 | 只有 2 个文件、纯新增 API，一天内能收；先拿它把"批次节奏"跑顺（编译→抽样→全量→提交都在 5 分钟内） |
| 2 | **Q14** Element 名与匹配（`tagName` / `matches-disabled` / `name-validation` / `closest` / `getElementById-namespaced-id`） | **完成**（2026-12-21） | 55 | 点+面 | 中 | Q1 已收（匹配口径已统一） | 5 文件实测 **30→55**（55/55，100%）：`tagName` 改成按「XHTML 命名空间 + HTML 文档」现算的 getter（顺带修 `__xmlParse` 丢 `xmlns`）；`:disabled` 走「真·禁用」（禁用 fieldset 内的控件，首个 legend 子树除外）；`:invalid/:valid` 补最小约束；`:has` 支持前导 `>` 且 `:scope` 透传；名字校验按实测口径拆成「元素局部名 / 属性名 / 命名空间前缀 / doctype 名」四套（`=` 是合法前缀、0x01 合法属性名）；补 `form.elements` / `checkValidity` / `FormData` / `name·value·required·disabled` 反射 / `listProxy` 迭代器。全量 `wfull21` **3963/4356 = 90.98%**（`wfull20` 3934/4350），**DOWN 0**，涨 9 个文件。详见 `docs/T7-E-WPT基线.md` §26，未做项见 §26-8 |
| 3 | **Q12** Node 面（`removeChild` 10 / `textContent` 9 / `replaceChild` 5 / `insertBefore` 5 / `childNodes` 5 / `normalize` 6 / `parentNode` 4） | **78** | 34 | 面 | 中 | Q2 已收（插入校验链） | 单批收益最大且全是高频 API，真实站点最容易踩；但一次动"节点插入/删除"主链，必须全量对账 |
| 4 | **Q10** MutationObserver 面（`sanity` 6 / `callback-arguments` 1 / 其余散条） | **15** | 14 | 面 | 低 | Q11 已收（`type` 反射能发记录） | 修 Q12 时会动 `__moNotify`，紧跟其后做，把"记录口径"一次对齐 |
| 5 | **Q7** form 关联（`form-owner-after-move` 15 / `listed-form-element-reset` 4） | **21** | 5 | 面 | 中 | 无 | 单文件 15 条，根因集中（`form` 关联在移动后失效），一个 `formOwner` 重算就能收 |
| 6 | **Q13** moveBefore 面（`child-list-selector-invalidation` 8 / `custom-element-move-reactions` 7 / `radio-groups` 7 / `shadow-root` 7 / `disconnecting-subtree` 5） | **78** | 54 | 面 | 中高 | Q12 + Q9（选择器失效通知、slot 分配） | 条数第二多，但**分散在 54 个文件**，且依赖"选择器缓存失效"与自定义元素反应链；放在 Q12/Q9 之后收，能一次吃干净 |
| 7 | **Q9** shadow / slot（`dialog-moveBefore-shadow-root` 7 / `moveBefore-dir-auto-shadow-host` 2 / 其余散条） | **23** | 21 | 面 | 中 | Q13 共享"flat tree" | 与 Q13 共用 flat tree；先做 slot 分配再回头收 moveBefore 的 shadow 分支 |
| 8 | **Q8** realm / adoption 一族 | **68** | 29 | 环境 | **高** | 必须带开关（§8.2） | 动的是"文档怎么创建 / 节点跨文档怎么活"，会让一批**从没执行过的路径**变成执行；按纪律带开关、先抽 6 文件、DOWN 必须 0 |

**长尾（131 条 / 240 文件）**：不做单独立批，挂在每批的"顺带扫"里——每批全量后按 `recon2.py` 的 UP 列表看有没有撞上，
撞上的直接并进当前批（同一次编译），没撞上的留到 92% 以后按文件批量清。

**判据（写进每批开工第一句）**：这一批动的是"点"还是"面"？动"面"就必须先跑抽样 + 全量两轮，
且全量 DOWN 必须 0 才算收（§7.5）。

**不做（写死，别再来回讨论）**：Custom Elements 全族（11）；`test_driver` / `EventWatcher` / `format_value` / `trusted_request` / `frames` 等 harness 依赖（约 40）；依赖真实布局的 `offsetTop` / `offsetHeight`。

**里程碑**（按现在每批 +6~+8 的实测收益估）：

| 阶段 | 通过/总 | 率 |
|---|---|---|
| 现在（`wfull12`，Q0/Q1/Q1b/Q4/Q11 收完） | 3854/4350 | **88.60%** |
| Q2–Q5 收完 | ≈ 3940 | ≈ 90.6% |
| Q0–Q5 收完 | ≈ 3940 | ≈ 90.6% |
| Q6–Q11 收完 | ≈ 4090 | ≈ 94.0% |
| 再往后（跨域 / 布局族，每批 +3~+5） | ≈ 4130 | ≈ 95% |

**节奏**：一批 20–40 分钟（编译 ~1 min、抽样 ~1.5 min、全量 ~10–13 min、对账+文档+推送 ~5 min），一天 5–8 批。
`T7-W-HANG` 与 `T7-W-REALM` 是唯一两个可能各吃掉半天的项。

## T7-W-ROAD　下一段路线（2026-12-21，按 `wfull2` 失败分布排序，不按喜好）

**口径**：只统计 `wfull2`（3753/4350 = 86.32%）那一轮 597 条失败的**根因类型**，不按文件数，数字都从日志现算。
当前基线已到 `wfull4`（3761/4350 = 86.46%），各簇条数按 `wfull2` 统计，做排序用，不当成绩用。
后续每一批之后的全量数字记在 `docs/T7-E-WPT基线.md` 的 §25-x（最新 §25-9），本节只做**排序**，不当基线用。

| 簇 | 断言数 | 文件数 | 层 | 一句话根因 |
|---|---|---|---|---|
| MutationObserver 记录缺失/粒度不对 | **25**（13 timeout + 12 不匹配） | 4 | 面 | 回调是能到的（`drainJobs` 在 `__finalize` 之前），真因是记录没生成、字段不全、一次操作拆成多条 —— 见 `T7-W-MO` |
| realm 一族：`contentWindow.document` 为 null | **34** | 6 | 环境 | `attr-realm-preserved-across-adoption-cases` 12、`node-creation-realm` 8、`node-realm-preserved-across-adoption` 5 …未连接 iframe 拿不到最小 window |
| `<slot>` / flat tree / 模态焦点 | **7** | 1 | 面 | `dialog-moveBefore-shadow-root` 7 条全部卡 slotted / no matching slot |
| 单进程挂死（timeout） | 待测 | — | 环境 | `T7-W-HANG` 至今没跑过 bisect，`ParentNode-querySelector-All.html` 会挂 |
| 命名访问属性 | 2 | 1 | 环境 | `document.foo` / `window.foo` 按 id/name 取元素 |
| NodeIterator pre-remove 钩子 | 1 | 1 | 面 | 删除节点时要回退迭代器 reference |
| `createTreeWalker` | 10 次调用 / 4 文件 | 4 | 点 | TreeWalker 全套遍历接口 |
| Custom Elements | 11（含 `customElements` 7 处 ReferenceError） | — | 大工程 | 注册表 + 生命周期回调 + upgrade |
| Selection（`getSelection`） | 6 | — | 点/面 | 选区模型 + `Range` 互操作 |

**排序与理由（前四件）**

1. **`T7-W-MO`：MutationObserver 派发**（11 条，面层）
   - 收益确定：4 个文件全是「回调没来」超时，修机制一次翻完；
   - 风险：MO 派发挂在写入路径上（`__moNotify` 已有），属面层 → 必须带开关 `FUN_WPT_NOMO`，先抽样 4 文件；
   - 顺带把 `ParentNode-replaceChildren` 那 2 条超时一起看（同一机制）。
2. **`T7-W-HANG`：先把挂死定位掉**（不是收益，是止损）
   - 单文件挂死会拖垮整块跑测，58 条 timeout 里有相当部分可能是被它带崩的；
   - `run_bisect.cmd` + 322/161/80 清单早就备好没跑，先跑，`DOWN` 无关，只看「哪一行开始不返回」。
3. **`T7-W-REALM`：未连接 iframe 的 `contentWindow`**（34 条，环境层）
   - 单簇最大，但**必须在 HANG 之后**：realm 用例大量异步，若挂死没排除，数字会被污染；
   - 环境层 → 开关 + 抽样 6 文件。
4. **`T7-W-SHADOW` 批 2：`<slot>` 分配 + flat tree**（7 条 + 批 1 遗留）
   - 影子树已经挂上，接着做分配就能一次翻掉 dialog 那 7 条；
   - 风险已知：`__serialize` / `__syncUp` 的 `__p` 别冲掉（批 1 已踩过一次）。

**第二梯队（AssertionError 大户，合计约 83 条，`wfull2` 现算）**

| 文件 | 失败断言 | 看起来是同一块 |
|---|---|---|
| `attributes.html` | 20 | `Attr` 节点身份 / `attributes` 集合的活视图 |
| `getElementsByClassName-whitespace-class-names.html` | 20 | 类名里的 `\t\n\f\r` 也算分隔符（我们只按 `\s+` 切了空格） |
| `namespaced-attribute-mutations.html` | 19 | 命名空间属性的 set/remove 触发与重建 |
| `Document-getElementsByTagName` / `Element-getElementsByTagName` | 12 + 12 | 标签名大小写口径（HTML 不敏感 / XML 敏感）我们一刀切了 |

这一族比 MO 那 11 条多，但它们**分散**：前三个要动「属性存储 + 活集合」这条地基，属面层偏环境，
一动就是全量通吃。所以排在 MO / HANG / REALM 之后，且必须先抽样 `attributes.html` 一族（这三个文件互为对照）。

**明确不做（理由）**

- Custom Elements（11 条但要注册表 + upgrade + 生命周期，等于再开一个 T7-E 体量）；
- 命名访问属性、TreeWalker：单独小批，别混进机制批；
- 任何 `<script type=module>` / import map 相关：跑测器不加载外部模块，做了也测不出来。

## T7-W-PT　点层 API 批 2：template.content / getElementsByName / NodeIterator / dialog（2026-12-21，已收）

**状态**：已收（`wfull4` 全量净 +8，DOWN 0；首轮 `wfull3` 曾 DOWN 1，见下）　**优先级**：P1　**层**：点（新增 API + 两个白名单/判定修正）

### 做了什么

| 项 | 实现要点 |
|---|---|
| `<template>.content` | 惰性建 `nodeType 11` 片段，第一次访问把 template 自己的 `children` 整体搬进去（`parentNode` 改指片段），之后 `__content` 复用。片段不挂在 template 下，`__serialize` 看不到，符合「模板内容不上屏」 |
| `getElementsByName` | `liveList` + `_attrs['name']` 精确匹配，挂在 `Node.prototype` 上，`document` 因为原型同源直接获得 |
| `NodeFilter` + `createNodeIterator` | SHOW_* 常量齐全；迭代器每次现算前序表（表是活的），`nextNode`/`previousNode`/`detach` |
| `<dialog>` | `open` 反射属性、`returnValue`、`show()`/`showModal()`（重复打开抛 `InvalidStateError`，打开后焦点给 `[autofocus]` 后代或 dialog 自身）、`close(rv)` 结 `open` 并派发 `close` 事件；不做 `::backdrop`、不做模态阻塞 |
| `:modal` | 伪类白名单加 `modal`，求值只认 `__modal === true` 的 dialog（`show()` 是非模态，不匹配）——`modal-dialog.html` 靠它从 `querySelector: unknown pseudo-class` 转绿 |
| `getElementById('')` | 空字符串永远不匹配，直接返回 `null`（WPT「Empty string ID values」） |

### 实测（6 文件抽样，`wpt_pt2.txt`）

| 轮次 | 通过 |
|---|---|
| 基线（`wfull2` 里这 6 个文件） | 5 |
| `pt2a`（API 补齐） | 6 |
| `pt2b`（`:modal` + `getElementById('')`） | **8** |

**全量三轮**：

| 轮次 | 合计 | 判定 |
|---|---|---|
| `wfull3` | 3760/4350 | **DOWN 1**（`namespaced-attribute-mutations` 4→3）→ 不合门槛 |
| `wfull4`（`open` 改按命名空间判） | **3761/4350 = 86.46%** | DOWN 0 / UP 5 文件 +8 → 收 |

**踩到的坑（已进 `AGENTS.md` §8.9）**：`<dialog>` 的 `open` 反射一开始读 `_attrs['open'] !== undefined`，
于是 `details.setAttributeNS('foo', 'open', '')` 也让 `details.open` 变 true，
`namespaced-attribute-mutations` 掉一条。**抽样 6 个目标文件全绿、全量才抓到**——新增访问器天生是面层，
抽样清单必须带上属性命名空间那一族（`namespaced-attribute-mutations` / `attributes`）。

### 抽样暴露的真卡点（三个都不是「点层」，别硬塞）

1. **`dialog-moveBefore-shadow-root` 0/7**：`show()`/`close()` 已不再是报错点，剩下全部落在 `<slot>` 分配 / flat tree
   （用例名里全是 slotted / no matching slot）→ 归 `T7-W-SHADOW` 批 2/3。
2. **`moveBefore-name-map` 1/3**：要的是 **document / window 命名访问属性**（`document.foo` 按 `id`/`name` 取元素、
   按树序排序）。这是「命名属性对象」特性，牵全局对象代理，属**环境层**，须先开关后抽样，单独立项 `T7-W-NAMED`。
3. **`moveBefore-nodeiterator` 0/1**：不是迭代器本身错，是缺 **NodeIterator pre-remove steps**——节点被移走时，
   若它是某个迭代器 `referenceNode` 的包含祖先，reference 要退到「被移除节点的前一个兄弟或父节点」。
   要挂在 `removeChild` 和 `moveBefore` 两个出口上，是**面层**（所有删除路径都过），单独做 `T7-W-ITER-HOOK`。

### 未做（明确留给后面）

- `createTreeWalker`（10 次调用 / 4 文件，`Document-createTreeWalker`）——TreeWalker 比 NodeIterator 面大，单独一批。
- 命名访问属性（`T7-W-NAMED`）、迭代器 pre-remove 钩子（`T7-W-ITER-HOOK`）。

---

## T7-W-STYLE　跑测器不跑样式级联，页内 `<style>` 对计算样式无效（2026-12-21 已收）

**状态**：已收（`afec5b6`，样式块收进 `<head>` + 默认开 + `FUN_WPT_NOSTYLE=1` 反向开关；全量 +4、DOWN 0）。
遗留 2 条 inert-via-style 断言已拆到 `T7-W-RESTYLE`。　**优先级**：P2　**前置**：已完成

### 实测证据

`tools/wpt_run.zig` 从头到尾**没调用过 `fun_doc_render`**（全文件只有 `fun_canvas_set_viewport`），也就是跑测期间 litehtml 从没排过版。
于是：

- 页内 `<style>` 里的规则（含 `#plain_hidden{display:none}` 这种最普通的）都不会落到计算样式上；
- 探针 `probe_fw3.html`（不入库）实测 `#plain_hidden` 的 `getComputedStyle().display` 仍是 `block`；
- 为此加的原生 `__zf_lay()`（内部 `fun_doc_render`）调用后**也仍是 `block`**，说明单纯补一次 render 不够，
  样式表本身没被载入 litehtml 的 document（`<style>` 的抽取/应用这条路在跑测器里没走）。

**旁证**：litehtml 自己是支持 `:has()` 的（`third_party/litehtml/src/html_tag.cpp:768`），所以不是选择器能力问题。

### 卡住的断言

- `focus-within.html`：「:focus-within ... moving to a subtree that would become inert via style」（期望整页空集）
- `fire-focusin-focusout.html`：「Don't fire focusin and then correct when moving to a tree that is made inert using style」

### 待做

1. 跑测器建文档时把页内 `<style>` 一并交给 litehtml（现在只给 HTML 文本）；
2. 提供「强制一次级联 + 排版」的受控入口（`__zf_lay` 已有骨架，但要在样式表真的挂上之后才有意义）；
3. 完成后再复核 `getComputedStyle` 相关用例（`t7e-rect` 探针与 `Element-getBoundingClientRect` 一族）会不会翻分。

---

## T7-S2　站点兼容体检（23 站清单已定稿，**挂起，空闲再跑**）

**状态**：**首轮已跑（降级版）**，见本节末「首轮结果」　**优先级**：P4（不挡主线）　**定稿**：2026-12-21

清单在 `docs/网站兼容清单.md`（可对外分享的那一份）：

| 档 | 数量 | 站点 |
| --- | --- | --- |
| A 可达 | 8 | 百度百科、搜狗百科、360 百科、新浪新闻、网易新闻、Internet Archive、AP News、Reddit（`old.reddit.com`） |
| B 够得着 | 8 | 必应中国、腾讯新闻、澎湃、界面、36 氪、财新、Bing、GitHub |
| C 难 | 2 | CNN、Google 搜索 |
| D 现范围不做 | 5 | X、Facebook、Gmail、Notion、DeepSeek 对话（`chat.deepseek.com`，仅测 L1 登录页） |

**开工时要做的三件事**（顺序固定，别跳）：

1. 写 `tools/site_probe.ps1`：输入一行一个 URL，输出五列 —— 达到级别（L1–L4）/ 控制台报错数 / DOM 断言 `通过/总数` / 首屏耗时 ms / 截图文件名；报错按名字归并（`TypeError: xxx is not a function`、`ReferenceError: xxx is not defined` 这类）。
2. 第一轮只跑 **A 档 8 个**（"该过没过"信息量最大），B 档第二轮，C 档不看分数只看崩在哪，D 档只测 L1。
3. 数字回填 `docs/网站兼容清单.md` 的表，报错归并表贴进 `docs/T7-E-WPT基线.md`，再据此定代码批次——**不许凭感觉排批**。

**跑测纪律**（同 §7.x）：真开窗口、真联网；结束关窗并核 `left=0`，不留僵尸窗口进程；同一时刻只允许一个体检进程。

### 首轮结果（2026-12-21 20:41，23 站全跑一遍）

**产出**：`tools/site_probe.ps1`（抓 = WebClient 取字节 + charset 头/meta 判 UTF-8 → `probe_site.exe` 排版出 BMP）+ `tools/sites_23.txt`（23 站定稿清单）。数字全表回填 `docs/网站兼容清单.md` §六。

**为什么是降级版**：规格里的五列有三列现在没有仪表 —— 控制台报错数、DOM 断言、首屏可读耗时都要求「真 URL + 跑页面 JS」，而 `probe_net`/`probe_site` 都不跑 JS，`fun.exe` 这个主体还没建（现在是各 probe 拼的）。所以本轮只给「抓得到 / 排得出 / 画得出」这一档，另外三列**留空不假装有**。

**数字**：23 站里 15 个抓到了，8 个排出正文（GitHub、Notion、360 百科、新浪、网易、澎湃、界面、财新）；5 个抓到但是空壳（正文靠 JS：百度百科、搜狗百科、腾讯新闻、36 氪、DeepSeek）；Bing / 必应中国各只出 63 字；AP News 403；7 个网络层不通（`archive.org` 解析到 31.13.91.33、`x.com` 解析到 157.240.12.36，都在 Facebook 段，属出口线路问题，不是渲染器的锅）。

**顺手拿到的两个结论**：① 建树是大头 —— 网易新闻 548ms 里排版 66ms（12%）、绘制 33ms，提速先啃 parse。② 31455px 页高 / 5.8 万字形不崩不超时，容量够用。

**下一轮的门槛**（不解决就只能停在 L1 一半）：`fun.exe` 主体，或给跑测器加「从 URL 开页并统计 JS 报错」的入口。

**2026-12-21 21:00 调整**：8 个网络层不可达的站（Internet Archive、AP News、Reddit 旧版、CNN、Google、X、Facebook、Gmail）从 `tools/sites_23.txt` 移出跑测，条目改成注释并逐条写死原因，清单不删。改后复跑 15 个在测站：14 个拿到并排出，百度百科这次回 403（前一轮 200，服务端限流）。**字节上限与超时已加并实测**（`-MaxBytes` 默认 4MB、`-Timeout` 默认 25s，另加总耗时秒表，因为 `HttpWebRequest.Timeout` 是按单次请求算的、跳转会乘倍数）：CNN 从「挂死 >600s」变成 「25.9s 返回超时（已读 393KB）」，15 站在测整轮从 50–110s 降到 **21.3s**。CNN 仍留在停测段，放开也只会在预算内被掐。

**2026-12-22 调整**：X（`x.com`）与 Facebook（`facebook.com`）按用户判定删除（非高频站点），`tools/sites_23.txt` 变 **21 站**（在测 15 + 停测 6），`docs/网站兼容清单.md` §五 删 EN-7 / EN-8 两行并留空号；跑测范围同步收窄，3 号画像按 21 站统计，不再按 23 站。

**2026-12-22 第二批**：InternetArchive / RedditOld / Google / Gmail 退出跑测（用户判定），`tools/sites_23.txt` 变 **17 站**（在测 15 + 停测 2：APNews 403、CNN 7MB）；`docs/网站兼容清单.md` 上述四条状态列改 `不测`、行保留，网络层不通 5 → 1。3 号画像按 **17 站** 统计。

---

## T7-W-HANG　全量跑测挂死在 `ParentNode-querySelector-All.html`（未定位）

**状态**：**未修**，已用四段分跑临时规避　**优先级**：P1（挡住「全量数字可信」这一条）　**发现**：2026-12-21（`wfull3`、`wfull5` 两次）

> **读名字的口径**：`wfullN` 只是 `cc.ps1 -Name` 的日志标签，同一个标签会被反复用。本节说的 `wfull3`/`wfull5`
> 是**当日更早**的两轮（398 行单进程清单，挂死）；同日稍后的同名 run（四段分跑，见 §25-8/§25-9）都跑完了，
> 该文件在其中是 `tests=1975 pass=1975`。引用时一律带上「哪份清单、分不分块」。

### 现象（实测，不是猜）

同一个单进程全量跑测（398 行清单）两次停在同一处：

```
B ParentNode-querySelector-All.html bytes=105
（无后续输出，.done = -1）
```

- `wfull3`（2026-12-21 早）与 `wfull5`（同日）**都停在 `dom/nodes/ParentNode-querySelector-All.html`**；`wfull2`、`wfull4` 同一份清单能跑完，该文件在 `wfull4` 里是 `tests=1975 pass=1975 fail=0`。
- 不是崩溃而是**挂死**：残留 `wpt_run` 进程存活（pid 7652），CPU 累计 89.6s 后**不再增长**、WS 24.7MB、日志字节数两次采样完全不变（141,998 B）。`CloseMainWindow` 无效，只能 `Stop-Process` 清掉。
- 单跑该文件 1975/1975 通过（见 §22-5），所以触发条件是**累积状态**（前 322 个文件跑完后的内存/句柄/JS 堆），不是该文件自身内容。
- 顺带证实一次**包装器陷阱**：`cc.ps1 run -Cmd "a & b & c"` 里 `> log` 只绑到链中最后一条，中间几条的输出会丢；四块分跑改用 `C:\Windows\TEMP\run_chunks.cmd` 逐条调用、每块打 `=== CHUNK n ===` 标记（见 AGENTS.md §3 补充）。

### 临时规避（只保口径，不算修复）

全量改 **4 段分跑**（每段 ≈100 文件，各自独立进程），数字按段拼合；`wfull5` 那种「单进程 391 文件」的数字在修好之前**不再作为基线**。

### 待做（自证钩子，先让程序把数字打出来）

1. **每文件内存**：`FUN_WPT_MEM=1` 时每个文件结束打一行 `M <file> rss_kb=<n> js_kb=<n>`（进程 RSS + `JS_ComputeMemoryUsage`），先用它回答「是不是单调涨」。
2. **单文件看门狗**：`FUN_WPT_FILEWATCH=<秒>`，超时后打印「当前文件 + 已跑断言数 + rss/js 堆」并自己退出（退出码专用值），把挂死点变成一条可读记录，而不是让整轮挂住。
3. **前缀复现 + 二分**：用前 322 文件的清单复现，二分到最小触发前缀（先 322 → 161 → …）。二分前不猜根因。

### 判据

能稳定复现、并指出挂在哪一行 JS / 哪个循环（或哪次分配返回 null 后被当成功用），才算修好。分块跑只是口径变更，不算解决。

---

## 调试钩子清单（长期保留）

**纪律**：钩子一律长期保留，不随功能提交删除。新增钩子必须满足三条：① 默认关闭（环境变量或开关）；② 只在调试路径打日志，不进产品收益路径；③ 在本节登记。

| 钩子 | 位置 | 开关 | 打出什么 | 用途 / 首次使用 |
|---|---|---|---|---|
| `FUN_DBG_CHILDAT` | `src/platform/litehtml_adapter.cpp`（`fun_node_element_child_at`） | 环境变量 `FUN_DBG_CHILDAT=1` | 每次调用一行：`[childat] node=0x<句柄> idx=<N>` | 定位悬垂指针 / 句柄错位。2026-12-20 靠它抓到 WPT 段错误：同一句柄 idx=0、1 成功后第三次崩，进而查出 `removeChild` 摘下的节点 `__p` 未清空 |
| `FUN_DBG_IMG` | `src/page/host.zig`（`cbLoadImage`） | 环境变量 `FUN_DBG_IMG=1` | 每张图一行：`[img] OK   <文档><src> · <字节> B · 抓 <ms> · 解 <ms> · 纹理 <w>x<h>（固有 <w>x<h>）`，或 `[img] SKIP ... · <原因>` | 分清「litehtml 没来要这张图」和「来了但被闸门/解码挡下」。T16 装好，排查真站图片缺失用 |
| `FUN_DBG_CSS` | `src/page/host.zig`（`cbImportCss`） | 环境变量 `FUN_DBG_CSS=1` | 每次 `import_css` 一行：`[css] href=<原样> base=<上级 base> → ok <字节>`，或 `→ 跳过（<原因>）`，或 `→ 装不下（<需要> ≥ <缓冲>）` | 分清「litehtml 根本没来要这张表」和「来了但我们没给」。T15 装好但**尚未真正启用**（离线探针用假抓取器的 `lastUrl()` 就能对上请求），留给真站排查用 |
| `FUN_CSS_URL` | `test/probe_css.zig`（`pickEnv`，第 262 行） | 环境变量给一个 URL | 拿它替代内置离线抓取器：直接抓这个 URL 的 CSS | T15 对账用：喂真 URL 看 `import_css` 走没走通；不设则退回内置夹具 |
| `FUN_IMG_URL` | `test/probe_images.zig`（`pickEnv`，第 558 行） | 环境变量给一个 URL | 拿它替代内置夹具图 | T16 真站图片排查：确认宿主三回调在真 URL 上能走通 |
| `FUN_NET_URL` | `test/probe_net.zig`（第 49 行，直接问内核） | 环境变量给一个 URL | 抓它并打印状态码 / 长度 / 头 | T13 网络层：`net` step 可喂真站；不设则用内置夹具 |
| `FUN_WPT_FAILPRINT` | `tools/wpt_run.zig`（`main` 读、`g_fail_print` 用） | 环境变量给一个十进制数，默认 **40** | 每个 WPT 文件最多打印多少条 `R … FAIL|…` 明细 | 聚某一批失败用：默认 40 条会把 `ParentNode-querySelector-All.html` 的 747 条截断，设 2000 才能全量归因。2026-12-20 起可用 |
| `FUN_WPT_STACK` | `tools/wpt_run.zig`（`main` 读 → `globalThis.__envStack`）+ `test/wpt_harness.js`（`__errText`） | 环境变量 `FUN_WPT_STACK=1` | 失败消息后面多打一段异常栈（`at matchCompound (prelude.js:1521:27)` …） | **定位"消息看不出行号"的失败**：`cannot read property 'id' of undefined` 这种只有一句话，靠栈才追到 `matchCompound` 直接读 `el._attrs['id']`、而部分元素没有 `_attrs`。2026-12-21 装好，实测 3368 行栈输出 |
| `__stats`（脚本侧计数器，不是 env） | `src/js/bridge.zig` prelude（`g.__stats`） | 自动挂载，无需开关 | `replace`（重写次数）、`replaced`（累计重写节点数）、`maxNodes` / `maxTag`（最大一次重写的规模）、`syncUp`（向上找指针次数） | 证伪"一个小改动把整棵树重建了"这类猜测；读法示例 `test/probe_t7e_hit.zig:378` |
| `fun_dbg_style_stats` / `fun_dbg_sizeof_css_properties` / `fun_dbg_sizeof_element` | `src/platform/litehtml_adapter.cpp` | 无 env 开关，只由 `test/bench_res.zig` 调用 | 每次取样返回：节点数、去重样式对象数、样式字节数；另两个返回 `sizeof(css_properties)=4360`、`sizeof(element)=192` | P1 拆解：量出「每元素 8 KB 样式、1.9 对象/元素、objKB 恒等于 sizeof」，结论见 `docs/P1-样式拆解实测.md` |
| **选择器探针**（脚本，不是 env 钩子） | `tools/sel_probe.js` | `node tools/sel_probe.js [selectors.js] [bridge.zig]` | 两行总数 + 逐条明细：`invalid 总数=N 该抛没抛=M` / `valid 总数=N 不该抛却抛=M`，每条列出名字与原文 | **改选择器解析器后的第一道闸门**：它把 prelude 里 `cssUnescape/cssIdent/parseCompound/parseSelectorList` 剥出来在 node 里单跑，拿 WPT 自己的 `selectors.js`（34 条非法 + 207 条合法）对打，1 秒出结果，比「改一处 → 编译两分钟 → 看 WPT」快两个数量级。2026-12-20 靠它一轮揪出 32 条误抛（`\t` 空白、`[lang\|="en"]`、`:nth-last-*`、伪元素、`\|*`），修完 34/34 该抛全抛、误抛归零（仅剩 1 条 WPT 自己标错位置的 `[align="center"` 未闭合，行为正确）。退出码非 0 即有缺口，可进 CI |

**构建期开关**（不是运行时钩子，放这儿一起查）：`-Dreact-dir`（默认 `.zig-cache/react182`）、`-Dvue-dir`（默认 `.zig-cache/vue35`）、`-Dwpt-list`（默认 `C:/Windows/TEMP/wpt_filelist.txt`）、`-Dwpt-harness`（默认 `test/wpt_harness.js`）、`-Drelease`（走 ReleaseFast）。

## 已完成（归档）

已完成的实施记录（T1–T6、改名与产品名决策、T7-E 早期档位、T3/T4/T5/T6 收尾等）整体搬到 **`docs/TODO-归档.md`**（369 行，原样搬运）。

要看“当时是怎么做成的”去那份；要判断“现在到哪了”只看本文件顶部的状态总览与下面各节。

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

P1（样式共享，目标 18.66 → 6 KB/元素）→ P3（arena，目标 ≤2 次/元素）→ P2（默认样式表复用，上限 147 KB/文档）→ P5（多标签上限 + LRU）。
（P4 图集 A8 已作废：图集本就是 R8 1 MB，原先的 4 MB 是仪表按 4 字节/像素误算。）
四条验收线已定稿：rss ≤30 MB/页、分配 ≤2 次/元素、存活 ≤1.5 KB/元素、CPU ≤200 ms/页（详见 `docs/PERF-资源.md` §2/§11）。

**样式拆解已完成（2026-12-20）**：`sizeof(css_properties)=4360 B`、`sizeof(element)=192 B`，样式占 **8.0 KB/元素**（存活 19 KB 的 43%），平均 **1.9 个样式对象/元素**，objKB 恒等于 sizeof。两条路线（共享去重 / 结构瘦身）与收益上界见 **`docs/P1-样式拆解实测.md`**。

## T7-W-RESTYLE（插入后重算祖先样式）

**症状**：两条断言坚持「样式变 inert 后焦点该被丢」，我们丢不掉：

- `dom/nodes/moveBefore/focus-within.html` → `:focus-within ... becomes inert via style`（got 4, want 0）
- `dom/nodes/moveBefore/fire-focusin-focusout.html` → `Don't fire focusin and then correct ... inert using style`（got 1, want 2）

**已排除**：`__hiddenByStyle` 确实在读计算样式（`__zf_computed(el.__p,'display')`），JS 侧链路是通的；
`probe_style.html` V1 证明源文件 `<style>` 能进 `m_styles` 并作用于新节点。

**卡点**：`document::append_children_from_string()` 只对**新加入的子树**跑 `apply_stylesheet(m_styles)`，
容器的 `:has(button)` 匹配不会重跑，容器的 computed `display` 停在 `block`。

**三条可选路（都属环境层，按 §8.2 必须先开关后抽样）**：

1. 给 litehtml 加一个「局部重算祖先选择器」的公开接口（上游补丁，需写进 `SOURCE.txt`）；
2. 适配层在插入后对整个 body 调一次 `compute_styles(true)`（成本高，但只影响运行期，不动上游）；
3. 维持现状，把这 2 条记为「依赖祖先重算，暂挂」，写进 DOWN 清单。

**不建议**：在 JS 侧自己解析 `<style>` 做一套迷你层叠——会和 litehtml 的真值打架，属于两套真相。

## Q15 窗口具名属性访问（P1+P2）—— 完成（2026-12-21）

`window[name]` 重做成「注册表 + 访问器」：`id` 与 `name`（HTML 命名空间的 `embed/form/img/object` + `iframe/frame`）
两个来源、装成不可枚举的访问器、页面赋值即自我遮蔽、名字归零时真删；取值口径是「可导航上下文优先 → 单个给元素 →
多个给活 HTMLCollection」，id 与 name 混命中合成同一集合（树序）。

named-access 语料 18 文件 82 断言：**48 → 69**（+21）。全量 `wfull23` **3970/4356 = 91.14%**（`wfull20` 3934/4350），**DOWN 0**，`script_err` 仍 41。剩余 13 条已逐条归口：WindowProperties 原型链 7 条（P0）、
iframe 初始空文档 / src 加载 2 条、srcdoc 与子文档 window.name 2 条、Proxy 语义 1 条、跨 realm 1 条。
详见 `docs/T7-E-WPT基线.md` §27。

**清单扩充（用户拍「并」）**：18 个 named-access 用例并入 `wpt_c3/c4`，全量分母 391 → **409 文件 / 4438 断言**；新基线 `wfull24` = **4039/4438 = 91.01%**，对 `wfull23` **DOWN 0**（原 391 文件逐条不变，新增 18 文件 +69）。今后全量比较一律对 `wfull24`。

## Q16 · Constraint Validation API —— 完成（2026-12-21）

validity / willValidate / validationMessage / setCustomValidity / checkValidity / 
eportValidity
全部落地，标志计算压在 __ctState，值的类型净化（date/month/week/time/number/range）放在 IDL 读取时做。
表单语料 61 文件：**85/887 = 9.58% → 862/914 = 94.31%**。全量 \wfull26\ **4042/4438 = 91.08%**，对 \wfull24\ **DOWN 0**。
剩余 52 条已归口到 §28-6 挂账（week/month range、time 反向区间、\	est_driver\ manual、option 图片折叠、Option 两套状态）。
详见 \docs/T7-E-WPT基线.md\ §28。

## Q17 · step / stepMismatch（含 week 形状 bug）—— 完成（2026-12-21）

先修了底层：\<input type=week>\ 的 value 从来解析失败（正则按 \YYYY-MM\ 吃 \YYYY-Www\），修完 weekmonth 的 5 个文件连带 checkValidity/reportValidity 一起涨 21 条。
step 的整除改成 BigInt 精确十进制（浮点商法在 /3e-15\ 与 \-12345678.9/1e-12\ 上同时judgment错）。
表单语料：**862/914 → 885/914 = 96.83%**（+23）。全量 \wfull27\ = **4042/4438 = 91.08%**，对 \wfull26\ DOWN 0。
剩余 29 条已归口 Q18（option 两套状态 12、option.text 5、radio 4、textarea.defaultValue 3、manual 3、其它 2）。详见 §29。

## Q18 · option 两套状态 / radio 组 / 戳破假基线 —— 完成（2026-12-21）

option 拆成 selectedness（可脏）+ defaultSelected（内容属性），index/form/text-setter 一起修；option.text 按命名空间判 replaced 与 script；radio 的 valueMissing 改组级；补 click() 激活行为；min>max 反向区间两头都判越界。
表单语料：**885/914 → 958/963 = 99.48%**。

**基线换了**：harness 缺 `format_value`，凡在断言消息里调它的文件整篇 ReferenceError 被吞（script_err=1、tests=0，看起来像没内容）。补上后全量 \wfull28\ = **5853/8841 = 66.20%**（断言数从 4438 涨到 8841，13 个文件从「整篇死掉」变成真跑），逐文件 **DOWN 0**，并通过数净增 1811。
今后全量基线一律对 \wfull28\（8841 / 5853），旧的 91.08% 是虚高。详见 §30。

---

## Q19　分母排除 + 噪声底（2026-12-21 收）

**状态**：已完成　**提交**：见本节列出的两个文件

三件事，全部有数字：

1. **噪声底 = 0**：单进程全量连跑 10 遍，10 份 SUMMARY 完全一致（8841/5853/2988/28），单遍 45.3–65.7s。此后「DOWN 0」有底气了 —— 1 条的差异不是抖动。
2. **挂死率 = 0/10**：这 10 遍没复现 `ParentNode-querySelector-All` 挂死。它确实偶发（历史上有 `wfull3`/`wfull5` 两次），不修也能跑，但**不能宣称已修**。
3. **分母排除**：`Document-characterSet-normalization-1/2.html` 需要 `encoding.py` 这个服务器端点，本机没有 → 从分母划出（−654 tests / −18 pass / −636 fail，精确对账无连带）。规则写进 `test/wpt_skip.txt`，脚本对 c1–c4 全块过滤并打印 SKIP 行自证。

**新基线（今后一律对这条）**：`wfull30` = files 407 / **tests 8187 / pass 5835 / fail 2352 / script_err 28 = 71.27%**。
旧 `wfull28` 的 8841/5853 作废（分母含了跑测器给不出前提的 654 条）。

---

## Q20　classList 补齐 + window 事件/load 派发（2026-12-21 收）

**状态**：已完成　**基线**：wfull31

**结果**：pass 5835 → **6481**（+646），fail 2352 → **1706**，通过率 71.27% → **79.16%**。逐文件 DOWN 0，提升只落在 3 个文件：classList 945→1390（+445）、createElementNS 2→155（+153）、createElement 另 +48。

**踩到的坑（值得记）**：`createElementNS` 报 594 条 `TypeError: not a function`，看着像方法没实现，实际是同一条链同步跑全过 —— 是用例里 `window.addEventListener("load", …)` 炸的，`window` 是全局对象、没有事件表。同时跑测器从未派发 `load`。两处一起修才解锁。教训：**同一句错误消息背后可能是一整类用例的起跑线断了**，先看是哪一行抛。

**classList 补齐**：replace / value / supports（空白 token 抛 TypeError，与 add 的 InvalidCharacterError 不同）/ toString（属性原值）/ length 去重 / `classList[0]` 下标 / 迭代器。

**下一批候选**：`createElementNS` 余 441 条全指向「非 HTML 命名空间的元素不该是 HTMLElement」，需要按命名空间重构原型族（Element / HTMLElement / SVGElement），不是补方法能解决的。

---

## Q21　iframe 帧源三处断点（2026-12-21 收）

**状态**：已完成　**基线**：wfull33

**结果**：pass 6481 → **6883**（+402），fail 1706 → **1304**，通过率 79.16% → **84.07%**，DOWN 0。`Document-createElementNS.html` 155 → 461。

**三处断点**：① 帧加载器拒根相对路径（`/common/dummy.xml`）→ 改为按 `FUN_WPT_ROOT` 解析；② 静态 iframe 不走 `appendChild`，`__frameStart` 从未被调 → 派发 load 前补扫一遍；③ XML 声明被 HTML 解析器塞进 body，污染 `documentElement.textContent` → 入解析器前剥掉。

**前置**：sparse 检出没有 `common/`，需补 `dummy.xml` / `dummy.xhtml` 两个夹具（不进仓库）。

**下一批**：元素接口族（命名空间 + 小写标签名决定 `Element` / `HTMLElement` / `HTMLXxxElement` / `SVGElement`），`Document-createElementNS.html` 余 135 条主力在这里；另 `Element-classlist.html` 余 30 条属性记录细节。

---

## Q22　名字与命名空间校验（2026-12-21 收）

**状态**：已完成　**基线**：wfull34

**结果**：pass 6883 → **7059**（+176），fail 1304 → **1128**，通过率 84.07% → **86.22%**，DOWN 0。

**内容**：① `createElementNS`/`createAttributeNS` 补四条 NamespaceError 规则（抽 `__nsValidate`，与 `setAttributeNS` 共用）；② **校验顺序**按规范：先字符后命名空间 —— 顺序错会让 33 条从“没抛”变成“抛错类型不对”；③ `createProcessingInstruction` 的 target 必须过 XML 1.0 第 5 版 Name 生产式（属性名那张宽表管不住 `-A`/`0A`/`÷`/`‹`），data 不得含 `?>`。

**下一步候选**：PI 伪属性（192，功能不是校验）、`XMLDocument`/realm（164+）、`Node-textContent`（40）、classList 变更记录（30）。

---

## Q23　XMLDocument 与 createDocument 一家（2026-12-21 收）

**状态**：已完成　**基线**：wfull36　**提交**：`5377e0b`

**结果**：pass 7059 → **7326**（+267），fail 1128 → **861**，通过率 86.22% → **89.48%**，DOWN 0。`DOMImplementation-createDocument.html` 206 → **434 全过**，`Document-createElementNS.html` 572 → **596 全过**。

**内容**：① 造出 `XMLDocument` 接口对象，`createDocument` 的返回文档原型指过去（`Object.getPrototypeOf(doc)` 用例直接比）；② 文档 `location` 从 `undefined` 补成 `null`；③ `createDocument` 的 doctype 走真收养（换 ownerDocument、从原父节点摘下、当第一个孩子），主文档自己的 doctype 也进 `children`；④ `adoptNode` / 跨文档插入改成**深收养 + 连 Attr 一起**，`Attr.ownerDocument` 改成从 `_doc` 现算的访问器；⑤ 限定名只按**第一个**冒号切（`f:o:o` 的 localName 是 `o:o`，XML Name 允许冒号 → 该抛 NamespaceError 而不是字符错）。

**踩坑（值得记）**：① 探针一个 `test()` 只能看到第一条失败，一连串 `assert_equals(…, "SHOW")` 白写；② 比 `ownerDocument` 与 `document` 的身份时不能拿 Proxy 比裸对象，`===` 永远不等，会把人骗成「没生效」；③ 接口构造器加了 `Symbol.hasInstance` 之后，`.prototype` 是个裸 `{}`，WPT 拿 `Object.create(HTMLElement.prototype)` 再 `cloneNode()` 就 `not a function`（唯一一次 DOWN，已修）。

**下一批候选**：PI 伪属性（415，功能不是校验，现网零使用）、真 realm 一族（iframe 无 src 要有 about:blank 文档 + 每 realm 一套接口，结构性的）、`Node-textContent`（40）、classList 变更记录（30）。

---

## Q24　无 src 的 iframe 与文档工厂方法（2026-12-21 收）

**状态**：已完成　**基线**：wfull38　**提交**：`803d4f3`

**结果**：pass 7326 → **7371**（+45），fail 861 → **816**，通过率 89.48% → **90.04%**，DOWN 0。realm 一族 6 个文件基本清零：`node-creation-realm` 13/13、`attr-realm-preserved-across-adoption-cases` 12/12 全过。

**内容**：① 没写 `src` 的 iframe 也造 `about:blank` 子文档（原来 `if (!src) return`，`contentWindow` 恒 null —— 42 条 realm 用例第一句就死在这）；② 16 个文档工厂方法从「每个文档一份自有属性」搬到 `DOC_PROTO`（`Document.prototype`）上，函数首行 `var d = this;`，因为 WPT 会 `inner.Document.prototype.createTextNode.call(document, 'x')` 跨窗口借方法；`DOMImplementation` 四个方法同理（`IMPL_PROTO` + `this.__doc`）；③ `XMLDocument.prototype` 改成继承 `Document.prototype`（原来直接继承 `Node.prototype`）；④ 顺手补 `g.CDATASection`、`cloneNode` 文档副本对齐源原型、`__docHasBC` 闸门（没有浏览上下文的文档里 iframe 不造子窗口）。

**踩坑（值得记）**：① `Document.prototype` 换位置是**全局性**动作，所有派生文档的路径都要自己对齐原型 —— 抽样看不出来，只有全量逐文件对账才暴露 2 条 DOWN；② `window.CDATASection` 缺位报的是 `invalid 'instanceof' right operand`，长得像用例坏了；③ 42 条 `cannot read property 'document' of null` 里，`null` 已经指明断在「没有子文档」这层，别直接去改 realm。

**诚实边界**：本轮**没有**做 per-realm 接口对象 —— 所有窗口共用同一份 `g.Text` / `g.Document`，`instanceof` 只按节点形状判，`frame.contentDocument.createTextNode('x') instanceof Text` 与 `inner.Text === window.Text` 都是 `true`。realm 那 42 条全是 `assert_true`、没有断言「不是」，所以形状判据能把它们过掉，但**跨 realm 的 instanceof 语义是假的**。真 realm 要做一整批（每 realm 克隆原型图 + `n.__realm` 冻结 + hasInstance 同时看两者）。

**下一批候选**：PI 伪属性（200，功能不是校验，现网零使用）、`Node-textContent`（40）、classList 变更记录（30）、`form-owner-after-move`（15）、`Node-removeChild`（10）。

---

## T10-C　性能验收 v1（四条线）

**状态**：进行中（2026-12-22 立单）　**前置**：T10 / T10-B 两台仪表已完成

### 为什么立这张单

两台仪表 2026-12-20 就建好了（时间口径 `docs/PERF-口径.md`、资源口径 `docs/PERF-资源.md`），
四条验收线也是那天定的（`rss ≤ 30 MB/页`、`alloc ≤ 2 次/元素`、`live ≤ 1.5 KB/元素`、`cpu ≤ 200 ms/页`），
但**优化一个动作都没做**：四条线全部超线 12–73 倍。功能面的「能跑」随 T13–T16 与 T7-F 收口后，
这一块成了唯一还欠着的验收。

### 现有基线（2026-12-20，ReleaseFast，960×600，commit `3474ac2`）

| 量 | l 页实测 | 验收线 | 差 |
|---|---|---|---|
| 存活内存 / 元素 | 18.78 KB | ≤ 1.5 KB | **12.5 倍** |
| 分配次数 / 元素 | 68 次 | ≤ 2 次 | **34 倍** |
| rss / 页 | 34.2 MB | ≤ 30 MB | 超线 |
| CPU / 页 | 234 ms | ≤ 200 ms | 超线 |
| 时间合计 | 261.1 ms（parse 111 / layout 27 / script 121） | — | — |

### 拆解已完成（P1 前置）

`docs/P1-样式拆解实测.md`（2026-12-20，commit `d95c2bd`）量出：

- `sizeof(css_properties)` = **4360 B**、`sizeof(element)` = 192 B；
- l 页 1224 元素 → **2340 份样式对象**（1.9 份/元素，`m_text_css` 只共享了一部分）；
- 样式占 **9963 KB = 43%** 的存活内存（8.14 KB/元素）。

### 已核实的可行性前提（2026-12-22）

对 `third_party/litehtml/src` 全量核查「样式对象是否运行期写回」：

- 字段级赋值 `css().xxx = …`：**0 处**；
- 方法级写操作 `css().set_xxx(…)` / `css().line_height() = …`：**22 处**，分布是 `el_text` 13 处
  （写的是同一父节点下所有文本子节点共享的那一份，按设计安全）＋ 各元素子类 9 处（`el_image` /
  `el_button` / `el_input` / `el_select` / `el_svg` / `el_style` / `el_textarea` / `el_before_after` / `table`）；
- 结论：写入**只发生在 `compute_styles` 期间**，compute 完成后是只读的。

所以 A 路线（按指纹共享）可行，但**必须两段式**：每次 compute 之后重建共享，下次 compute 之前先拆共享
（`use_count() > 1` 时拷贝一份）。直接共享、不管写回，会在 `refresh_styles`（DOM 改动触发重算）时
把一份共享对象改脏，波及所有同款元素。

### 待办

1. 两段式共享的最小实现（按整份对象字节去重：hash + memcmp，保守但不会误合并），带编译开关。
2. 接完用两台仪表各跑一次，看时间与内存**是否同向**（`PERF-资源.md` §9 明说了不许只看有利的那个）。
3. 结构瘦身（4360 B → 1 KB 量级）要动第三方头文件，排在共享之后评估。

### 不做

- 不考虑字体图集（本来就是 R8 / 1 MB，无收益，P4 已作废）。
- 不在 P1/P3 之前做多标签内存上限（阈值会被虚高的基数带偏）。

## T24　JS 能力上限抬升（约束优化）— **立单，未开工**（2026-12-22）

**唯一目标**：在这台机器的硬预算内，把"文字站能读能交互"的覆盖面做到最大。

**废掉两条旧口径**：① 不再"先便宜后架构"，实现成本权重为 0；② 不再"宁可少支持"，砍功能是失败不是策略。
预算靠工程满足 —— **先降基线、再装能力**。

**硬预算（任一行变差即该子项不通过）**：事件→像素 ≤1 ms、滚动帧 ≤2 ms、首次可读 ≤250 ms、
二次打开 ≤60 ms、单次 JS ≤100 ms 硬中断、单页结构写 ≤50 ms 且 ≤200 次、常驻内存 ≤34.2 MB、
像素 `diffpx=0`、`t2` 11/11。

**四个子项**：
- `T24-0` 取证：六个埋点（`[ttfp]`/`[js]`/`[dom]`/`[atlas]`/`[mem]`/`[dom4]`），产出基线表进 `PERF-口径.md` §4-J。
  **`[dom4]` 四段拆账不出来，不许动 T24-B。**
- `T24-A` 字形光栅化离开关键路径：视口优先 + 空闲补 + 磁盘字形缓存。冷首帧 `doc` 10.8 → ≤5 ms，
  二次打开 ≤2 ms、命中 ≥90%，**不降超采样倍数（画质不许动）**。
- `T24-B` C 类结构写脱离全文档（最大一块）：先 `[dom4]` 拆 ser/parse/rebuild/layout，再 litehtml 最小 fork
  （4 个 `extern "C"` 结构操作，不调 `rebuild_render_tree`）+ **一帧合并一次 layout**。
  100 次 `appendChild` ≈600 ms → ≤30 ms，单次 p50 ≤0.3 ms。
  **结构语义用像素证：JS 建树 vs 等价静态 HTML，`diffpx=0`。**
- `T24-C` JS 时间控制：预算 1500 → 100 ms 硬中断（**诚实条款：QuickJS 无法挂起续跑，不做语句级切片**）；
  滚动期 JS 冻结；rAF 对齐 present。
- `T24-D` 能力阶梯：`localStorage`/`matchMedia`/`closest`+`performance.now`+`setInterval`/
  `IntersectionObserver`/`fetch` 同源文本/三个样板页（代码高亮、折叠全文、目录树，等 B）。
  每项必附 Δ首屏 ms / Δ滚动帧 ms / Δ内存 KB + 一个"从坏到好"的站。

**不做**：SPA 全量重渲染、虚拟列表、Canvas、Worker、XHR、框架完整支持、JIT、V8、套壳。

全文：`docs/T24-JS能力上限抬升-2026-12-22.md`


## T25　站点级 JS 策略 + 无 JS 阅读态补强 — **立单，等 T24-C 合入后开工**（2026-12-22）

**起因**：实测开 GitHub 时 CPU 19–20%（Chrome 同页 100%）；不跑 JS 已可读，跑 JS 更好但 CPU 明显上升。

**核心判据**：*跑 JS 之后正文有没有变多？没变多，那 JS 就是在白烧 CPU。*

**前置取证（先做）**：2×2×2 矩阵 —— {GitHub, 本地长文} × {JS 开/关} × {静置 30 s / 滚动 30 s}，
口径 `(Get-Process fun).CPU` 差 ÷ 30 s ÷ 2 核。**8 格全部有数进 `PERF-口径.md` §4-K**，
这张表同时回答"关 JS 到底省多少"。19% 若出现在**静置**则属异常，嫌疑点为 `main.zig:1611` 的 `waitMsg(4)` 路径。

**三档**：`full` / `read`（dom 配额 20 次、预算 50 ms，超限静默拒） / `off`。
**判定四信号**：`text_len`、`script_bytes`、`[js] wall`+`[dom] n`、**`Δcontent`**（跑 JS 前后正文/图片差）。
规则式闭环：首访记账，次访按账决策；设置里打印理由（"本站上次跑 JS 380 ms，正文 +0 字符 → off"）。
**手改永久优先**（自动/开/关），可"忘掉本站"。

**无 JS 补强**：R1 `img[data-src]` 解析后回填（零 JS，收益最大）；R2 阅读态 CSS（限宽 72ch/行高 1.6/
fixed 浮层降 static/隐藏高度 0 空容器）；R3 `details` 与 tab 全展开；R4 无 JS 时不懒加载（限并发+总字节）。

**验收**：① 同页 JS 开/关 CPU 差 > 60%；② 自动 vs 人工标注一致率 ≥ 80%（23 站）；
③ 手改重启仍生效；④ 无 JS 可读性（正文可见字符/总字符）≥ 90%；⑤ `off` 档滚动帧 ≤ 2 ms；
⑥ 全局门 `diffpx=0`、`t2` 11/11、内存 ≤ 34.2 MB；⑦ 判定理由可打印。

**边界**：T24-C 改 `script.zig` 的 deadline/冻结；T25 改"要不要跑"的入口 + profile + UI。
**串行，不双写。**

全文：`docs/T25-站点级JS策略-2026-12-22.md`

