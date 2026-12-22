# T26 附页：module 路径边界 + 缓存完整性（已定 c：HMAC-SHA256）

> **行号基线**：2026-12-22 / `HEAD 55bb16f`，行号由 `anchor_check.py` 重算（表：`T26-锚点.csv`）。
> 引用以**符号名**为准，数字只作当日定位。实测漂移：`bridge.zig` 注册块 6419→**6435**、`install` 6414→**6429**（J2 的 qpc extern 下移 16 行）；`script.zig` 全线 **+12**（`JS_NewRuntime` 144→**156**、`isNonJsType` 395→**421**、`bridge.install` 调用 157→**169**）。`page.zig` 未漂移。
> 本文数字若与代码不符，**以符号为准并以脚本重算**，不要手改数字。

> 本页只回答两个问题：GitHub 这类全 ESM 站能否吃 bytecode 缓存；bytecode 缓存落盘后如何防"缓存文件被替换 = 任意代码执行"。
> 所有数字都来自本轮实测，出处随行标注。

---

## 一、GitHub module 依赖边界（实测）

### 1.1 脚本清单（6/6 全部取回，零硬排除模式）

| 文件 | 字节 | HTTP | eval | new Function | with | 动态 import() |
|---|---:|---|---:|---:|---:|---:|
| `core-31ac17485371bd22.js` | 461,355 | 200 | 0 | 0 | 0 | 0 |
| `code-view-c634bf2dda2d3db4.js` | 380,687 | 200 | 0 | 0 | 0 | 0 |
| `96683-4e0d0bbb3a2d927d.js` | 469,085 | 200 | — | — | — | 0 |
| `react-core-01137c761d65cafb.js` | 300,397 | 200 | — | — | — | **1（计算型）** |
| `app-runtime-ee38caf2f6946ca2.js` | 113,744 | 200 | — | — | — | 0 |
| `code-menu-41ee5601c48aac30.js` | 494 | 200 | 0 | 0 | 0 | 0 |
| `codespaces-ad7938289886d16c.js` | 13,098 | 200 | 0 | 0 | 0 | 0 |
| `high-contrast-cookie-9da5ef4cac650208.js` | 1,070 | 200 | 0 | 0 | 0 | 0 |
| `repositories-fb66c18dbb44fec5.js` | 32,882 | 200 | 0 | 0 | 0 | 0 |

GitHub 行最终：`ext_n=6 ext_fetched=6 ext_bytes_fetched=889,586 ext_fail=0 module_n=6 module_precompile_pct=100.0 precompile_pct=n/a`。
（上一轮"5/6、fail=1"作废，`ext_scripts.csv` 的该行已原位改写。）

### 1.2 `core-31ac….js` 的 import 语句（语句级枚举，共 6 条）

```
import*as e from"react"                                     ← 裸名，走 import map
import{__webpack_require__ as t}from"@github/wp-runtime"     ← 裸名，走 import map
import*as n from"./app-runtime-ee38caf2f6946ca2.js"          ← 相对，叶
import*as i from"./react-core-01137c761d65cafb.js"           ← 相对，内含 1 条裸名 + 1 处计算型动态 import
import*as a from"./96683-4e0d0bbb3a2d927d.js"                ← 相对，叶
import*as o from"./core-31ac17485371bd22.js"                 ← 相对，自引用（成环）
export … from：0 条
```

### 1.3 闭包形状：**广而不深**

| 深度 | 文件 | 再出 import |
|---|---|---|
| d0 | core-31ac | 6 条（3 相对 + 2 裸名 + 1 自环） |
| d1 | 96683-4e0d0bbb3a2d927d.js | **0**（叶） |
| d1 | app-runtime-ee38caf2f6946ca2.js | **0**（叶） |
| d1 | react-core-01137c761d65cafb.js | 1 条 `import { RouterProvider } from "react-router/dom"` |
| d2 | — | 无相对依赖展开项 |

结论：**相对依赖深度 = 1，全部是叶子，同目录扁平命名**；d1 三个文件合计 883,226 B，加上 core 自身 461,355 B = **1,344,581 B 的静态闭包**（裸名指向的两个文件尚未取回，字节未计）。

### 1.4 三条硬约束（都能否掉"只缓存一个文件"）

**① 裸名依赖 → 必须有 import map，而 QuickJS-ng 没有实现它。**
`07_GitHub.html` 里有一份 `type="importmap"`，9 条键：

```
@github/wp-runtime → …/wp-runtime-cd2686d1559e7c0c.js      react            → …/react-8fde0d8abb63d2b8.js
react-dom → …/react-dom-374694ada842675b.js                react-dom/client → …/react-dom-client-1601a12e3a58714f.js
react-is  → …/react-is-18615a3d4ff485f6.js                 react/compiler-runtime → …
react/jsx-dev-runtime → …                                  react/jsx-runtime → …
scheduler → …/scheduler-66f27a08480bb006.js
```
而在 `E:\codes\fun\third_party\quickjs` 全目录 grep `import map / importmap / import_map` **0 命中**——引擎侧没有 import map 概念；默认 normalizer 对不以 `.` 开头的说明符**原样返回**（`quickjs.c:30921-30923`：「if no initial dot, the module name is not modified」），于是 `"react"` 会当字面文件名交给 loader。要么 fun 用 `JS_SetModuleLoaderFunc/2`（`quickjs.h:1270-1282`）自己实现"裸名→URL"映射，要么这批模块解析不了。

**② 闭包里有一条裸名连 import map 都没有：`react-router/dom`。**
上面 9 条键里没有 `react-router/dom`。存档前 200 KB 内只出现这一份 importmap。**在 fun 实现了 import map 的前提下，GitHub 这条链仍会在 resolve 阶段断**——除非页面更靠后还有第二份 map（未验证，标为待验），或该 bundle 实际执行不到这条路径。这条是"GitHub 能否缓存"的**真正拦路点**，比字节数重要。

**③ 存在计算型动态 import：`await import(e.module)`（react-core，偏移 222730）。**
`e.module` 是 react-router 的 lazy route 模块名，运行期才知道 → 该路径无法预编译；且无 loader 时执行到即抛错。**它不使已缓存的静态 bytecode 失效**（静态闭包照旧可缓存），但"全站脚本 100% 预编译"这个说法不成立。

### 1.5 顺带确认的上游事实（不是本轮新发现，但决定优先级）

`isNonJsType()`（`src/js/script.zig:421-432`）把 `"module"` 归为**可执行 JS**，而 `evalNul()` 用的是 `JS_EVAL_TYPE_GLOBAL`（`script.zig:113`/`:118`），fun 侧 grep `SetModuleLoaderFunc|JS_EVAL_TYPE_MODULE|ResolveModule|JS_ReadObject|JS_WriteObject|COMPILE_ONLY` **全 0 命中**。所以 GitHub 这类站现在的状态不是"跑得慢"，是**根本跑不起来**（`import` 在 global 脚本里是 SyntaxError）。

**结论（能/不能/有条件）**：
- 走"经典 `JS_Eval` 路径缓存"：**不能**覆盖 GitHub，因为它是 ESM，连执行都不成立。
- 走"module bytecode + `JS_ReadObject` + `JS_ResolveModule`"：**有条件能**——前提是 fun 新增 ① 模块 loader/normalizer（含 import map 解析）② 一次性缓存整个静态闭包（core + 3 个相对叶 + 2 个裸名目标），③ `react-router/dom` 这条裸名必须先证明可解析。缺任一条，`JS_ResolveModule` 整块失败，缓存收益为 0。

---

## 二、缓存文件被替换 = RCE：三方案对照 → **已定 c（HMAC-SHA256，key 编进二进制）**

威胁模型（先钉死，否则三条没法比较）：**fun 是单进程无沙箱，JS 与渲染器同地址空间**。`quickjs.h:1333` 明示 `JS_ReadObject` 不得喂不可信输入。因此"能往缓存目录写一个文件"这件事，一旦成立，攻击者就从"挖引擎漏洞"降到"有文件写权限"。

| 方案 | 实现成本 | 能挡什么 | 挡不住什么 | 覆盖多少站 |
|---|---|---|---|---|
| **a. 缓存目录只读**（ACL：仅本进程 SID 可写，其余拒绝；目录不在 TEMP 下） | **最低**（一次 ACL + 目录选址） | 挡"其他本地用户/低权限进程/被投毒的共享目录"写缓存——即最现实的多用户/共享机场景 | 挡不住"与本进程同权限的进程"（同 SID 的可写程序）；对本进程被 JS 攻破后自己写缓存**无效**（但那时已 RCE，属既然后果） | **17/17 站全适用**（与脚本内容无关） |
| **b. sha256 白名单**（只缓存哈希预置的脚本） | 中（要维护哈希库 + 版本跟随） | 挡"任何陌生/站点自有脚本进缓存执行"，安全边界最清晰：缓存里只会出现你审计过的字节 | 挡不住白名单文件自身被替换（除非它也在只读区）；挡不住白名单库内的已知漏洞；**且挡不住"没缓存就直接跑源码"这条主路径**（这本来就不是防线，只是收窄缓存面） | **极低**：实测 171 个脚本去重后仅省 1.0%（唯一跨公司复用只有 Notion↔澎湃的 `polyfills` 112,594 B），公共库字节占比太小；站点自有代码（GitHub 889 KB、DeepSeek 1.04 MB 这类）全在覆盖之外 |
| **c. HMAC 签名**（落盘 `HMAC(key,bytes)`，读时校验） | **最高**（key 管理 + 轮换 + 旧缓存迁移） | 挡"改了缓存文件但拿不到 key 的篡改"——即通过文件系统、备份、同步盘、其他机器投毒 | key 若编译进 exe：**逆向即等同没有**（本地攻击者可直接 dump）；key 若放配置文件/环境变量：等同把 b 的弱点搬过来；**对"能读 exe 的本机攻击者"零收益** | 17/17 全适用（key 不泄露时），但**收益只体现在"跨机器分发缓存"**这一种场景 |

**已拍板：选 c（HMAC-SHA256，key 编进二进制）**，2026-12-22 用户定。

- 否 a：a（缓存目录只读 ACL）在**用户级缓存**下做不到自更新——目录归用户 SID，缓存要写就得放开写，ACL 一放开就等于没有；且它挡不住"同 SID 的进程"。
- 否 b：b（sha256 白名单）的白名单本身就是个**可写文件**，挡不住"有写权限的人"——他能连白名单一起改。
- 取 c 的唯一理由：在"缓存目录可被写"这个威胁模型下，**只有带密钥的摘要**能把"改字节"变成"改不了"，因为 key 不在磁盘上。

**key 换掉的后果（写死）**：`key_id`（头部 18..20，§2.1）+1 → 旧缓存全部 §4 第 3 道 `reject reason=3` → **全部 miss，回落源码 `JS_Eval`；不崩、不 warn 刷屏、不视为文件损坏**；文件由 GC 随写入自然清掉（保 4 个）。key 轮换**不要求**任何迁移脚本。

**代价与残余风险（不隐藏，已接受）**：命中路径多一次 `HMAC-SHA256(96 B 头 ‖ payload)`，开销**未实测**，由 `1 号` 写 `[js] mac=<us>` 量；对"能 dump 二进制"的本机攻击者，编进二进制的 key 等同可取得（见上表 c 行"挡不住什么"），c 的真实收益在"跨机器/备份盘/同步盘投毒"与"别的进程往缓存目录写"这两种场景。

**一条必须写进规格的负结论**：在"无沙箱 + 同地址空间"的前提下，**只要缓存目录可被攻击者写，上述三条都拦不住 RCE**——a 缩小了"谁可写"，c 缩小了"写了能不能用"，b 缩小了"什么能进缓存"，但没有任何一条能替代"缓存目录与可执行文件同信任域"这一前提。

---

## 三、本轮落盘清单

| 文件 | 内容 |
|---|---|
| `ext_scripts.csv` | 181 行；code-view 行原位改为 `status=200 bytes=380687`，GitHub `ext_fail` 由 1 → 0 |
| `jswarm_sites.csv` | 重算：GitHub `ext_fetched=6 ext_bytes_fetched=889586 module_precompile_pct=100.0`；外链失败合计 10 → 9 |
| `core_github.js` | 461,355 B，`core-31ac…js` 原文（供后续 AST/闭包复核） |
| `deps_core\` | `96683-…js`(469,085) / `app-runtime-…js`(113,744) / `react-core-…js`(300,397) |
| `core_deps.csv` | 闭包探测 3 行（depth/status/bytes/ms/imports_out/dyn_import_n） |
| `probe_module_deps.py` `check_bare.py` `list_imports.py` `patch_code_view.py` | 本轮脚本，可复跑 |
| `probe_log.txt` `deps_log.txt` `bare_log.txt` `imports_log.txt` `patch_log.txt` | 原始输出留档 |

未取回、也未计字节：`wp-runtime-cd2686d1559e7c0c.js`、`react-8fde0d8abb63d2b8.js`（裸名指向，仅从 import map 读到文件名与 URL）。
