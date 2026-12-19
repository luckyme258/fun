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
