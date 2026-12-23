# fun

用 **Zig + D3D11** 打造的低性能电脑友好的轻量级浏览器。

> 仓库：`github.com/luckyme258/fun`（**PUBLIC**，GPL-3.0-or-later；2026-12-22 实测页面标注 Public，此前写 PRIVATE 是错的）。代码前缀已是 `fun_*`/`include/fun/`、模块名 `fun_canvas`（T8 改名 2026-12-20 完成）。唯一保留的旧字是 T2 字号度量样本 `"Zigfly 中文渲染"`。

## 定位

- 面向低配 Windows 机器（如 AMD A4-5300 + HD 7480D 核显 + 8GB DDR3）的轻量浏览体验。
- 不套壳 Chromium / Electron，不啃大型 C++ 引擎（Ladybird、Servo 等）。
- 策略：**不翻译任何现成库的源码，能拿来用的直接拿来组合**——Windows 系统 API 优先，其次宽松协议的纯 C 开源库；自写的只留胶水层、浏览器壳和 D3D11 渲染对接。
- 参考对象：[Ladybird](https://github.com/LadybirdBrowser/ladybird)（独立引擎理念，BSD-2-Clause，不使用其代码）、[netsurf-browser](https://github.com/netsurf-browser) 系列库、[Lexbor](https://github.com/lexbor/lexbor)（仅浅克隆阅读源码，**未参与构建**）、[QuickJS-NG](https://github.com/quickjs-ng/quickjs)、[litehtml](https://github.com/litehtml/litehtml)。

## 自研 / 引用 / 仅参考：一眼看清

| 类别 | 定义 | 本项目对应 |
| --- | --- | --- |
| **自研**（GPL-3.0-or-later） | 本仓库自己写的代码 | 胶水层（`src/js/bridge.zig` + `script.zig`）、D3D11 渲染对接（`src/gfx/*`）、网络层（`src/net/*`）、页面层（`src/page/*`）、外壳层（`src/shell/*`，从作者另一个项目 QuickShark 改造而来）、工具与探针（`tools/*`、`test/*`、`include/fun/*`） |
| **引用**（静态链接，不改源码） | 宽松协议的纯 C / C++ 库，原样编进二进制 | [gumbo](https://github.com/google/gumbo-parser)（Apache-2.0）、[litehtml](https://github.com/litehtml/litehtml)（BSD-3）、[QuickJS-NG](https://github.com/quickjs-ng/quickjs)（MIT）、[stb_image](https://github.com/nothings/stb)（MIT / 公有领域） |
| **系统 API**（零依赖，不打包） | Windows 自带 DLL | [Direct3D 11](https://learn.microsoft.com/windows/win32/direct3d11/dx-graphics-overviews)、[DirectWrite](https://learn.microsoft.com/windows/win32/directwrite/direct-write-portal)、[WIC](https://learn.microsoft.com/windows/win32/wic/-wic-lh)、[WinHTTP](https://learn.microsoft.com/windows/win32/winhttp/winhttp-start-page)、[Media Foundation](https://learn.microsoft.com/windows/win32/medfound/microsoft-media-foundation-sdk)、[Win32](https://learn.microsoft.com/windows/win32/) |
| **仅参考**（不进构建、不链接、不拷代码） | 只读源码看写法 | [zfly](https://github.com/luckyme258/zfly)（**MPL-2.0**，同作者，已公开；v0.1.2 / 2026-12-22 起为 MPL-2.0，此前 v0.1.0–0.1.1 是 MIT、12-21 曾短暂 AGPL-3.0-or-later）、[Lexbor](https://github.com/lexbor/lexbor)（Apache-2.0，参考克隆已 gitignore）、[Ladybird](https://github.com/LadybirdBrowser/ladybird)（理念参考，BSD-2-Clause） |

一句话记法：**`third_party/` 里的都是"引用"；`src/`、`tools/`、`test/`、`include/` 里的是"自研"；`ref/` 里的只是"参考"，连构建都不进。**

## 组件清单：哪些直接拿来、哪些自己写

### 解析与脚本（引用开源库静态链接；其中 QuickJS 的 Zig 绑定是【自研】）

> ⚠️ **版本前提（2026-12-18 实测修正）**：本机 `zig 0.17.1` 已**移除 `@cImport`**（`error: invalid builtin function: '@cImport'`），`zig translate-c` 仍在。文档中所有"经 `@cImport` 调用 C 头"的说法，实际落地方式都是二选一：① 先 `zig translate-c` 生成 `.zig` 绑定再 `@import`；② 只手写用到的那几十个 `extern` 声明与 `GUID` 常量。已实测的替代路径见 `docs/壳层移植与来源清单.md` 末节。
>
> 同一版本另外两处会直接编不过的删除（T3 实测踩到）：`std.heap.GeneralPurposeAllocator` 已移除（用 `page_allocator` / 新的分配器）；`std.fs.cwd()` 已移除（文件系统改为 `std.Io.Dir` + `Io` 实例，或直接调 `CreateFileW`）。

| 模块 | 选用 | 语言 / 协议 | 说明 |
|---|---|---|---|
| HTML5 解析 | **【引用】**[gumbo](https://github.com/google/gumbo-parser)（`third_party/litehtml/src/gumbo`，0.14.1；**上游仓库已归档**，故随 litehtml 固定版本入库） | C / Apache-2.0 | 随 litehtml 入库的 12 个 `.c`，解析结果直接建 litehtml 元素树 |
| JS 引擎 | **【引用】**[QuickJS-NG](https://github.com/quickjs-ng/quickjs)（`third_party/quickjs`，源码已入库） | C / MIT | 小巧完整，支持 ES2020，自带测试集 |
| QuickJS 的 Zig 绑定 | **【自研】**（`translate-c` 生成 `quickjs_c` 模块，见 `build.zig`） | Zig | 直接绑 C API：DOM 桥要摸 `JSValue`、`JS_SetPropertyStr` 这类底层调用，多一层封装反而碍事；不引第三方绑定包 |
| CSS 语法 / 层叠 / 计算样式 / 选择器匹配 | **【引用】**[litehtml](https://github.com/litehtml/litehtml) **内置**（`src/css_parser`、`css_properties`、`css_selector`、`stylesheet`、`style`） | C++ / BSD-3 | 不引 libcss；选择器匹配、继承、`var()` 均已实测可用（见 `docs/T7-SITE-真实站点体检.md`） |
| 布局排版 | **【引用】**[litehtml](https://github.com/litehtml/litehtml) | C++ / BSD-3 | 现成 HTML/CSS 布局+渲染库（block/inline/flex/表格）；用 `zig c++` 编成静态库，C 接口包一层调用 |
| Bidi 双向文本（若需跨平台） | **【未引入】**[SheenBidi](https://github.com/Tehreer/SheenBidi) | C / Apache-2.0 | 备用；Windows 上 DirectWrite 已覆盖 |
| SVG | **【未引入】**[plutosvg](https://github.com/sammycage/plutosvg) / [nanosvg](https://github.com/memononen/nanosvg) | C/C++ / MIT、Zlib | 起步可暂缓，后续再补 |
| Canvas 2D | **【未引入】**[nanovg](https://github.com/memononen/nanovg) / [Blend2D](https://github.com/blend2d/blend2d) | C / C++ / Zlib | 起步可直接用 D3D11 画矩形/文字，够用再说 |
| CPU 软件光栅兜底（二期可选） | **【未引入】**[z2d](https://github.com/vancluever/z2d)（上游 URL 依赖） | 纯 Zig / MPL-2.0 | 无 GPU/WARP 时的纯 Zig 2D 光栅，可做离屏和 SVG 底；仅作为独立依赖链接，不改其源码（MPL-2.0 是文件级 copyleft，与 GPLv3 显式兼容，不影响本项目 GPL-3.0-or-later 主体） |

NetSurf 全家桶（均为 C + MIT，可按需取用，镜像见 [netsurf-browser](https://github.com/netsurf-browser)）：[libdom](https://github.com/netsurf-browser/libdom)、[libhubbub](https://github.com/netsurf-browser/libhubbub)、[libparserutils](https://github.com/netsurf-browser/libparserutils)、[libwapcaplet](https://github.com/netsurf-browser/libwapcaplet)、[libsvgtiny](https://github.com/netsurf-browser/libsvgtiny)、[libnsgif](https://github.com/netsurf-browser/libnsgif)、[libnsbmp](https://github.com/netsurf-browser/libnsbmp)。

### 系统 API（Windows 自带，零依赖，不翻译不编译）

| 模块 | 选用 | 说明 |
|---|---|---|
| 图形渲染 | **【系统 API】**[Direct3D 11](https://learn.microsoft.com/windows/win32/direct3d11/dx-graphics-overviews)（DXGI SwapChain） | d3d11.h / dxgi.h 经 `zig translate-c` 生成绑定后调用（`@cImport` 已从 0.17.1 移除），COM 虚表零开销 |
| 文字排版 | **【系统 API】**[DirectWrite](https://learn.microsoft.com/windows/win32/directwrite/direct-write-portal)（+ D2D1 可选） | 字形整形、字体回退、Bidi、文本测量 |
| 图片解码 | **【系统 API】**[WIC](https://learn.microsoft.com/windows/win32/wic/-wic-lh)（Windows Imaging Component） | 直接解 PNG / JPEG / GIF / WebP / TIFF |
| 网络 HTTP/HTTPS | **【系统 API】**[WinHTTP](https://learn.microsoft.com/windows/win32/winhttp/winhttp-start-page) | TLS、代理、重定向、Cookie 管理全带 |
| 加密 / 证书 | **【系统 API】**[CNG](https://learn.microsoft.com/windows/win32/seccng/cng-portal) / [Schannel](https://learn.microsoft.com/windows/win32/com/schannel) | 随 WinHTTP/Schannel 使用 |
| 音视频播放 | **【系统 API】**[Media Foundation](https://learn.microsoft.com/windows/win32/medfound/microsoft-media-foundation-sdk) | H.264/AAC 等系统硬解 |
| 窗口 / 输入 / IME | **【系统 API】**[Win32 API](https://learn.microsoft.com/windows/win32/) | 窗口、消息循环、鼠标键盘、中文输入法、剪贴板 |

图片解码用 **【引用】**[stb_image](https://github.com/nothings/stb)（C，MIT / 公有领域双选，已入库 `third_party/stb`，见 T16）。备选替代（非首选）：libcurl（C）联网；HarfBuzz（C++, MIT）+ SheenBidi 做文字；libmpv 做媒体（注意 GPL/LGPL）。

## 需要自己写的部分（仅剩这些）

1. **胶水层（自研部分里最大的大头）**：把 litehtml 的元素树接到 QuickJS 上（`document`、`element`、事件回调、WebIDL 风格绑定）。代码在 `src/js/bridge.zig`（**6,551 行**）+ `src/js/script.zig`（**645 行**，页面脚本宿主：内联 `<script>` / 外链 `<script src>` / `type="module"` 的 ESM 加载器 / 微任务抽干）+ `src/js/qjs_mod.c`（引擎宏的 C 口），进度见下表 T7-E。
2. **浏览器逻辑**：导航、历史、标签页、窗口壳、页面加载流程。
3. **渲染对接**：实现 litehtml 的 draw 回调 → 翻译成 D3D11 绘制调用。
4. **事件循环整合**：Win32 消息循环 ↔ QuickJS `JS_ExecutePendingJob` ↔ 定时器。

> 现状：第 1 项是唯一的大头，已到 C17（真页面 `#root` 挂 React 跑通；WPT 已于 2026-12-20 在 C17 之后复跑，`dom/nodes` **64.62%**）；第 2 项的外壳层已从 QuickShark 移植（`src/shell/`）；第 3 项已由 T1–T7-A 打通；第 4 项已由 T7-B 接上真窗口（GDI 路径全绿）。

## D3D11 绘制参考：zfly（原 MyZig / zcat）

D3D11 绘制层不自己造轮子，绘制后端与文字排版的做法参考同作者的自研 GUI 框架 **zfly**：<https://github.com/luckyme258/zfly>（原项目名 MyZig，Zig 包名 `.zcat`，Zig 0.17.1，协议 **MPL-2.0**——v0.1.2 / 2026-12-22 起）。

说明：本项目**不依赖** zfly 编译——`build.zig` 没有外部模块依赖，`.zig` 源码里只有注释级引用（写法来源）；参考实现见上面链接。

**协议关系要说清楚**：fun 是 GPL-3.0-or-later，zfly 是 **MPL-2.0**（2026-12-22 起；本节此前写 AGPL-3.0 是 12-21 的旧状态，已按 `LICENSE` 与 v0.1.2 tag 复核更正）。两者只在本项目**注释与实现思路**层面有借鉴（`src/gfx/dx.zig` 等由同一作者从 zfly 移植并改写）。合规由两条各自成立：① **MPL-2.0 与 GPLv3 兼容** —— MPL-2.0 §3.3 允许把 MPL 代码作为 Larger Work 的一部分按 GPL 分发，义务是保留原文件的版权与许可声明（`src/gfx/*` 已保留出处注释）；② 更直接的一条：作者本人对两份代码均有著作权，可自行再许可。第三方若要从 zfly 取代码，按 zfly 的 MPL-2.0 处理即可（**文件级** copyleft，不传染整个项目，也不是 AGPL 那种网络服务条款）。逐项记录见 [`THIRD-PARTY.md`](THIRD-PARTY.md)。

可直接借鉴/复用的模块：

| 模块（`src/` 下） | 作用 |
|---|---|
| `d3d11_backend/backend.zig`、`dx.zig` | D3D11 设备/交换链/管线 + COM 封装、顶点池、SDF 圆角图元、脏区局部重绘、sRGB 渲染目标 |
| `d3d11_backend/atlas.zig` | 纹理图集（字形/图标合并、回收降级） |
| `dwrite_text/text.zig`、`raster.zig` | 文字层：字形光栅化、分相位缓存、中英文同图集、行基线/行高处理 |
| `win32/window.zig`、`ime.zig`、`clipboard.zig` | Win32 窗口/消息循环、中文输入法组合串、剪贴板 UTF-16↔UTF-8 |
| `image/decode.zig`、`sync/pipe` | 图片解码（已集成 stb_image）与异步解码管线 |
| `scene/scene.zig`、`diff.zig`、`core/frame_arena.zig` | 场景树、脏区 diff、帧 arena 分配 |
| `layout/grid.zig`、`layout/layout.zig` | 自研 flex 布局思路（可对照 litehtml 输出） |

集成时注意：zcat 当前把「状态 → 视图 → Scene → 批渲染」整套都做了，fun 若只要绘制后端，应只引 `d3d11_backend` + `dwrite_text` + `win32` 这几个相对独立的模块，不要整体套它的 UI 框架；两者 Zig 版本需保持一致（0.17.1）。

### 参考 zfly 的收益

- **省时间**：D3D11 全套 + 文字层 + Win32 窗口/IME/剪贴板 + 图片解码这些底层活从零写要几周甚至几个月（还要调大量坑），复用后几天到一两周即可接上，精力集中到 litehtml / QuickJS 的胶水层。
- **省体积**：系统 DLL（D3D11 / DirectWrite / WIC / WinHTTP）不打包，加上 zcat 自身 ReleaseSmall 约 677 KB，成品预计个位数 MB。
- **省心**：经过实战验证的成熟代码（中英文图集、IME 组合串、脏区重绘等），少写少错，维护单点。
- 注意：只拎低层模块，不搬 UI 框架；若与 zcat 的 scene 有耦合，拆接口适配即可；Zig 版本锁 0.17.1。**若要整目录取用 zfly 的代码，需按它的 MPL-2.0 处理**（保留版权与许可声明，改动过的 MPL 文件继续以 MPL 公开；MPL-2.0 与 GPLv3 兼容，不会要求整个项目改用 MPL。本项目现做法仍是只借鉴写法、自行改写，故整体为 GPL-3.0-or-later）。

## 构建与集成要点

- 纯 C 库（gumbo、QuickJS、SheenBidi、stb_image）：`zig build` 直接编译其 `.c`，或用 `zig cc` 产出静态库；C 接口一律经 `zig translate-c` 生成的绑定（或手写 `extern`）调用，再包一层 Zig 风格薄封装（参考 MyZig 封 D3D11 的方式）。
- litehtml（C++）：用 `zig c++` 编成 `.lib` / `.a` 再链接，不翻译。
- 跨语言内存归属明确：QuickJS 的 `JSValue` 必须走其 API 释放，不与 Zig allocator 混用。
- 协议合规：`third_party/` 下保留各库的 `LICENSE`（gumbo 为 Apache-2.0，`third_party/litehtml/src/gumbo/LICENSE` 随库入库；litehtml BSD-3 在 `third_party/litehtml/LICENSE`），注明来源提交；修改过的第三方代码须标注“已修改”。目前入库的第三方代码：`third_party/quickjs`（MIT，原样保留）、`third_party/litehtml`（BSD-3 + 内置 gumbo，来源见 `SOURCE.txt`）、`third_party/stb`（stb_image 单头文件，MIT / 公有领域双选——**没有独立 `LICENSE` 文件，许可声明写在 `stb_image.h` 文件尾**，本项目取 MIT 分支）；逐项清单见 `THIRD-PARTY.md`。**仓库里没有 Lexbor / libcss 的代码**，只有一个不进构建的 `ref/` 参考克隆。

### 依赖引入方式

- **外部 Zig 包**默认直接引上游 URL（`build.zig.zon` 的 `.url`/`.hash`，`zig fetch --save` 自动填），不 clone 到项目、不 vendor。二期 z2d 这样引入即可（`minimum_zig_version = "0.17.0"`，与 0.17.1 兼容）。
- **例外：QuickJS 引擎源码已 vendor 进 `third_party/`**（只 vendor 引擎本体，不 vendor 任何 Zig 绑定包）。原因：固定 0.18.0 这一版、离线可编、构建可复现。处理：
  - （历史）曾 vendor `mitchellh/zig-quickjs-ng` 并为 Zig 0.17.1 打过 5 处补丁；T7-E-0 起改为 `translate-c` 自绑，该目录已于 2026-12-20 剔除（它自带一份 quickjs 源码，与固定版引擎重复）。
  - `third_party/quickjs`：[QuickJS-NG](https://github.com/quickjs-ng/quickjs) 上游 commit `c73f301` 的源码（去除 `.git`），原样保留 + 其 `LICENSE`（MIT）。
  - 项目 `build.zig` 直接把 `third_party/quickjs` 的 5 个 C 文件编成静态库 `quickjs-ng`，再用 `translate-c` 生成 `quickjs_c` 模块，供 `src/js/script.zig` 以 `@import("quickjs_c")` 调用。
- **[zfly](https://github.com/luckyme258/zfly)（原 MyZig / zcat，MPL-2.0）**：仅作实现参考与移植来源，**不进构建、不链库**。本项目 `build.zig` 无外部模块依赖，`zig build` 只吃仓库内源码 + `third_party/`。协议关系见上节说明。

### 低配机器优化重点

- 字形图集缓存、绘制合批；
- 纹理复用、内存走 arena / 对象池，减少 allocator 压力；
- 避免复杂后处理 shader，2D 合成 / Canvas / 视频纹理足够；
- 准备 WARP（软件光栅）回退路径，兼容老驱动；
- 真正的性能瓶颈在 CPU（JS 执行、样式计算、布局），解析与 JS 直接复用 C 库原生性能。

## 实施进度（按任务号）

任务拆成 T1–T7，逐块落地、每块都要有可跑的验收数字。表里引用的源码行号是 **2026-12-23 复核值**——源码一动就会漂，认符号名（函数名）比认行号可靠。

| 任务 | 内容 | 状态 |
|---|---|---|
| T1 | litehtml 适配层（纯 C ABI + 30 个虚函数转发） | ✅ 完成，`docs/T1-适配层说明.md` |
| T3 | D3D11 离屏渲染器（设备/RT/清屏/矩形/读回） | ✅ 完成，硬件驱动 feature_level 11_0，6/6 像素探针命中，`docs/T3-离屏渲染说明.md` |
| T2 | DirectWrite 字体层（真实字体度量 + GDI 灰度字形 + 图集 + 文本图元） | ✅ 完成，11/11 像素对账命中，`docs/T2-字体层说明.md` |
| T4 | DrawList + 2D 光栅原语（圆角/边框/裁剪栈） | ✅ 完成，19/19 像素对账命中，`docs/T4-DrawList说明.md` |
| T5 | 图片支持（WIC + `draw_image` + 背景语义） | ✅ 完成，17/17 像素对账命中，`docs/T5-图片支持说明.md` |
| T6 | 增量重绘（脏矩形 + 区域提交 + 图片去重） | ✅ 完成，16/16 像素对账命中（增量 == 全量逐字节相同），实测只补一块脏区快 4.45×/13.36×/13.69×（240p/720p/1080p），`docs/T6-脏矩形说明.md` |
| T7-A | litehtml 进主构建（源码固定进 `third_party` + 静态库 + 纯 C 探针） | ✅ 完成，`zig build adapter` 出 `RESULT: OK`（text=51 / fill=2 / border=5 / marker=2 / fonts=5），`docs/TODO.md` |
| T7-B | 真窗口 + DXGI swapchain + 事件驱动脏区 | ✅ 完成：GDI 上屏全绿（13/13，0px 差）；DXGI 真 swapchain 待 Session 1 复验 |
| T7-C | 真页面上屏 + 导航与地址栏 | ✅ 完成 17/17（`zig build t7c-page`） |
| — | JS 路线评估：整页重建到底多贵 | ✅ 完成，ReleaseSmall 实测 16.25 / 53.63 / 189.40 ms（S/M/L = 2.8/11.5/41.9 KB），**否决整页重建**；同时确认 litehtml 的树可变（`appendChild`/`set_attr`/`render_if_needed`），改走「改树 + 重排」= 0.81 / 5.28 / 20.50 ms。详见 `docs/T7-JS支持路线评估.md` |
| T7-D | 可变树验证（改节点 + 重排 + 指令对账） | ✅ 完成，34/34 断言 PASS。改属性 0.13 ms、改结构 6 ms（渲染树重建固定税）、重排 4–5.9 ms；6.4 KB 页面单次改动 ≈4.9–11.9 ms，对照整页重建 ≈24 ms。上游零改动，`docs/T7-D-可变树验证.md` |
| T7-E | QuickJS 接入 + DOM 绑定（**唯一自研核心**） | 🚧 **90.04%**：WPT `dom/nodes` **7,371 / 8,187**（2026-12-22 `wfull38`，逐文件 DOWN 0；开工基线 2,374 条 / 65.96%，累计 **+4,503 过**）、`dom/ranges` 41/88（仍是 C13 时点未复跑）；哨兵 React 18.2 与 Vue 3.5 全绿。逐档：E 1.82% → C13 64.36% → C17 64.62% → 2026-12-22 **90.04%**。`docs/T7-E-WPT基线.md`（**只读快照**，判断当前进度只认本表与 `docs/TODO.md` 顶部） |
| T7-W | WPT 跑测器（判卷器）语义对齐 | 🚧 进行中。已修三处：`setup()` 同步执行回调、`async_test(fn)` 把 `t` 传进回调、`__finalize()` 把未结束用例记 timeout（防 tests 分母缩水）。`docs/TODO.md` §T7-W |
| T7-F | iframe / 子文档加载（多文档模型 + load 事件） | ✅ 完成（2026-12-20）：**T7-F-A** DOM/事件层（`contentDocument`/`contentWindow`/12 个 `on*`/异步 `load`，`zig build t7e-iframe` A1–A22 PASS）；**T7-F-B** 子文档真上屏（`src/page/frames.zig`：同一 canvas 上第二份文档、画在父文档之后、裁剪 = 盒子 ∩ 内容区、命中翻译到子文档坐标，`zig build frames` B1–B9 PASS）。已知限制：不参与父页面层叠上下文、内容来自宿主回调（`net` 未接）、点击尚未穿透到 shell、嵌套 iframe 不扫。`docs/TODO.md` §T7-F |
| T7-S | 真实站点体检（抓真电商站跑 litehtml） | ✅ 完成，`onlyeuro`（Shopify，内联 CSS 后 871.7 KB）首屏 **≈441 ms**（建树 424 ms / 布局 13.2 ms / 绘制 3.8 ms），页高 5,765 px，522 条文字指令；删 CSS 后页高 30,499 px（**CSS 压缩 5.3×**，flex/grid 生效）。**纠正**：litehtml 其实支持 `var()`（最小样例像素精确）。真实短板是**宿主没加载图片**：适配层的 `load_image` / `get_image_size` / `draw_image` 三个回调都已转发（`src/platform/litehtml_adapter.cpp`），是 `src/page/host.zig` 的 `cbLoadImage` 只登记 URL 并直接 `return 0`，所以 `image_id` 恒 0。`docs/T7-SITE-真实站点体检.md` |
| T10 | 时间仪表（六段分档 + JSON 基线） | ✅ 完成：`zig build bench -Dfast`，基线（20 轮中位，commit `3474ac2`）s **36.5** / m 81.5 / l 261.1 / script 44.4 ms；`s` 抖动大（36.5–51.0），对外只报中位 + p95。`docs/PERF-口径.md` |
| T10-B | 资源仪表（内存 / 分配 / CPU / 体积 + JSON 基线） | ✅ 完成：`zig build bench-res -Dfast -Dalloc-perf=true`。实测每元素 **18.7 KB 存活 + 62.5 次分配**（四夹具线性拟合误差 <1%），单页固定成本仅 147 KB/文档；l 页 rss 34.2 MB、CPU 234 ms。`docs/PERF-资源.md` §11 |
| T15 | 外链 CSS（`<link rel=stylesheet>` + `@import` + 硬限） | ✅ 完成：`zig build css` PASS（相对/绝对 URL 解析、`@import` 递归、字节上限、失败不阻塞主文档）；钩子 `FUN_DBG_CSS` 打每次 `import_css` 的去向。`docs/TODO.md` §T15 |
| T16 | 图片管线（内存解码 + 解码即缩放 + LRU + 宿主三个回调） | ✅ 完成：弃 WIC 内存流，改 `src/gfx/imgdec.zig` + `third_party/stb`（按 myzig 做法：内存解码、解码即缩放），`zig build images` 14/14 PASS；`src/page/images.zig` 做 LRU 纹理槽；宿主 `load_image`/`get_image_size`/`draw_image` 全接上，钩子 `FUN_DBG_IMG`。**T16-B**（大图解码代价进资源仪表）是工单，未开工 |
| T17 | 外壳体验四件（可感知反馈） | ✅ 2026-12-22，`ae59dea`：地址栏下 3px 进度条（按真实经过时间推进，完成后再亮 240ms）/ `WM_MOUSEMOVE` 命中 `<a href>` 变手型 + 链接盒子铺淡蓝底 / 按下位置 170ms 淡出蓝点 / `[perf]` 抓取·解析排版·脚本 分段日志 |
| T17-A | 首屏先出（脚本前先上屏一帧） | ✅ `page.zig` 拆成 `openShell` / `runScripts`，`host.defer_scripts` 让探针与 bench 语义不变；实测必应页「可滚高度」早于脚本阶段打印 |
| T17-B | 4xx 错误页说人话 | 🚧 编译通过，**未真机复验**：4xx 单独出「网站拒绝了这次请求（HTTP nnn）」，不再把 650 字节错误页当正文排版；空白页给三行成因 |
| T18 | **发布档崩溃** | ✅ **已结案（2026-12-22，`491698e` 修复 + `d35213f` 落档）**：真因**不是**二次 `fun_doc_render` 重建树，而是 `text.setPrewarmSource(p.html)` 存了**借用**切片、`openPage` 返回即 `free(p.html)`，下一次 `measure` 的 `prewarm` 扫到已释放的页。定位手段：桌面档崩溃偏移 `0x7b3cc`，而 `.pdata` 圈定函数区间 `[0x7b1f0, 0x81479)`、该函数里只引用字符串 `'bulk advance '` → 直指 `prewarm`。修法：改成自持拷贝。验收：1x / 2x / 3x 缩放全部退 0 次崩溃、`zig build test` 10/10；详见 `docs/T18-发布档崩溃-2026-12-22.md` §8。**口径**：这一条此前只挡「发布档出货」，不挡 `-Dfast` 桌面帧计时 |
| T19 | **parse 慢的真因归因** | ✅ 2026-12-22：必应页 104 KB / 478 元素，2.8 s 里 gumbo **7 ms**、建 DOM **24 ms**、图片 **56 ms**、**`el_link` 2.25 s**。网络已被证伪（bench 用假地址，94 次 `import_css` 全 `bad_scheme`，一次 HTTP 没发，2.2 秒照样在）。`docs/PERF-parse归因-2026-12-22.md` |
| T19-A | `import_css` 复用接收缓冲 | ✅ `828ca33`：原来每次回调都 `std::vector<char>(512*1024)`（值初始化=整块清零），94 次 = 48 MB 无谓写；改 `thread_local` + `new char[]`。`pa: el_link` **2277 → 745 ms**，file 页 parse **2808 → 1392 ms**（debug 档） |
| T19-B | `Caps.max_sheets = 8` 太小 | ✅ **已修（2026-12-22，`877c483`）**：必应一页 94 张样式表，旧闸只收前 8 张、**86 张被 `too_many` 静默丢弃** → 排版必失真。**张数只做防呆，真闸挪到该管的维度**：`max_sheets` 8 → **128**，`max_total_bytes` 1.5 → **4 MB**，`prefetch.max_urls` 32 → **64**，另加 `FUN_CSS_CAP=<张数>,<总KB>` 现场覆盖（写错/越界保留默认）。取证四层：40 张表的合成页（`FUN_CSS_CAP=8` 时 `too_many` 32 行，默认档 0 行、`[pf] css urls=40 ok=40`）、`zig build css` **8/8**（新增 A6：第 40 张表的 139 px 顶住页高 = 顺序生效）、单测「默认限额要能收下 40 张」、`[mem] peak_rss` 40,904 KB 不变。`docs/T19-B-样式表张数闸-2026-12-22.md` |
| T20 | 适配层只编一次（构建结构：litehtml C++ 静态库不再被每个 step 重编） | ✅ 完成，`AGENTS.md` §9.13 |
| T21-A | `script` 段三段拆解（`rt` / `install` / `run`） | ✅ 完成 2026-12-22：建引擎 **0.36–0.95 ms**、装 prelude **35.0–35.6 ms（97%）**、页面自己脚本 2.5 ms；`Page.hasAnyScript()` 让无脚本页整段归零（`l` 页 120.3 → **0**）。剩余底价交 T21-C（qjsc 预编译，5–10 ms，已延后）。`docs/PERF-口径.md` §4-B |
| T22 | **交互帧口径**（bench 六段之外的第二种仪器） | ✅ 完成 2026-12-22：`FUN_FRAME=1` 打 `[frame] full\|chrome\|content build/submit/present/total`；真页首帧 **44.59 ms**（build 35.31 主要是 layout）、稳态滚动 **7.8–10.1 ms**，并且量出 present 里 **96% 是 GPU→CPU 回读**而非 BitBlt。`docs/PERF-口径.md` §4-C |
| T23 | **把滚动从 GPU 路径里整个搬出去** | ✅ 完成 2026-12-22（三小步，每步都做像素等价验收 `diffpx=0 maxdiff=0`）：**T23-b** 条带绘制 + 一帧一次 DC（`967518e`）；**T23-c** 环形像素带 + RT 只当刻录机，滚动帧零 GPU（`b88761e`）；**T23-d** 主循环轮询改事件驱动阻塞等待（`aee4659`）。典型滚动帧 **9.9–12.1 → 0.19–0.25 ms**、事件→像素 **0.25–0.26 ms**。`docs/PERF-口径.md` §4-D/§4-E/§4-F/§4-G |
| T23-f | 图集脏行上传（`dirty: bool` → `dirty_y0/y1` + `D3D11_BOX`，只传脏行带） | ✅ 2026-12-22 `39dd84f`：原来每个文字 run 都把 1 MB 图集整页重传；改后冷绘制中位 **27.7 → 10.8 ms**、`text` 26.4 → 10.1、`full` 首帧 **44.59 → 中位 21.3 ms**，像素 `diffpx=0`、`t2` 11/11。`docs/PERF-口径.md` §4-I |
| T24 | **JS 能力上限抬升**（这台 2 核机器的上限 + 硬预算 + 站点级策略） | 🚧 立单 2026-12-22 `4ded2eb`：A 光栅离开关键路径 / B `class` 类脱离全文档 / C JS 时间控制 / D 能力阶梯 D1–D6。`docs/T24-JS能力上限抬升-2026-12-22.md` |
| T24-0 | **静置自持重绘环**（静置 17.8% CPU 的真因）取证 + 修复 | ✅ 2026-12-22 `2aebce0`：`scripts_done` 恒 false → 走 `script_pending`，但主循环 chrome 分支永远抢先 + `tickProgress` 在 `loading` 时每轮无条件置脏 → `loadFinished()` 永不执行 → `loading` 永真。修后三场景静置 **CPU 0.00% / 0 帧**（修前 tiny 230 fps / 6.5%、长页 265 fps / 9.1%），`[perf] 脚本` 行首次出现。`docs/PERF-口径.md` §4-K |
| T24-E | **度量不许复用光栅化**（`measure` 慢路径曾调 `cellFor`→`rasterize` 只为拿一个宽度） | ✅ `a07bf84`：改走 `advOf`（DWrite 设计单位 × scale，退路 GDI `GetTextExtentPoint32W`）+ `cp→宽度` 表，并加 `FUN_ASSERT_MEASURE=1` 让违规直接 panic。中文 **48131 → 2759 ns/B**、`fun_doc_create` **1589 → 141/212 ms**、`ttfp` **2156 → 359 ms**、`[atlas] miss` 4716 → 554、`diffpx=0`、`t2` 11/11。**验收未达线**（create ≤80 / ttfp ≤150），差额已拆账：建树 ~50 ms + paint 冷光栅 135 ms → 交 T24-A。`docs/PERF-口径.md` §4-J |
| T24-A | 光栅离开关键路径（A1 视口优先 / A3 磁盘字形缓存） | 🔽 **A1 视口优先已证否**（2026-12-22 `f8a2620`）：`[paint] visible=754 total=754 **ratio=100.0%** clip=0.0%` —— litehtml 在 `document::draw` 里**已经按 clip 只遍历可见行**，一页没有被裁掉的字，「视口优先」那 40% 可省空间不存在，判据 ≥60% → 停手。paint 132 ms 只能从「降单字光栅成本」（`GGO_NATIVE` 扫描线，单字 ≤15 μs）里拿。**A3 磁盘字形缓存仍在推进**：契约已定（`E:\fun_wt\docs\glyphcache-接线契约.md` 8,612 B），`diffpx=0` 四条必要条件已钉死 |
| T25 | **站点级 JS 策略**（`full` / `read` / `off` 三档 + 自动判别） | 🔽 **已降级为备选**（2026-12-22，用户重新定方向：「JS 我们肯定避不了的」）。判别器本体已做完并冻结：混淆矩阵 **`full→off = 0`、`off→full = 0`**，17 站一致率 **16/17**（唯一 miss 是 GitHub——前 200 KB 只装下全页 9% 文本、`p=0` 无结构，属能力边界不是逻辑错，代价只是多跑一次 JS，白屏为 0）。资产全部保留在 `C:\Windows\TEMP\t25_profile\`：`vectors.csv` 17×15、`vectors.md`、`discriminator.py` 314 行、`T25-判别器规格.md` 20,003 B。**两条可复用的方法论**：① `maxdiv` 在截断页会虚高（分母被切小），故截断页判 `off` 必须 `p ≥ 15`；② 兜底判据用「inline ≥3 KB 或 refs ≥3」布尔，不用字节阈值（36氪 内联 21.8 KB 会被 50 KB 阈值错杀）。`docs/T25-站点级JS策略-2026-12-22.md` |
| **T26** | **JS 预热 / 预编译（新主线）**：每页 255 KB prelude 重编 `shim_c` 30–38 ms 能不能省掉 | 🚧 **进行中**，2026-12-22 立单（**T26-A 已于 12-23 落地：module 侧的加载器不再是障碍**，见下一行）。**四问已钉死行号**：① 一次文档加载 = 一个 Runtime + 一个 Context，**进程级零复用**（`Script.init` 里的 `JS_NewRuntime`/`JS_NewContext`，`script.zig:169`/`:175`；创建点 `page.zig:211`；`Script.deinit` 在 `script.zig:202-203` 销毁）；② 源码直喂 `JS_Eval`，**bytecode 从未产生过**（`evalNul` 里两处 `JS_Eval(..., JS_EVAL_TYPE_GLOBAL)`，`script.zig:126`/`:131`；无 `COMPILE_ONLY`、无 `JS_WriteObject`）；③ `bridge.install`（`bridge.zig:6462`）= 22 个 `__zf_*` C 函数 + `__fun_url` + **`JS_Eval(Prelude)`**；Prelude 是 `bridge.zig` 的 `pub const Prelude`（从 37 行起），实测 **6,010 行 / 255.0 KB / 692 个函数对象**（229 命名 + 463 匿名、箭头 0），**这就是 `shim` 31.6–42.5 ms 的靶心，不是站点脚本**；④ **一个缓存都没有**（`net/script.zig:117` 每次走网络、源码 `defer free`）。**能力已核**：quickjs-ng `0.18.0`（`quickjs.h:1511-1514`）、`BC_VERSION 30`（`quickjs.c:38987`），bytecode **可跨进程**（`bc_put_atom` 写索引、标识符按 `BC_TAG_STRING` 序列化，**盘上无指针**）。**两条致命约束**：C 函数不可序列化（22 个 `__zf_*` 仍须现注册，µs 级）；`quickjs.h:1333` 明写 **bytecode 是可信输入，缓存被改一字节 = 任意代码执行**。**埋点已补齐（2026-12-22 `ba67d66`）**：prelude eval 已拆 `COMPILE_ONLY` + `JS_EvalFunction`，`domstress.html` 两轮 `shim_c`=38.46/29.90、`shim_e`=3.96/1.71 ms → **T26 收益上界 ≈ `shim_c` 30–38 ms，`shim_e` 打不掉**。产物：`docs/t26/` 下 `T26-JS预热-规格.md`、`T26-module与RCE-附页.md`、`jswarm_sites.csv`、`ext_scripts.csv` |
| T26-A | **`type="module"` 被当成 classic 脚本跑**（GitHub 现在不是慢，是根本跑不起来） | **P0 正确性** · ✅ **已修（2026-12-23，`8675bf0`）**：原症 `isNonJsType()` 把 `"module"` 算进 JS 白名单 → module 段走 `JS_Eval(..., JS_EVAL_TYPE_GLOBAL)`，遇 `import`/`export` 必抛 SyntaxError（**实测 GitHub 6 个脚本全是 module**，那一页的 JS 从来没跑起来过）。改法：`JS_SetModuleLoaderFunc(rt, modNormalize, modLoad)` + `setModuleContext()`（`page.zig` 在 `runAll` 前接，单线程全局）；`evalModuleCode` = `JS_Eval(MODULE\|COMPILE_ONLY)` → `JS_ResolveModule` → `JS_EvalFunction`；`JS_VALUE_GET_PTR` / `JS_VALUE_GET_TAG` 是宏，用 `src/js/qjs_mod.c` 开 C 口。外链 module 一律按**绝对 URL** 取源码（与 `modLoad` 同 key → URL 缓存命中、不重下）；内联 module 合成名 `<doc>#s<偏移>`，normalize 拼相对前砍 `#`；裸说明符返回 NULL（没有 npm / 没有 import map，**必须失败**而不是乱抓）。取证：合成页 `[js] scripts` **1 → 3**（三段 `ok=true`，内联与外链都 `import ./sub.js`）；新探针 `zig build t26a` 进 check → `globals='1,14,17'`、`sub.js` 只加载一次、`export const` 不漏全局、缺模块与裸名两个负例都不崩。顺手修的真 bug：异常被引擎清掉时 `JS_GetException` 给 UNINITIALIZED，`captureError` 只判 null/undefined → 把垃圾串 `[uninitialized]` 当错因（`quickjs.c:14958`），现改为认 tag + `noteErr` 兜底写「哪一步 / 哪个模块」。`docs/T26-A-module脚本-2026-12-23.md` |
| T26-B | **ESM 闭包边界**（GitHub 这类站能不能吃到 bytecode） | P1 · 已量化，结论是「**只缓存一个文件不可行**」：`core-31ac`（461,355 B）静态 import **6 条**，三个相对依赖全是 **d1 叶节点**（同目录扁平，`96683`=469,085 B、`app-runtime`=113,744 B、`react-core`=300,397 B），静态闭包 **1,344,581 B**。但两个裸说明符走 **import map**（`07_GitHub.html` 里 9 条键：`react`、`react-dom`、`@github/wp-runtime`…），而 `third_party/quickjs` 全目录 grep `importmap` **0 命中**——引擎没有这台机器，默认 normalizer 对不以 `.` 开头的说明符原样返回（`quickjs.c:30921-30923`），`"react"` 会被当文件名交给 loader。**另有一条裸名 `react-router/dom` 连 map 都没有**，即便实现了 import map 这条链仍会在 `JS_ResolveModule` 断掉。还有一处计算型 `await import(e.module)`（react-router lazy route），运行期才知道名字 → 该路径无法预编译。**缺任何一条，`JS_ResolveModule` 整块失败、收益为 0**。**2026-12-22 再收紧一层**：`COMPILE_ONLY` 对 module 的整图 resolve 决定了「只缓存 core.js」**机制上就不成立**，不是工程量问题 |
| T26-C | **bytecode 缓存的安全边界**（`JS_ReadObject` 吃可信输入） | **P0 安全** · 威胁模型先钉死：**单进程无沙箱，JS 与渲染器同地址空间**。三条处置按成本排：**a. 缓存目录只读**（别放 TEMP）—— 成本最低、**17/17 全站覆盖**、对准真实攻击面（多用户/共享机/被投毒的共享目录），挡不住同 SID 进程；**b. sha256 白名单** —— 覆盖极低，实测跨站内容去重只省 **1.0%**，白名单化等于把 99% 可缓存字节挡在门外，只能当功能裁剪开关、当不了安全措施；**c. HMAC 签名** —— 成本最高（key 管理+轮换），key 编进 exe 则逆向即 dump 等同没有，只在「跨机器分发缓存」时才值。**必须记住的负结论：无沙箱前提下，只要缓存目录可被攻击者写，三条都拦不住 RCE** —— a 只缩小「谁可写」，c 只缩小「写了能不能用」，b 只缩小「什么能进缓存」，没有一条能替代「缓存目录与 exe 同信任域」这个前提 |

跑法：`zig build check`（一把梭，**17 个 step**：外壳层单测 10/10 + T3 离屏 6/6 + T4 DrawList 19/19 + T2 字体 11/11 + T5 图片 17/17 + T6 增量 16/16 + T7-A 适配层 `RESULT: OK` + `net` 单测 + `url` 单测 + T7-D 可变树 34/34 + `css` **8/8** + `images` **14/14** + `t7e-rect` + `t7e-script` + **`t26a`（ES module）** + `t7e-iframe` + `frames`；**不含脏矩形单测**——那条只在 `zig build test` 里；本机实测（2026-12-23）：**`合计：PASS 34 · FAIL 0` + `RESULT: OK`**，热缓存数分钟量级、冷缓存十几分钟）。
单跑清单（按用途分组，**完整 36 个 step 与 15 个自建选项以 `zig build --help` 为准**；`docs/项目梳理-2026-12-19.md` §3 有逐条用途表，但那份是 2026-12-20 的快照，之后新增的 `t26a` 等不在其中）：

- **单层探针**：`test` / `adapter` / `smoke` / `t2` / `t4` / `t5` / `t6` / `t7c` / `t7c-page` / `t7d` / `t7site`——大多各自落一张 `zig-out\*.bmp`（`t3_offscreen` / `t4_drawlist` / `t2_text` / `t5_image` / `t6_damage`）；`t6` 另打印 240p/720p/1080p 三段全量 vs 增量耗时，`t7c` 加 `-Drelease=true` 看出货形态，`t7site` 出 `zig-out\bin\probe_site.exe`（用法 `probe_site.exe <页面.html> [视口宽] [out.bmp]`）。
- **DOM 绑定**：`t7e` / `t7e-dom` / `t7e-style` / `t7e-rect` / `t7e-script` / `t7e-react` / `t7e-event` / `t7e-range` / `t7e-vue` / `t7e-hit` / `t7e-mount`。
- **ES module（T26-A）**：`t26a`——`type="module"` 真跑 + `import` 真解析，模块加载器是进程内一张表（不联网），同时钉住「normalize 拼出来的模块名必须是绝对地址」。
- **子文档（iframe）**：`t7e-iframe`（T7-F-A，DOM/事件层 A1–A22）/ `frames`（T7-F-B，挂载 + 裁剪 + 命中的 B1–B9）。
- **WPT**：`wpt`（跑测器）/ `wpt-run`（全量跑，清单走 `-Dwpt-list`）。
- **仪表**：`bench -Dfast -Dbench-runs=20`（时间，六段分档 + `zig-out\bench.json`，口径 `docs/PERF-口径.md`）；`bench-res -Dfast -Dalloc-perf=true -Dbench-runs=10`（资源，rss/分配/存活/CPU/体积 + `zig-out\bench_res.json`，口径 `docs/PERF-资源.md`；不给 `-Dalloc-perf` 也能跑，但分配与存活两列恒 0）。`-Dfast` = 全局 ReleaseFast，`-Drelease` 是 ReleaseSmall 体积档，两者别混。
- **网络与资源**：`css`（T15 外链 CSS 四道闸）/ `images`（T16 抓取 + 解码即缩放 + LRU）/ `net`（T13 WinHTTP 抓真网页 + 字符集转换，需联网）。
- **其他**：`parse-split`（解析分段）、`t7b`（真窗口联调）。

待办与工单统一记在 **`docs/TODO.md`**（顶部状态总览是唯一权威）。**一句话现状：能上网，滚动已经是亚毫秒，现代站点的 JS 入口（ES module）现在能真跑了；慢的部分只剩「页面变了要重建」这一条；JS 方向已从「跑不跑」改成「跑得快」（T26）。**

已完成：T1–T7（含 T7-F A+B、T7-W-SLOW）、T10、T13、T15、T16、T17 / T17-C、**T18**、T19 / T19-A / T19-B、T20–T23、T23-f、T24-0、T24-E、**T26-A**；**T25 已降级为备选**（判别器冻结，主线让位 T26）。进行中：T7-E **90.04%**、T7-W、T24-A、**T26（新主线；A 已落地，B/C 未动）**。

**P0 清单（2026-12-23 复核：只剩一条）**：T19-B、**T18**、T26-A 已分别在 12-22 / 12-22 / 12-23 修掉并推送（`877c483` / `491698e`+`d35213f` / `8675bf0`）。剩下这条不挡 `-Dfast` 计时、只挡**安全边界**（字节码缓存机制还没实现，所以它是设计前置而不是现行缺陷）：
- **T26-C** bytecode 缓存的 RCE 边界（`JS_ReadObject` 吃可信输入）

长期挂着：T10-C（资源四条线全部超线，且已算出**「内存减半」不是无条件可达**——$S(1-1/d)\ge 50\%$，实测 $S=43\%$ 时完美去重只到 $-43\%$）、T7-S2（真站体检，23 站收窄到 17 站 = 在测 15 + 停测 2）。

桌面侧数字仍主要来自 1,224 元素的自制长页，真站侧目前只有 17 站的**静态画像**（正文字数 / 脚本体积 / lazy 图），fun 在真站上的逐站成绩还欠。实施记录见 `docs/TODO-归档.md`，整体盘点见 `docs/项目梳理-2026-12-19.md`（已复核到 12-23）。

## 性能现状（2026-12-22，滚动 / 首屏 / 静置三条线）

本机口径：AMD A4-5300（1 核 2 逻辑）+ HD 7480D，`CreateSwapChain` 恒返 `0x887A0022`（远程会话典型），
所以**全程 GDI 1:1 上屏**，没有 GPU 可借；桌面帧在 `-Dfast`（ReleaseFast）档量，页面为自制 40 KB / 80 段长页。

### 首屏 359 ms 的账（T24-E 之后，三段 → 五段）

```
create  135.7  = gumbo 1.9 + measure 84.9 + 建树 49
paint   132.0  = 540 次冷光栅 × 245 μs          ← 占整链 37%
其他     91.3  = 黑箱
```

**2026-12-22 22:2x：`paint` 那 132 ms 已经被 A3 字形磁盘缓存砍掉了**（同一页、同一二进制，冷↔热）：

| 轮次 | `[paint] doc` | `rasterize` | `[glyphcache] hits` | `[ttfp] open->pixel` |
|---|---|---|---|---|
| 冷 1 / 2 / 3 | 163.60 / 152.30 / **145.79 ms** | 540 | 0 | 515 / 515 / 484 ms |
| **热（第二次打开）** | **19.62 ms** | **11** | **529 / 540** | **359 ms** |

**绘制段 145.79 → 19.62 ms（7.4×）**，首屏 484 → 359 ms。像素**一个字都没变**：四张 1000×700 BMP 逐字节两两对账，
六组全部 `diffpx=0 maxdiff=0`（70 万像素）。缓存落盘一个页面只有 3 个 `.bin`、合计 137.9 KB（16px / 525 字形那份 139 KB）。
缓存键是 `font_id`（`Wyhash(GetFontData 字节)` + `face_id` 折高 8 位），**同字体不同字号 base 相同**这点由 GDI 实测钉死：
`arial-14 = arial-16 = 737665C9EAAFA895`，`segoe-14 = 0E1225A01DA32280`。
失败一律软回落（`[glyphcache] reject=<原因>`）：冷跑第 2 轮真实触发过 `flush_fail=6 / reject=write-fail`，没崩、像素照样一致。
**完整原文与未清的账见 [`docs/PERF-实测台账.md`](docs/PERF-实测台账.md) §1。**

`[phase]` 又把黑箱切开两道：`parse=140.6` + `layout=27.7`，于是一整条链只剩 **58.7 ms 查不出来**：

$$359 - 140.6\ (\text{parse}) - 27.7\ (\text{layout}) - 132\ (\text{paint}) = 58.7\ \text{ms}$$

`measure` 已经拆到段级（`[m]`）。**2026-12-22 晚把外层窗口从 `cbTextWidth` 搬进 `measure()` 自己**，`all` 与 `host` 并列对账：

```
decode=0.76 adv_hit=0.67 adv_miss=6.94 of_which_extent=6.66 prewarm=18.01 other=1.85
sum=all=28.23  host=22.76  gap=0.00%  calls=10678/10673   (ms)
```

`host` 比 `all` 少 **5.47 ms（19%）**——那 5 次不经 `cbTextWidth` 的 measure 现在**被量出来了，不再藏进 `gap`**；`other=1.85 ms`（6.5%）是窗口内未埋点残差，含 `qpcNs` 自身开销。**`gap=0.00%` 仍按构造（`other = all − seg`），真正有信息量的是上表这两个差值。**

**曾经 `extent = 92.09 ms / 10678 次 = 8.6 μs/次，占 measure 的 96%。** 根因只有一句：`GetTextExtentPoint32W` **一次只能量一个字**。这不是算法慢，是调用次数多。

**已经拿到的 14 倍**：`cp → 宽度` 表命中后，`extent` **92.09 → 6.66 ms**，`measure` 整体 **86.4 → 22.8 ms**（`[host] n=10673 bytes=31799 → 716 ns/B`）。剩下那 6.66 ms 是 15 个 distinct 码点的必然成本（每字约 400 μs，是 GDI 真价），**省不掉**——要再降只能换 API，不能靠缓存。**再往下的份数**：三个 `TextSystem`（14px/16px/`small`）各有独立 `advs` 表与独立 px，**三份本来就不能共用**，所以 `prewarm` 是**每实例** 5.5–5.7 ms、不是累计。

**一次失败要记住**：`GetTextExtentExPointW` 一次传整串（10678 次 → 1 次）方向对，但第一版把 10678 次调用里的**全部 cp（含重复，共 31,701 个字符）**都拼进了串，`prewarm` 花了 **3191.6 ms**，`measure` 直接烂到 **3197.4 ms（35 倍恶化）**，首屏 5266 ms。**修法只有一条：先 distinct 再去测**——那 31,701 个字符里只有 15 个不同。判据已收紧成硬性一条：**`[adv] bulk n == distinct_cp`**，不相等就是没去重。

**下一道墙**（A3 之后重排）：建树 ~50 ms + `measure` 22.8 ms + 冷启动首刷的 paint（145.79 ms，第二次起 19.62 ms）。paint 冷光栅 132 ms 那笔账已经由 A3 收掉（见上）。

**而「视口优先」这条路 2026-12-22 已实测关死**：`[paint] visible=754 total=754 **ratio=100.0%** clip=0.0%`（埋点放在 `appendRun` 里真正要发出去的字形四边形，`@round` 之后与 `clipRect()` 求交，不是按字符数估）。而 litehtml 在 `document::draw` 里**已经按 clip 只遍历可见行**（与 `§4-J-5` 的 `[raster] ratio=100%` 同源），一页没有被裁掉的字，**那 40% 可省空间不存在**。所以 paint 132 ms 只能从「降单字光栅成本」（`GGO_NATIVE` 扫描线，目标单字 ≤15 μs）里拿，不能从「少画点」里拿。

| 口径 | 优化前（T22） | 现在（T23-d） |
|---|---|---|
| 典型滚动帧 `total` | 9.9–12.1 ms | **0.19–0.25 ms（p50 0.21）** |
| 最差帧 | 12.1 ms | 14.64 ms（每 660 px 一次刻录，仍在 16.7 ms 一帧预算内） |
| 9 次滚轮合计 | ~90 ms | **25.5 ms** |
| **事件→像素**（用户真正感知的） | 未量；轮询理论平均白等 4 ms | **0.25–0.26 ms** |
| 零 GPU 帧占比 | 0/9 | **7/9** |
| 真页首帧（含 layout） | 44.59 ms | **中位 21.3 ms（17.8–22.8，T23-f 图集脏行上传后）** |

做到这一点的**关键不是算得快，是不算**：把「窗口像素真值」从 D3D 的 RT 搬到 CPU 侧 2 屏高环形带，
RT 降级成只负责刻录、刻完立刻读回、内容一律不信任。滚动于是变成「在带上滑一下」——
`scrollBy` 只改 `scroll_y`，不重排、不提交图元、不碰 GPU，绝大多数帧只是 1–2 次 blit。
三条不变量（环覆盖判定 / 环满时滑 `lo` / 读回不跨环）写在代码注释与 `docs/PERF-口径.md` §4-E。

**已经判死、别再翻的三条路**（都有实测证据）：`Map` + `D3D11_MAP_FLAG_DO_NOT_WAIT` 异步回读（本机
`hr=0x80070057`，老 AMD 驱动不认该标志）、空闲时预刻下一屏（造出 31.91 ms 异常帧）、
把环形带从 2 屏加到 8 屏（总栅格量不变，CPU 收益为零）。

### 静置不烧 CPU 了（T24-0，2026-12-22）

实测「滚动和停着都一样 17–20%，最小化约 5%」。三组对照（`FUN_FRAME=1` + `--log`）：空白 **0% / 1 帧**、
`tiny.html` **6.5% / 7 s 内 1,602 帧（≈230 fps，1599 帧全落在外壳）**、40 KB 长页 **9.1% / 3,179 帧**。

根因是三个各自都对的判断串成了环：`page.zig:71` 的 `scripts_done=false` 只有 `runScripts()` 会置 true →
`main.zig:1797`（`if (!pg.scripts_done) st.script_pending = true`）在没跑过脚本时给 `script_pending=true` → 主循环 `full→content→chrome` 里 **chrome 分支永远抢先**，
而 `tickProgress`（`main.zig:1164`）在 `loading` 时每轮无条件 `chrome_dirty=true` → `loadFinished()` 永不执行 → `loading` 永真。
铁证是 12 秒日志里**没有任何一条 `[perf] 脚本` 行**（那行就在 `script_pending` 分支内）。

顺带推翻一条项目里流传的说法：「空闲已改 `waitMsg(INFINITE)` 阻塞、不空转」——代码是对的，但**从来没走到那一行**。

修后（ReleaseFast，三场景各静置 6 s）：空白 / tiny / 长页 **CPU 全 0.00%、帧数全 0**，`[perf] 脚本` 行正常出现。详见 §4-K。

**刻录帧已经拆开了（`FUN_PAINT_SPLIT=1`，§4-H），结论和预期相反**：

* **layout 是 0**，不是"很小"是"结构上没有" —— `document::draw` 全程不调 `ensure_layout()`，`scrollBy` 也不重排。
  于是「样式/布局 memo」对滚动帧的收益**严格为 0**，二选一里的那一支直接划掉。
* 剩下的钱全在**把整屏图元重发一遍**：每帧 1446–1518 个字形（555–577 个 run），而滚动真正需要的只有新露出的
  那 72 行（约 165 个）。遍历本身只占 1.2–2.3 ms。
* 冷绘制那 22.9–32.0 ms 里 95% 在 `draw_text`，但**根因不是光栅化，是每个文字 run 都把 1 MB 图集整页重传一次**
  （`dirty: bool` + `UpdateSubresource` 整块）。改成**只传脏行**（`D3D11_BOX`，宽度=整行所以零拷贝）后：
  冷绘制中位 **27.7 → 10.8 ms（2.6×）**、`text` **26.4 → 10.1 ms**、同页 `full` 首帧 **44.59 → 中位 21.3 ms（2.1×）**，
  像素 `diffpx=0`、T2 字形对账 **11/11**。详见 §4-I。
* 剩下那 10 ms 是 **4× 超采样 + 4×4 box** 的光栅化（`O(16×面积)`）。降到 2× 还能再省一半，但字形灰度会变
  —— 那是**画质取舍**，得做 A/B，不许偷改。

**因此下一步不是"算得更快"，是"发得更少"**：按 256×256 分块缓存已栅格像素，滚动只重发新露出的那一行块。
代价是内存（可见 ±1 屏约 15 MB）和失效判定。同一批数据还给出一条纪律：**单帧散点不可作口径** ——
同一锚点 `doc` 实测 1.65–6.53 ms，形状数几乎不变，只能报区间 + 次数。

详见 [`docs/PERF-口径.md`](docs/PERF-口径.md)（§4-C 交互帧仪表、§4-D 回读三段、§4-E 滚动三不变量、
§4-F 环形带、§4-G 轮询改阻塞）。

## JS 预热（T26）：靶心是 255 KB prelude，不是站点脚本

用户把方向从「跑不跑 JS」改成「跑 JS 怎么跑得快」，T25 的站点级判别器因此降级为备选。真正的固定成本在这里：

| 项 | 实测 |
|---|---|
| `bridge.install` 每建一次 context 就重跑一次 | `bridge.zig:6462` |
| 其中 prelude | **6,010 行 / 255.0 KB / 692 个函数对象**（**229 个命名 `function name(` + 463 个匿名 `function(`**，箭头 0；`bridge.zig` 的 `pub const Prelude`，37 行起） |
| 成本 | **35.0–35.6 ms/页，占 `script` 段 97%**。2026-12-22 晚再拆（`ba67d66`）：`shim_c`(compile) **29.9–38.5** / `shim_e`(exec) **1.7–4.0** ms —— **要省的就是 `shim_c`** |
| 建引擎本身 | 0.36–0.95 ms |
| 页面自己的脚本 | 2.5 ms |
| 进程级复用 | **零**（`Script.init` 一页一 Runtime 一 Context，`script.zig:169`/`:175`；`Script.deinit` 在 `:202-203` 销毁） |

**所以预热的对象是那 255 KB shim，不是站点脚本。** 后者内联部分虽 97% 可预编译，但只占脚本字节的 **0.6%–9.8%**（DeepSeek 0.6%、界面 0.8%、澎湃 2.0%、腾讯 2.1%），在那上面省 compile 是几十 µs，对着 `shim` 的 **31.6–42.5 ms** 是噪声。

**能力已核，结论是「能，跨进程，有条件」**：quickjs-ng `0.18.0`、`BC_VERSION 30`，`JS_Eval(COMPILE_ONLY)` → `JS_WriteObject` → `JS_ReadObject` → `JS_EvalFunction` 全链路齐备；`bc_put_atom` 写索引、标识符按 `BC_TAG_STRING` 序列化，**盘上没有指针**；版本不匹配抛 `invalid version`，**不静默**。

**三个必须记住的坑**：

1. **`BC_VERSION` 不随补丁版本变** —— `0.18.0 → 0.18.1` 的语义漂移不报错 → **缓存键必须自己带 `QJS_VERSION`**（外加内容哈希 / compile flags / 编译配置，共五项，任一项变整条作废）。
2. **bytecode 是可信输入**（`quickjs.h:1333`）→ 见上表 T26-C。无沙箱前提下，缓存目录可写 = RCE 门槛降到「有文件写权限」。
3. **`COMPILE_ONLY` 对 module 会整图 resolve**（`quickjs.c:38724-38728`，注释原文 *"Could add a flag to avoid resolution if necessary"*）—— 所以「只缓存 core.js」在机制上就不成立，module 侧只能整图缓存；而 `react-router/dom` 这类缺 import map 键的裸说明符会让 `JS_ResolveModule` **整块失败**（`quickjs.c:38840-38848`，不是逐条失败），GitHub 整行不能计入 T26 收益。**（2026-12-23 补：模块加载器本体已装好 —— T26-A `8675bf0`，相对 import 现在能真解析；这条说的是「裸名仍会整块失败」，两者不矛盾。）**

**一个反直觉的实测数据**：我原以为「不同站共用同一份公共库」会是 bytecode 缓存的主要收益，**实测不成立** —— 171 个有效脚本里唯一内容只有 157 份，**去重只省 1.0%**（14 个重复组里 12 组是 Bing 与必应中国，等于同一家；唯一真跨站是 Notion 与澎湃共用同一份 Next.js `polyfills` 112,594 B，jQuery/React/埋点各家都自己打包、内容全不同）。**所以跨站复用按 1.0% 估，不能按「公共库大量重复」估**；单脚本哈希的真正价值在「同站跨页 / 跨次启动」和 prelude 本身。

**埋点已补齐，结论是硬数（2026-12-22 晚，`ba67d66`）**：`bridge.install` 里的 prelude eval 已拆成 `JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY` 拿函数对象 → `JS_EvalFunction` 两步。`domstress.html`（500 B 内联脚本）两轮同一二进制：

| 段 | run1 | run2 | 占 `shim` |
|---|---:|---:|---:|
| `rt` | 1.66 ms | 1.02 ms | — |
| **`shim_c`（compile）** | **38.46 ms** | **29.90 ms** | **91% / 95%** |
| `shim_e`（exec） | 3.96 ms | 1.71 ms | 9% / 5% |
| `shim` = c + e | 42.52 ms | 31.64 ms | — |
| `page`（页面脚本） | 159.72 ms | 155.29 ms | — |

**所以 T26 的天花板就是 `shim_c` ≈ 30–38 ms/页，`shim_e` 只有 1.7–4.0 ms、打不掉。**

这与静态分析严丝合缝：prelude 正文 **261,118 B / 6,010 行、整段是一个 IIFE**、**反 bytecode 构造 0 处**（`eval(` / `new Function(` / 裸 `Function(` / `with(` / `import(` 五个模式全 0 命中）、字节 **100% 可 parse**（纯 JS 逻辑 94.6% / 声明性 5.4% / 动态构造 0%）。闭包**不是障碍**——`JS_WriteFunctionTag`（`quickjs.c:39254`）的 `closure_var` 表只写名字与槽位元数据（`:39304-39316`），**一个捕获值都不写**，捕获关系在运行期建闭包时重绑。`__zf_*` 在 prelude 里**全是全局查名**（32 次 / 20 个名、28 次裸调用、**0 处赋给局部**），反序列化后照样按名查，µs 级。**但 `JS_EvalFunction` 仍要建 692 个函数对象 + 69 张表 —— bytecode 省 parse+codegen，exec 一分不省。**

规格与数据已迁入 **`docs/t26/`**（`88e0814`：`T26-JS预热-规格.md` 386 行、`T26-module与RCE-附页.md` 11,345 B、`jswarm_sites.csv` 1,992 B、`ext_scripts.csv` 32,268 B）；原 `C:\Windows\TEMP\t26_jswarm\` 副本不再是事实源。

## 里程碑

1. **骨架**：`build.zig` + Win32 窗口 + D3D11 清屏渲染，跑通 Zig 调 D3D11。
2. **文本**：DirectWrite 字形渲染 + 缓存，显示一行中文。
3. **解析 + 布局**：litehtml（自带 gumbo 解析 HTML）→ 排版 → 经 `fun_host` 的 C 回调出绘制指令。**T7-A 已落地**：`zig build adapter` 出 `RESULT: OK`。不引 Lexbor——litehtml 的 gumbo 已经够用，多一个解析器只是多一份维护面。
4. **脚本**：接入 QuickJS（`third_party/quickjs`），跑通简单 `<script>`。
5. **导航**：WinHTTP 抓取 + 页面加载流程。

**1–5 全部已完成**（2026-12-22 复核）：骨架、文本、解析布局、脚本、导航都跑通了，真窗口里能打开必应 / 百度 / CSDN / GitHub。

6. **性能与真实体验**（进行中）：滚动已经压到亚毫秒（T23，见上节）。剩下按收益排：
   - ① **首屏 2,156 → 359 ms，还差一截**（预算 ≤150–250 ms）。这项被拆过**四次**：`§4-H` 的「首帧 95% 是字形光栅化」**已被 `§4-I` 推翻**（真因是图集整页重传，T23-f 已修）；`T24-E` 把剩下的钱分成三份 —— 中文宽度度量曾 48 μs/字节、占 `create` 的 96%（**已修到 2.7**）、建树 ~50 ms、paint 冷光栅 135 ms（未修，T24-A1 的靶子）；**第四次拆账（2026-12-22 晚）把 `measure` 的 91.1 ms 拆到段级：`extent` 92.09 → 6.00 ms 已拿到 15 倍，剩 6 ms 是 15 个 distinct 码点的 GDI 真价**。`GetTextExtentExPointW` 一次传串的第一版因为**没去重**，把 31,701 个字符（实际只有 15 个不同）全测了一遍，赔进 3 秒，已打回重做。
   - ② **T26 JS 预热** —— **天花板已量出：`shim_c` 30–38 ms/页（占 `shim` 的 91–95%），`shim_e` 只有 1.7–4.0 ms**。bytecode 要省的就是这个 `shim_c`；`shim_e` 属于 exec，省不掉（见上节）。
   - ③ ~~**T19-B 样式表被丢 86/94** 是正确性缺陷~~ **已修（`877c483`，2026-12-22）**：张数闸 8 → 128 只做防呆，真闸换成字节（4 MB）+ 时间；40 张表的合成页全收、第 40 张的样式生效。
   - ④ ~~**T17-C 跨域资源并发**~~ **已完成（`b939896`，2026-12-22 晚）**：跨域资源原本是**串行阻塞解析**（必应页 6 个跨域样式表吃掉 840 ms、全挡在首屏前），现由 `src/net/prefetch.zig` 在建文档前 4 路预热、解析期命中页内缓存。**剩下两条**：T17-D 外链脚本跨页缓存、T17-E 页面没变就不重排。

    T18（发布档崩溃）已于 2026-12-22 结案（`491698e` / `d35213f`），发布档出货路径无已知崩溃；上面这些数字仍然都是 `-Dfast` 桌面路径量出来的。

## 外壳层（`src/shell/`）来源

外壳层的契约与"浏览器逻辑"不自写，**移植自同作者的另一个桌面端项目 QuickShark**（目前未开源，故不提供链接）；逐文件来源与差异见 `docs/壳层移植与来源清单.md`。

| 文件 | 来源 | 方式 |
|---|---|---|
| `api.zig` | QuickShark `api.zig` | 改造：删 `switch_profile`、`crashed`→`failed` |
| `history.zig` / `bookmarks.zig` | 同名 `core/*.zig` | 原样（只改 import 路径），上游单测一并搬来且通过 |
| `downloads.zig` | `core/downloads.zig` | 改造：剥掉全部 WebView2 COM，保留表 / 进度 / 文件名提取语义 |
| `scripts.zig` | `core/scripts.zig` | 改造：保留注入登记表，丢弃 COM 注册回调 |

不移植的部分：`wv2.zig`、`bindings/webview2.zig`（7.9 MB）、`tabs.zig`（标签模型绑死 WebView2 控制器）、`profile.zig`、`exts.zig` / `crx.zig`、以及 `shell/main.zig`（约 2400 行自绘 chrome，是 MyZig Scene 代码，等重构完成、T4 Renderer 落地后按它的布局数值重画）。

当前 `zig build test` 覆盖这一层，**外壳层 10/10 通过**（同一 step 还跑脏矩形 2 条）；`zig build check` 走的是另一套聚合（**17 个 step**，**不含**脏矩形那 2 条）；`zig build` 刻意不产出 exe（内核未接上，不伪装可执行文件）。

## 目录结构

```
fun/                           # 仓库根（原 zigfly）
├─ LICENSE                     # 项目协议（GPL-3.0-or-later）
├─ CONTRIBUTING.md             # 贡献授权 / 名称使用 / 提交前硬规矩
├─ README.md                   # 本文档
├─ AGENTS.md                   # 协作约定：>30 秒命令必须后台跑 + 编译期间主动提醒可并行的事
├─ build.zig                   # 外壳层单测 + gfx 探针（T3/T4/T2/T5/T6）+ litehtml 静态库与适配层探针
├─ ref/                        # 参考源码（浅克隆，不参与构建，已 gitignore）
│  ├─ lexbor/                  # https://github.com/lexbor/lexbor  commit a3ef349（仅参考，未参与构建）
│  ├─ litehtml/                # https://github.com/litehtml/litehtml  commit 646872a4（已复制进 third_party）
│  └─ quickjs/                 # https://github.com/quickjs-ng/quickjs  commit c73f301
├─ third_party/                # 参与构建的第三方源码 + 各自 LICENSE
│  ├─ quickjs/                 # quickjs-ng c73f301（MIT，原样）
│  ├─ litehtml/                # litehtml 646872a4（BSD-3；只留 include/ + src/，来源见 SOURCE.txt）
│  └─ stb/                     # stb_image 2.30（MIT / 公有领域双选；stb_image.h + stb_c.h + stb_impl.c，T16 入库）
├─ include/fun/canvas.h     # T1：litehtml 适配的纯 C ABI（T8 已改 include/fun/；`fun_host` 27 个宿主回调 + 41 个 `fun_*` 符号）
├─ src/
│  ├─ platform/                # litehtml document_container 适配器（C++）
│  ├─ gfx/                     # T3/T4/T2/T5/T6：手写 D3D11 COM 绑定（dx.zig）+ 离屏渲染器（offscreen.zig，含区域提交）+ DrawList（drawlist.zig）+ 脏矩形（damage.zig）+ DirectWrite 度量（dwrite.zig）+ 字形/图集（text.zig）+ WIC 解图（wic.zig / image.zig，含路径去重缓存）
│  ├─ shell/                   # 外壳层：api / history / bookmarks / downloads / scripts
│  ├─ net/                     # T13/T15/T17-C：http.zig（WinHTTP 主文档抓取）/ encoding.zig（字符集）/ url_join.zig / css.zig（外链 CSS 抓取 + @import 递归）/ script.zig（外链脚本抓取 + 限额）/ prefetch.zig（预扫并发抓 + URL 缓存）
│  ├─ js/                      # T7-E/T26-A：bridge.zig（DOM/JS 绑定，**6,551 行**）+ script.zig（页面脚本宿主：内联/外链 script + ESM 模块加载器 + 微任务抽干，**645 行**）+ qjs_mod.c（`JS_VALUE_GET_PTR`/`JS_VALUE_GET_TAG` 等宏的 C 口）
│  ├─ page/                    # page.zig（文档 + 容器 + 滚动 + draw + 子文档挂载）/ host.zig（fun_host 的 Zig 实现）/ nav.zig（历史 + 地址栏）/ frames.zig（T7-F-B 子文档上屏）/ images.zig（图片 LRU 纹理槽）/ url.zig / address.zig
│  └─ main.zig                 # 桌面出口：窗口 + 消息循环（事件驱动阻塞）+ 三种帧 full/chrome/content + 环形像素带 + 上屏
├─ test/                       # 36 个文件（28 .zig + 4 .c + 2 .cpp + wpt_harness.js + wpt_skip.txt）：27 个 probe_*（t2/t4/t5/t6/t7b/t7c_page/t7d/t7site/frames/css/images/net + t7e_* 12 个 + **t26a**）+ gumbo_probe.cpp + 3 个 smoke_* + bench/bench_res 两套仪表 + fixtures（JPEG 夹具 + 生成脚本）
└─ tools/                      # **10 个文件：9 个在用工具 + 1 个站点清单**（2026-12-22 归档后实测；`fix_crlf_text.py` 是一次性补丁、早在 `a4683d1` 就落在 `tools/patches/`，**不在根目录**）：`wpt_run.zig`（WPT 跑测器）+ `check_text.py`（编码自检：全项目 UTF-8 无 BOM）+ `js_api_scan.py`（JS API 扫描）+ `gen_t24_pages.py` / `gen_t24_zh_slices.py`（切片页生成）+ `t24_measure.ps1` / `t24_parse_split_run.ps1` / `site_probe.ps1`（度量与探针）+ `sel_probe.js` + `sites_23.txt`（站点清单，**现 17 站，以文件头为准**）
│  └─ patches/                 # **74 个一次性改码脚本（73 个 `patch_*.py` + `fix_crlf_text.py`）—— 已全部应用进源码，只作历史留档，别运行、别当工具引用**（重跑会二次打补丁把文件改坏，见 `AGENTS.md` §9.26）
└─ docs/                       # **47 份 .md + 4 份 .csv，约 919 KB（递归；体积主要在 WPT 基线 186 KB 与 TODO 93 KB（已完成条目已迁 `TODO-归档.md`））；分类地图与权威关系见 `docs/README.md`**。一次性说明（T1–T6）、接入验证报告、JS 路线评估、可变树验证、真实站点体检、DOM 绑定规格、WPT 基线（只读快照）与失败聚类、**PERF-口径 / PERF-资源 / PERF-parse归因-2026-12-22（核心结论已被下一条推翻）/ PERF-网络混入parse-2026-12-22（更正 T19 归因：parse 里 86%+ 是网络等待）/ PERF-parse单位元素成本-2026-12-22 / P1-样式拆解实测 / T18-发布档崩溃-2026-12-22 / T19-B-样式表张数闸-2026-12-22 / T24-JS能力上限抬升-2026-12-22 / T24-measure批量取宽-施工单-2026-12-22 / T25-站点级JS策略-2026-12-22（已降级为备选）/ T26-A-module脚本-2026-12-23 / T7-W-C-帧源接线设计 / JS-API-实测**、网站兼容清单（17 站）、壳层来源清单、项目梳理、TAB-对照、TODO.md（工单，顶部总览唯一权威）+ TODO-归档
```

## 许可证

- **项目自身采用 GPL-3.0-or-later**（全文见根目录 `LICENSE`，Copyright (C) 2026 luckyme258）。本项目不走商业化，取 GPL 的目的是让改动回流：任何人分发修改版都必须一并开源，堵住“闭源套壳”。
- **为什么是 v3 不是 v2**：gumbo 是 Apache-2.0，它与 GPLv2 不兼容、与 GPLv3 兼容。这一条就把 v2 排除了。
- **GPL 不禁收费**，只要求随分发提供源码。只自己编译自己用，没有任何义务；一旦把 `fun.exe` 发给别人，就要同时给源码。
- **没有商业授权渠道**：不接受商业定制、不接商业支持、不卖例外许可（例外条款本身会被 GPL 第 7 条限制，写进协议只会让自己处于灰色地带）。商业公司想用就只有一条路——遵守 GPLv3，随分发给源码、改动继续开源。将来若真要做闭源变体，前提是先取得所有贡献者对该版本的同意（见 [`CONTRIBUTING.md`](CONTRIBUTING.md) §1），不是维护者单方面能决定的事。
- 第三方组件、版本、许可证与版权人见 [`THIRD-PARTY.md`](THIRD-PARTY.md)；各库 LICENSE 在 `third_party/` 下原样保留，未裁剪。
- 我方源文件统一带 SPDX 头：`SPDX-License-Identifier: GPL-3.0-or-later`。2026-12-23 实测覆盖 **127/159**（`src`/`tools`/`test` 下**已跟踪**的 159 个 .zig/.js/.c/.h/.cpp/`.py`/`.ps1`，含 `tools/patches/` 里的历史补丁；不含 `third_party`、`ref`）。缺的 32 个：`tools/patches/` 里后来新增的 **29 个**脚本、`src/gfx/font_id.zig` 与 `font_id_test.zig`、`tools/t24_measure.ps1`（它带着 1 号未提交的竞争进程前置检查，SPDX 随那次提交一起补，**不抢别人未完成的文件**）。2026-12-22 复核发现旧口径「70/70」只数了 5 种扩展名，漏掉 `.py` 与 `.ps1`，见 `AGENTS.md` §9.27。
- **「fun」名称与图标不随代码许可授予**：可以 fork，但不能顶着这个名字/图标发版（见 [`CONTRIBUTING.md`](CONTRIBUTING.md) §2）。
- **贡献授权**：提交即同意以 GPL-3.0-or-later 分发，并授权维护者另授许可（GPL 不可逆，这一句保住将来双许可的余地）。细则见 [`CONTRIBUTING.md`](CONTRIBUTING.md) §1。
- `ref/` 下的 lexbor / litehtml / quickjs 参考副本已 gitignore，不入库、不参与构建、不随产物分发。
- 备选未引入（将来若用再登记）：z2d（MPL-2.0）、SheenBidi（Apache-2.0）、nanovg / nanosvg（Zlib）、NetSurf 各库（MIT）。

