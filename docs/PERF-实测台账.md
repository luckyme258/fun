# PERF 实测台账（唯一的数字账本）

> 目的：**所有跑出来的数字都记在这里，一条不落**。以后要翻"这个数是多少、当时在什么条件下量的、跟谁比"，
> 只看这一份，不再去 30 份施工单/规则文档里拼凑。
>
> 记账规矩（硬要求，违反的条目一律标 `[不合账]`）：
> 1. **四要素齐全**：时间 / 提交（或二进制 mtime+bytes）/ 机器状态（几个核在忙）/ 原文（照抄，不改写）。
> 2. **原文优先**：先贴程序自己打的整行，再写人话结论。结论与原文冲突时，以原文为准。
> 3. **绝对值打折**：同机有编译/浏览器在跑时，绝对毫秒只作量级，比较一律用**比例**。
> 4. **只记实测**：估算、推算、按构造相等的恒等式必须显式标注（`gap=0.00%` 就是按构造，不是证据）。
> 5. **一条改动一节**：谁改的、改前改后各多少、判据过没过，写在同一节里。
>
> 排序：**新的在上**。

---

## 0E　2026-12-23 23:0x–23:4x　T28-C：必应搜索页 `el_link` 3308 → 12 ms（预扫覆盖 62 → 92 张）

> 一句话：**首屏慢的主因是 98 张样式表只预热到 62 张，30 多张在解析期逐个串行等 RTT**；不是排版，也不是样式匹配。
> 详细取证与三份旧文档的口径裁决见 [`T28-C-样式表预扫覆盖-2026-12-24.md`](T28-C-样式表预扫覆盖-2026-12-24.md)。

### 0E.1　测法与二进制

- 机器：A4-5300 双核 / DDR3 4G，SYSTEM 会话无桌面；测量期间不起编译。
- URL：`https://www.bing.com/search?q=%E6%99%AE%E4%BA%AC`（每次结果页布局不同，见 0E.4 口径提醒）。
- 二进制（同一份源码）：
  - Debug + 埋点 `-Dlh-perf=true`：26,603,520 B @ 12-23 23:23:50
  - Debug 正式档：**26,331,648 B @ 12-23 23:43:16**
  - ReleaseFast `-Dfast`：5,821,440 B @ 12-23 23:31:41 / 23:36:06 / 23:40:12（4/8/16 路三次）
- 开关：`FUN_PHASE=1`、`FUN_IA_TIME=1`。

### 0E.2　原文（Debug + 埋点，修复前：`max_urls=64`、4 路）

```
[pf] css urls=62 threads=4 ok=62 fail=0 969 ms
[phase2] gumbo=177.6 create=7419.2 ms elems=458
[phase]  parse=7422.9 layout=85.0 ms
[perf]   解析排版 8500 ms
[ttfp]   open->pixel=10250 js=797 net=610 ms
```

litehtml 自带 scope（顶层，非递归累计）：

```
[ia] parse: document::finalize_from_external_root: 6892 ms
[ia] pa: el_link: 3308 ms
[ia] parse: parse_attributes: 3313 ms
[ia] parse: parse_linked_styles: 1770 ms
[ia] parse: compute_styles: 1053 ms
[ia] parse: apply_parsed_styles: 373 ms
[ia] parse: rebuild_render_tree: 209 ms
[ia] parse: document::parse_html: 151 ms
[ia] parse: document::create_node: 58 ms
[ia] parse: sort_selectors: 31 ms
```

宿主每次取表（`FUN_IA_TIME=1`，共 91 次）：

```
[ia] span=2us load=93us rest=19us total=115us          ← 命中页内缓存
[ia] span=1us load=101994us rest=12us total=102009us    ← 走真实网络
[ia] span=1us load=107313us rest=11us total=107326us
load 合计 3575 ms，其中 >10 ms 的 30+ 次
```

### 0E.3　原文（修复后）

`prefetch.max_urls` 64 → **128**、`max_workers` 4 → **8**。

Debug + 埋点（`max_urls=128`、4 路）：

```
[pf] css urls=92 threads=4 ok=92 fail=0 1016 ms
[phase2] gumbo=402.9 create=2966.2 ms elems=371
[perf]   解析排版 4078 ms
[ttfp]   open->pixel=5797 js=234 net=485 ms

[ia] pa: el_link: 12 ms
[ia] parse: parse_attributes: 13 ms
[ia] parse: document::finalize_from_external_root: 2514 ms
[ia] parse: parse_linked_styles: 1433 ms
[ia] parse: compute_styles: 798 ms

调用次数: 92      load 合计 9 ms，其中 >10ms 的有 0 次
```

Debug 正式档（无埋点、8 路）：

```
[pf] css urls=93 threads=8 ok=93 fail=0 781 ms
[phase2] gumbo=278.3 create=2104.2 ms elems=479
[perf]   解析排版 2969 ms
[ttfp]   open->pixel=4204 js=234 net=485 ms
```

### 0E.4　结论与口径边界

| 指标 | 修复前 | 修复后 | 说明 |
|---|---|---|---|
| 预扫到的表 | 62 张 / 969 ms | 92~93 张 / 703~781 ms | 覆盖 62/98 → 93/98 |
| `pa: el_link` | **3308 ms** | **12 ms** | 结构性，不受页面内容影响 |
| 取表 `load` 合计 | **3575 ms** | **9 ms** | 92 次全部命中页内缓存，一次网络没走 |
| `finalize` | 6892 ms | 2514 ms | — |
| `create` | 7419 ms | 2104~2966 ms | Debug 档 |
| `open->pixel` | 10250 ms | 4204 ms（Debug）/ 2578 ms（ReleaseFast） | — |

**口径提醒（必须一起引）**：必应每次返回的结果页布局不同（`elems` 371~479、`可滚高度` 521~1298），
`create` / `open->pixel` 的绝对毫秒有 ±30% 波动。**跨轮比速度只能比 `el_link` / `load 合计` 这类结构性指标**，
绝对毫秒只作量级。

### 0E.5　并发路数实测（当 90 张表全部进预扫后）

| 路数 | 预扫耗时（90~93 张，ReleaseFast） | 备注 |
|---|---|---|
| 4 | 1407 ms | 改造后基线 |
| **8** | **703 ms** | **定为默认** |
| 16 | 578 / 1016 ms（两次） | 2 核线程切换开销吞掉收益，抖动大 |

4→8 完全减半 → 瓶颈是 RTT 堆叠而非 CPU；8→16 不稳定 → 定 8。

### 0E.6　Debug vs ReleaseFast（同源码同页，只换优化档）

| 项 | Debug | ReleaseFast | 倍率 |
|---|---|---|---|
| `gumbo` | 278~403 ms | **13.7~35 ms** | **20~30×** |
| `create` | 2104~2966 ms | **641~650 ms** | 4.5× |
| `open->pixel` | 4204 ms | **2578 ms** | 1.6× |

**C++ 侧（litehtml + gumbo）在 Debug 是 `-O0`，慢 20~30 倍。判断真实用户体验速度必须用 `-Dfast`；
Debug 档的数只能用于同档对比。** 交付自测仍按 A3 打 Debug。

### 0E.7　未清的账

- `[atlas] disk=0`（292 次 miss 全部重新光栅化）：字形磁盘缓存**写了从不读**，规格与契约都对，接线没闭环。
- `parse_linked_styles` 1433 ms（Debug）/ ~150 ms（ReleaseFast）：解析 90 张表文本，`-O0` 放大，未单独优化。
- 本轮改动**未提交**：`src/net/prefetch.zig`（两个常量）、`src/platform/litehtml_adapter.cpp`（埋点转存）、`src/page/page.zig`（`[ia]` 打印）。

---

## 0D　2026-12-22 23:1x　WPT 基线改口径：跑测器的 JS 引擎从 -O0 换到 -O2，全量 -68%

> **本节取代 §0C 的耗时数字**。§0C 的内存数字仍然有效。

### 0D.1　测法与二进制

- 引擎（`quickjs.c` / `libregexp.c` / `dtoa.c`）由 `build.zig` 的 `qjs_optimize` 决定，默认 `.fast`，`-Dqjs-opt=debug` 可回退。
- 宿主仍是 Debug 档（`zig build wpt` 原样），只有引擎拉满 —— 栈回溯与越界检查都在。
- 跑测器 `zig-out\bin\wpt_run.exe`，清单 `C:\Windows\TEMP\wpt_filelist.txt`（398 行，7 个被 perf-guard 跳过 → 实跑 391）。
- 同一台双核机器、同一 RDP 会话、同一清单；两轮的数字对比见 §0C。

### 0D.2　引擎基线（同进程同 ctx，`FUN_WPT_SELFTEST=1`）

| 基准 | -O0（旧） | -O2（新） | 倍率 |
|---|---|---|---|
| 1e6 次空循环 | 571 ms | 61–71 ms | 8–9× |
| 50 万次属性读 | 423 ms | 20–28 ms | 15–21× |
| 20 万次 `('a'+s).toLowerCase()` | 944 ms | 70–75 ms | 13× |
| 20 万次 `/\s/.test()` | 995 ms | 62–67 ms | 15× |

旁证：同一台机器上如果同时跑别的重活，loop1M 会飘到 90–150 ms；稳定值是 60–65 ms。

### 0D.3　全量（`t7ws_full1.log`，391 个 `M` 行）

| 指标 | -O0 口径（§0C） | -O2 口径（本节） | 变化 |
|---|---|---|---|
| 合计 | 264,903 ms | **84,671 ms** | -68% |
| 均值 | 677 ms | **216 ms** | -68% |
| 每文件底噪 | ≈296 ms | **≈93 ms** | -69% |
| 第 1 慢 | 84,969 ms（32.1%） | **10,406 ms（12.3%）** | -88% |
| 前十慢合计占比 | 44% | **24%** | — |

### 0D.4　结论与去向

1. 结论：**WPT 的计时必须以「引擎与发布同档」为前提**，否则量到的是构建档差，不是产品性能。`-O0` 口径一律作废。
2. 剩余热点（已量化，见 `docs/T7-W-SLOW-单文件85秒定位-2026-12-22.md` §6）：`__matchAttrValue` 缺属性时的 `for..in` 兜底、`:not()`/`:is()` 每次求值重解析、以及 573,080 次「元素 × 选择器」尝试本身。
3. 内存：RSS 首 11,588 → 末 20,608 KB（+77.8%），峰 28,512 KB；JS 堆首 862 → 末 836 KB（-26，无跨文件泄漏）。形状与 §0C 一致，只是绝对值随引擎变紧凑。

## 0C　2026-12-22 22:3x　WPT 全量跑测：首份每文件耗时基线（T7-W-HANG 复跑）

**用途**：以后说「跑测器慢 / 某个用例慢」一律对这张表，不再凭感觉。

> **⚠ 本节耗时数字是 -O0 引擎口径，已被 §0D 取代；内存段仍有效。**

### 0C.1 测法与二进制

- 二进制：`zig-out\bin\wpt_run.exe`　`29,891,136 B`　`2026-12-22 22:36:09`（`zig build wpt`，debug 档）
- 清单：`C:\Windows\TEMP\wpt_filelist.txt`（398 行，7 个被 perf-guard 跳过 → 实跑 391）
- 开关：`FUN_WPT_MEM=1 FUN_WPT_FILEWATCH=300`；第一行必须出现 `[wpt] cfg mem=1 watch_s=300 …`（配置自证）
- 环境：双核 Windows，RDP 会话，**所有 WPT 都走无 GPU 的离屏路径**（与 `fun.exe` 的 swapchain 回落无关）

### 0C.2 汇总（两轮一致）

```
SUMMARY files=391 skipped=7 tests=8759 pass=6831 fail=1928 script_err=21 rate=77.99%
EXITCODE=0        WATCH: 无
```

两轮（`t7wh_full2.log` / `t7wh_full3.log`）**数字逐字相同** → 这批用例是确定性的。

### 0C.3 耗时（第二轮 391 个 `M` 行，含 `ms=`）

- **合计 264,903 ms（264.9 s），均值 677 ms/文件**
- **固定底噪 ≈ 296 ms/文件**（最快的 5 个全是 296 ms）→ 391 × 296 ≈ **115 s，占 43%**；扣掉它，剩下的才是真跑用例的时间
- 前 12 慢占 **44%**，其中第 1 名一个文件占 **32.1%**：

| # | 文件 | ms | 占合计 |
|---|---|---|---|
| 1 | `ParentNode-querySelector-All.html` | **84,969** | **32.1%** |
| 2 | `Element-classlist.html` | 7,359 | 2.8% |
| 3 | `name-validation.html` | 7,172 | 2.7% |
| 4 | `Document-characterSet-normalization-2.html` | 4,766 | 1.8% |
| 5 | `Document-characterSet-normalization-1.html` | 3,422 | 1.3% |

- 单条断言成本：第 1 名 1975 条 / 84,969 ms ≈ **43 ms/条**（全量平均 30 ms/条，且均值里还混着固定底噪）

### 0C.4 内存（同一份 `M` 行）

| 指标 | 值 |
|---|---|
| RSS 首 → 末 | 14,296 → 25,160 KB（**+76.0%**） |
| RSS 峰 | 33,084 KB（峰值出现在 `ParentNode-querySelector-All`，文件结束即回落） |
| 五段均值（每 78 文件） | 19.3 / 22.7 / 23.3 / 24.3 / 26.5 MB |
| JS 堆 首 → 末 | 901 → 875 KB（**-26**，每文件新建/销毁，无跨文件泄漏） |
| JS 堆 峰 | 7,484 KB（同样只在那一个文件里） |

**读法**：JS 侧干净；原生化内存缓慢上行约 +7 MB，最大跳变都跟「大文件」重合，目前判**非泄漏**（无阶梯、无线性），但也没到「保证无害」，等 T7-W-SLOW 一起看。

### 0C.5 结论与去向

- 「挂死」在两轮单进程全量里**未复现**；能站住的只有**单文件极慢**（85 s / 32.1%）。
- 已拆单 **T7-W-SLOW**；看门狗 `FUN_WPT_FILEWATCH` 以后每轮常开，复发自动留证。
- 复跑与分析脚本：`t7wh_full3.cmd` / `t7wh_analyze.py --top 12`（命令见 `docs/T7-W-HANG-挂死定位-2026-12-22.md` §6）。

## 0B　2026-12-22 21:5x　T17-C：样式表预扫 + 4 路并发 + 页内缓存，首屏 -63%

> 编号说明：**0B 比 0A 更新**（0A = T18 崩溃结案）。表与数字都在这里，专项文档只写过程。

### 0B.1　测法与二进制

同延迟本地服务（`C:\Windows\TEMP	17c_srv.py`，`/slow/*` 每请求 `sleep 0.20` 再回），
页面 `pf_css.html`（6 张样式表）/ `pf_js.html`（3 个外链脚本）/ `pf_mix.html`（6 + 3）。
二进制 `fun.exe` **5,743,104 B / 2026-12-22 21:56:53**（`-Dfast`）。
唯一变量 `FUN_PREFETCH=0/1`，每档两遍。

### 0B.2　`[ttfp] open->pixel`（ms）

| 页面 | 预扫关 r1 / r2 | 预扫开 r1 / r2 | 变化 |
|---|---|---|---|
| 6 张样式表 | 1282 / 1328 | **469 / 468** | **-63.4% / -64.8%** |
| 6 表 + 3 脚本 | 1281 / 1312 | **453 / 469** | **-64.6% / -64.3%** |
| 3 个外链脚本 | 31 / 31 | 47 / 47 | 持平（墙钟 1019/1022 vs 1033/1032） |

### 0B.3　并发与命中（同轮日志原文）

- `[pf] css urls=6 threads=4 ok=6 fail=0 422 ms err=0`（四次测量全 422 ms；6×200 ms 压成 2 波 4+2）
- `[pf] bg urls=3 threads=3`（脚本走后台，不挡首屏）
- `[pf] final stored=6 hits=6 misses=0`（css 页）/ `stored=9 hits=6 misses=0`（mix 页）
- 预扫关：`stored=6 hits=0 misses=6`（`grabCached` 仍在链上，只是没人提前喂）
- 服务端时间戳：`css0 263783.7 → 263984.3`、`css1 …`、`css2 …`、`css3 …` 四个请求 3 ms 内同时到达，
  第二波 `css4/css5` 在 +200 ms；串行档（预扫关）是严格的 200 ms 阶梯。

### 0B.4　第一版的两个反直觉数（改设计前先量的）

| 现象 | 数字 | 处置 |
|---|---|---|
| 脚本也同步预热 | `pf_js` `[ttfp]` 32 → **265 ms**（更慢） | 改后台预热，回到 47 ms、墙钟持平 |
| 每请求各开一次 WinHTTP 会话 | `[pf] css` **734 ms**（6×200 理想 400），服务器侧起跑被拉成 200 ms 阶梯 | 每线程一个会话整批复用 → **422 ms** |

### 0B.5　必应真站（样本不足，只记录不下结论）

`https://cn.bing.com/`：预扫关 `750 / 641 ms`，预扫开 `672 / 671 ms`。
该 IP 被降级成壳页：**只有 1 张样式表 + 4 个脚本**（`shapes=19`、`[pf] css urls=1 … 93/109 ms`）。
所以"必应 6 张样式表 840 ms"（`PERF-网络混入parse-2026-12-22.md`）**本轮没有在真站复测**，真站大样本留给 T17-D。

### 0B.6　回归

`zig build test`：net 层 **27 条全过** + font_id **10 条全过**。
注意：T17-C 之前 `zig build test` **从不跑 net 层**（`net_mod` 只是被 page 引用的模块），已补 `addTest`。

## 0A　2026-12-22 20:5x　T18：桌面档 `0xC0000005 @0x7b3cc` = prewarm 读已释放页，已修

> 编号约定：`0A` 比 `0` 新。不改已有编号，只往上加。

### 0A.1　先纠正一件事：T18 原来记错了档案

我先前在 `TODO.md` 里写的是「只在桌面路径触发、偏移 `0x69b42`」。查了事件日志（`Application Error`，`fun.exe`，2026-12-22 全天共 **40 条**），按「路径 + 偏移」归类是 **11 组**，其中：

| 次数 | 路径 | 偏移 | 时间 |
|---|---|---|---|
| 12 | `E:\codes\fun\zig-out-fast\bin\fun.exe` | `0xa8f49` | 18:23:40–18:46:08 |
| 7 | 同上 | `0x8d7c5` | 16:30:14–16:31:54 |
| **5** | **`C:\Users\Administrator\Desktop\fun.exe`** | **`0x7b3cc`** | **18:07:39–18:11:47** |
| 3 | `E:\codes\fun\zig-out\bin\fun.exe` | `0xee9f` | 03:27:15–03:27:38 |
| 3 | `zig-out-fast\bin\fun.exe` | `0x6e323` | 17:29:55–17:30:10 |
| 2 | `E:\codes\fun\zig-out\bin\fun.exe` | **`0x69b42`** | 03:27:43–03:27:50 |
| 2 | 同上 | `0x136530` | 07:20:51–07:21:51 |
| 2 | 同上 | `0x6a02d` | 03:29:22–03:30:38 |
| 2 | 同上 | `0xb5d5d` | 03:32:28–03:32:36 |
| 1 | `zig-out-fast\bin\fun.exe` | `0xa8ee7` | 18:21:41 |
| 1 | `zig-out\bin\fun.exe` | `0x69ead` | 03:28:30 |

所以：**`0x69b42` 是凌晨 03:27 老 `zig-out` 档的崩溃，跟桌面档无关**；桌面档真正的偏移是 **`0x7b3cc`**，5 次，集中在 18:07–18:11（也就是 18:01:07 那个构建出来的头几分钟）。上一版文档把两件事写成一件，已改。

### 0A.2　桌面档与 `fun_try` 是同一个二进制

`C:\Users\Administrator\Desktop\fun.exe` 与 `E:\fun_try\zig-out\bin\fun.exe`：**5,638,656 B / 12-22 18:01:07 / SHA256 前 12 位 `23A6B6B9374D`**，逐字节同源。
⇒ 崩溃不是「哪个二进制」的问题，是**执行到的那条路径**的问题。同一份二进制我今天跑了 6 把（1x/2x/3x × 两个 cwd）**全部 EXIT:0**，说明它是**时序/内存相关**，不是稳定复现。

### 0A.3　偏移 → 函数（没有调试器也能定位）

本机没有 `cdb`/`windbg`/`procdump`，二进制也没有符号表（`zig objdump --symbols`：`No symbol table found`，无 DWARF）。改用 PE 自带的 **`.pdata`（RUNTIME_FUNCTION 表，8,490 条）** 把 RVA 圈到函数，再用 capstone 反汇编这个函数：

```
rva=0x7b3cc   in func [0x7b1f0, 0x81479)  size=25225   func+0x1dc
```

该函数 6,132 条指令里**只引用了 1 个字符串字面量**：`'bulk advance '` —— 对应 `text.zig:1948` 的 `@panic("bulk advance 与逐字 GetTextExtentPoint32W 不一致")`，即 `TextSystem.prewarm()`（函数被内联撑到 25 KB）。

崩溃点指令原文：

```
0007b3c3  cmp      r12, rbx
0007b3c6  jae      0x14007b543
0007b3cc  movzx    eax, byte ptr [rsi + rdx]      <-- 崩在这
0007b3d0  test     al, al
0007b3d2  jns      0x14007b3b9
```

`movzx eax, byte [rsi+rdx]` + `test al,al / jns`（ASCII 快路径）= **UTF-8 扫描循环里读一个字节**。这不是边界检查跳的（那会 panic 不是 AV），是**指针本身已无效**。

### 0A.4　根因：`g_pre_src` 是借用切片，调用方随后就 free 了

```zig
// text.zig:675
var g_pre_src: ?[]const u8 = null;
// text.zig:689（修前）
pub fn setPrewarmSource(src: []const u8) void { g_pre_src = src; g_pre_gen +%= 1; }
```

```zig
// main.zig:1279 进入 openPage 就挂上 defer
defer { alloc.free(p.url); if (p.html.len > 0) alloc.free(p.html); ... alloc.destroy(p); }
// main.zig:1317
text.setPrewarmSource(p.html);
```

`p.html` 是 `page_allocator` 上的堆块。`setPrewarmSource` 只存了裸切片，**函数一返回 `p.html` 就被 `VirtualFree`**；而 `prewarm()` 由「下一次 `measure()` 且代数不同」触发（`text.zig:1980`），完全可能发生在 free **之后**（脚本跑完的重排、二次 render 都算一次 measure）——那时扫的就是已释放页 → `0xC0000005`。

为什么只在桌面档看到：取决于 free 与 prewarm 的先后，属于**能踩到才炸**的 UAF，不是每次必炸。这解释了「debug 不崩、release 崩」「同一二进制有时崩有时不崩」。

### 0A.5　修复

1. `setPrewarmSource` 改为**自己持有一份拷贝**（`g_pre_buf: std.ArrayListUnmanaged(u8)` + `appendSlice`），生命周期归 `text.zig`；拷贝失败则 `g_pre_src = null`（宁可不预热，绝不拿着借用指针往下走）。一次拷贝 = 一页 html（本机测试页 223 KB 量级），代价远小于一次 AV。
2. 顺带修一个假数字：`prewarm` 的 `_t1/_t2/_t3` 初值是 `0`，提前 `return` 时 `defer` 里减出来的是「开机至今的纳秒」，日志会打出 `gdi=316160042us`（≈316 s = 机器 uptime）。改成从 `_t0` 起步。

### 0A.6　修后复测（本机，2026-12-22 20:38–20:40）

二进制：`E:\codes\fun\zig-out\bin\fun.exe`，5,714,432 B / 20:17:20（含上面两处改动）。
环境：`FUN_OPEN=http://127.0.0.1:18081/dom_home.html`（685,055 B 本地页）+ `FUN_SHOT` 自动退出；swapchain 拿不到（`hr=0x887A0022`）走 GDI 1:1 回落，同上次口径。

| 用 | 退出码 | 耗时 | bmp | `[adv] prewarm` 行 | `[paint]` 行 | 假 `gdi=` 行 |
|---|---|---|---|---|---|---|
| 1x | **0** | 24,557 ms | 2,100,054 B | 8 | 1 | 0 |
| 2x | **0** | 37,834 ms | 2,100,054 B | 16 | 2 | 8（修前口径，未重编） |
| 3x | **0** | 53,913 ms | 2,100,054 B | 24 | 3 | 16（同上） |

`zig build test`：**All 10 tests passed.**（`rc=0`）。

### 0A.7　这张账的边界（不许越界引用）

- **没有做出「复现 → 修复 → 复现消失」的闭环。** 修复前我在同样条件下跑了 6 把（1x/2x/3x × 桌面/`fun_try`）全部 EXIT:0，一次都没炸。所以本节的说服力来自**代码级 UAF 成立**（借用切片 + 立即 free + 异步 prewarm）+ **修后不再存在悬空读**，不是来自复现实验。
- 桌面档那 5 次崩溃**只有偏移**，没有 dump、没有调用栈（本机无调试器、WER 没留 dump）。函数归属靠 `.pdata` + 唯一字符串 `'bulk advance '` 两条独立证据交叉，不是猜的，但也不是栈。
- 上表 2x/3x 那 8/16 行假 `gdi=` 是**计时修复前的二进制**打出来的；计时修复已在源码里，重编后应为 0，这一条等下一轮复测补数（**没补到就不许引用**）。

## 0　2026-12-22 19:0x　A3-P0：退出路径 use-after-free（0xC0000005），已修（编号按插入顺序，0 = 最新）

### 0.1　条件

| 项 | 值 |
|---|---|
| 崩的那份二进制 | `zig-out-fast\bin\fun.exe`，`mtime=18:29:44 bytes=5,710,336` |
| 修后二进制 | 同路径，`mtime=19:00:01 bytes=5,713,920` |
| 机器状态 | **干净**（`Get-Process zig,maker,fun` 三样全空，探针单跑） |
| 页面 | 本地 HTTP `http://127.0.0.1:18080/t24_zh_f.html`（`python -m http.server`，749 shapes） |
| 触发方式 | ① `zig build t2 -Dfast`；② 直接跑 `zig-out\bin\probe_t2_text.exe`；③ `fun.exe` + `FUN_OPEN` + `FUN_SHOT` + `FUN_SHOT_HOLD=1500` |

### 0.2　现象（原文）

```
[t2] RESULT: OK  11/11 命中
[glyphcache] flush ok=2 fail=0 skip=4 puts=5
error: process exited with code 5            <-- zig build 判 step 失败
```

**断言 11/11 全过、step 却是红的** —— 这类「假绿」必须靠 `$LASTEXITCODE` 才能发现。直接跑探针的退出码是 `-1073741819`（= `0xC0000005`）。

### 0.3　A/B 对照（同 env、同 URL、同自动退出）

| 二进制 | 退出码 |
|---|---|
| `E:\fun_try\zig-out\bin\fun.exe`（55bb16f，A3 前） | 0 |
| `C:\Users\Administrator\Desktop\fun.exe`（55bb16f，A3 前） | 0 |
| `E:\codes\fun\zig-out\bin\fun.exe`（14:00 旧档） | 0 |
| `E:\codes\fun\zig-out-fast\bin\fun.exe`（A3，18:29:44） | **-1073741819** |

→ 结论定死：**崩由 A3 引入、在退出路径**，与缓存文件内容无关（删掉 `glyphcache` 目录照崩），也不是 T18。

### 0.4　根因（不是「大概」）

`src/gfx/text.zig` 的 `g_disk_reg: [8]*glyphcache.Cache` 是**全局裸指针表**，只增不摘；`TextSystem.deinit` 里 `alloc.destroy(c)` 把对象销毁后，表里留下悬空指针。一页 4 个字号 × 多个 face = 多个 `TextSystem`，第二个 `deinit` 再遍历该表 → 读已释放堆 → `0xC0000005`。

### 0.5　修复

- `g_disk_reg` 加 `diskUnregister()`（swap-remove 摘链），**必须在 `destroy` 之前调**；
- `flushAllDisks()` 改为只遍历活指针；`have_params=false` 记 `skip`（原来被误记成 `write-fail`，即 `flush_fail=6` 的来源：那 6 个是 init 预开、还没协商键的空缓存，**没有触发任何 fopen/写 tmp/MoveFileAny 失败**）；
- `TextSystem.deinit` 去掉全局 flush，改 `flushOne(c) → diskUnregister(c) → c.deinit() → destroy(c)`；
- 顺带治一个被埋出来的回退：`GetFontData` 整字体字节哈希每 face 各做一遍（`parse 101 → 254 ms`），改为按面名记忆化 + 首次用到才 open → `hash_calls=3`、`hash_ns≈50 ms`、`parse 回到 85–87 ms`。

### 0.6　修后复测（本地亲测，退出码原文）

| 判据 | 结果 |
|---|---|
| `zig build t2 -Dfast` | **`$LASTEXITCODE = 0`**，`[t2] RESULT: OK  11/11 命中` |
| `probe_t2_text.exe` 直接跑 | 0 |
| `fun.exe` 自动退出 | 0 |
| `fun.exe` + `FUN_OPEN_TIMES=2`（正是崩溃触发路径） | 0 |
| 三个老二进制（A3 前） | 0 / 0 / 0 |
| `zig build test`（含 font_id 接进 test_step） | **`$LASTEXITCODE = 0`**，`All 10 tests passed.` |

修后热缓存实测（缓存已含 526 字形，非冷启）：`[paint] doc=15.01 ms`、`[ttfp] open->pixel=172 ms`；`FUN_OPEN_TIMES=2` 第二次 `[paint] doc=1.59 ms`、`[ttfp]=94 ms`（net=0）。

### 0.7　更正与未证实（留账，不许当结论用）

- **更正（提交信息笔误）**：`a975835` 的提交说明写「文件格式 v1」，实际是 **v3** —— `src/gfx/glyphcache.zig:92` `version: u16 = 3`、`:94` `header_size = 28`、`:98` `entry_header_size = 32`、`:87` `magic = "FGLY"`。以代码和 `docs/字形磁盘缓存格式规格.md` 为准，提交信息不改写（已推送，不 force push）。

- `[m] all` 同机 A/B：基线 c09f386 = 27.08 ms，A3 = 31.41 ms（+3–4 ms）。A3 未改 `advOf`/`bulkAdvs`/`prewarm` 一行，怀疑是「同进程多 8 MB blob 首次触页」，**没有单独埋点证明**。钉死办法：加 `FUN_DISK=0` 开关，同一份二进制开/关再跑同一页。
- 冷启（缓存目录清空）在修复后的二进制上还没重跑一轮；0.6 里的 15.01 ms 是热数字。

---
## 1　2026-12-22 22:2x　A3 字形磁盘缓存：首屏绘制段 147 ms → 19.6 ms

### 1.1　条件

| 项 | 值 |
|---|---|
| 页面 | `C:\Windows\TEMP\t24_zh_f.html`（中文长文，749 shapes / 540 distinct 字形 / 16px） |
| 构建 | `zig build -Dfast`（ReleaseFast） |
| 二进制 | 冷1 `mtime=18:15:48 bytes=5,704,192`；冷2 `18:21:17 / 5,705,216`；冷3+热1 `18:22:53 / 5,707,776` |
| 机器状态 | **不干净**：同机有 `zig` 编译在跑（PID 8100 累计 20–26 s CPU）。绝对毫秒按上界看，只比比例 |
| 缓存目录 | `%LOCALAPPDATA%\fun\glyphcache`（SYSTEM 身份下即 `C:\Windows\system32\config\systemprofile\...`） |
| 上屏方式 | `GDI 1:1`（Session 0 拿不到 swapchain，`hr=0x887A0022`），不影响字形与绘制口径 |

### 1.2　冷 / 热（同一页，同一二进制冷3↔热1）

| 轮次 | `[paint] doc` | `[glyph] rasterize` | `[glyphcache] hits/lookups` | `flush` | `[ttfp] open->pixel` |
|---|---|---|---|---|---|
| 冷1 | **163.60 ms** | 540（distinct=540） | 0 / 0 | ok=0 fail=0 | 515 ms（net 17） |
| 冷2 | **152.30 ms** | 540 | 0 / 540，puts=539 | **ok=0 fail=6**（`reject=write-fail`） | 515 ms（net 18） |
| 冷3 | **145.79 ms** | 540 | 0 / 540，puts=539 | ok=3 fail=0 skip=5 | 484 ms（net 18） |
| **热1** | **19.62 ms** | **11**（distinct=11） | **529 / 540**，puts=10 | ok=3 fail=0 skip=5 | **359 ms**（net 19） |

- **绘制段 145.79→19.62 ms（7.4×）**；最坏的冷1 163.60→19.62（8.3×）。
- 首屏 `open->pixel` 484–515 → **359 ms**（省 125–156 ms）。注意 `js=0`，本轮没跑 JS。
- 同一次运行里的第二帧 `[paint] doc`：冷 1.59 / 1.07 / 1.05，热 1.07 ms（热的那次 `rasterize=0`，全命中）。

### 1.3　像素对账（自己算的，不是抄的）

四张 BMP（`C:\Windows\TEMP\t24_a3_{cold,cold2,cold3,warm1}.bmp`，1000×700 / 24bpp / payload 2,100,000 B），逐字节比 RGB：

| 对比 | 结果 |
|---|---|
| cold vs cold2 / cold3 / warm1 | `diffpx=0 maxdiff=0`（各 700,000 px） |
| cold2 vs cold3 / warm1 | `diffpx=0 maxdiff=0` |
| **cold3 vs warm1**（同二进制，真正的冷↔热） | **`diffpx=0 maxdiff=0`** |

**结论：磁盘缓存只省了"重新光栅化"，没有替换结果。字形一个字都没糊，这是 A3 的立身之本。**

### 1.4　缓存文件（一个页面 → 3 个 `.bin`，共 137.9 KB）

| 文件 | 大小 |
|---|---|
| `g01af42c8bfbdf92e_f1_p16_s1_w400_y0.bin`（face1 / 16px / 525 字形） | 139,138 B |
| `g001225a01da32280_f0_p14_s1_w400_y0.bin` | 1,620 B |
| `g001225a01da32280_f0_p16_s1_w400_y0.bin` | 432 B |

文件名口径：`g<font_hash 前16 hex>_f<face_id>_p<px>_s<ss>_w<weight>_y<gamma>`。

### 1.5　判据对照

| 判据 | 结果 |
|---|---|
| `diffpx=0 maxdiff=0`（默认路径，不靠环境变量） | ✅ 六组全部 0 / 0 |
| 同页第二次 `[paint] doc` 显著下降，两个数都报 | ✅ 145.79 → 19.62 ms |
| 缓存失败一律软回落、打 `reject=` | ✅ 冷2 真实触发过：`flush_fail=6`、`reject=write-fail`，没崩、像素照样一致 |
| `zig build t2` 11/11 | ⏳ 待 1 号 报原文 |

### 1.6　未清的账（写在这里，别让它消失）

1. **`[m]` 单位 = 纳秒（ns），不是毫秒。** 已由程序自证：`text.zig:571` 的 `printMeasureSplit` 直接打
   `m_ns_decode / m_ns_all / ...` 原始变量，变量名自带 `_ns`；且四项之和与 `all` 自洽
   （冷1：`835300+766100+6939800+6633500+27788800+1847600 = 38,171,100`，`all=38,177,600`）。
   **凡看到 `[m] all=38177600` 一律读作 38.18 ms。**
2. **A3 之后 `[m] all` 似乎变慢了，这条没结案**：冷 38.18 / 33.04 / 30.94 ms、热 30.74 ms，历史基线 **28.23 ms**；
   `prewarm` 从 18.01 涨到 19.95–27.79 ms 而 `of_which_extent` 稳在 6.63–7.79 ms。
   本轮与编译并发，**不能据此判回归**，必须在干净机上复测一次再定论。
3. **`flush_fail=6` 的成因未定**：目录权限 / 两实例抢同一 `.bin` / `tmp→rename` 撞车，三种可能未排除。

---

## 2　2026-12-22 18:0x　P0-B `GGO_NATIVE` 自绘光栅：**判死**，15 μs/字 不可达

### 2.1　做了什么
`src/gfx/text.zig` +595 行（**595 增 / 0 删**，老 GDI 路径一行未动）：`GGO_NATIVE` 取轮廓 →
解析 `TTPOLYGONHEADER`/`TTPOLYCURVE`（`TT_PRIM_QSPLINE` 每段折 4 段线性，16.16 定点）→ 扫描线非零环绕填充 →
4×4 子采样得 0–255 覆盖率 → 进同一张图集。`ss` 仍恒为 1。

开关（同二进制）：`FUN_GLYPH_NATIVE=1` 启用、`FUN_GLYPH_GDI=1` 强制回退、`FUN_GLYPH_AB=1` 逐像素对账、
`FUN_GLYPH_TRACE=1` 逐字形 trace。**默认关**（`text.zig:539-553`）。

### 2.2　每字拆解（540 distinct，两轮）

| 段 | 轮1 | 轮2 |
|---|---|---|
| 合计 | `per=271 µs` / `total=146,115 µs` | `per=390 µs` / `total=210,623 µs` |
| 其中 `q1`＝GDI `GGO_NATIVE` 取轮廓 | **85,026 µs**（158 µs/字） | **121,280 µs**（225 µs/字） |
| `parse`（建边） | 86,963 µs | 127,369 µs |
| `fill`（填充） | 58,088 µs | 81,987 µs |
| `atlas`（上传） | 1,026 µs | 1,038 µs |
| 对照：`GGO_GRAY8_BITMAP` 整条（GDI 出灰度 + box + 上传） | **245 µs/字** | — |

**瓶颈在 GDI 自己**：`q1` 一次调用就 158–225 µs/字，把 `fill` 优化到 0 也只到 225。**只要还在调 `GetGlyphOutlineW`，15 μs 这条线跨不过去。**

### 2.3　灰度判据为什么不成立
`GGO_NATIVE` 返回的是**未 hinting** 轮廓：`U+2261`（三横）GDI 位图是 1 px 实心，自绘是 0.65 px 覆盖（笔画变细，不是整列偏移）。
24 字形 A/B：`mean=22.86–88.78/255`、`max=255`、`px>16 占 20–45%`、`shift=0`；`U+4E2D mean=65.75/255`。
→ **"4× 与原 1× 平均灰度差 ≤2/255" 对任何未 hinting 光栅器都不可能成立**（stb_truetype / FreeType 同理）。

### 2.4　判决
**不翻默认、不引 stb_truetype、停在这。** 转 A3（见 §1）。像素零变化：`diffpx=0 maxdiff=0`、`t2 11/11` 均过。

---

## 3　2026-12-22 17:5x　measure 批量取宽（T24）：86.4 → 22.8 ms

| 项 | 数 |
|---|---|
| `measure` 总耗时 | **22.8 ms**（716 ns/字；n=10673；31,799 B） |
| `[m]` 分项（ms） | `all=28.23` / `host=22.76` / `of_which_extent=6.66` / `prewarm=18.01` / `other=1.85` / `calls=10678:10673` |
| `collect` 预分配优化 | 1.1–2.5 → **0.94–1.0 ms**/实例（`ArrayListUnmanaged.append` 逐条扩容 → 一次 `alloc(u32, src.len+1)`） |
| 剩余 0.9 ms 的真实工作量 | UTF-8 扫描 + 排序去重 + `contains` |

**口径提醒**：`gap=0.00%` 是按构造（`other = all − seg`），**自证不是证据**；有信息量的是 `all=28.23` vs `host=22.76` 的 **5.47 ms（19%）**——那是窗口外 measure。

---

## 4　2026-12-22 17:2x　字体指纹 `font_id`：同字体不同 size，base 相同

`base = Wyhash(0, GetFontData 取到的 TrueType 字节)`；`font_hash = (base & 0x00FF_FFFF_FFFF_FFFF) | (face_id << 56)`。

```
[font_id] GetFontData(Arial -14) = 1036584 B
[font_id] arial-14 = 737665C9EAAFA895
[font_id] arial-16 = 737665C9EAAFA895   ← 与 14px 完全相同
[font_id] segoe-14 = 0E1225A01DA32280   ← 换字体立刻分叉
```

**这条证明了缓存键不会把 14px 和 16px 混成一条**（`GetFontData` 与 `lfHeight` 无关）。
退化路径（取不到字节时用 `family ++ lfHeight ++ ...`）**故意**含 `lfHeight`：宁可 miss，不许串味。
同一 `.ttc` 的两个 face 会返回同一份集合字节 → base 相同，**只有 `face_id` 能分开**，这就是它折进高 8 位的第二个理由。
单测 10/10（`zig test src\gfx\font_id_test.zig -lc -luser32 -lgdi32`）。

---

## 5　历史锚点（改之前的样子，对照用）

| 指标 | 曾经 | 现在 | 出处 |
|---|---|---|---|
| 首屏 `[ttfp]` CJK 长文 | **2,156 ms** | 359 ms（A3 热）/ 484–515（A3 冷） | 本文 §1、`PERF-口径.md:579` |
| 滚动每帧 | 9.9–12.1 ms | **0.19–0.25 ms**（≈253×，已封顶） | `PERF-口径.md` §4-D/4-F |
| `measure` | 86.4 ms | 22.8 ms | 本文 §3 |
| `[paint] doc`（540 字档） | 132–169 ms | 19.62 ms（A3 热） | 本文 §1 |
| 常驻 RSS | — | 34.2 MB（18.78 KB/元素） | `PERF-资源.md` |
| WPT | — | 7,371/8,187 = **90.04%**（合成测试） | `T7-E-WPT基线.md` |

---

## 6　口径与坑（每次都栽在这几条上）

1. **ns vs ms**：`[m]` / `[raster]` 打的是 **ns**，`[paint]` / `[ttfp]` 打的是 **ms**。看混一次就得出过 3 个数量级的假结论。
2. **`gap=0.00%` 不算证据**（按构造）；**`ratio=100.0%` 是判死视口优先光栅的判据**，不是"渲染很完整"的表扬。
3. **绝对毫秒不可跨轮比较**：同机有 `zig`/`maker` 在跑时，`[paint] doc` 能差 1.5×。报数前先 `Get-Process zig,maker,fun`。
4. **报数必带 `[bin]`**：`mtime_utc` + `bytes` 对不上，这轮数就不算（历史上被半成品二进制坑过两次）。
5. **`__zf_append` 与 `__zf_append_child` 是两回事**：子串 grep 会把死的认成活的，必须用整 token `__zf_append\b`。
7. **`FUN_OPEN` 喂 `file:///` 或裸 Windows 路径一律 `ok=false`**（`抓取 0 ms / 解析 0 ms`，`[ttfp]`/`[paint]` 全没有）。要真加载必须起本地 HTTP：`python -m http.server 18080 --bind 127.0.0.1` + `FUN_OPEN=http://127.0.0.1:18080/<file>`。拿 `ok=false` 的那一轮去比性能，等于在比错误页。
8. **`& exe *>&1` 抓不到原生程序的 stderr**：PowerShell 里读回日志是空文件，会把「没日志」误判成「加载失败」。要么 `Start-Process -RedirectStandardError`，要么 `cmd /c "exe 1>out 2>err & echo EXIT:%ERRORLEVEL%"`。
6. **`fs` 行号会漂**：文档里写行号必须"符号锚点 + 当轮重算"，`bridge.zig` 一晚上漂过 16 行。
