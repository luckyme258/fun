// T7-D 探针：litehtml 的树改了之后，重排到底认不认？
//
// 背景（见 docs/T7-JS支持路线评估.md）：
//   整页重建 16–189 ms 已被否决；同一棵树纯重排只要 0.81 / 5.28 / 20.50 ms。
//   于是路线改成「改节点 + 重排」（A′）。但那条路的全部前提是——
//   **改完树，render 真的会按新树排版**。这一条没验过，本探针就验它。
//
// 四组用例：
//   ① 改文本   zigfly_node_set_html(p, 新文字, replace=1)      → textContent
//   ② 改样式   zigfly_node_set_attr(p, "style", ...)           → 属性变化
//   ③ 追加     zigfly_node_set_html(div, 新段落, replace=0)     → appendChild
//   ④ 清空     zigfly_node_set_html(div, "", replace=1)         → removeChild / innerHTML=""
//
// 每组都验三件事，全部用数字，不靠看：
//   a. 页高变了没有（改动方不影响高度就不该变）
//   b. 绘制指令流变了没有，变在哪几行、多大矩形内、改动区之外是否完全没动
//   c. layout_generation 有没有自增（证伪「测到的是缓存」）
//
// 对账粒度说明：这里比的是**绘制指令流**（text/fill/border/marker 的精确矩形 + 内容哈希），
// 不是 D3D11 回读的像素。像素级对账要接 T4 光栅器与 T3 离屏，属于 T7-B/T7-C 的活；
// 本层要回答的是「布局与树认不认改动」，指令级已经能证死，且坐标是精确值不是估算。
//
// 构建：zig build t7d             （Debug）
//       zig build t7d -Drelease   （ReleaseSmall，看真实重排成本）

#include "zigfly/canvas.h"

#include <windows.h>

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

// ---------------------------------------------------------------------------
// 计时
// ---------------------------------------------------------------------------
static LARGE_INTEGER g_freq;

static double now_ms(void)
{
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1000.0 / (double)g_freq.QuadPart;
}

// ---------------------------------------------------------------------------
// 绘制指令记录
// ---------------------------------------------------------------------------
enum
{
    K_TEXT = 0,
    K_FILL = 1,
    K_BORDER = 2,
    K_MARKER = 3,
    K_GRAD = 4,
    K_IMAGE = 5,
    K_COUNT = 6
};

typedef struct
{
    int      kind;
    float    x, y, w, h;
    uint32_t sig;    // 文本取内容哈希，填充/边框取颜色哈希
    char     txt[40]; // 文本片段（截断），用于子串查找；litehtml 会把一段文字拆成多条
} cmd;

#define MAX_CMD 16384

typedef struct
{
    cmd    c[MAX_CMD];
    int    n;
    float  height;
    uint64_t gen;
} snap;

static cmd g_cmd[MAX_CMD];
static int g_ncmd;

static snap g_a, g_b;

static uint32_t fnv1a(const char* s)
{
    uint32_t h = 2166136261u;
    for (const unsigned char* p = (const unsigned char*)s; *p; ++p)
    {
        h ^= *p;
        h *= 16777619u;
    }
    return h;
}

static void rec_push(int kind, float x, float y, float w, float h, uint32_t sig)
{
    if (g_ncmd >= MAX_CMD) return;
    cmd* c = &g_cmd[g_ncmd++];
    c->kind = kind;
    c->x    = x;
    c->y    = y;
    c->w    = w;
    c->h    = h;
    c->sig  = sig;
    c->txt[0] = '\0';
}

// ---------------------------------------------------------------------------
// 宿主回调：记录指令流，不做真实绘制
// ---------------------------------------------------------------------------
static int g_fonts;

static uintptr_t host_create_font(void* user, const zigfly_font_desc* d, zigfly_font_metrics* m)
{
    (void)user;
    g_fonts++;
    float sz       = d->size > 0 ? d->size : 16.0f;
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

static float host_text_width(void* user, const char* text, uintptr_t font)
{
    (void)user;
    (void)font;
    int n = 0;
    for (const unsigned char* p = (const unsigned char*)text; *p; ++p)
        if ((*p & 0xC0) != 0x80) n++;
    return (float)n * 8.0f;
}

static void host_draw_text(void* user, const char* text, uintptr_t font, zigfly_color color, zigfly_rect pos,
                           const zigfly_clip* clip)
{
    (void)user; (void)font; (void)color; (void)clip;
    rec_push(K_TEXT, (float)pos.x, (float)pos.y, (float)pos.w, (float)pos.h, fnv1a(text));
    if (g_ncmd > 0) strncpy(g_cmd[g_ncmd - 1].txt, text, sizeof(g_cmd[0].txt) - 1);
}

static void host_draw_list_marker(void* user, const zigfly_list_marker* m, const zigfly_clip* clip)
{
    (void)user; (void)clip;
    rec_push(K_MARKER, (float)m->pos.x, (float)m->pos.y, (float)m->pos.w, (float)m->pos.h, 0);
}

static void host_draw_borders(void* user, const zigfly_borders* b, zigfly_rect pos, int32_t is_root,
                              const zigfly_clip* clip)
{
    (void)user; (void)is_root; (void)clip;
    uint32_t sig = ((uint32_t)b->top.color.r << 24) | ((uint32_t)b->top.color.g << 16) |
                   ((uint32_t)b->top.color.b << 8) | (uint32_t)(b->top.width * 4.0f);
    rec_push(K_BORDER, (float)pos.x, (float)pos.y, (float)pos.w, (float)pos.h, sig);
}

static void host_draw_solid_fill(void* user, const zigfly_bg_layer* l, zigfly_color c, const zigfly_clip* clip)
{
    (void)user; (void)clip;
    uint32_t sig = ((uint32_t)c.r << 24) | ((uint32_t)c.g << 16) | ((uint32_t)c.b << 8) | (uint32_t)c.a;
    rec_push(K_FILL, (float)l->border_box.x, (float)l->border_box.y, (float)l->border_box.w, (float)l->border_box.h,
             sig);
}

static void host_draw_gradient(void* user, const zigfly_bg_layer* l, const zigfly_gradient* g,
                               const zigfly_clip* clip)
{
    (void)user; (void)g; (void)clip;
    rec_push(K_GRAD, (float)l->border_box.x, (float)l->border_box.y, (float)l->border_box.w,
             (float)l->border_box.h, 0);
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

static void host_draw_image(void* user, const zigfly_bg_layer* l, uintptr_t id, const zigfly_clip* clip)
{
    (void)user; (void)id; (void)clip;
    rec_push(K_IMAGE, (float)l->border_box.x, (float)l->border_box.y, (float)l->border_box.w,
             (float)l->border_box.h, 0);
}

static void host_draw_combo(void* user, zigfly_rect pos, zigfly_color c, const zigfly_clip* clip)
{
    (void)user; (void)pos; (void)c; (void)clip;
}

static void host_draw_check(void* user, zigfly_rect pos, zigfly_color c, const zigfly_clip* clip)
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
    *w = 800;
    *h = 600;
}

static void host_get_media(void* user, int32_t* w, int32_t* h, int32_t* bits, int32_t* dpi)
{
    (void)user;
    *w    = 800;
    *h    = 600;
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

static int32_t host_import_css(void* user, char* out, int32_t out_cap, const char* url, const char* base_url)
{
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

static void host_init(zigfly_host* h)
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
// 拍快照：render 一次 + draw 一次，把指令流存下来
// ---------------------------------------------------------------------------
static void snapshot(void* doc, snap* out)
{
    g_ncmd  = 0;
    out->height = zigfly_doc_render(doc, 800);
    zigfly_doc_draw(doc, 0, 0, NULL);
    out->n   = g_ncmd < MAX_CMD ? g_ncmd : MAX_CMD;
    memcpy(out->c, g_cmd, sizeof(cmd) * (size_t)out->n);
    out->gen = zigfly_doc_layout_generation(doc);
}

// 分段测：重排 / 全页绘制（无裁剪）/ 视口裁剪绘制，三者分开计时。
// 真实管线画的是视口，不是整页——长页面上这两者差一个数量级，混在一起会把结论带偏。
static void measure(void* doc, snap* out, double* t_render, double* t_draw_full, double* t_draw_clip)
{
    g_ncmd = 0;
    double a = now_ms();
    out->height = zigfly_doc_render(doc, 800);
    double b = now_ms();
    zigfly_doc_draw(doc, 0, 0, NULL);
    double c = now_ms();

    out->n = g_ncmd < MAX_CMD ? g_ncmd : MAX_CMD;
    memcpy(out->c, g_cmd, sizeof(cmd) * (size_t)out->n);
    out->gen = zigfly_doc_layout_generation(doc);

    g_ncmd = 0;
    zigfly_rect clip = {0, 0, 800, 600};
    zigfly_doc_draw(doc, 0, 0, &clip);
    double d = now_ms();

    if (t_render) *t_render = b - a;
    if (t_draw_full) *t_draw_full = c - b;
    if (t_draw_clip) *t_draw_clip = d - c;
}

// ---------------------------------------------------------------------------
// 对账
// ---------------------------------------------------------------------------
typedef struct
{
    int   n_diff;
    int   prefix_same; // 从头开始连续相同的条数
    int   suffix_same; // 从尾开始连续相同的条数
    float bx0, by0, bx1, by1; // 差异指令的包围盒
    int   kind_diff[K_COUNT];
    int   kind_total_a[K_COUNT];
    int   kind_total_b[K_COUNT];
} diff_result;

static int cmd_eq(const cmd* a, const cmd* b)
{
    return a->kind == b->kind && a->sig == b->sig && a->x == b->x && a->y == b->y && a->w == b->w &&
           a->h == b->h;
}

static void diff_snaps(const snap* a, const snap* b, diff_result* r)
{
    memset(r, 0, sizeof(*r));
    r->bx0 = 1e9f;
    r->by0 = 1e9f;
    r->bx1 = -1e9f;
    r->by1 = -1e9f;

    for (int i = 0; i < a->n; i++) r->kind_total_a[a->c[i].kind]++;
    for (int i = 0; i < b->n; i++) r->kind_total_b[b->c[i].kind]++;

    int n = a->n < b->n ? a->n : b->n;
    for (int i = 0; i < n; i++)
    {
        if (!cmd_eq(&a->c[i], &b->c[i]))
        {
            r->n_diff++;
            r->kind_diff[a->c[i].kind]++;
            const cmd* c = &b->c[i];
            if (c->x < r->bx0) r->bx0 = c->x;
            if (c->y < r->by0) r->by0 = c->y;
            if (c->x + c->w > r->bx1) r->bx1 = c->x + c->w;
            if (c->y + c->h > r->by1) r->by1 = c->y + c->h;
        }
    }
    r->n_diff += abs(a->n - b->n); // 条数不一样，多/少的也算差异

    while (r->prefix_same < n && cmd_eq(&a->c[r->prefix_same], &b->c[r->prefix_same])) r->prefix_same++;
    while (r->suffix_same < n - r->prefix_same &&
           cmd_eq(&a->c[a->n - 1 - r->suffix_same], &b->c[b->n - 1 - r->suffix_same]))
        r->suffix_same++;
}

static const char* k_kind_name[K_COUNT] = {"text", "fill", "border", "marker", "grad", "image"};

// 某段文字在快照里还在不在（按子串找）。
// 不能用整串哈希：litehtml 会把一段文字拆成多条 text 指令（按空白/断行切），
// 也不该用「前缀指令相同」：body 背景填充覆盖整个页高，页高一变第 0 条指令必变。
static int text_contains(const snap* s, const char* needle)
{
    for (int i = 0; i < s->n; i++)
        if (s->c[i].kind == K_TEXT && s->c[i].txt[0] && strstr(s->c[i].txt, needle)) return 1;
    return 0;
}

static void print_diff(const diff_result* r)
{
    printf("    指令条数 %d → %d（差 %+d）\n", r->kind_total_a[0] + r->kind_total_a[1] + r->kind_total_a[2] +
                                                 r->kind_total_a[3] + r->kind_total_a[4] + r->kind_total_a[5],
           r->kind_total_b[0] + r->kind_total_b[1] + r->kind_total_b[2] + r->kind_total_b[3] +
               r->kind_total_b[4] + r->kind_total_b[5],
           (r->kind_total_b[0] + r->kind_total_b[1] + r->kind_total_b[2] + r->kind_total_b[3] +
            r->kind_total_b[4] + r->kind_total_b[5]) -
               (r->kind_total_a[0] + r->kind_total_a[1] + r->kind_total_a[2] + r->kind_total_a[3] +
                r->kind_total_a[4] + r->kind_total_a[5]));
    printf("    逐条比较：不同 %d 条 · 前缀相同 %d 条 · 后缀相同 %d 条\n", r->n_diff, r->prefix_same,
           r->suffix_same);
    if (r->n_diff > 0)
        printf("    差异包围盒：x %.1f..%.1f · y %.1f..%.1f\n", r->bx0, r->bx1, r->by0, r->by1);
    for (int k = 0; k < K_COUNT; k++)
        if (r->kind_total_a[k] || r->kind_total_b[k])
            printf("      %-6s %4d → %4d（改动 %d 条）\n", k_kind_name[k], r->kind_total_a[k], r->kind_total_b[k],
                   r->kind_diff[k]);
}

// ---------------------------------------------------------------------------
// 主流程
// ---------------------------------------------------------------------------
static const char* kHtml =
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>mutate</title>"
    "<style>"
    "body{margin:0;background:#101014;color:#e6e6e6;font-size:16px}"
    "div{padding:8px}"
    "p{margin:0 0 8px 0}"
    "</style></head><body>"
    "<div id=\"box\">"
    "<p id=\"p1\">ALPHA 第一段原文</p>"
    "<p id=\"p2\" style=\"background:#202028\">BRAVO 第二段背景</p>"
    "</div>"
    "<div id=\"tail\">"
    "<p>TAIL 尾段内容</p>"
    "</div>"
    "</body></html>";

static int g_pass, g_fail;

static void check(const char* what, int ok, const char* detail)
{
    printf("    [%s] %s%s%s\n", ok ? "PASS" : "FAIL", what, detail ? "  ·  " : "", detail ? detail : "");
    if (ok) g_pass++; else g_fail++;
}

// ---------------------------------------------------------------------------
// 大页面：验证「改树 + 重排」在真实体量下还成不成立
// ---------------------------------------------------------------------------
typedef struct
{
    char*  p;
    size_t n;
    size_t cap;
} sbuf;

static void sb_init(sbuf* b)
{
    b->cap  = 1024;
    b->n    = 0;
    b->p    = (char*)malloc(b->cap);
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
    char    tmp[2048];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    sb_put(b, tmp);
}

static void build_big_page(sbuf* b, int blocks)
{
    sb_put(b,
           "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>big</title><style>"
           "body{margin:0;background:#12121a;color:#ddd;font-size:16px}"
           "p{margin:0 0 12px 0;line-height:1.6}"
           ".card{background:#1e1e28;border:1px solid #3a6df0;border-radius:8px;padding:12px;margin:0 0 14px 0}"
           "li{margin:2px 0}"
           "</style></head><body><div id=\"main\" style=\"padding:0 16px\">");
    for (int i = 0; i < blocks; i++)
    {
        if (i % 4 == 0)
            sb_printf(b, "<p>第 %d 段正文，混合中文与 Latin words for the line breaker，够长才能折成两三行。</p>",
                      i + 1);
        else if (i % 4 == 1)
            sb_printf(b, "<div class=\"card\"><p>卡片 %d 里的段落文本。</p></div>", i + 1);
        else
            sb_printf(b, "<p>第 %d 段：带 <b>粗体</b> 与 <a href=\"#x%d\">链接</a> 的正文。</p>", i + 1, i);
    }
    sb_put(b, "<ul>");
    for (int i = 0; i < blocks; i++) sb_printf(b, "<li>列表项 %d</li>", i + 1);
    sb_put(b, "</ul></div></body></html>");
}

int main(void)
{
    QueryPerformanceFrequency(&g_freq);

    zigfly_host host;
    host_init(&host);

    void* canvas = zigfly_canvas_create(&host);
    if (!canvas)
    {
        printf("FAIL: canvas_create\n");
        return 1;
    }
    zigfly_canvas_set_viewport(canvas, 800, 600);

    void* doc = zigfly_doc_create(canvas, kHtml, 0);
    if (!doc)
    {
        printf("FAIL: doc_create\n");
        return 1;
    }

    printf("T7-D 可变树验证（litehtml 公开 API，无上游补丁）\n");
    printf("计时源 QueryPerformanceCounter，频率 %lld Hz\n", (long long)g_freq.QuadPart);

    snapshot(doc, &g_a);
    printf("\n基线：页高 %.1f px · 指令 %d 条 · generation %llu\n", g_a.height, g_a.n,
           (unsigned long long)g_a.gen);

    // ---------------- ① 改文本 ----------------
    {
        printf("\n== ① 改文本：zigfly_node_set_html(p1, 新文字, replace=1) ==\n");
        zigfly_node p1 = zigfly_node_find(doc, 0, "p", 0);
        check("找到 p1", p1 != 0, NULL);
        if (p1)
        {
            double t0 = now_ms();
            int32_t ok = zigfly_node_set_html(doc, p1, "ALPHA 改过的更长的文字内容 ABCDEFG", 1);
            double t1 = now_ms();
            snapshot(doc, &g_b);
            double t2 = now_ms();

            printf("    改树 %.3f ms · 重排+绘制 %.3f ms · 页高 %.1f → %.1f px\n", t1 - t0, t2 - t1, g_a.height,
                   g_b.height);

            diff_result r;
            diff_snaps(&g_a, &g_b, &r);
            print_diff(&r);

            check("改树调用成功", ok == 1, NULL);
            check("generation 自增（不是缓存命中）", g_b.gen > g_a.gen, NULL);
            check("文本指令内容变了", r.kind_diff[K_TEXT] > 0, NULL);
            check("只在局部改动（前后缀都有未动部分）", r.prefix_same > 0 && r.suffix_same > 0, NULL);
            check("页高未缩短（换长文字不该变矮）", g_b.height >= g_a.height, NULL);
        }
    }

    // ---------------- ② 改样式 ----------------
    {
        printf("\n== ② 改样式：zigfly_node_set_attr(p2, \"style\", background 换成绿) ==\n");
        zigfly_node p2 = zigfly_node_find(doc, 0, "p", 1);
        check("找到 p2", p2 != 0, NULL);
        if (p2)
        {
            char before[256] = {0};
            zigfly_node_get_attr(doc, p2, "style", before, (int32_t)sizeof(before));
            printf("    改前 style=\"%s\"\n", before);

            snapshot(doc, &g_a); // 以①之后的状态为新基线

            double t0 = now_ms();
            int32_t ok = zigfly_node_set_attr(doc, p2, "style", "background:#00ff00");
            double t1 = now_ms();
            snapshot(doc, &g_b);
            double t2 = now_ms();

            char after[256] = {0};
            zigfly_node_get_attr(doc, p2, "style", after, (int32_t)sizeof(after));
            printf("    改后 style=\"%s\"\n", after);
            printf("    改属性 %.3f ms · 重排+绘制 %.3f ms · 页高 %.1f → %.1f px\n", t1 - t0, t2 - t1, g_a.height,
                   g_b.height);

            diff_result r;
            diff_snaps(&g_a, &g_b, &r);
            print_diff(&r);

            check("改属性调用成功", ok == 1, NULL);
            check("属性真的写进去了", strcmp(after, "background:#00ff00") == 0, after);
            check("generation 自增", g_b.gen > g_a.gen, NULL);
            check("填充指令变了（背景色生效）", r.kind_diff[K_FILL] > 0, NULL);
            check("文本指令一条没动（只改背景不该动文字）", r.kind_diff[K_TEXT] == 0, NULL);
            check("页高不变（只改背景）", g_a.height == g_b.height, NULL);
        }
    }

    // ---------------- ③ 追加 ----------------
    {
        printf("\n== ③ 追加：zigfly_node_set_html(tail, 两个新段落, replace=0) ==\n");
        zigfly_node tail = zigfly_node_find(doc, 0, "div", 1);
        check("找到 tail div", tail != 0, NULL);
        if (tail)
        {
            int32_t kids_before = zigfly_node_child_count(doc, tail);
            snapshot(doc, &g_a);
            const uint32_t tail_sig = 0;
            (void)tail_sig;
            check("基线里能找到尾段文字", text_contains(&g_a, "TAIL"), NULL);

            double t0 = now_ms();
            int32_t ok = zigfly_node_set_html(
                doc, tail,
                "<p>APPENDED 新增段落一</p><p>APPENDED 新增段落二</p>", 0);
            double t1 = now_ms();
            snapshot(doc, &g_b);
            double t2 = now_ms();

            int32_t kids_after = zigfly_node_child_count(doc, tail);
            printf("    子节点 %d → %d · 改树 %.3f ms · 重排+绘制 %.3f ms · 页高 %.1f → %.1f px\n", kids_before,
                   kids_after, t1 - t0, t2 - t1, g_a.height, g_b.height);

            diff_result r;
            diff_snaps(&g_a, &g_b, &r);
            print_diff(&r);

            check("改树调用成功", ok == 1, NULL);
            check("子节点数 +2", kids_after == kids_before + 2, NULL);
            check("generation 自增", g_b.gen > g_a.gen, NULL);
            check("页高增加", g_b.height > g_a.height, NULL);
            check("新增文字进了指令流（text 条数变多）", r.kind_total_b[K_TEXT] > r.kind_total_a[K_TEXT], NULL);
            check("原有尾段文字仍在（没被追加顶掉）", text_contains(&g_b, "TAIL"), NULL);
            check("新增段落文字确实出现", text_contains(&g_b, "APPENDED"), NULL);
        }
    }

    // ---------------- ④ 清空 ----------------
    {
        printf("\n== ④ 清空：zigfly_node_set_html(tail, \"\", replace=1) ==\n");
        zigfly_node tail = zigfly_node_find(doc, 0, "div", 1);
        check("找到 tail div", tail != 0, NULL);
        if (tail)
        {
            int32_t kids_before = zigfly_node_child_count(doc, tail);
            snapshot(doc, &g_a);

            double t0 = now_ms();
            int32_t ok = zigfly_node_set_html(doc, tail, "", 1);
            double t1 = now_ms();
            snapshot(doc, &g_b);
            double t2 = now_ms();

            int32_t kids_after = zigfly_node_child_count(doc, tail);
            printf("    子节点 %d → %d · 改树 %.3f ms · 重排+绘制 %.3f ms · 页高 %.1f → %.1f px\n", kids_before,
                   kids_after, t1 - t0, t2 - t1, g_a.height, g_b.height);

            diff_result r;
            diff_snaps(&g_a, &g_b, &r);
            print_diff(&r);

            check("改树调用成功", ok == 1, NULL);
            check("子节点清零", kids_after == 0, NULL);
            check("generation 自增", g_b.gen > g_a.gen, NULL);
            check("页高减少", g_b.height < g_a.height, NULL);
            check("被删文字退出指令流（text 条数变少）", r.kind_total_b[K_TEXT] < r.kind_total_a[K_TEXT], NULL);
            check("被删文字一条不剩", !text_contains(&g_b, "TAIL"), NULL);
            check("追加过的段落也一并消失", !text_contains(&g_b, "APPENDED"), NULL);
        }
    }

    // ---------------- ⑤ 大页面：真实体量下改树还行不行 ----------------
    {
        printf("\n== ⑤ 大页面：改树 + 重排 的真实代价 ==\n");

        sbuf page;
        sb_init(&page);
        build_big_page(&page, 60);

        void* big = zigfly_doc_create(canvas, page.p, (int32_t)page.n);
        if (!big)
        {
            check("大页面文档创建", 0, NULL);
        }
        else
        {
            double tr, tdf, tdc;
            measure(big, &g_a, &tr, &tdf, &tdc); // 预热
            measure(big, &g_a, &tr, &tdf, &tdc);
            printf("    页面 %.1f KB · 页高 %.1f px · 指令 %d 条\n", (double)page.n / 1024.0, g_a.height, g_a.n);
            printf("    基线（不改任何东西）：重排 %.3f · 全页绘制 %.3f · 视口裁剪绘制 %.3f ms\n", tr, tdf, tdc);

            // (a) 改文本
            zigfly_node mid  = zigfly_node_find(big, 0, "p", 30);
            double      a0   = now_ms();
            int32_t     okA  = mid ? zigfly_node_set_html(big, mid, "改过的一整段更长的文字 REPLACED", 1) : 0;
            double      a1   = now_ms();
            measure(big, &g_b, &tr, &tdf, &tdc);
            printf("    (a) 改单个文本节点：改树 %.3f · 重排 %.3f · 全页绘制 %.3f · 视口绘制 %.3f ms\n", a1 - a0,
                   tr, tdf, tdc);
            check("改文本成功且页高基本不变", okA == 1 && g_b.height >= g_a.height * 0.9f, NULL);

            // (b) 追加两个段落到 body 末尾
            measure(big, &g_a, &tr, &tdf, &tdc);
            zigfly_node body = zigfly_node_find(big, 0, "body", 0);
            double      b0   = now_ms();
            int32_t     okB =
                body ? zigfly_node_set_html(big, body, "<p>APPENDED 新段落一</p><p>APPENDED 新段落二</p>", 0) : 0;
            double b1 = now_ms();
            measure(big, &g_b, &tr, &tdf, &tdc);
            printf("    (b) 追加两个段落：改树 %.3f · 重排 %.3f · 全页绘制 %.3f · 视口绘制 %.3f ms"
                   " · 页高 %.1f → %.1f\n",
                   b1 - b0, tr, tdf, tdc, g_a.height, g_b.height);
            check("追加成功且页高增加", okB == 1 && g_b.height > g_a.height, NULL);
            check("追加后新文字出现", text_contains(&g_b, "APPENDED"), NULL);

            // (c) 改样式
            measure(big, &g_a, &tr, &tdf, &tdc);
            zigfly_node card = zigfly_node_find(big, 0, "div", 5);
            double      c0   = now_ms();
            int32_t     okC  = card ? zigfly_node_set_attr(big, card, "style", "background:#400040") : 0;
            double      c1   = now_ms();
            measure(big, &g_b, &tr, &tdf, &tdc);
            printf("    (c) 改一个 style 属性：改树 %.3f · 重排 %.3f · 全页绘制 %.3f · 视口绘制 %.3f ms\n",
                   c1 - c0, tr, tdf, tdc);
            check("改样式成功且页高不变", okC == 1 && (int)(g_b.height + 0.5f) == (int)(g_a.height + 0.5f), NULL);

            // 与整页重建对照
            double r0 = now_ms();
            void*  re = zigfly_doc_create(canvas, page.p, (int32_t)page.n);
            double r1 = now_ms();
            if (re) zigfly_doc_destroy(re);
            printf("    对照：同样这份 HTML 整页重建（仅 create 解析建树）%.3f ms\n", r1 - r0);

            zigfly_doc_destroy(big);
        }
        free(page.p);
    }

    printf("\n合计：PASS %d · FAIL %d\n", g_pass, g_fail);
    printf("\nRESULT: %s\n", g_fail == 0 ? "OK" : "FAILED");

    zigfly_doc_destroy(doc);
    zigfly_canvas_destroy(canvas);
    return g_fail == 0 ? 0 : 1;
}
