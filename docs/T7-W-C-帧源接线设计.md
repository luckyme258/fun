# T7-W-C 设计稿：iframe 帧源接线（DOM 层，不是上屏层）

> 结论先说：**这个工单不需要动 C ABI，也不必碰 `frames.zig`。** 40 条 `timeout` 要的东西是
> 「iframe 里的那份文档 + 一个 `load` 事件」，两样都已经是现成的 JS 侧能力（T7-F-A），
> 缺的只是「谁来把 src 的内容读出来喂进去」这一根线。把线接在 `bridge.zig`（Zig 模块）和
> 跑测器之间就够了，公开 ABI 面一个符号都不加。
>
> 状态：设计稿，未开工。落地点 2 个文件：`src/js/bridge.zig`、`tools/wpt_run.zig`。

## 0　更正一条旧结论

`docs/TODO.md` 里 T7-W-C 原写「**必须**给 C ABI 加 `fun_doc_set_frame_source`」，理由是
「跑测器只走 C ABI（`fun_canvas_create`），而帧符号在 `canvas.h` 里 0 个」。

这条理由只对了一半：跑测器确实用 C ABI 建 canvas，但它在**同一进程里直接 import 了 Zig 模块**
（`tools/wpt_run.zig:29` `const bridge = @import("bridge")`，`:533` 起 `runOne` 里
`bridge.install(ctx, doc)`），也就是说跑测器拿得到 `*bridge` 的 Zig 公开函数，完全不必绕 C ABI。

**为什么当初会以为必须加 ABI**：只看了 `fun_canvas_create` 那一行，没看 `runOne` 里怎么装 JS。
加 ABI 的代价是：要给 C 宿主定一套「字符串谁分配谁释放」的契约、要给 `fun_host` 之外再造一个
跨边界回调型、还要在 `canvas.h` 的 41 个符号上再挂 1 个——为了一个度量工具，不值。

## 1　这 40 条到底在等什么

用例：`C:\Windows\TEMP\wpt\wpt\dom\nodes\Document-createElement-namespace.html`

```js
var iframe = document.createElement("iframe");
iframe.src = "Document-createElement-namespace-tests/" + testName + "." + ext;
iframe.onload = t.step_func_done(function(){
  testDoc(iframe.contentDocument, testExtensions[ext]);   // 比 contentType + createElement().namespaceURI
  document.body.removeChild(iframe);
});
document.body.appendChild(iframe);
```

`testExtensions` = `html:text/html`、`xhtml:application/xhtml+xml`、`xml:application/xml`、`svg:image/svg+xml`，
10 个文件 × 4 种后缀 = **40 条** `async_test`。它们全都卡在同一个点：`onload` **永远不响**，
`step_func_done` 不执行 → harness 判 `timeout: async test never completed`。

跑测器现状（`bg_wptwb1.log`）：`F ... tests=51 pass=11 fail=40` —— 11 条过的是「当前文档 /
`createHTMLDocument` / `createDocument` / `DOMParser`」那批同步用例，40 条全是 iframe 这批。

## 2　现成的东西（盘点，避免重造）

| 能力 | 位置 | 状态 |
|---|---|---|
| `HTMLIFrameElement` + `contentDocument` / `contentWindow` 访问器 | `bridge.zig:2782`、`:2790`、`:2797` | 有 |
| 子文档骨架 + `<html>`/`<head>`/`<body>` 搬树（`__adoptFrameTree`） | `bridge.zig:2823` | 有 |
| `load` 事件（`bubbles:false`，且只在入文档后才发，最多重试 32 次） | `bridge.zig:2856` `g.__frameLoad` | 有，**但没人调用** |
| 子文档上屏（另建 litehtml 文档、裁剪、命中翻译） | `frames.zig`（T7-F-B） | 有，**与本题无关** |
| 路径解析 / 读文件 | `wpt_run.zig:205 dirOf`、`:218 joinPath`、`:59 readFile` | 有 |

所以缺口只有三处：

1. **没人触发**：全仓 `__frameLoad` 的调用方 = 0（只有探针手工调）。
2. **MIME 写死**：`bridge.zig:2864` `sub.contentType = 'text/html';` —— `.xhtml/.xml/.svg` 三条必然判错。
3. **`createElement` 的命名空间**：子文档建元素时按 `__docElemNs(d)` 推，而空 XML/SVG 文档没有根元素，
   推出 `null` 才对；要保证 `.html/.xhtml` 出 XHTML 命名空间、`.xml/.svg` 出 `null`（用例的
   `expectedNamespace` 只认前两种是 XHTML）。

## 3　设计

### 3.1 钩子签名（Zig ↔ Zig，不跨 C）

`src/js/bridge.zig` 新增：

```zig
/// iframe 内容提供者。宿主写进 out（bridge 自己的复用缓冲），返回 false = 拿不到。
/// 不涉及跨边界分配：out 的生命周期归 bridge，宿主只往里写、不负责释放。
pub const FrameLoaderFn = *const fn (ctx: ?*anyopaque, url: []const u8, out: *std.ArrayList(u8)) bool;

pub fn setFrameLoader(ctx: ?*anyopaque, f: ?FrameLoaderFn) void
```

- **谁分配谁释放**：`out` 是 bridge 持有的 `std.ArrayList(u8)`（整个进程复用一个，`clearRetainingCapacity`），
  宿主往里 `appendSlice` 即可。**没有任何指针需要跨边界释放**，这也是不走 C ABI 的最大好处——
  一旦走 ABI，就非得定 `fetch + release` 两个函数指针，否则 C 侧 malloc 的内存没人放。
- JS 侧的入口仍然是原生函数：`__zf_frame_fetch(url)` 返回字符串或 `null`（与 `__zf_setattr` 同一套
  `defineFn` 注册，`bridge.zig:3232` / `:3428`）。

### 3.2 触发点（只此一处，防重入）

在 `appendChild` / `insertBefore` 的公共尾部（`n.parentNode = this` 之后，`bridge.zig:319/589` 那两处
都会走到 `__syncUp` 附近）加：

```js
if (n.nodeType === 1 && String(n.tagName).toLowerCase() === 'iframe'
    && !n.__frameDoc && !n.__frameLoading) {
  __frameStart(n);          // 见下
}
```

`__frameStart(node)`：

```js
function __frameStart(node){
  var src = node.getAttribute ? node.getAttribute('src') : null;
  if (!src) return;                                  // 没 src：保持 about:blank 语义
  node.__frameLoading = 1;
  var txt = __zf_frame_fetch(String(src));            // 宿主读文件/缓存
  node.__frameLoading = 0;
  if (txt === null || txt === undefined) {            // 拿不到：不发 load（与今天一致，但会留痕）
    if (g.__stats) g.__stats.frameMiss = (g.__stats.frameMiss || 0) + 1;
    return;
  }
  g.__frameLoad(node, txt, String(src), __frameMime(String(src)));
}
```

- **`src` 后赋值**的情况（用例里正是 `createElement` → 赋 `src` → `appendChild`）：赋值时还没入文档，
  入文档那一刻由上面的尾部触发，顺序天然对。
- **`src` 改了**（已加载过又改）：`__frameDoc` 已存在 → 不重复加载。第一版就这么粗，够用；
  真要做「改 src 重新加载」留到有 node 用例逼的时候（现在是 0 条）。
- 重试 32 次的旧逻辑保留：它管的是「还没入文档」，不管「内容从哪来」。

### 3.3 MIME 与命名空间

`__frameLoad(node, html, url, mime)` 加第 4 个可选参数（老调用方不传 → `text/html`，探针不受影响）：

```js
sub.contentType = mime || 'text/html';
sub.__nsForCreate = (sub.contentType === 'text/html' || sub.contentType === 'application/xhtml+xml')
                    ? 'http://www.w3.org/1999/xhtml' : null;
```

`createElement` 里原来是 `n._ns = __docElemNs(d)`，改成 `n._ns = (d.__nsForCreate !== undefined) ? d.__nsForCreate : __docElemNs(d);`。
用例的期望（`expectedNamespace`）只把 `text/html`、`application/xhtml+xml` 算 XHTML，其余 `null` —— 与上表一致。

**注意**：这一步会让 40 条从 `timeout` 变成「真跑」。真跑之后能过多少，取决于 `.xml/.svg` 里那些
`createElement("x").namespaceURI` 是否真按 `null` 出口——按上面写法会。**预期 html 10 + xhtml 10 稳过，
xml 10 + svg 10 需要这一条改对**，所以验收分两档写（见 §5）。

### 3.4 跑测器侧（`tools/wpt_run.zig`）

```zig
fn frameLoader(ctx: ?*anyopaque, url: []const u8, out: *std.ArrayList(u8)) bool {
    // ctx = 当前用例的目录（dirOf 的结果），必须在 runOne 里逐文件设置
    // 拒绝 http(s): / //host / data: —— 全量跑不联网，读不到就返回 false
    // 其余：joinPath(dir, url) → readFile → appendSlice
}
```

- 每个文件 `runOne` 开始时 `bridge.setFrameLoader(&dir_ctx, &frameLoader)`，文件结束清掉（或直接留着改 ctx）。
- 目录令牌怎么传：`ctx` 指向一个栈上的 `struct { dir: []const u8, buf: [4096]u8 }`，`runOne` 栈上分配，
  在 `runOne` 返回前一定还有效（加载是同步的，不等 setTimeout）。
- 读不到时打一行 `L <case> FRAME-MISS <url>`，便于统计「到底是缺文件还是没接线」。

### 3.5 失败语义（明确，不猜）

拿不到内容 → **不发 `load`**，用例继续 `timeout`。理由：真浏览器的 `load` 只在成功时发，
发一个假 `load` 会让用例从 `timeout` 变成 `assert_equals` 失败，反而掩盖「文件没读到」。
留痕靠 `FRAME-MISS` 行与 `__stats.frameMiss`。

## 4　改动清单（估）

| 文件 | 改动 | 量 |
|---|---|---|
| `src/js/bridge.zig` | `FrameLoaderFn` + `setFrameLoader` + `__zf_frame_fetch` 原生函数 + `__frameStart` + 触发点 2 处 + `__frameLoad` 加 mime 参数 + `createElement` 一行 | ~45 行 |
| `tools/wpt_run.zig` | `frameLoader` 回调 + `runOne` 里设置/清理 + `FRAME-MISS` 行 | ~35 行 |
| 文档 | `TODO.md` 工单改判据与成本、基线 §18 记一次 | — |

不动：`canvas.h`（41 个符号不变）、`fun_host`（27 回调不变）、`frames.zig`、`litehtml_adapter.cpp`。
编译 1 次 + 全量 1 次（实测全量约 2.5 分钟）。

## 5　验收判据（可量化，先写死后测）

1. `Document-createElement-namespace.html` 的 **40 条 `timeout` 必须归零**（`fail` 允许，`timeout` 不允许）。
2. 该文件 `pass ≥ 20 / 51`（当前 11）。分档：html+xhtml 那 20 条应当全过；xml+svg 看 §3.3 是否落实。
3. 全量 `rate` 从 64.62% 至少 +1.6 个百分点（40/2374 = 1.68%）。**若 rate 没动但 timeout 归零，
   说明只是把 timeout 换成了 fail，要如实写进文档，不许当成"修好了"。**
4. 其它 39 个文件的 timeout 数不得增加（36 条散在 `MutationObserver` / `moveBefore-*` / `fullscreen-*`，
   那些是别的原因，本工单不碰）。

## 6　不做（非目标，写下来免得越界）

- 网络抓取：`http(s)://` 一律拒绝，WPT 全量跑不联网。
- `postMessage` / 独立 realm / `srcdoc`：T7-F-A 的取舍已写死在文档里，不在本工单翻案。
- 嵌套 iframe（帧内的帧）：`__adoptFrameTree` 建的子文档是 JS 侧对象，再嵌一层要新一套触发点，0 条用例需要。
- 把 `frames.zig` 的上屏路径接进 WPT：WPT 判分不看像素，接进去只是白烧 CPU。

## 7　开工顺序（与 T7-W-B 的关系）

`T7-W-B` 已完成（记录器 11,005→264）。本工单排第 2，做完之后 `__missing` 榜上 `content`（5 次）、
`contentWindow` 之类若与 iframe 相关，会随这 40 条从「读不到就记一笔」变成「读到就不记」，
届时榜面可能再降一点——**这不是把数字做好看，是同一个被测对象的两种状态**，要在文档里分开记。
