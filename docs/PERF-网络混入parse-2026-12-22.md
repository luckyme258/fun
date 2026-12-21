# parse 的时间有多少是假的：6 个跨域样式表把网络等待记进了 parse

> 2026-12-22 晚。这份文档推翻了同一天写的 `docs/PERF-parse归因-2026-12-22.md` 的核心结论。
> 一句话：**必应页 parse 的 600–870 ms 里，86% 以上是 6 次真实 HTTP 往返，不是解析。**
> `import_css` 本体只要 **0.85 微秒**。

## 1　一个一直对不上的数字

快档下必应页（`C:\Windows\TEMP\pg_bing.html`，104,587 B，478 元素，深度 13）：

| 段 | 时间 |
|---|---|
| parse | **600–870 ms** |
| layout | 5.5 ms |
| script | 50 ms |

gumbo 单独跑这份 HTML 只要 7 ms。也就是说 parse 里凭空多出两个数量级的东西。

同一天的归因文档把它记成「`el_link` 里 94 次 `import_css`，每次约 8 ms」，并按这个结论修了 512 KB 缓冲复用（T19-A），parse 从 2808 降到 1392 ms，看着像验证成功。

## 2　排查链：四步，每步都否掉前一步的解释

### 第一步：数调用次数（`FUN_DBG_CSS=1`）

176 行日志 / 2 轮 ≈ **94 次/轮**。数字对上了，但这一步有两个坑（已记入 `AGENTS.md` §9.8）：

- 第一次忘了带 `-Dbench-file`，file 页直接跳过，计数为 0，白跑一轮；
- `-Dbench-runs=1` 会被 `bench.zig` 的 `@max(2, opts.runs)` 钳成 2。

### 第二步：把 94 次拆成四段埋点

在 `litehtml_adapter.cpp` 的 `import_css` 里埋 `ia: all` / `ia: call` / `ia: assign` / `ia: base`：

```
ia: all  = 801 / 748 / 725 ms
ia: call = 800 / 748 / 724 ms
ia: assign = 0
ia: base   = 0
```

**adapter 自己一处 0 ms 都没有**，时间 100% 在那一次跨 ABI 调用里。`assign`/`base` 是纯 C++ 循环和字符串赋值，全 0 —— 说明不是我们写的代码慢。

### 第三步：改在 Zig 侧用 QPC 逐次计时（`FUN_IA_TIME=1`）

不猜了，让程序自己报每一次的真实耗时（`[ia] span=…us load=…us rest=…us total=…us`）。188 次调用的分布：

| 分组 | 次数 | 合计 |
|---|---|---|
| 快的 | **176** | **0.15 ms**（平均 0.85 μs） |
| 慢的 | **12** | **1677 ms**（每次 114–177 ms） |

### 第四步：12 个离群点在哪

第 1 轮：`#10 171.6` / `#11 123.9` / `#13 124.1` / `#15 134.4` / `#19 133.2` / `#92 177.1`
第 2 轮：`#104 130.0` / `#105 153.4` / `#107 114.1` / `#109 123.7` / `#113 175.9` / `#186 116.2`

两轮的偏移**正好差 94**，位置一一对应。**这是确定性重现，不是 warmup、不是 CPU 抢占。**

## 3　为什么正好 6 次/轮

数必应页的 108 个 `<link>`：

- **88 个**是同域相对路径 `/rp/xxx.css` → 解析成 `bench://page/rp/xxx.css` → `isHttp` 为假 → 立刻返回，**0.85 μs**；
- **6 个**是 `r.bing.com` 的绝对 `https://` URL → `isHttp` 为真 → **真的发出 HTTP 请求** → 每次 114–177 ms。

6 × 140 ms ≈ 840 ms。这就是 parse 里被记进去的那笔钱。

## 4　一个结论的连锁崩塌

一旦承认「parse 里混着网络」，同一天所有解释不了的现象全部自洽了：

| 现象 | 旧解释 | 真因 |
|---|---|---|
| parse 只提速 1.76×，而 layout 15×、script 9× | 「parse 的成本不随指令数下降」 | 网络等待不随指令数下降，68% 的分母是网络 |
| 加埋点后 parse 反而变快 | 「埋点开销为负」 | 那一轮网络恰好快 |
| 512 KB 缓冲复用降了 2/3 | 「缓冲区清零是主因」 | 大概率巧合，两次运行网络状况不同 |
| parse 在 600–870 之间跳 37% | 「1 核机器 CPU 噪声」 | 网络抖动 |

**「6.5 ms/张」这个数从来没存在过。**

## 5　被推翻/需要撤回的结论

1. **T19-C 作废**。原条目写「`parse_attributes` 剩余 8 ms/次（745 ÷ 94）的第二来源」，候选是字符串 assign、`string_id` 查找、`shared_ptr` 原子操作 —— 全都不存在。745 ms 是 6 次网络往返，除以 94 只是把网络的账摊到了 94 次调用上。**这一条从「待开工」直接改成「作废（前提不成立）」。**
2. **批量方案作废**。「把 94 次同步回调合并成 1 次」曾被评为 P0 —— 0.85 μs × 94 = 80 μs，优化它毫无意义。
3. **T19-A 的成绩要重算**。缓冲区复用本身是好改动（不会更慢），但它降下来的 1416 ms 里有多少是网络波动，得用离线档重测才知道。
4. **`docs/PERF-口径.md` 里所有 parse 数字都脏**。这份口径文档必须补一条：**bench 默认不隔离网络，报 parse 数必须先跑离线档**。

## 6　仪表缺陷与修法：`-Dbench-offline`

一个本该纯离线的解析基准，悄悄发了 6 个真实 HTTP 请求。这不是 bug，是**仪表设计缺陷**：它没有把「变快」和「网好」区分开的能力。

修法（四处最小改动，生产路径零开销）：

| 文件 | 改动 |
|---|---|
| `build.zig` | 加 `-Dbench-offline` 选项，塞进 `bench_opts` |
| `src/net/css.zig` | `Skip` 枚举加 `.offline`，`label()` 加分支 |
| `src/page/host.zig` | `Host` 加 `css_offline: bool = false`；`cbImportCss` 最前面短路，连 URL 解析都不做 |
| `test/bench.zig` | `host.css_offline = opts.offline`；print 带上 `offline={}` |

跑法：

```powershell
& D:\tools\zig\zig.exe build bench -Dfast -Dbench-offline=true `
    -Dbench-file=C:\Windows\TEMP\pg_bing.html -Dbench-runs=20
```

短路的语义是 `Skip.offline`，**不是失败**，这样 `css_skipped` 统计还能对上：
「本页 N 张表，离线档全跳过」和「本页 N 张表，抓失败」在账上是两件事。

## 7　对工单的影响

- **T17-C（外链脚本并发抓）从「性能优化」升级为「正确性 + 体感」**：今晚证明跨域资源是**串行阻塞解析**的，6 个样式表就能吃掉 840 ms，而且这 840 ms 全挡在首屏之前。同一病根还包括：外链脚本（Notion 54 个 script 里 47 个外链）、跨域图片。
- **真正的提速点不在 CPU，在「别串行等网络」**：预扫 + 并发 + 缓存这一套设施（T17-C / T17-D / T19-A 共用）才是主线。
- **`Caps.max_sheets = 8`（T19-B）依然是 P0 正确性**：必应一页 94 张表只抓 8 张，86 张被丢，排版必然失真。离线档能让这件事量得干净。

## 8　复现

```powershell
# 1) 数一轮调了多少次 CSS
$env:FUN_DBG_CSS='1'
& D:\tools\zig\zig.exe build bench -Dfast -Dbench-file=C:\Windows\TEMP\pg_bing.html -Dbench-runs=2
# → 176 行 [css]，看其中 r.bing.com 的 href 是不是正好 6 个

# 2) 逐次打耗时（Zig 侧 QPC）
$env:FUN_IA_TIME='1'
& D:\tools\zig\zig.exe build bench -Dfast -Dbench-file=C:\Windows\TEMP\pg_bing.html -Dbench-runs=2 2> C:\Windows\TEMP\zi2.err
# → 188 行 [ia]，12 行 >100ms

# 3) 离线档（干净基线）
& D:\tools\zig\zig.exe build bench -Dfast -Dbench-offline=true -Dbench-file=C:\Windows\TEMP\pg_bing.html -Dbench-runs=20
```

注意 `zi2.err` 是 **UTF-16LE**（PowerShell 5.1 的 `>` 重定向），python 读要 `.decode('utf-16')`。

## 9　这一轮的纪律（已并入 `AGENTS.md` §9）

1. **任何「某一段慢」的结论，先说清这一段有没有网络在内。** 有网络在内，就不是性能问题，是架构问题。
2. **离群点比均值有用。** 176 次 0.85 μs 和 12 次 140 ms，均值会告诉你「平均 8.9 ms/次」，那是纯粹的误导。
3. **埋点要打在自己的代码里，不要只打在被调方。** 这次是靠 Zig 侧 QPC 才看见「adapter 里是 0」。
4. **压测默认离线。** 只有专门测网络的轮次才允许联网，且必须在结果里注明。
