// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 只给「解析阶段对照实验」用的 gumbo 薄壳。不改上游，也不进产品路径。
//!
//! 目的：把 `fun_doc_create`（litehtml 的 createFromString）拆成
//!   A「纯 gumbo 解析」   = 词法 + 建 Gumbo 树
//!   B「createFromString」= A + litehtml 建元素树（含样式表收集、adapter 回调）
//! 两个数一比，就知道 111 ms（42 KB）该往哪儿优化。

#include "gumbo.h"

extern "C" {

void* fun_probe_gumbo(const char* html)
{
    if (!html) return nullptr;
    return static_cast<void*>(gumbo_parse(html));
}

void fun_probe_gumbo_free(void* out)
{
    if (!out) return;
    gumbo_destroy_output(&kGumboDefaultOptions, static_cast<GumboOutput*>(out));
}

static int count_nodes(const GumboNode* n)
{
    if (!n) return 0;
    int c = 0;
    const GumboVector* kids = nullptr;
    switch (n->type)
    {
    case GUMBO_NODE_DOCUMENT:
        kids = &n->v.document.children;
        break;
    case GUMBO_NODE_ELEMENT:
        c = 1;
        kids = &n->v.element.children;
        break;
    case GUMBO_NODE_TEMPLATE:
        c = 1;
        kids = &n->v.element.children;
        break;
    default:
        return 0;
    }
    for (unsigned i = 0; i < kids->length; ++i)
        c += count_nodes(static_cast<const GumboNode*>(kids->data[i]));
    return c;
}

/// 数元素节点（不含文本/注释），用来把「耗时」归一成「每节点多少钱」。
int fun_probe_gumbo_elements(void* out)
{
    if (!out) return 0;
    return count_nodes(static_cast<GumboOutput*>(out)->root);
}

} // extern "C"
