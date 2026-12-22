# -*- coding: utf-8 -*-
# T24-J1-fix：splitOn 只认 FUN_JS_SPLIT，与项目统一口径（FUN_STATS）不一致
# 改成：FUN_JS_SPLIT=1 或 FUN_STATS 非 0，任一成立就出 [js] 三段
import io

S = r"E:\codes\fun\src\js\script.zig"
s = io.open(S, "r", encoding="utf-8", newline="").read()

A = "FUN_JS" + "_SPLIT"
B = "FUN" + "_STATS"

old = (
    "    if (S.cached < 0) {\n"
    "        var wbuf: [8]u16 = undefined;\n"
    '        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("' + A + '"), &wbuf, wbuf.len);\n'
    "        S.cached = if (n > 0 and wbuf[0] == '1') 1 else 0;\n"
    "    }\n"
)
new = (
    "    if (S.cached < 0) {\n"
    "        // 同一套统计开关：FUN_STATS 打开就出 [js] 三段（FUN_JS" + "_SPLIT=1 仍然单独可用）\n"
    "        var wbuf: [8]u16 = undefined;\n"
    '        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("' + A + '"), &wbuf, wbuf.len);\n'
    "        var w2: [8]u16 = undefined;\n"
    '        const n2 = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("' + B + '"), &w2, w2.len);\n'
    "        const on = (n > 0 and wbuf[0] == '1') or (n2 > 0 and w2[0] != '0');\n"
    "        S.cached = if (on) 1 else 0;\n"
    "    }\n"
)
assert s.count(old) == 1, "hit=%d" % s.count(old)
s = s.replace(old, new, 1)
io.open(S, "w", encoding="utf-8", newline="").write(s)
print("OK")
