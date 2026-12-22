# 性能口径（bench 仪表）

> 一句话：`zig build bench -Dfast -Dbench-runs=20` 出六段分档耗时 + 一份机器可读 JSON。
> **口径定义在这份文档里，代码只是执行者。改口径必须回来改这份文档，否则历史数据不可比。**

---

## 1　为什么要有这台仪器

没有固定口径的「我们快/慢」都是拍脑袋。要跟 Chrome / Edge 同台比，必须先做到三件事：

1. 把「打开一个页面」拆成**能对得上浏览器内核阶段**的几段，而不是一个总秒数；
2. 每段有**明确的起止锚点**（在代码里能指到行），不是估的；
3. 每次出数都带**构建档、提交号、视口、驱动类型**，让不同时间点的数据可比、可追。

---

## 2　跑法

```powershell
# 正式口径（速度优先，对外报数用这个）
zig build bench -Dfast -Dbench-runs=20

# 发布档顺手看一眼（体积优先，不是对比口径）
zig build bench -Drelease -Dbench-runs=20

# 加测一份真实页面
zig build bench -Dfast -Dbench-file=C:\path\page.html

# 报 parse 数必须用这个：禁掉一切 HTTP，量纯解析
zig build bench -Dfast -Dbench-offline=true -Dbench-runs=20
```

> **2026-12-22 起：报 parse 必须带 `-Dbench-offline=true`。**
> 因为 bench 抓外部 CSS 是**真发网络**的，跨域样式表会把 100 ms 级的往返记进 parse。
> 实测必应页 6 个跨域样式表让 parse 虚高 840 ms（占 86%），
> 详见 `docs/PERF-网络混入parse-2026-12-22.md`。

| 选项 | 默认 | 说明 |
|---|---|---|
| `-Dfast` | 关 | 全局 `ReleaseFast`；**性能口径必须带**，见 §3 |
| `-Drelease` | 关 | 全局 `ReleaseSmall`（发布体积档） |
| `-Dbench-runs` | 20 | 每页热态轮数（上限 64）；第 1 轮单独记作冷启动 |
| `-Dbench-file` | 空 | 额外测一份外部 HTML（追加一行 `file`） |
| `-Dbench-out` | `zig-out/bench.json` | JSON 落盘路径 |
| `-Dbench-width` / `-Dbench-height` | 960 / 600 | 视口 |
| `-Dbench-offline` | 关 | **禁掉一切 HTTP**（`import_css` 直接短路成 `Skip.offline`，连 URL 都不解析）。量「纯解析」的唯一正确姿势 |

产物：`zig-out/bench.json` + stdout 一张表。不进 `zig build check`——它要真开 D3D11、跑几十轮，属于度量工具，不是门禁。

---

## 3　构建档：`-Drelease` 不是 ReleaseFast（T9 结论）

`build.zig` 用的是 `standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSmall })`，所以：

- `zig build -Drelease` → **ReleaseSmall**（发布体积优先）；
- 没有 `-Doptimize` 这个选项（Zig 0.17 的构建系统只认 `-Drelease` 这个开关，传 `-Doptimize=...` 会直接报 `invalid option`）；
- 于是新增 `-Dfast`，把**所有模块**（含 gfx / page / script）一起提到 ReleaseFast。只给 bench 提档没意义，混编量出来的数不能用。

JSON 里 `"mode"` 字段记录实际档位，别把它看成装饰。

---

## 4　六段定义

计时锚点全部在 `src/page/page.zig` 的 `openTimed`，以及 `test/bench.zig` 的 `runOnce`；时钟统一 `gfx.nowNs()`（`QueryPerformanceCounter` 级）。

| 段 | 起止锚点 | 包含什么 | **不含**什么 |
|---|---|---|---|
| `canvas` | `fun_canvas_create` + `set_viewport` | 建画布、设视口 | 建 D3D11 设备（进程级，只建一次） |
| `parse` | `fun_doc_create` | gumbo 解析 HTML + 建 DOM 对象 | 样式计算、布局 |
| `layout` | `fun_doc_render` | 首次样式计算 + 布局 | 重排（属于交互路径，另测） |
| `script` | `Script.init` + `runInline` | 建 QuickJS 运行时、装 DOM 绑定、**eval 5900 行 prelude**、跑内联脚本、抽干微任务 | 定时器回调（宿主还是假的）；**页面无 `<script` 时整段为 0**（T21-A） |
| `draw` | `Page.draw` | Document → DrawList 的指令生成（含 `list.reset`） | GPU 提交 |
| `raster` | `Renderer.clear` + `submitList` | 清屏 + 把指令提交给 D3D11（CPU 侧） | GPU 执行完成（`present()` 在 Session 0 直接返回 0；`readback` 的 PCIe 回传**不进合计**，只在每页跑完卡一次同步） |

两点必须记住：

- **`draw` 量的是「视口内一次绘制」**。litehtml 自己按文档视口高度裁剪，滚出屏幕的内容不产指令——实测三种规模的页面指令数都锁在 93 条，所以别把 `draw` 当成「整页绘制成本」。
- **`script` 每页都从零起一个 QuickJS 运行时 + 重新 eval 一遍 prelude**，固定开销经实测是 **35 ms，不是 25–30 ms**（旧数是估的）。三段拆解见 §4-B。这笔钱只有「页面里确实有 `<script`」时才付。
- **`draw` 含 iframe 子文档**：`Page.draw` 里先画父文档、再调 `Frames.draw` 逐个画子文档（T7-F-B）。
  所以带 iframe 的页面，`draw` 里混着 N 份文档的指令生成；要单看某一份，用 `Frames.Stats.draw_ns`
  （只算 `fun_doc_draw` 调用本身，不含宿主的 scissor 切换）。当前夹具里没有 iframe，基线数字不受影响。

### 4-B　`script` 段的三段拆解（T21-A，2026-12-22）

`script` 段外面看着是一个数，里面是三件不相干的事。**想知道钱花在哪，必须拆开量**——方法：`FUN_JS_SPLIT=1`，stderr 打两行：

```
[js] rt=953us install=35479us      # Script.init 内部：建运行时 / 装 prelude
[js] run=2654us ran=1              # runAll：扫 HTML + 执行页面脚本
```

| 段 | 锚点 | 实测（`script` 页 3 轮） | 占比 |
|---|---|---|---|
| `rt` | `JS_NewRuntime` → `JS_NewContext`（+ SetMaxStack/SetInterrupt） | **0.36 – 0.95 ms** | ~2% |
| `install` | 22 个 `defineFn` + **5900 行 prelude 一次性 `JS_Eval`** | **35.0 – 35.6 ms** | **~97%** |
| `run` | 扫 HTML 找 `<script>` + 执行页面自己的脚本 | **2.5 ms**（`ran=1`） | ~7% |

三条不能忘的推论：

1. **建引擎不要钱，装框架才要钱。** `rt` 0.5 ms，说明「每页新建运行时」本身不是问题——问题是每页重编 5900 行 JS。
2. **`install` 与页面内容无关**，所以它是**每页底价**：`s` 页 script 段 35.6 ms ≈ 纯 prelude，`必应页` 48.9 ms = 35 底价 + 14 它自己的脚本。
3. **`l` 页的 120.3 ms 不是线性放大，是内存压力。** `l` 页元素多、parse 已占大片堆，同一份 prelude 在这个状态下变贵，多出的 85 ms 属于同一笔钱的通胀，不是第二笔成本。

因此 `Page.hasAnyScript()`（大小写不敏感扫 `<script`，O(字节)，微秒级）直接跳过整段：`l` 页 120.3 → **0**、`s` 页 35.6 → **0**、真有脚本的 `script`/`file` 页零变化。**判据比成本便宜三个数量级，这种开关必须放在最前面。**

剩下的 35 ms 底价是 T21-C（qjsc 预编译成字节码，预期 5–10 ms，2 h 工时，已延后）。

---

### 4-C　交互帧口径（T22，2026-12-22）—— bench 六段之外的第二种仪器

`bench` 六段（canvas/parse/layout/script/draw/raster）量的都是「打开一个页面」。
「交互零延迟」是另一条路径：`pump()` → 处理消息 → 标脏 → 重绘 → 上屏。
在 2026-12-22 之前，**这条路径一行计时都没有**，等于没有仪表。

开关：`FUN_FRAME=1`，stderr 每帧一行：

```
[frame] content build=2.64 submit=0.21 present=4.80 total=7.81 ms
```

三个入口（与三个 paint 函数一一对应）：

| 标签 | 触发时机 | 做什么 |
|---|---|---|
| `full` | 首帧 / 导航完成 / 尺寸变化 | reset → paintContent → paintChrome → syncAtlas → clear → submitList → present |
| `chrome` | 只动外壳（地址栏、历史面板） | 同上但去掉 paintContent，submit 用 chromeRect 裁剪 |
| `content` | **滚动** / 内容重绘 | 同上但去掉 paintChrome，submit 用 contentRect 裁剪 |

四段定义：

| 段 | 起止 | 含什么 |
|---|---|---|
| `build` | t0 → 命令列表建完 | `list.reset` + paintContent + paintChrome + syncAtlas |
| `submit` | → 命令列表交给渲染器 | `r.clear` + `submitList` / `submitListClipped` |
| `present` | → 上屏返回 | DXGI：`Present`；**GDI：`readback`（读回 1000×700 RGBA ≈ 2.8 MB）+ `blitRgba`（BitBlt）** |
| `total` | t0 → traceFrame | 必须能被前三段之和解释，差 >5% 就是有段没埋到 |

**实测（2026-12-22，本机 1 核 2 逻辑，GDI 上屏，页面为 40 KB / 80 段长页）**：

| 帧 | build | submit | present | total |
|---|---|---|---|---|
| full 空页首帧 | 11.38 | 0.11 | 8.77 | 20.42 |
| full 真页首帧（含 layout） | 35.31 | 0.19 | 8.65 | **44.59** |
| content 首次滚动（冷） | 5.48 | 0.24 | 13.63 | 19.83 |
| content 稳态滚动 | 2.0–3.4 | 0.21–0.24 | 4.8–6.0 | **7.8–10.1** |

**present 内部（GDI 路径）再拆一层**（`FUN_FRAME=1` 时另打一行 `[present] readback=… blit=… ms`）：

| 段 | 实测 | 占比 | 做什么 |
|---|---|---|---|
| `readback` | **4.96–5.29 ms** | **96%** | `CopyResource(rt→staging)` + `Map(READ)` 等 GPU 完成 + 逐行 memcpy 2.8 MB |
| `blit` | 0.10–0.20 ms | 4% | `BitBlt` 把 2.8 MB 搬到窗口 |

结论（2026-12-22 修正）：**瓶颈不是 BitBlt（快到可忽略），而是 GPU→CPU 回读。**

> 这里原来写的是「5 ms 是本机这条链路的物理底价，除非能建 swapchain 否则压不下去」——
> **这句是错的，已被 `[rb]` 三段拆解推翻**。回读不是一个整体，拆开之后 96% 里有一半是可省掉的，
> 见 4-D。凡是「到底价了」的结论，必须先拆到那段内部三段以上再下。

本机 D3D11 走硬件（`driver_type=1`，AMD HD 7480D），但 `CreateSwapChain` 建不起来，
只能离屏渲染再回读；真正决定这一段成本的是**读多少内存**和**等多久 GPU**，两件事要分开量。

判读要点（三条，少一条都会读错）：

1. **滚动是纯重绘、不重排**（`scrollBy` 只改 `scroll_y` 并 clamp）。所以 content 帧的 build 只有
   2–3 ms，而真页 full 首帧的 35 ms 主要花在 layout，不在绘制。拿 full 的数推滚动是错的。
2. **present 是滚动的主成本（4.8–6.0 ms，占 60%+）**，且它是纯 GDI 像素搬运。本机
   `CreateSwapChain` 返回 `0x887A0022`（`DXGI_ERROR_NOT_CURRENTLY_AVAILABLE`，远程会话典型），
   全程 GDI，没有 GPU 可借。要压这一段只能从「少搬像素」入手（脏区上屏/复用读回缓冲）。
3. **不要用空页数推真实页面。** 空页 shapes=14，真页一屏图元是它的几十倍，
   build 从 11 → 35 ms。报交互数必须用真页面，且必须确认页面真加载了
   （看 `[app] 抓取 … 解析 … ok=true`，`ok=false` 时形状数只有十几，那是错误页）。

### 4-D　`readback` 三段拆解 + 滚动快路（T23，2026-12-22）

`present` 里那个 4.96–5.29 ms 的 `readback` 不是一件事，是四件事串起来的：
`CopyResource`（GPU 内搬运）+ `Map`（等 GPU 队列跑完并映射）+ `memcpy`（CPU 逐行读 WC 内存）+ `BitBlt`。
`FUN_FRAME=1` 时再打 `[rb]` 行，实测（真页、GDI、1000×700）：

| 段 | 实测 | 判读 |
|---|---|---|
| `[rb] copy` | **0.00–0.01 ms** | `CopyResource` 根本不值钱，GPU 内搬运 |
| `[rb] map` | **2.4–3.3 ms** | 等 GPU 把这一帧画完 + 映射开销，**跟搬多少字节无关** |
| `[rb] memcpy` | **1.4–2.5 ms**（2.64 MB ≈ 1.2 GB/s） | CPU 读 `D3D11_USAGE_STAGING` 的 WC 内存，单通道 DDR3 就这个速度 |
| `blit` | 0.17–0.19 ms | 可忽略 |

**由此永久关闭三条路线**（都测过，别再翻）：

1. **脏矩形子拷贝 / `CopySubresourceRegion`**：`copy` 本来就是 0.01 ms，按矩形拷省下的是 0。
   当初那次"非整屏就崩"（`d3d11.dll`，`0xc0000005` @ `0x136530`）也不必再查根因，路线本身就是无效功。
2. **只在窗口 DC 上原地平移已有像素**（`BitBlt(dc→dc)`）：本机窗口 DC 自拷贝直接失败，
   `BitBlt` 返 0、`GetLastError=6`（`ERROR_INVALID_HANDLE`），实测三连全部为假。
   独立探针 `C:\Windows\TEMP\bitblt_self.ps1` 可复现，结论是**这条路在本会话不可用**。
3. **超采样/提高 blit 质量**：`blit` 只占 0.17 ms，怎么优化都是噪声。

**结论：能省的是 `memcpy`，不能省的是 `map`。** 所以滚动帧的做法不是"搬得更快"，而是**根本不搬**：

> **环形影子缓冲（shadow ring）**：CPU 侧常驻一块 `w×h` 的内容区像素缓冲，按环形行索引解释。
> 滚动 `dy`（`|dy| < 内容高`）时：
> 1. 只回读**新露出的那一条**（`|dy|` 行，滚一格 72 px 只有 288 KB，不是 2.64 MB）；
> 2. 把那条写进环形槽位（槽位一律按**改后的** `top` 算，写失败就不改 `top`，影子自洽）；
> 3. `top` 前进/后退 `dy`，然后按"可见第 0 行"的位置做 **1~2 次 `StretchDIBits`**（环形绕回时劈成两段）。
>
> 全过程零整块搬运。整块回读（`[present] rebuild`）只在影子失效时发生：首帧、导航、尺寸变化、
> 悬停/点击反馈/加载遮罩在变时。

### 4-E　滚动的三个「不变量」——把 O(视口) 降成 O(变化)（T23-b，2026-12-22）

滚动帧的成本可以完全写成三个量的函数，这就是这台机器上所有优化的出发点：

| 量 | 式子 | 本机数 |
|---|---|---|
| 变化面积 | `A = w · |dy|` | 1000×72 = 72 000 px |
| 视口面积 | `P = w · H` | 1000×660 = 660 000 px |
| 面积比（可省倍数上限） | `P / A = H / |dy|` | **9.2×** |

由此得到三条不变量，代码里逐条实现：

1. **像素只搬变化量**（环形影子缓冲）：`memcpy` 的字节数从 `4·P` 降到 `4·A`。
   —— 实测 2.2–2.5 ms → **0.18–0.38 ms**。
2. **绘制只画变化量**（`draw_clip` 收窄到条带）：建列表时把 litehtml 的裁剪交给条带，
   条带外的元素不产生任何图元。注意这条**依赖 litehtml 的 clip 语义**，
   所以 `draw_clip` 必须同时用于 `paintContent` 的底色填充和 `p.draw()`，两处不一致就会漏底。
   —— 实测 `build` 3.3–5.0 ms → **0.67–2.5 ms**（`submit` 同时降到 0.03–0.23 ms）。
3. **资源一帧只取一次**（`dcBegin/dcEnd` 包住两次 `StretchDIBits`）：
   本机窗口 DC 的 `GetDC/ReleaseDC` 是 ~0.5 ms 级往返，按块各取一次会把 0.2 ms 的 blit 拖成 1.1 ms。
   —— 实测 `blit` 1.1 ms → **0.14–0.28 ms**。

`FUN_FRAME=1` 下快路的标记（`rb` = 回读含 Map，`blit` = 1~2 次贴图）：

```
[present] strip dy=72 rows=72 rb=3.12 blit=0.27 total=3.39 ms
[present] rebuild total=5.17 ms
[frame] content build=1.09 submit=0.07 present=3.39 total=5.08 ms
```

**剩下的成本是常数项，不是面积项。** `rb` 里那 2–6 ms 基本全是 `Map` 等 GPU 画完 ——
它跟搬多少字节无关（`copy` 0.01 ms、`memcpy` 0.3 ms 都已经压到极限），
只跟"这一帧 GPU 要画多久 + 一次同步往返"有关。所以：

- 继续缩条带、继续改 memcpy 都是**零收益**（已经证明：面积项只剩 0.3 ms）。
- 想再降只有两条路：**把 GPU 摘出滚动路径**（CPU 合成条带，用现成字形图集 + 图片 LRU，上屏只 `BitBlt` 0.2 ms），
  或者**把同步移出关键路径**（`D3D11_QUERY` + `ASYNC_GETDATA_DONOTFLUSH` 轮询，未就绪就先返回、下一轮再贴）。
  两条都要动帧循环，不能靠调参拿到。

判读要点：

1. **`build` 和 `blit` 都已经是「面积比」给出的下限附近**（1.1 / 0.2 ms），别再往这两处加优化的力气。
2. **`rb` 的方差极大**（同一轮里 3.1 / 4.7 / 6.0 ms 都能出现），这是 UMA APU 上 CPU 和 GPU 抢内存带宽的特征。
   报数必须给区间和次数，报单点数字等于骗自己。
3. **任何"整帧重画"的帧都不许走条带提交**（否则 RT 上只有一条是新的，整块回读会贴脏），
   这条不变量写在 `AGENTS.md §9.18`。

---

### 4-F　把「滚动」从 GPU 路径里整个搬出去：RT 只当刻录机（T23-c，2026-12-22）

§4-E 那三条不变量把**面积项**压到了 0.4~0.6 ms 的量级，剩下的钱全花在 `Map` 这个**常数项**上
（条带 72 行仍是 2.5~5.4 ms，与搬多少字节无关）。§4-E 的面积比法则只能解释「搬多少」，
解释不了「等多久」。这一节解决常数项，办法不是把它变快，而是**让它在交互路径上彻底不出现**。

#### 4-F-1　模型：窗口像素的真值搬到 CPU，RT 降级成刻录机

旧模型（T23/T23-b）里窗口像素是「RT 的内容」，滚动要靠 `CopyResource + Map` 从 RT 抠出新的一行。
新模型把因果倒过来：

| 角色 | 旧 | 新 |
|---|---|---|
| 窗口像素真值 | D3D 的 RT | **CPU 侧 2H 行环形像素带**（`shadow`） |
| RT 的职责 | 既是渲染目标又是像素来源 | **只当刻录机**：刻完立刻读回带里，RT 里剩什么内容从不被信任 |
| 滚动一帧 | 提交条带 → CopyResource → Map → memcpy → blit | **1~2 次 blit，零 GPU** |

关键推论：既然 RT 的内容不被信任，「显示」与「RT 状态」就彻底解耦了 —— 刻录时可以把滚动偏移
临时挪到任意 `anchor`（`scroll_y` 只是绘制偏移，`scrollBy` 不重排），画完立刻还原，
页面状态一点没动；刻出来的那一屏直接进环形带，与窗口当前显示无关。

#### 4-F-2　环形带的三条不变量

设内容区 `H`、环形带 `SH = 2H`、已刻录内容行区间 `[lo, hi)`、窗口 `[v, v+H)`：

1. **覆盖**：`lo ≤ v` 且 `v + H ≤ hi` → 本帧零 GPU（只 blit）。
2. **不越界**：`hi − lo ≤ SH`。环满时允许「滑」——丢掉离窗口最远的一屏（`lo` 前移），
   新刻的一屏顶上去；读写槽位永不重叠。
3. **读回不跨环**：`bandRead` 写入的槽位起点 + `H ≤ SH`，所以一次 `readbackRectInto` 就能
   直接落进带里，**不需要临时数组、也不需要第二次 memcpy**。

有了第 2 条，长距离连续滚动不需要「整屏重刻」兜底：每滑一屏只刻一屏，
`lo` 与 `hi` 一起走，窗口永远在带内。

#### 4-F-3　实测（`FUN_FRAME=1`，真页 1000×700，`verify_ring.ps1` 9 下 + 9 上）

```
[frame] content band paint=3.46 rb=5.89 blit=0.11 total=9.46 ms    ← 刻录帧（1/9）
[frame] content band paint=7.86 rb=6.45 blit=0.33 total=14.64 ms   ← 刻录帧（1/9）
[frame] content band paint=0.00 rb=0.00 blit=0.00 total=0.19 ms    ← 纯贴图帧（7/9）
...
9 帧：sum=25.52  max=14.64  p50=0.21 ms
```

| 口径 | T22 基线 | T23-b（条带+单 DC） | T23-c（环形带） | **T23-d（事件驱动）** |
|---|---|---|---|---|
| 典型滚动帧 total | 9.9~12.1 ms | 5.1~9.9 ms | 0.12~0.26 ms（p50 0.21） | **0.19~0.25 ms** |
| 最差帧 | 12.1 ms | 9.96 ms | 14.64 ms（每 660 px 一次） | 14.67 ms（同上，属驱动波动） |
| 每 9 次滚轮的合计 | ~90 ms | ~63 ms | 25.5 ms | **25.5 ms** |
| **事件→像素**（用户真正感知的） | 未量（轮询理论平均白等 4 ms） | 未量 | 未量 | **0.25~0.26 ms** |

典型帧 9.9 → 0.21 ms 是 **47×**；合计 90 → 25.5 ms 是 **3.5×**；
「事件→像素」从轮询的理论平均 4 ms 掉到 0.25 ms，是**体验上的 16×** —— 这一格才是手感（§4-G）。
差别在哪要说清楚：**绝大多数帧已经零成本，成本被挤到每 660 px 一次的刻录帧里**，
那一帧的 14.64 ms 仍在 16.7 ms 的一帧预算内，所以不掉帧。

#### 4-F-4　这一轮关掉的两条路（都实测过，别再翻）

1. **`Map` + `D3D11_MAP_FLAG_DO_NOT_WAIT` 异步回读**：本机返回 `hr=0x80070057`
   （`E_INVALIDARG`），不是 `DXGI_ERROR_WAS_STILL_DRAWING`。同一套参数去掉这个标志就正常阻塞读回，
   所以是这台机器的 AMD 老驱动不接受该标志，不是我们的用法错。
   （过程中还顺手核实了 `ID3D11DeviceContext` 的槽位：`Map=14 / CopyResource=47 /
   ClearRenderTargetView=50 / ClearState=109 / Flush=110`，与 `d3d11.h` 逐一核对过。）
2. **空闲时预刻下一屏**（把刻录挪到 `sleep` 前）：实测反而更差 —— 15 ms 的后台刻录塞进消息循环，
   出现过一个 `rb=28.08 total=31.91` 的异常帧。**回退，不留半死代码。**

#### 4-F-5　代价（不藏着）

* 环形带从 `H` 行涨到 `2H` 行：1000×660 视口下 2.64 MB → **5.28 MB**。
  换来的是滚动路径上不再有 GPU 同步，也不再有每帧 2.6 MB 的临时回读缓冲。
* `draw_clip`（§4-E 第 2 条）在滚动路径上**不再被设置**：滚动已经不提交图元了，
  条带绘制没有立足之地。字段与 `paintContent` 里的支持保留，留给未来「局部重绘」用。

### 4-G　把「等醒」删掉：轮询 → 阻塞等待（T23-d，2026-12-22）

§4-F 之后一帧滚动只剩 0.19 ms，但**用户感知的延迟不是帧耗时**。原来主循环是
「非阻塞取消息 + 没事 `sleepMs(8)`」：消息到达时刻在休眠窗口里均匀分布，
按 M/D/1 的轮询等待，每次交互平均白等

$$\mathbb{E}[w]=\frac{\tau}{2}=\frac{8}{2}=4\ \text{ms},\quad \max=8\ \text{ms}$$

而真正干活只要 0.19 ms —— **延迟的 95% 在「等醒」，不在算**。这一段把 `sleepMs` 换成
`MsgWaitForMultipleObjectsEx(0, null, timeout, QS_ALLINPUT, 0)`（新 API：`Window.waitMsg`）：

* 空闲时 `INFINITE` 阻塞，事件一来立刻醒；
* 不消费消息，醒来仍归 `pump()` 处理，`WM_QUIT` 语义不变；
* 异步完成走的是 `PostMessageW`（`WM_APP_LOADED` / `WM_APP_FAILED`），同样会唤醒，不会死等；
* 抓图 hold 循环用 `waitMsg(4)`（保留截止时间轮转，但同样事件驱动）。

#### 实测：`[lat] wheel→pixel`

埋点从**滚轮消息进队**开始（`.wheel` 分支打 `g_msg_ns`），到**这一帧贴完**结束。
这个数才是用户感知的那个数，`total` 不是。

```
[frame] content band paint=0.00 rb=0.00 blit=0.00 total=0.25 ms
[lat] wheel->pixel=0.26 ms
[frame] content band paint=0.00 rb=0.00 blit=0.00 total=0.24 ms
[lat] wheel->pixel=0.25 ms
```

| 口径 | 轮询（`sleepMs(8)`） | **事件驱动** |
|---|---|---|
| 纯滚动帧 事件→像素 | 平均 4 ms / 最坏 8 ms（+0.19 干活） | **0.25–0.26 ms** |
| 空闲 CPU | 每 8 ms 醒一次 | **0**（阻塞在内核） |

刻录帧（1/9）的 `wheel→pixel` 是 9.78 / 19.43 ms，与它的 `total` 一致 —— 说明等待确实归零，
剩下的全是真活。

### 4-H　刻录帧的构成：没有 layout，全在图元发射（T23-e，2026-12-22）

§4-G 之后还挂着最后一个大数：每 660 px 一次的**刻录帧 10.8–11.5 ms**。它内部一直是黑盒，
`[frame] content band paint=7.86` 只有一个总数。**总数不能用来推结构**，于是这一段把 paint 再劈成两半：

开关：`FUN_PAINT_SPLIT=1`，每次文档绘制打一行：

```
[paint] doc=4.34 cb=text 3.08|fill 0.00|bord 0.00|img 0.00|oth 0.00 lh=1.27 shapes=1518 runs=577 glyphs=1518 per=2.86us
```

* `doc`：`page.draw` 里 `fun_doc_draw` 的墙钟；
* `cb.*`：宿主回调（`draw_text`/`draw_solid_fill`/`draw_borders`/`draw_image`/其它）各自累计，**非重入**（回调内部再调 `pushClip` 之类不重复计）；
* `lh`：`doc - Σcb` = litehtml 走渲染树 + 位置/裁剪判断 + 未计时的零碎回调；
* `shapes`/`runs`/`glyphs`：本帧落进 DrawList 的图元数 / 文字 run 数 / 字形数。

#### 结论一：刻录帧里 **layout 是 0**

不是"测出来很小"，是**结构上不可能有**：`document::draw`（`third_party/litehtml/src/document.cpp:936`）全程
不调 `ensure_layout()` / `render_if_needed()`，只做 `m_root->draw` + `draw_stacking_context` + `draw_scrollbars`。
排版只发生在 `fun_doc_render` → `document::render`，而 `scrollBy` 只改 `scroll_y`、不碰文档。
所以「样式/布局 memo」（T10-C）**对滚动帧的收益严格为 0** —— 这条把之前"二选一"里的一支直接划掉。

实测旁证：`lh` 只有 **0.9–2.3 ms**，且形状数与字形数逐帧一致（下同），没有重排该有的那种量级跳变。

#### 结论二：钱花在「把整屏图元重新发一遍」

刻录帧必须画满一屏（`tryBand` 要在 anchor 处刻一整屏进环带），所以它发的是
**1446–1518 个字形 / 555–577 个 run**，而不是"新露出的那 72 行"该有的约 165 个。
这就是它比纯贴图帧（0.19 ms）贵 20–30 倍的全部原因 —— **不是算得慢，是发得多**。

| 帧 | doc | text | lh（遍历） | shapes | runs | glyphs |
|---|---|---|---|---|---|---|
| 冷首帧（3 次） | 22.92 / 27.83 / 32.02 | **22.00 / 26.48 / 30.54** | 0.91 / 1.35 / 1.48 | 1250 | 473 | 1250 |
| 刻录帧（锚点 A，3 次） | 1.65 / 2.65 / 3.28 | 0.39 / 0.82 / 0.97 | 1.26 / 1.83 / 2.31 | 1446 | 555 | 1468 |
| 刻录帧（锚点 B，4 次） | 4.24 / 4.34 / 6.10 / 6.53 | 2.98 / 3.08 / 4.17 / 4.54 | 1.26–2.00 | 1518 | 577 | 1518 |

#### 结论三：**单帧数字不可信，抖动 4 倍**

同一份代码、同一页、同一个锚点，刻录帧 `doc` 落在 **1.65–6.53 ms**，`text` 落在 **0.39–4.54 ms**；
而形状数几乎不变（1446 vs 1518）。这台机器是 **1 核 2 逻辑**，任何后台动静都会直接进这一格。
`[frame] paint=2.50 / 3.46 / 4.64 / 4.98 / 5.10 / 7.86 / 8.13` 也是同一批锚点的散点。
**纪律：报刻录帧必须给区间 + 次数，不许拿单帧当口径**（§9.21）。`lh` 反而是这一段里最稳的（1.2–2.3 ms）。

#### 结论四：真正的首帧成本是**字形光栅化**，不是遍历

冷首帧 22.9–32.0 ms 里 **95%（22.0–30.5 ms）** 是 `draw_text`，遍历只占 1 ms 出头。
热态同一批字形是 **0.27–2.9 μs/字形**。

> **这一段原来的解释（"这 20 多毫秒买的是字形光栅化"）是错的，已被 §4-I 推翻并修正。**
> 真正的大头是**每个 run 都触发一次 1 MB 的整页图集重传**：一帧 473–577 个 run，字形又是陆续加进来的，
> 于是整页被反复重传几十次。光栅化只占其中一小块（本页 distinct 字形约 40 个）。
> 教训：看到"单位成本 × 次数"这种事实，要再问一次"次数是不是被循环结构放大了"。

#### 这一段的判读纪律

1. 本页是**纯文字页**（80 个 `<p>`，零 `background`、零图片）：`fill/bord/img` 三列恒 0.00 不是埋点坏了，
   是这页真的没有。**别拿这 6 ms 代表有背景/边框/图片的真站**。
2. `doc` 只覆盖 `fun_doc_draw`，不含 `list.reset`、底色填充、chrome、`frames.draw`、`syncAtlas`——
   所以它 ≤ `[frame] paint`，差额是那几项。
3. 红线：**"发得更少" 比 "发得更快" 值钱**。刻录帧 1518 个字形里，滚动真正需要的只有 72 行那一条。

### 4-I　把图集上传从 O(整页) 降到 O(改动行)（T23-f，2026-12-22）

§4-H 把首帧的钱定位到 `draw_text`（22.0–30.5 ms / 1250 字形）。顺着这条线读完 `src/gfx/text.zig`
就看见机制了 —— **不是算得慢，是同一块内存被反复搬了几十遍**：

```
Atlas.flush:  if (dirty) UpdateSubresource(..., pixels, size, 0)   # 整页 1024×1024 R8 = 1 MB
appendRun:    ... 逐字画完 -> self.atlas.flush(ctx)                # 每个 run 调一次
```

图集是 **1024×1024 R8 = 1 MB**；首帧字形是**陆续**加进图集的，于是"下一个 run 的 flush"就会把**整页**
重传一次。一帧 473–577 个 run，实际触发几十次整页上传 —— 几十 MB 搬一遍，22 ms 就这么没了。
热帧字形全命中、`dirty` 不置位，所以只有 0.27–2.9 μs/字形。

#### 为什么原来那条路是错的（计量单位错了）

上传的正确计量单位是**改动面积**，不是**缓存大小**：

$$T_{\text{upload}} = \sum_{i} S_{\text{dirty},i} \quad\text{而不是}\quad n_{\text{flush}} \times S_{\text{atlas}}$$

原实现把 `S_atlas`（1 MB）当成了每次的上传量，而单次真实改动通常只有**几十行**（一个字形的货架高度），
两者差三到四个数量级。这和 T6 脏矩形、T23 滚动条带是同一条原理在不同对象上的同一句话：
**只搬变了的那部分。**

#### 改法（零拷贝，不用重排）

`Atlas` 记一条**脏行带** `[dirty_y0, dirty_y1)`；`flush` 用 `D3D11_BOX` 只传这几行。
关键点：**宽度恒为整行**，所以源行距仍是 `size`，可以直接从 `pixels` 按行偏移取指针，
不需要把脏区重排进临时缓冲 —— 一次 `UpdateSubresource` 就完，分配与拷贝都是 0。

```zig
var box = D3D11Box{ .left = 0, .top = y0, .front = 0, .right = self.size, .bottom = y1, .back = 1 };
const src = self.pixels.ptr + y0 * self.size;
ctx.vtbl.UpdateSubresource(ctx, tex, 0, &box, src, self.size, 0);
```

#### 实测（同一页、同一探针、各 4 次）

| 口径 | 改前 | 改后 | 倍数 |
|---|---|---|---|
| 冷绘制 `doc` | 22.92 / 27.83 / 27.54 / 32.02（中位 27.7） | **9.47 / 11.32 / 11.21 / 11.82（中位 10.8）** | **2.6×** |
| 其中 `text` | 22.00 / 26.48 / 26.30 / 30.54（中位 26.4） | **8.50 / 10.10 / 10.03 / 10.62（中位 10.1）** | **2.6×** |
| `full` 首帧 `total` | 44.59（§4-C，同页） | **17.77 / 20.30 / 21.64 / 22.79（中位 ~21.3）** | **2.1×** |
| 热态刻录帧 `doc` | 1.65–6.53 | 1.50–3.93 | 噪声内 |

#### 剩下那 10 ms 是什么（没动，因为它是画质旋钮）

`rasterize()` 是 **4× 超采样 + 4×4 box 平均**（`GGO_GRAY8_BITMAP` 在 4 倍尺寸取轮廓，再降采样），
像素工作量 `O(16 × 面积)`。本页 distinct 字形约 40 个、大小两档，约 8–10 ms 就是这笔钱。
把它降到 2× 超采样大约能再省一半，但**字形笔画的灰度分布会变** —— 这是看得见的变化，
必须做 A/B 而不是偷偷改。**所以这一轮到此为止，剩下的不是"优化"，是"取舍"。**

#### 验收

* 像素等价：`verify_ring.ps1` → `diffpx=0 maxdiff=0 totalpx=700000`（滚动帧与真值逐像素相同）；
* 字形自证：`zig build t2` → **11/11 命中**（墨迹、起点、密度、空格 advance 全过）。

### 4-J　T24-0 基线（2026-12-22，`-Dfast` / ReleaseFast，commit `2aebce0`）

采集纪律（这一节每个数都必须带下面这行，缺行即无效）：

```
[env] fun=N(自身) zig=0 wsearch=Stopped idle=x/y/z%
```

* `zig=0`：机器只有 2 个逻辑核，任何别的 `zig` 编译在跑都会把 wall time 拖脏；
* `idle` 是 `\Processor(_Total)\% Processor Time` 的 3 次 1 s 采样（**这是占用率，不是空闲率**）；
* 采样前的机器级前置：WSearch 必须是 `Stopped/Disabled`（`E:\` 曾因 `.zig-cache` 8010 个文件被索引器
  追着扫，吃 15.4%），不许恢复。

#### 4-J-1　自持脏循环修复后的静置基线（三场景各 6 s）

```
[env] fun=1(自身) zig=0 wsearch=Stopped idle=1.6/0.0/1.2%
```

| 场景 | cpu% | 窗口内 `[frame]` 帧数 | `[perf] 脚本` | ttfp 首帧 |
|---|---|---|---|---|
| `about:blank`（不加载页） | **0.00** | **0** | —（无页面） | — |
| `tiny.html`（两行字） | **0.00** | **0** | 段数=0/0跳0 超时=false | 47 ms（net 17 / js 0） |
| `longscroll.html`（40 KB Latin） | **0.00** | **0** | 段数=0/0跳0 超时=false，滚高 13812 | 125 ms（net 19） |

修复前同一台机器：`tiny` 6.5% / 1602 帧（230 fps）、`longscroll` 9.1% / 3179 帧（265 fps），
且**一条 `[perf] 脚本` 都没有**。判据与识别法见 §4-K。

#### 4-J-2　解析四段与伸缩曲线（`zig build parse-split -Dfast`，reps=7 取中位）

探针页 `t24_zh_{q,h,f}.html` = 同一篇中文长文的 1/4、1/2、全长（8411 / 16501 / 32642 字节，
字节比 1 : 1.96 : 3.88）。A = 纯 gumbo，B = `fun_doc_create`（createFromString），C = 首次 `fun_doc_render`。

| 文件 | 字节 | A gumbo | B 建树 | C 首排 | 三项和 |
|---|---|---|---|---|---|
| q | 8411 | 0.36 | 13.20 | 6.65 | 20.20 |
| h | 16501 | 0.65 | 24.22 | 12.08 | 36.95 |
| f | 32642 | 1.40 | 48.47 | 24.39 | 74.26 |

折成每字节：A 恒 42.8 / 39.4 / 42.9 ns/B，B 恒 1.57 / 1.47 / 1.48 μs/B，C 恒 0.79 / 0.73 / 0.75 μs/B。

**结论：三段全部线性（比值 1 : 1.83 : 3.68），没有平方项。** gumbo 32 KB 只要 1.4 ms，
"解析慢" 不成立。另有一条固定成本：空文档 `createFromString` 就是 **6.04 ms**（`-- 合成夹具 --` 的 `empty`）。

#### 4-J-3　真凶：量宽度把字形光栅化了（`[host] measure`）

同样的三份 HTML 走 app 路径（GDI 上屏），`fun_doc_create` 的量级完全不同：

| 页 | bytes | measure 次数 | measure 耗时 | ns/B | `fun_doc_create` |
|---|---|---|---|---|---|
| `t24_zh_q` | 8000 量到 | 2688 | **395.8 ms** | 49479 | 412 ms |
| `t24_zh_f` | 31799 | 10673 | **1530.5 ms** | 48131 | 1589 ms |
| `longscroll`（Latin） | 39137 | 12888 | 11.2 ms | **287** | 73.5 ms |

```
[env] fun=0/1 zig=0 wsearch=Stopped idle=9.3/10.3/23.5%（采样时整机不空，绝对毫秒是上界）
```

中文 **48–52 μs/字节（≈150 μs/汉字）**，Latin **287 ns/字节**，差 **168 倍**；而 `fun_doc_create`
里 96% 就是这一段。q 与 f 两次独立采样每字节耗时一致（49479 vs 48131）→ 是**常数**问题，不是规模问题。

链条（每一环都有数，不是猜）：

```
text.zig:496  measure           快路径要求 glyphIndices 全命中；Segoe UI 没有汉字 -> 全 miss
text.zig:527  慢路径循环         const c = self.cellFor(cp)   # 只为了拿 c.adv 一个宽度
text.zig:456  cellFor           miss -> self.rasterize(fb.dc, cp)（沿回退链）
text.zig:365  rasterize         GetGlyphOutlineW(GGO_GRAY8_BITMAP) x4 超采样 -> 4x4 box -> atlas.addGray 上传
```

**排版为了知道一个字多宽，跑了一遍完整的字形光栅化 + 纹理上传。** 立 T24-E 修，验收见工单。

旁证：`[atlas]` 在 zh_f 是 hit=6641 miss=4716 —— miss 里很大一部分是 measure 阶段提前烧掉的；
`[paint] doc` 只有 3.5 ms，说明 "画" 本身从来不是问题。

#### 4-J-4　T24-E 之后（度量不再复用光栅化）

改法：`measure` 慢路径不再调 `cellFor`，宽度只走 DWrite `glyphMetrics`（设计单位 × scale），
回退链走 `extentAdv`（`GetTextExtentPoint32W`），另加一份 `cp -> 宽度` 度量缓存 `advs`；
`cellFor` 入口加 `FUN_ASSERT_MEASURE=1` 断言（measure 期内被调用直接 panic）。

```
[env] fun=1(自身) zig=0 wsearch=Stopped idle=8.1/11.2/15.9%（不空，绝对值是上界）
```

| 口径 | 改前 | 改后 | 判据 |
|---|---|---|---|
| `zh_f` measure | 48131 ns/B | **2759 / 4703 ns/B**（两次采样） | ≤5 μs/B ✅ |
| `zh_long`(36170 B) measure | — | **2246 ns/B** | ✅ |
| Latin `longscroll` measure | 287 ns/B | 323 ns/B | 不回退 ✅ |
| `zh_f` `fun_doc_create` | 1589 ms | **141 / 212 ms** | ≤80 ms ❌ |
| `zh_long` ttfp | 2156 ms | **359 ms** | ≤150 ms ❌ |
| Latin `longscroll` create / ttfp | 73.5 / 125 ms | 73.1 / 125 ms | 不回退 ✅ |
| `[atlas]` zh_f miss | 4716 | **554** | 旁证：measure 不再提前烧图集 |
| 像素 | — | `verify_ring` **diffpx=0 maxdiff=0 totalpx=700000** | ✅ 排版宽度逐像素一致 |
| 字形自证 | — | `zig build t2` **11/11** | ✅ |

**没达标的两项，原因已量出来，不是猜**（zh_f 一次带 `[paint]` 的采样）：

```
net 104 ms + create 212 ms（measure 149.5 / 建树 ~50）+ layout 23 ms + paint 135.3 ms  ≈ ttfp 469 ms
```

* `create` 还剩 ~50 ms 建树（与探针 B 段的 48 ms 一致）+ measure 首查 33 μs/字（DWrite 问缺字很慢，
  2688 个 distinct 汉字各付一次）；
* `ttfp` 的第二大头是 **paint 的冷光栅 135 ms**（2688 个汉字首次 `GetGlyphOutlineW` ×4 超采样）。
  这一项以前被 measure 掩盖着（measure 提前把字形画进图集，`[paint] doc` 只有 3.5 ms，
  miss 4716）；现在账变干净了，它才露出来。**这正是 T24-A（A1 视口优先 / A3 磁盘字形缓存）要吃的部分。**


#### 4-J-5　A1（视口优先光栅）判据实测：ratio=100%，**不做**

A1 的前提是「首屏可见字形只占少数」。实测推翻了它：

```
[env] fun=0 zig=0 wsearch=Stopped idle=2.7/3.7/1.8%
[raster] glyphs_total=749 visible=749 offscreen=0 ratio=100.0%
[paint] doc=131.54 shapes=749 glyphs=749     ← zh_f（32642 B，80 段中文）
[atlas] hit=218 miss=535
```

`zh_f` 全文 7687 个汉字，paint 只碰 **749** 个 —— **litehtml 本来就按 clip 只画可见行**，
屏幕外那一格从来没被画过。所以"视口裁剪"能省的是 0，裁剪代码已撤回（不留在树里当死代码）。

真正的账：**535 次冷光栅 = 131.5 ms → 245 μs/字形**。下一个靶子是「降单字光栅成本」
（不是裁视口）。可选方向：DWrite `GetGlyphRunOutline` 一次取整行轮廓、或按字号分级超采样
（后者改画质，属 A/B 议题，需另立）。

#### 4-J-6　`[phase2]` 已挪到真实入口（原来 8 个点位全是 0）

原来埋在 `append_children_from_string`（JS 改 DOM 那条路）——这页根本不走，所以永远是 0。
真入口是 `document::createFromString` 内部直接调的 `gumbo_parse_with_options`：

```
[phase2] gumbo=1.9 create=135.7 ms elems=88
```

* `gumbo` = `gumbo_parse_with_options` 累计（document.cpp，两处调用点各包一层）；
* `create` = `createFromString` 全程（adapter 的 `fun_doc_create` 里量，适配层自己的 now()）；
* `elems` = `create_element` 回调次数。

结论：gumbo 只占 1.9 ms（1.4%），create 的 135.7 ms = gumbo 1.9 + measure 84.9 + 建树 ~49。
"解析慢" 这句话到这里可以彻底退役了。


### 4-K　自持脏循环的识别法（2026-12-22，插队修）

**症状**：页面加载完、画没变，CPU 却常年 6.5–20%，`[frame]` 里 99.8% 是 `chrome`，
每帧 `build=0.05 submit=0.04 present=2.5–8 ms` —— 在没变的外壳上转圈。

**三条判据**（缺一条就不算确诊）：

1. **帧率异常**：静置窗口 fps ≫ 60，且 `[frame] chrome` 占比 > 99%；
2. **该干的事没干**：日志里本该出现的那行（本例 `[perf] 脚本`）**一次都没有** ——
   说明"待办分支"从来没被执行过，而不是"执行了但很快"；
3. **因果闭环**：存在一条 `待办 -> 某状态位 -> 每轮无条件置脏 -> 重绘分支抢先 -> 待办仍没做`
   的环（本例：`scripts_done=false` → `script_pending` → `tickProgress` 每轮 `chrome_dirty`
   → 主循环 else-if 链里 chrome 排在 script_pending 之前 → `loadFinished` 永不执行 → `loading` 恒 true）。

**两条纪律（已进 AGENTS.md）**：

* **任何"待办"都不许排在"重绘"后面**：主循环先结待办、再按脏画；待办要么前置成独立 `if`，
  要么抽成 `frameStep()` 与出图循环共用，不许做成 else-if 链尾。
* **置脏必须带"值真的变了"**：`tickProgress` 里 `@min(0.9, …)` 饱和后每轮仍置 `chrome_dirty`，
  这就是自持的燃料。置脏前先比旧值。

兜底：即使 dirty，也过一道帧闸（距上一帧不足 8 ms 就等），防未来任何一种自持循环 ——
但**帧闸只是兜底，不是修法**；环没断，帧闸会把"白烧 CPU"变成"白等 8 ms"。


## 5　与 Chrome 的指标映射

| 我们 | Chrome（CDP / tracing） | 能不能直接比 |
|---|---|---|
| `parse` | `PerformanceTiming` 的 `ParseHTML` / `ParseHTMLDuration` | 能，口径接近 |
| `layout` | `RecalcStyleDuration` + `LayoutDuration` | **半比**：我们这一段样式和布局没拆开，Chrome 拆两段，只能比两者之和 |
| `script` | `ScriptDuration` | **半比**：我们含运行时 boot（约 25 ms 固定成本），且没有 V8 JIT；拿它和 JIT 后的 V8 比会严重低估对方 |
| `draw` + `raster` | `Paint`（tracing）/ `LayerTreeHostImpl` 提交 | 只能比趋势，不能比绝对值 |
| — | `FCP` / `LCP` / `DCL` | **不比**。那些是含网络、含图片解码、含渲染管线的端到端指标；我们的图片和网络还没接（T5 的 WIC 能力尚未接进 litehtml 的 `image_id`，`<script src>` 全跳过） |

结论：**现阶段比引擎阶段，不比端到端体验指标。**

---

## 6　对比协议（跟 Chrome / Edge 同口径的前提）

1. **同机同电**：同一台机器、同一个电源方案（高性能），间隔不超过一天；跨机对比要标机器指纹。
2. **同一份 HTML**：本地内联，禁用网络（`<script src>`、`<link>`、图片一律不加载，否则两边加载的东西不一样）。
3. **同一构建档**：我们 `-Dfast`（ReleaseFast），Chrome / Edge 用官方稳定版二进制。
4. **轮数与统计**：≥20 轮取 **中位数**，同时看 **p95**；分数不用 avg（尾部延迟才是用户能感知到的）。
5. **视口固定** 960×600，滚动位置 0；散热条件、后台进程尽量一致。
6. **记录三元组**：`commit`（JSON 里自动带）+ `mode` + `driver_type`，缺一样这份数据就不进对比表。

---

> **基线时效（2026-12-22 补）**：§7 的时间基线取自 commit `3474ac2`（2026-12-20）。之后 Q20–Q24 五批只改 DOM 桥（`src/js/bridge.zig`），parse / layout / draw 三段不受影响，`script` 段（每次开页新建运行时）没有复测。要把这份表当现值，先重跑 `-Dfast -Dbench-runs=20`。

## 7　基线（2026-12-20，ReleaseFast，960×600，20 轮，commit `3474ac2`）

合成夹具（`test/bench.zig` 的 `Workload`，按字节目标撑出来的块状页面），单位 ms，**中位数**：

| 页面 | 字节 | 页高 px | canvas | parse | layout | script | draw | raster | 合计 |
|---|---|---|---|---|---|---|---|---|---|
| s | 2,948 | 690 | 0.007 | 12.4 | 0.9 | 21.8 | 1.3 | 0.05 | **36.5** |
| m | 11,524 | 2,726 | 0.006 | 31.4 | 6.8 | 42.0 | 1.4 | 0.04 | **81.5** |
| l | 42,089 | 10,019 | 0.006 | 111.2 | 26.9 | 120.8 | 2.1 | 0.04 | **261.1** |
| script | 4,438 | 1,034 | 0.007 | 12.8 | 1.9 | 28.4 | 1.3 | 0.04 | **44.4** |

p95（同轮）：`s` parse 21.4 / script 35.6；`m` parse 40.3 / script 54.0；`l` parse 141.2 / script 146.8；`script` parse 15.0 / script 36.6。`layout` 的 p95 在 `l` 上是 27.7，`draw` 全程 < 6 ms。

冷启动（第 1 轮）波动很大：同一份代码两轮分别测出 `s` 合计 133 ms 和 201 ms，`l` 稳定在 262 ms 左右——首轮的钱主要花在字体图集与首帧纹理上传（`draw` 段从 64.6 ms 掉到 1.3 ms 就是证据）。**冷启动数字只当量级参考，不进对比表。**

**这台机器噪声不小**：同一份代码连跑，`s` 合计在 36.5–51.0 ms 之间跳，`l` 的 `parse` 在 83–118 ms 之间跳。所以对外只报「≥20 轮中位数 + p95」，单次数字不下结论；跨版本对比要同一天、交替跑。

### 7-B　2026-12-22 快档复测（`-Dfast`，10 轮，commit `8ee278a`）

> **口径提醒**：`runs=10 < 20`，按 §9 的规矩**不进对比表**。本节只用于两件事：
> （a）确认 ReleaseFast 档能把这套 bench 跑完；（b）看**段间比例**，而不是绝对值。
>
> **⚠ 2026-12-22 晚追加：本节的 parse 数字全部被网络污染。** 当时 bench 没有离线开关，
> 外部样式表是真发出去的（必应页 6 个跨域表 ≈ 840 ms 全记进 parse）。
> 本节的 parse 绝对值**不要再引用**；重测请用 `-Dbench-offline=true`，
> 见 `docs/PERF-网络混入parse-2026-12-22.md`。

| 页面 | 字节 | canvas | parse | layout | script | draw | raster | 合计 |
|---|---|---|---|---|---|---|---|---|
| s | 2,948 | 0.003 | 11.9 | 1.2 | 42.0 | 0.9 | 0.07 | **56.1** |
| m | 11,524 | 0.003 | 30.7 | 6.2 | 62.5 | 1.1 | 0.11 | **100.6** |
| l | 42,089 | 0.003 | 87.8 | 18.6 | 112.1 | 1.4 | 0.12 | **220.0** |
| script | 4,438 | 0.005 | 10.8 | 1.5 | 36.1 | 0.8 | 0.04 | **49.2** |
| **file（必应搜索页）** | **104,587** | 0.003 | **789.5** | **5.3** | **48.6** | 0.6 | 0.04 | **844.1** |

三条只在这一节成立的结论：

1. **必应那种页面在快档下仍然要 844 ms，其中 789.5 ms 是 `parse`（94%）**。
   「慢」不是 debug 档的假象。
2. **同一份代码，各段的「编译优化收益」差了整整一个数量级**（对照同日 debug 档）：

   | 段 | debug（必应页） | fast（必应页） | 提速 |
   |---|---|---|---|
   | layout | 78.9 | 5.3 | **15×** |
   | script | 447.2 | 48.6 | **9×** |
   | **parse** | **1392.5** | **789.5** | **1.76×** |

   这说明 `parse` 剩下的成本**不随指令数下降**——它买的是内存分配 / 系统调用 / 回调次数，
   不是算术。想再往下压，只能减少「分配次数」和「回调次数」，改优化档位没用。
3. **bench 在 ReleaseFast 下跑完 5 页 × 10 轮零崩溃**。T18 的 0xC0000005 只出现在
   **桌面窗口**路径（脚本跑完的第二次 `fun_doc_render`），所以它不是一个「O3 把 litehtml 编坏了」
   的问题，嫌疑范围缩到桌面特有的部分：swapchain / 窗口消息回调 / `main.zig` 的 `script_pending` 分支。

### 三个从基线里直接看出来的待查项

1. **`parse` 是最大头**：`l` 42 KB 要 111 ms，约 **2.6 ms/KB**（≈0.06 ms/节点）；Chrome 解析同等 HTML 是毫秒级。
   **2026-12-22 已定性，但结论改过一次**：必应页 104 KB 的 2.8 秒里 gumbo 7 ms、建 DOM 24 ms、
   图片 56 ms，剩下的大头记在 `el_link::parse_attributes`（94 个 `<link>` 逐个回调 `import_css`）。
   第一版结论说是「每次新建并清零 512 KB 缓冲」（T19-A，实测 2277 → 745 ms）；
   **当晚进一步实测推翻了它**：`import_css` 本体 **0.85 μs/次**（94 次共 80 μs），
   真正的时间是其中 **6 个跨域绝对值 URL 被 bench 真发 HTTP**，每次 114–177 ms，
   两轮合计 1677 ms，**占 parse 86% 以上**。所以：parse 慢不是解析慢，是串行等网络。
   详见 `docs/PERF-网络混入parse-2026-12-22.md`。
   附带发现一个正确性缺陷：`Caps.max_sheets = 8` 会让真机上 94 张表只抓 8 张。
2. **`script` 随页面规模涨**：`s` 21.8 → `l` 120.8 ms，而这三种夹具里**根本没有 `<script>`**。除固定 boot（约 20–25 ms）外，`Script.init` / `runInline` 还按节点数在花钱，值得单独查。
3. **`draw` 的指令数恒为 93**：不是 bug，是 §4 说的视口裁剪；但意味着「长页面绘制成本」这台仪器量不到，要量得另开「滚到某位置画一帧」的用例（T6 的增量路径已在测）。
## 8　仪表自证（不许凭感觉相信数字）

- JSON 里每个页面除 `min/median/p95` 外还落 **`raw_ms`**（逐轮原始样本），可以拿 Excel / PowerShell 独立复算中位数——2026-12-20 已复算 4 页 × 6 段 **24 格全部一致**。
- 代码里断言 `min ≤ median ≤ p95`（Debug 构建下不成立就 panic），防止统计写错还静默出数。
- 每页跑完做一次 `readback` 同步，避免上一页的 GPU 命令堆到下一页。

---

## 9　历史数据怎么记

每次接入新能力（图片、网络、真定时器）各跑一次 `-Dfast -Dbench-runs=20`
（2026-12-22 已记一条：`-Dfast -Dbench-runs=10`，commit `8ee278a`，见 §7-B；因不足 20 轮**只入档不进对比表**），把「日期 / commit / mode / 各段中位数」追加到本文档的基线表下方，**只追加不覆盖**，方便看趋势。真实站点与 Chrome 的同口径对比，等网络与图片接通后再做（协议见 §6）。

**记账硬规矩（2026-12-22 立）**：一条 parse 数据入表前必须写清三件事——① 是否 `-Dbench-offline`；
② `runs` 轮数；③ 页面有没有跨域资源。缺任何一条，这条数据就只能当「参考」，不能进对比表。
理由：同一天同一个页面，联网跑 600–870 ms、纯解析跑几十毫秒，差 20 倍，全是网络。

**注意 `zig-out/bench.json` 是"最后一次运行"覆盖写的**：它可能来自 debug 档或只跑 3 轮的临时验证（文件里有 `mode` 与 `runs` 字段会写明）。拿它当基线前先看这两个字段；`mode` 不是 `fast` 或 `runs` 不足 20 的数据，一律不进对比表。真正的基线以本文 §7 的表为准。

**从现在起，所有实测数字统一记到 `docs/PERF-实测台账.md`（2026-12-22 立）**：一条一节，
四要素齐全（时间 / 提交或二进制 mtime+bytes / 机器状态 / 原文），新的在上。施工单里只写"结论 + 台账 §N"，
不再把数字散在 30 份文档里。**两份文档冲突时，以台账里的原文为准。**


---

## §4-J-7 字形光栅账：540 次全是 distinct，缓存策略零收益（2026-12-22 15:5x）

### 为什么先出这个分母
首屏 paint 剩 `131.5–159.5 ms`（535–540 次冷光栅，约 245 μs/字形）是 T24-E 之后最大的一块。
动手前必须知道这 540 次里有多少是"同一个字被重复光栅"。判据（0 号定）：
`repeat + full > 20%` → 先修缓存策略；`全是 distinct` → 才轮到降单字成本（整行取轮廓 / 分级超采样）。

### 仪表（替换掉恒等式那行）
`[raster] glyphs_total=N visible=N offscreen=0 ratio=100.0%` 的 total 与 visible 传的是同一个变量、
offscreen 与 ratio 是字面量 —— 永远输出 100% 的仪表与全 0 的仪表是同一种死法，**已整行删除**
（选项 A：结论只留在本文件 §4-J-5）。

新仪表 `[glyph]`（`src/gfx/text.zig` 的 `printRasterStats()`，唯一光栅入口 `rasterize()` 里记账，打完即清零）：
- `drawn` = 本帧进图集的非空白字形数（含命中）；
- `rasterize` = 本帧真跑了 `GetGlyphOutlineW` 的次数；
- `distinct` = `rasterize` 里本进程**首次见到**该码点的次数；
- `repeat` = 同一码点第二次及以后被光栅的次数（另一个 TextSystem 或本实例缓存未命中）；
- `full` = 图集装不下（`addGray` 返回 null / `error.AtlasFull`）的次数，即"被挤掉"。

### 实测（zh_f.html，7687 汉字，80 段，ReleaseFast，`zig-out-fast`）

```
[bin] path=E:\codes\fun\zig-out-fast\bin\fun.exe mtime_utc=2026-12-22 07:44:34 bytes=5559296
[paint] doc=159.51 shapes=749 glyphs=749
[glyph] drawn=749 rasterize=540 distinct=540 repeat=0 full=0 repeat+full=0.0%
[paint] doc=1.34  shapes=749 glyphs=749          ← 第二帧（同页重绘）
[glyph] drawn=749 rasterize=19  distinct=18 repeat=1 full=0 repeat+full=5.3%
[atlas] hit=239 miss=554 disk=0 hit%=30.1
[env] fun=0 zig=0 wsearch=Stopped/Disabled idle=19.6–23.8%
```

`idle` 不干净（`piizig_debug` 常驻 11%），所以 `159.51 ms` 是**上界**；结构结论（比例）不受负载影响。

### 结论
1. **首帧 540 次冷光栅：distinct 540 / repeat 0 / full 0 → 100% 是首次见。**
   缓存策略（A3 之前那类"先修缓存"）在这条路径上**收益为零**，一个字节都不用改。

   > **2026-12-22 22:2x 更正（A3 落地后）**：上面这条只在**单次加载内**成立——540 次确实全是 distinct，
   > 页内缓存救不了首帧。但**跨次加载**有收益：同一页第二次打开 `[paint] doc` **145.79 → 19.62 ms（7.4×）**，
   > `rasterize` 540 → 11、`[glyphcache] hits=529/540`、`[ttfp] 484 → 359 ms`，像素 `diffpx=0 maxdiff=0`（6 组两两）。
   > 原文结论保留不删，只加这条边界。数据：`docs/PERF-实测台账.md` §1。
2. 第二帧只补 19 次（18 新 + 1 重复），说明每帧复用的是 `cellFor` 的 cell 缓存，
   **重绘不重栅** —— 540 这个数字是"首帧代价"，不是"每帧代价"。
3. 540 × 245 μs ≈ 132 ms 与 `paint doc` 对得上。要砍这块，只剩**降单字成本**一条路：
   245 μs 花在 `GetGlyphOutlineW` 4× 超采样 + 4×4 box 降采样 + `addGray` 逐字上传，
   Latin 同路径约 8 μs —— 差 30 倍，说明贵在"每字一次 GDI 取轮廓 + 一次上传"，不是贵在 box 滤波。
   候选：按字号分级超采样（大字号不必 4×）、整行一次取轮廓（`GetGlyphRunOutline`）。
   **画质相关，须另开 A/B，不许在这条线上顺手降倍数。**

### 顺带：`[host] measure` 按调用长度拆
新增 `[host] measure len<=3B= 4-24B= >24B= max=B ns_per_call=`：

```
[host] measure n=10673 bytes=31799 82.5 ms (2596 ns/B) fontFor n=3 0.3 ms
[host] measure len<=3B=10673 4-24B=0 >24B=0 max=3B ns_per_call=7734
```

**10673 次调用，每一次都恰好是 1 个汉字（3 字节），最长调用 3 字节。**
所以"每段都在重解 utf8"不成立 —— litehtml 是**按字符**回调 `cbTextWidth`，
没有段落级重复解码。要再降 measure，靶子是 7.7 μs/次的单次成本（DWrite `glyphMetrics` 查询 + 缓存查找），
不是"减少解码"。
10673 / 7687 ≈ 1.39 次/字：同一批字被量了两遍左右（布局阶段重复取宽），这 39% 是另一条可选优化，
但量级只有 ~30 ms，排在 paint 之后。

### 新增纪律：程序自报二进制身份
三个输出目录并存（`zig-out` / `zig-out-fast` / `zig-out-t24`），日志必须自证数据出自哪份 exe。
`[app] driver=` 之前由程序自己打一行：

```
[bin] path=<exe 绝对路径> mtime_utc=<yyyy-MM-dd HH:mm:ss> bytes=<n>
```

用 `GetModuleFileNameW` + `CreateFileW`/`GetFileTime`/`GetFileSize` 取，**UTC 时间**（本地 = UTC+8）。
日志里没有 `[bin]` 行 = 不知道是哪份包，数据一律不进对比表。


---

## §4-J-8 P0-A：measure 从 10673 次逐字散列到宽度表；仪表比被测对象重 60 倍的教训

### 改了什么
`measure()` 开头加一条：`if (n == 1) return self.advOf(cps[0]);`
单字调用直接查 `advs`（宽度表，全页共享，key=码点）；miss 时才走与原来快路径**逐字等价**的
`glyphIndices + glyphMetrics × scale`，并把结果写回表。第二次再问同一个字就是一次散列查找。

### 分母（先出数再动手）
```
[measure] calls=10678 distinct_cp=4710 ratio=2.27 by_phase=open:10673 paint:0 other:0
[glyph] drawn=749 rasterize=540 distinct=540 repeat=0 full=0 adv_hit=5968 adv_miss=4710 fb=4696
```
- `ratio=2.27` 不是"重复劳动"：4702 个不同码点被问了 10678 次，**是正文里同一个字本来就要出现多次**。
- `by_phase` 证明 measure 只发生在 **open（抓取/解析/布局）**，paint 阶段 0 次 —— 之前怀疑
  "预排版 + 正式布局各量一遍"不成立。
- `fb/miss = 4696/4710 = 99.7%`：汉字几乎全部走 GDI 回退链（`GetTextExtentPoint32W`），主 DWrite face 没有 CJK。

### 数字（ReleaseFast，`zig-out-fast`，idle 15–18%，绝对毫秒按上界看）
| 轮次 | 代码状态 | measure | 说明 |
|---|---|---|---|
| p0a3 | 单字查表 | **70.3 ms** / 7.7 μs per call | 表已命中，map 尚未引入 |
| p0a5 | 单字查表 + 指针 map | 118.1 ms / 11.1 μs | **仪表倒扣 31–48 ms** |
| p0a7 | 单字查表，map 删除，FUN_STATS=1 | **87.2 ms** / 8.2 μs | 机器负载波动大 |

`[paint] doc` 全程 132–156 ms 未变（本色：540 次光栅 × 245 μs）。

### 教训一：仪表的开销不得超过被测对象的 5%
`mptr_set` 用 `std.heap.page_allocator` 每次扩容都是 `VirtualAlloc` + 全表 rehash，
10673 次调用把表撑到 4700 条，十几轮倍增 —— 一条仪表就值 30–48 ms。
现在：per-call 记账全部进 `FUN_STATS=1` 门后（默认关），`distinct_cp` 不再自建 map，
直接读 `text.adv_miss`（同一帧内 `adv_miss` 就是"宽度表首次见该码点"）。
**规矩：任何埋点开销超过被测对象 5%，就是仪表错，不是代码慢。**

### 教训二：不要用别人的估算替代自己的分母
预估"measure 应落到 1.5–3 ms"，实测 87 ms。差距的原因是漏算了一件事：
**10673 次调用里 4710 次是 miss，而每次 miss 是 ~15 μs 的 GDI `GetTextExtentPoint32W`（含 Uniscribe 取形）**，
4710 × 15 μs ≈ 70 ms 就是地板。缓存只能消掉重复，消不掉首见。
要再降，必须**换掉 GDI 求宽这条路**（用 DWrite 回退字体面的 design metrics × scale），
而不是继续在缓存层做文章。

### 纪律落地
- 三个源文件首字节已核（`text.zig` / `main.zig` / `host.zig` 全 clean，无 BOM）。
  写盘一律 `encoding='utf-8'`，绝不用 PowerShell `Set-Content -Encoding UTF8`（PS 5.1 会写 BOM）。
- `[measure]` / `[host]` 两行接到 `frame_trace` 的同一调用点（`paintFull` 里跟 `[glyph]` 并排打印），
  不再只挂在 `FUN_PHASE` 上。
- 报数前先看 `Get-Process zig,msbuild,node,cargo,fun`：非空不许报绝对毫秒。
  p0a4 那次 `[paint] doc=240.32` 就是别人的 `likebox` zig 编译抢核造成的假账。

### 验收
`zig build t2` **11/11 命中**；`verify_ring_fast` → `diffpx=0 maxdiff=0 totalpx=700000`。

---

## 10　读数的三条铁律（2026-12-22 22:2x 立，血泪版）

### 10-A　`[m]` / `[raster]` 打的是 **纳秒**，`[paint]` / `[ttfp]` 打的是 **毫秒**
程序自证：`src/gfx/text.zig:571` 的 `printMeasureSplit` 直接输出 `m_ns_decode` / `m_ns_hit` / `m_ns_miss` /
`m_ns_extent` / `m_ns_prewarm` / `m_ns_all` 原始变量（变量名自带 `_ns`），没有做除法。
分项与总和自洽可当校验：冷跑那轮 `835300+766100+6939800+6633500+27788800+1847600 = 38,171,100`，`all=38,177,600`。

**换算表（背下来）**：

| 看到 | 读作 |
|---|---|
| `[m] all=38177600` | 38.18 ms |
| `[m] of_which_extent=6633500` | 6.63 ms（与旧口径 6.66 ms 对得上，这是判断单位的最快办法） |
| `[raster] total=146115` / `per=271` | 146.1 ms / **271 µs** |
| `[paint] doc=19.62` | 19.62 ms（本来就是 ms） |
| `[ttfp] open->pixel=359` | 359 ms |

历史上因为把这两类单位看混，得出过差 1,000 倍的假结论。凡是要写进文档的数字，先问一句"这是哪一段打的、单位是什么"。

### 10-B　报绝对毫秒之前先看机器
`Get-Process zig,maker,fun` 非空就不许报绝对值，只报比例。2026-12-22 有两笔假账都是这么来的：
一笔是别人 `likebox` 的 zig 编译（`[paint] doc=240.32`），一笔是我自己留在 `E:\fun_try` 的默认构建（跑了 32 分钟编 bench/探针）。

### 10-C　"稳"的三个判据，缺一不算稳
① 同机同页连跑三轮，绝对值的极差 ≤10%；② `diffpx=0 maxdiff=0`；③ `zig build t2` 11/11。
只报一轮好看的数字，一律当噪声处理。
