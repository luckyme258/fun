# TODO 归档（已完成记录）

> 2026-12-20 从 `docs/TODO.md` 原样拆出，内容未改。
> **状态与未完成事项一律看 `docs/TODO.md`**；这里只回答“当时是怎么做成的”。
> 拆出原因：TODO.md 原本 970 行，其中 362 行是归档，查状态时翻半天。

---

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
