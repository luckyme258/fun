// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// 纯 C 驱动探针：验证 fun 的 C ABI 能被非 C++ 代码（= Zig）直接使用。
// 所有绘制回调只打计数，不做真实绘制。
#include "fun/canvas.h"

#include <stdio.h>
#include <string.h>

static int g_text, g_solid, g_border, g_marker, g_gradient, g_image;
static int g_fonts;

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

static float host_text_width(void* user, const char* text, uintptr_t font)
{
    (void)user;
    (void)font;
    // 估算：按码点计数 × 8px（仅用于验证链路，T2 换 DirectWrite 真实测量）
    int n = 0;
    for (const unsigned char* p = (const unsigned char*)text; *p; ++p)
        if ((*p & 0xC0) != 0x80) n++;
    return (float)n * 8.0f;
}

static void host_draw_text(void* user, const char* text, uintptr_t font, fun_color color, fun_rect pos,
                           const fun_clip* clip)
{
    (void)user;
    (void)font;
    (void)color;
    (void)pos;
    (void)clip;
    g_text++;
    if (g_text <= 3) printf("  [text] \"%s\"\n", text);
}

static void host_draw_list_marker(void* user, const fun_list_marker* m, const fun_clip* clip)
{
    (void)user;
    (void)m;
    (void)clip;
    g_marker++;
}

static void host_draw_borders(void* user, const fun_borders* b, fun_rect pos, int32_t is_root,
                              const fun_clip* clip)
{
    (void)user;
    (void)pos;
    (void)is_root;
    (void)clip;
    g_border++;
    if (g_border == 1) printf("  [border] top=%.1f left=%.1f radius=%.1f\n", b->top.width, b->left.width,
                              b->radius_tl_x);
}

static void host_draw_solid_fill(void* user, const fun_bg_layer* l, fun_color c, const fun_clip* clip)
{
    (void)user;
    (void)clip;
    g_solid++;
    if (g_solid == 1)
        printf("  [fill] rgba(%d,%d,%d,%d) box=%d,%d %dx%d\n", c.r, c.g, c.b, c.a, l->border_box.x, l->border_box.y,
               l->border_box.w, l->border_box.h);
}

static void host_draw_gradient(void* user, const fun_bg_layer* l, const fun_gradient* g,
                               const fun_clip* clip)
{
    (void)user;
    (void)l;
    (void)g;
    (void)clip;
    g_gradient++;
}

static uintptr_t host_load_image(void* user, const char* src, const char* base_url, int32_t redraw)
{
    (void)user;
    (void)src;
    (void)base_url;
    (void)redraw;
    return 0;
}

static void host_get_image_size(void* user, uintptr_t id, int32_t* w, int32_t* h)
{
    (void)user;
    (void)id;
    *w = 0;
    *h = 0;
}

static void host_draw_image(void* user, const fun_bg_layer* l, uintptr_t id, const fun_clip* clip)
{
    (void)user;
    (void)l;
    (void)id;
    (void)clip;
    g_image++;
}

static void host_draw_combo(void* user, fun_rect pos, fun_color c, const fun_clip* clip)
{
    (void)user;
    (void)pos;
    (void)c;
    (void)clip;
}

static void host_draw_check(void* user, fun_rect pos, fun_color c, const fun_clip* clip)
{
    (void)user;
    (void)pos;
    (void)c;
    (void)clip;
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
    *w = 1024;
    *h = 768;
}

static void host_get_media(void* user, int32_t* w, int32_t* h, int32_t* bits, int32_t* dpi)
{
    (void)user;
    *w    = 1024;
    *h    = 768;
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
    (void)user;
    (void)kind;
    int32_t n = (int32_t)strlen(text);
    if (n >= cap) n = cap - 1;
    return n;
}

static int32_t host_import_css(void* user, char* out, int32_t out_cap, const char* url, const char* base_url, char* base_out, int32_t base_out_cap)
{
    (void)base_out; (void)base_out_cap;
    (void)user;
    (void)out;
    (void)out_cap;
    (void)url;
    (void)base_url;
    return 0;
}

static void host_set_caption(void* user, const char* caption)
{
    (void)user;
    printf("  [caption] %s\n", caption);
}

static void host_set_base_url(void* user, const char* url)
{
    (void)user;
    (void)url;
}

static void host_on_anchor_click(void* user, const char* url)
{
    (void)user;
    printf("  [anchor] %s\n", url);
}

static void host_on_mouse_event(void* user, uintptr_t el, int32_t ev)
{
    (void)user;
    (void)el;
    (void)ev;
}

static void host_set_cursor(void* user, const char* cursor)
{
    (void)user;
    (void)cursor;
}

static int32_t host_create_element(void* user, const char* tag, const char* const* keys,
                                   const char* const* vals, int32_t n)
{
    (void)user;
    (void)tag;
    (void)keys;
    (void)vals;
    (void)n;
    return 0;
}

static const char* kHtml =
    "<!DOCTYPE html><html><head><title>fun adapter probe</title></head>"
    "<body style=\"margin:0;background:#101014;color:#e6e6e6;font-size:16px\">"
    "<div style=\"padding:16px\">"
    "<h1 style=\"font-size:28px;margin:0 0 12px 0\">fun C ABI 探针</h1>"
    "<p style=\"margin:0 0 12px 0\">这一行验证 <b>粗体</b>、<i>斜体</i> 和中文换行。</p>"
    "<div style=\"background:#1e1e26;border:2px solid #3a6df0;border-radius:8px;padding:12px;margin:0 0 12px 0\">"
    "圆角 + 边框 + 内边距</div>"
    "<ul style=\"margin:0 0 12px 0\"><li>列表一</li><li>列表二</li></ul>"
    "<table border=\"1\" style=\"border-collapse:collapse\">"
    "<tr><td style=\"padding:4px 8px\">A</td><td style=\"padding:4px 8px\">B</td></tr>"
    "<tr><td style=\"padding:4px 8px\">C</td><td style=\"padding:4px 8px\">D</td></tr></table>"
    "<p style=\"margin:12px 0 0 0\"><a href=\"https://example.com\">链接</a></p>"
    "</div></body></html>";

int main(void)
{
    fun_host host;
    memset(&host, 0, sizeof(host));
    host.create_font             = host_create_font;
    host.delete_font             = host_delete_font;
    host.text_width              = host_text_width;
    host.draw_text               = host_draw_text;
    host.draw_list_marker        = host_draw_list_marker;
    host.draw_borders            = host_draw_borders;
    host.draw_solid_fill         = host_draw_solid_fill;
    host.draw_gradient           = host_draw_gradient;
    host.load_image              = host_load_image;
    host.get_image_size          = host_get_image_size;
    host.draw_image              = host_draw_image;
    host.draw_combobox_marker    = host_draw_combo;
    host.draw_checkbox_marker    = host_draw_check;
    host.pt_to_px                = host_pt_to_px;
    host.get_default_font_size   = host_default_font_size;
    host.get_default_font_name   = host_default_font_name;
    host.get_viewport            = host_get_viewport;
    host.get_media_features      = host_get_media;
    host.get_language            = host_get_language;
    host.transform_text          = host_transform_text;
    host.import_css              = host_import_css;
    host.set_caption             = host_set_caption;
    host.set_base_url            = host_set_base_url;
    host.on_anchor_click         = host_on_anchor_click;
    host.on_mouse_event          = host_on_mouse_event;
    host.set_cursor              = host_set_cursor;
    host.create_element          = host_create_element;

    void* canvas = fun_canvas_create(&host);
    if (!canvas)
    {
        printf("FAIL: canvas_create\n");
        return 1;
    }
    fun_canvas_set_viewport(canvas, 1024, 768);

    void* doc = fun_doc_create(canvas, kHtml, 0);
    if (!doc)
    {
        printf("FAIL: doc_create\n");
        return 1;
    }
    printf("doc_create: OK\n");

    float h = fun_doc_render(doc, 1024);
    printf("render#1: height = %.1f px\n", h);

    fun_doc_draw(doc, 0, 0, NULL);
    printf("draw: text=%d fill=%d border=%d marker=%d gradient=%d image=%d fonts=%d\n", g_text, g_solid, g_border,
           g_marker, g_gradient, g_image, g_fonts);

    float h2 = fun_doc_render(doc, 1024);
    printf("render#2: height = %.1f px  width = %.1f px\n", h2, fun_doc_width(doc));

    fun_doc_destroy(doc);
    fun_canvas_destroy(canvas);
    printf("RESULT: OK\n");
    return 0;
}