# 第三方组件与许可证

本项目整体以 **GPL-3.0-or-later** 发布（全文见根目录 `LICENSE`，版权人 luckyme258）。
下表列出随仓库或随产物一起分发的第三方代码。**各组件仍受其原始许可证约束**，该约束优先于本项目的 GPL 条款；对应的许可证全文与版权声明均已原样保留在原位，未做删改。

## 清单

| 组件 | 版本 / 来源 | 许可证 | 版权 | 位置 | 进产物 | 改过 |
|---|---|---|---|---|---|---|
| litehtml | 上游 commit `646872a4`（2026-12-16） | BSD-3-Clause | Copyright (c) 2013, Yuri Kobets (tordex) | `third_party/litehtml` | 是（静态库 `litehtml`） | 否 |
| gumbo（litehtml 自带 HTML 解析器） | 随 litehtml 固定 | Apache-2.0 | Google Inc. | `third_party/litehtml/src/gumbo` | 是 | 否 |
| quickjs-ng | 0.18.0 | MIT | Fabrice Bellard、Charlie Gordon、Ben Noordhuis、Saúl Ibarra Corretgé | `third_party/quickjs` | 是（静态库 `quickjs`） | 否 |
| stb_image（stb_image.h 单头文件） | 上游 master 快照（经 myzig 转抄） | 双许可：**MIT 或 Public Domain（二选一）** | Sean Barrett / stb contributors | `third_party/stb` | 是（编进 gfx 模块） | 否（只加了 3 个宏开关的包装头 stb_c.h） |
| Zig 编译器与标准库 | 0.17.1，仅构建期 | MIT | Zig contributors | 构建机 | 否 | — |

许可证全文位置：

- `third_party/litehtml/LICENSE`（BSD-3-Clause）
- `third_party/litehtml/src/gumbo/LICENSE`（Apache-2.0）
- `third_party/quickjs/LICENSE`（MIT）
- `third_party/stb/stb_image.h` 文件头即许可证声明（MIT / Public Domain 双选，本项目取 MIT 分支，与其余依赖一致）

## 为什么是 GPLv3 而不是 GPLv2

gumbo 是 Apache-2.0。**Apache-2.0 与 GPLv2 不兼容**，与 GPLv3 兼容。所以本项目只能取 GPLv3 一系，不能写 v2。
BSD-3 与 MIT 是单向兼容：可以并入 GPLv3 作品，反过来不行。

## 不分发的部分

- `ref/`：lexbor / litehtml / quickjs 的浅克隆参考副本，已在 `.gitignore`，**不入库、不参与构建、不随产物分发**。里面的 LICENSE 仅作本地参考保留。
- 构建期下载的测试夹具 React 18.2、Vue 3.5（均 MIT），落在 `.zig-cache/`，不入库、不随产物分发。
- Windows 系统组件：Direct3D 11、DirectWrite、WIC、GDI 通过系统 DLL 调用，不打包、不再分发；GPLv3 下按“系统库”处理。
- 字体：只调用系统已安装字体（Segoe UI、微软雅黑等），仓库内**不含任何字体文件**。系统字体不得随程序再分发，这是字体许可证的独立约束。

## 修改声明

截至本文件写入时，`third_party/` 下的代码**未做任何修改**。对 litehtml 的行为影响全部发生在 `src/platform/litehtml_adapter.cpp`（我方代码）与 `build.zig` 的编译选项（如 `-Dlh-perf` 只打开上游自带的埋点宏，不改源码）。

若将来修改 `third_party/` 内代码：BSD-3 与 Apache-2.0 都要求**保留版权声明与免责声明**，并在本文件登记改动范围。

## 分发时的 GPL 义务（注意）

GPLv3 的义务绑定在“分发”上，不绑定在“使用”上：

- 只自己编译、自己用：无任何义务。
- 把 `fun.exe` 发给别人（哪怕免费）：**必须同时向对方提供对应源码**。当前仓库是 PRIVATE，所以此时要主动给源码包（或把仓库转为公开并注明地址），否则构成违反 GPL。
- 修改后分发：同样要给源码，并保留本文件与各 LICENSE。

## 升级第三方组件时的检查清单

1. 覆盖源码后确认各 `LICENSE` 文件仍在原位、内容未被裁剪；
2. 更新本表的版本号 / 提交号；
3. 新增任何第三方代码 → 在本表登记（含许可证与版权人）；
4. 若改动了第三方源码 → 在“改过”列写清楚，并在“修改声明”里说明改了什么。
## 变更记录

- 2026-12-20：剔除 `third_party/zig-quickjs-ng`（第三方 Zig 绑定包，从未参与构建；引擎走 `translate-c` 自绑 C API）。随之上表移除该项。