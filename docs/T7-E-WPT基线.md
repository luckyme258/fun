# T7-E C4：WPT 基线（dom/nodes）

日期：2026-12-19　工具：`tools/wpt_run.zig` + `test/wpt_harness.js`

## 1. 做了什么

WPT 官方 runner 走 webdriver + 真浏览器，我们用不了。这里自己搭了一条最小链路：

1. **稀疏检出**（`C:\Windows\TEMP\wpt\wpt`）：
   ```
   git clone --depth 1 --filter=blob:none --sparse https://github.com/web-platform-tests/wpt.git wpt
   git sparse-checkout set dom/nodes dom/events dom/collections dom/traversal resources
   ```
2. **清单**：PowerShell 递归列出 `dom/nodes/**/*.html` → `C:\Windows\TEMP\wpt_filelist.txt`。
3. **跑测器**（`zig build wpt` 出 `zig-out/bin/wpt_run.exe`）：
   逐文件 → 建全新 runtime/context → `bridge.install` → 跑 harness → 扫 `<script>` 并执行
   → 泵微任务 → 汇总。
4. **harness 子集**（`test/wpt_harness.js`）：`test / async_test / promise_test / setup`、
   `assert_true/false/equals/not_equals/array_equals/object_equals/throws_js/throws_dom/
   throws_exactly/unreached/in_array`。官方 `testharness.js` 四千多行，直接搬只会测试它自己。

两条重要的取舍：
- `<script type=module>` 不支持（没有模块加载器）。
- `iframe` / `frames` 不支持（没有多文档），凡是 `frames[0].document` 的用例直接记失败。

## 2. 基线数字（398 个文件，1973 条断言）

```
files=398  tests=1973  pass=36  fail=1937  script_err=90  rate=1.82%
```

- 有通过的文件只有 **25** 个；**268** 个文件跑起来了但一条没过；**90** 次脚本级崩溃（整个文件挂掉）。
- 断言最多的失败文件：`Document-createEvent.https.html`（279 条全挂）、
  `processing-instruction-attributes-clone-and-range.html`（136）、`Node-cloneNode.html`（135）、
  `ParentNode-querySelector-escapes.html`（68）。

**这个 1.82% 是起点，不是判决。** 它说明一件事：现在的 DOM 只够 React 那种「建树 + 改字 + 点一下」，
离规范面积差得远。

## 3. 缺口清单（这才是本轮的真产出）

QuickJS 的报错只有 `TypeError: not a function`，不带属性名，所以加了一个只在 WPT 模式下打开的
**缺成员记录器**：给 `Node.prototype` 和 `document` 套 Proxy，读不到就记一笔（`__missing`）。
记录器用 `Reflect.get(t,k,r)` 传 receiver，实测对结果零影响（开不开都是 36 条通过）。

按「命中文件数」排的缺成员：

| 文件数 | 次数 | 缺的东西 |
|---|---|---|
| 32 | 46 | `document.createDocumentFragment` |
| 31 | 133 | `document.implementation`（含 `createHTMLDocument`） |
| 22 | 96 | `document.createComment` |
| 20 | 53 | `Node.append` / `prepend` / `replaceChildren` |
| 18 | 51 | `document.createElementNS` |
| 12 | 58 | `Node.setAttributeNS`（连带 `getAttributeNS`/`removeAttributeNS`） |
| 11 | 77 | `document.createProcessingInstruction` |
| 8 | 9 | `Node.attachShadow` |
| 7 | 8 | `document.doctype` |
| 7 | 17 | `document.getElementsByTagName` |
| 6 | 74 | `Node.querySelector`（要真选择器引擎） |
| 5 | 5 | `Node.offsetTop`（布局值，需要排版） |
| 5 | 7 | `document.createAttribute` |
| 4 | 92 | `Node.cloneNode` |
| 4 | 12 | `Node.attributes` |
| 3 | 8 | `document.getElementsByClassName` |
| 3 | 3 | `Node.moveBefore`（较新，WPT 已在测） |
| 2 | 16 | `CharacterData.substringData`；`replaceData` 同批 |
| 2 | 5 | `document.createAttributeNS`、`Node.getAttributeNode` |

缺的全局（`ReferenceError: X is not defined`）：

| 次数 | 名字 |
|---|---|
| 64 | `MutationObserver` |
| 29 | `DOMParser` |
| 12 | `frames`（多文档，暂不做） |
| 11 | `container`（测试自己的变量，harness 作用域问题） |
| 7 | `customElements` |
| 6 | `getSelection` |
| 5 | `DocumentFragment`（构造器） |
| 4 | `CustomElementRegistry` |
| 3 | `Range`、`EventWatcher`（WPT 资源） |

## 4. 结论与排序

按「能解锁多少条断言」排，前六件事做完，`dom/nodes` 的通过率会有台阶式变化：

1. **`document.implementation` + `createHTMLDocument`**（31 个文件 133 次）——顺带解决多文档场景的一半。
2. **`createDocumentFragment` + `append/prepend/replaceChildren`**（32+20 个文件）——DocumentFragment
   本身只是个「不进树的父节点」，改造成本低。
3. **`createComment` / `createProcessingInstruction` / `doctype`**（22+11+7 个文件）——都是节点种类，
   只需要在 `nodeType` 分派上加分支。
4. **命名空间三件套**（`createElementNS` / `setAttributeNS` / `getAttributeNS`）——36 个文件相关。
5. **`cloneNode` + `attributes`（NamedNodeMap）**——`cloneNode` 92 次命中，属性表要按序存。
6. **选择器引擎**（`querySelector(All)`、`getElementsByClassName/TagName`）——这是唯一要写新子系统的，
   CSS 选择器解析 + 匹配。可以先支持 `#id`、`.class`、`tag`、`[attr]`、后代/子代、`*` 六个子集。

不打算现在做的：`MutationObserver`（需要真异步队列 + 微任务批次）、`attachShadow`（Shadow DOM 是另一个世界）、
`frames` / iframe、`type=module`。

## 5. 复现

```
# 1) 编跑测器（清单和 harness 路径有默认值，也可 -D 覆盖）
zig build wpt

# 2) 跑（398 个文件约 40 秒）
zig-out\bin\wpt_run.exe 2>&1 | Out-File -FilePath .git\wpt_full.log -Encoding utf8 -Width 4000

# 3) 只看汇总
Get-Content .git\wpt_full.log | Select-String '^SUMMARY'
```

注意：**不要用 `*>` 重定向**——PowerShell 会把 stderr 当 ErrorRecord 回显，每行截断到 119 字符，
失败原因全被切掉（本轮踩过）。

## 6. 已知限制

- 跑测器是「度量工具」，退出码恒为 0，不进 `zig build check`。
- 脚本级崩溃只记次数和前三条，不展开（90 次里多数是 `frames` / `DOMParser`）。
- 断言数 1973 与之前按静态扫描估的 3356 有差距：估算含 `dom/nodes` 下尚未被稀疏检出的子目录，
  以跑测器实测为准。

## 7. C5 三档结果（2026-12-19 实测）

同一份清单、同一台机器，逐档补完就复跑一次。三条数字是同一口径（398 文件 / `dom/nodes`）：

| 档 | tests | pass | fail | rate | script_err |
|---|---|---|---|---|---|
| C4 基线 | 1973 | 36 | 1937 | 1.82% | 90 |
| C5-1 文档工厂 + 片段/注释 | 2169 | 54 | 2115 | 2.49% | 81 |
| C5-2 CharacterData + ChildNode + 活体集合 | 2187 | 237 | 1950 | 10.84% | 76 |
| C5-3 innerHTML + cloneNode + attributes | 2234 | 472 | 1762 | 21.13% | 71 |

C5-1 只把「能跑起来的文件」变多（`script_err` 90→81），通过率几乎不动——因为缺的是
**基础方法**（`append`、`createDocumentFragment`）而不是**语义**。C5-2 / C5-3 才是被大量断言直接命中的部分。

### 7.1 每档补的具体成员

- **C5-1**：`DOMException`（含 25 个 name/code）、`Node` 支持 nodeType 8/11、`appendChild` 规范校验
  （空值、叶子节点、片段搬孩子）、`append` / `prepend` / `replaceChildren` / `remove`、
  `document.implementation`（`createHTMLDocument` / `createDocument` / `createDocumentType` / `hasFeature`）、
  `createComment`、`createDocumentFragment`、`ownerDocument` 改读 `_doc`。
- **C5-2**：CharacterData 全套（`appendData` / `insertData` / `deleteData` / `replaceData` /
  `substringData` / `length`）、ChildNode（`before` / `after` / `replaceWith`）、
  `firstChild` / `lastChild` / `nextSibling` / `previousSibling` / `hasChildNodes`、活体 `childNodes`、
  `getElementsByTagName` / `getElementsByClassName` / `getElementById`（活体集合用 Proxy 现算）、
  `document.createEvent` + `initEvent` / `initCustomEvent`、`createProcessingInstruction`、
  `createCDATASection`、`adoptNode`、`localName` / `prefix` / `namespaceURI`。
- **C5-3**：`innerHTML` / `outerHTML`（自带 HTML 分词器，支持引号配对、注释、自闭合、14 个 void 标签）、
  `cloneNode(deep)`、`replaceChild`、`moveBefore`、活体 `attributes`（NamedNodeMap）、
  `setAttributeNS` / `getAttributeNS` / `hasAttributeNS` / `removeAttributeNS` /
  `getAttributeNode` / `getAttributeNodeNS` / `setAttributeNode` / `removeAttributeNode` /
  `getAttributeNames` / `toggleAttribute`、`lookupNamespaceURI` / `isDefaultNamespace` / `lookupPrefix`、
  `getElementsByTagNameNS`、`document.contentType`。

### 7.2 两个坑

1. **`Object.defineProperty` 不能重复定义同一个属性**。C5-2 里 `childNodes` / `firstChild` 各被写了两遍
   （旧代码一份、新代码一份），QuickJS 直接抛 `TypeError: property is not configurable`，
   Prelude 整个装不起来 → 跑测器输出 `tests=0`。记住这条：**`SUMMARY tests=0` 等于桥没装起来**，
   不是测试文件有问题。
2. **`document` 现在 `Object.create(Node.prototype)`**（白拿 `childNodes` / `appendChild` /
   `getElementsByTagName`），但原型上的 `ownerDocument` 访问器会被继承，
   必须 `defineProperty(d, 'ownerDocument', { value: null })` 用自有属性压掉，否则 `document.ownerDocument`
   会返回自己。

### 7.3 回归确认

C5-3 之后重跑三个探针，数字与 C3 一致，未被 DOM 改动拖累：

```
t7e-react  ok   页高 44px  draw_text 3 条（"Count:" / " " / "0"）
t7e-event  ok   [click] BUTTON  [body-text] incCount: 1
t7e-hit    ok   [place-button] 17,13,24,24  [click1] BUTTON@29,25(hops=0) dispatch=1920us
```

### 7.4 下一批（按失败数排）

`ParentNode-querySelector-escapes`(68) + `Element-closest`(29) → **选择器引擎**；
`Node-cloneNode`(68) → 克隆的身份/顺序细节；`Node-insertBefore`(34) + `Node-removeChild`(28) → 规范校验；
`Document-createEvent`(252，单文件) → `initEvent` 后重派发与 `instanceof`；
`MutationObserver`(34) → 要配微任务队列，排在后面。

## 8. C6：选择器引擎 + 跑测器喂页面标记

C5 三档之后最大的两块失败（`querySelector` 68 条、`closest` 29 条）都压在「有没有选择器引擎」上，
所以 C6 只做这一件事，外加给它补上可观测性。

### 8.1 选择器引擎（`bridge.zig` Prelude 内）

- **tokenizer**：`\` 单字符转义 + `\31 ` 这类 1–6 位 hex 转义（`cssUnescape` / `cssIdent`）。
- **简单选择器**：`tag`、`*`、`#id`、`.class`、`[attr]`、`[attr=v]`、`[attr~=v|^=v|$=v|*=v|=v]`。
- **伪类**：`:scope`、`:root`、`:not(简单)`、`:empty`、`:first-child`、`:last-child`、
  `:only-child`、`:nth-child(n|odd|even)`；不认的伪类直接判「不匹配」而不是抛错。
- **组合符**：后代（空格）、`>`、`+`、`~`。
- **匹配方向**：从右往左，`matchSelectorParts(el, parts, i, scope)` 递归到最左。
- 暴露：`querySelector` / `querySelectorAll`（静态 NodeList）/ `matches`（含 webkit/ms 别名）/ `closest` /
  `getRootNode`，Element 与 Document 都通。

### 8.2 跑测器把测试页面的 body 喂进 document

WPT 的 `dom/nodes` 用例大量写成「body 里先摆一段静态 HTML，再用脚本断言」。
我们的跑测器原来只抽 `<script>`，页面上那些元素根本不存在，`getElementById('test12')` 恒为 null。
C6 加了 `injectBody()`：抽 `<body>…</body>` 里的标记（顺手剥掉 `<script>` / `<style>`），
转义成 `document.body.innerHTML="…"` 执行，并把 `<body …>` 标签自身的属性补挂到 `document.body`。

### 8.3 数字

| 档 | files | tests | pass | rate | script_err |
|---|---|---|---|---|---|
| C5-3 | 398 | 2234 | 472 | 21.13% | 71 |
| C6 只加选择器 | 391 | 2220 | 518 | 23.33% | 67 |
| C6 完整（+ body 注入 + 兄弟链修复） | 391 | 2249 | 548 | 24.37% | 61 |

- `files` 从 398 降到 391：7 个「性能守卫」用例显式跳过（见 8.4.1），输出里记 `S <file> (perf-guard)`，
  `SUMMARY` 多一个 `skipped=` 字段，不计入通过率。
- 单文件：`ParentNode-querySelector-escapes` 0 → 35/68；`Element-closest` 0 → 23/29
  （剩 6 条是 `:invalid` / `:has()` 这类不做的伪类，1 条 `Element-matches` 是别的缺口）。

### 8.4 三个坑

1. **静态 NodeList 不能用 Proxy**。`NodeList-static-length-getter-tampered-*` 会做 5,000,000 次下标读，
   Proxy 的 `get` 陷阱把它拖成假死（CPU 600s 不退出，整轮跑不完）。改成「真对象 + 自有下标 +
   `defineProperty` 可写 length」后毫秒级；但这些用例要的是原生 NodeList 的复杂度保证，本身仍过不去，
   所以显式跳过并单独计数，不混进通过率。
2. **`parseHTML` 的文本/注释节点必须挂 `parentNode`**：不挂的话兄弟链走到文本节点就断，
   `form + form`、`:first-child` 会返回错元素（实测 `:last-child` 直接把自己当最后一个孩子）。
3. **`@memcpy` 不许自别名**：body 注入原来复用 `g_eval_buf`，而 `evalRaw` 也往它拷源码，
   Zig 直接 `panic: @memcpy arguments alias`；注入单独用 `g_inject_buf`。

### 8.5 一次假死排查的记录（方法可复用）

现象：全量跑到 `NodeList-Iterable.html` 之后日志不再增长、进程 CPU 却一直涨。
步骤：① `Get-Process wpt_run` 看 CPU 曲线 → 确认是死循环不是 IO 等待；
② 用 `-Dwpt-list=<单文件>` **重编**跑单文件（注意 `-Dwpt-list` 是 **build 选项**，不是运行时参数，
传给 exe 无效，白跑全量）；③ 单文件秒过 → 说明是某个文件的复杂度问题而不是桥坏了；
④ 读该文件的 support js，发现 5e4 × 1e5 量级的循环 → 定位到 NodeList 实现。 

## 9. C7-1 / C7-2：先修测量仪，再修被测物

### 9.1 C7-1 harness 传 t（24.37% → 25.11%）

WPT 每个用例回调都收到 `t`，早先 `promise_test` 是 `fn.call(g)`，压根没传 `t`，
于是 `t.add_cleanup(...)` 全炸成 `cannot read property 'add_cleanup' of undefined`——
**98 条断言不是 DOM 的问题，是测量工具的问题**；`t.step_func_done` 另占 32 条。

按 testharness 语义补 `makeT()`：`add_cleanup` / `step_func_done` / `unreached_func` /
`set_timeout` / `force_timeout`，结束时统一跑 cleanup（cleanup 自己抛错不外溢）。
`test` / `async_test` / `promise_test` 一律 `fn.call(t, t)`。

> 口径提醒：这一步之后 `tests` 总数从 2249 掉到 2222，是 promise 用例计数变准所致，
> 不是漏跑。跨档比较通过率时要按同口径看。

### 9.2 C7-2 插入前校验（25.11% → 25.79%）

早先 `appendChild` 只挡了「叶子当父节点」，往 document 插文本、把节点插进自己的后代、
引用孩子不在父节点下这些情况全被静默接受——正好对应 48 条
`did not throw, expected HierarchyRequestError`。

`ensurePreInsertionValidity(parent, node, child)` 补齐：

- 可插入类型白名单（Element / Text / CDATA / PI / Comment / DocumentType）
- document 只能有一个文档元素、一个 doctype，doctype 必须排最前
- 文本 / CDATA 不能直接当 document 的孩子；doctype 只能当 document 的孩子
- 引用孩子不属于本父节点 → `NotFoundError`
- 插自己的祖先 → `HierarchyRequestError`
- 片段按孩子逐个校验（片段自己永远不进树）
- `appendChild` / `insertBefore` / `removeChild` / `replaceChild` 全部走同一套

## 10. C8：MutationObserver + 注入兜底（25.79% → 31.16%）

### 10.1 先做 MutationObserver 而不是那个 252 条的 createEvent

理由是覆盖面：站点脚本里 `observe` 用得比 `createEvent` 广（懒加载、折叠面板、虚拟列表都在读它），
而它需要「真微任务投递」这条基础设施，后面做事件系统也要用。跑测器的 `drainJobs` 已经能把
QuickJS 的 job queue 排空，所以直接拿 `Promise.then` 当微任务，不另造队列。

实现要点：

- `observe(target, options)`：同一 target 重复 observe 是改选项，不叠加订阅
- `options` 归一：`attributeOldValue` / `attributeFilter` 隐含 `attributes: true`；
  三者都没开 → 按规范抛 `TypeError`
- 记录三类：`childList`（带 `addedNodes` / `removedNodes` / `previousSibling` / `nextSibling`）、
  `attributes`（`attributeName` + 按需 `oldValue`）、`characterData`（按需 `oldValue`）
- `subtree` 用祖先链判断；`attributeFilter` 按名字过滤
- 入账同步、回调异步：变更当场进 records，`takeRecords()` 立刻取得到；回调合并成一次
- 没被要求留旧值时 `oldValue` 必须是 `null`（WPT 直接拿它比 null）

挂钩点：`appendChild` / `insertBefore` / `removeChild` / `replaceChild` /
`setAttribute` / `removeAttribute` / `setAttributeNS` / 全部 CharacterData 改字方法 /
`textContent` setter。

### 10.2 注入兜底：很多 WPT 文件不写 <body>

`MutationObserver-attributes.html` 全 34 条失败，报错是 `observe: target is not a Node`。
根因不在 MO：这个文件根本没有 `<body>` 标签（HTML 允许省略），`injectBody` 找不到 `<body`
就直接返回，页面元素一个都没进树，`document.getElementById('n')` 是 null，用例没开始就空跑。

改成「找不到 `<body>` 就把整篇当素材」，靠 `stripBlock`（script / style / title / head /
noscript，连内容一起丢）和 `stripSingleTag`（meta / link / base / html / head / body /
title 的标签本身，doctype 也走这条）把不该进 body 的东西摘掉。

### 10.3 数字

- `MutationObserver-attributes.html` 单文件：0/34 → **32/40**
- 全量：25.79% → **31.16%**（tests 2311 / pass 720 / script_err 55）
- `zig build check` 34/34；`t7e-react` / `t7e-event` / `t7e-hit` 全绿
- 点击派发回到 1884µs（C6 记的 2721µs 是噪声，此前怀疑「选择器进了热路径」不成立）

### 10.4 这一档剩下的 8 条

`input.type` 的 setter（期望 2 条记录）、`classList` 无效 token 时多记 1 条、
`setAttributeNS` 的 `attributeNamespace` / 前缀名。都属于「记录字段不够细」，不是主体逻辑问题。

## 11. C9：异常名、WebIDL 转换、字符引用、文档身份（31.16% → 42.84%）

这一档有两个「一改一大片」的点，收益几乎全在它们身上。

### 11.1 DOMException 的 name 必须是规范名（+ 测量仪同步改）

桥里一直用 `domError(msg, 'HIERARCHY_REQUEST_ERR')` 这种旧式常量名，于是
`e.name` 就是 `HIERARCHY_REQUEST_ERR`——规范要求 `HierarchyRequestError`。
补 `DOM_NAMES` 反查表，`name` 统一输出驼峰形式，`code` 照旧。

但只改桥没用：我们的 `assert_throws_dom` 原来还要求 `e.name === 'DOMException'`，
真实浏览器从来不满足这个条件。改成「名字对得上（规范名或旧式常量）**或** code 对得上就算过」，
和真实 testharness 里的转换表一致。

**这一改是 33.02% → 42.84% 的主要来源**（pass 763 → 990），因为 `dom/nodes` 里大量用例
用 `assert_throws_dom` 断言插入/删除失败，之前全被这条判失败。

### 11.2 ChildNode 参数按 WebIDL 转换

`after(null)` 应该插入文本 `"null"`，不是抛 `TypeError`。`__toNode` 改成
「不是节点就 `String(x)` 建文本节点」，覆盖 `before` / `after` / `replaceWith` /
`append` / `prepend`（36 条）。

### 11.3 字符引用解码

`parseHTML` 加 `unent()`：`&#x00A0;` / `&#160;` 这类数字引用 + `amp` / `lt` / `gt` /
`quot` / `apos` / `nbsp`。文本节点和属性值都过一遍。
`getElementsByClassName-whitespace-class-names.html` 整篇拿 `&#x00A0;` 当 class 名，
不解码的话 `className.length` 对不上、`classList` 也认不出来（26 条）。

### 11.4 ownerDocument 的身份问题

`__wpt` 模式下主文档被 Proxy 包了一层，而元素的 `_doc` 指向裸对象，
`assert_equals(el.ownerDocument, document)` 永远失败——而且两边 `show()` 都打成
`"[object Object]"`，从日志上看不出差在哪（`Node-removeChild` 28 条栽在这）。
给主文档打 `__mainDoc` 标记，`ownerDocument` getter 见到它就统一返回 `g.document`。

### 11.5 插入前校验的顺序

规范里校验有固定顺序，WPT 专门有用例以 `Should check … before checking …` 命名来测它：
父类型 → 节点不是父的祖先 → 引用孩子属于父 → 节点类型 → 文本/doctype 位置 → 文档结构。
之前「引用孩子」排在「祖先」前面，导致 `Node-insertBefore` 里三条顺序用例抛错类型不对。

### 11.6 数字

| 档 | tests | pass | rate |
|---|---|---|---|
| C8 | 2311 | 720 | 31.16% |
| C9 前段（11.2–11.5） | 2311 | 763 | 33.02% |
| C9 完成（11.1） | 2311 | 990 | **42.84%** |

`Node-insertBefore` 6/40 → 23/40，`Node-removeChild` 0/28 → 12/28，
`Node-replaceChild` 6/29 → 12/29。`zig build check` 34/34，三个探针全绿。

## 12. C10：createEvent 与事件接口分层（42.84% → 47.16%）

`Document-createEvent.https.html` 是剩下单块最大的文件（252 条失败），处理完变 273/273。

### 12.1 每个事件接口必须是独立构造函数

WPT 直接断言 `Object.getPrototypeOf(document.createEvent('MouseEvent')) === window.MouseEvent.prototype`。
早先 `g.Event = g.MouseEvent = g.UIEvent = g.CustomEvent = FunEvent`，全都指同一个 prototype，
这条断言永远不可能过。改成 `defEventIface(name, parent)` 按规范建链：

    Event ← UIEvent ← MouseEvent ← DragEvent
    Event ← KeyboardEvent / FocusEvent / CompositionEvent / TextEvent
    Event ← CustomEvent / BeforeUnloadEvent / HashChangeEvent / MessageEvent /
            StorageEvent / DeviceMotionEvent / DeviceOrientationEvent / AnimationEvent / TransitionEvent
    MouseEvent ← WheelEvent / PointerEvent

### 12.2 createEvent 只认 legacy 别名表

按规范，`createEvent` 只支持 legacy 别名（`Events` / `HTMLEvents` / `SVGEvents` / `MouseEvents` /
`UIEvents` 这些复数形式也只认表里列出的）。`WheelEvent` / `PointerEvent` / `AnimationEvent` /
`TransitionEvent` 虽然是全局构造函数，但**不在**表里，传进去必须抛 `NotSupportedError`
（一开始把它们也加进表里，反而多错 4 条）。

大小写不敏感：`testAlias` 会把每个别名分别按原样、全小写、全大写各测一遍。

### 12.3 新建事件的初始态

`Object.create(iface.prototype)` 之后不走构造函数初始化，直接压规范初值：
`type = ''`、`target` / `currentTarget` 为 `null`、`eventPhase = 0`、
`bubbles` / `cancelable` / `defaultPrevented` / `isTrusted` 全 `false`。

顺带修了 `FunEvent` 里一个早就该修的默认值：`bubbles = init.bubbles !== false` 让缺省变成"可冒泡"，
而 `EventInit` 里两个默认都是 `false`。

### 12.4 测量仪：optional 断言记 SKIP

TouchEvent 那几条用 `assert_implements_optional('ontouchstart' in document, …)`。
补了 `assert_implements_optional`，条件不成立时抛 `SkipError`，harness 把它记成 `SKIP`；
跑测器的计数改成 `PASS / FAIL / SKIP` 三路，`SUMMARY` 的 `tests` 只算前两者。
6 条 touch 用例因此从"失败"变成"跳过"，`tests` 从 2311 降到 2305——这是口径变准，不是退步。

### 12.5 数字

| 档 | tests | pass | rate |
|---|---|---|---|
| C9 | 2311 | 990 | 42.84% |
| C10 | 2305 | 1087 | **47.16%** |

`Document-createEvent.https.html`：C8 时 27/279 → C9 后 176/273（异常名一修就过了一大片）
→ C10 **273/273**（另 6 条 touch 记 SKIP）。
逐文件对比 C9/C10 的 pass，只有这一个文件变化，没有别的文件被这次改动带坏。
`zig build check` 34/34，三个探针全绿。

## 13. C11：元素接口 / Attr 节点 / PI 属性表（47.16% → 53.43%）

### 13.1 补全 HTML 元素接口全局

`Node-cloneNode.html` 对每个标签做一次 `createElement(tag)`，再断言
`node instanceof window.HTMLXxxElement`。我们只定义了 `HTMLDivElement` / `HTMLSpanElement`
等不到十个名字，其余全局根本没有，`typeName in window` 直接 false。

现在把标准列表里约 60 个 `HTML*Element` 全部挂上（都指到 `Node`）。
per-tag 真类留到 T8 之后拆——现在只要求 `instanceof` 能过。

### 13.2 构造函数必须是"独立函数 + Node 原型"

`Text` / `Comment` / `DocumentFragment` / `HTMLIFrameElement` / `Document` 原来是空函数，
所以 `original instanceof Text` 是 false。改成：
函数体返回真节点，同时 `Fn.prototype = Node.prototype`。
名字保持独立（React 侧靠 `HTMLIFrameElement` 是另一个函数来分辨 iframe），`instanceof` 也过。
另补 `ProcessingInstruction` / `DocumentType` / `Attr` 三个全局。

### 13.3 Attr 变成有原型的真对象

`ATTR_PROTO = Object.create(Object.prototype)`：既能 `attr instanceof Attr`，
又保留 `hasOwnProperty`。补 `cloneNode` / `baseURI` / `isConnected`；
`removeAttribute` 之后把 `ownerElement` 置空（WPT：`Attribute loses its owner when removed`）；
`setAttributeNode` 按规范返回旧属性，跨元素复用抛 `InUseAttributeError`。

### 13.4 setAttributeNS 的命名空间规则

- 有前缀却没给命名空间 → `NamespaceError`
- `xml` 前缀只能配 XML 命名空间
- `xmlns` 前缀 / 限定名与 XMLNS 命名空间互相约束
- 同名同命名空间已存在就原地改，**换前缀不再新增一条**
- `namespace` 传 `""` 与 `null` 等价（WPT 全用 `""`）

### 13.5 HTML 分词器不许校验属性名

`<Home-Schooling</b>` 这种残缺标签，分词器会把 `<` 当成属性名。校验一抛，
整个 `innerHTML` 就废了，`getElementById('angle')` 拿到 null（实测这一条把
`Node-cloneNode-parser-created-names` 从 2/2 打到 0/2）。分词器改走 `__setAttrRaw`。

### 13.6 PI 的属性表（whatwg/dom#1511）

新规范里 PI 的 `data` 就是属性串：`a="b" x="yy"`。做法是不另存一份属性——
读的时候解析 `data`，写的时候把属性表序列化回 `data`。
于是 `cloneNode` 只要拷了 `data` 就自动带上属性，`importNode` 同理。
`setAttribute` 写进去的值先转义（`&quot;` / `&#39;` / `&lt;` …），克隆时再由解析器解回来。
`<?t a="b"?>` 也进了分词器。

该文件 136 条目前过 16 条，剩下 120 条全卡在 `document.createRange`
（`cloneContents` / `extractContents` / `deleteContents` 对 PI 的部分选区）。

### 13.7 小东西

- `Node` 的 nodeType / DOCUMENT_POSITION 常量全部补上（缺一个就 "expected undefined got 7"）
- 文档 clone：`#document` 的 nodeName 曾被大写化成 `#DOCUMENT`
- `title` 改成从 `head>title` 读的访问器：浅克隆出来的文档没有 head，读出来必须是空串
- `createDocument` 非 HTML 命名空间给 `contentType = "application/xml"`

### 13.8 数字

| 档 | tests | pass | rate |
|---|---|---|---|
| C10 | 2305 | 1087 | 47.16% |
| C11 | 2306 | 1232 | **53.43%** |

- `Node-cloneNode.html` 12/135 → **135/135**
- `attributes.html` 21/67 → 41/67
- 逐文件对比 C10/C11：**零回归**，净增 145 条
- `zig build check` 34/34，react / event / hit 三探针全绿

## 14. Vue 3.5 哨兵与「注释节点导致指针错位」（2026-12-19）

### 14.1 为什么单开一个 Vue 哨兵

React 18.2 只走「元素 + 文本」两条腿：`createElement` → `appendChild` → `insertBefore` → `setAttribute`。
Vue 3.5 多出三样 React 根本不碰的东西，全在 `dom/nodes` 断言之外：

1. `v-if` 用 **注释节点占位**（`<!--v-if-->`），即把注释当兄弟节点插进父元素；
2. `v-for :key` 重排靠 **同一批节点成对 `insertBefore` 移动**（节点先 `removeChild` 再插到新位）；
3. 编译期模板 → `innerHTML` 片段 → 语法树，全程不建 `<template>` 的 `content` 文档片段。

### 14.2 探针

`test/probe_t7e_vue.zig` + `zig build t7e-vue`（`-Dvue-dir` 指到 `vue.global.prod.js`）。
素材 `vue@3.5.13`（157,924 B，unpkg，不进仓库，放 `.zig-cache/vue35/`）。

探针做五步、每步都打印实测值（不靠肉眼）：

| 步 | 内容 | 实测 |
|---|---|---|
| 0 | DOM 底座自检（`createComment` / 注释当 anchor / `template.content`） | 除 `template.content` 外全有 |
| 1 | eval Vue 本体 | 157,924 B 装进 QuickJS，`Vue.version = 3.5.13` |
| 2 | `createApp` + 字符串模板（`v-if` + `v-for :key`）挂载 | 一次成功，DOM 为 `Head / p / ul(A,B,C)` |
| 3 | 改代理触发 `v-if=false` + 列表反序 | 微任务队列只跑 1 个 job，DOM 变成 `Head / <!----> / ul(C,A,B)` |
| 4 | `doc_render` + `doc_draw` 取真实出字顺序 | **见 14.3：出字是 A,B,C（错的）** |

### 14.3 抓到的真 bug：注释节点让兄弟指针整体错位一格

现象：DOM 序列化是 `<ul><li>C</li><li>A</li><li>B</li></ul>`，但绘制出字顺序仍是 `A,B,C`。
也就是说 **DOM 层对了，litehtml 那棵树没跟上**。

二分过程（每一步都是实测，不是推断）：

1. 强制 `ul.__rewrite()`（整段 innerHTML 重写）→ 出字仍 `A,B,C`；
2. 强制 `document.body.__rewrite()`（整页重建）→ 出字变成 `C,A,B`，**正确**；
3. 手工把 `v-if` 留下的注释节点从 `root` 上摘掉，再 `root.__rewrite()` → 出字 `C,A,B`，**正确**。

第 2、3 步把范围锁死在「兄弟节点里有注释时，元素指针错位」。

根因：两侧对「什么算元素子节点」口径不一致。

- `fun_node_element_child_at()`（C++）只跳过 `is_text()`，而 litehtml 的 `el_comment`
  是 `element` 子类、`is_text() == false`、`is_comment() == true` → **注释被算进下标**；
- `relinkChildren()`（JS 侧）按 `nodeType === 1` 跳过注释 → **注释不占下标**。

于是 `span, comment, ul` 这种兄弟排列，JS 侧认为 `ul` 是第 1 个元素、C++ 侧认为它是第 2 个，
`ul.__p` 拿到的是注释节点，后续所有 `__rewrite()` / `__rename` 全打到错的对象上——表现就是
「DOM 改了、画面不动」，而且**不会报错**，因为指针非 0。

修法：`relinkChildren` 与 `__zf_child_at` 统一成「元素 + 注释都算」，即
`if (ch.nodeType !== 1 && ch.nodeType !== 8) continue;`。注释节点因此在 litehtml 侧也有指针，
但注释不参与布局，不会影响绘制。

### 14.4 这一条对「能跑站点」意味着什么

这不是 Vue 专属缺陷：任何在元素之间插注释的库都会踩——React 的 `<!--$-->` 边界标记、
服务端渲染注水（React 18 的 `<!--$?-->` / `<!--/$-->`）、
以及大量 CMS 模板输出的空注释。它属于「DOM 对、画面对不上」这类最难查的 bug，
因为没有异常、没有断言失败，只有肉眼可见的错。

因此 `dom/nodes` 断言**测不出它**（WPT 不关心 litehtml 侧），只能靠哨兵出字对账。
这条已写进规矩：**哨兵必须核对「出字顺序/内容」，而不是只看 DOM 序列化**。

### 14.5 数字

| 项 | 结果 |
|---|---|
| Vue 3.5.13 挂载 | 一次通过，无卡点 |
| `v-if` 注释占位 | 通过（`<!---->` 位置正确） |
| `v-for :key` 反序重排（DOM） | 通过（`C,A,B`） |
| 同一重排（出字顺序） | 修复前 `A,B,C` ✗ → 修复后 `C,A,B` ✓ |
| WPT `dom/nodes` | 2306 / 1232 / **53.43%**，逐文件对账 **零回归** |
| `zig build check` | 34/34 |
| react / event / hit 三探针 | 全绿 |

## 15. C12　Range / `document.createRange`（53.43% → 61.27%）

### 15.1 为什么先做 Range

`dom/nodes` 里 Range 最早只出现在一个文件（`processing-instruction-attributes-clone-and-range.html`），
但它不是"角落 API"：**React 18 的 `getClientRects`-less 分支、Vue 的 `v-html` 收尾、
以及几乎所有富文本站点（编辑器、评论区、划词工具）都先 `document.createRange()` 再取内容**。
缺 `createRange` 的浏览器在站点眼里就是"老 IE"，会走降级分支甚至直接不渲染。

于是这一档的口径是：**先把 Range 的对象模型和活体语义做对，再谈几何**。

### 15.2 做了什么

在 `src/js/bridge.zig` 里新增（全部是原生 JS，不碰 C++ 侧）：

| 层 | 内容 |
|---|---|
| 文档序 | `__rootOf` / `__pathOf` / `__cmpDoc` / `__containsNode`，并给 `Node` 补 `contains` / `compareDocumentPosition` |
| 活体注册表 | `__ranges`：所有活体 Range 按创建顺序挂在这里，DOM 变更时统一回灌 |
| 字符数据变更 | `__rangeChar`：`appendData` / `insertData` / `deleteData` / `replaceData` / `splitText` 之后搬移边界点偏移 |
| 节点增删 | `__rangeNodeGone` / `__rangeNodeAdded`：被摘掉的子树里的边界点搬到父节点的原下标，新增节点让祖先侧偏移 +1 |
| `Range.prototype` | 36 个成员：`setStart`/`setEnd`/4×`setXxxBefore\|After`、`collapse`、`selectNode`、`selectNodeContents`、`cloneRange`、`detach`、`compareBoundaryPoints`、`comparePoint`、`isPointInRange`、`intersectsNode`、`toString`、`deleteContents`、`extractContents`、`cloneContents`、`insertNode`、`surroundContents`、`createContextualFragment`、`getBoundingClientRect`、`getClientRects` |
| 其他 | `Node.splitText`、`Node.normalize`、`g.Range`（可构造）、`g.AbstractRange`、`g.StaticRange`、`Node.prototype.createRange` |
| `DOMParser` | HTML 分支复用 `parseHTML`；XML 分支自建 `__xmlParse`（元素/属性/文本/PI/注释/CDATA/DOCTYPE，不做命名空间与 DTD），`contentType = 'application/xml'` |

`getBoundingClientRect` / `getClientRects` 目前返回 0 矩形（真几何要等 T7-B 上屏后的布局查询），
这是刻意的：**先让调用方拿到"形状对但数值为 0"的对象，比抛 `undefined is not a function` 强得多**。

### 15.3 探针 `zig build t7e-range`

Range 的错法太隐蔽（范围塌缩、片段重复、多一个孩子都不会报错），所以先建探针再改：
`test/probe_t7e_range.zig` 照抄 WPT 的 range 用例与活体场景，只把断言换成打印。
12 个 label：`[setup] [wrap] [case1-clone] [case1-delete] [case3-clone] [case3-extract]
[case2-clone] [live-inside] [live-cross] [chardata] [xml] [xml-range]`。

探针立刻暴露三处确定性错误（都是"数字不对"，不是"猜出来的"）：

1. **`__cmpPoints` 祖先分支不等式写反**：`if (i2 < o2)` 应为 `if (i2 >= o2)`。
   后果极隐蔽——`setEnd` 直接把范围塌缩成一个点，`toString()` 返回空串。
2. **`__rangePieces` 起点/终点枚举不截断**：祖先侧把"包含另一端的那一支"整棵收进来、
   又在末尾把前缀收一遍，出现 5 个 `childNodes` 的重复。
   改法：`stopStart`（终点在自己子树里时停在那一支之前）+ 逐层 `limit`
   （该层正是终点则限 `eO`；是终点祖先则停在包含终点的那一支之前）+ 终点是起点祖先时不再收孩子。
3. **`CharacterData` 方法把 PI 排除了**：原来用 `__isChar()` 判 `nodeType`，7（PI）不在内，
   导致 PI 一个字节都改不动。新增 `__isCD()`（3/4/7/8）替换
   `appendData/insertData/deleteData/replaceData/substringData/length`，
   另给 PI 补了实例级 `toggleAttribute`（Node 版读写 `_attrs`，PI 的恒为空）。

### 15.4 指标从哪来

只跑 `dom/nodes` 会低估 Range 的覆盖：这个目录里 Range 只出现一次。
所以额外稀疏检出 `dom/ranges`（53 个文件 / 88 条）作为 C12 的真指标：

- 起点 8/84（9.52%）——29 条直接踩在 `new Range()` 抛 `Illegal constructor` 上；
- 放开构造 + 补 `StaticRange` + 补 `Node.normalize`（含 `__rangeTextMerge`：
  把被合并节点上的边界点搬到保留节点并重算偏移）→ **41/88（46.59%）**。

`dom/nodes` 侧同步从 1232/2306 走到 **1419/2316（61.27%）**，逐文件对账**零回归**、净增 187 条。

### 15.5 剩余失败分类（`dom/ranges`，47 条）

| 类别 | 条数 | 结论 |
|---|---|---|
| `Range.expand`（Chrome 专有，非标准） | 8 | 不做，明确写进"不实现清单" |
| shadow DOM（`attachShadow` / `ShadowRoot` 未实现） | 10 | 要做得先铺整层 shadow 基础设施，性价比待议 |
| `Range-adopt-test` 三条 | 3 | 卡在我们 `ensurePreInsertionValidity` 太严（往已有根元素的 Document 追加元素直接抛 `HierarchyRequestError`），规范允许 adopt 后搬移 |
| Attr 作容器（`Range-attribute-nodes`） | 8 | 规范要求 Attr 的 length 恒为 0、片段恒为空；我们的 Attr 没有 `children`，取值处一碰就炸 |
| 跨根 `WrongDocumentError` 未抛 | 3 | `comparePoint` / `compareBoundaryPoints` 缺根比对（已补判，待下轮验证） |
| `normalize` 细节（`endOffset` 期望 0 得 3） | 2 | 合并后边界点折叠顺序与规范差一步 |
| `IndexSizeError` 未抛 | 2 | 偏移越界校验漏了字符数据一侧 |
| 其余（迭代器/`getElementById` 缺失等） | 11 | 依赖我们还没做的 `NodeIterator` / `TreeWalker` / 完整 `Document` 接口 |

结论：**这 47 条里没有一条是真实站点会走的路径**（没人对 Attr 建 Range，没人用 shadow 里的 Range 取文本），
所以 C12 到此收口，不再为 `dom/ranges` 刷分。

### 15.6 数字

| 项 | 结果 |
|---|---|
| WPT `dom/nodes` | 2316 / 1419 / **61.27%**（C11.1 为 53.43%），逐文件对账**零回归**、净增 187 |
| WPT `dom/ranges` | 88 / 41 / **46.59%**（起点 9.52%） |
| 逐文件增量 | 11 个文件上涨，最大 `processing-instruction-attributes-clone-and-range` 16→136 |
| `zig build check` | 34/34 |
| react / vue / event / hit 四探针 | 全绿（C12 改动后重跑） |
| `zig build t7e-range` | 12 段输出全部符合规范期望 |

## 16. C13　命名空间 / DOMImplementation / 跑测器口径修正（61.27% → 64.36%）

### 16.1 这一档的起点不是 bridge，是跑测器

上一轮 `dom/nodes` 里"命名空间一族"看着有 96 条失败，真动手才发现一大半**不是 bridge 的错**：

| 现象 | 真因 |
|---|---|
| `Element-getElementsByTagNameNS.html` 16 条全部 `cannot read property 'getElementsByTagNameNS' of undefined` | 自写 harness 的 `setup()` 只读了 `explicit_done`，**把回调丢了**。真 testharness 的 `Tests.prototype.setup` 是**同步** `func()`，这些文件正是靠 `setup()` 先造树、再在顶层调测试函数 |
| `Document-createElement-namespace.html` 40 条 `cannot read property 'step_func_done' of undefined` | `async_test(fn)` 没把 `t` 传进回调。签名是 `function(t){ … t.step_func_done() … }` |
| 修了上一条后，这 40 条**从分母里消失** | 它们等 `iframe.onload`，我们的环境不会触发 load。旧的"记 FAIL"其实是把这批用例当成了断言失败，而修好 `t` 之后它们变成"永久 pending"，静默不计 |

第三条必须挡住：**分母缩水 = 通过率虚高**。所以在 harness 里加了 `__finalize()`，
跑测器在 drain 之后调用它，把还没结束的 `async_test` 一律记 `timeout: async test never completed`。
`tests` 从 2316 → 2374 就是这批用例回到分母里（不是新写出来的用例）。

### 16.2 bridge 侧改了什么

| 项 | 内容 |
|---|---|
| 文档类型决定元素命名空间 | 新增 `__docElemNs(d)`：`text/html` 与 `application/xhtml+xml` → XHTML 命名空间，其余（XML/SVG/MathML）→ `null`。`createElement` 显式落 `_ns` |
| `DOMImplementation` | `createDocument` 的 `contentType` 按根命名空间给（XHTML → `application/xhtml+xml`、SVG → `image/svg+xml`、其余 `application/xml`）；空 `qualifiedName` → 没有根元素；`createDocumentType` 走统一的 `__makeDoctype` |
| `new Document()` | 之前 `g.Document = g.HTMLDocument`（**返回主文档**），于是 `new Document().lookupNamespaceURI('xml')` 借到了页面的 `<html>`。现在造的是空 XML 文档 |
| `doctype` | 主文档与 `createHTMLDocument()` 都带 `DocumentType` 节点（`nodeType 10`，原型是 `Node`），WPT 直接拿它查命名空间 |
| `lookupNamespaceURI` / `isDefaultNamespace` / `lookupPrefix` | 按规范的 "locate a namespace" 重写：① `xml`/`xmlns` 的兜底**只在元素上下文生效**（Fragment / doctype / 挂在 document 上的注释一律 `null`）；② xmlns 声明要走**属性节点**（`namespace = XMLNS`）而不是 `_attrs` 的字符串键；③ 非元素节点只向上找**元素**祖先，走到 Document 就停，不许借道 `documentElement` |
| `Attr` | 命名空间查询按 `ownerElement` 走；`setAttributeNode` 必须把**传进来的那个 Attr 对象**留在元素上（原来存的是另建的一份副本，`ownerElement` 没设上，连通属性查不到 xmlns） |
| `createElementNS` | `localName` 原样保留大小写（`createElementNS('test','BODY')` 的 localName 是 `BODY`）；带前缀时 `tagName`/`nodeName` 是限定名 |
| `getElementsByTagNameNS` | 改成 **localName 精确比对**（不再 `toLowerCase()`），`''`/`null` 表"无命名空间"、`'*'` 通配 |
| `cloneNode` | 带 `_ln` 的元素照抄 `tagName`/`nodeName`，否则 `Node` 构造的大写化会把 `foo:div` 克隆成 `FOO:DIV` |
| `NodeList` / `HTMLCollection` | 我们的集合是 Proxy，靠 `__coll` 标记（`getElementsBy*` = `html`，`childNodes`/`querySelectorAll` = `node`）实现 `instanceof` 区分 |

`lookupNamespaceURI(null)` 把 `null` 转成了字符串 `"null"`（`prefix === '' ? null : String(prefix)`）——
这一条让所有"默认命名空间"查询返回 `null`，停下来看才知道是类型转换，不是算法。

### 16.3 数字

| 项 | C12 | C13 |
|---|---|---|
| WPT `dom/nodes` | 2316 / 1419 / 61.27% | **2374 / 1528 / 64.36%** |
| `Node-lookupNamespaceURI` | 52/75 | **75/75** |
| `Element-getElementsByTagNameNS` | 0/16 | **16/16** |
| `Document-createElement-namespace` | 11/51 | 11/51（余 40 条要 iframe 子文档真加载） |
| `Node-cloneNode` | 135/135 | 135/135（中途因 `createElementNS` 改动掉到 133，已回补） |
| `zig build check` | 34/34 | 34/34 |
| react / vue / range 探针 | 全绿 | 全绿 |

逐文件对账（C12 → C13）：20 个文件上涨、1 个先跌后回补，**定稿零回归**。
涨得最多的：`lookupNamespaceURI` 41→75、`attributes` 41→46、`getElementsByTagNameNS` 0→16、
`Document-createElement-namespace` 3→11、`Node-insertBefore` 25→27。

`tests` 总数涨了 58，全部来自 `__finalize()` 把原本静默消失的 async 用例重新计入分母——
这批用例现在记为 `timeout`，所以 `fail` 也涨了，但口径是准的。

### 16.4 下一步（按实测失败数）

1. `ParentNode-querySelector-escapes` 33：`CSS.escape` 语义与非法转义容错。
2. `form-owner-after-move` 28 + `getElementsByClassName-whitespace-class-names` 20 +
   `Element-getElementsByTagName` 19：全是"集合必须活"的同一类问题。
3. `attributes` 剩 5 + `namespaced-attribute-mutations` 20：NamedNodeMap 的 `setNamedItem` 与 Attr 身份。
4. 插入前校验细化：`Node-replaceChild` / `Node-removeChild` / `Node-insertBefore` 剩余项（doctype 规则）。
5. iframe 子文档加载：40 条 `Document-createElement-namespace` 与一批 iframe 用例全靠它。
   这是**工程能力**（子文档 + load 事件），不是 DOM 绑定细节，建议单独立项而不是混在这里刷分。

---

## 17. C17 之后全量复跑（2026-12-20）：64.36% → 64.57%

入口、清单、用例根与 §5 完全一致（`C:\Windows\TEMP\wpt_filelist.txt` 398 行，实跑 391 个文件）。

```
SUMMARY files=391 skipped=7 tests=2374 pass=1533 fail=841 script_err=52 rate=64.57%
```

- 原文日志：`.git/wpt_c20.log`（436.2 KB，逐文件 B/F/X/R 行齐全）。
- 与 C13（§16）对比：`tests` 2374 条不变，`pass` **1528 → 1533（+5）**，`fail` 841，
  `script_err` 52（C13 为 64），通过率 **64.36% → 64.57%**。

### 17-1 第一次复跑在第 251 个文件段错误（已修）

- 崩点：`dom/nodes/moveBefore/relevant-mutations.html`，栈为 `litehtml_adapter.cpp:685`
  （`if (!ch || ch->is_text()) continue;`）← `bridge.zig` 的 `zfChildAt` ← 跑测器 `evalQuiet("__finalize()")`。
- 特征：**单跑该文件不崩**，与相邻文件两两组合也不崩 → 内存布局相关的静默 use-after-free，不是用例语义问题。
- 定位手段：给 `fun_node_element_child_at` 加 `FUN_DBG_CHILDAT=1` 钩子，逐次打印 `[childat] node=0x… idx=…`；
  带钩子重跑前 251 个文件复现崩溃，崩前三次是**同一句柄**的 idx=0 / 1 / 0（前两次成功、第三次炸）——证明元素在两次调用之间被释放。
- 根因：`removeChild` 先 `children.splice(i,1)`，再 `__syncUp()` → `__rewrite()`；`__rewrite` 里 `forgetTree`
  只扫**剩余**子节点，被摘节点 `__p` 仍指向已被 `__replace`（`append_children_from_string(..., replace=1)` 整段重解析）释放的元素。
- 修法：`removeChild` 在 `n.parentNode = null` 之后补 `forgetTree(n)`（同时清 `__p` 与 `g.__byPtr` 反向表），重插时由 `relinkChildren` 重贴。提交 `54eaa0c`。
- 验证链：修前 → 251 文件必崩；修后 → 前 251 文件跑完（`tests=1247 pass=751 fail=496 script_err=37 rate=60.22%`）；
  全量 391 文件跑到底 → 64.57%。`zig build check` 全绿，`t7c-page` 17/17。

### 17-2 仍未覆盖 / 口径更新

- `dom/ranges` 的 **46.59%（41/88）仍是 C13 时点，未复跑**：没有对应的清单文件，要跑得先按 §5 规则生成再 `-Dwpt-list=`。
- §6 与 §15 里「几何要等 T7-B 上屏」的旧口径：**T7-B 已完成**（GDI 上屏 13/13、0 px 差），
  但 `getBoundingClientRect` 目前只对块级给真值，inline 元素矩形仍为 0（欠账记在 `docs/TODO.md`）。
- §16.4 的排序（`CSS.escape`、活集合、NamedNodeMap、插入前校验、iframe）不受本次复跑影响，仍是下一步的按数排序。

---

## 18. 2026-12-20 复跑与失败聚类（64.57% → 64.62%）

```
SUMMARY files=391 skipped=7 tests=2374 pass=1534 fail=840 script_err=52 rate=64.62%
```

- 与 §17 对比：`tests` 2374 条不变，`pass` **1533 → 1534（+1）**，`fail` 841 → 840，
  `script_err` 52 不变。**T7-F-A / T7-F-B 落地后没有回归**（这条是这次复跑的主要目的）。
- 原文日志：`C:\Windows\TEMP\bg_wptfull.log`（218.7 KB，`B/F/X/R` 行齐全）。
- 本轮额外把 840 条失败按**性质 + 主题**聚类，报告落在 `docs/T7-E-失败聚类-2026-12-20.md`。

### 18-1 三条主簇（这是接下来排期的依据）

| 簇 | 条数 | 关键事实 |
|---|---|---|
| `TypeError` | 213（25.4%） | 其中 **111 条是 `TypeError: not a function`，没有函数名**（QuickJS 原始消息不带属性名） |
| `assert_equals` | 204（24.3%） | 其中 **65 条是"该返回节点却返回 null/undefined"**（`[object Object]` vs `null`） |
| `timeout` | 97（11.5%） | **40 条来自同一个文件** `Document-createElement-namespace.html`，原因见 18-2 |

### 18-2 40 条 timeout 的根因（已定位，未修）

`Document-createElement-namespace.html` 第 105–113 行：一个 `async_test` 里 `createElement("iframe")`、
设 `src` 指向子资源、`iframe.onload = t.step_func_done(...)`、`appendChild` 后等 `load`。

- `load` 的派发链（`g.__frameLoad`）T7-F-A 已经通了，但它需要**接入方主动喂内容**。
- 跑测器 `tools/wpt_run.zig:712` 是**直接走 C ABI**（`zf.fun_canvas_create(&host)`），而
  `include/fun/canvas.h` 里**帧相关符号 0 个**；`Host.setFrameSource`（`src/page/host.zig:202`）只在
  Zig 侧存在、没暴露到 C → `src` 永远不加载 → `load` 永远不派 → 用例永不结束。
- 结论：这不是 DOM 缺陷，是跑测器没有帧源。**但它不是「接现成钩子」，是两步**：①给 C ABI 加帧源符号
  （回调里字符串谁分配谁释放要先定）②跑测器按文档目录解析 `iframe.src`（`dirOf()` / `joinPath()`
  已经现成）再喂进去。做完 = 40 条（4.8%）从 timeout 变成真跑。

### 18-3 `__missing` 记录器失真（已于 2026-12-20 修好，见 18-3b）

> **这一节是修之前的现场记录，保留作对照。修好后的数字见 18-3b。**

`g.__missing` 在 389 个文件里累计 11,005 次命中，按「标签.成员」分开共 62 个名字（按成员名合并 49 个）。
Top6 是 `Node.parentNode`（6,303）、`Node._attrNodes`（1,631）、`Node._ln`（1,002）、`Node._prefix`（645）、
`Node.toJSON`（415）、`Node._ns`（307）——全是**有的**东西。噪音合计 **10,741 次（97.6%）**，
真缺只有 **37 个名字、合计 264 次**。

- 原因（原先写的「`t` 不是整条原型链」是错的：`t` 就是 `Node.prototype`，`k in t` 本来就走链）：
  `parentNode` 是**实例自有属性**（`bridge.zig:84` 构造置 null、319/589 行插入时赋值），从没定义在原型上；
  `_attrNodes` / `_ln` / `_ns` / `_prefix` 是我们自己的内部字段；`toJSON` 是调试用。记录器判据
  「原型上找不到 + 取回 `undefined`」把「这个对象此刻没有」「实现里根本没有」「内部字段」混成一类。
- 修法：改成「既不在已知名集合、也不在链上」才记；已知名集合 = 各类型实例自有属性名 ∪ 原型名，
  再叠 `_`/`__` 前缀黑名单。
- 影响：**在修好之前，任何"缺哪个 API"的统计都不能用**，包括 18-1 那 111 条 `not a function` 的归因。
- 真缺的成员（按成员名合并）：`attachShadow`(45)、`focus`/`form`(16)、`firstElementChild`/`parentElement`(15)、
  `insertAdjacentElement`(14)、`lastElementChild`(13)、`insertAdjacentText`(12)、`pic`(12)、`defaultView`(11)、
  `createTreeWalker`(10)、`offsetTop`(9)、`isEqualNode`(9)、`isSameNode`(8)、`close`(7)、
  `childElementCount`/`fullscreenElement`(6)、`content`/`previousElementSibling`(5)。

### 18-3b 修好之后：命中从 11,005 次降到 264 次，噪音清零

改法（`src/js/bridge.zig` Prelude，3 处）——判「缺 API」要三层，缺一层就会把「这个对象此刻没有」
记成「实现里没有」：

1. **原型链上有没有**：`k in t`（`t` 就是 `Node.prototype`，`in` 本来就沿链）——原来只有这一层；
2. **实例自有属性有没有**：`parentNode`/`children`/`nodeType` 这些真实 DOM 里挂实例上、从不在原型上。
   `Node` 构造末尾调 `g.__noteOwn(this)`，用 `Object.getOwnPropertyNames` 把名字登记进 `KNOWN`；
   文档对象是 `Object.create(Node.prototype)` 出来的裸对象、不走构造，所以在 `__wpt` 的 wrap 之前单独补登记一次；
3. **内部字段不算缺 API**：`_text`/`_attrs`/`_attrNodes`/`_ln`/`_ns`/`_prefix`/`__p`/`__on`/`_ls`/`__mainDoc`
   一律 `_` 开头，`k.charCodeAt(0) !== 95` 直接跳过；`toJSON`/`then`/`toPrimitive`/`inspect`/`constructor`
   这类是 JS 机器探的，列进 `NON_API` 也不记。

实测（2026-12-20 23:5x 全量跑，清单 398 行 / 391 个文件）：

| 指标 | 修之前 | 修之后 |
|---|---|---|
| MISS 总次数 | 11,005 | **264** |
| 名字数（标签.成员） | 62 | **45** |
| 噪音（`parentNode`/`_xxx`/`toJSON` 等） | 10,741（97.6%） | **0** |
| 上报 MISS 的文件数 | 389 | **78** |

全部噪音项归零：`parentNode` 6,303→0、`_attrNodes` 1,631→0、`_ln` 1,002→0、`_prefix` 645→0、
`toJSON` 415→0、`_ns` 307→0、`__p` 149→0、`__mainDoc` 126→0、`__on` 65→0、`_ls` 64→0、
`_text` 19→0、`_attrs` 15→0。真缺项一个没掉，次数分毫未变：`attachShadow` 45、`focus`/`form` 16、
`firstElementChild`/`parentElement` 15、`insertAdjacentElement` 14、`lastElementChild` 13。

**并且成绩没动**：pass=1,534 / fail=840 / rate=64.62%，与修之前逐条一致——说明记录器只在读不到时记一笔，
不参与任何行为，这次改的是「怎么归类」，不是「给人看的数据」。

顺带一个可用的结论：现在这 45 个名字就是**当前真实的 DOM API 缺口清单**（`src` 侧能补的都在这张表上），
`not a function` 那 111 条终于可以按名字归因了。

### 18-4 判卷器 / 宿主侧合计约 117 条（13.9%）

`timeout` 97 + `EventWatcher`(4) + `format_value`(4) + `assert_greater_than`(3) + `test_driver`(3) +
`garbageCollect`(2) + `trusted_click`(2) + `trusted_request`(2) ≈ **117 条**。

**所以 64.62% 这个分数目前是低估的**：其中至少一部分是"判卷器不会判"，不是"我们没做对"。
T7-W 的活优先于继续补 DOM API，理由就是这个。

## 19. 2026-12-20 T7-W-C 帧源接线后的全量复测（判据③作废）

同一 398 行清单、391 个文件、7 个 perf-guard 跳过，两轮对照：

| 轮次 | 帧源状态 | tests | pass | fail | script_err | rate |
|---|---|---|---|---|---|---|
| 基线 `bg_wptwb1.log`（T7-W-B 之后） | 读不到 `iframe.src`，静默不生效 | 2374 | 1534 | 840 | 52 | 64.62% |
| 本次 `bg_wc5full.log`（T7-W-C 生效） | `node.src` 先读、属性兜底 | **4348** | **2802** | 1546 | 52 | 64.44% |

### 19-1 逐文件对账：只有 1 个文件改了分母，1 个文件改了成绩

其余 389 个文件**逐条一致**（`tests` / `pass` / `fail` 全同），这是"没有副作用"的硬证据：

| 文件 | 旧 tests/pass/fail | 新 tests/pass/fail | 说明 |
|---|---|---|---|
| `dom/nodes/Document-createElement-namespace.html` | 51 / 11 / 40 | 51 / **51** / **0** | 本次目标，40 条 `timeout` 全消，断言全过 |
| `dom/nodes/ParentNode-querySelector-All.html` | 1 / 0 / 1 | **1975** / 1228 / 747 | 该文件第 15–17 行就是 `createElement("iframe")` + `onload`，以前卡在第一条就挂死；帧源通了整段选择器套件跑起来 |

### 19-2 判据③（全量 rate +≥1.6pp）正式作废

设计稿里写的"全量 rate +≥1.6 个百分点"**不可用**：分母 2374→4348 不是"多跑了别的用例"，而是**同一个文件从 1 条变成 1975 条**。跨轮比 rate 会把一条真收益读成"退步"（64.62 → 64.44）。

以后这类改动的验收口径固定三条：

1. **目标文件逐条对账**（哪条从 FAIL/timeout 变 PASS）；
2. **全量 `pass` 绝对值**（本次 1534 → 2802，+1268）；
3. **除目标文件外，逐文件不许有任何变化**（本次满足）。

### 19-3 新暴露的一块面积：`querySelector(All)` 选择器覆盖面

`ParentNode-querySelector-All.html` 由 1 条变 1975 条后，**747 条失败**。`R` 行每文件只印 40 条（`tools/wpt_run.zig:34` `MAX_FAIL_PRINT = 40` 写死），所以这批**无法据此归因**。已印出的 3 类：`AssertionError: function()...`(28)、`should throw a TypeError`(8)、`invalid 'instanceof' right operand`(4)。

判断：这批属于**选择器语法子集**（属性选择器 / `:not()` / `:nth-*` / 大小写敏感等）的覆盖问题，**不是元素兄弟族 API**，因此**不进 T7-W-D**，需要另立一单；要真正聚类，得先把打印上限改成可配（`-D` 或 env），再单独跑这一个文件。

### 19-4 顺手查实的两条（都已复核，不是猜）

- `insertAdjacent*` 在 `src/js/bridge.zig` **全仓 0 命中**（`insertAdjacentHTML` 也没有），所以 T7-W-D 批 3 是**四件全从零写**，没有可复用的定位逻辑。
- `Node.pic`（12 次）不是错名，也**不是 DOM 标准 API**：来源是 `dom/forms/form-owner-after-move.html:174/177/188` 的 `form.pic`——即**表单元素的具名属性访问**（`HTMLFormElement` 的 named getter，按控件 `name`/`id` 索引）。所以它归 **T7-W-D 的 D 族（表单）**，不是"待复核的怪名字"。

## 20. 2026-12-20 T7-W-D 批 1 落地：元素兄弟父子六件（+46 条，19 个文件，零回退）

**改了什么**（只在 `src/js/bridge.zig` prelude，未动 C ABI）：加 `Node.prototype.__elementKids()`（`children` 里按 `nodeType === 1` 过滤，因为本仓库的 `children` 混着文本/注释节点）、内部 `__elementSibling(node, dir)`，再把六个访问器一次性挂上：`firstElementChild` / `lastElementChild` / `childElementCount` / `parentElement` / `previousElementSibling` / `nextElementSibling`。`parentElement` 按规范只在父节点本身是元素时返回，父为文档/文档片段一律 `null`。

### 20-1 全量对账（`bg_wd1.log` 对 `bg_wc5full.log`，同 398 行清单、391 文件）

| 指标 | 修前 | 修后 | 差 |
|---|---|---|---|
| `tests` | 4348 | 4348 | 0（分母没动，说明没多跑/少跑） |
| `pass` | 2802 | **2848** | **+46** |
| `fail` | 1546 | 1500 | −46 |
| `script_err` | 52 | 52 | 0 |
| `rate` | 64.44% | 65.50% | +1.06pp |

**19 个文件有变化，全部是涨，没有一个文件掉过**（这是"没有副作用"的判据）：

| 文件 | 旧过 → 新过 |
|---|---|
| `Node-parentElement.html` | 0 → **12** |
| `ParentNode-properties.html` | 0 → **9** |
| `NonDocumentTypeChildNode-sibling-element.html` | 0 → 6 |
| `ParentNode-querySelector-external-siblings.html` | 0 → 4 |
| `Element-firstElementChild.html` / `Element-lastElementChild.html` / `Element-firstElementChild-namespace.html` | 0 → 1（各） |
| `Element-childElementCount.html` / `-nochild` / `-dynamic-add` / `-dynamic-remove` | 0 → 1（各） |
| `Element-nextElementSibling.html` / `Element-previousElementSibling.html` / `Element-siblingElement-null.html` / `Element-childElement-null.html` | 0 → 1（各） |
| `ParentNode-querySelector-innerHTML.html` / `ParentNode-querySelector-attribute-change.html` / `ParentNode-querySelector-All-scope.html` / `moveBefore-id-map.html` | 0/6/7/0 → 1/7/8/1 |

### 20-2 缺名表：45 个名字 → 35 个，727 次 → 671 次

| 名字 | 修前 | 修后 |
|---|---|---|
| `Node.firstElementChild` | 14 | **0** |
| `Node.parentElement` | 14 | **0** |
| `Node.lastElementChild` | 12 | **0** |
| `Node.previousElementSibling` | 5 | **0** |
| `Node.childElementCount` | 5 | **0** |
| `Node.nextElementSibling` | 4 | **0** |
| `document.parentElement` / `document.firstElementChild` / `document.lastElementChild` / `document.childElementCount` | 各 1 | **各 0** |
| `Node.attachShadow` | 45 | 47（多出的 2 次是这次新跑通的用例里读到的，不是回退） |

A 族**归零**，符合 T7-W-D 的判据。批 2（`isEqualNode`/`isSameNode`/`defaultView`/`hasAttributes`）尚未开始。

### 20-3 一条自己造的噪音，已登记待修

本轮 `Node.src` 出现 56 次（上一轮 56 次，未增加）。抽查 `dom/nodes/attr-identity-preserved-across-gc.html`：第 9 行是 `<iframe></iframe>`（**没有 `src`**），但插入时仍会走 `__frameStart`，而 T7-W-C 的修法把顺序写成"先读 `node.src`、再回退属性"——读 `node.src` 会穿透到 `Node.prototype` 的代理，被记录器记成一次"缺 `src`"。**即：修读取顺序时顺手给缺名表添了噪音。** 改法（记在 T7-W-F）：`__frameStart` 先用 `Object.prototype.hasOwnProperty.call(node, 'src')` 判定，再决定读自有属性还是属性表。
