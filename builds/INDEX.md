# 编译耗时存档（buildwatch 自动追加）

改动类型是**为什么**这次编这么久的关键：`lh-header` = 动了 litehtml 公共头（77 个 .cpp 全重编，最贵）；`zig` = 只编 Zig（最便宜）。

| 时间 | 标签 | 墙钟(s) | CPU均值 | CPU峰 | 折合核秒 | 退出 | 改动类型 | 产物 |
|---|---|---|---|---|---|---|---|---|
| 12-23 15:57:16 | selftest | 3.1 | 100.0% | 100.0% | 6.2 | 0 | doc×1 lh-header×1 lh-source×2 other×2 zig×1 | 5,790,720B |
| 12-23 16:11:30 | app-fast-lhperf | 0.4 | -% | -% | - | 0 | lh-header×1 lh-source×2 zig×1 | 5,790,720B |
| 12-23 16:22:19 | zigonly | 81.9 | 100.0% | 100.0% | 163.9 | 0 | doc×1 lh-header×1 lh-source×2 other×4 zig×2 | 5,790,720B |
| 12-23 16:59:35 | dll-first | 728.6 | 80.5% | 100.0% | 1172.7 | 1 | doc×1 lh-header×1 lh-source×2 other×6 zig×2 | 5,790,720B |
| 12-23 17:14:27 | dll-revert | 71.0 | 53.5% | 100.0% | 76.0 | 0 | doc×1 lh-header×1 lh-source×2 other×10 zig×1 | 5,790,720B |
| 12-23 17:22:59 | strip-exe2 | 251.6 | 54.7% | 100.0% | 275.0 | 0 | doc×1 lh-header×1 lh-source×2 other×12 zig×2 | 5,133,824B |
| 12-23 17:31:05 | strip-incr | 37.9 | 53.8% | 100.0% | 40.8 | 0 | doc×1 lh-header×1 lh-source×2 other×14 zig×3 | 5,133,824B |
| 12-23 17:33:13 | strip-default | 4.1 | 59.5% | 93.8% | 4.9 | 1 | doc×1 lh-header×1 lh-source×2 other×16 zig×2 | 5,133,824B |
| 12-23 17:34:14 | strip-default2 | 51.5 | 54.2% | 97.1% | 55.8 | 0 | doc×1 lh-header×1 lh-source×2 other×18 zig×2 | 5,133,824B |
| 12-23 17:38:44 | check-tables | 9.1 | 43.6% | 60.0% | 7.9 | 0 | lh-header×1 lh-source×2 zig×1 | 5,133,824B |
| 12-23 18:54:57 | debug-css2mb | 21.9 | 46.1% | 100.0% | 20.1 | 1 | other×1 zig×4 | 5,783,040B |
| 12-23 18:55:32 | debug-css2mb-install | 1.2 | 69.4% | 100.0% | 1.7 | 0 | doc×1 other×4 zig×4 | 26,237,440B |
