// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-C 决策探针：litehtml「整页重建」到底多贵？
//
// 背景：我们要接 JS。litehtml 的树不是 W3C DOM，唯一入口是 document::createFromString，
// 所以一旦 JS 改 DOM，只能整页重建。这条路成立与否，全看一次「解析+排版+遍历绘制」要多久。
//
// 判据（60fps 单帧预算 16.7 ms）：
//   重建 p95 < 10 ms  → 改一次 DOM 重建一次完全可接受，薄绑定路线成立
//   重建 p95 < 50 ms  → 只能做低频交互（点击换页、展开折叠），不能做动画/连续输入
//   重建 p95 > 50 ms  → 薄绑定路线放弃，必须走真正可变 DOM（libdom + 自写 layout）
//
// 计时段划分（与适配层一一对应）：
//   create  = fun_doc_create  → document::createFromString（gumbo 解析 + CSS 解析 + 建元素树）
//   render  = fun_doc_render  → document::render（样式计算 + 块/行盒排版）
//   draw    = fun_doc_draw    → 遍历树、逐节点回调宿主（此处宿主只计数，不含 D3D11 提交）
//   destroy = fun_doc_destroy → 释放整棵树
//
// 注意：draw 段只反映 litehtml 的树遍历开销，真实管线还要加 T6 脏区提交 + D3D11，
//       那部分与页面结构无关（取决于图元数量），所以不并进这里，单独核算。
//
// 构建：zig build t7c             （Debug，最悲观）
//       zig build t7c -Drelease   （ReleaseSmall，接近出货形态）

#include "fun/canvas.h"

#include <windows.h>

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// ---------------------------------------------------------------------------
// 计时
// ---------------------------------------------------------------------------
static LARGE_INTEGER g_freq;

static double now_s(void)
{
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart / (double)g_freq.QuadPart;
}

#define MAX_ITER 300

typedef struct
{
    double v[MAX_ITER];
    int    n;
} samples;

static void s_add(samples* s, double x)
{
    if (s->n < MAX_ITER) s->v[s->n++] = x;
}

static int cmp_double(const void* a, const void* b)
{
    double x = *(const double*)a;
    double y = *(const double*)b;
    if (x < y) return -1;
    if (x > y) return 1;
    return 0;
}

typedef struct
{
    double p50, p95, mn, mx, mean;
} stat;

static stat s_stat(samples* s)
{
    stat r;
    memset(&r, 0, sizeof(r));
    if (s->n == 0) return r;
    double tmp[MAX_ITER];
    memcpy(tmp, s->v, sizeof(double) * (size_t)s->n);
    qsort(tmp, (size_t)s->n, sizeof(double), cmp_double);
    double sum = 0.0;
    for (int i = 0; i < s->n; i++) sum += tmp[i];
    r.mean = sum / (double)s->n;
    r.mn   = tmp[0];
    r.mx   = tmp[s->n - 1];
    r.p50  = tmp[s->n / 2];
    int i95 = (int)((double)s->n * 0.95);
    if (i95 >= s->n) i95 = s->n - 1;
    r.p95 = tmp[i95];
    return r;
}

// ms 单位打印
static void print_stat(const char* name, stat s)
{
    printf("    %-8s p50 %7.3f  p95 %7.3f  mean %7.3f  min %7.3f  max %7.3f  (ms)\n", name, s.p50 * 1000.0,
           s.p95 * 1000.0, s.mean * 1000.0, s.mn * 1000.0, s.mx * 1000.0);
}

// ---------------------------------------------------------------------------
// 字符串缓冲
// ---------------------------------------------------------------------------
typedef struct
{
    char*  p;
    size_t n;
    size_t cap;
} sbuf;

static void sb_init(sbuf* b)
{
    b->cap = 1024;
    b->n   = 0;
    b->p   = (char*)malloc(b->cap);
    b->p[0] = '\0';
}

static void sb_put(sbuf* b, const char* s)
{
    size_t len = strlen(s);
    if (b->n + len + 1 > b->cap)
    {
        while (b->n + len + 1 > b->cap) b->cap *= 2;
        b->p = (char*)realloc(b->p, b->cap);
    }
    memcpy(b->p + b->n, s, len + 1);
    b->n += len;
}

static void sb_printf(sbuf* b, const char* fmt, ...)
{
    char    tmp[4096];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    sb_put(b, tmp);
}

static void sb_free(sbuf* b)
{
    free(b->p);
    b->p = NULL;
}

// ---------------------------------------------------------------------------
// 宿主回调：只计数 + 返回固定度量，不做任何真实绘制
// ---------------------------------------------------------------------------
static int g_text, g_solid, g_border, g_marker, g_gradient, g_image, g_fonts;

static uintptr_t host_create_font(void* user, const fun_font_desc* d, fun_font_metrics* m)
{
    (void)user;
    g_fonts++;
    float sz = d->size > 0 ? d->size : 16.0f;
    m->font_size   = sz;
    m->height      = sz * 1.35f;
    m->ascent      = sz;
    m->descent     = sz * 0.35f;
    m->x_height    = sz * 0.5f;
    m->ch_width    = sz * 0.5f;
    m->line_height = sz * 1.35f;
    m->sub_shift   = sz * 0.2f;
    m->super_shift = sz * 0.4f;
    m->draw_spaces = 1;
    return (uintptr_t)g_fonts;
}

static void host_delete_font(void* user, uintptr_t font)
{
    (void)user;
    (void)font;
}

// 按码点计数 × 0.5em：真实字体层（DirectWrite）会缓存字形宽度，单次调用成本同阶。
static float host_text_width(void* user, const char* text, uintptr_t font)
{
    (void)user;
    (void)font;
    int n = 0;
    for (const unsigned char* p = (const unsigned char*)text; *p; ++p)
        if ((*p & 0xC0) != 0x80) n++;
    return (float)n * 8.0f;
}

static void host_draw_text(void* user, const char* text, uintptr_t font, fun_color color, fun_rect pos,
                           const fun_clip* clip)
{
    (void)user; (void)text; (void)font; (void)color; (void)pos; (void)clip;
    g_text++;
}

static void host_draw_list_marker(void* user, const fun_list_marker* m, const fun_clip* clip)
{
    (void)user; (void)m; (void)clip;
    g_marker++;
}

static void host_draw_borders(void* user, const fun_borders* b, fun_rect pos, int32_t is_root,
                              const fun_clip* clip)
{
    (void)user; (void)b; (void)pos; (void)is_root; (void)clip;
    g_border++;
}

static void host_draw_solid_fill(void* user, const fun_bg_layer* l, fun_color c, const fun_clip* clip)
{
    (void)user; (void)l; (void)c; (void)clip;
    g_solid++;
}

static void host_draw_gradient(void* user, const fun_bg_layer* l, const fun_gradient* g,
                               const fun_clip* clip)
{
    (void)user; (void)l; (void)g; (void)clip;
    g_gradient++;
}

static uintptr_t host_load_image(void* user, const char* src, const char* base_url, int32_t redraw)
{
    (void)user; (void)src; (void)base_url; (void)redraw;
    return 0;
}

static void host_get_image_size(void* user, uintptr_t id, int32_t* w, int32_t* h)
{
    (void)user; (void)id;
    *w = 0;
    *h = 0;
}

static void host_draw_image(void* user, const fun_bg_layer* l, uintptr_t id, const fun_clip* clip)
{
    (void)user; (void)l; (void)id; (void)clip;
    g_image++;
}

static void host_draw_combo(void* user, fun_rect pos, fun_color c, const fun_clip* clip)
{
    (void)user; (void)pos; (void)c; (void)clip;
}

static void host_draw_check(void* user, fun_rect pos, fun_color c, const fun_clip* clip)
{
    (void)user; (void)pos; (void)c; (void)clip;
}

static float host_pt_to_px(void* user, float pt)
{
    (void)user;
    return pt * 96.0f / 72.0f;
}

static float host_default_font_size(void* user)
{
    (void)user;
    return 16.0f;
}

static const char* host_default_font_name(void* user)
{
    (void)user;
    return "Segoe UI";
}

static void host_get_viewport(void* user, int32_t* w, int32_t* h)
{
    (void)user;
    *w = 1280;
    *h = 800;
}

static void host_get_media(void* user, int32_t* w, int32_t* h, int32_t* bits, int32_t* dpi)
{
    (void)user;
    *w    = 1280;
    *h    = 800;
    *bits = 32;
    *dpi  = 96;
}

static void host_get_language(void* user, char* lang, int32_t lang_cap, char* culture, int32_t culture_cap)
{
    (void)user;
    snprintf(lang, (size_t)lang_cap, "zh");
    snprintf(culture, (size_t)culture_cap, "CN");
}

static int32_t host_transform_text(void* user, char* text, int32_t cap, int32_t kind)
{
    (void)user; (void)kind;
    int32_t n = (int32_t)strlen(text);
    if (n >= cap) n = cap - 1;
    return n;
}

static int32_t host_import_css(void* user, char* out, int32_t out_cap, const char* url, const char* base_url, char* base_out, int32_t base_out_cap)
{
    (void)base_out; (void)base_out_cap;
    (void)user; (void)out; (void)out_cap; (void)url; (void)base_url;
    return 0;
}

static void host_set_caption(void* user, const char* caption)
{
    (void)user; (void)caption;
}

static void host_set_base_url(void* user, const char* url)
{
    (void)user; (void)url;
}

static void host_on_anchor_click(void* user, const char* url)
{
    (void)user; (void)url;
}

static void host_on_mouse_event(void* user, uintptr_t el, int32_t ev)
{
    (void)user; (void)el; (void)ev;
}

static void host_set_cursor(void* user, const char* cursor)
{
    (void)user; (void)cursor;
}

static int32_t host_create_element(void* user, const char* tag, const char* const* keys,
                                   const char* const* vals, int32_t n)
{
    (void)user; (void)tag; (void)keys; (void)vals; (void)n;
    return 0;
}

static void host_init(fun_host* h)
{
    memset(h, 0, sizeof(*h));
    h->create_font           = host_create_font;
    h->delete_font           = host_delete_font;
    h->text_width            = host_text_width;
    h->draw_text             = host_draw_text;
    h->draw_list_marker      = host_draw_list_marker;
    h->draw_borders          = host_draw_borders;
    h->draw_solid_fill       = host_draw_solid_fill;
    h->draw_gradient         = host_draw_gradient;
    h->load_image            = host_load_image;
    h->get_image_size        = host_get_image_size;
    h->draw_image            = host_draw_image;
    h->draw_combobox_marker  = host_draw_combo;
    h->draw_checkbox_marker  = host_draw_check;
    h->pt_to_px              = host_pt_to_px;
    h->get_default_font_size = host_default_font_size;
    h->get_default_font_name = host_default_font_name;
    h->get_viewport          = host_get_viewport;
    h->get_media_features    = host_get_media;
    h->get_language          = host_get_language;
    h->transform_text        = host_transform_text;
    h->import_css            = host_import_css;
    h->set_caption           = host_set_caption;
    h->set_base_url          = host_set_base_url;
    h->on_anchor_click       = host_on_anchor_click;
    h->on_mouse_event        = host_on_mouse_event;
    h->set_cursor            = host_set_cursor;
    h->create_element        = host_create_element;
}

// ---------------------------------------------------------------------------
// 造页面：按 blocks 数量线性放大，结构接近真实文章页（含 CSS 表、表格、列表、链接）
// ---------------------------------------------------------------------------
static void build_page(sbuf* b, int blocks)
{
    sb_printf(b,
              "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>rebuild probe</title><style>"
              "body{margin:0;background:#12121a;color:#dddddd;font-family:\"Segoe UI\";font-size:16px}"
              "header{background:#1b1b26;padding:10px 16px;border-bottom:1px solid #333333}"
              "nav a{color:#8ab4ff;margin-right:14px;text-decoration:none}"
              "h1{font-size:30px;margin:20px 0 10px 0}"
              "h2{font-size:20px;margin:16px 0 8px 0;color:#cccccc}"
              "p{margin:0 0 12px 0;line-height:1.6}"
              ".card{background:#1e1e28;border:1px solid #3a6df0;border-radius:8px;padding:12px;margin:0 0 14px 0}"
              "table{border-collapse:collapse;margin:0 0 16px 0}"
              "td,th{border:1px solid #444444;padding:5px 10px}"
              "li{margin:2px 0}"
              "footer{color:#888888;padding:12px 16px}"
              "</style></head><body>");

    sb_put(b, "<header><nav>");
    for (int i = 0; i < 6; i++) sb_printf(b, "<a href=\"#n%d\">栏目 %d</a>", i, i + 1);
    sb_put(b, "</nav></header>");
    sb_put(b, "<main style=\"padding:0 16px\">");
    sb_put(b, "<h1>整页重建成本实测</h1>");

    for (int i = 0; i < blocks; i++)
    {
        switch (i % 5)
        {
        case 0:
            sb_printf(b,
                      "<p>第 %d 段：这是一段用来占位的正文，混合中文与 Latin words to exercise the line breaker，"
                      "长度足够折成两三行，这样才能把行盒排版的成本量出来。</p>",
                      i + 1);
            break;
        case 1:
            sb_printf(b,
                      "<p>第 %d 段：这一段带 <b>粗体</b>、<i>斜体</i>、<code>等宽</code> 和 <a href=\"#l%d\">链接</a>，"
                      "用来覆盖内联样式的样式计算路径。</p>",
                      i + 1, i);
            break;
        case 2:
            sb_printf(b,
                      "<div class=\"card\"><h2>卡片 %d</h2><p>卡片里的段落，带圆角和边框，用来测背景层与边框的分段绘制。</p></div>",
                      i + 1);
            break;
        case 3:
            sb_printf(b, "<h2>小节 %d</h2><p>小节下面的正文，同样要够长才能折行。</p>", i + 1);
            break;
        default:
            sb_printf(b,
                      "<blockquote style=\"margin:0 0 12px 0;padding-left:12px;border-left:3px solid #3a6df0\">"
                      "引用 %d：一段引用文本，用于覆盖左外边线与左边框的组合。</blockquote>",
                      i + 1);
            break;
        }
    }

    sb_put(b, "<ul>");
    for (int i = 0; i < blocks; i++) sb_printf(b, "<li>列表项 %d</li>", i + 1);
    sb_put(b, "</ul>");

    sb_put(b, "<table><tr><th>列 A</th><th>列 B</th><th>列 C</th><th>列 D</th></tr>");
    for (int r = 0; r < 6; r++)
        sb_printf(b, "<tr><td>r%d-a</td><td>r%d-b</td><td>r%d-c</td><td>r%d-d</td></tr>", r, r, r, r);
    sb_put(b, "</table>");

    sb_put(b, "</main><footer>页脚 · 探针生成</footer></body></html>");
}

// ---------------------------------------------------------------------------
// 单个尺寸的测量
// ---------------------------------------------------------------------------
static void run_case(const char* label, int blocks, int iters)
{
    sbuf page;
    sb_init(&page);
    build_page(&page, blocks);

    printf("\n== %s · %d 个块 · HTML %.1f KB · 视口 1280x800 ==\n", label, blocks, (double)page.n / 1024.0);

    fun_host host;
    host_init(&host);
    void* canvas = fun_canvas_create(&host);
    if (!canvas)
    {
        printf("    FAIL: canvas_create\n");
        sb_free(&page);
        return;
    }
    fun_canvas_set_viewport(canvas, 1280, 800);

    samples s_create, s_render, s_draw, s_destroy, s_total;

    memset(&s_create, 0, sizeof(s_create));
    memset(&s_render, 0, sizeof(s_render));
    memset(&s_draw, 0, sizeof(s_draw));
    memset(&s_destroy, 0, sizeof(s_destroy));
    memset(&s_total, 0, sizeof(s_total));

    float height = 0.0f;
    int   ok     = 0;

    // 第 0 次当预热丢掉（首次会分配一堆内部池，不代表稳态）
    for (int i = 0; i <= iters; i++)
    {
        double t0 = now_s();
        void*  doc = fun_doc_create(canvas, page.p, (int32_t)page.n);
        double t1 = now_s();
        if (!doc) break;
        float h = fun_doc_render(doc, 1280);
        double t2 = now_s();
        g_text = g_solid = g_border = g_marker = g_gradient = g_image = g_fonts = 0;
        fun_doc_draw(doc, 0, 0, NULL);
        double t3 = now_s();
        fun_doc_destroy(doc);
        double t4 = now_s();

        if (i == 0)
        {
            height = h;
            continue;
        }
        s_add(&s_create, t1 - t0);
        s_add(&s_render, t2 - t1);
        s_add(&s_draw, t3 - t2);
        s_add(&s_destroy, t4 - t3);
        s_add(&s_total, t4 - t0);
        ok++;
    }

    printf("    排版后页高 %.1f px · 有效样本 %d · 末次回调 text=%d fill=%d border=%d marker=%d fonts=%d\n", height,
           ok, g_text, g_solid, g_border, g_marker, g_fonts);

    if (ok > 0)
    {
        stat sc = s_stat(&s_create), sr = s_stat(&s_render), sd = s_stat(&s_draw), sx = s_stat(&s_destroy),
             st = s_stat(&s_total);
        print_stat("create", sc);
        print_stat("render", sr);
        print_stat("draw", sd);
        print_stat("destroy", sx);
        print_stat("TOTAL", st);
        printf("    → 单次重建 p50 %.2f ms / p95 %.2f ms → %s\n", st.p50 * 1000.0, st.p95 * 1000.0,
               st.p95 * 1000.0 < 10.0   ? "可接受（60fps 内）"
               : st.p95 * 1000.0 < 50.0 ? "只够低频交互"
                                        : "不可接受，薄绑定路线走不通");
    }

    // 附加：同一文档反复 render（= 不改树、只重排），看排版本身占多少
    {
        void* doc = fun_doc_create(canvas, page.p, (int32_t)page.n);
        if (doc)
        {
            samples s_relayout;
            memset(&s_relayout, 0, sizeof(s_relayout));
            for (int i = 0; i < 20; i++)
            {
                fun_doc_render(doc, 1280); // 预热
            }
            for (int i = 0; i < 20; i++)
            {
                double a = now_s();
                fun_doc_render(doc, 1280);
                s_add(&s_relayout, now_s() - a);
            }
            stat srl = s_stat(&s_relayout);
            printf("    （参照）仅重排 render p50 %.3f ms / p95 %.3f ms\n", srl.p50 * 1000.0, srl.p95 * 1000.0);
            fun_doc_destroy(doc);
        }
    }

    fun_canvas_destroy(canvas);
    sb_free(&page);
}

int main(void)
{
    QueryPerformanceFrequency(&g_freq);
    printf("T7-C 整页重建耗时实测（litehtml %s）\n", "third_party @ 646872a4");
    printf("计时源 QueryPerformanceCounter，频率 %lld Hz\n", (long long)g_freq.QuadPart);

    run_case("S 小页面", 8, 60);
    run_case("M 中等页面", 60, 40);
    run_case("L 大页面", 240, 20);

    printf("\nRESULT: OK\n");
    return 0;
}
