# buildwatch —— 编译耗时与 CPU 的存档框架

## 它解决什么问题

同一个仓库，编译一次可能是 110 秒，也可能是 300 秒以上，差别不在代码量，而在**动了哪一类文件**：

| 改了什么 | 谁要重编 | 代价（E:\codes\fun 实测） |
|---|---|---|
| `src/**/*.zig` | 只编 Zig | 约 110 s |
| 某个 `third_party/litehtml/src/*.cpp` | 那个 .cpp + 重新打库 + 链 | 约 170 s |
| `third_party/litehtml/include/litehtml/*.h` | **77 个 .cpp 全部重编** | 300 s 以上 |
| 只改 `.md` | 理论上不编，但 `zig build` 仍要走一遍 | 具体看实测 |

问题在于：想知道「这次为什么慢」就得再跑一次测量，而测量本身就是几分钟。所以把测量做成**编译的副产品**——跑一次编译，顺手落一份 JSON。以后翻 `builds/INDEX.md` 就能回答：

- 改 Zig 到底要多久？（有历史数，不用再测）
- 今天这次 170 秒，是代码重还是机器被别的任务抢了？（看 CPU 均值）
- A1 那条「不许改 litehtml 公共头」的规矩值不值？（看 `lh-header` 那几行的墙钟）

## 用法

在 `E:\codes\fun` 下：

```
python tools\buildwatch\buildwatch.py app -Dfast
    → zig build app -Dfast，自动补 --summary all

python tools\buildwatch\buildwatch.py check
    → zig build check（34 个测试，几分钟）

python tools\buildwatch\buildwatch.py --label release --release
python tools\buildwatch\buildwatch.py --raw D:\tools\zig\zig.exe build check   # 不经前缀
python tools\buildwatch\buildwatch.py --no-report --raw ...                    # 只跑不落盘
```

包装器的退出码**等于被包装命令的退出码**，所以可以当透明包装用，`$LASTEXITCODE` 照旧可判。

### 选项

| 选项 | 默认 | 说明 |
|---|---|---|
| `--label L` | 自动猜（`app` / `check` / `bench`…，再拼 `-fast`/`-release`） | 报告标签 |
| `--interval S` | 0.25 | CPU 采样间隔（秒） |
| `--cwd DIR` | 当前目录 | `zig build` 必须在有 `build.zig` 的目录下跑 |
| `--zig PATH` | `D:\tools\zig\zig.exe`，不存在则用 PATH 里的 `zig` | |
| `--raw` | 关 | 后面的参数原样执行，不加 `zig build` 前缀 |
| `--no-report` | 关 | 不写文件（临时用） |
| `--tail N` | 40 | 报告里保留输出末尾 N 行 |

## 产物

```
builds/
├── INDEX.md                      一行一次，滚动汇总（新记录在末尾追加）
├── latest.json                   最近一次（脚本可直接读）
└── 20261223-155719_selftest.json 每次一份明细
```

单份明细的字段：

```json
{
  "schema": 1,
  "id": "20261223-160512",              // 时间戳
  "label": "app-fast",
  "cmd": ["D:\\tools\\zig\\zig.exe", "build", "app", "-Dfast", "--summary", "all"],
  "start": "2026-12-23T16:05:12+08:00",
  "wall_s": 112.4,                     // 墙钟秒
  "exit": 0,
  "cpu": {
    "samples": 449,
    "cores": 2,
    "avg_pct": 68.3,                   // 整机平均占用
    "p95_pct": 99.0,
    "max_pct": 100.0,
    "busy_core_s": 152.6,              // 折合核秒 = 平均占用 × 核数 × 秒，跨机器可比
    "idle_share_pct": 31.7             // 编的时候机器还有多少闲置
  },
  "git": {
    "head": "695dcd2",
    "dirty": ["src/gfx/text.zig"],      // ← 最关键：这次为什么需要重编
    "kinds": { "zig": 1 }               // 归类：lh-header / lh-source / zig / cpp / doc / other
  },
  "artifacts": [{ "path": "zig-out/bin/fun.exe", "bytes": 5790720, "mtime": "..." }],
  "steps": [{ "name": "compile fun", "s": 86.2 }],   // 见「已知限制」
  "summary": "Build Summary: 56/56 steps succeeded",
  "tail": ["...输出最后 40 行..."]
}
```

**`git.kinds` 是这个框架的核心价值**。没有它，`wall_s=300` 只是一条孤立的数字；有了它就能看出「这次动了 `lh-header`，所以 300 秒是应得的」，或者「这次只改了 `zig` 却花了 290 秒，说明机器被抢了或缓存坏了」。

## 怎么用这份历史做决策

1. **估算等待时间**：编译前先看 `git status` 改了什么，翻 `INDEX.md` 里同类改动的墙钟，就知道该等 2 分钟还是 5 分钟，不用干等。
2. **验证 §9.30 的 A1 纪律**：如果历史上 `lh-header` 那几行都是 300 s+、`zig` 那几行都是 110 s，那「不许碰 litehtml 公共头」这条规矩就有据可依，而不是凭印象。
3. **识别机器被抢**：同样改 Zig，一次 110 s（CPU 均值 70%）、一次 240 s（CPU 均值 100% 且 `idle_share` 接近 0），说明慢的原因在机器负载，不在代码——这时候优化代码是白费劲。
4. **判断 DLL 拆分值不值**：`third_party` 那几行的墙钟如果长期稳定在 170 s 而 Zig 改动占绝大多数编译次数，那拆 `fun_lh.dll` 的收益就是「把 170 s 降到只重链接」；有历史数据才好算这笔账。

## 已知限制

- **固定开销约 2~3 秒**：Python 启动 + 采样线程 join + 一次 `git status`。对 110 秒的编译是 2% 误差，可以忽略；但**别拿它测 10 秒以内的命令**，会明显失真。
- **`steps` 目前可能是空表**：`--summary all` 已确认是 zig 0.17 的合法值，但「单步耗时」是否出现在输出里还没在真编译上验证过——第一次真编译跑完后要核对一遍 `builds/latest.json` 的 `steps` 字段。如果 zig 不打单步耗时，`wall_s` + `cpu` + `git.kinds` 三者仍然够用，只是少了「哪个 step 最慢」这一层。
- **CPU 采样是整机口径**，不是这个进程的。所以它回答的是「编的时候机器有多忙」，不是「这个编译吃了多少 CPU」。想区分的话看 `busy_core_s`（折合核秒）：双核机器上接近 `2 × wall_s` 就是这台机器被这个编译占满了。
- **不采样 GPU / 磁盘**。本项目上屏在 SYSTEM 会话走 GDI，暂时不需要。

## 自测记录

`builds/20261223-155719_selftest.json` 是框架第一次跑通的记录（`--raw git rev-parse`），用来确认 JSON 结构、`INDEX.md` 追加、`git.kinds` 归类三件事都正常。
