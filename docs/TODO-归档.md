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

---

## 归档-2026-12-22（从 `TODO.md` 整段搬运，未改一字）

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

---

## 归档-2026-12-22 补（T7-F 落地记录 / T7-W-ROAD，从 `TODO.md` 整段搬运，未改一字）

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

## 归档-2026-12-22（第三批：T18 结案正文）

> 从 `docs/TODO.md` 整段搬运，未改一字。

## T18　发布档崩溃：脚本跑完后的第二次 `fun_doc_render` 崩 0xC0000005 —— **P0 阻塞，排查中**

只在**桌面路径**的 `fun.exe` 上触发，`zig-out` 下的 debug / fast 档不崩；两次 WER 记录偏移一致（`0x69b42`），说明是确定性路径不是随机内存踩踏。

取证现状（可复跑，未结案）：
- 触发点：脚本执行完毕后第二次进入 `fun_doc_render`。第一次上屏正常、页面可见。
- A/B 已做：同源码 `55bb16f` 的四个二进制 —— `E:\fun_try\zig-out\bin\fun.exe` = 0、桌面旧 `fun.exe` = 0、`zig-out\bin` 旧档 = 0、A3 后 `zig-out-fast\bin\fun.exe` = **-1073741819**。最后一份的崩已定位为 A3 的 `g_disk_reg` 悬空指针（见台账 §0，已修）；**桌面路径那一份的 `0x69b42` 仍无人认领**。
- 未做：拿桌面那份跑 `cdb -c "g"` 抓调用栈；未对比桌面 vs `zig-out` 两边的加载路径差异（怀疑与 cwd / 相对资源路径有关，`FUN_OPEN` 的 `file:///` 一向 `ok=false`，见台账 §6）。

判据（结案标准）：桌面路径 `fun.exe` 连开 3 次 `FUN_OPEN_TIMES=3` 退出码全 0，且 `zig build test` 仍 10/10。

> 注意：这单与 A3-P0（已在 `a975835` 修复）是**两回事**，别被"现在不崩了"骗过去 —— A3 修的是 `zig-out-fast` 那一份。

---

## 归档-2026-12-22（第四批：T17-C 结案正文）

## T17-C　跨域资源并发抓（外链脚本 / 样式表 / 图片，预扫 + 4 路并发 + 缓存） —— **P0，待开工**

现状是**串行阻塞解析**：遇到跨域 `<link rel=stylesheet>` 就同步抓、同步解析，抓完才继续解析下一个标签。必应首页实测 6 个跨域样式表吃掉 **840 ms**，而且全部挡在首屏之前 —— 这是首屏时间的主要成分，不是字形、不是 JS。

要做的三件事（顺序不能换）：
1. **预扫**：HTML 解析到 `<head>` 结束前先扫一遍全部外链（script/link/img），得到 URL 清单；
2. **4 路并发抓**：固定 4 个 worker（这台机器 2 核，再多没收益），抓完按原文档顺序交付，保证脚本执行序不变；
3. **同页缓存**：同 URL 只抓一次（跨域样式表常被多页复用，跨页缓存见 T17-D，本单只做页内）。

判据：必应首页 `[ttfp]` 与 `[paint] doc` 各降 ≥ 300 ms；`zig build test` 10/10；`t7site` 站点体检无新增 `ok=false`。
