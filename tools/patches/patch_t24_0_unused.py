# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
import io

PATH = r"E:\codes\fun\src\main.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()

old = "fn markTtfp(s: *State) void {\r\n    if (!g_ttfp_armed) return;\r\n"
new = "fn markTtfp(s: *State) void {\r\n    _ = s; // 由 defer 调用，参数留着让调用点读起来直白\r\n    if (!g_ttfp_armed) return;\r\n"
assert src.count(old) == 1, src.count(old)
src = src.replace(old, new)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
