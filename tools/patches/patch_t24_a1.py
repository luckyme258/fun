# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""一轮干两件事：

A) [phase2] 收尾：把埋点挪到真实入口。
   实测发现 gumbo 在 document.cpp 的 createFromString 内部直接调 gumbo_parse_with_options，
   而我们原来埋在 append_children_from_string（那是 JS 改 DOM 的路径）——所以永远 0。
   现在：document.cpp 里量 gumbo_parse_with_options；adapter 的 fun_doc_create 里量
   createFromString 全程 + 数 create_element 次数。

B) T24-A1 视口优先光栅：paint 期间屏幕外整行字形不做光栅化（只推进笔位，宽度走 advOf），
   并记 pending 计数。可视带用模块级全局（正文 TextSystem 是 host.zig 按字体族现建的，
   按实例设置会漏）。不降超采样倍数。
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


def rep(src, old, new, tag, count=1):
    n = src.count(old)
    if n != count:
        print("FAIL[%s]: 命中 %d（期望 %d）" % (tag, n, count))
        sys.exit(1)
    print("ok[%s] x%d" % (tag, count))
    return src.replace(old, new)


# ============ 1) document.cpp：gumbo 真入口计时 ============
P = ROOT + r"\third_party\litehtml\src\document.cpp"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
L = lambda xs: nl.join(xs) + nl

s = rep(
    s,
    L(["uint64_t fun_stat_layout_n      = 0; // document::render 次数"]),
    L([
        "uint64_t fun_stat_layout_n      = 0; // document::render 次数",
        "uint64_t fun_stat_gumbo_ns      = 0; // 累计 gumbo_parse_with_options（真入口）",
        "uint64_t fun_stat_create_ns     = 0; // 累计 document::createFromString 全程",
    ]),
    "doc.globals",
)

s = rep(
    s,
    L(["    fun_stat_layout_n    = 0;"]),
    L([
        "    fun_stat_layout_n    = 0;",
        "    fun_stat_gumbo_ns    = 0;",
        "    fun_stat_create_ns   = 0;",
    ]),
    "doc.reset",
)

# gumbo 调用点两处的缩进不同：按「去掉缩进后以它开头」包一层，保留原缩进
_out = []
_hit = 0
for _ln in s.split(nl):
    if _ln.strip().startswith("GumboOutput* output = gumbo_parse_with_options("):
        _ind = _ln[: len(_ln) - len(_ln.lstrip())]
        _out.append(_ind + "const uint64_t t_gumbo = fun_now_ns();")
        _out.append(_ln)
        _out.append(_ind + "fun_stat_gumbo_ns += fun_now_ns() - t_gumbo;")
        _hit += 1
    else:
        _out.append(_ln)
if _hit < 1:
    print("FAIL[doc.gumbo]: 一处都没找到")
    sys.exit(1)
s = nl.join(_out)
print("ok[doc.gumbo] x%d" % _hit)
save(P, s)

# ============ 2) canvas.h：新增两个 getter ============
P = ROOT + r"\include\fun\canvas.h"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
s = rep(
    s,
    "uint64_t fun_stat_parse_ns_get(void);",
    "uint64_t fun_stat_parse_ns_get(void);" + nl
    + "uint64_t fun_stat_gumbo_ns_get(void);" + nl
    + "uint64_t fun_stat_create_ns_get(void);",
    "canvas.getters",
)
save(P, s)

# ============ 3) adapter：createFromString 全程 + 元素数 ============
P = ROOT + r"\src\platform\litehtml_adapter.cpp"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
L = lambda xs: nl.join(xs) + nl

s = rep(
    s,
    L(["uint64_t fun_stat_dom_n_get(void) { return fun_stat_dom_n; }"]),
    L([
        "uint64_t fun_stat_dom_n_get(void) { return fun_stat_dom_n; }",
        "uint64_t fun_stat_gumbo_ns_get(void) { return fun_stat_gumbo_ns; }",
        "uint64_t fun_stat_create_ns_get(void) { return fun_stat_create_ns; }",
    ]),
    "adapter.getters",
)

s = rep(
    s,
    "extern uint64_t fun_stat_parse_ns;",
    "extern uint64_t fun_stat_parse_ns;" + nl
    + "extern uint64_t fun_stat_gumbo_ns;" + nl
    + "extern uint64_t fun_stat_create_ns;",
    "adapter.externs",
)

s = rep(
    s,
    "    auto doc = litehtml::document::createFromString(src, static_cast<zig_canvas*>(canvas));",
    L([
        "    // T24-0：[phase2] 的真实入口在这里 —— gumbo 是 createFromString 内部直接调的，",
        "    // 原来埋在 append_children_from_string（JS 改 DOM 那条路）所以永远是 0。",
        "    g_calls_create_element = 0;",
        "    const uint64_t t_create0 = fun_adapter_now_ns();",
        "    auto doc = litehtml::document::createFromString(src, static_cast<zig_canvas*>(canvas));",
        "    fun_stat_create_ns += fun_adapter_now_ns() - t_create0;",
        "    fun_stat_dom_n += static_cast<uint64_t>(g_calls_create_element);",
    ])[: -len(nl)],
    "adapter.create",
)

s = rep(
    s,
    'extern "C" void fun_dbg_reset_calls()',
    L([
        "// 适配层自己的一份 now()（document.cpp 里的 fun_now_ns 不在这个编译单元可见）",
        "static inline uint64_t fun_adapter_now_ns()",
        "{",
        "    using namespace std::chrono;",
        "    return static_cast<uint64_t>(duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count());",
        "}",
        "",
        'extern "C" void fun_dbg_reset_calls()',
    ])[: -len(nl)],
    "adapter.now",
)
save(P, s)

# ============ 4) text.zig：A1 视口优先光栅 ============
P = ROOT + r"\src\gfx\text.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
L = lambda xs: nl.join(xs) + nl

s = rep(
    s,
    L(["/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）"]),
    L([
        "/// T24-A1 可视带（画布坐标，模块级 —— 正文的 TextSystem 是 host.zig 按字体族现建的，",
        "/// 按实例设置会漏掉正文）。paint 期间屏幕外的整行不做光栅化。",
        "pub var g_vis_on: bool = false;",
        "pub var g_vis_y0: f32 = 0;",
        "pub var g_vis_y1: f32 = 0;",
        "/// A1 记下「这一帧没画、等下次需要时再说」的字形个数",
        "pub var g_pending_n: usize = 0;",
        "",
        "pub fn setVisibleBand(y0: f32, y1: f32) void {",
        "    g_vis_y0 = y0;",
        "    g_vis_y1 = y1;",
        "    g_vis_on = true;",
        "}",
        "",
        "pub fn clearVisibleBand() void {",
        "    g_vis_on = false;",
        "}",
        "",
        "pub fn resetPending() void {",
        "    g_pending_n = 0;",
        "}",
        "",
        "/// T24-E 断言开关：0=未知 / 1=开 / 2=关（只读一次环境变量）",
    ]),
    "text.band",
)

s = rep(
    s,
    L(["    /// T24-E：只为「这个字有多宽」服务。主字体走 DWrite 设计单位，回退链走 GDI 度量，"]),
    L([
        "    /// T24-A1：这一行在不在可视带里（用整行盒判，部分露出的行照画）。",
        "    fn lineOffscreen(self: *TextSystem, baseline: f32) bool {",
        "        if (!g_vis_on) return false;",
        "        const top = baseline - self.face.ascent();",
        "        const bot = baseline + (self.face.lineHeight() - self.face.ascent());",
        "        return bot < g_vis_y0 or top > g_vis_y1;",
        "    }",
        "",
        "    /// T24-E：只为「这个字有多宽」服务。主字体走 DWrite 设计单位，回退链走 GDI 度量，",
    ]),
    "text.offscreen",
)

s = rep(
    s,
    L([
        "        var pen = x;",
        "        var i: usize = 0;",
        "        while (i < n) : (i += 1) {",
        "            const cp = cps[i];",
        "            const c = self.cellFor(cp) catch continue;",
    ]),
    L([
        "        // T24-A1：屏幕外的整行不做光栅化 —— 只推进笔位（宽度走 advOf，与 c.adv 同源），",
        "        // 等滚动把它带进可视带，下一次 paint 自然会画它。",
        "        const off = self.lineOffscreen(baseline);",
        "",
        "        var pen = x;",
        "        var i: usize = 0;",
        "        while (i < n) : (i += 1) {",
        "            const cp = cps[i];",
        "            if (off and cp != ' ') {",
        "                g_pending_n += 1;",
        "                pen += self.advOf(cp);",
        "                continue;",
        "            }",
        "            const c = self.cellFor(cp) catch continue;",
    ]),
    "text.appendRun",
)
save(P, s)

# ============ 5) page.zig：[phase2] 改成真实入口的三段 ============
P = ROOT + r"\src\page\page.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
L = lambda xs: nl.join(xs) + nl

s = rep(
    s,
    L([
        '            std.debug.print("[phase2] gumbo+create_node={d:.1} rebuild={d:.1} ms elems={d}\\n", .{',
        "                nsToMs(@intCast(zf.fun_stat_parse_ns_get())),",
        "                nsToMs(@intCast(zf.fun_stat_rebuild_ns_get())),",
        "                zf.fun_stat_dom_n_get(),",
        "            });",
    ]),
    L([
        "            // 真实入口（T24-0 修正，见 §4-J）：gumbo 由 createFromString 内部直接调，",
        "            // append_children_from_string 是 JS 改 DOM 那条路，量它永远是 0。",
        '            std.debug.print("[phase2] gumbo={d:.1} create={d:.1} ms elems={d}\\n", .{',
        "                nsToMs(@intCast(zf.fun_stat_gumbo_ns_get())),",
        "                nsToMs(@intCast(zf.fun_stat_create_ns_get())),",
        "                zf.fun_stat_dom_n_get(),",
        "            });",
    ]),
    "page.phase2",
)
save(P, s)

# ============ 6) main.zig：装/卸可视带 + 打 pending ============
P = ROOT + r"\src\main.zig"
s = load(P)
nl = "\r\n" if "\r\n" in s else "\n"
L = lambda xs: nl.join(xs) + nl

s = rep(
    s,
    L([
        "fn paintFull(s: *State) void {",
        "    defer markTtfp(s); // T24-0：整帧（含内容）贴完就是「可读」",
    ]),
    L([
        "fn paintFull(s: *State) void {",
        "    defer markTtfp(s); // T24-0：整帧（含内容）贴完就是「可读」",
        "    // T24-A1：整帧重画时按可视带裁掉屏幕外的字形，只光栅化看得见的那几行",
        "    text.setVisibleBand(@floatFromInt(s.host.content_top), @floatFromInt(canvas_h));",
        "    text.resetPending();",
        "    defer text.clearVisibleBand();",
    ]),
    "main.paintFull.band",
)

s = rep(
    s,
    L([
        "    s.list.reset(bg_page);",
        "    paintContent(s);",
        "    paintChrome(s);",
    ]),
    L([
        "    s.list.reset(bg_page);",
        "    paintContent(s);",
        "    if (s.frame_trace and text.g_pending_n > 0)",
        '        std.debug.print("[pending] n={d}（屏幕外，未光栅化）\\n", .{text.g_pending_n});',
        "    paintChrome(s);",
    ]),
    "main.paintFull.pending",
)
save(P, s)

print("done")
