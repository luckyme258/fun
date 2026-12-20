// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E 探针 1：QuickJS-ng 能不能编进来、能不能求值。
//
// 只验三件事，不碰 DOM：
//   1. JSRuntime / JSContext 建得起来；
//   2. JS_Eval 跑得通，值能读回 Zig；
//   3. 语法错误/抛异常能被捕获，不会静默吞掉。
//
// 输出全 ASCII，避免 PowerShell 5.1 的编码坑。

const std = @import("std");
const c = @import("quickjs_c");

// JS -> Zig 的回调样例：把这件事验通，DOM 绑定层才有立足点。
// 参数取的是 JSValue（= JSValueConst），与 JSCFunction 的类型别名一致。
fn hostAdd(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    var a: i32 = 0;
    var b: i32 = 0;
    if (argc < 2) return c.JS_NewInt32(ctx, -1);
    if (c.JS_ToInt32(ctx, &a, argv[0]) != 0) return c.JS_NewInt32(ctx, -1);
    if (c.JS_ToInt32(ctx, &b, argv[1]) != 0) return c.JS_NewInt32(ctx, -1);
    return c.JS_NewInt32(ctx, a + b);
}

fn dumpException(ctx: ?*c.JSContext, label: []const u8) void {
    const exc = c.JS_GetException(ctx);
    defer c.JS_FreeValue(ctx, exc);
    var len: usize = 0;
    const msg = c.JS_ToCStringLen2(ctx, &len, exc, false);
    if (msg != null) {
        std.debug.print("[{s}] threw: {s}\n", .{ label, msg[0..len] });
    } else {
        std.debug.print("[{s}] threw: <unprintable>\n", .{label});
    }
}

fn evalAndPrint(ctx: ?*c.JSContext, label: []const u8, src: []const u8, expect_throw: bool) i32 {
    const v = c.JS_Eval(ctx, src.ptr, src.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(v)) {
        const exc = c.JS_GetException(ctx);
        defer c.JS_FreeValue(ctx, exc);
        var len: usize = 0;
        const msg = c.JS_ToCStringLen2(ctx, &len, exc, false);
        if (msg != null) {
            std.debug.print("[{s}] EXCEPTION: {s}\n", .{ label, msg[0..len] });
        } else {
            std.debug.print("[{s}] EXCEPTION: <unprintable>\n", .{label});
        }
        // 期望抛错时，抛出就是通过
        return if (expect_throw) 0 else 1;
    }
    if (expect_throw) {
        std.debug.print("[{s}] expected a throw, got a value\n", .{label});
        c.JS_FreeValue(ctx, v);
        return 1;
    }
    var n: i32 = 0;
    const rc = c.JS_ToInt32(ctx, &n, v);
    c.JS_FreeValue(ctx, v);
    if (rc != 0) {
        std.debug.print("[{s}] result is not int32\n", .{label});
        return 1;
    }
    std.debug.print("[{s}] ok, result = {d}\n", .{ label, n });
    return 0;
}

pub fn main() !void {
    const rt = c.JS_NewRuntime();
    if (rt == null) {
        std.debug.print("JS_NewRuntime failed\n", .{});
        return error.NoRuntime;
    }
    defer c.JS_FreeRuntime(rt);

    const ctx = c.JS_NewContext(rt);
    if (ctx == null) {
        std.debug.print("JS_NewContext failed\n", .{});
        return error.NoContext;
    }
    defer c.JS_FreeContext(ctx);

    std.debug.print("quickjs runtime up\n", .{});

    // 把 Zig 函数挂到全局，验 JS -> Zig -> JS 的往返
    const global = c.JS_GetGlobalObject(ctx);
    if (c.JS_IsException(global)) {
        std.debug.print("JS_GetGlobalObject returned exception\n", .{});
        dumpException(ctx, "GetGlobalObject");
        return error.InstallFailed;
    }

    // 实测事实（2026-12-19，本仓库 vendored 的 quickjs-ng）：
    //   JS_DefinePropertyValueStr / JS_SetPropertyStr 头文件写的是 int，
    //   实际是「布尔语义」——成功 1，失败 0。
    //   证据：全局对象上 define 得 1，readback 读到 5；冻结对象上 define 得 0。
    const num = c.JS_NewInt32(ctx, 5);
    const r_def = c.JS_DefinePropertyValueStr(ctx, global, "__five", num, 7); // C_W_E
    if (r_def == 0) {
        std.debug.print("define __five failed\n", .{});
        c.JS_FreeValue(ctx, global);
        return error.InstallFailed;
    }

    const rb_src = "typeof __five + ':' + __five";
    const back = c.JS_Eval(ctx, rb_src.ptr, rb_src.len, "probe.js", c.JS_EVAL_TYPE_GLOBAL);
    if (c.JS_IsException(back)) {
        dumpException(ctx, "readback");
    } else {
        var blen: usize = 0;
        const bs = c.JS_ToCStringLen2(ctx, &blen, back, false);
        if (bs != null) std.debug.print("readback = {s}\n", .{bs[0..blen]});
        c.JS_FreeValue(ctx, back);
    }

    const fnv = c.JS_NewCFunction(ctx, &hostAdd, "__add", 2);
    if (c.JS_IsException(fnv)) {
        std.debug.print("JS_NewCFunction returned exception\n", .{});
        dumpException(ctx, "NewCFunction");
        c.JS_FreeValue(ctx, global);
        return error.InstallFailed;
    }
    const r_fn = c.JS_DefinePropertyValueStr(ctx, global, "__add", fnv, 7);
    if (r_fn == 0) {
        std.debug.print("install __add failed\n", .{});
        c.JS_FreeValue(ctx, global);
        return error.InstallFailed;
    }
    c.JS_FreeValue(ctx, global);

    var fail: i32 = 0;
    fail += evalAndPrint(ctx, "arith", "1+1", false);
    fail += evalAndPrint(ctx, "native-call", "__add(20,22)", false);
    fail += evalAndPrint(ctx, "native-in-expr", "__add(1,2)*14", false);
    fail += evalAndPrint(ctx, "es2020", "const o={a:20}; o?.a + 22", false);
    fail += evalAndPrint(ctx, "promise", "(async()=>42)() ? 42 : 0", false);
    fail += evalAndPrint(ctx, "syntax-err", "function( {", true);

    if (fail != 0) {
        std.debug.print("T7-E probe1: FAIL ({d})\n", .{fail});
        std.process.exit(1);
    }
    std.debug.print("T7-E probe1: PASS\n", .{});
}
