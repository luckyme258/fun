// T7-SITE 探针：把真实抓下来的网页塞进 litehtml，看它到底能渲染出多少东西。
//
// 输出两类东西：
//   1. 硬数字：解析建树 / 布局重排 / 绘制 各多少毫秒，页面总高，各类绘制指令条数
//   2. 可选一张 BMP（GDI 粗绘）：只用来判断「结构对不对、颜色有没有」，
//      **不是最终渲染**——没有抗锯齿、没有圆角、没有图片解码、字体是 GDI 代打的。
//
// 用法：probe_site.exe <html 路径> [视口宽 默认 1280] [输出 bmp 路径]
//
// 构建：zig build t7site -Drelease
#include "zigfly/canvas.h"

#include <windows.h>
#include <windowsx.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static LARGE_INTEGER g_freq;

static double now_ms(void)
{
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1000.0 / (double)g_freq.QuadPart;
}

// ---------------------------------------------------------------------------
// 统计
// ---------------------------------------------------------------------------
static int g_text, g_fill, g_border, g_marker, g_grad, g_image, g_combo, g_check, g_fonts;
static int g_empty_txt;
static uintptr_t g_last_img;
static int g_img_distinct;
static double g_max_y;
static long long g_txt_chars;

#define MAX_SNIP 64
static char g_snip[MAX_SNIP][48];
static int  g_nsnip;

#define MAX_FONT 512
static float g_font_size[MAX_FONT];
static HFONT g_font_hf[MAX_FONT];

// GDI 出图
static HDC       g_dc;
static HBITMAP   g_hbm;
static void*     g_bits;
static int       g_bw, g_bh;
static int       g_draw_on;

static void put_snip(const char* text)
{
    if (g_nsnip >= MAX_SNIP || !text || !*text) return;
    for (int i = 0; i < g_nsnip; ++i)
        if (strcmp(g_snip[i], text) == 0) return;
    strncpy_s(g_snip[g_nsnip], sizeof(g_snip[0]), text, _TRUNCATE);
    g_nsnip++;
}

// ---------------------------------------------------------------------------
// GDI 小工具
// ---------------------------------------------------------------------------
static void gdi_fill(float x, float y, float w, float h, zigfly_color c)
{
    if (!g_draw_on || w <= 0 || h <= 0) return;
    HBRUSH br = CreateSolidBrush(RGB(c.r, c.g, c.b));
    RECT r;
    r.left = (LONG)x; r.top = (LONG)y;
    r.right = (LONG)(x + w); r.bottom = (LONG)(y + h);
    FillRect(g_dc, &r, br);
    DeleteObject(br);
}

static void gdi_clip(const zigfly_clip* clip)
{
    if (!g_draw_on) return;
    SelectClipRgn(g_dc, NULL);
    if (!clip || clip->count <= 0) return;
    int x0 = clip->rects[0].x, y0 = clip->rects[0].y;
    int x1 = x0 + clip->rects[0].w, y1 = y0 + clip->rects[0].h;
    for (int i = 1; i < clip->count; ++i)
    {
        int ax = clip->rects[i].x, ay = clip->rects[i].y;
        int bx = ax + clip->rects[i].w, by = ay + clip->rects[i].h;
        if (ax > x0) x0 = ax;
        if (ay > y0) y0 = ay;
        if (bx < x1) x1 = bx;
        if (by < y1) y1 = by;
    }
    if (x1 <= x0 || y1 <= y0) { x1 = x0; y1 = y0; }
    HRGN rgn = CreateRectRgn(x0, y0, x1, y1);
    SelectClipRgn(g_dc, rgn);
    DeleteObject(rgn);
}

static HFONT gdi_font(uintptr_t id)
{
    if (id == 0 || id >= MAX_FONT) id = 1;
    if (g_font_hf[id]) return g_font_hf[id];
    float s = g_font_size[id] > 0 ? g_font_size[id] : 16.0f;
    // litehtml 给的是「字号」，GDI 要的是「字高」，乘 1.2 大致对齐
    int px = (int)(s * 1.2f + 0.5f);
    if (px < 8) px = 8;
    g_font_hf[id] = CreateFontW(-px, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                                OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
    return g_font_hf[id];
}

// ---------------------------------------------------------------------------
// host 回调
// ---------------------------------------------------------------------------
static uintptr_t h_create_font(void* user, const zigfly_font_desc* desc, zigfly_font_metrics* m)
{
    (void)user;
    float s = desc ? desc->size : 16.0f;
    if (s <= 0) s = 16.0f;
    m->font_size   = s;
    m->height      = s * 1.20f;
    m->ascent      = s * 0.80f;
    m->descent     = s * 0.20f;
    m->x_height    = s * 0.50f;
    m->ch_width    = s * 0.50f;
    m->line_height = s * 1.20f;
    m->sub_shift   = s * 0.20f;
    m->super_shift = s * 0.40f;
    m->draw_spaces = 0;
    g_fonts++;
    if (g_fonts < MAX_FONT) g_font_size[g_fonts] = s;
    return (uintptr_t)g_fonts;
}

static void h_draw_text(void* user, const char* text, uintptr_t font, zigfly_color color,
                        zigfly_rect pos, const zigfly_clip* clip)
{
    (void)user;
    g_text++;
    if (!text || !*text) { g_empty_txt++; return; }
    g_txt_chars += (long long)strlen(text);
    if (pos.y + pos.h > g_max_y) g_max_y = pos.y + pos.h;
    put_snip(text);
    if (!g_draw_on) return;
    gdi_clip(clip);
    int wn = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);
    if (wn <= 1) return;
    wchar_t* w = (wchar_t*)malloc(sizeof(wchar_t) * (size_t)wn);
    MultiByteToWideChar(CP_UTF8, 0, text, -1, w, wn);
    HFONT hf = gdi_font(font);
    HGDIOBJ old = SelectObject(g_dc, hf);
    SetTextColor(g_dc, RGB(color.r, color.g, color.b));
    SetBkMode(g_dc, TRANSPARENT);
    RECT r;
    r.left = pos.x; r.top = pos.y;
    r.right = pos.x + (pos.w > 0 ? pos.w : 2000);
    r.bottom = pos.y + (pos.h > 0 ? pos.h : 2000);
    DrawTextW(g_dc, w, -1, &r, DT_LEFT | DT_TOP | DT_SINGLELINE | DT_NOPREFIX);
    SelectObject(g_dc, old);
    free(w);
}

static void h_draw_list_marker(void* user, const zigfly_list_marker* mk, const zigfly_clip* clip)
{
    (void)user;
    g_marker++;
    if (!mk) return;
    gdi_clip(clip);
    gdi_fill((float)mk->pos.x, (float)mk->pos.y, (float)mk->pos.w, (float)mk->pos.h, mk->color);
}

static void h_draw_borders(void* user, const zigfly_borders* b, zigfly_rect pos, int32_t is_root,
                           const zigfly_clip* clip)
{
    (void)user; (void)is_root;
    g_border++;
    if (pos.y + pos.h > g_max_y) g_max_y = pos.y + pos.h;
    if (!b || !g_draw_on) return;
    gdi_clip(clip);
    float x = (float)pos.x, y = (float)pos.y, w = (float)pos.w, h = (float)pos.h;
    if (b->top.style && b->top.width > 0)
        gdi_fill(x, y, w, b->top.width, b->top.color);
    if (b->bottom.style && b->bottom.width > 0)
        gdi_fill(x, y + h - b->bottom.width, w, b->bottom.width, b->bottom.color);
    if (b->left.style && b->left.width > 0)
        gdi_fill(x, y, b->left.width, h, b->left.color);
    if (b->right.style && b->right.width > 0)
        gdi_fill(x + w - b->right.width, y, b->right.width, h, b->right.color);
}

static void h_draw_solid_fill(void* user, const zigfly_bg_layer* l, zigfly_color c, const zigfly_clip* clip)
{
    (void)user;
    g_fill++;
    if (!l) return;
    if (l->border_box.y + l->border_box.h > g_max_y) g_max_y = l->border_box.y + l->border_box.h;
    gdi_clip(clip);
    gdi_fill((float)l->border_box.x, (float)l->border_box.y,
             (float)l->border_box.w, (float)l->border_box.h, c);
}

static void h_draw_gradient(void* user, const zigfly_bg_layer* l, const zigfly_gradient* g, const zigfly_clip* clip)
{
    (void)user;
    g_grad++;
    if (!l) return;
    if (l->border_box.y + l->border_box.h > g_max_y) g_max_y = l->border_box.y + l->border_box.h;
    gdi_clip(clip);
    zigfly_color c = { 200, 200, 200, 255 };
    if (g && g->stop_count > 0 && g->stops) c = g->stops[0].color;
    gdi_fill((float)l->border_box.x, (float)l->border_box.y,
             (float)l->border_box.w, (float)l->border_box.h, c);
}

static void h_draw_image(void* user, const zigfly_bg_layer* l, uintptr_t image_id, const zigfly_clip* clip)
{
    (void)user;
    g_image++;
    if (image_id != g_last_img) { g_img_distinct++; g_last_img = image_id; }
    if (!l) return;
    if (l->border_box.y + l->border_box.h > g_max_y) g_max_y = l->border_box.y + l->border_box.h;
    if (!g_draw_on) return;
    gdi_clip(clip);
    zigfly_color ph = { 222, 222, 226, 255 };
    gdi_fill((float)l->border_box.x, (float)l->border_box.y,
             (float)l->border_box.w, (float)l->border_box.h, ph);
}

static void h_draw_combo(void* user, zigfly_rect pos, zigfly_color c, const zigfly_clip* clip)
{
    (void)user;
    g_combo++;
    gdi_clip(clip);
    gdi_fill((float)pos.x, (float)pos.y, (float)pos.w, (float)pos.h, c);
}

static void h_draw_check(void* user, zigfly_rect pos, zigfly_color c, const zigfly_clip* clip)
{
    (void)user;
    g_check++;
    gdi_clip(clip);
    gdi_fill((float)pos.x, (float)pos.y, (float)pos.w, (float)pos.h, c);
}

// ---------------------------------------------------------------------------
// 文件
// ---------------------------------------------------------------------------
static char* read_file(const char* path, long* out_len)
{
    FILE* f = NULL;
    if (fopen_s(&f, path, "rb") != 0 || !f) return NULL;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* buf = (char*)malloc((size_t)n + 1);
    if (!buf) { fclose(f); return NULL; }
    size_t rd = fread(buf, 1, (size_t)n, f);
    fclose(f);
    buf[rd] = '\0';
    *out_len = (long)rd;
    return buf;
}

static int save_bmp(const char* path)
{
    if (!g_bits) return 0;
    BITMAPFILEHEADER fh;
    BITMAPINFOHEADER ih;
    memset(&fh, 0, sizeof(fh));
    memset(&ih, 0, sizeof(ih));
    ih.biSize = sizeof(BITMAPINFOHEADER);
    ih.biWidth = g_bw;
    ih.biHeight = -g_bh; // 负值 = 自上而下
    ih.biPlanes = 1;
    ih.biBitCount = 32;
    ih.biCompression = BI_RGB;
    ih.biSizeImage = (DWORD)g_bw * (DWORD)g_bh * 4;

    fh.bfType = 0x4D42; // "BM"
    fh.bfOffBits = sizeof(fh) + sizeof(ih);
    fh.bfSize = fh.bfOffBits + ih.biSizeImage;

    FILE* f = NULL;
    if (fopen_s(&f, path, "wb") != 0 || !f) return 0;
    fwrite(&fh, sizeof(fh), 1, f);
    fwrite(&ih, sizeof(ih), 1, f);
    fwrite(g_bits, 1, ih.biSizeImage, f);
    fclose(f);
    return 1;
}

int main(int argc, char** argv)
{
    QueryPerformanceFrequency(&g_freq);

    if (argc < 2)
    {
        printf("usage: probe_site <file.html> [viewport_width] [out.bmp]\n");
        return 2;
    }
    const char* path = argv[1];
    int vw = (argc >= 3) ? atoi(argv[2]) : 1280;
    if (vw < 320) vw = 320;
    const char* bmp_path = (argc >= 4) ? argv[3] : NULL;

    long len = 0;
    char* html = read_file(path, &len);
    if (!html) { printf("FAIL: cannot read %s\n", path); return 1; }

    printf("file            : %s\n", path);
    printf("html bytes      : %ld (%.1f KB)\n", len, (double)len / 1024.0);
    printf("viewport        : %d x 900\n", vw);

    zigfly_host host;
    memset(&host, 0, sizeof(host));
    host.create_font          = h_create_font;
    host.draw_text            = h_draw_text;
    host.draw_list_marker     = h_draw_list_marker;
    host.draw_borders         = h_draw_borders;
    host.draw_solid_fill      = h_draw_solid_fill;
    host.draw_gradient        = h_draw_gradient;
    host.draw_image           = h_draw_image;
    host.draw_combobox_marker = h_draw_combo;
    host.draw_checkbox_marker = h_draw_check;

    void* canvas = zigfly_canvas_create(&host);
    if (!canvas) { printf("FAIL: canvas_create\n"); return 1; }
    zigfly_canvas_set_viewport(canvas, vw, 900);

    double t0 = now_ms();
    void* doc = zigfly_doc_create(canvas, html, (int32_t)len);
    double t1 = now_ms();
    if (!doc) { printf("FAIL: doc_create\n"); return 1; }

    double t2 = now_ms();
    float h = zigfly_doc_render(doc, vw);
    double t3 = now_ms();

    double t4 = now_ms();
    zigfly_doc_draw(doc, 0, 0, NULL); // 第一遍只数指令，不出图
    double t5 = now_ms();

    printf("--- timing (ms) ---\n");
    printf("doc_create      : %8.2f\n", t1 - t0);
    printf("render(layout)  : %8.2f\n", t3 - t2);
    printf("draw(full page) : %8.2f\n", t5 - t4);
    printf("total first-show: %8.2f\n", (t1 - t0) + (t3 - t2) + (t5 - t4));

    printf("--- layout ---\n");
    printf("page height     : %.1f px  (%.1f screens at 900)\n", h, h / 900.0);
    printf("content bottom  : %.1f px\n", g_max_y);

    printf("--- draw commands ---\n");
    printf("text            : %d  (empty %d, chars %lld)\n", g_text, g_empty_txt, g_txt_chars);
    printf("solid fill      : %d\n", g_fill);
    printf("borders         : %d\n", g_border);
    printf("gradient        : %d\n", g_grad);
    printf("image           : %d  (distinct %d)\n", g_image, g_img_distinct);
    printf("list marker     : %d\n", g_marker);
    printf("checkbox        : %d\n", g_check);
    printf("combobox        : %d\n", g_combo);
    printf("fonts created   : %d\n", g_fonts);

    printf("--- first texts ---\n");
    for (int i = 0; i < g_nsnip && i < 16; ++i) printf("  [%02d] %s\n", i, g_snip[i]);

    // ---- 第二遍：真画一张 ----
    if (bmp_path)
    {
        g_bw = vw;
        g_bh = (int)(h + 0.5f);
        if (g_bh > 9000) g_bh = 9000;
        if (g_bh < 200) g_bh = 200;

        BITMAPINFO bi;
        memset(&bi, 0, sizeof(bi));
        bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bi.bmiHeader.biWidth = g_bw;
        bi.bmiHeader.biHeight = -g_bh;
        bi.bmiHeader.biPlanes = 1;
        bi.bmiHeader.biBitCount = 32;
        bi.bmiHeader.biCompression = BI_RGB;

        g_dc = CreateCompatibleDC(NULL);
        g_hbm = CreateDIBSection(g_dc, &bi, DIB_RGB_COLORS, &g_bits, NULL, 0);
        if (g_hbm)
        {
            SelectObject(g_dc, g_hbm);
            RECT all = { 0, 0, g_bw, g_bh };
            HBRUSH wb = CreateSolidBrush(RGB(255, 255, 255));
            FillRect(g_dc, &all, wb);
            DeleteObject(wb);

            g_draw_on = 1;
            zigfly_doc_draw(doc, 0, 0, NULL);
            g_draw_on = 0;
            GdiFlush();

            if (save_bmp(bmp_path))
                printf("bmp saved       : %s (%d x %d)\n", bmp_path, g_bw, g_bh);
            else
                printf("bmp FAILED      : %s\n", bmp_path);

            for (int i = 0; i < MAX_FONT; ++i)
                if (g_font_hf[i]) { DeleteObject(g_font_hf[i]); g_font_hf[i] = NULL; }
            DeleteObject(g_hbm);
        }
        DeleteDC(g_dc);
    }

    zigfly_doc_destroy(doc);
    zigfly_canvas_destroy(canvas);
    free(html);
    return 0;
}
