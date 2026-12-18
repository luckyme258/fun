# 待办 / 工单

状态取值：`待开工` · `进行中` · `阻塞` · `待复验` · `已完成`
最后更新：2026-12-18

## 状态总览

| 编号 | 事项 | 优先级 | 状态 | 前置 |
|---|---|---|---|---|
| T7-A | litehtml 落到 `third_party` 并接进 `zig build check` | P0 | 已完成 | — |
| T7-B | 真窗口 + DXGI swapchain + 事件驱动脏区 | P0 | 待开工 | T7-A |
| T7-C | 真页面上屏 + 导航与地址栏 | P1 | 待开工 | T7-B |
| T8 | C ABI 与命名空间改名 `zigfly` → `fun` | P2 | 阻塞（等接口稳定） | T7-C |
| T9 | 构建优化级别：`-Doptimize` 为何被拒 | P2 | 待复验 | — |

---

## T7-A　litehtml 落到 third_party 并接进构建

**状态**：已完成（2026-12-19）　**优先级**：P0
### 现状（2026-12-18 实测）

- `third_party/` 下只有 `quickjs`、`zig-quickjs-ng`，**没有 litehtml**。
- litehtml 只存在于 `ref/litehtml`，而 `/ref/` 被 `.gitignore` 整体排除（参考源码区，不参与构建）。
- `src/platform/litehtml_adapter.cpp`（18 KB）目前**只能**靠 `build/build_probe.bat` 手工编；该 bat 内写死 `PROJ` / `ROOT` / `OBJD` 三个绝对路径。
- `build.zig` 第 8 行自述：C/C++ 侧仍由该 bat 单独验证，还没接进来。

### 动作

1. 把 litehtml 源码固定进 `third_party/litehtml`（而不是继续依赖 gitignore 的 `ref/`）。
2. 在 `build.zig` 里用 C/C++ 源编译入口编 `src/platform/litehtml_adapter.cpp`，包含路径指向 `third_party/litehtml/include` 与仓库 `include/`。
3. 新增 check 子步骤：编通 adapter + 跑 `test/smoke_adapter.c`。
4. 收敛为单一路径后移除或降级 `build/build_probe.bat`，避免两条构建路径并存。

### 不做

- 不引 lexbor。litehtml 自带 `src/gumbo`，HTML 解析已经够用。

### 验收

- 一条 `zig build check` 能编通 adapter 并跑过 smoke，不需要手工 bat。
- `third_party/litehtml` 入库，clone 下来即可构建。

### 落地结果（2026-12-19）

- `third_party/litehtml`：209 个文件 / 3.68 MB，只留 `include/` + `src/` + `LICENSE` + `SOURCE.txt`（记来源 `646872a4`，2026-12-16）。
- `build.zig` 新增：`litehtml_mod`（静态库，77 个 .cpp + gumbo 12 个 .c）、`adapter_mod`（适配层 + 纯 C 探针）、`adapter` step，已挂进 `check`。
- 首次全量编 89 个 C/C++ 源约 6 分钟（Debug，卡在 `encodings.cpp` 787 KB 与 `char_ref_gperf.c` 564 KB 两个巨型查表）；热缓存后 `zig build check` 7.12 秒。
- 实测输出：`doc_create: OK` / `render#1: height = 328.0 px` / `draw: text=51 fill=2 border=5 marker=2 gradient=0 image=0 fonts=5` / `RESULT: OK`。
- `build/build_probe.bat` 已删除：它链接的 `.zig-cache\lh_obj\*.o` 早已不存在，是条死路径，留着只会误导。

### 风险

- litehtml 是 C++，需要 `linkLibCpp` 与 C++ 运行时；Zig 0.17 下 C++ 源与 libc 混链要实测。
- gumbo 是 C，和 C++ 侧混编时的包含路径要分开处理。

---

## T7-B　真窗口 + swapchain + 事件驱动脏区

**状态**：待开工　**优先级**：P0　**前置**：T7-A

### 动作

Win32 真窗口 + DXGI swapchain；`WM_PAINT` / `WM_SIZE` / 点击事件转成 `Damage` 区域；只提交脏区那一块。

### 验收

- 客户区尺寸与请求一致；拖动改尺寸跟随。
- 点击时打印本次 Damage 块数。
- 只补脏区的那一帧，与整帧重画**逐字节相等**。
- 关窗后进程退出，窗口句柄核 `left=0`。

### 硬约束（T6 实测教训，不做就会复发）

脏区必须**两笔**：先铺不透明根背景（`fillRect(0,0,w,h,bg)`），再画内容，两笔共用一个 clip。
T6 第一版"增量 == 全量"差 **44 个像素**，全部落在圆角卡片的抗锯齿边上——半透明覆盖压在同一像素上做颜色累加。铺底后 44 → 0。
litehtml 只重画元素自身背景，**根背景必须由我们先铺**。

---

## T7-C　真页面上屏 + 导航与地址栏

**状态**：待开工　**优先级**：P1　**前置**：T7-B

### 动作

litehtml 真页面上屏；地址栏输入 + 前进/后退 + 刷新；页面滚动走脏区。

### 验收

- 输入 URL 能出页面，滚动不掉帧、撕裂。
- 后退/前进复用已解析文档，不重复解包。
- 长时间连续滚动后内存不单调增长（图片缓存有上限）。

---

## T8　C ABI 与命名空间改名 `zigfly` → `fun`

**状态**：**阻塞**　**优先级**：P2
**触发条件**：T7-C 完成、`include/` 下对外头文件不再频繁变动。理由：T7 会改接口面，现在改要改两遍。

### 现状（2026-12-18 实测 grep）

排除 `third_party` / `ref` / `zig-out` / `.zig-cache` 后，**12 个文件**命中 `ZIGFLY|zigfly_host|Zigfly|zigfly`：

| 文件 | 命中性质 | 处理方式 |
|---|---|---|
| `include/zigfly/canvas.h` | 目录名 + 头文件保护宏 `ZIGFLY_CANVAS_H` + 全部 `zigfly_*` 类型与函数（约 30 个符号）+ `ZIGFLY_MAX_CLIP_DEPTH` + `ZIGFLY_GRADIENT_*` | 目录改 `include/fun/`，宏与符号统一 `fun_*` / `FUN_*` |
| `src/platform/litehtml_adapter.cpp` | `#include "zigfly/canvas.h"` + 全部符号调用 | 跟随头文件 |
| `test/smoke_adapter.c` | `#include` + 全部 `zigfly_*` + 探针文案 | 跟随头文件 |
| `test/smoke_litehtml.cpp` | 包含 + HTML 标题文案 | 跟随头文件，文案可选 |
| `src/shell/api.zig` | 注释文案 | 文案 |
| `build.zig` | 注释「Zigfly 构建入口」+ 头文件包含路径 | 跟随目录改名 |
| `README.md` | 标题 `# Zigfly`、目录树、正文 | 文案 |
| `docs/T1-适配层说明.md` | 接口文档正文 | 文案 |
| `docs/T2-字体层说明.md` | 度量样本文字 | ⚠ 见下 |
| `docs/壳层移植与来源清单.md` | 移植对照表 | 文案 |
| `test/probe_t2_text.zig` | `"Zigfly 中文渲染"` 测试样本 | ⚠ 见下 |
| `test/smoke_d3d11.zig` | 探针 banner 打印 | 文案 |

### ⚠ 唯一有真实风险的改动点

`test/probe_t2_text.zig:108` 的 `"Zigfly 中文渲染"` 是**字体度量样本**，不是标识符。
它的宽度 `222.84 px`（em 的 6.964 倍）是 T2 那 11 项断言里的基准值。**换字符 → 度量变 → 断言失效。**

两种处理，二选一：

- **A（推荐）**：当作纯测试文本保留，不跟随改名。工单验收时把它列进 allowlist。
- **B**：换新字符串，并用探针重新量出宽度后同步更新断言基准。**必须重跑探针拿真实数字，不许手算。**

同理 `smoke_adapter.c` 与 `smoke_litehtml.cpp` 的 HTML 标题里也有 `Zigfly`，属于渲染内容，不影响断言，但改了会改变探针截图上的文字。

### 验收

- `grep -r "ZIGFLY\|zigfly"` 排除 `third_party|ref|zig-out|.zig-cache` 后，只剩 allowlist（T2 样本字符串）。
- `zig build check` 全绿，五探针产物仍正常出图。
- 因尚未对外发布，**不留兼容 alias**，不做双符号并存。

---

## T9　构建优化级别：`-Doptimize` 为何被拒

**状态**：待复验　**优先级**：P2

### 现象

`zig build t6 -Doptimize=ReleaseFast` 报 `invalid option`，性能测试只能绕道手工 `zig build-exe -OReleaseFast`。

### 复验结果（2026-12-18）

`zig build --help` 只暴露 `-Drelease=[bool]`，**没有 `-Doptimize`**。Zig 0.17 的约定是 `-Drelease`，而 `build.zig` 用的是 `standardOptimizeOption`（`preferred_optimize_mode = .ReleaseSmall`）。

所以：**这不是 build.zig 的缺陷，是命令行用法错误。** 原先记的「build.zig 没有 -Doptimize 选项」这条要更正。

### 待办

- 确认 `-Drelease` 能否落到 `ReleaseFast`（性能测试要的不是 ReleaseSmall）。若不能，在 README 里写明手工 `build-exe -OReleaseFast` 的确切命令，避免下次再踩。

---

## 已完成（归档）

- T1 适配层、T2 字体层、T3 离屏渲染、T4 DrawList、T5 图片、T6 脏矩形——全部 ✅，`zig build check` 全绿，HEAD `86d5a84`。
- 2026-12-18：GitHub 仓库 `luckyme258/zigfly` → `luckyme258/fun`。仓库内代码零改动，仅本地 remote 切换；旧地址 301 重定向已验证。
- 2026-12-19：T7-A 完成——litehtml 固定进 `third_party` 并接进 `zig build check`，`build_probe.bat` 删除。
