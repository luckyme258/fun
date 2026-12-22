# T26 第一件：prelude 255 KB 到底有多少能被 bytecode 省掉

> **行号基线**：2026-12-22 / `HEAD 55bb16f`，行号由 `anchor_check.py` 重算（表：`T26-锚点.csv`）。
> 引用以**符号名**为准，数字只作当日定位。实测漂移：`bridge.zig` 注册块 6419→**6435**、`install` 6414→**6429**（J2 的 qpc extern 下移 16 行）；`script.zig` 全线 **+12**（`JS_NewRuntime` 144→**156**、`isNonJsType` 395→**421**、`bridge.install` 调用 157→**169**）。`page.zig` 未漂移。
> 本文数字若与代码不符，**以符号为准并以脚本重算**，不要手改数字。

> 抽取口径可复跑：`bridge.zig:37` 是 `pub const Prelude =`，**38..6047** 是 JS 正文（每行以 `\\` 开头），6048 是 `;`。
> `analyze_prelude.py` 去 `\\` 后按 `\n` 拼接 → `prelude_extract.js`。**实测 6,010 行 / 261,118 字节（255.0 KB）/ UTF-8 290,125 字节**，首行 `(function(){`，末行 `})();`。
> 即：整段 prelude 是**一个 IIFE**，`[js] install=` 那 35~120 ms 就是"建 context + 跑这一个 IIFE"。

---

## ① 反 bytecode 构造：**0 处**

| 模式 | 命中 | 判定 |
|---|---:|---|
| `eval(` | **0** | — |
| `new Function(` | **0** | — |
| `Function(`（裸） | **0** | — |
| `with(` | **0** | — |
| `import(` | **0** | — |

正则：`(?<![\w.$])eval\s*\(` / `new\s+Function\s*\(` / `(?<![\w.$])Function\s*\(` / `(?<![\w.$])with\s*\(` / `(?<![\w.$])import\s*\(`，对 `prelude_extract.js` 全文，0 命中。

**所以"D 命中一处，省下来的是 0"这条判据在这份 prelude 上不成立——因为它一处都没命中。** 这是本轮最省事的结论：T26-A 没有被这条否掉。

（顺带把机制说清，避免以后拿这条误伤别处：`with` 与直接 `eval` 在 QuickJS 里**照样能编译成字节码**，它们破坏的是"作用域语义与编译期可判定性"，不是"可序列化性"。真正会 CANNOT 序列化的是把 C 函数/宿主对象塞进待写对象图，见 ③枚末。）

---

## ② 692 个函数，闭包占多少；bytecode 能否整体还原

### 2.1 实测结构

| 指标 | 数值 |
|---|---:|
| `function` 声明 | **692** 处 |
| 箭头 `=>` | **0** 处 |
| `(function(` 形态 | 18 处 |
| 花括号深度 0（顶层）内的 function | 1（就是那层 IIFE） |
| 深度 1 内的 function | 396 |
| 深度 ≥2 的**嵌套** function | 296 |

最大的 7 个函数（按花括号配对算体量）：`matchCompound` 9,251 B(`bridge.zig:3212`)、`parseCompound` 6,295 B(`:3002`)、匿名 4,698 B(`:3884`)、`makeTreeWalker` 4,594 B(`:5291`)、`__xmlParse` 4,268 B(`:5812`)、`__ctState` 3,936 B(`:2326`)、`parseHTML` 3,881 B(`:1545`)。全部 function 体量合计 502,907 B（含相互嵌套、重复计，仅供看权重分布）。

### 2.2 quickjs.c 证据：闭包不写捕获值

- 序列化分发只认编译产物：`case JS_TAG_FUNCTION_BYTECODE: if (!s->allow_bytecode) goto invalid_tag; JS_WriteFunctionTag(...)`（`quickjs.c:39601-39607`）。
- `JS_WriteFunctionTag`（`quickjs.c:39266`）写入的字段是：flags / `is_strict_mode` / `func_name`(atom) / `arg_count` / `var_count` / `defined_arg_count` / `stack_size` / `var_ref_count` / `closure_var_count` / `cpool_count` / `byte_code_len`（`39276-39297`）。
- **closure_var 表只写元数据**（`quickjs.c:39320-39331`）：
  ```c
  for(i = 0; i < b->closure_var_count; i++) {
      JSClosureVar *cv = &b->closure_var[i];
      bc_put_atom(s, cv->var_name);
      bc_put_leb128(s, cv->var_idx);
      flags: closure_type / is_const / is_lexical / var_kind
      bc_put_leb128(s, flags);
  }
  ```
  **一个捕获值都没有写进文件**——只有名字、槽位号、限定符。
- vardefs 同样只有元数据：`var_name` / `scope_level` / `scope_next` / flags(+`is_captured` / `var_ref_idx`)（`quickjs.c:39298-39319`）。
- 嵌套函数走常量池：`for(i = 0; i < b->cpool_count; i++) JS_WriteObjectRec(s, b->cpool[i])`（`quickjs.c:39335-39338`），每个嵌套函数是独立的一条 `BC_TAG_FUNCTION_BYTECODE` 记录。

### 2.3 结论（能/不能）

**能整体还原。** 不存在"连捕获环境一起序列化"这回事：bytecode 里只有函数体 + 名字/槽位元数据，捕获关系在**运行期创建闭包时**按作用域链重新绑定。

**但由此得一条硬结论**：`JS_EvalFunction` 仍必须把那个 IIFE **执行一遍**，692 个函数对象、69 张常量表都在 exec 阶段建。**bytecode 省的是 parse+codegen，不是 exec。** 这条直接决定 ④ 的口径。

**另一条硬约束**：只能序列化"编译产物"。把**已经执行出来**的函数对象交给 `JS_WriteObject`，会落到 `JS_TAG_OBJECT` 分支，`p->class_id` 不在白名单（ARRAY/OBJECT/ARRAY_BUFFER/SAB/REGEXP/DATE/NUMBER/STRING/BOOLEAN/BIG_INT/MAP/SET/typed array）里 → `JS_ThrowTypeError(ctx, "unsupported object class")`（`quickjs.c:39677`）。所以缓存必须写 `JS_EVAL_FLAG_COMPILE_ONLY` 直接返回的那个值，**不能先 eval 再写**。

---

## ③ `__zf_*` 在 prelude 里怎么被引用：**全是全局查名**

实测（`zf_audit.py`）：`__zf_*` 出现 **32 次 / 20 个不同名**。

| 形态 | 次数 | 例 |
|---|---:|---|
| 裸调用 `__zf_x(...)` | **28** | `__zf_setattr(this.__p,'style',s)`（`bridge.zig:119`）、`__zf_append_child(this.__p, n.__serialize())`（`:387`） |
| 属性调用 `g.__zf_x(...)` | 1 | — |
| `typeof __zf_x === 'function'` 守卫 | 2 | `:2705`（`__zf_computed`）、`:5660`（`__zf_frame_fetch`） |
| 注释里提到 | 1 | `:909` |

- **0 处** `var f = __zf_x` 这类"把 C 函数赋给局部再被内层捕获"的写法。注册 22 个（`bridge.zig:6435-6456`），prelude 用到 20 个；**注册了但 prelude 未引用：`__zf_append`、`__zf_now`**（按名改签名/删注册前先查这两处，别处可能用）。
- 反查无遗漏：`prelude 引用了但未注册` = 无。

编译层面证据：裸标识符在函数内解析不到局部/外层函数作用域时，编译器发 `OP_get_var` + atom（`quickjs.c:34185`，执行侧 `19115 CASE(OP_get_var)`）；`add_closure_var`（`34027`，调用点 `34098`）只在命中**外层函数作用域变量**时才建 closure_var 条目。全局名不产生 closure_var。

→ **结论**：反序列化后仍按名字查全局对象，每次调用一次属性查找。单页 32 次，成本 µs 级，**不是收益黑洞**。
→ **你担心的那条（C 函数当自由变量捕获，bytecode 还原后槽位指向什么）在这份 prelude 里不存在**。但 ②2.3 那条仍然成立：一旦把"注册后的全局对象/C 函数"当值写进缓存，就是 `unsupported object class`。所以缓存只存编译产物，不存全局快照。

---

## ④ 「可省 / 不可省」三份字节

| 类别 | 行数 | 字节 | 占比 | bytecode 效果 |
|---|---:|---:|---:|---|
| **纯 JS 逻辑**（函数体） | 5,672 | **246,984** | **94.6%** | parse 省、exec 不省 |
| **声明性**（class 体 + 顶层对象/数组字面量表） | 338 | **14,134** | **5.4%** | parse 省、exec 不省（表要在运行期建出来） |
| **动态构造**（`eval`/`new Function`/`with`） | 0 | **0** | **0%** | — |
| 合计 | 6,010 | 261,118 | 100% | |

声明性明细：4 个 `class` 体合计 455 B；65 个字面量表合计 13,679 B。最重的 5 张表：`IMPL_PROTO` 2,698 B(`bridge.zig:4325`)、`sel` 1,768 B(`:5049`)、`types` 1,087 B(`:3645`)、`DOM_NAMES` 1,053 B(`:59`)、`target` 731 B(`:4984`)。

### 判据回应

- **可省字节 = 100%**（动态构造 0 处），远高于你设的 50% 线。按字面判据，T26 不需要从"35 → 5"降级成"35 → 25"。
- **但这是字节口径，不是时间口径。** 字节 100% 可 parse，不等于时间省 100%：IIFE 的 exec（建 692 个函数、69 张表、初始化 `g.__logs`/`g.__byPtr`/`g.__stats`）**任何方案都不省**。
- 时间上目前**没有任何实测**：`[js] compile_us` / `[js] exec_us` 都不存在（`script.zig:364` 只有 `rt=` 与 `install=`，而 `install=` 把 22 次 `defineFn` 和 prelude eval 混成一段）。所以"35 ms → X ms"里的 X **收益未知，需 1 号 加埋点后确认**（规格见 `T26-埋点规格.md`）。
- 可证伪的界（现在就能说死）：exec 段的下界 = 建 692 个函数对象 + 69 张表；收益上限 = 全部 parse 成本。谁落在中间，只有埋点能给。

---

## 附：本件用到的脚本与产物

| 文件 | 用途 |
|---|---|
| `prelude_extract.js` | 261,118 B，去 `\\` 后的 prelude 正文（后续 AST/正则复核都读它） |
| `analyze_prelude.py` | 抽取 + 反 bytecode 构造扫描 + 函数/嵌套统计 + 最大函数排序 |
| `split_prelude.py` | 声明性/纯逻辑字节切分（花括号配对 + 深度判定） |
| `zf_audit.py` | 注册表 vs 引用表对账，输出未引用/未注册 |
| `prelude_log.txt` / `split_log.txt` | 原始输出留档 |
