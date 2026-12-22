// SPDX-License-Identifier: GPL-3.0-or-later
//
// QuickJS 的少量「宏才拿得到」的东西，给 Zig 侧开一个函数口。
// 现在只有一条：`JS_VALUE_GET_PTR` 是宏，translate-c 不会生成它，
// 而模块加载器必须把「编译成函数对象的模块」还原成 JSModuleDef*。

#include "quickjs.h"

JSModuleDef *fun_qjs_value_to_module(JSValue v) {
    return (JSModuleDef *)JS_VALUE_GET_PTR(v);
}

// `JS_VALUE_GET_TAG` 也是宏。异常状态被引擎内部清掉时，
// `JS_GetException` 给出的是 JS_TAG_UNINITIALIZED（-1），
// 拿它去 JS_ToCString 会得到垃圾串 "[uninitialized]" —— 必须在这里认得出来。
int fun_qjs_value_tag(JSValue v) {
    return JS_VALUE_GET_TAG(v);
}

int fun_qjs_tag_uninitialized(void) {
    return JS_TAG_UNINITIALIZED;
}
