// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// litehtml 最小验证桩容器
// 目的：只验证「Zig 工具链能编、能链、API 能跑通」，所有绘制回调只打计数，不做真实绘制。
// 真实容器（对接 D3D11）在 src/render/ 下另写。
#include <litehtml.h>
#include <cstdio>
#include <string>
#include <vector>
#include <cstring>

using namespace litehtml;

struct counters
{
    int solid_fill = 0;
    int borders = 0;
    int text = 0;
    int image = 0;
    int list_marker = 0;
    int gradient = 0;
};

static counters g_c;
static std::vector<int> g_font_sizes;

static int cp_count(const char* s)
{
    int n = 0;
    while (*s)
    {
        unsigned char c = (unsigned char)*s;
        if ((c & 0xC0) != 0x80) n++;
        s++;
    }
    return n;
}

class stub_container : public document_container
{
  public:
    int   viewport_w = 1024;
    int   viewport_h = 768;
    std::string caption;
    std::string base_url;

    uint_ptr create_font(const font_description& descr, const document*, font_metrics* fm) override
    {
        int sz = static_cast<int>(descr.size);
        if (sz <= 0) sz = 16;
        g_font_sizes.push_back(sz);
        fm->font_size   = descr.size;
        fm->height      = pixel_t(sz * 1.35f);
        fm->ascent      = pixel_t(sz);
        fm->descent     = pixel_t(sz * 0.35f);
        fm->x_height    = pixel_t(sz * 0.5f);
        fm->ch_width    = pixel_t(sz * 0.5f);
        fm->line_height = pixel_t(sz * 1.35f);
        fm->draw_spaces = true;
        fm->sub_shift   = pixel_t(sz * 0.2f);
        fm->super_shift = pixel_t(sz * 0.4f);
        return static_cast<uint_ptr>(g_font_sizes.size());
    }
    void delete_font(uint_ptr) override {}
    pixel_t text_width(const char* text, uint_ptr hFont) override
    {
        int sz = 16;
        if (hFont >= 1 && hFont <= g_font_sizes.size()) sz = g_font_sizes[hFont - 1];
        return pixel_t(cp_count(text) * sz * 0.5f);
    }
    void draw_text(uint_ptr, const char* text, const draw_text_opt&) override
    {
        g_c.text++;
        if (g_c.text <= 3) printf("  [text] \"%s\"\n", text);
    }
    pixel_t pt_to_px(float pt) const override { return pixel_t(pt * 96.0f / 72.0f); }
    pixel_t get_default_font_size() const override { return pixel_t(16); }
    const char* get_default_font_name() const override { return "Segoe UI"; }

    void draw_list_marker(uint_ptr, const list_marker&, const clipping*) override { g_c.list_marker++; }
    uint_ptr load_image(const std::string&, const std::string&, bool) override { return 0; }
    void get_image_size(uint_ptr, size& sz) override { sz.width = pixel_t(0); sz.height = pixel_t(0); }
    void draw_image(uint_ptr, const background_layer&, uint_ptr, const clipping*) override { g_c.image++; }
    void draw_solid_fill(uint_ptr, const background_layer&, const web_color&, const clipping*) override { g_c.solid_fill++; }
    void draw_linear_gradient(uint_ptr, const background_layer&, const background_layer::linear_gradient&,
                             const clipping*) override { g_c.gradient++; }
    void draw_radial_gradient(uint_ptr, const background_layer&, const background_layer::radial_gradient&,
                             const clipping*) override { g_c.gradient++; }
    void draw_conic_gradient(uint_ptr, const background_layer&, const background_layer::conic_gradient&,
                             const clipping*) override { g_c.gradient++; }
    void draw_borders(uint_ptr, const borders&, const position&, bool, const clipping*) override { g_c.borders++; }
    void draw_combobox_marker(uint_ptr, const position&, const web_color&, const clipping*) override {}
    void draw_checkbox_marker(uint_ptr, const position&, const web_color&, const clipping*) override {}

    void set_caption(const char* c) override { caption = c ? c : ""; }
    void set_base_url(const char* u) override { base_url = u ? u : ""; }
    void link(const std::shared_ptr<document>&, const element::ptr&) override {}
    void on_anchor_click(const char* url, const element::ptr&) override { printf("  [anchor] %s\n", url); }
    void on_mouse_event(const element::ptr&, mouse_event) override {}
    void set_cursor(const char*) override {}
    void transform_text(std::string&, text_transform) override {}
    void import_css(std::string&, const std::string&, std::string&) override {}
    void get_viewport(position& vp) const override
    {
        vp.x = 0; vp.y = 0; vp.width = viewport_w; vp.height = viewport_h;
    }
    element::ptr create_element(const char*, const string_map&, const std::shared_ptr<document>&) override
    {
        return nullptr;
    }
    void get_media_features(media_features& media) const override
    {
        media.type       = media_type_screen;
        media.width      = viewport_w;
        media.height     = viewport_h;
        media.color      = 8;
        media.color_index = 0;
        media.monochrome = 0;
        media.resolution = 96;
    }
    void get_language(std::string& language, std::string& culture) const override
    {
        language = "zh";
        culture  = "CN";
    }
};

static const char* kHtml = R"HTML(<!DOCTYPE html>
<html><head><title>fun probe</title></head>
<body style="margin:0;background:#101014;color:#e6e6e6;font-size:16px">
  <div style="padding:16px">
    <h1 style="font-size:28px;margin:0 0 12px 0">fun 渲染探针</h1>
    <p style="margin:0 0 12px 0">这一行用来验证 <b>粗体</b>、<i>斜体</i> 和中文换行是否被 litehtml 正确排版。</p>
    <div style="background:#1e1e26;border:2px solid #3a6df0;border-radius:8px;padding:12px;margin:0 0 12px 0">
      圆角 + 边框 + 内边距的盒子
    </div>
    <ul style="margin:0 0 12px 0">
      <li>无序列表第一项</li>
      <li>无序列表第二项</li>
    </ul>
    <table border="1" style="border-collapse:collapse">
      <tr><td style="padding:4px 8px">单元格 A</td><td style="padding:4px 8px">单元格 B</td></tr>
      <tr><td style="padding:4px 8px">单元格 C</td><td style="padding:4px 8px">单元格 D</td></tr>
    </table>
    <p style="margin:12px 0 0 0"><a href="https://example.com">一个链接</a></p>
  </div>
</body></html>)HTML";

int main()
{
    stub_container container;
    auto doc = document::createFromString(kHtml, &container);
    if (!doc)
    {
        printf("FAIL: createFromString returned null\n");
        return 1;
    }
    printf("createFromString: OK\n");

    pixel_t h = doc->render(container.viewport_w);
    printf("render: height = %.1f px\n", static_cast<float>(h));

    doc->draw(static_cast<uint_ptr>(0), 0, 0, nullptr);
    printf("draw: solid_fill=%d borders=%d text=%d image=%d list_marker=%d gradient=%d\n", g_c.solid_fill,
           g_c.borders, g_c.text, g_c.image, g_c.list_marker, g_c.gradient);
    printf("fonts created = %d\n", static_cast<int>(g_font_sizes.size()));
    printf("RESULT: OK\n");
    return 0;
}