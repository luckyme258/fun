# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
# fix5: printAdvDist 在 adv_nv==0 时读 idx[0]（未初始化）→ adv_vals[垃圾] 越界读 → ReleaseFast 下崩
# 只在首帧（adv_nv=0）触发，表现为 [m] 打完、[adv] 永不出现、进程静默退出
# 注意：本仓库 src/*.zig 是 CRLF，匹配串必须带 \r\n
import io

p = r"E:\codes\fun\src\gfx\text.zig"
src = io.open(p, "r", encoding="utf-8", newline="").read()

old = "pub fn printAdvDist() void {\r\n    // 按占比排序：决定「CJK 全角等宽」这条归约能不能成立\r\n"
new = (
    "pub fn printAdvDist() void {\r\n"
    "    // fix5：adv_nv==0（首帧还没量过任何字）时下面的 idx[] 还没初始化，\r\n"
    "    // idx[0] 是栈上垃圾 → adv_vals[垃圾] 越界读 → ReleaseFast 静默崩。必须先挡。\r\n"
    "    if (adv_nv == 0) {\r\n"
    "        std.debug.print(\"[adv] cps=0 distinct_adv=0 top=n/a covers 0/0=0.00%\\n\", .{});\r\n"
    "        return;\r\n"
    "    }\r\n"
    "    // 按占比排序：决定「CJK 全角等宽」这条归约能不能成立\r\n"
)

assert src.count(old) == 1, "hit=%d" % src.count(old)
src = src.replace(old, new, 1)
assert src.count("if (adv_nv == 0) {") == 1

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("OK patched")
