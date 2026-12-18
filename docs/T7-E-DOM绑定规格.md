# T7-E　DOM 绑定规格（实现依据）

日期：2026-12-19
状态：待评审（评审通过后按第 9 节的 A/B/C 三级开工）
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

复用 T7-D 的 `zigfly_doc_layout_generation`。**不做这层，虚拟列表每帧读几十次 `offsetHeight`，
就是几十次 × 6 ms。**

### 6.3 定时器

`setTimeout` 用最小堆按到期时间排；`requestAnimationFrame` 挂到下一帧的帧首；
`MessageChannel` 用两个立即执行的微任务近似（React 调度器只要求“异步且快”）。

---

## 7. C ABI 需要新增的声明

```c
// 几何（文档坐标）
int32_t zigfly_node_rect(void* doc, zigfly_node node, float out[4]);         // x,y,w,h
int32_t zigfly_node_scroll(void* doc, zigfly_node node, float out[4]);       // st,sl,sh,sw

// 计算样式（只回支持的属性，未支持返回 0 长度）
int32_t zigfly_node_style_get(void* doc, zigfly_node node, const char* prop, char* out, int32_t cap);

// 建节点
zigfly_node zigfly_node_create_element(void* doc, const char* tag);
zigfly_node zigfly_node_create_text(void* doc, const char* text);
void        zigfly_node_remove(void* doc, zigfly_node node);
zigfly_node zigfly_node_clone(void* doc, zigfly_node node, int32_t deep);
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
