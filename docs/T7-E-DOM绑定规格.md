# T7-E　DOM 绑定规格（实现依据）

日期：2026-12-19
状态：已定稿并落地（C1–C13 均按本文实现；实测记录见 §12–§14 与 `docs/T7-E-WPT基线.md`）
上位文档：`docs/T7-JS与DOM-资产盘点与路线.md`（资产与排期）、`docs/T7-JS支持路线评估.md`（为何改树而非整页重建）

本文只回答一件事：**绑定层到底长什么样、每个方法什么语义、哪些明确不做。**

---

## 1. 范围

| 项 | 定 | 依据 |
|---|---|---|
| 目标通过率 | WPT G1+G2 = 4,504 条断言，过 90% | 见资产盘点第 3 节 |
| 语言分工 | C++ 动 litehtml 树；Zig 接 JS 世界；C 只是声明 | Zig 不能直接调 C++ |
| 真源 | **litehtml 元素树是唯一真源**，JS 侧不存副本 | 该树本身即 DOM 形状 |
| 验收哨兵 | React 18.2（主）、Vue 3.5（次） | 淘宝/知乎在用 |

---

## 2. 对象模型（必须先定的一个决定）

**选瘦包装，不做镜像树。**

```
JS 里每个节点对象 = { __ptr, __type, __doc }   // 三个字段，不存属性与子节点
读任何属性 → FFI 到 C++
```

理由：

1. 镜像树要维护双向 diff，一旦两边漂移，bug 极难定位。
2. QuickJS 的 FFI 调用是数十纳秒级；一帧几千次属性读也就零点几毫秒。
3. litehtml 那个树本来就是 DOM 形状（`parent()` / `children()` / `el_text`），再加一层副本没有收益。

**两个例外必须是 JS 侧的真对象**（React/Vue 会往上挂东西、按属性名读写）：

- `node.style` → `CSSStyleDeclaration` 包装：写入拼内联样式串并标脏，**不立即排版**
- `node.classList` → `DOMTokenList` 包装：`add/remove/toggle/contains`，内部改 `class` 属性

**对象必须可 `Object.defineProperty`**（React 的 value tracker 就这么干）。实现上建议用 `Proxy`：`get` 先查 target 自有属性，再查原型方法，最后落到 C++。

---

## 3. 接口清单

### 3.1 必须有（P0，不实现就跑不起来）

**Document（9）**
`createElement` `createTextNode` `createDocumentFragment` `getElementById` `querySelectorAll`
`documentElement` `body` `head` `addEventListener`

**Node（17）**
`nodeType` `nodeName` `parentNode` `childNodes` `firstChild` `lastChild`
`nextSibling` `previousSibling` `ownerDocument` `isConnected`
`appendChild` `insertBefore` `removeChild` `replaceChild` `cloneNode` `contains` `textContent`

**Element（14）**
`tagName` `id` `className` `classList` `style` `children` `childElementCount`
`setAttribute` `getAttribute` `hasAttribute` `removeAttribute` `remove`
`getBoundingClientRect` `focus`

**滚动与尺寸（5）**
`scrollTop` `scrollLeft` `scrollHeight` `scrollWidth` `clientWidth` `clientHeight`

**Event（4）**
`addEventListener` `removeEventListener` `dispatchEvent` `preventDefault` / `stopPropagation`（事件对象方法）

**全局（7）**
`setTimeout` `clearTimeout` `requestAnimationFrame` `queueMicrotask`
`performance.now` `MessageChannel` `navigator.userAgent`

**集合（3 类）**
`NodeList{length,item}` `HTMLCollection{length,item}` `DOMTokenList{add,remove,toggle,contains}`

### 3.2 可以空实现（有接口、返回保守值）

| 方法 | 返回什么 |
|---|---|
| `getComputedStyle(el)` | 只回 litehtml 支持的属性；不支持的返回 `''`，不抛错 |
| `element.matches(sel)` / `closest(sel)` | 支持简单选择器，复杂回 false |
| `insertAdjacentHTML` | 走 `append_children_from_string`（注意 6 ms） |
| `alert` / `confirm` / `prompt` | 打日志，返回默认值 |
| `fetch` / `XMLHttpRequest` | 存在但 reject（第二阶段再接网络） |

### 3.3 明确不做（写死，禁止顺手扩）

Shadow DOM、自定义元素（`customElements`）、`Range` / `Selection`、SVG、
`<canvas>` / WebGL、MediaSource、表单校验与约束 API、CSSOM 写（`insertRule`）、
IndexedDB / WebSocket / Worker、`document.write`。

> 这十条是护栏。AI 铺量时最容易“顺手多实现”，每个改动都对照这行看一遍。

---

## 4. 语义约定（真正的坑都在这）

| 语义 | 必须这样 | 不这样会怎样 |
|---|---|---|
| `childNodes` 活集合 | 每次访问现查 C++，`length` 与 `item()` 实时 | React 会遍历到旧快照，节点错位 |
| `appendChild` 已有父节点 | **先自动摘除**再插入 | 出现“一个节点两个父”，树被写坏 |
| `insertBefore(node, null)` | 等价于 `appendChild` | 末尾插入失效 |
| `textContent` 读 | 递归拼 `el_text.m_text`，不含标签 | 读回带标签，逻辑判断全错 |
| `textContent` 写 | 清空子节点，建一个 `el_text` | React 更新文本时会叠字 |
| `innerHTML` 读 | 不支持，返回 `''`（或抛） | 少数库依赖它做快照 |
| 属性 vs property | `getAttribute('class')` 与 `.className` 两个口径，**不互相猜** | 路由/样式库判断错 |
| `value` / `checked` / `disabled` | 走 property，最终映射到 attribute | 受控组件输入失效 |
| `nodeName` | 元素大写（`DIV`），文本 `#text` | React 的 `isTextNode` 判断错 |
| `cloneNode(true)` | 递归重建（litehtml 无现成克隆） | 复制出空壳 |
| 事件 `dispatchEvent` | **同步**执行监听器 | React 的批处理拿不到事件 |
| `preventDefault` | 链接跳转等默认行为要能真被拦住 | 点一下链接就整页跳走 |

---

## 5. 事件模型

```
dispatchEvent(evt):
  1. 构造 JS 事件对象（type/target/currentTarget/bubbles/cancelable/timeStamp/nativeEvent）
  2. 捕获：root → target 路径上，capture=true 的监听器
  3. 目标：target 自身的监听器
  4. 冒泡：target → root 路径上，capture=false 的监听器
  5. 每个监听器执行前检查 stopPropagation / stopImmediatePropagation
```

- 监听器表放 **JS 侧**（`Map<pNode, Map<type, Array<{fn, capture}>>>`），不放 C++，省 FFI。
- 命中测试用 `document::get_over_element()`（已有），把 C++ 的节点指针换成对应 JS 包装对象。
- **必须支持冒泡到 root 容器**：React 17+ 只在 root 挂一个监听器，靠冒泡把事件交上去。
- 事件对象要带上 `composedPath()` 的 stub（返回 `[target, …, document]`），不少库会调它。

---

## 6. 时序与几何缓存

### 6.1 一帧的顺序（固定，不许改）

```
drain 微任务（Promise / queueMicrotask）
  → 若 dirty：render 一次（重排）
  → draw（脏矩形增量）
  → 提交
```

### 6.2 几何读数必须缓存

`getBoundingClientRect` / `offsetHeight` / `scrollHeight` 读的是**上一次排版结果**，
而 JS 期望“写完立刻读到新的”。做法：

```
读几何:
  if (doc.generation != cached_gen) { render(); cached_gen = doc.generation; 清缓存 }
  返回 cached[ptr] 或现算
```

复用 T7-D 的 `fun_doc_layout_generation`。**不做这层，虚拟列表每帧读几十次 `offsetHeight`，
就是几十次 × 6 ms。**

### 6.3 定时器

`setTimeout` 用最小堆按到期时间排；`requestAnimationFrame` 挂到下一帧的帧首；
`MessageChannel` 用两个立即执行的微任务近似（React 调度器只要求“异步且快”）。

---

## 7. C ABI 需要新增的声明

```c
// 几何（文档坐标）
int32_t fun_node_rect(void* doc, fun_node node, float out[4]);         // x,y,w,h
int32_t fun_node_scroll(void* doc, fun_node node, float out[4]);       // st,sl,sh,sw

// 计算样式（只回支持的属性，未支持返回 0 长度）
int32_t fun_node_style_get(void* doc, fun_node node, const char* prop, char* out, int32_t cap);

// 建节点
fun_node fun_node_create_element(void* doc, const char* tag);
fun_node fun_node_create_text(void* doc, const char* text);
void        fun_node_remove(void* doc, fun_node node);
fun_node fun_node_clone(void* doc, fun_node node, int32_t deep);
```

实现全部落在 `src/platform/litehtml_adapter.cpp`，`canvas.h` 只声明。

---

## 8. 框架专项

### React 18（主哨兵）

1. **value tracker**：React 会给 `input` / `textarea` / `select` 装自有属性 `value`，
   读的时候拿它算 diff。→ 包装对象必须允许 `Object.defineProperty`，且 `get` 时自有属性优先。
2. **调度器**：优先 `MessageChannel`，缺失则退化 `setTimeout(0)`。
   退化的后果不是跑不起来，而是**所有优先级压成一档**，表现为输入卡顿。必须给。
3. **单点事件委托**：只在 root 容器挂监听器，靠冒泡。第 5 节已覆盖，但要注意
   `event.target` 必须是**真正命中的那个节点**，不是容器。
4. **`dangerouslySetInnerHTML`**：走 `append_children_from_string`，一次 6 ms，接受。

### Vue 3.5（次哨兵）

1. `nextTick` 基于 Promise 微任务 → drain 顺序必须对。
2. 响应式靠 `Proxy`，不依赖我们的 DOM；但它会大量读写 `style` 与 `class`，第 2 节的对象模型要稳。
3. 模板编译产物会调 `insertBefore` 大量插节点 → `appendChild` 的“自动摘除”语义必须严格。

---

## 9. 验收（三级，逐级放行）

| 级 | 内容 | 通过标准 |
|---|---|---|
| **A 建树** | `createElement` / `createTextNode` / `appendChild` / `textContent` | 写死的 React App（`<div>Hello</div>`）在探针输出里出 “Hello” |
| **B 样式属性** | 属性 + `style` + `className` + `classList` | 同一 App 带颜色/字号/边框，GDI 粗绘图上能看出块与色 |
| **C 交互** | 事件 + `MessageChannel` + `performance.now` | `useState` 计数器点击 +1，页面上数字真的变 |

WPT 通过率每周记一行到 `docs/TODO.md`，不单独立文档。

---

## 10. 已知风险（先写在前面，出事不慌）

1. **`cloneNode` 要自己递归**：litehtml 没有克隆接口，得逐节点重建，属性与文本都要搬。
2. **库会调没实现的方法就崩**：`composedPath`、`getRootNode`、`attachShadow`（React 不调，但第三方库会）——统一给 stub，别让它在 try 外抛。
3. **`getComputedStyle` 只能回支持的属性**：用了 `transform` / `animation` 的库会拿到空串，可能降级或算错位置。
4. **6 ms 结构税**：一次 `innerHTML` 或大量 `appendChild` 都是 6 ms 级，必须在帧末合并，否则滚动会掉帧。
5. **CJK 文本的指令数**：网易那类页面 5.8 万字产出 1.9 万条 `draw_text`。
   JS 动态插入大量中文时，这个数字会直接压到绘制上，需要后续观察。

---

## 11. 已拍板（2026-12-19）

1. **不用 Proxy，用原生对象 + 原型 getter/setter。**
   React 的 value tracker 会把 `value` 用 `Object.defineProperty` 挂在**节点自身**上，
   自身属性天然遮住原型 getter，与浏览器行为一致；同时省掉 Proxy 每次 `get` 的转发开销。
   原型上实现：`nodeType / nodeName / parentNode / childNodes / firstChild / … / textContent`。
2. **`querySelectorAll` 支持到**：`tag`、`#id`、`.class`、`[attr]`、`[attr=value]`、后代空格组合。
   **不支持**伪类、`:not()`、兄弟组合 `+ ~`、属性运算符 `^= $= *=`。
3. **事件对象做单一对象塞字段**，不做 `UIEvent` / `MouseEvent` 继承链。
   提供 `composedPath()`、`preventDefault()`、`stopPropagation()`、`stopImmediatePropagation()` 四个方法作为 stub/实现。

---

## 12. C 级实测：真 React 18.2 跑通（2026-12-19）

C 级的验收口径从「点击 +1」下修为「**真 React 18.2 生产版能把一根静态列表挂进树并出字**」。
点击那半截要先有事件系统，属于 C2，单列。

### 素材与入口

- `react.js` 10,737 B / `react-dom.js` 131,882 B，均取自 unpkg 的 `react@18.2.0` / `react-dom@18.2.0`
  的 `umd/*.production.min.js`，放在 `E:/codes/fun/.zig-cache/react182/`（不进仓库）。
- `zig build t7e-react` → `test/probe_t7e_react.zig`。探针自己读两个 UMD 文件、装桥、求值、
  泵 `JS_ExecutePendingJob`、再 `render` + `draw`，最后查 `draw_text` 里有没有 `Count:`。

### 五个卡点（按踩到的顺序，全部已修）

| # | 报错 | 根因 | 修法 |
|---|---|---|---|
| 1 | `ReferenceError: self is not defined` | UMD 生产版直接引用 `self` | 预置 `g.self = g`（浏览器里 `self === window`）|
| 2 | `TypeError: cannot read property '_reactListening…' of undefined` | `listenToAllSupportedEvents` 里 `var b = 9 === a.nodeType ? a : a.ownerDocument;`，节点没有 `ownerDocument` 写作 `undefined`，`b[id]` 立刻炸 | `Node.prototype.ownerDocument` getter 返回 `document`；并给 `document` 补 `nodeType = 9` / `nodeName = '#document'` / `ownerDocument = null` |
| 3 | `TypeError: not a function`（栈在 `unstable_scheduleCallback`） | 没有 `MessageChannel`，scheduler 退回 `setTimeout`，而 `setTimeout` 也没有 | 预置脚本里用 Promise 微任务实现 `MessageChannel`（`port2.postMessage` → `port1.onmessage`），并给 `setTimeout` / `clearTimeout` / `requestAnimationFrame` 兜底 |
| 4 | `TypeError: invalid 'instanceof' right operand`（`getActiveElementDeep` 里 `b instanceof a.HTMLIFrameElement`） | 浏览器里 DOM 接口都是全局构造器，一个都没提供 | `Node` / `Element` / `HTMLElement` / 各 `HTML*Element` 指向 `Node`；**`HTMLIFrameElement` 必须是另一个空函数**，否则那个 `for` 循环退不出去 |
| 5 | `RangeError: Maximum call stack size exceeded`（`__cssName` 里的 `String.replace`） | **不是递归 bug**：QuickJS 的栈配额按 C 栈指针算（`stack_top - stack_size`），默认 `JS_DEFAULT_STACK_SIZE = 1MB`，在本宿主里只够 **14 层** JS 递归 | `JS_SetMaxStackSize(rt, 4MB)` + `probe.stack_size = 16MB`（线程栈必须大于配额）|

第 5 条是这次最有价值的发现：**默认配额下任何一层稍深的库都会假死成「Max call stack」**，
而且异常会先被 Promise 微任务吞掉（`MessageChannel` shim 里没 try/catch 时只能看到 `logs=0`、
树全空）。所以桥里的 `port` / `timer` 一律要 try/catch 记到 `g.__logs`，否则永远查不到原因。

放 4MB 后同一段里 `maxDepth` 从 14 涨到 65——**配额与可达层数严重非线性**（约 64KB/层），
说明这个指针算法在 MinGW 目标上并不精确。真实引擎里不能按「1MB ≈ 1 万层」估，
要靠实测标定；建议先给 8MB 配额 / 32MB 线程栈，再按 WPT 与 React 实际栈深回调。

### 结果

- `[react] ok` / `[react-dom] ok` / `[app] ok`，`pending jobs executed = 1`（一次 port 消息就把 render 推完）。
- 树：`<body><div><div style="color:#00AA00;font-size:24px;">Count: 0</div></div></body>`
  —— React 的 `createElement` / `appendChild` / `style` 逐属性写，全部落到我们的 DOM 与 litehtml 树上。
- 页高 44px；`draw_text` 3 条：`"Count:"` / `" "` / `"0"`（litehtml 中英混排按段切开，属正常）。
- 回归：`t7e-dom`（A 级）、`t7e-style`（B 级）同轮复跑仍 PASS。

### 还没做的（C 级剩下的）

- **事件系统**：C2 已完成，见 §13。
- **`value` tracker**：`Object.defineProperty(node, 'value', …)` 挂在节点自身这条路径未实测。
- **后代指针**：§13 里用 `__syncUp` 绕过了，真正 1:1 的指针要等 `create_element` 进 ABI。
- `document.documentElement` 与真实 `html` 节点还没接上（现在是空壳节点）。

---

## 13. C2 实测：事件系统跑通（2026-12-19）

验收：真 React 18.2 的 `<button onClick>` 点一下 → `useState` +1 → 页面上的字真的变成 `1`。
`zig build t7e-event`，探针 `test/probe_t7e_event.zig`。

### 13.1 命中测试：新增两个 ABI

| ABI | 实现 | 说明 |
|---|---|---|
| `fun_doc_hit_test(doc, x, y)` | `root_render()->get_element_by_point(x, y, x, y, x, y, nullptr)` | 文档坐标；**不碰 `m_over_element`、不设 cursor、不触发 `on_mouse_event`**，可以随便调 |
| `fun_node_element_child_at(doc, node, i)` | 遍历 `children()`，跳过 `is_text()` | 重写后按元素序位重贴指针用（文本段在 litehtml 里是 `el_text`，不占元素序位） |

两个坑：

1. `document::get_over_element()` **只是一个成员读取**（返回上次 hover 缓存的 `m_over_element`），
   不是命中测试函数。真要算必须走 `render_item::get_element_by_point`。
2. 调它得 `#include <litehtml/render_item.h>`——`litehtml.h` 里 `render_item` 只有前置声明，
   否则报 `member access into incomplete type`。

探针实测：纵向扫 0/4/8/…/56，返回 `0:#ptr… 8:#ptr… 52:#none`，命中点随内容位置变化，
页高 50px 之外正确返回 none。

### 13.2 事件派发：够 React 用就行

React 18 走**根委托**：只在容器上 `addEventListener('click', fn, true/false)` 两套，
然后按 `nativeEvent.target` 自己建合成事件。所以桥里要的不是完整 DOM 事件，只要四件事：

- 监听表：`addEventListener(type, fn, opts)`，`capture` 支持布尔与 `{capture:true}`；
- 派发顺序：捕获（document → target 的父）→ target（先捕获后冒泡）→ 冒泡（父 → document）；
- `target` / `currentTarget` / `eventPhase` / `bubbles` / `defaultPrevented` 字段正确；
- `stopPropagation` / `stopImmediatePropagation` / `preventDefault` / `persist` / `composedPath` 五个方法。

事件对象是**单一对象塞字段**（按 §11 的拍板），`Event` / `MouseEvent` / `UIEvent` / `CustomEvent`
全部指向同一个构造器。监听器里抛的异常一律 `catch` 进 `g.__logs`——不 catch 会顺着派发链把整帧打断。

### 13.3 最硬的一关：React 先建子树、最后挂根

实测 `__ops` 记录（调试期临时插桩，已删）：

```
append<DIV>to<BODY>  textContent<BUTTON>=inc  textContent<SPAN>=Count: 0
append<BUTTON>to<DIV>  append<SPAN>to<DIV>  textContent<DIV>=
append<DIV>to<DIV>          <-- 根 div 最后才进树
textContent<SPAN>=Count: 1
```

也就是**子节点全是在父节点还没有指针的时候挂上去的**，`span.__p`/`button.__p` 一律是 0。
之前 A/B 级能过，是因为手写用例都是「先挂父、再填子」；React 正好相反。

修法（`__syncUp` + 重连）：

1. 任何结构/属性/文本改动先走 `__syncUp()`：自己没指针就沿 `parentNode` 找到**最近的有指针的祖先**；
2. `__rewrite()`：先 `forgetTree()` 把子树里所有旧指针从 `__byPtr` 摘掉（否则留着悬空指针），
   再 `__zf_replace(ancestor.__p, ancestor.__innerHTML())`；
3. `relinkChildren()`：用 `__zf_child_at` 按元素序位把新指针贴回每个 `nodeType === 1` 的子节点，递归下去。

代价：一次文本更新 = 最近祖先的整段重写（6 ms 级固定税，和 B 级结论一致）。
要降到「只改一个节点」，只有 `create_element` 进 ABI、让 JS 树与 litehtml 树 1:1 对应一条路。

### 13.4 一个和预判相反的事实

我们原以为 React 更新文本走 `textInstance.nodeValue = newText`，实测**不是**：
`__ops` 里只有 `textContent<SPAN>=Count: 1`，`nodeValue` 的计数器一次都没进。
所以 C2 真正依赖的是 `textContent` setter，`nodeValue` / `data` 只是补上以防别的库用
（两者都已实现，走同一条 `__syncUp`）。

### 13.5 结果

- `[click] BUTTON`，`pending jobs executed = 1`（一次 port 消息推完 setState 与重渲染）
- `document.body.textContent` = `incCount: 1`
- 页高 50px，`draw_text` 4 条：`"inc"` / `"Count:"` / `" "` / **`"1"`**
- 回归：`t7e-dom`（A）、`t7e-style`（B）、`t7e-react`（C）同轮全 PASS

### 13.6 已知边界

- **命中指针 ≠ JS 节点**：`get_element_by_point` 返回的可能是 `el_text` 或没登记进 `__byPtr` 的元素，
  探针做了一次「按 tag 找节点再派发」的替代路径。要真正「点哪儿打哪儿」，
  需要把命中结果沿 `parent()` 往上找到第一个已登记节点，这一步还没写。→ **C3 已补，见 §14**
- `document` / `window` 上的监听只在本对象上生效，没有把 body 的冒泡链接到 window。
- 事件对象的 `timestamp` 用 `Date.now()`，没有 `performance.now()` 的单调性。

---

## 14. C3 实测：点哪儿打哪儿（2026-12-19）

验收：按节点**真实矩形中心**（坐标从 `placement` 读出，不是写死的）点击，
计数器真的 +1；点空白处不触发；第二次点击同样有效。
`zig build t7e-hit`，探针 `test/probe_t7e_hit.zig`。

### 14.1 新增

| 东西 | 用途 |
|---|---|
| `fun_node_parent(doc, node)` | 命中点落在文本段/未登记元素上时，JS 侧沿真实 parent 往上找 |
| `__zf_now()` | 原生微秒时钟（QPC）。JS 内直接量「派发本身」，不把 JS 解析时间算进去 |
| `__fun_hit_node(x,y)` | 命中 → 沿 `__zf_parent` 往上，直到撞进 `__byPtr`；把跳数记在 `node.__hops` |
| `__fun_click_at(x,y)` | 在解析出的真实节点上派发 click（`bubbles` + `clientX/Y`），返回 `TAG@x,y(hops=N)` |
| `__fun_place(tag 或 node)` | 读 `__zf_placement`，返回 `"x,y,w,h"`，探针据此算中心点 |
| `__stats` | `replace / replaced / maxNodes / maxTag / syncUp` 五个计数，用来证伪「小改动把整棵树重建了」 |

### 14.2 验证结果

```
[place-button] 17,13,24,24        -> 中心点 29,25
[click1] BUTTON@29,25(hops=0)     -> [text1] incCount: 1
[click-empty] (700,560) -> #none  -> [text2] incCount: 1   (没触发)
[click2] BUTTON@29,25(hops=0)     -> [text3] incCount: 2
draw_text: "inc" / "Count:" / " " / "2"   page height = 50
```

- 命中直接落回已登记元素时 `hops=0`；落在文本段上会先走 `__zf_parent` 再命中（本次没遇到，代码路径在）。
- **纯 inline 元素量不到矩形**：`span` 有有效指针（`p=2304766624528`），但 `fun_node_placement`
  返回 0——inline 盒子的位置不在 `element::get_placement()` 里。命中测试不受影响（它走 render_item）。
  将来要量 inline 的框，得从 `render_item` 的 box 取，或退而用父元素矩形。

### 14.3 关键结论：稳态更新是「局部重写」，6ms 的税只在第一笔

`appendChild` 拿到指针后**立刻 `relinkChildren`**，把片段带来的整棵子树指针贴下去。
于是 React「先建子树、最后挂根」的那一次性缺口被补上了：

```
[stats] replace=3 replacedNodes=3 maxNodes=1(DIV) syncUp=3     // 两次点击
```

每次文本更新只重写 **1 个叶子节点**，不是整个 body。C2 里记的「一次文本更新 = 最近祖先整段重写（6ms 级）」
只在「父节点当时确实还没有指针」的第一笔成立；指针贴齐之后不再发生。

### 14.4 耗时（800×600，2 元素 App，debug 构建）

| 阶段 | 第一次点击 | 第二次点击 |
|---|---|---|
| dispatch（命中 + React 同步渲染 + 局部重写） | 1873 µs | 1396 µs |
| pending jobs（React 调度器续跑） | 2621 µs | 2425 µs |
| `fun_doc_render` | 365 µs | 367 µs |
| 合计 | ≈4.9 ms | ≈4.2 ms |

是 debug 构建、微型 DOM。**这个数不能外推到真实页面**：节点上千、祖先链更深时要重测，
而且真正的瓶颈目前看是 jobs（React 自己的 commit），不是我们的重写。

### 14.5 踩到的坑：`JS_Eval` 的源码必须 NUL 结尾

运行时拼出来的 JS（如 `__fun_click_at(29, 25)`）会让 quickjs-ng 在末尾报
`SyntaxError: invalid UTF-8 sequence`，报的列号正好是 `len + 1`。
字面量源码天然带 NUL，所以这个问题一直没暴露。所有 eval 现在都先拷进 NUL 结尾的缓冲区再交出去。




## 15. 焦点语义：普通移动丢焦点，`moveBefore` 原子移动保焦点（2026-12-21 实测）

这条是 WPT `fire-focusin-focusout.html` 与 `focus-preserve.html` 一起逼出来的，写清楚免得再绕。

| 操作 | 焦点 | 是否发 blur/focusout |
|---|---|---|
| `button.focus()`，已聚焦 | 不变 | **不发**（规范：`focus()` 对当前 activeElement 是 no-op） |
| `newParent.moveBefore(button, null)`（原子移动） | **保持** | **不发**（这正是「Don't fire focusin/out when reparenting」那 5 条的考点） |
| `oldParent.append(button)`（普通移动 = 先摘后插） | **丢失 → body** | 发 blur + focusout |
| 移除含焦点的子树 | 丢失 → body | 发 blur + focusout |

实现要点（`bridge.zig`）：

1. **不能在 `removeChild` 里立刻发事件**——`appendChild` 移动元素内部也是「先 `p.removeChild(n)` 再插」，立刻发会让原子移动的用例挂掉。
2. 摘节点时只记「被摘走的是哪个焦点元素」：`d.__focusLost = activeEl`（且 `activeEl` 必须在这棵被摘的子树里），置 `d.__focusDirty`。
3. 结算 `__focusFixup(d)` 的条件**不是「元素此刻是否还在文档里」**——`append` 搬回后元素又连上了，用连通性判据会判成「没丢焦点」，于是下一次 `focus()` 命中 `prev === this` 直接 return，一条事件都不发（探针实测：`step4(focus 再来一次)=` 空）。
4. 结算时机：**每一帧的 rAF 回调结束时**（垫片里统一调 `__focusFixup`），外加 `focus()` 入口。只在 harness 的 `waitFor*` 里结算不够——用例常用裸 `requestAnimationFrame` 等两帧，实测漏掉这类断言（`fire-focusin-focusout` 1 vs 2）。

探针（不入库，`C:\Windows\TEMP\`）：

- `probe_focusin.html`：`focus()` + `moveBefore` 各产生哪些事件（修前 `focusin@button,focusin@button`，修后单条）。
- `probe_focusseq.html`：`focus → moveBefore → append 搬回 → 再 focus` 四步的事件串，用来区分上面表格的四种情况。

## 16 焦点修复（渲染更新时结算）、`inert`/`hidden` 反射、文本选区

### 16-1 判定：什么时候必须把焦点挪走

`moveBefore` 是**原子移动**，焦点保持；但「移动之后这一帧里元素变得不可聚焦」要按渲染更新修：

| 移动方向 | 同步 | 一帧后 |
|---|---|---|
| 普通父级之间移动 | 焦点保持 | 焦点保持 |
| 移进 `inert` 子树 | 焦点保持（同步还是要保持） | **修到 `body`**，且发 `blur` + `focusout` |
| 移进 `hidden`（或样式 `display:none`）子树 | 焦点保持 | 修到 `body` |
| 移进「靠样式变 inert」的子树 | 焦点保持 | 需 `:has()` + 计算样式 |

判据落在 `__focusBlocked(el)`：自身或祖先带 `inert`、带 `hidden`、内联样式 `display:none` / `visibility:hidden|collapse`、或 `disabled` 的表单控件。

### 16-2 `inert` / `hidden` 是**反射属性**，不是纯属性

用例写 `destinationParent.inert = true`（IDL 赋值），不是 `setAttribute`。只查 `_attrs` 会漏——`focus-preserve` 的三条焦点修复全卡在这（探针实测 `inertAttr=null hasAttr=false`）。所以 `Node.prototype.inert` / `.hidden` 都做成 getter/setter 读写属性节点。

### 16-3 文本选区只做「记住并回读」

`setSelectionRange(start, end, dir)` / `selectionStart` / `selectionEnd` / `selectionDirection` / `select()`：存在元素自己的 `__sel` 上，读写都按 `value.length` 夹紧，值变短自动收。**不接管 litehtml 的编辑状态**——用例断言的是「`moveBefore` 之后选区还在不在」，不是「光标画在哪」。