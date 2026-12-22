# -*- coding: utf-8 -*-
# 文档：把同二进制 A/B（FUN_JS_EVAL_OLD）结果补进 §10.3
import io

P = r"E:\codes\fun\docs\T24-measure批量取宽-施工单-2026-12-22.md"
s = io.open(P, "r", encoding="utf-8", newline="").read()

tail = "`diffpx=0 maxdiff=0 totalpx=700000` ✅、`t2 11/11` ✅、`t24_zh_f.html` `[paint] doc=152.75 / 1.29`\n`ratio=100.0% clip=0.0%` ✅（与 §10.1 同档）。\n"
assert s.count(tail) == 1

add = """
### 10.4 同二进制 A/B：`FUN_JS_EVAL_OLD=1`

拆前后的 `total` 比对被机器噪声污染（`domstress` 的 `page` 段本身双峰），所以在同一二进制里留了回退开关
`FUN_JS_EVAL_OLD=1`（走原来那条一次性 `JS_Eval`，此时 `shim_c/shim_e` 打 0）。交叉各跑 3 次：

```
new shim_c=31741 shim_e=2228 shim=34018 page=153047 total=188413
old shim_c=0     shim_e=0    shim=42189 page=213714 total=257118
new shim_c=37092 shim_e=3982 shim=41105 page=200207 total=242241  [dom4] rebuild=169.5
old shim_c=0     shim_e=0    shim=32714 page=155592 total=189267  [dom4] rebuild=132.7
new shim_c=30610 shim_e=1675 shim=32315 page=151206 total=184478  [dom4] rebuild=127.6
old shim_c=0     shim_e=0    shim=46768 page=232326 total=280330  [dom4] rebuild=197.3
```

- `shim`：old 32.7 / 42.2 / 46.8 ms，new 32.3 / 34.0 / 41.1 ms —— **同量级（±10% 内重叠），拆没改变语义代价**
- `page`（=页面自己的脚本 + `[dom4] rebuild`）：old 155.6 / 213.7 / 232.3、new 151.2 / 153.0 / 200.2，
  **两条路都双峰**（≈150 与 ≈200–230 两档，`rebuild` 128 vs 170–197 同向），是整机噪声/调度，不是 prelude 路径造成
- 结论：§10.2 里 261 ms 那次与 188 ms 那次的差，就是这层双峰噪声，不能当作回退证据
"""

s = s.replace(tail, tail + add, 1)
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("OK")
