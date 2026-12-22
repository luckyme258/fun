# -*- coding: utf-8 -*-
# A/B 开关：FUN_JS_EVAL_OLD=1 走原来的一次性 JS_Eval（同一二进制内对比，排除跨版本机器噪声）
import io

B = r"E:\codes\fun\src\js\bridge.zig"
b = io.open(B, "r", encoding="utf-8", newline="").read()

old_head = (
    "    // T24-J2：分成「编译」和「执行」两段。"
)
assert b.count(old_head) == 1

new_head = (
    '    const old_eval = blk: {\n'
    "        var wb: [8]u16 = undefined;\n"
    '        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_JS_EVAL_OLD"), &wb, wb.len);\n'
    "        break :blk n > 0 and wb[0] == '1';\n"
    "    };\n"
    "    if (old_eval) {\n"
    "        const r0 = c.JS_Eval(ctx, Prelude.ptr, Prelude.len, \"prelude.js\", c.JS_EVAL_TYPE_GLOBAL);\n"
    "        shim_compile_ns = 0;\n"
    "        shim_exec_ns = 0;\n"
    "        if (c.JS_IsException(r0)) {\n"
    "            c.JS_FreeValue(ctx, r0);\n"
    "            return false;\n"
    "        }\n"
    "        c.JS_FreeValue(ctx, r0);\n"
    "        return true;\n"
    "    }\n"
    + old_head
)
b = b.replace(old_head, new_head, 1)

decl = 'extern "kernel' + '32" fn GetEnvironmentVariableW('
assert decl not in b
b = b.replace(
    "fn qpcNsJ2() i64 {",
    decl + "lpName: [*]const u16, lpBuffer: [*]u16, nSize: u32) u32;\n"
    "fn qpcNsJ2() i64 {",
    1,
)

io.open(B, "w", encoding="utf-8", newline="").write(b)
print("OK")
