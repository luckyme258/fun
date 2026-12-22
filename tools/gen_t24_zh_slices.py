# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""把 zh_long.html 切成 1/4、1/2、全长三个版本，用来量解析耗时的伸缩曲线。

判据：1:2:4 线性；1:4:16 平方。
"""
import io
import os

SRC = r"C:\Windows\TEMP\zh_long.html"
with io.open(SRC, "r", encoding="utf-8", newline="") as f:
    lines = f.read().split("\n")

head = []
body = []
seen_body = False
for ln in lines:
    s = ln.strip()
    if not seen_body:
        head.append(ln)
        if "<h2>" in s or "<p>" in s:
            seen_body = True
            body.append(ln)
        continue
    body.append(ln)

# body 里只留 <h2>/<p>，其余（</body></html>）单独收尾
keep = [ln for ln in body if ln.strip().startswith("<h2>") or ln.strip().startswith("<p>")]
tail = [ln for ln in body if ln not in keep]

out = {}
for name, n in (("q", 20), ("h", 40), ("f", 80)):
    picked = keep[:n]
    if n < 80:
        # 截断的版本去掉最后那个「第 N 节」标题之外的东西，保持结构完整
        pass
    text = "\n".join(head + picked + tail)
    path = r"C:\Windows\TEMP\t24_zh_%s.html" % name
    with io.open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    out[name] = (path, len(text.encode("utf-8")), len(picked))

for k, v in out.items():
    print("%s  %s  %d bytes  blocks=%d" % (k, v[0], v[1], v[2]))
