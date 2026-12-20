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

## 6　汇报纪律

说"跑完了"之前，必须有一条命令同时证明两件事：**`.done` 的退出码** + **进程已退出**。

禁止用"应该跑完了吧"当结论——本项目已经因为这种猜测返工过一次。
