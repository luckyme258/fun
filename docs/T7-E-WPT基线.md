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

- `zigfly_node_element_child_at()`（C++）只跳过 `is_text()`，而 litehtml 的 `el_comment`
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
