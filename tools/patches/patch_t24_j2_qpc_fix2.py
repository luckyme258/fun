# -*- coding: utf-8 -*-
# fix2：bridge.zig 里已经声明过 QueryPerformanceCounter/Frequency，删掉重复的两行
import io

B = r"E:\codes\fun\src\js\bridge.zig"
b = io.open(B, "r", encoding="utf-8", newline="").read()

K = '"kernel' + '32"'
dups = (
    "extern " + K + " fn QueryPerformanceCounter(c: *i64) c_int;\n"
    "extern " + K + " fn QueryPerformanceFrequency(f: *i64) c_int;\n"
)
assert b.count(dups) == 1, "hit=%d" % b.count(dups)
b = b.replace(dups, "", 1)
# 删完只应剩原先那一处声明
assert b.count("fn QueryPerformanceCounter") == 1

io.open(B, "w", encoding="utf-8", newline="").write(b)
print("OK")
