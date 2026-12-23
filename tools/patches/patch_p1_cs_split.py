# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""P1-CS v2：把 html_tag::compute_styles 拆成三段（inline / vars / css_compute），
用裸 QPC（steady_clock）累加进全局 uint64，**不走 litehtml 的 perf 宏**。

为什么不用 perf 宏：2026-12-23 实测 -Dlh-perf 版把 l 页冷轮 finalize 抬到 305 ms
（无 perf 版同页 82 ms，3.7×）、layout 段 21→60 ms（3×）。perf_counter 每次都要
往 unordered_map<string_view> 里哈希写一遍，每元素 3 次，把被测对象本身拖慢了 ——
那种数字只能看结构不能看绝对值。这里改成 6 次 time_point 差值累加到裸 uint64，
1223 元素合计约 0.2 ms 开销，且可以与 g_t24_create_ns 直接对账。

幂等：已在 v1（perf 宏版）状态下会先逆替换再打本版。
"""
import io
import sys

PATH = r"E:\codes\fun\third_party\litehtml\src\html_tag.cpp"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()

nl = "\r\n" if "\r\n" in src else "\n"

# ---- 0) 若已应用本版，直接退出 -------------------------------------------------
if 'g_p1_cs_ns' in src:
    print('already applied')
    sys.exit(0)

# ---- 1) 若处于 v1（perf 宏版），先逆替换回原文 ---------------------------------
V1 = nl.join([
    "    void litehtml::html_tag::compute_styles(bool recursive)",
    "    {",
    '        const char*   style = get_attr("style");',
    "        document::ptr doc   = get_document();",
    "",
    '        LITEHTML_PERF_COUNT("cs: calls");',
    "",
    "        if(style)",
    "        {",
    '            LITEHTML_PERF_SCOPE("cs: inline");',
    "            // Element-attached styles are sorted after all style rules of the same importance, including the",
    "            // !important declarations of cascade layers.",
    "            litehtml::style inline_style;",
    "            inline_style.m_cascade_scope = cascade_scope_inline;",
    '            inline_style.add(style, "", doc->container());',
    "            m_style.combine(inline_style);",
    "        }",
    "",
    "        {",
    '            LITEHTML_PERF_SCOPE("cs: vars");',
    "            m_style.subst_vars(this);",
    "            m_selection_style.subst_vars(this);",
    "        }",
    "",
    "        {",
    '            LITEHTML_PERF_SCOPE("cs: css_compute");',
    "            m_css->compute(this, doc);",
    "        }",
]) + nl

ORIG = nl.join([
    "    void litehtml::html_tag::compute_styles(bool recursive)",
    "    {",
    '        const char*   style = get_attr("style");',
    "        document::ptr doc   = get_document();",
    "",
    "        if(style)",
    "        {",
    "            // Element-attached styles are sorted after all style rules of the same importance, including the",
    "            // !important declarations of cascade layers.",
    "            litehtml::style inline_style;",
    "            inline_style.m_cascade_scope = cascade_scope_inline;",
    '            inline_style.add(style, "", doc->container());',
    "            m_style.combine(inline_style);",
    "        }",
    "",
    "        m_style.subst_vars(this);",
    "        m_selection_style.subst_vars(this);",
    "",
    "        m_css->compute(this, doc);",
]) + nl

if src.count(V1) == 1:
    src = src.replace(V1, ORIG)
    print('reverted v1 (perf macros)')

# ---- 2) 插入干净计时 -----------------------------------------------------------
NEW = nl.join([
    "    void litehtml::html_tag::compute_styles(bool recursive)",
    "    {",
    '        const char*   style = get_attr("style");',
    "        document::ptr doc   = get_document();",
    "",
    "        ++g_p1_cs_calls;",
    "        const uint64_t p1_t0 = p1_now_ns();",
    "",
    "        if(style)",
    "        {",
    "            // Element-attached styles are sorted after all style rules of the same importance, including the",
    "            // !important declarations of cascade layers.",
    "            litehtml::style inline_style;",
    "            inline_style.m_cascade_scope = cascade_scope_inline;",
    '            inline_style.add(style, "", doc->container());',
    "            m_style.combine(inline_style);",
    "        }",
    "",
    "        const uint64_t p1_t1 = p1_now_ns();",
    "        g_p1_cs_ns[0] += p1_t1 - p1_t0;",
    "",
    "        m_style.subst_vars(this);",
    "        m_selection_style.subst_vars(this);",
    "",
    "        const uint64_t p1_t2 = p1_now_ns();",
    "        g_p1_cs_ns[1] += p1_t2 - p1_t1;",
    "",
    "        m_css->compute(this, doc);",
    "",
    "        g_p1_cs_ns[2] += p1_now_ns() - p1_t2;",
]) + nl

n = src.count(ORIG)
if n != 1:
    print("FAIL: 原文命中 %d" % n)
    sys.exit(1)
src = src.replace(ORIG, NEW)

# ---- 3) 顶部加时间函数与全局（放在 namespace litehtml 之前） ---------------------
ANCHOR = '#include "table.h"' + nl + nl + "namespace litehtml" + nl + "{" + nl
if src.count(ANCHOR) != 1:
    print("FAIL: 锚点命中 %d" % src.count(ANCHOR))
    sys.exit(1)

PROLOG = ('#include "table.h"' + nl + nl +
          "// P1-CS：compute_styles 三段裸计时（不进 litehtml 的 perf.h，那个每次要哈希" + nl +
          "// 一个 string_view，实测把冷轮放大 3.7×）。全局变量由 adapter 侧 extern 读取。" + nl +
          "#include <chrono>" + nl + nl +
          "uint64_t g_p1_cs_ns[3] = {0, 0, 0}; // 0=inline 1=vars 2=css_compute" + nl +
          "uint64_t g_p1_cs_calls = 0;" + nl + nl +
          "static inline uint64_t p1_now_ns()" + nl + "{" + nl +
          "    using namespace std::chrono;" + nl +
          "    return static_cast<uint64_t>(duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count());" + nl +
          "}" + nl + nl +
          "namespace litehtml" + nl + "{" + nl)
src = src.replace(ANCHOR, PROLOG)

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
