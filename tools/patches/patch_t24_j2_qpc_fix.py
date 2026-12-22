# -*- coding: utf-8 -*-
# fix：Zig 0.17 的 std.time 没有 nanoTimestamp，改用与项目其它地方同源的 QPC（i128 换算，避免溢出）
import io

B = r"E:\codes\fun\src\js\bridge.zig"
b = io.open(B, "r", encoding="utf-8", newline="").read()

assert "nanoTimestamp" in b

old_decl = "/// T24-J2：prelude 的编译/执行两段耗时（ns）。0 表示这一轮没跑 prelude\n"
new_decl = (
    "/// T24-J2：prelude 的编译/执行两段耗时（ns）。0 表示这一轮没跑 prelude\n"
    "extern \"kernel32\" fn QueryPerformanceCounter(c: *i64) c_int;\n"
    "extern \"kernel32\" fn QueryPerformanceFrequency(f: *i64) c_int;\n"
    "fn qpcNsJ2() i64 {\n"
    "    const S = struct {\n"
    "        var freq: i64 = 0;\n"
    "    };\n"
    "    if (S.freq == 0) _ = QueryPerformanceFrequency(&S.freq);\n"
    "    var c0: i64 = 0;\n"
    "    _ = QueryPerformanceCounter(&c0);\n"
    "    if (S.freq <= 0) return c0;\n"
    "    return @intCast(@divTrunc(@as(i128, c0) * 1_000_000_000, @as(i128, S.freq)));\n"
    "}\n"
)
assert b.count(old_decl) == 1
b = b.replace(old_decl, new_decl, 1)

b = b.replace("const _tc0 = std.time.nanoTimestamp();", "const _tc0 = qpcNsJ2();", 1)
b = b.replace("const _tc1 = std.time.nanoTimestamp();", "const _tc1 = qpcNsJ2();", 1)
b = b.replace("const _te1 = std.time.nanoTimestamp();", "const _te1 = qpcNsJ2();", 1)
assert "nanoTimestamp" not in b

io.open(B, "w", encoding="utf-8", newline="").write(b)
print("OK")
