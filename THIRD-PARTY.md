# 第三方组件与许可证

本项目整体以 **GPL-3.0-or-later** 发布（全文见根目录 `LICENSE`，版权人 luckyme258）。
下表列出随仓库或随产物一起分发的第三方代码。**各组件仍受其原始许可证约束**，该约束优先于本项目的 GPL 条款；对应的许可证全文与版权声明均已原样保留在原位，未做删改。

## 清单

| 组件 | 版本 / 来源 | 许可证 | 版权 | 位置 | 进产物 | 改过 |
|---|---|---|---|---|---|---|
| [litehtml](https://github.com/litehtml/litehtml) | 上游 commit `646872a4`（2026-12-16） | BSD-3-Clause | Copyright (c) 2013, Yuri Kobets (tordex) | `third_party/litehtml` | 是（静态库 `litehtml`） | 否 |
| [gumbo](https://github.com/google/gumbo-parser)（litehtml 自带 HTML 解析器，上游仓库已归档） | 随 litehtml 固定 | Apache-2.0 | Google Inc. | `third_party/litehtml/src/gumbo` | 是 | 否 |
| [quickjs-ng](https://github.com/quickjs-ng/quickjs) | 0.18.0 | MIT | Fabrice Bellard、Charlie Gordon、Ben Noordhuis、Saúl Ibarra Corretgé | `third_party/quickjs` | 是（静态库 `quickjs`） | 否 |
| [stb_image](https://github.com/nothings/stb)（stb_image.h 单头文件） | 上游 master 快照（经 zfly / 原 MyZig 转抄） | 双许可：**MIT 或 Public Domain（二选一）** | Sean Barrett / stb contributors | `third_party/stb` | 是（编进 gfx 模块） | 否（只加了 3 个宏开关的包装头 stb_c.h） |
| [Zig 编译器与标准库](https://ziglang.org) | 0.17.1，仅构建期 | MIT | Zig contributors | 构建机 | 否 | — |

许可证全文位置：

- `third_party/litehtml/LICENSE`（BSD-3-Clause）
- `third_party/litehtml/src/gumbo/LICENSE`（Apache-2.0）
- `third_party/quickjs/LICENSE`（MIT）
- `third_party/stb/stb_image.h` 文件头即许可证声明（MIT / Public Domain 双选，本项目取 MIT 分支，与其余依赖一致）

## 移植来源（不进产物清单，但必须登记）

除上面「随仓库/随产物分发」的第三方代码外，还有一处来源必须写清楚：**zfly**（原项目名 MyZig，Zig 包名 `.zcat`）。

| 项 | 值 |
| --- | --- |
| 仓库 | <https://github.com/luckyme258/zfly>（公开） |
| 许可证 | **MPL-2.0**（v0.1.2 / 2026-12-22 起。历史：v0.1.0–0.1.1 是 MIT → 2026-12-21 短暂改为 AGPL-3.0-or-later → 2026-12-22 起 MPL-2.0。2026-12-23 按 `LICENSE` 与 v0.1.2 tag 实测复核，本表此前写 AGPL-3.0 是旧状态） |
| 与本项目的关系 | **同作者**（luckyme258）。fun 的若干文件由作者本人从 zfly **移植并改写**：`src/gfx/dx.zig`（D3D11 COM 绑定）、`src/gfx/dwrite.zig`（字形三通道踩坑结论）、`src/gfx/imgdec.zig`（stb_image 内存解码 + 解码即缩放）、`src/gfx/text.zig` 与 `src/page/*` 的部分写法 |
| 是否链接 | **不链接、不进 `third_party/`、不进构建**（`build.zig` 无外部模块依赖） |
| 授权成立的理由 | 两条各自成立：① **MPL-2.0 与 GPLv3 兼容**——§3.3 允许把 MPL 代码作为 Larger Work 的一部分按 GPL 分发，义务是保留原文件的版权与许可声明（`src/gfx/*` 已保留出处注释）；② 作者是两份代码的著作权人，可自行再许可。因此 fun 整体仍按 GPL-3.0-or-later 发布 |
| 第三方要注意 | 若**外部贡献者**想从 zfly 复制代码进 fun，按 zfly 的 **MPL-2.0** 处理即可：**文件级** copyleft，保留版权与许可声明，与 GPLv3 不冲突（不是 AGPL，没有网络服务条款） |

一句话：**zfly 是 MPL-2.0，fun 是 GPL-3.0-or-later；这两种协议本来就兼容（MPL-2.0 §3.3），加上两份代码同一个作者，授权链上没有悬空项。**

## 许可取向：为什么是 GPL-3.0-or-later

本项目的定位是**社区项目，不走商业化**，许可选择全部服务这一条：

1. **允许商业使用，但强制开源。** 这一点必须说准，免得以后自己看糊涂：GPL **不禁止**商业使用。任何人都可以卖基于 fun 的产品，条件是**把源码随目标二进制一起交给拿到它的人**，并且改动继续以 GPLv3 分发。它挡的不是「赚钱」，是「赚了钱还把改动藏起来」。
2. **为什么不选 MIT / MPL-2.0。** 两者都允许闭源改造后分发，等于把「别人拿去做闭源产品」合法化。既然不打算商业化，也就没有「要被人尽量广泛采用」的诉求，宽松许可换来的那点便利不值当放弃著佐权。
3. **为什么不选 CC BY-NC 这类「非商业」条款。** 它不符合开源定义（OSD 第 6 条禁止限制使用领域），进不了发行版，也没法和现有依赖合规共存；而且「商业」本身无法界定（公司内部自用算不算、外包给客户部署算不算），模糊条款在真出事时等于没有。
4. **为什么不用 AGPL。** AGPL 补的是「SaaS 改了不给源码」这个洞。fun 是本地程序，不提供服务端形态，这个洞不存在。
5. **为什么不是 GPLv2。** gumbo 是 Apache-2.0，**Apache-2.0 与 GPLv2 不兼容**，与 GPLv3 兼容，所以只能取 v3 一系。BSD-3 与 MIT 是单向兼容：可以并入 GPLv3 作品，反过来不行。

配套两件事（防止许可被绕开）：

- **名称与图标不随代码许可授予**，见 `CONTRIBUTING.md` §2。fork 随便，但不能顶着 fun 的名字发版。
- **贡献授权**见 `CONTRIBUTING.md` §1：提交即同意以 GPL-3.0-or-later 分发，并授权维护者另授许可。GPL 是不可逆的，这一句保住将来双许可 / 闭源变体的可能。

## 不分发的部分

- `ref/`：lexbor / litehtml / quickjs 的浅克隆参考副本，已在 `.gitignore`，**不入库、不参与构建、不随产物分发**。里面的 LICENSE 仅作本地参考保留。
- 构建期下载的测试夹具 React 18.2、Vue 3.5（均 MIT），落在 `.zig-cache/`，不入库、不随产物分发。
- Windows 系统组件：Direct3D 11、DirectWrite、WIC、GDI 通过系统 DLL 调用，不打包、不再分发；GPLv3 下按“系统库”处理。
- 字体：只调用系统已安装字体（Segoe UI、微软雅黑等），仓库内**不含任何字体文件**。系统字体不得随程序再分发，这是字体许可证的独立约束。

## 修改声明

截至本文件写入时，`third_party/` 下的上游文件**未做任何修改**（`third_party/stb/stb_c.h` 是 translate-c 的声明根、`stb_impl.c` 是唯一 C 编译单元，都是 T16 加入的构建包装，不是上游发行文件）。对 litehtml 的行为影响全部发生在 `src/platform/litehtml_adapter.cpp`（我方代码）与 `build.zig` 的编译选项（如 `-Dlh-perf` 只打开上游自带的埋点宏，不改源码）。

若将来修改 `third_party/` 内代码：BSD-3 与 Apache-2.0 都要求**保留版权声明与免责声明**，并在本文件登记改动范围。

## 分发时的 GPL 义务（注意）

GPLv3 的义务绑定在“分发”上，不绑定在“使用”上：

- 只自己编译、自己用：无任何义务。
- 把 `fun.exe` 发给别人（哪怕免费）：**必须同时向对方提供对应源码**。仓库已公开就给仓库地址 + 对应 tag / commit；未公开则随包附源码，否则构成违反 GPL。
- 修改后分发：同样要给源码，并保留本文件与各 LICENSE。
- 卖（商业分发）：同样合法，义务与上面完全相同 —— 收了钱也得给源码。**GPL 管的是「开源」，不是「免费」**。
- 别人要拿 fun 去做闭源产品：不允许。这正是本项目的许可目的（见上节）。

## 升级第三方组件时的检查清单

1. 覆盖源码后确认各 `LICENSE` 文件仍在原位、内容未被裁剪；
2. 更新本表的版本号 / 提交号；
3. 新增任何第三方代码 → 在本表登记（含许可证与版权人）；
4. 若改动了第三方源码 → 在“改过”列写清楚，并在“修改声明”里说明改了什么。
## 变更记录

- 2026-12-20：剔除 `third_party/zig-quickjs-ng`（第三方 Zig 绑定包，从未参与构建；引擎走 `translate-c` 自绑 C API）。随之上表移除该项。
- 2026-12-23：**逐项复核全部第三方许可并更正 zfly 的标注** —— zfly 现为 **MPL-2.0**（v0.1.2 / 2026-12-22 起），此前写 AGPL-3.0 是 12-21 的旧状态；「分发时的 GPL 义务」里“当前仓库是 PRIVATE”一句改为不依赖仓库状态的写法。复核依据：本地 `third_party/litehtml/LICENSE`（BSD-3）、`third_party/litehtml/src/gumbo/LICENSE`（Apache-2.0）、`third_party/quickjs/LICENSE`（MIT）与 `quickjs.h` 版本宏 0.18.0、`stb_image.h` 尾部 MIT / Public Domain 双选声明、`VERSION.txt`（Gumbo 0.14.1）；上游 raw LICENSE：lexbor（Apache-2.0）、Ladybird（BSD-2-Clause）、netsurf-browser 的 libdom / libcss / libhubbub / libnsgif（MIT）、SheenBidi（Apache-2.0）、plutosvg（MIT）、nanosvg / nanovg / blend2d（zlib）、z2d（MPL-2.0）。
