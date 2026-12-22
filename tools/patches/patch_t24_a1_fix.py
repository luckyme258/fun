# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""修编译错误：adapter 里 fun_stat_create_ns / fun_stat_dom_n 的 extern 声明在 fun_doc_create 之后。

不做声明搬移（C++ 顺序 + extern "C" 链接容易踩），改成适配层自己的两个全局：
  g_t24_create_ns / g_t24_elems，顶部定义、getter 读取。
"""
import io
import sys

ROOT = r"E:\codes\fun"
def load(p):
    with io.open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()
def save(p, s):
    with io.open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)

P = ROOT + r"\src\platform\litehtml_adapter.cpp"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"

def rep(old, new, tag, count=1):
    global s
    n = s.count(old)
    if n != count:
        print("FAIL[%s]: %d" % (tag, n)); sys.exit(1)
    s = s.replace(old, new)
    print("ok[%s]" % tag)

rep("long g_calls_create_element = 0;",
    "long g_calls_create_element = 0;" + nl
    + "// T24-0：createFromString 全程耗时 + 建出来的元素数（[phase2] 用）" + nl
    + "uint64_t g_t24_create_ns = 0;" + nl
    + "uint64_t g_t24_elems = 0;",
    "globals")

rep("    fun_stat_create_ns += fun_adapter_now_ns() - t_create0;" + nl,
    "    g_t24_create_ns += fun_adapter_now_ns() - t_create0;" + nl,
    "acc.create")

rep("    fun_stat_dom_n += static_cast<uint64_t>(g_calls_create_element);" + nl,
    "    g_t24_elems += static_cast<uint64_t>(g_calls_create_element);" + nl,
    "acc.elems")

rep("uint64_t fun_stat_create_ns_get(void) { return fun_stat_create_ns; }",
    "uint64_t fun_stat_create_ns_get(void) { return g_t24_create_ns; }" + nl
    + "uint64_t fun_stat_elems_get(void) { return g_t24_elems; }",
    "getters")

# 不再需要的 extern（fun_stat_create_ns / fun_stat_dom_n 已不在此处用）
s = s.replace("extern uint64_t fun_stat_create_ns;" + nl, "")
save(P, s)

# canvas.h
P = ROOT + r"\include\fun\canvas.h"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
if "fun_stat_elems_get" not in s:
    s = s.replace("uint64_t fun_stat_create_ns_get(void);",
                  "uint64_t fun_stat_create_ns_get(void);" + nl + "uint64_t fun_stat_elems_get(void);")
    save(P, s)
    print("ok[canvas.elems]")
else:
    print("skip[canvas.elems]")

# page.zig：elems 用新 getter
P = ROOT + r"\src\page\page.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
s = s.replace("                zf.fun_stat_dom_n_get()," + nl,
              "                zf.fun_stat_elems_get()," + nl)
save(P, s)
print("done")
