# AGENTS.md — fun 项目协作约定

面向「会在这个仓库里跑命令的 AI 协作者」。人也可以照做。

## 0　一句话

**任何预计超过 30 秒的命令，都不许占着前台跑。**

## 1　为什么有这条（不是洁癖，是踩出来的）

2026-12-20 实测事故：

1. 前台跑 `zig build check`（冷缓存要几十秒）；
2. 用户中途发来一句话 → 工具调用被打断 → 承载命令的 shell 被杀；
3. 但 `zig` 子进程**没有死**，还在继续编译；
4. 日志重定向的句柄是 shell 持有的，shell 一死，句柄没了 → 日志变成 **0 字节**；
5. 结果：命令其实在跑，看起来却像挂了；如果此时重跑，两个 `zig` 会撞 `.zig-cache` 锁，报一串莫名其妙的错。

所以问题不是"能不能等"，是**前台跑的进程不能拥有输出、也不能被对话打断**。

## 2　硬规则

1. 前台只跑 **≤30 秒** 的命令：查状态、读日志、`git status`、`zig ast-check 单个文件`、`Get-Process`。
2. 预计 >30 秒的一律后台：`zig build check`、`-Dfast` 首次全量编译、`bench` / `bench-res` 多轮、`wpt-run`、任何冷缓存下的 `zig build <step>`。
3. 后台任务必须凑齐三件套：**`.cmd` 包装 + `.log` + `.done`**，`.done` 里写退出码。
3b. 起后台任务优先用 **`E:\codes\CPUControl\cc.ps1 run -Name x -Cmd "..." -Cpu 40 -Dir E:\codes\fun`**：同样的三件套契约，外加 CPU 硬上限（Job Object 限速），免得编译把机器顶到峰值。查状态用 `cc.ps1 status -Name x`。该工具已独立成项目，本仓库不再自带副本。
4. 判断成败**只看 `.done` 的退出码**；`.log` 只用来读细节。
5. **日志 0 字节 ≠ 失败**。前台被打断时日志必然丢，这是句柄问题，不是命令问题。
6. 中断后先核对，再决定是否重跑：进程还在吗？`.done` 有了吗？**禁止盲目重跑**。
7. 发现残留 `zig` 进程：**等它自己退出**（它会把缓存写完），不要 `Stop-Process`——杀掉会留下半写缓存，下一次编译报的错跟真因无关。
8. 后台任务一起来，**必须在同一条回复里给出"现在能并行做什么"**（见 §7）：不许只回"在跑了，等吧"。
9. **文本文件一律 UTF-8 无 BOM**（`.md` / `.zig` / `.cpp` / `.h` / `.py` / `.js`），换行交给 git（`core.autocrlf=true`，库里存 LF）。例外只有两类，都是有理由的：**含中文的 `.ps1` 必须带 BOM**（PowerShell 5.1 按 ANSI 读无 BOM 文件，中文会乱、引号会被吃掉）；`third_party/` 与 `ref/` 原样保上游字节，方便日后同步对比。写文件时用 `UTF8Encoding($false)` / `encoding="utf-8"`，别用 PS 的 `Out-File` 默认（会加 BOM）。查：`python tools\check_text.py`（干净 exit 0，发现 BOM exit 1 并列出文件）。2026-12-20 一次扫出 13 个带 BOM 的文件（README / build.zig / bridge.zig / host.zig / images.zig / probe_images.zig / probe_t7b_window.zig 等），都是不同工具写进去的。
10. **等待不等于闲着**：后台任务在跑的时候，每一次汇报都必须带"这一轮我又推进了什么"（写了一段代码、查实了一个根因、跑通一次语法检查都算）。连续两次汇报只有"还在跑"＝违规，用户会当场点出来（2026-12-20 原话：「你不应该什么也不干，去等他」）。
11. **总数异常先对账，再解释**：全量指标（WPT `tests` / `pass` / `rate`）出现大幅跳动时，第一件事是**逐文件对账**找出差异落在哪几个文件，第二件事才是解释原因。禁止先编一个机制解释再去凑证据——2026-12-20 我看到 `tests 2374→4348` 就顺口说"iframe 共享 realm 导致重复注册"，实测逐文件对账只有 **1 个文件**变了（`ParentNode-querySelector-All.html` 1→1975），跟 realm 一点关系没有。
12. **改完 prelude 必须做全文语法检查**：`node tools\sel_probe.js` 只 eval 选择器解析那一段，别的段落的语法错它看不见（2026-12-21 的 `staticList` 事故）。固定两步——`python C:\Windows\TEMP\ext.py`（剥 `bridge.zig` 里所有 `\\` 行到 `prelude_check.js`）+ `node --check`，退出码 0 才许起构建。
13. **探针一次只挂一条消息，但要把所有子判据塞进这条消息里**：写成 `assert_true(false, 'DEBUG ' + msg.join(' | '))`，先算完所有 `msg.push(...)` 再断言。WPT harness 第一条断言失败就中断该 test，分批断言等于把后面的信息扔掉（2026-12-21 探针 pfr1 → pfr2 就是这么返工的）。

## 3　模板：起一个后台任务

名字自取（`check` / `bench` / `bres`…），路径全用绝对路径。

```powershell
$name='check'; $dir='E:\codes\fun'; $tmp='C:\Windows\TEMP'
$body = @'
@echo off
cd /d {{DIR}}
"D:\tools\zig\zig.exe" build check > "{{TMP}}\fun_{{NAME}}.log" 2>&1
echo %ERRORLEVEL% > "{{TMP}}\fun_{{NAME}}.done"
'@
$body = $body.Replace('{{DIR}}',$dir).Replace('{{TMP}}',$tmp).Replace('{{NAME}}',$name)
[IO.File]::WriteAllText("$tmp\fun_$name.cmd", $body, [Text.Encoding]::Default)
$p = Start-Process -FilePath "$tmp\fun_$name.cmd" -WindowStyle Hidden -PassThru
$p.Id | Set-Content "$tmp\fun_$name.pid"
"started pid=$($p.Id)"
```

要点：`Start-Process` **不加** `-NoNewWindow`、不加 `-Wait`。这样 cmd 是独立进程，不挂在当前 shell 的作业树上；对话被打断时它照跑，日志句柄在它手里，不会丢。

换任务只改 `.cmd` 里那一行 zig 命令行，其余不动。

反面教材：别图省事写成 `"@echo off`r`ncd /d $dir`r`n"…"` 这种双引号拼串——PS 5.1 会把里面未转义的 `"D:\…"` 当成字符串结束，直接 `Unexpected token` 报错。用单引号 here-string + `{{占位符}}` 替换，安全且可读。

**多条命令必须写进 `.cmd` 分行的，不要塞进 `-Cmd` 用 `&` 串**（2026-12-21 踩到）：`cc.ps1 run -Cmd "a & b & c"` 生成的 `.cmd` 是 `a & b & c > log 2>&1`，重定向只绑最后一条，前面几条的输出全丢。四块 WPT 分跑就是这么只跑了一块还看着像跑完（`done=0`、日志只有一个 `SUMMARY`）。正确做法：把四条写成 `run_chunks.cmd` 里四行，每行前 `echo === CHUNK n ===`，再用 `-Cmd "C:\Windows\TEMP\run_chunks.cmd"` 起它，日志里就有明确分块标记。

## 4　模板：轮询（每次调用控制在 10 秒内）

```powershell
$name='check'; $tmp='C:\Windows\TEMP'
$done = "$tmp\fun_$name.done"
$pidf = "$tmp\fun_$name.pid"
$alive = $false
if(Test-Path $pidf){ $alive = (Get-Process -Id (Get-Content $pidf) -ErrorAction SilentlyContinue) -ne $null }
"alive=$alive done=$(Test-Path $done)"
if(Test-Path $done){ "exit=" + (Get-Content $done) }
Get-Content "$tmp\fun_$name.log" -Tail 15 -ErrorAction SilentlyContinue
```

## 5　判读表

| 现象 | 含义 | 动作 |
|---|---|---|
| `.done` = `0` | 成功 | 读 `.log` 取结果，可以汇报 |
| `.done` ≠ `0` | 失败 | 读 `.log` 定位；**别重跑**，先看是真错还是环境问题 |
| 没有 `.done`，进程还在 | 还在跑 | 等；每 10–20 秒看一次 CPU 有没有在涨 |
| 没有 `.done`，进程没了 | 被打断或崩溃 | 读 `.log` 末尾（可能空），再决定重跑 |
| 全量总数突然跳变（`tests` / `pass` / `rate`） | 可能是某一个文件整段开始跑或整段停跑 | **先逐文件对账**（拿两轮 `F ` 行做差），看差异集中在哪几个文件；**不许先编机制解释** |
| 改动后 `pass`/`fail` 总数**一点没变** | 两种可能：改动真的没生效，或者改动生效了但只是把「A 种失败」换成了「B 种失败」 | **必须 `Compare-Object` 两轮的 `R ` 明细行**，不能只看 `SUMMARY`。2026-12-20 改 `defaultView` 后 `pass` 1228 / `fail` 747 一个数都没动，我以为没生效，一 diff 才发现 **568 行失败原因全变了**（`cannot read property 'defaultView' of null` → `invalid 'instanceof' right operand`），修复其实是生效的 |
| WPT 某文件 `tests` 从个位数涨到上千 | 那个文件以前很早就中断，现在整段跑完了（常见于 iframe 类用例：以前等不到 `load`） | 看该文件是否含 `<iframe>`；若有，说明是帧源接线的功劳，不是"重复注册" |
| 全量 `rate` 掉了一点但 `pass` 绝对值涨了很多 | 分母变了（新跑起来的整段用例里失败居多） | 报数时要**同时给 pass 绝对值和分母**，只报 rate 会误导 |
| `zig build` 过了，WPT 却整份 `tests=0` + `F bridge-failed: SyntaxError` | prelude 是 Zig 的 `\\` 原始字符串，**Zig 编译器不校验里面 JS 的语法**，所以能编过 | 跑 `python C:\Windows\TEMP\ext.py` 剥出 `prelude_check.js`，再 `node --check`。2026-12-21 就是这样抓到 `staticList` 里残留的 `forEach: function…`（少写 `o.` 变成标签） |

## 6　汇报纪律

说"跑完了"之前，必须有一条命令同时证明两件事：**`.done` 的退出码** + **进程已退出**。

禁止用"应该跑完了吧"当结论——本项目已经因为这种猜测返工过一次。

## 7　后台编译期间：必须主动提醒可并行的事

编译不是"等"，是**空出来的时间窗口**。起了后台任务之后，不许只回一句"在跑了，等吧"，必须同时给出"现在能并行做什么"。

### 7.1 硬规则

0. **前置闸门：没写并行清单，不许发命令。** 顺序固定——先在脑内定下「这十几分钟能推进哪 3 件」，把清单写进回复，再发后台命令。两次踩坑记录（2026-12-20 同一晚）：`wptwc1`、`wptwc3` 都是「起了任务、只回一句在跑」，用户当场指出「编译的时候为什么不提醒我还能做其他不冲突的事情」。
1. **起后台任务的那条回复里就要带上并行建议**：说清"接下来这十几分钟可以推进哪几件、为什么不冲突"。用户不该自己想办法填这段空档。
2. 并行建议要给**具体到能立刻动手**的条目（改哪个文件、读哪份日志、跑哪条命令），不是"你可以看看文档"这种。
3. 编译期间**不许再起第二个 `zig build`**：两个进程会撞 `.zig-cache` 锁，报的错跟真因无关（见 §1 事故链）。
4. 编译期间**不许改正在参与编译的源文件**——改了就白编，下一次还得全量重编。要改就先记下来，等这一批编完。
5. 一段"在跑"的时间里，每次汇报都要带：`.done`/进程状态 + 已并行推进了什么 + 下一步建议。

### 7.2 哪些活不跟编译冲突（可直接做）

| 类型 | 例子 | 为什么安全 |
|---|---|---|
| **读日志 / 读代码** | 分析 `bg_*.log`、`wpt` 的 `R`/`X` 行、翻 `bridge.zig` 找根因 | 纯读，不碰缓存 |
| **写不进构建的文档** | `docs/*.md` 设计稿、工单、口径说明 | 不参与编译 |
| **抓数据 / 备夹具** | 抓真实站点存离线 HTML、生成 WPT 清单 | 纯文件与网络 |
| **离线脚本** | 分析/聚类用的 `python`、`node --check` 单个 js | 不占 `.zig-cache` |
| **只改文档类字符串** | `README.md`、`AGENTS.md` 本身 | 同上 |

### 7.3 哪些活要攒批（写代码可以，但别急着编）

改 `.zig` / `.cpp` / prelude 属于"要编才能验"的活。正确姿势是**攒一批再编一次**：

- 本机全量编一次要十几分钟（`page.zig` 这种被所有探针 import 的改动更是如此），改三处编三次 = 白等 40 分钟。
- 攒批时在回复里写清"这一批包含哪几件、验什么"，编完一次性对账。
- 每批编完记一句"这次重编是因为动了哪个文件"，方便以后判断改动的影响面。

### 7.4 一句话模板

> 后台 `xxx` 已起（pid=…）。这十几分钟可以并行推 A / B / C，都不碰 `.zig-cache`；`page.zig` 那批我先写着不编，等这轮完了攒成一批再编一次。

### 7.5 事故：把"等"当成了干活（2026-12-20）

用户原话：「你不应该什么也不干，去等他」「直接什么也不干了，消极怠工」。

现场复盘：

1. `wc5full`（全量 WPT 复测）起好之后，我**连着两次**汇报都只有"还在跑 + 日志多少字节"；
2. 等待手段是 `Start-Sleep -Seconds 120` 直接占住一次工具调用——**Sleep 不是等待，是把这一段空档浪费掉**；
3. 该做的是：Sleep 之前先把这几分钟能推进的活发出去（改下一批代码、跑 `node --check`、逐文件对账、查语料），轮询只做**短促的**状态确认（≤10 秒），确认完立刻回到推进；
4. 结果这十几分钟里能干的活（批 1 代码、`insertAdjacent*` 存在性、`Node.pic` 归属、逐文件对账）全被推到了事后，等于白等。

**判据（自查用）**：一次工具调用如果只是 `Start-Sleep`，那它必须紧跟在一次**已经交付了产出的回复**之后，且这轮 Sleep 要有明确理由（等外部异步完成）。不允许"我没事干，所以睡一会儿"。

### 7.6 事故续：空档不止"编译期"，跑测期同样算（2026-12-21）

§7 全节的措辞是"后台编译期间"，于是在 `zig build wpt-run` 这种"**先编译、再执行**"的 step 上出现了一个漏洞：编译只有 90–110 秒，真正的耗时大头是**之后的测试执行**（391 个文件 8–10 分钟）。我在编译结束、进入跑测阶段时只回了一句"全量在跑（约 3–4 分钟）。空档我先看 X 的失败明细"，**没给用户并行清单**，用户当场问「他在编译，你为什么又没有提醒我？我该干什么？」。

硬规则补两条：

1. **空档判定按"进程还占着"算，不按"是不是在编译"算**：只要后台还占着 `.zig-cache` 或 CPU 配额，就适用 §7.1 全部条款，`zig build xxx` 的测试执行阶段一样要写并行清单。
2. **阶段切换必须播报**：编译结束进入执行时，要明确说"编译完了，现在是执行阶段，还要 N 分钟，这 N 分钟能干 A/B/C"，不能笼统说"在跑"。
3 并行清单优先给**用户能拍板、我不动手也能推进**的决策项（下一批做哪个、要不要单独立批、文档口径怎么定），其次才是"我这边顺手做什么"。用户是要在空档里也推进项目，不是要看我有多忙。
