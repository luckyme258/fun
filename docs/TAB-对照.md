# Tab.（gettab.dev）对照表

调查日期：2026-12-19　对象：Tab. 0.1.3220 ～ 0.1.3225 系列构建

> **口径声明**：「我们」列已于 2026-12-20 按当时 HEAD 刷新（B/C 级与 WPT、真窗口都有对应探针可复跑）；Tab. 侧数字仍是 2026-12-19 的调查值。

这份东西只干两件事：把 Tab. 的公开数字钉在墙上，把我们自己的进度钉在旁边。
以后报进度就填一格，别靠感觉说"差不多了"。

---

## 1. 它是什么

Rust 写的自有浏览器引擎，卖点不是给人浏览，是**给 AI agent 当浏览器**：多个会话并发、每个会话几十 MB。
官网原话「Not a wrapper」，没有 Chromium / WebKit / Gecko 在底下。

## 2. 公开数字（Build 0.1.3218，2026-12-15 测）

| 项 | Tab. | 我们（当下） |
|---|---|---|
| Test262 | 102,582 / 102,582（100%） | 未接 |
| WPT testharness | 2,208,761 / 2,254,527（97.97%） | 目标 4,504 条过 90% |
| WPT rendering | 29,745 / 33,380（89.11%） | 未测 |
| WPT 其余兼容 | 55,276 / 61,465（89.93%） | 未测 |
| WebAssembly 规范 | 138,621 / 138,621（100%） | 未做 |
| 与 Chrome 同口径 WPT | 2,201,068 vs 2,191,649 | — |
| 安装包 | 33MB 单文件 | 无 |
| 每 agent 会话内存 | 69MB（1GB 跑 14.8 个） | 无 |
| 冷启动 | 窗口 104ms，HN 画完 1,138ms | 未测（窗口已有：T7-B GDI 上屏 13/13） |
| 页面渲染（我们） | — | onlyeuro 页高 5,765px / render 13.2ms / draw 3.8ms |

## 3. GitHub 情况（2026-12-19 实测）

- **没有公开仓库**。GitHub 搜 `gettab.dev` → 0 个仓库；搜 `kingmaker browser engine`（它的二进制名）→ 0 个仓库。
- **闭源、只发二进制**（33MB 单文件）。没有源码、没有构建脚本、没有 CI 日志。
- **依赖是开源的**：`html5ever`、`cssparser`（Servo）、`wasmi`、`rustls`，另有 third-party 页列许可证。
- **测试口径自建**：数字挂在 `tab-board.pages.dev/board.json`，只有自报数据 + 方法说明 JSON，没有第三方复现记录。

结论：**220 万这个数字是不可自行验证的**。能验证的只有"它在真机上跑起来、能点、能读 DOM"这些视频。
这不等于数字造假——它的 changelog 细到能对账（下面第 5 节）——但对我们来说，它是一份**营销资产**，不是**测量资产**。

## 4. 外部信号

- HN「Show HN: Tab – a browser engine from scratch in Rust」：3 points、0 comments。
- 第三方汇总站（ainews radar，2026-11-06）指出口径漂移：Reddit 上 91.43% WPT / 97.83% Test262，HN 上说 95%，
  官网现在 97.97%；并明确写"没有独立基准、没有安全审计、没有下载确认、没有采用证据"。
- 安全是公开软肋：评论里被提，官方没有审计报告。

## 5. 它的 changelog 才是最有价值的东西

0.1.3186 → 0.1.3225，一周内几十个构建，条目全是**具体到能复现**的回归与性能：

- 「Pass Edge on the WPT chart: about 10,000 more passing subtests」（下一档目标是 Edge）
- 「1,736 board rows no browser can pass」（承认测试集里有不可能过的行）
- 「YouTube's ad → content switch: 45 s → 14 s」
- 「A full-window radial gradient + big blurred shadows cost ~50 ms per frame」
- backlog 里躺着：Service Workers、WebGPU、`requestIdleCallback`、Shadow DOM、MathML、view transitions

这份清单说明一件事：**DOM 绑定只是入场券，长尾在媒体、动画、合成与安全隔离上。**

## 6. 对我们三条结论

1. **它证明"WPT 是唯一刻度"是对的**，但也说明刻度是六位数起。我们的 4,504 条是入场券，不是成绩单。
2. **闭源是它的选择，也是我们的机会**：同样的数字，挂在公开 CI 上就是可复现的，挂在自家 JSON 上就是自报的。
3. **它真正的护城河不是 WPT，是 agent 面**：MCP 八个工具（`navigate/query/input/wait_for/eval_js/screenshot/console_log/network_log/perf`）、
   会话 pause/fork/replay、审批闸门（"Pay" 按钮要人点头）、每页独立 engine 进程。

## 7. 我们的填空位（每次报进度改这一列）

| 里程碑 | 目标 | 现在 |
|---|---|---|
| A 级：JS 建树出字 | `draw_text` 收到 "Hello" | **已过**（页高 54px，2 条文字指令） |
| B 级：样式生效 | React 18.2 计数器上色可见 | **已过**（C17：真页面 `#root` 挂 React 18.2，`t7e-style`） |
| C 级：交互 | 点击 +1 数字真变 | **已过**（`t7e-event`：click → useState → 1） |
| G1 WPT（`dom/nodes`） | 3,356 条过 90% | 1,533 / 2,374 = **64.57%**（2026-12-20） |
| G2 WPT（events/collections/traversal） | 1,148 条过 90% | 混在全量 391 文件里跑，未单列统计 |
| 真窗口 | 冷启动到首屏出图 | 已上屏（T7-B GDI 13/13、0 px 差；T7-C 17/17）；冷启动未测 |
| 网络层 | 不被 TLS 指纹 403 | 未做（网易 CSS 已实测 403） |
