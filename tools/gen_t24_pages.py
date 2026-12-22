# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24 探针页生成器。

为什么要自己造页，而不是拿站点：
  · 站点会变、要联网、还有 CJK 字形数量的不确定性；基线要能复现；
  · T24-A 的动机是「字形光栅化」，Latin 页只有 26 个不同字形，根本量不出来 ——
    文字站的真实负载是中文长文（上千个不同汉字），这才是要打的靶子。

产出（同时写两份：HTTP 服务根 C:\Windows\TEMP 和仓库 test\fixtures\t24）：
  zh_long.html     中文长文（约 3200 字、不同汉字 ≈1200）→ ttfp / [paint] doc / [atlas]
  domstress.html   100 次 appendChild（T24-B 的探针页）
"""
import io
import os
import random

OUT_DIRS = [r"C:\Windows\TEMP", r"E:\codes\fun\test\fixtures\t24"]

# 常用汉字的近似池：从 CJK 基本区按间隔取，保证字形互不相同且都能被雅黑画出来
POOL = [chr(cp) for cp in range(0x4E00, 0x9FA5, 3)]
rng = random.Random(20261222)

PARAS = 80
PER_PARA = 40
words = []
for _ in range(PARAS * PER_PARA):
    n = rng.choice([2, 2, 2, 3, 3, 4])
    words.append("".join(rng.choice(POOL) for _ in range(n)))

lines = []
for i in range(PARAS):
    chunk = words[i * PER_PARA:(i + 1) * PER_PARA]
    text = "，".join(chunk[:20]) + "。" + "，".join(chunk[20:]) + "。"
    if i % 10 == 0:
        lines.append("<h2>第 %d 节</h2>" % (i // 10 + 1))
    lines.append("<p>%s</p>" % text)

ZH = (
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>中文长文</title>"
    "<style>body{margin:24px;font-size:16px;line-height:1.7;max-width:820px}"
    "h2{margin:18px 0 8px;font-size:18px}p{margin:8px 0;text-indent:2em}</style>"
    "</head><body><h1>中文长文性能页</h1>\n" + "\n".join(lines) + "\n</body></html>\n"
)

DOM = """<!DOCTYPE html><html><head><meta charset="utf-8"><title>domstress</title>
<style>body{margin:20px;font-size:15px;line-height:1.6}
.row{display:block;margin:2px 0}</style></head><body>
<h1>结构写探针：100 次 appendChild</h1>
<div id="host"></div>
<script>
var host = document.getElementById('host');
for (var i = 0; i < 100; i++) {
  var d = document.createElement('div');
  d.className = 'row';
  d.textContent = 'row ' + i + ' 追加测试';
  host.appendChild(d);
}
</script>
</body></html>
"""

for d in OUT_DIRS:
    os.makedirs(d, exist_ok=True)
    with io.open(os.path.join(d, "zh_long.html"), "w", encoding="utf-8", newline="\n") as f:
        f.write(ZH)
    with io.open(os.path.join(d, "domstress.html"), "w", encoding="utf-8", newline="\n") as f:
        f.write(DOM)

print("zh_long.html: %d bytes, distinct chars %d" % (len(ZH.encode("utf-8")), len(set(ZH))))
print("domstress.html: %d bytes" % len(DOM.encode("utf-8")))
