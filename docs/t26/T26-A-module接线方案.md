# T26-A：module 接线方案（行号级）

> **行号基线**：2026-12-22 / `HEAD 55bb16f`，行号由 `anchor_check.py` 重算（表：`T26-锚点.csv`）。
> 引用以**符号名**为准，数字只作当日定位。实测漂移：`bridge.zig` 注册块 6419→**6435**、`install` 6414→**6429**（J2 的 qpc extern 下移 16 行）；`script.zig` 全线 **+12**（`JS_NewRuntime` 144→**156**、`isNonJsType` 395→**421**、`bridge.install` 调用 157→**169**）。`page.zig` 未漂移。
> 本文数字若与代码不符，**以符号为准并以脚本重算**，不要手改数字。

> 结论先摆死：**GitHub 那 6 个脚本今天一个都没跑起来**，不是慢。`isNonJsType()`（`script.zig:421-432`）把 `"module"` 归入可执行 JS，`evalNul()` 用 `JS_EVAL_TYPE_GLOBAL`（`script.zig:113` 栈路径、`:118` 堆路径）喂进去 → `import` 在 global 脚本里是 `SyntaxError`。fun 侧 `SetModuleLoaderFunc|JS_EVAL_TYPE_MODULE|ResolveModule|JS_ReadObject|JS_WriteObject|COMPILE_ONLY` **全 0 命中**（grep `E:\codes\fun\src`）。

---

## 1 接线点（按调用顺序，给位置不给代码）

| 步骤 | 位置 | 动作 | 依据 |
|---|---|---|---|
| 1 | `JS_NewRuntime`（`script.zig:156`）之后、`JS_NewContext`（`:162`）之前，即插在 `JS_SetMaxStackSize`（`:159`）与 `JS_SetInterruptHandler`（`:161`）之间 | `JS_SetModuleLoaderFunc(rt, normalize, loader, opaque)` | 运行时级，必须在任何 module 编译**之前**注册；`quickjs.h:1270-1282` |
| 2 | 同一函数体内 | `opaque` 挂 `{ import_map, cache_dir, budget }` | loader/normalizer 只有这一个上下文入口 |
| 3 | `script.zig:421-432` `isNonJsType()` | 保持 `"module"` 在"非禁用"名单里不变 | 它只判"要不要跑"，不判"按哪种类型跑" |
| 4 | `script.zig:106-122` `evalNul()` | 增加模块分支：`type="module"` 走 `JS_EVAL_TYPE_MODULE`，classic 仍走 `JS_EVAL_TYPE_GLOBAL` | 现在两种类型共用 `JS_EVAL_TYPE_GLOBAL`，这是 SyntaxError 的根因 |
| 5 | `evalAs()`（`script.zig:234`）/ `runAll()`（`script.zig:305`）的调用点 | `type="module"` 的 `<script>` 延迟到文档解析完再跑（`defer` 语义），且 **inline module 与 external module 都要走 loader** | module 是延迟执行；现在按 classic 顺序立刻 eval |

**注意 4 会牵动 `:421-432` 的白名单口径**：`isNonJsType` 的语义是"白名单之外不跑"，`"module"` 已在白名单内，所以第 4 步只需在 `evalNul` 的 flags 上分流，**不要动 `isNonJsType`**，否则 `type=module` 会被整块跳过，问题从"跑错"变成"不跑"。

---

## 2 normalizer 契约（裸名到底返回什么）

签名：`char *(*JSModuleNormalizeFunc)(JSContext *ctx, const char *module_base_name, const char *module_name, void *opaque)`（`quickjs.h:1219-1226`）。

默认实现（不注册 normalize 时）：`js_default_module_normalize_name`（`quickjs.c:30916`）——**说明符不以 `.` 开头就原样返回**（`30921-30923`：「if no initial dot, the module name is not modified」）。所以 `"react"` 会被当文件名往下传，这是必须自己接管的原因。

本方案的 normalize 规则，三条，无例外：

1. `module_name` 以 `./` 或 `../` 开头 → `urljoin(module_base_name, module_name)`，返回绝对 URL。
2. 不以 `.` 开头（裸名）→ 查 **import map**：
   - 命中 → 返回该键对应的 URL（`07_GitHub.html` 里 9 条键的右值就是绝对 URL）；
   - **未命中 → 返回 NULL**。
3. 返回 NULL 的后果是确定的：`js_host_resolve_imported_module` 走到 `JS_ThrowReferenceError(ctx, "could not load module '%s'", cname)`（`quickjs.c:31126`），整次 eval 抛异常。

**不许做"裸名当相对路径兜底"**：那会把 `"react"` 变成 `https://github.githubassets.com/assets/react`，loader 再 404，错因被掩盖成网络错误。

---

## 3 loader 契约

签名：`JSModuleDef *(*JSModuleLoaderFunc)(JSContext *ctx, const char *module_name, void *opaque)`（`quickjs.h:1227-1233`）；带 import attributes 时用 `JSModuleLoaderFunc2`（`:1260-1268`）。

实现顺序（每步失败都返回 NULL 且不改状态）：

1. `module_name` 已经是 normalizer 产出的绝对 URL → 算缓存键 `sha256(URL + 字节)`，先查缓存。
2. 未命中 → 取源码（`src/net/script.zig:117` 的 `load`，`budget_ms=3000` 闸门不动）。
3. `JS_Eval(ctx, src, len, url, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY)`。
4. 返回 `JS_VALUE_GET_PTR(module_value)`。

**第 3 步有一个必须知道的陷阱**（`quickjs.c:38725-38731`）：

```c
if (m) {
    m->func_obj = fun_obj;
    if (js_resolve_module(ctx, m) < 0)     /* 注释原文：Could add a flag to avoid resolution if necessary */
        goto fail1;
    fun_obj = JS_NewModuleValue(ctx, m);
}
```

**`IDENT: COMPILE_ONLY` 对 module 并不等于"只编译不解析"**：它在编译后**立刻 resolve 整张依赖图**，而 resolve 会回调你的 normalizer + loader 递归加载每个依赖。也就是说：

- 一个 module **无法单独编译**，必须在整图可加载的前提下编译；
- 编译一个文件 = 顺带把它的依赖全部编译一遍（递归进 loader）；
- 这就是为什么"只缓存 core.js 一个"从机制上不成立（数据侧见 `T26-module与RCE-附页.md` §1.3：core 静态依赖 5 个外部模块）。

---

## 4 import map 实现（这台机器得自己造）

`third_party\quickjs` 全目录 grep `import map|importmap|import_map` **0 命中**——引擎没有这层，必须在 fun 侧实现。

- 解析点：文档 `<head>` 内 `<script type="importmap">` 的 JSON 体；`07_GitHub.html` 实测 9 条键：`@github/wp-runtime`、`react`、`react-dom`、`react-dom/client`、`react-is`、`react/compiler-runtime`、`react/jsx-dev-runtime`、`react/jsx-runtime`、`scheduler`，右值全是 `https://github.githubassets.com/assets/xxx.js`。
- 时机：必须在**第一个 module 脚本 eval 之前**建好 map（`<script type=importmap>` 在规范里就必须出现在任何 module 之前）。
- 作用域：只对**裸名**生效（规则 2.2），相对名一律不走 map。
- 存储：`Atom(裸名) → []const u8(URL)`，随 context 存活；不进 bytecode 缓存（map 是页面级事实，不是脚本内容）。

---

## 5 `react-router/dom` 断在哪一步、断成什么样

**断点位置**：normalize 规则 2.2 未命中（那份 9 键 map 里没有 `react-router/dom`）→ 返回 NULL → `quickjs.c:31126` 抛 `ReferenceError: could not load module 'react-router/dom'`。

**失败粒度：整块，不是逐条。** 证据链：
- `js_resolve_module` 失败 → `JS_ResolveModule` 里 `js_free_modules(ctx, JS_FREE_MODULE_NOT_RESOLVED); return -1;`（`quickjs.c:38840-38845`）——**已解析的模块一起回滚**；
- 动态导入路径同样：`js_dynamic_import_job` 里 `if (js_resolve_module(ctx, m) < 0) { js_free_modules(...); goto fail; }`（`32211-32214`）；
- 编译期同样：`js_resolve_module` 失败 → `js_unresolve_modules` + `js_free_module_def` + `JS_EXCEPTION`（`38730-38738`）。

所以 `core.js` → `react-core.js` → `react-router/dom` 这条链一断，**core 那一整块也执行不了**，不是"其他 import 照跑，少一个 RouterProvider"。

**处置**：先确认该映射是否在 200 KB 之后（存档只有前 200 KB，只看到一份 importmap，标为**待验**）；若不补映射，GitHub 的 module 路径必须整条排除出 T26 收益估算。

---

## 6 计算型动态导入：明确写死"无法预编译"

- `core-31ac…js`：`import(` 出现 **0** 次。
- `react-core-01137c761d65cafb.js`：**1** 次，偏移 `222730`，形态 `await import(e.module)`（react-router 的 lazy route 模块名在运行期才确定）。

结论，不留余地：

1. **这条路径无法预编译**——模块名是运行期变量，编译期不存在，`JS_WriteObject` 不可能把它写进缓存。
2. 它在**执行到**时才触发 `js_dynamic_import_job`（`quickjs.c:32190` 起），走 normalizer+loader；无 loader 时抛 `ReferenceError`（`31126`），有 loader 但 map 未命中同样抛。
3. 它**不使已缓存的静态 bytecode 失效**：静态闭包照旧可缓存可复用；失效的只是"全站脚本 100% 可预编译"这个说法。

---

## 7 缓存键（与图绑定，不是与页绑定）

```
key = sha256( resolved_url + "\0" + source_bytes ) ⊕ qjs_version(0.18.0) ⊕ bc_version(30) ⊕ compile_flags
```
- `compile_flags` 必须含 `JS_EVAL_TYPE_MODULE`（与 classic 的产物**不可互换**，读回时 `JS_READ_OBJ_BYTECODE` 不校验类型，混用会静默跑错）。
- 一份缓存**只存单个文件**，但**读回时必须整图可解析**：`BC_TAG_MODULE` 只存 `req_module_entries` 的**名字**（`quickjs.c:39366-39375`），读回后 `JS_EvalFunction` 会再次按名字回调 loader → 依赖不在缓存/网络里，一样 `could not load module`。
- 因为 `COMPILE_ONLY` 会递归编译依赖（§3），落盘一次 `core.js` 实际会把整图一并产出，**缓存目录必须按 URL 分文件存，不许打包成一个"页面 bundle"**（否则跨页复用率归零，见附页 §1.3 的 1.0% 去重结论）。

---

## 8 失败模式速查

| 现象 | 根因 | 行号 |
|---|---|---|
| `SyntaxError: unexpected token 'import'` | module 被当 classic 跑 | `script.zig:421-432` + `:113`/`:118` |
| `ReferenceError: could not load module 'react'` | 未注册 loader / normalizer 未接管裸名 | `quickjs.c:31126` |
| `could not load module 'react-router/dom'`，整块失败 | map 缺键 → normalize 返回 NULL | `quickjs.c:31126` + `38840-38848` |
| 编译单个文档就把整站脚本拉一遍 | `COMPILE_ONLY` 对 module 立刻 resolve 全图 | `quickjs.c:38725-38731` |
| 读回 cache 仍报 could not load module | 只存了一个文件，依赖缺失 | `quickjs.c:39366-39375`（只存名字） |
| 缓存读回后行为与源码不一致且不报错 | classic/module 的 bytecode 混用，或版本/flag 未入键 | `quickjs.h:1329-1334`（`JS_READ_OBJ_BYTECODE` 不校验来源类型） |

---

## 9 与 T26-A（prelude）的关系

prelude 是 **classic + 单 IIFE + 0 处动态构造**（`T26-prelude-可省字节分析.md` ①②），它的缓存**不需要 loader、不需要 import map、不需要整图**——这条链路和本文件的 module 接线是**两套独立机制**：

- prelude 缓存：进程级一份，键 = sha256(源码)+版本+flags，**先做**（收益靶心 255 KB，且不依赖网络与站点）；
- module 缓存：页面级、图级、依赖 loader+map，**后做**，且 GitHub 这一行在 `react-router/dom` 映射验证前**不能计入收益**。

两条都不许写成"顺带一起做"：prelude 走 `COMPILE_ONLY`(GLOBAL) + `JS_WriteObject(BYTECODE|STRIP_SOURCE)`；module 走 `COMPILE_ONLY`(MODULE) + `JS_WriteObject(BYTECODE|STRIP_SOURCE)` + `JS_ResolveModule`，flags 不同、失效条件不同、失败模式不同。
