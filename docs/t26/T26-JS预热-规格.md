# T26 JS 预热 / 预处理规格

> 主线：**JS 避不开，那就让它启动快。** T25（判 full/read/off）已降级为备选，归档在 `t25_profile\`。
> 本文所有数字都可追到文件行号或实测 CSV；**没有量到的收益一律写"未知，需 1 号 埋点"**，不写"应该会快"。

---

## 1. 现状：fun 现在怎么跑 JS（四问，带行号）

> **行号基线**：2026-12-22 / `HEAD 55bb16f`，行号由 `anchor_check.py` 重算（表：`T26-锚点.csv`）。
> 引用以**符号名**为准，数字只作当日定位。实测漂移：`bridge.zig` 注册块 6419→**6435**、`install` 6414→**6429**（J2 的 qpc extern 下移 16 行）；`script.zig` 全线 **+12**（`JS_NewRuntime` 144→**156**、`isNonJsType` 395→**421**、`bridge.install` 调用 157→**169**）。`page.zig` 未漂移。
> 本文数字若与代码不符，**以符号为准并以脚本重算**，不要手改数字。

### Q1 JSRuntime / JSContext 何时创建？——**每页一次，进程级零复用**

| 事实 | 位置 |
|---|---|
| `JS_NewRuntime()` | `src/js/script.zig:156`（在 `Script.init` 内） |
| `JS_SetMaxStackSize(rt, 4MB)` | `script.zig:159` |
| `JS_SetInterruptHandler(rt, onInterrupt)` | `script.zig:161` |
| `JS_NewContext(rt)` | `script.zig:162` |
| `JS_FreeContext` / `JS_FreeRuntime` | `script.zig:186-187`（`deinit`） |
| 创建点 | `src/page/page.zig:209` `self.script = script_mod.Script.init(self.doc)`，在 `runScripts()`（`page.zig:189`）里 |
| `runScripts` 触发 | `page.zig:108`（`Page.load` 内）、`src/main.zig:1191` |

**结论**：一次文档加载 = 一个 Runtime + 一个 Context，退出即销毁。**没有任何进程级或跨页复用。**

### Q2 脚本怎么进引擎？——**源码直喂 `JS_Eval`，全程无编译产物**

`evalNul()`（`script.zig:106-122`）把源码补 `\0` 后直接：
```zig
return c.JS_Eval(ctx, &buf, src.len, filename.ptr, c.JS_EVAL_TYPE_GLOBAL);   // script.zig:113
```
堆路径同形（`script.zig:118`）。**没有 `JS_EVAL_FLAG_COMPILE_ONLY`，没有 `JS_WriteObject`，bytecode 从未产生过。**

> 顺带一个实测坑（源码注释已记）：`input_len` 在这版构建里按 strlen 走，所以统一补 `\0`，别信长度参数。

### Q3 内建对象怎么注册？——**每次建 context 全量重跑，这就是纯预热成本**

`bridge.install(ctx, doc)`（调用点 `script.zig:169`，实现 `bridge.zig:6429`）：

1. 逐个注册 **22 个 `__zf_*` C 函数**（`bridge.zig:6435-6456`：`__zf_append`、`__zf_replace`、`__zf_hit`、`__zf_rect`、`__zf_computed`、`__zf_nav` …）；
2. 写 `__fun_url` 全局（`bridge.zig:6460`）；
3. **`JS_Eval(ctx, Prelude.ptr, Prelude.len, "prelude.js", JS_EVAL_TYPE_GLOBAL)`**（`bridge.zig:6469`）。

`Prelude` 定义在 `bridge.zig:37（正文 38..6047）`，实测 **6003 行 JS / 255.0 KB**（`t26_jswarm\measure_prelude.py` 量的），含 **229 个 function/箭头函数行**：DOM shim、`DOMException`、事件、`getBoundingClientRect` 换算、`document`/`window`/`location` 门面。

**仓库自己已经记了这笔成本**（`page.zig:194-199` 注释）：
> 建 QuickJS 运行时 + eval 5900 行 prelude 是每页 **35~120 ms** 的固定成本（2026-12-22 实测：无脚本页 script 段 **120.3 ms**）

所以 T26 的靶心**不是站点脚本，是这 255 KB shim**——462 个站点的脚本加起来都没有它大（见 §3）。

### Q4 有没有跨页/跨会话缓存？——**一个都没有**

- 外链脚本：`src/net/script.zig:117` `pub fn load(...)` 每次走网络，`Budget` 只管闸门（`budget_ms=3000`、单脚本字节上限），**没有任何 cache 结构**；
- 脚本源码：`script.zig` `runAll` 里 `defer loader.free(...)`，用完即还；
- 编译产物：不存在（见 Q2）；
- context 状态：不存在（见 Q1）。

### Q5（顺带发现，影响 bytecode 方案）`type="module"` 被当 classic 跑

`script.zig` 顶部注释写"type=\"module\" / 非 JS 类型：没有 import 解析，跳过"，但 `isNonJsType()` 的白名单把 `"module"` 算作 JS（`script.zig:421`）→ 模块脚本进 `JS_Eval(..., JS_EVAL_TYPE_GLOBAL)`，遇 `import`/`export` 必抛 SyntaxError。

实测对上了：`jswarm_sites.csv` 里 **GitHub 的 6 个脚本全是 module、内联 0 字节**。**这条不修，GitHub 的 bytecode 预热等于给废码预热**；修的话走 `JS_ReadObject` + `JS_ResolveModule`（`quickjs.h:1340-1342`），不是 classic 路径。

---

## 2. QuickJS-ng bytecode 复用能力核查

**用的是仓库自带的 quickjs-ng：`QJS_VERSION 0.18.0`**（`third_party/quickjs/quickjs.h:1511-1514`），字节码格式版本 **`BC_VERSION 30`**（`third_party/quickjs/quickjs.c:38987`）。

### 2.1 结论

| 问题 | 结论 |
|---|---|
| 能不能把编译结果存下来重放？ | **能**。`JS_Eval(COMPILE_ONLY)` → `JS_WriteObject(JS_WRITE_OBJ_BYTECODE)` → `JS_ReadObject` → `JS_EvalFunction` 全链路齐备 |
| 能不能**跨进程**用（落盘再读）？ | **能，有条件**：同一 QJS 版本 + 同一编译配置 + 同一 eval flags。字节码里**没有指针**（见 2.3） |
| 版本升级后旧 bytecode？ | **能检测**：`BC_VERSION` 不匹配直接抛错（见 2.4）——**不是静默**；但**不能只靠它**，见 2.5 |
| 有没有坑？ | **有，两条致命**：C 函数不可序列化；`JS_ReadObject` 吃的是**可信输入**，缓存可被篡改 = 任意代码执行（见 2.6） |

### 2.2 API（照抄即可）

```c
/* quickjs.h:454-459, 1319, 1325, 1329-1339 */
#define JS_EVAL_FLAG_COMPILE_ONLY (1 << 5)
#define JS_WRITE_OBJ_BYTECODE     (1 << 0)   /* allow function/module */
#define JS_WRITE_OBJ_STRIP_SOURCE (1 << 4)   /* do not write source code information */
#define JS_WRITE_OBJ_STRIP_DEBUG  (1 << 5)   /* do not write debug information */
uint8_t *JS_WriteObject(JSContext *ctx, size_t *psize, JSValueConst obj, int flags);
#define JS_READ_OBJ_BYTECODE      (1 << 0)
#define JS_READ_OBJ_ROM_DATA      (1 << 1)   /* run bytecode from 'buf' if possible, keep it alive */
JSValue  JS_ReadObject(JSContext *ctx, const uint8_t *buf, size_t buf_len, int flags);
JSValue  JS_EvalFunction(JSContext *ctx, JSValue fun_obj);   /* 只用于读回来的 script/module */
```

流程：
```
JS_Eval(ctx, src, len, "prelude.js", JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY)  → fn
JS_WriteObject(ctx, &size, fn, JS_WRITE_OBJ_BYTECODE)                                  → bytes 落盘
—— 下次启动 ——
mmap(bytes) → JS_ReadObject(ctx, bytes, size, JS_READ_OBJ_BYTECODE | JS_READ_OBJ_ROM_DATA) → fn2
JS_EvalFunction(ctx, fn2)                                                              → 执行
```
`ROM_DATA` 可以直接在**只读映射**上跑（`quickjs.h:1330`），不必拷贝，省一次 255 KB 内存拷贝。

### 2.3 为什么能跨进程（证据，不是推测）

- atom 入盘写的是**索引**，不是地址：`bc_put_atom()`（`quickjs.c:39122-39135`）把 atom 转成 `idx` 后 `bc_put_leb128`；表在 `bc_atom_to_idx`（`quickjs.c:39100-39115`）里现建。
- 标识符字符串以字符串 tag 序列化：写 `BC_TAG_STRING` + `JS_WriteString`（`quickjs.c:39581-39586`），读侧 `BC_TAG_STRING` → `JS_ReadString`（`quickjs.c:40911-40919`）。
- 所以盘上只有「字节码 + 字符串表 + 常量」，**没有一律指针/对象地址**。跨进程、跨机器同架构都成立。

### 2.4 版本失效：会报错，不静默

```c
bc_put_u8(s, BC_VERSION);                                   // quickjs.c:39724  写头
if (v8 != BC_VERSION) {                                     // quickjs.c:41015  读时校验
    JS_ThrowSyntaxError(s->ctx, "invalid version (%d expected=%d)", v8, BC_VERSION);
```
旧 bytecode 喂给新引擎 → **抛 SyntaxError**，`JS_ReadObject` 返回异常，宿主能捕获。这一层是安全的。

### 2.5 但版本键**必须**自己带（`BC_VERSION` 不够）

`BC_VERSION` 是**格式**版本，`0.18.0 → 0.18.1` 这种补丁升级**不一定**改它，而内建实现可能变（`Array.prototype` 行为、正则引擎、`dtoa` 舍入）。这类不一致**不会报错**，只会算错。

→ **缓存键必须同时含 `QJS_VERSION_MAJOR.MINOR.PATCH`（0.18.0）**，且编译配置（`-funsigned-char`、`CONFIG_*`、指针位宽）变化时整条作废。

### 2.6 两条致命约束

1. **C 函数不可序列化**：`__zf_*` 这 22 个 C 函数是 `JS_NewCFunction` 现场注册的，进不了 bytecode。所以只能缓存**纯 JS 的 prelude 与站点脚本**，`bridge.install` 的 22 次注册该做还得做（但这部分只是 `JS_NewCFunction` 22 次，量级 µs 级，不是 255 KB 解析）。
2. **安全**：`quickjs.h:1333` 原文 ——
   > `// IMPORTANT: don't pass untrusted input to JS_ReadObject or JS_ReadObject2`
   bytecode 是**可执行指令流**，不是数据。缓存文件被改一个字节 = 任意代码执行（不需要信任链就会被利用）。
   → 落盘必须带 `内容哈希 + 长度 + 魔数`，读前先校验；哈希不匹配就当 miss 重新编译，**绝不尝试修复**。

---

## 3. 17 站脚本的可预编译性（`jswarm_sites.csv` v2）

### 3.0 口径（v1 被 0 号打回后改，改的是分母）

```
precompile_pct = (clean_inline + clean_ext) / (classic_inline + classic_ext) × 100
                # classic_* 已剔除 type="module"；分母为 0 一律写 n/a，绝不写 0.0
module_precompile_pct = module_clean / module_bytes × 100      # module 单列，不与经典脚本混算
```

两条被写死的判定规则：

1. **分母为 0 写 `n/a`，不写 `0.0`。** v1 里 GitHub 因为"6 个脚本全是外链、内联 0 字节"被算成 `precompile_pct=0.0`，
   而它真实含义是"**分母里没有可直接算的内容**"——写成 0.0 会被读成"完全不可预编译"，与事实相反。
   （v1 的 GitHub 0.0 / CNN 0.0 两个数作废，原因分别见 3.2 / 3.5。）
2. **判定单位是整个 `<script>` 元素，不是语句级。**
   一块 100 KB 的脚本里只要有一处 `eval` / `new Function` / `with`，**整块判为不可预编译**。
   理由：`eval` 与 `new Function` 会捕获调用点的作用域，预编译（换作用域链）后行为可能变；
   **不许做语句级拆分**——那是另一个工程，且正确性无法证明。这条代价很大（见 3.2 的 2 MB 脚本），但必须保守。

### 3.1 修正后的表（内联窗口口径 + 外链真实取回）

外链取样见 `ext_scripts.csv`：181 个唯一 URL，成功 **171**，失败 **10**（7 个 `*.sina.com.cn` DNS 解析失败、
1 个 `githubassets` 读超时、2 个其他 DNS），失败记在 `ext_fail` 列，**不参与分母**。

| 站 | 脚本 | 内联 | 外链取回 | 外链字节 | fail | 模块 | **预编译%** | 模块字节 | **模块%** |
|---|---|---|---|---|---|---|---|---|---|
| 360百科 | 26 | 9 | 16 | 1733552 | 0 | 0 | 13.1 | 0 | n/a |
| 新浪新闻 | 91 | 67 | 11 | 193450 | 7 | 0 | 80.2 | 0 | n/a |
| 腾讯新闻 | 18 | 10 | 8 | 3279695 | 0 | 0 | 18.3 | 0 | n/a |
| 澎湃新闻 | 28 | 3 | 25 | 2211508 | 0 | 0 | 73.3 | 0 | n/a |
| 界面新闻 | 30 | 15 | 15 | 907293 | 0 | 0 | 56.3 | 0 | n/a |
| 财新网 | 48 | 32 | 11 | 970832 | 2 | 0 | 65.1 | 0 | n/a |
| Notion | 53 | 5 | 48 | 2857407 | 0 | 0 | 100.0 | 0 | n/a |
| DeepSeek对话 | 4 | 2 | 2 | 2727668 | 0 | 0 | 61.9 | 0 | n/a |
| 网易新闻 | 11 | 9 | 2 | 68247 | 0 | 0 | 100.0 | 0 | n/a |
| Bing | 19 | 4 | 15 | 48262 | 0 | 0 | 100.0 | 0 | n/a |
| 必应中国 | 19 | 4 | 15 | 48262 | 0 | 0 | 100.0 | 0 | n/a |
| 百度百科 | 3 | 3 | 0 | 0 | 0 | 0 | 100.0 | 0 | n/a |
| 搜狗百科 | 1 | 1 | 0 | 0 | 0 | 0 | 100.0 | 0 | n/a |
| 36氪 | 2 | 2 | 0 | 0 | 0 | 0 | 100.0 | 0 | n/a |
| APNews | 1 | 1 | 0 | 0 | 0 | 0 | 100.0 | 0 | n/a |
| **GitHub** | 6 | 0 | 5 | 508899 | 1 | **6** | **n/a** | 508899 | **100.0** |
| **CNN** | 0 | 0 | 0 | 0 | 0 | 0 | **n/a** | 0 | n/a |

**合计**：经典脚本分母 15,226,289 B，可预编译 8,596,916 B = **56.5%**（v1 那个 97.0% 作废：它只算了内联 180 KB）。

### 3.2 GitHub 那一行现在是什么（0 号点名要的）

6 个脚本全外链、全 `type="module"`，实测取回 5 个 / 508,899 B（第 6 个 `code-view-*.js` 读超时）：

| status | 字节 | module | eval | new Function | with | 顶层 await | 动态 import |
|---|---|---|---|---|---|---|---|
| 200 | 1070 | 是 | 0 | 0 | 0 | 0 | 0 |
| 200 | 461355 | 是 | 0 | 0 | 0 | 0 | 0 |
| 200 | 13098 | 是 | 0 | 0 | 0 | 0 | 0 |
| 200 | 32882 | 是 | 0 | 0 | 0 | 0 | 0 |
| 200 | 494 | 是 | 0 | 0 | 0 | 0 | 0 |
| 0(超时) | 0 | 是 | — | — | — | — | — |

→ 经典口径 `precompile_pct = n/a`（没有经典脚本），**module 口径 100.0%**（508,899 B 全干净）。
→ 但 **这只在"module 能按 module 编译"的前提下成立**：现状 §1-Q5 把 module 当经典脚本 eval，`import`/`export` 必抛错。
**GitHub 的 bytecode 预热前提是先把 module 路径修对**，否则预热的是必然失败的码。

> **修正一条旧数**：T25 `script_census.csv` 记 GitHub `script_total_bytes=279307`，本轮实测 5 个就 508,899 B。
> 差异来自 census 那轮 `githubassets` 抓取失败（并发 6 被 CDN reset）。**census 的 GitHub 脚本量是漏抓的下限，不要再用。**

### 3.3 硬模式：真凶在外链，不在内联

内联侧（180 KB）：`eval` 2 处、`new Function` 0、`with` 0、顶层 `await` 0 → 几乎零阻力。
外链侧（171 个脚本 / 15.55 MB）：**`eval` 30 处、`new Function` 16 处、`with` 10 处、顶层 `await` 0、动态 `import()` 2 处**。

按"整块不可预编译"规则，几个大块直接出局：

| 站 | 字节 | eval | newF | with | 说明 |
|---|---|---|---|---|---|
| 腾讯新闻 | **2,097,152** | 0 | 1 | 2 | **正好等于 2 MB 单脚本上限 → 这是下限，不是真实字节** |
| 360百科 | 849,505 | 0 | 5 | 1 | `quc7.js`（360 自家 SDK） |
| DeepSeek | 1,039,951 | 1 | 0 | 0 | `default-vendors` 一整包，一处 eval 废掉 1 MB |
| 界面新闻 | 388,880 | 1 | 0 | 0 | `agent-pc` |
| 腾讯新闻 | 352,469 | 0 | 1 | 0 | `aria.js` |

→ **"整块保守"这条规则的代价是量化的**：DeepSeek 一处 `eval` 废掉 1.04 MB（占该站分母 38%）、360百科 `quc7.js` 废掉 0.85 MB。
→ 口径修正：所有撞 2 MB 上限的脚本，`bytes` 是**下限**（腾讯那个 2,097,152 就是硬顶值）。

### 3.4 CNN 那行是截断，不是"没有 JS"

`scripts=0`、`note=前200KB未进入脚本区（截断），不代表无JS`。
CNN 停测、wire 1.15 MB 全是围栏/前置脚本，200 KB 窗口里一个 `<script>` 都没进来。**这一行的 n/a 不允许被读成"无 JS"。**

### 3.5 内联占比：为什么"内联 97% 可预编译"救不了多少字节

同 15 站的脚本普查（`t25_profile\script_census.csv`，全页口径）：

| 站 | 内联 | 外链 | 总脚本 | **内联占比** |
|---|---|---|---|---|
| 澎湃新闻 | 35009 | 1701497 | 1736506 | **2.0%** |
| 腾讯新闻 | 33640 | 1592143 | 1625783 | **2.1%** |
| 财新网 | 16462 | 1511376 | 1527838 | **1.1%** |
| 360百科 | 13034 | 1387212 | 1400246 | **0.9%** |
| 新浪新闻 | 101542 | 931042 | 1032584 | 9.8% |
| 界面新闻 | 7722 | 907293 | 915015 | **0.8%** |
| DeepSeek | 4544 | 819200 | 823744 | **0.6%** |

内联可预编译率接近 100%，但它只占脚本字节的 **0.6%–9.8%**。**真正的字节大头是外链**，所以
v1 的 97.0% 是个"分母选错"的数：它衡量的是最容易的一小块。v2 老老实实把外链取回来算，才是 56.5%。

### 3.6 内容去重实测：跨站复用只有 **1.0%**（这条推翻了"公共库大量重复"的假设）

对 171 个成功取回的脚本做 `sha256` 内容去重（不是 URL 去重）：

| 指标 | 值 |
|---|---|
| 有效脚本 | 171 个 |
| 唯一内容 | **157 份** |
| 总字节 | 15,550,485 B |
| 去重可省 | **156,266 B = 1.0%** |
| 重复内容组 | 14 组 |

14 组里最大的一组才是真跨站公共库：

| 字节 | 次数 | 站点 | URL |
|---|---|---|---|
| 112,594 | ×2 | Notion, 澎湃新闻 | `thepaper.cn/_next/static/chunks/polyfills-42372ed130431b0a.js` |
| 36,010 | ×2 | Bing, 必应中国 | `bing.com/rp/G3VPGMHpOxyOyhTxghJRK1oGkc8.gz.js` |
| 1,928 / 1,684 / 1,640 / 709 / 521 / 501 … | 各 ×2 | Bing, 必应中国 | `bing.com/rp/*.gz.js`（12 组） |

**读法（别过度解读）**：
- 12 组是 **Bing 与 必应中国**——同一家公司同一套前端，本质是一站；
- 唯一跨公司的真复用是 **Notion 与 澎湃共用同一份 Next.js `polyfills` chunk**（112 KB）——两个站都用 Next.js 且版本 chunk 哈希一致；
- 除这两类，**17 站之间没有别的内容级重复**（jQuery / React / 埋点脚本各家都是自己打包的，版本串和内容都不同）。

→ **结论：按单脚本内容哈希做缓存键是对的（0 号要求照做），但跨站复用的预期收益按 1.0% 算，不要按"公共库大量重复"估。**
  真正的价值在另外两处：**① 同一站跨页/跨次启动复用同一批脚本**（17 站里 12 站有 5–48 个脚本，重复访问全命中）；
  **② prelude 那 255 KB**（每页必付，与站点无关，§5 方案 A 的靶心）。

## 4. 缓存键与失效

```
key = SHA-256(单个脚本内容) ⊕ QJS_VERSION(0.18.0) ⊕ BC_VERSION(30) ⊕ compile_flags ⊕ build_cfg
```

**键的粒度是「单个脚本」，不是「整页脚本集合」**（0 号 2026-12-22 明确要求）。理由在数据里：新浪一页 **91 个 `<script>` / 67 段内联**（§3.1），按整页算 key → 一页一个 key、命中率≈0，且页内改一个字符全页失效；按单脚本哈希算 → 页内没改的脚本全部命中，跨页与跨次启动也能复用。代价是一页要查 N 次哈希（新浪 91 次），量级 µs。

跨站复用的期望值按 §3.6 实测 **1.0%** 估（唯一真跨站重复：Notion↔澎湃 共用 Next.js polyfills 112 KB）。**别把「公共库大量重复」当设计前提——数据不支持。**

| 组成 | 取值示例 | 少写会怎样 |
|---|---|---|
| 脚本内容哈希 | `sha256(src)` | 站点改了脚本仍命中旧 bytecode → **跑的是旧逻辑** |
| QJS 版本 | `0.18.0`（`quickjs.h:1511-1514`） | 补丁升级后 BC_VERSION 不变 → **静默算错**（§2.5） |
| BC_VERSION | `30`（`quickjs.c:38987`） | 读侧自校验能兜住，但错误变成异常而非 miss，多一次无谓失败 |
| compile flags | `JS_EVAL_TYPE_GLOBAL \| STRIP_SOURCE?` | strict/module 语义不同 → 作用域链不同 → **结果错** |
| 编译配置 | `x86_64 / 8B ptr / CONFIG_*`（`build.zig:459-464`） | 跨架构读旧码 → 未定义行为 |

失效：任一项变 → **整条作废重编**（不做局部修补）。文件头再写 `magic + key + len + crc32`，长度或 crc 不符直接删。

`STRIP_SOURCE` 取舍：开了省体积（prelude 255 KB 里有相当部分是源码），但**异常堆栈就没有源行**——本项目的错误诊断全靠 `err` 文本（`script.zig:captureError`）。**取向：prelude 用 `STRIP_SOURCE`（错误只在开发期关心），站点脚本不 strip**（真站点报错要能定位）。这条属工程权衡，不是实测结论。

---

## 5. 预热时机：两个方案取舍

### 方案 A：进程启动预编译 prelude，落盘复用
启动时（首帧前或首帧后空闲）把 prelude 编译成 bytecode 写盘；页面加载时只 `JS_ReadObject + JS_EvalFunction`。

- 收益落点：省掉 **255 KB 的 parse/compile**。注意 **exec 不会省**——229 个 function 定义、class 构建仍要执行，这部分时间**不变**。
- 代价：首启多一次编译（本来也要编，只是提前）；盘上多 ~几百 KB。
- 风险：**prelude 与 `__zf_*` 注册顺序解耦**——prelude 里若在**顶层**直接调用 `__zf_xxx`（而不是先查 `globalThis`），bytecode 版的执行环境必须先装好 C 函数。`bridge.install` 里注册在前、eval 在后（`bridge.zig:6435-6456`），顺序本来就对，可保持。
- **量到多少？** 现在**没埋点**：`[js] install_us`（`script.zig:364`）把 `JS_NewContext` 和 `JS_Eval(prelude)` **算在一段里**，无法分离。
  → **必须新增 `[js] compile_us`（prelude 编译）与 `[js] shim_us`（prelude 执行）两个点**，否则收益无法验收。**当前收益未知。**

### 方案 B：页面解析时并行预编译 `<script>`
解析到 `<script>` 就后台线程编译，主线程继续布局。

- 收益落点：把**站点脚本**的 compile 挪出关键路径。
- 但 §3.1 已经量了：站点内联总共 ~180 KB / 17 站，单站中位数 ~5 KB，最大单脚本 16.7 KB（新浪）。**在 5 KB 上省 compile，量级是几十 µs —— 对着 35~120 ms 的 prelude 成本，属于噪声。**
- 代价：多线程 = 多 Runtime 或多次进同一 Runtime（QuickJS 的 runtime 不是线程安全的，必须每线程一个 Runtime），复杂度与内存都涨。

**取舍（明确结论）**：**先做 A，不做 B**。理由是靶心在 255 KB shim（页均 35~120 ms），站点脚本只有它的 1/40；B 的复杂度换不来可测收益，且 B 依赖的"外链源码"现在都没有。
**如果 A 落地后 `[js] shim_us` 仍占大头**（说明瓶颈在 exec 不在 compile），那正确的下一步不是 B，而是**方案 C：池化 context**（建一次，跨页 reset 复用）——但 C 会带全局状态泄漏风险，必须先证明 `prelude` 不写持久全局，**本轮不做，记录在案**。

---

## 6. 与 T24-C 的关系（能叠加，且互补）

- **T24-C 是"时间控制"**：`JS_SetInterruptHandler`（`script.zig:161`）+ `g_deadline`（`script.zig:91`），中断是**终止**（`onInterrupt` 返回 -1 → 抛 interrupt → `script.zig` 记 `cutoffs`），不是挂起。
- **T26 是"启动成本"**：减少进入执行前的时间。
- 叠加方式：**预热缩短"进入执行"的时间，预算不变的情况下留给真实执行的时间更多**，被 interrupt 切断的页会更少 —— 两者不冲突，收益方向一致。
- 但要盯一个反作用：`exec_budget_ms = 1500`（`script.zig:69`）从 `runAll` 开始计（`script.zig:310`），**不含 prelude 的 35~120 ms**（那发生在 `Script.init`）。所以**现在的 35~120 ms 是预算之外的裸成本**，预热直接吃到的是这块。
- 可测口径：`[js] wall` 与 `[js] cutoff`（`script.zig:355`）已在。预热前后对比 **同一个 cutoff 比例下的 wall**，才算证明"叠加有效"。

---

## 7. 风险条款与自证

1. **错误是静默的**（这是 bytecode 缓存最危险的地方）：跑出来的结果不对，但不抛异常、不报警。BC_VERSION 只能挡住格式不匹配，挡不住语义漂移。
2. **必须有的自证**（首启一次，落盘前）：
   ```
   编译 prelude → 写 bytecode → 立刻用 bytecode 再跑一遍
   对比两边的可观测结果：
     a) 关键全局是否都存在且类型一致（window/document/location/DOMException…）
     b) 抽样探针脚本在两种 context 下返回值一致（如 getBoundingClientRect 换算、class 名、原型链）
   不一致 → 丢弃缓存 + 记一条 log，退回源码路径
   ```
   比对成本只付一次（每次编译新 bytecode 时），不是每页付。
3. **缓存文件是攻击面**：见 §2.6，必须哈希校验；不许"读失败就猜"。
4. **不许把 cache miss 当错误**：`JS_ReadObject` 返回异常 = miss，重编即可，不能把页面拖死（对齐现有"异常不抛宿主"的口径，`script.zig:15`）。

---

## 8. 可测指标（每个收益必须落到这里，否则不许写结论）

| 指标 | 现状 | 加在哪 |
|---|---|---|
| `[js] compile_us` | **不存在** | `bridge.zig:6469` 前后包一层 QPC |
| `[js] shim_us`（prelude 执行） | 现被 `install=` 吞掉（`script.zig:364`） | `bridge.zig:6469` 后 |
| `[js] rt_us` | 有（`script.zig:364`） | — |
| `[js] exec_us` | 有（`[js] run=`，`page.zig:226`） | — |
| `[js] bc_hit / bc_miss` | 不存在 | 读字节码处计数 |
| `[js] wall` / `cutoff` | 有（`script.zig:355`） | — |
| `bc_bytes` / `bc_read_us` | 不存在 | 落盘/读取处 |

**验收口径**：同一个页面、同一台机器，`rt_us + shim_us + compile_us` 三项之和，预热前 vs 预热后（hit）对比；只有这个差值能写成"省了多少 ms"。**现在这个数未知。**

---

## 9. 实现约束（给 1 号）

1. 只动 `src/js/script.zig` + `src/js/bridge.zig`，**不改 `third_party/quickjs`**（改引擎 = 换版本 = 缓存全废 + 上游不可追）。
2. bytecode 落盘位置走用户缓存目录，**不写仓库、不写 `zig-out`**（产物目录会被清）。
3. 缓存上限设硬顶（4 MB，prelude + 少数站点脚本足够），超了按 LRU 删。
4. **不要给 module 脚本缓存 classic bytecode**：先修 §1-Q5 的 `isNonJsType`，module 走 `JS_ResolveModule` 路径，否则缓存的是必然抛错的码。
   **module 的缓存要单独判**（`module_precompile_pct` 列已单列）：module 是严格模式 + 延迟执行 + import 绑定；
   本轮 171 个外链脚本里有 **2 处动态 `import()`**，命中动态 import 的 module **不要缓存**——它的依赖在运行时才解析，
   缓存的 bytecode 换个页面就缺依赖闭包。GitHub 那 6 个 module 全静态、无动态 import（§3.2），可以缓存。
5. 所有新增埋点用现有 `FUN_JS_SPLIT=1` 开关控制（`script.zig:58`），**产品路径不打日志**（低端机要求）。

---

## 附：本轮产出清单

| 文件 | 内容 |
|---|---|
| `C:\Windows\TEMP\t26_jswarm\T26-JS预热-规格.md` | 本文 |
| `C:\Windows\TEMP\t26_jswarm\ext_scripts.csv` | 181 个外链 URL 的实测（大小/状态/sha256/四个硬模式/module 标记），171 成功 10 失败 |
| `C:\Windows\TEMP\t26_jswarm\fetch_ext.py` | 外链取样（并发 2、重试 1 次、单脚本 2 MB 上限），可重跑 |
| `C:\Windows\TEMP\t26_jswarm\jswarm_sites.csv` | 17 站脚本可预编译性 v2（内联窗口 + 外链实取；module 单列） |
| `C:\Windows\TEMP\t26_jswarm\analyze_scripts.py` | 生成上表（可重跑） |
| `C:\Windows\TEMP\t26_jswarm\measure_prelude.py` | 量 prelude 体积/行数 |
