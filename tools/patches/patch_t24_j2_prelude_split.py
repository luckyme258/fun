# -*- coding: utf-8 -*-
# T24-J2：prelude 的 JS_Eval 拆成 compile(COMPILE_ONLY) + exec(JS_EvalFunction) 两段计时
# 坑：COMPILE_ONLY 返回函数对象，JS_EvalFunction 吃掉引用；异常路径自己 Free；成功路径也要 Free 返回值
# 两文件都是 LF
import io

B = r"E:\codes\fun\src\js\bridge.zig"
S = r"E:\codes\fun\src\js\script.zig"


def rd(p):
    return io.open(p, "r", encoding="utf-8", newline="").read()


def wr(p, s):
    io.open(p, "w", encoding="utf-8", newline="").write(s)


def sub1(s, old, new):
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:60])
    return s.replace(old, new, 1)


b = rd(B)
assert b.count("\r\n") == 0

b = sub1(
    b,
    "pub fn install(ctx: ?*c.JSContext, doc: ?*anyopaque) bool {\n",
    "/// T24-J2：prelude 的编译/执行两段耗时（ns）。0 表示这一轮没跑 prelude\n"
    "pub var shim_compile_ns: i64 = 0;\n"
    "pub var shim_exec_ns: i64 = 0;\n"
    "\n"
    "pub fn install(ctx: ?*c.JSContext, doc: ?*anyopaque) bool {\n",
)

b = sub1(
    b,
    '    const r = c.JS_Eval(ctx, Prelude.ptr, Prelude.len, "prelude.js", c.JS_EVAL_TYPE_GLOBAL);\n'
    "    if (c.JS_IsException(r)) {\n"
    "        c.JS_FreeValue(ctx, r);\n"
    "        return false;\n"
    "    }\n"
    "    c.JS_FreeValue(ctx, r);\n"
    "    return true;\n",
    "    // T24-J2：分成「编译」和「执行」两段。COMPILE_ONLY 是唯一正确入口——\n"
    "    // 对已经执行出来的函数对象做 JS_WriteObject 会撞 p->class_id 白名单（quickjs.c:39672-39678）。\n"
    "    const _tc0 = std.time.nanoTimestamp();\n"
    "    const fnv = c.JS_Eval(\n"
    '        ctx,\n'
    "        Prelude.ptr,\n"
    "        Prelude.len,\n"
    '        "prelude.js",\n'
    "        c.JS_EVAL_TYPE_GLOBAL | c.JS_EVAL_FLAG_COMPILE_ONLY,\n"
    "    );\n"
    "    const _tc1 = std.time.nanoTimestamp();\n"
    "    shim_compile_ns = @intCast(_tc1 - _tc0);\n"
    "    if (c.JS_IsException(fnv)) {\n"
    "        // 编译失败：异常值要放掉，否则每开一页漏一个\n"
    "        c.JS_FreeValue(ctx, fnv);\n"
    "        return false;\n"
    "    }\n"
    "    // JS_EvalFunction 吃掉 fnv 的引用，不再 Free 它\n"
    "    const r = c.JS_EvalFunction(ctx, fnv);\n"
    "    const _te1 = std.time.nanoTimestamp();\n"
    "    shim_exec_ns = @intCast(_te1 - _tc1);\n"
    "    if (c.JS_IsException(r)) {\n"
    "        c.JS_FreeValue(ctx, r);\n"
    "        return false;\n"
    "    }\n"
    "    c.JS_FreeValue(ctx, r);\n"
    "    return true;\n",
)

wr(B, b)

s = rd(S)
assert s.count("\r\n") == 0

s = sub1(
    s,
    "    seg_shim_ns: i64 = 0,\n",
    "    seg_shim_ns: i64 = 0,\n"
    "    /// T24-J2：shim 内部再分编译/执行两段\n"
    "    seg_shim_c_ns: i64 = 0,\n"
    "    seg_shim_e_ns: i64 = 0,\n",
)

s = sub1(
    s,
    "            self.seg_rt_ns = t1 - t0;\n"
    "            self.seg_shim_ns = t2 - t1;\n",
    "            self.seg_rt_ns = t1 - t0;\n"
    "            self.seg_shim_ns = t2 - t1;\n"
    "            self.seg_shim_c_ns = bridge.shim_compile_ns;\n"
    "            self.seg_shim_e_ns = bridge.shim_exec_ns;\n",
)

s = sub1(
    s,
    '            std.debug.print("[js] rt={d} shim={d} page={d} total={d} scripts={d} bytes={d}\\n", .{\n'
    "                @divTrunc(self.seg_rt_ns, 1000),\n"
    "                @divTrunc(self.seg_shim_ns, 1000),\n",
    '            std.debug.print("[js] rt={d} shim_c={d} shim_e={d} shim={d} page={d} total={d} scripts={d} bytes={d}\\n", .{\n'
    "                @divTrunc(self.seg_rt_ns, 1000),\n"
    "                @divTrunc(self.seg_shim_c_ns, 1000),\n"
    "                @divTrunc(self.seg_shim_e_ns, 1000),\n"
    "                @divTrunc(self.seg_shim_ns, 1000),\n",
)

wr(S, s)
print("OK")
