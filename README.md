# Zigfly

用 **Zig + D3D11** 打造的低性能电脑友好的轻量级浏览器。

## 定位

- 面向低配 Windows 机器（如 AMD A4-5300 + HD 7480D 核显 + 8GB DDR3）的轻量浏览体验。
- 不套壳 Chromium / Electron，不啃大型 C++ 引擎（Ladybird、Servo 等）。
- 策略：**不翻译任何现成库的源码，能拿来用的直接拿来组合**——Windows 系统 API 优先，其次宽松协议的纯 C 开源库；自写的只留胶水层、浏览器壳和 D3D11 渲染对接。
- 参考对象：Ladybird（独立引擎理念，BSD-2-Clause，不使用其代码）、NetSurf 系列库、Lexbor、QuickJS、litehtml。

## 拿来即用的组件清单

### 解析与脚本（开源库，`@cImport` / 静态链接直接调用）

| 模块 | 选用 | 语言 / 协议 | 说明 |
|---|---|---|---|
| HTML5 解析 + DOM 树 + CSS 语法解析 + URL/编码 | **Lexbor**（`ref/lexbor`） | C / Apache-2.0 | 一套覆盖解析侧全部需求 |
| JS 引擎 | **QuickJS-NG**（`ref/quickjs`） | C / MIT | 小巧完整，支持 ES2020，自带测试集 |
| QuickJS 的 Zig 构建 + 绑定 | **mitchellh/zig-quickjs-ng**（上游 URL 依赖，**暂不建议直接用**） | Zig / MIT | 提供 Zig 模块 `quickjs` 并自动链接 quickjs-ng，但官方仅支持到 Zig 0.14，0.17.1 实测需打 5 处补丁才跑通；现阶段以 `zig cc` 编 `ref/quickjs` + 自写 `@cImport` 为主 |
| CSS 层叠 / 计算样式 / 选择器匹配 | **libcss**（NetSurf） | C / MIT | 选择器匹配、层叠、继承、计算样式 |
| 布局排版 | **litehtml** | C++ / BSD-3 | 现成 HTML/CSS 布局+渲染库（block/inline/flex/表格）；用 `zig c++` 编成静态库，C 接口包一层调用 |
| Bidi 双向文本（若需跨平台） | **SheenBidi** | C / Apache-2.0 | 备用；Windows 上 DirectWrite 已覆盖 |
| SVG | **plutosvg / nanosvg** | C/C++ / MIT、Zlib | 起步可暂缓，后续再补 |
| Canvas 2D | **nanovg / Blend2D** | C / C++ | 起步可直接用 D3D11 画矩形/文字，够用再说 |
| CPU 软件光栅兜底（二期可选） | **vancluever/z2d**（上游 URL 依赖） | 纯 Zig / 334★ | 无 GPU/WARP 时的纯 Zig 2D 光栅，可做离屏和 SVG 底 |

NetSurf 全家桶（均为 C + MIT，可按需取用）：libdom、libhubbub、libparserutils、libwapcaplet、libsvgtiny、libnsgif、libnsbmp 等。

### 系统 API（Windows 自带，零依赖，不翻译不编译）

| 模块 | 选用 | 说明 |
|---|---|---|
| 图形渲染 | **Direct3D 11**（DXGI SwapChain） | `@cImport` d3d11.h / dxgi.h，COM 虚表零开销调用 |
| 文字排版 | **DirectWrite**（+ D2D1 可选） | 字形整形、字体回退、Bidi、文本测量 |
| 图片解码 | **WIC**（Windows Imaging Component） | 直接解 PNG / JPEG / GIF / WebP / TIFF |
| 网络 HTTP/HTTPS | **WinHTTP** | TLS、代理、重定向、Cookie 管理全带 |
| 加密 / 证书 | **CNG / Schannel** | 随 WinHTTP/Schannel 使用 |
| 音视频播放 | **Media Foundation** | H.264/AAC 等系统硬解 |
| 窗口 / 输入 / IME | **Win32 API** | 窗口、消息循环、鼠标键盘、中文输入法、剪贴板 |

备选开源替代（非首选）：stb_image（C，公有领域）解图；libcurl（C）联网；HarfBuzz（C++, MIT）+ SheenBidi 做文字；libmpv 做媒体（注意 GPL/LGPL）。

## 需要自己写的部分（仅剩这些）

1. **胶水层**：把 Lexbor/litehtml 的 DOM 接到 QuickJS 上（`document`、`element`、事件回调、WebIDL 风格绑定）。
2. **浏览器逻辑**：导航、历史、标签页、窗口壳、页面加载流程。
3. **渲染对接**：实现 litehtml 的 draw 回调 → 翻译成 D3D11 绘制调用。
4. **事件循环整合**：Win32 消息循环 ↔ QuickJS `JS_ExecutePendingJob` ↔ 定时器。

## D3D11 绘制参考：本地 MyZig（zcat）

D3D11 绘制层不复用造轮子，直接参考/引用本地自研库 **MyZig（zcat）**：`D:\codes\myzig`（包名 `.zcat`，Zig 0.17.1，MIT）。按项目约定**直接引用本地文件夹，不做 vendor 拷贝**。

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

集成时注意：zcat 当前把「状态 → 视图 → Scene → 批渲染」整套都做了，Zigfly 若只要绘制后端，应只引 `d3d11_backend` + `dwrite_text` + `win32` 这几个相对独立的模块，不要整体套它的 UI 框架；两者 Zig 版本需保持一致（0.17.1）。

### 复用 MyZig 的收益

- **省时间**：D3D11 全套 + 文字层 + Win32 窗口/IME/剪贴板 + 图片解码这些底层活从零写要几周甚至几个月（还要调大量坑），复用后几天到一两周即可接上，精力集中到 Lexbor / litehtml / QuickJS 的胶水层。
- **省体积**：系统 DLL（D3D11 / DirectWrite / WIC / WinHTTP）不打包，加上 zcat 自身 ReleaseSmall 约 677 KB，成品预计个位数 MB。
- **省心**：经过实战验证的成熟代码（中英文图集、IME 组合串、脏区重绘等），少写少错，维护单点。
- 注意：只拎低层模块，不搬 UI 框架；若与 zcat 的 scene 有耦合，拆接口适配即可；Zig 版本锁 0.17.1。

## 构建与集成要点

- 纯 C 库（Lexbor、QuickJS、SheenBidi、stb_image）：`zig build` 直接编译其 `.c`，或用 `zig cc` 产出静态库；全部经 `@cImport` 调 C 接口，再包一层 Zig 风格薄封装（参考 MyZig 封 D3D11 的方式）。
- litehtml（C++）：用 `zig c++` 编成 `.lib` / `.a` 再链接，不翻译。
- 跨语言内存归属明确：QuickJS 的 `JSValue` 必须走其 API 释放，不与 Zig allocator 混用。
- 协议合规：`third_party/` 下保留 Lexbor 的 `LICENSE` + `NOTICE`、QuickJS 的 `LICENSE`，注明来源提交；修改/翻译部分需标注（当前策略不翻译，只需原样保留）。

### 依赖引入方式：直接引上游（不克隆到本地）

外部 Zig 包统一走 Zig 包管理器的 URL 依赖，直接指向 GitHub 上游，不做本地 clone、不做 vendor 拷贝：

```zon
// build.zig.zon
.dependencies = .{
    .quickjs = .{
        .url = "https://github.com/mitchellh/zig-quickjs-ng/archive/<commit>.tar.gz",
        .hash = "<zig fetch --save 后自动填入>",
    },
    // 二期用到再加
    .z2d = .{
        .url = "https://github.com/vancluever/z2d/archive/<commit>.tar.gz",
        .hash = "...",
    },
},
```

- 首次引入用 `zig fetch --save <url>` 自动写入版本和 hash；之后 `zig build` 自动拉取并缓存到全局 Zig cache，项目目录里不落源码。
- `build.zig` 里 `b.dependency("quickjs", .{ .target = ..., .optimize = ... })` 取模块：`exe.root_module.addImport("quickjs", dep.module("quickjs"))` 并 `exe.linkLibrary(dep.artifact("quickjs-ng"))`。
- zig-quickjs-ng 内部已锁定 quickjs-ng 的 commit 并一起编译，不需要我们再单独编 `ref/quickjs`（`ref/` 仅作阅读参考）。
- 版本注意（2026-12-18 实测，Zig 0.17.1）：
  - **zig-quickjs-ng 官方目前不兼容 Zig 0.17.1**（仓库最后提交 2026-01-06，面向 0.14）。直接引入会在构建脚本报 `linkLibrary` / `linkLibC` / `addIncludePath` / `addCSourceFiles` 等 API 已移除；打完补丁后 `src/value.zig` 还有 `@bitCast` 到 extern enum 的编译错误。实测在 0.17.1 下需要动 5 处（`exe.root_module.linkLibrary`、`lib.root_module.link_libc = true`、`lib.root_module.addIncludePath`、`lib.root_module.addCSourceFiles`、`Value.fromCVal`/`cval` 改用 `@enumFromInt`/`@intFromEnum` 逐字段构造），改完后 `ctx.eval("1+2")` 可跑通。但它要求“直接引上游 URL”不能带补丁 → 要么等上游/提 PR，要么退回 **`zig cc` 编 `ref/quickjs` + 手写少量 `@cImport` 绑定**（推荐，最稳，只写用到的 API）。
  - `vancluever/z2d` 的 `minimum_zig_version = "0.17.0"`，与 0.17.1 兼容，可直接作为上游 URL 依赖。
- 只有本地自研的 **MyZig（`D:\codes\myzig`）** 例外：按项目约定直接用本地文件夹 path 依赖，不 vendoring。

### 低配机器优化重点

- 字形图集缓存、绘制合批；
- 纹理复用、内存走 arena / 对象池，减少 allocator 压力；
- 避免复杂后处理 shader，2D 合成 / Canvas / 视频纹理足够；
- 准备 WARP（软件光栅）回退路径，兼容老驱动；
- 真正的性能瓶颈在 CPU（JS 执行、样式计算、布局），解析与 JS 直接复用 C 库原生性能。

## 里程碑（草案）

1. **骨架**：`build.zig` + Win32 窗口 + D3D11 清屏渲染，跑通 Zig 调 D3D11。
2. **文本**：DirectWrite 字形渲染 + 缓存，显示一行中文。
3. **解析**：接入 Lexbor，解析 HTML 生成 DOM 树并简单绘制。
4. **布局**：接入 litehtml（或先自写基础盒模型 block / inline / 文本流）。
5. **脚本**：接入 QuickJS，跑通简单 `<script>`。
6. **导航**：WinHTTP 抓取 + 页面加载流程。

## 目录结构（规划）

```
zigfly/
├─ README.md          # 本文档
├─ ref/               # 参考源码（浅克隆，不参与构建）
│  ├─ lexbor/         # https://github.com/lexbor/lexbor  commit a3ef349
│  └─ quickjs/        # https://github.com/quickjs-ng/quickjs  commit c73f301
├─ third_party/       # 参与构建的第三方库源码/静态库 + 各自 LICENSE、NOTICE
├─ src/               # Zig 源码
└─ build.zig
```

## 许可证

项目自身许可证待定；已引入/计划引入的第三方库保留各自声明：Lexbor（Apache-2.0，须带 NOTICE）、QuickJS-NG（MIT）、libcss 及 NetSurf 各库（MIT）、litehtml（BSD-3）、SheenBidi（Apache-2.0）、nanovg（Zlib）、nanosvg（Zlib）。