# 待办 / 工单

状态取值：`待开工` · `进行中` · `阻塞` · `待复验` · `已完成`
最后更新：2026-12-22

> **体量**：**907 行 / 94 KB**（2026-12-22 第四次搬运后实测）。已完成条目**已全部迁出**（原 1,861 行 → 现在 907 行），正文剩下的每一行都是未完成或进行中的工单。
>
> 规矩：**状态总览（顶部表）必须留在这里**；新完成的条目按同样方式整段搬去 [`docs/TODO-归档.md`](TODO-归档.md) 并在下面的「已归档」表里加一行；单段超 ~15 KB 的按 T 段拆 `docs/TODO-T1x.md`。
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
| T7-W-SLOW | 单个 WPT 文件 85 s：`ParentNode-querySelector-All.html` 占整轮 32.1% | **已结案**（2026-12-22） | **根因不是选择器算法，是跑测器的 JS 引擎被编成 -O0**：`zig build wpt` 不带 `-Drelease` 时 Zig 的 `standardOptimizeOption` 返回 `.debug`，`quickjs.c` 全程 -O0，引擎实测慢 8–16 倍。修法：`build.zig` 里引擎 C 代码固定 `.fast`（`-Dqjs-opt=debug` 可回退）。该文件 84,969 → **10,406 ms**，全量 391 文件 264,903 → **84,671 ms**（-68%，均值 677 → 216 ms，每文件底噪 296 → 93 ms），SUMMARY 逐字不变（8759/6831/1928/77.99%）。详见 `docs/T7-W-SLOW-单文件85秒定位-2026-12-22.md` |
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
| T17-C | 跨域资源并发抓（样式表同步预热 + 脚本后台预热，4 路并发 + 页内缓存） | **P0** | **已完成 2026-12-22**：新增 `src/net/prefetch.zig`；`openShell` 在建文档前预热样式表，解析期命中页内缓存；同延迟页（6×200 ms）`[ttfp]` **1282→469 / 1312→453 ms（-63%）**，`[pf] css` 422 ms = 6 请求压成 2 波，服务器侧 4 请求 3 ms 内同时到达；`FUN_PREFETCH=0` 一键回退；net 层 27 条单测已挂进 `zig build test`。过程与边界见 [`docs/T17-C-并发抓资源-2026-12-22.md`](T17-C-并发抓资源-2026-12-22.md)，数字见台账 §0B | T19 |
| T17-D | 外链脚本跨页缓存（LRU） | P2 | 待开工 | T17-C |
| T17-E | 页面没变就不重排 | P2 | 待开工 | T17-A |
| T18 | **发布档崩溃**：脚本跑完后的第二次 `fun_doc_render` 崩 0xC0000005 | **P0 阻塞** | **已完成 2026-12-22**：真因不是二次 render 重建树，是 `text.setPrewarmSource(p.html)` 存了借用切片、而 `openPage` 返回就 `free(p.html)`，下一次 `measure` 的 `prewarm` 扫已释放页。桌面档偏移 `0x7b3cc`（`.pdata` 圈进 `[0x7b1f0,0x81479)`，函数只引用 `'bulk advance '` → `prewarm`）。修法=自持拷贝；1x/2x/3x 全退 0、`zig build test` 10/10；见台账 §0A、`docs/T18-发布档崩溃-2026-12-22.md` §8 | — |
| T19 | **parse 慢的真因归因**（六段表说 85% 在 parse，但 gumbo 只 7 ms） | **P0** | **已定性：parse 里 86%+ 是网络等待，不是解析**（`import_css` 本体 0.85 μs；必应页 6 个 `r.bing.com` 绝对 URL 被 bench 真发出去，每次 114–177 ms）。原归因文档 `docs/PERF-parse归因-2026-12-22.md` 的核心结论**已被推翻**，改看 `docs/PERF-网络混入parse-2026-12-22.md` | T10 |
| T19-A | `import_css` 每回调一次新建并清零 512 KB 缓冲 → 改复用 | **P0** | 已完成（2026-12-22）：`pa: el_link` 2277 → 745 ms，file 页 parse 2808 → 1392 ms（debug 档）。**注意：这两个数都含 6 次真实网络往返，成绩不能算改动的功劳**，要 `-Dbench-offline=true` 重测才有效 | T19 |
| T19-B | `Caps.max_sheets = 8` 太小（必应一页 94 张样式表，真机只抓 8 张，86 张被丢） | **P0 正确性** | **已修（2026-12-22）**：张数只留防呆 **8 → 128**，真闸交给字节（`max_total_bytes` 1.5 → **4 MB**）与时间（`budget_ms` 12 s）；预扫额度 `prefetch.max_urls` 32 → **64**（原来 40 张只预热 32 张）；新增 `FUN_CSS_CAP="<张数>,<总KB>"` 可不改码 A/B。取证：合成 40 张表页 `too_many` 32 行 → **0 行**、`[pf] css urls` 32 → 40；`zig build css` 8/8（A6：40 张全收 + 第 40 张高度生效）；`zig build test` 28/28（默认 40 张全进、压到 5 张时第 6 张仍被挡）；`[mem] peak_rss` 40.9 MB 不变。**未做**：真站 94 张现场没复现（本机 SYSTEM 会话只拿到必应壳页 1 张表）；像素对账在本会话做不了（无可见桌面）。详见 `docs/T19-B-样式表张数闸-2026-12-22.md` | T19 |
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
| T26-A | **`type="module"` 被当 classic 脚本跑**（GitHub 的 JS 从来没跑起来过） | **P0 正确性** | **已修（2026-12-23，见 `docs/T26-A-module脚本-2026-12-23.md`）**。原症：`isNonJsType()` 把 `"module"` 算进 JS 白名单 → module 段走 `JS_Eval(GLOBAL)`，遇 `import`/`export` 必抛 SyntaxError。改法：`isNonJsType` 拆出 `typeOf`/`isModuleType`；`JS_SetModuleLoaderFunc(rt, modNormalize, modLoad)` + `setModuleContext(loader, doc_url)`（`page.zig` 在 `runAll` 前接）；`evalModuleCode` = `JS_Eval(MODULE|COMPILE_ONLY)` → `JS_ResolveModule` → `JS_EvalFunction`；`JS_VALUE_GET_PTR`/`JS_VALUE_GET_TAG` 是宏，用 `src/js/qjs_mod.c` 开口。外链 module 一律按**绝对 URL** 取源码（与 `modLoad` 同 key → URL 缓存命中、不重下）；内联 module 合成名 `<doc>#s<偏移>`，normalize 拼相对地址前砍 `#`；裸说明符返回 NULL（无 npm / 无 import map）。取证：合成页 `[js] scripts` **1 → 3**（三段 ok=true，含嵌套 import）；探针 `zig build t26a` → `globals='1,14,17'`、`sub.js` 只加载一次、`MOD` 不漏全局、两个负例不崩；`zig build check` **PASS 34 · FAIL 0**。顺手修的真 bug：异常被引擎清掉时 `JS_GetException` 给 UNINITIALIZED，`captureError` 只判 null/undefined → 把垃圾串 `[uninitialized]` 当错因（`quickjs.c:14958`）；现改为认 tag + `noteErr` 兜底写「哪一步 / 哪个模块」。未做：import map（GitHub 裸名仍失败，见 T26-B）、动态 `import()` 与顶层 await 未单测、真站未复现 | T26 |
| T26-B | **ESM 闭包边界**（GitHub 能否吃到 bytecode） | P1 | 已量化，结论「**只缓存一个文件不可行**」：`core-31ac`（461,355 B）静态 import 6 条，三个相对依赖全是 **d1 叶**（`96683`=469,085 / `app-runtime`=113,744 / `react-core`=300,397），闭包 **1,344,581 B**；但两个裸名走 **import map**（9 条键），而 `third_party/quickjs` grep `importmap` **0 命中** → 引擎没这机器，默认 normalizer 对非 `.` 开头说明符原样返回（`quickjs.c:30921-30923`）；另有一条 `react-router/dom` 连 map 都没有，即便实现 import map 仍会在 `JS_ResolveModule` 断掉；还有 `await import(e.module)` 计算型动态导入无法预编译。**缺任一条，整块失败、收益为 0** | T26-A |
| T26-C | **bytecode 缓存的安全边界**（`JS_ReadObject` 吃可信输入） | **P0 安全** | **已拍板 c（HMAC-SHA256，key 编进二进制）**，2026-12-22；a / b 的否决理由见 `docs/t26/T26-module与RCE-附页.md` §二。威胁模型：单进程无沙箱，JS 与渲染器同地址空间。三条按成本排：**a. 缓存目录只读**（别放 TEMP）——成本最低、17/17 全站覆盖、对准真实攻击面（多用户/共享机/被投毒共享目录），挡不住同 SID 进程；**b. sha256 白名单**——覆盖极低（跨站去重仅 1.0%，白名单化把 99% 可缓存字节挡在门外），只能当功能裁剪开关；**c. HMAC 签名**——成本最高，key 编进 exe 则逆向即 dump，只在跨机器分发缓存时才值。**负结论：无沙箱前提下，只要缓存目录可被攻击者写，三条都拦不住 RCE** —— 没有一条能替代「缓存目录与 exe 同信任域」这一前提 | T26 |
| T28-C | **样式表预扫覆盖不足**（必应 98 张表只预热 62 张，30+ 张串行等 RTT，占 create 45%） | **P0 性能** | **已修（2026-12-23 夜，未提交）**：`prefetch.max_urls` 64 → **128**、`max_workers` 4 → **8**；`pa: el_link` **3308 → 12 ms**、取表 `load` 合计 **3575 → 9 ms**（92 张全命中页内缓存、一次网络没走）、`create` 7419 → 2104~2966 ms（Debug）、`open->pixel` 10250 → **4204 ms**（Debug）/ **2578 ms**（ReleaseFast）。**顺带打通诊断链**：litehtml `perf::print_all()` 打 `std::cout`，GUI 程序无控制台认领 → `-Dlh-perf=true` 一行不出；改为 C++ 存全局字符串 + Zig 侧 `[ia]` 打印。**口径裁决**：`PERF-parse归因`（"网络已证伪"）/`PERF-网络混入parse`（"86% 是网络"）/`首屏3.6秒归因`（"慢在样式匹配"）三方说法以本条为准 —— `compute_styles` 只占 create 的 14%，`el_link` 是它的 3 倍。**并发甜点实测**：4 路 1407 ms / 8 路 703 ms / 16 路 578~1016 ms。详见 [`T28-C-样式表预扫覆盖-2026-12-24.md`](T28-C-样式表预扫覆盖-2026-12-24.md)，数字见台账 §0E | T19-B |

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

## 已归档（全文在 [`docs/TODO-归档.md`](TODO-归档.md) 的「归档-2026-12-22」一节，原文一字未改）

> 这里只留索引，不重复数字。要查"当时怎么做的、实测多少、踩了什么坑"，点进归档。
>
> 2026-12-22 四次搬运合计：**27 段 / 从 TODO 搬出 977 行**（T1–T6 更早那批另在归档开头），归档文件现 1,404 行。

| 编号 | 事项 | 原状态 |
|---|---|---|
| T7-A | litehtml 落到 third_party 并接进构建 | 已完成（2026-12-19） |
| T17-C | 跨域资源并发抓（预扫 + 4 路并发 + 页内缓存） | 已完成（2026-12-22） |
| T7-B | 真窗口 + swapchain + 事件驱动脏区 | 已完成（GDI 上屏路径全绿；DXGI 真 swapchain 待交互会话复验） |
| T7-C | 真页面上屏 + 导航与地址栏 | 已完成（2026-12-19） |
| T7-D | 可变树验证（改节点 + 重排） | 已完成（2026-12-19） |
| T7-S | 真实站点体检（普通电商站能不能看） | 已完成（2026-12-19） |
| T8 | C ABI 与命名空间改名 `zigfly` → `fun` | 已完成（2026-12-20） |
| T9 | 构建优化级别：`-Doptimize` 为何被拒 | 已完成（2026-12-20 收口） |
| T10 | 性能仪表（bench） | 已完成（2026-12-20） |
| T12 | 地址栏真输入（WM_CHAR 字符通路 + 剪贴板粘贴） | 已完成（2026-12-20） |
| T13 | 网络第一刀：WinHTTP 主文档 + 字符集解码 | 已完成（2026-12-20） |
| T14 | 地址栏关键词搜索 | 已完成（2026-12-20） |
| T15 | 外链 CSS | 已完成（2026-12-20） |
| T16 | 图片：抓取 + 解码即缩放 + 64 MB LRU | 已完成（2026-12-20） |
| T10-B | 资源仪表（低端机口径） | 已完成（2026-12-20） |
| Q15 | 窗口具名属性访问（P1+P2） | 已完成 |
| Q16 | Constraint Validation API | 已完成 |
| Q17 | step / stepMismatch（含 week 形状 bug） | 已完成 |
| Q18 | option 两套状态 / radio 组 / 戳破假基线 | 已完成 |
| Q19 | 分母排除 + 噪声底（2026-12-21 收） | 已完成 |
| Q20 | classList 补齐 + window 事件/load 派发（2026-12-21 收） | 已完成 |
| Q21 | iframe 帧源三处断点（2026-12-21 收） | 已完成 |
| Q22 | 名字与命名空间校验（2026-12-21 收） | 已完成 |
| Q23 | XMLDocument 与 createDocument 一家（2026-12-21 收） | 已完成 |
| Q24 | 无 src 的 iframe 与文档工厂方法（2026-12-21 收） | 已完成 |
| T18 | 发布档崩溃（桌面档 `0x7b3cc`）= prewarm 读已释放 html | 已完成（2026-12-22） |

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

### 落地记录（T7-F-A，2026-12-20） —— 已归档

> 原文见 `docs/TODO-归档.md` 的「归档-2026-12-22 补」。

### T7-F-B 落地记录（2026-12-20，同日完成） —— 已归档

> 原文见 `docs/TODO-归档.md` 的「归档-2026-12-22 补」。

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

## T7-W-ROAD　下一段路线（2026-12-21，按 `wfull2` 失败分布排序） —— 已归档

> 当时按 `wfull2`（86.32%）排的路线，已被 `wfull18/19`（90.34%）的实测取代；**当前排序只看 §T7-W-Q 的「下一批排序」**。
> 原文见 `docs/TODO-归档.md` 的「归档-2026-12-22 补」。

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

**状态**：**未复现（2026-12-22），看门狗已就位**；真正的可执行项拆成 **T7-W-SLOW**（单文件 85 s）　**优先级**：P1 → **P2**（不再挡「全量数字可信」）　**发现**：2026-12-21（`wfull3`、`wfull5` 两次）　**结案记录**：`docs/T7-W-HANG-挂死定位-2026-12-22.md`

> **读名字的口径**：`wfullN` 只是 `cc.ps1 -Name` 的日志标签，同一个标签会被反复用。本节说的 `wfull3`/`wfull5`
> 是**当日更早**的两轮（398 行单进程清单，挂死）；同日稍后的同名 run（四段分跑，见 §25-8/§25-9）都跑完了，
> 该文件在其中是 `tests=1975 pass=1975`。引用时一律带上「哪份清单、分不分块」。

### 2026-12-22 复跑结果（先看这段，下面的现象是历史记录）

- **两轮 398 清单单进程全量（无分块）都跑完了**：`files=391 tests=8759 pass=6831 fail=1928 rate=77.99%`，
  两轮逐字一致，`WATCH: 无`，没有残留进程。判据按本节「真挂死 vs 极慢」采样：在 322/323 号文件处
  CPU 增量 **10.94 s / 12 s ≈ 91%**、日志仍前进 → 属**极慢**，不是死锁。
- **「像挂死」的那个文件是 `ParentNode-querySelector-All.html` 本身慢**：单文件 **84,969 ms**，
  占整轮 391 文件总耗时（264,903 ms）的 **32.1%**；同族 `-content` 版只要 1,250 ms（**差 68 倍**）。
- 内存：JS 堆末-首 **-26 KB**（每文件新建/销毁，无跨文件泄漏）；RSS 14.3 → 25.2 MB，峰值 33.1 MB
  恰好也在这个 85 s 的文件上，文件结束即回落。
- 历史「CPU 89.6 s 后不增长」那次的原始日志**已不存在**（TEMP 里 141,998 B 的文件没了），
  所以本单**不写「已修」，只写「未复现」**。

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

### 待做 → 已完成（2026-12-22）

1. ✅ **每文件内存 + 耗时**：`FUN_WPT_MEM=1` 每文件结束打
   `M <file> ms=<墙钟> rss_kb=<n> js_kb=<n> js_obj=<n> js_str=<n>`。已用于两轮全量。
2. ✅ **单文件看门狗**：`FUN_WPT_FILEWATCH=<秒>`，超时打
   `WATCH <file> #<序号> sec=<n> rss_kb=<n> js_kb=<n> exit=94` 并按专用退出码 94 自杀；
   已用 12 秒阈值实测触发过一次（验证路径通）。
3. ⏸ **前缀复现 + 二分**：因为复现不出来而**暂不需要**；工具已备（`t7wh_prefix.py <N>`），复发时直接用。

### 判据

能稳定复现、并指出挂在哪一行 JS / 哪个循环（或哪次分配返回 null 后被当成功用），才算修好。分块跑只是口径变更，不算解决。

---

## 调试钩子清单（长期保留）

**纪律**：钩子一律长期保留，不随功能提交删除。新增钩子必须满足五条：① 默认关闭（环境变量或开关）；② 只在调试路径打日志，不进产品收益路径；③ 在本节登记；④ **数字型 env 一律逐字符解析，不许写 `len = got - 1`** —— 2026-12-22 实测这台机器上 `GetEnvironmentVariableW` 返回的已经是不含结尾 0 的字符数，减 1 会吃掉末位：`FUN_WPT_FILEWATCH=120` 被读成 12、`FUN_WPT_MEM=1` 被读成 0（开关静默失效，跑完整轮才发现日志里一行 `M` 都没有）；⑤ **计时类钩子/跑测器一律不许跟宿主默认优化档走** —— 2026-12-22 实测：`zig build wpt` 不带 `-Drelease` 时 `standardOptimizeOption` 返回 `.debug`，`quickjs.c` 全程 -O0，引擎慢 8–16 倍，把「单文件 85 s」全记在了选择器头上。现在 `build.zig` 把引擎 C 代码固定 `.fast`，要调引擎再 `-Dqjs-opt=debug`（那时的计时不能当性能数据）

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
| `FUN_WPT_MEM` | `tools/wpt_run.zig`（`main` 读 `g_mem`，`runOne` 末尾打） | 环境变量 `FUN_WPT_MEM=1` | 每个文件跑完一行 `M <file> rss_kb=… js_kb=… js_obj=… js_str=…`（进程工作集 + `JS_ComputeMemoryUsage`） | **回答「跑三百多个文件后内存是不是单调涨」**，T7-W-HANG 第 1 条自证钩子。首轮实测见 `docs/T7-W-HANG-挂死定位-2026-12-22.md` |
| `FUN_WPT_FILEWATCH` | `tools/wpt_run.zig`（`main` 起 `watchThread`） | 环境变量给秒数，如 `FUN_WPT_FILEWATCH=300`；0 = 关 | 单文件超时打 `WATCH <file> #<序号> sec=… rss_kb=… js_kb=… exit=94` 并用**专用退出码 94** 自杀 | **把「整轮无声挂住」变成一条可读记录**，T7-W-HANG 第 2 条自证钩子。默认关；开上报数必须带 `[wpt] cfg …` 行（跑测器开跑第一行就自报配置） |
| `FUN_WPT_SELSTAT` | `tools/wpt_run.zig`（`main` 读 `g_selstat` → `globalThis.__selprof`）+ `src/js/bridge.zig` prelude（`g.__sel`） | 环境变量 `FUN_WPT_SELSTAT=1` | 每个文件跑完一行 `P <file> sel=<c>\|<t>\|<n>\|<m>\|<p>\|<pt>\|<q>\|<qt>\|<sn>\|<tt>\|<at>\|<ain>\|<ak>\|<pc-json>`（调用数 / 累计 ms / 扫过节点 / 匹配尝试 / 解析次数 / 解析 ms / matchCompound 次数 / 其最外层独占 ms / sibIdx+nthMatch 次数 / tag 段 ms / 属性段 ms / 属性兜底次数 / 兜底扫键数 / 各伪类次数表） | **回答「qsa 的时间花在解析、匹配还是伪类」**，T7-W-SLOW 主用。默认关，关时只多一次属性读 + 分支 |
| `FUN_WPT_SELFTEST` | `tools/wpt_run.zig`（`runOne` 里，harness 之前） | 环境变量 `FUN_WPT_SELFTEST=1` | 一行 `SELFTEST loop1M=…ms prop0.5M=…ms str0.2M=…ms re0.2M=…ms` | **给 JS 引擎做基线标定**：判断「业务代码慢」还是「引擎被 -O0 编」。正常 QuickJS-ng（-O2）是 loop1M≈60–70 ms；-O0 时是 570 ms+。注意它逐文件执行，要配 `FUN_WPT_LIST` 单文件清单用 |
| `__stats`（脚本侧计数器，不是 env） | `src/js/bridge.zig` prelude（`g.__stats`） | 自动挂载，无需开关 | `replace`（重写次数）、`replaced`（累计重写节点数）、`maxNodes` / `maxTag`（最大一次重写的规模）、`syncUp`（向上找指针次数） | 证伪"一个小改动把整棵树重建了"这类猜测；读法示例 `test/probe_t7e_hit.zig:378` |
| `fun_dbg_style_stats` / `fun_dbg_sizeof_css_properties` / `fun_dbg_sizeof_element` | `src/platform/litehtml_adapter.cpp` | 无 env 开关，只由 `test/bench_res.zig` 调用 | 每次取样返回：节点数、去重样式对象数、样式字节数；另两个返回 `sizeof(css_properties)=4360`、`sizeof(element)=192` | P1 拆解：量出「每元素 8 KB 样式、1.9 对象/元素、objKB 恒等于 sizeof」，结论见 `docs/P1-样式拆解实测.md` |
| **选择器探针**（脚本，不是 env 钩子） | `tools/sel_probe.js` | `node tools/sel_probe.js [selectors.js] [bridge.zig]` | 两行总数 + 逐条明细：`invalid 总数=N 该抛没抛=M` / `valid 总数=N 不该抛却抛=M`，每条列出名字与原文 | **改选择器解析器后的第一道闸门**：它把 prelude 里 `cssUnescape/cssIdent/parseCompound/parseSelectorList` 剥出来在 node 里单跑，拿 WPT 自己的 `selectors.js`（34 条非法 + 207 条合法）对打，1 秒出结果，比「改一处 → 编译两分钟 → 看 WPT」快两个数量级。2026-12-20 靠它一轮揪出 32 条误抛（`\t` 空白、`[lang\|="en"]`、`:nth-last-*`、伪元素、`\|*`），修完 34/34 该抛全抛、误抛归零（仅剩 1 条 WPT 自己标错位置的 `[align="center"` 未闭合，行为正确）。退出码非 0 即有缺口，可进 CI |

**构建期开关**（不是运行时钩子，放这儿一起查）：`-Dreact-dir`（默认 `.zig-cache/react182`）、`-Dvue-dir`（默认 `.zig-cache/vue35`）、`-Dwpt-list`（默认 `C:/Windows/TEMP/wpt_filelist.txt`）、`-Dwpt-harness`（默认 `test/wpt_harness.js`）、`-Drelease`（走 ReleaseFast）。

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

