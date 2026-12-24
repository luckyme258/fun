#include <memory>
// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// litehtml -> C ABI 适配器
//
// 这一层唯一的职责是「类型转换 + 回调转发」：
//   litehtml 的 C++ 类接口  ->  fun_host 里的 C 函数指针
// 不含任何绘制逻辑、不含任何内存布局假设。Zig 侧只需要实现 fun_host。
//
// 生命周期：
//   fun_canvas_create 分配 zig_canvas（document_container 的子类）
//   fun_doc_create    用 createFromString 建文档，持有 canvas 指针
//   fun_doc_destroy   释放文档（canvas 由调用方另行销毁）
#include "fun/canvas.h"

#include <litehtml.h>
// 命中测试要调 render_item::get_element_by_point，litehtml.h 里只有前置声明
#include <litehtml/perf.h>
#include <litehtml/render_item.h>

#include <cmath>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <algorithm>
#include <sstream>
#include <string>
#include <vector>

using namespace litehtml;

// P1-CS：compute_styles 三段计时（定义在 html_tag.cpp 的全局命名空间、C++ 链接）。
// 必须声明在文件顶部：fun_doc_create 在 728 行就要清零，晚于这个位置声明会 undeclared。
extern uint64_t g_p1_cs_ns[3];
extern uint64_t g_p1_cs_calls;

// ---------------------------------------------------------------------------
// 调试计数器（长期保留）：默认只累加，不打印、不进产品收益路径。
// 用途：判断 createFromString 的耗时是否被容器回调吃掉；probe_parse 读。
// ---------------------------------------------------------------------------
namespace
{
    long g_calls_create_font = 0;
    long g_calls_create_element = 0;
// T24-0：createFromString 全程耗时 + 建出来的元素数（[phase2] 用）
uint64_t g_t24_create_ns = 0;
uint64_t g_t24_elems = 0;
// T28-B：布局体检计数（[domstat] 用），以及实际注入的 html 高度（0 = 没注入）
int64_t g_ds[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
int64_t g_t28b_inj = 0;
// T28-B：塌陷容器取样 —— 深度浅（<=3）、宽>0 却高<=0 的盒子，最多记 8 个。
// 必应首页 400+ 个元素高 0，只报总数指不出是哪个容器塌的。
std::string g_zc_desc[8];
int64_t g_zc_n = 0;
namespace
{
constexpr size_t kCssRxBytes   = 512 * 1024;
constexpr size_t kCssBaseBytes = 2048;
}
}

// 适配层自己的一份 now()（document.cpp 里的 fun_now_ns 不在这个编译单元可见）
static inline uint64_t fun_adapter_now_ns()
{
    using namespace std::chrono;
    return static_cast<uint64_t>(duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count());
}

extern "C" void fun_dbg_reset_calls()
{
    g_calls_create_font = 0;
    g_calls_create_element = 0;
}

extern "C" void fun_dbg_perf_start()
{
    litehtml::perf::instance().reset();
    litehtml::perf::instance().start();
}

// litehtml 的 perf::print_all() 用 std::cout 打到 stdout。fun 是 GUI 程序，
// stdout 没有控制台接收，输出会静默丢失（2026-12-23 实测：-Dlh-perf=true 编出来
// 一行 ia 都没有）。这里把 cout 临时换成 ostringstream，结果存进全局，
// 由 Zig 侧经 fun_perf_text / fun_perf_text_len 读出再走 std.debug.print（进 FUN_LOG）。
static std::string g_perf_text;

extern "C" void fun_dbg_perf_print()
{
    litehtml::perf::instance().stop();
    std::ostringstream oss;
    std::streambuf* old = std::cout.rdbuf(oss.rdbuf());
    litehtml::perf::instance().print_all();
    std::cout.rdbuf(old);
    g_perf_text = oss.str();
}

extern "C" const char* fun_perf_text()
{
    return g_perf_text.c_str();
}

extern "C" int fun_perf_text_len()
{
    return static_cast<int>(g_perf_text.size());
}

extern "C" void fun_dbg_print_calls()
{
    std::fprintf(stderr, "[calls] create_font=%ld create_element=%ld\n",
                 g_calls_create_font, g_calls_create_element);
}
extern "C" long fun_dbg_create_element_count()
{
    return g_calls_create_element;
}

// ---------------------------------------------------------------------------
// 资源计数器（docs/PERF-资源.md §3.1）：默认不统计，-Dalloc-perf=true 才生效。
//
// 只在全局 C++ new/delete 这一层计数：litehtml 的元素与样式对象全走 new，
// 覆盖得到；QuickJS 走 malloc，不在这一层（v1 明确不统计，见文档 §8）。
// 统计量：次数、累计字节、存活字节、峰值存活。
//
// 符号始终存在，关掉时返回 0 —— 调用方不需要条件编译，也不会链接失败。
// ---------------------------------------------------------------------------
struct fun_alloc_snapshot
{
    unsigned long long allocs;
    unsigned long long frees;
    unsigned long long bytes;
    unsigned long long live_bytes;
    unsigned long long peak_live;
};

namespace
{
#ifdef FUN_ALLOC_PERF
    // 分配头 16 字节：既存大小，也保证返回指针满足 max_align_t 对齐（x64 = 16）
    const std::size_t kAllocHeader = 16;
    unsigned long long g_allocs = 0;
    unsigned long long g_frees = 0;
    unsigned long long g_bytes = 0;
    unsigned long long g_live = 0;
    unsigned long long g_peak = 0;
#endif
}

#ifdef FUN_ALLOC_PERF
static void* alloc_tracked(std::size_t n)
{
    void* raw = std::malloc(n + kAllocHeader);
    if (!raw)
        return nullptr;
    *static_cast<std::size_t*>(raw) = n;
    g_allocs += 1;
    g_bytes += n;
    g_live += n;
    if (g_live > g_peak)
        g_peak = g_live;
    return static_cast<char*>(raw) + kAllocHeader;
}

void* operator new(std::size_t n)
{
    void* p = alloc_tracked(n);
    if (!p)
        std::abort();
    return p;
}

void* operator new[](std::size_t n)
{
    void* p = alloc_tracked(n);
    if (!p)
        std::abort();
    return p;
}

void* operator new(std::size_t n, const std::nothrow_t&) noexcept { return alloc_tracked(n); }
void* operator new[](std::size_t n, const std::nothrow_t&) noexcept { return alloc_tracked(n); }

static void free_tracked(void* p) noexcept
{
    if (!p)
        return;
    char* raw = static_cast<char*>(p) - kAllocHeader;
    const std::size_t n = *reinterpret_cast<std::size_t*>(raw);
    g_frees += 1;
    g_live -= n;
    std::free(raw);
}

void operator delete(void* p) noexcept { free_tracked(p); }
void operator delete[](void* p) noexcept { free_tracked(p); }
void operator delete(void* p, std::size_t) noexcept { free_tracked(p); }
void operator delete[](void* p, std::size_t) noexcept { free_tracked(p); }
void operator delete(void* p, const std::nothrow_t&) noexcept { free_tracked(p); }
void operator delete[](void* p, const std::nothrow_t&) noexcept { free_tracked(p); }
#endif // FUN_ALLOC_PERF

extern "C" void fun_dbg_alloc_reset()
{
#ifdef FUN_ALLOC_PERF
    g_allocs = 0;
    g_frees = 0;
    g_bytes = 0;
    g_live = 0;
    g_peak = 0;
#endif
}

extern "C" void fun_dbg_alloc_snapshot(fun_alloc_snapshot* out)
{
    if (!out)
        return;
#ifdef FUN_ALLOC_PERF
    out->allocs = g_allocs;
    out->frees = g_frees;
    out->bytes = g_bytes;
    out->live_bytes = g_live;
    out->peak_live = g_peak;
#else
    out->allocs = 0;
    out->frees = 0;
    out->bytes = 0;
    out->live_bytes = 0;
    out->peak_live = 0;
#endif
}

// ---------------------------------------------------------------------------
// 诊断：拆「一个元素的样式占多少字节」（H1 用；只读，不改行为、不进产品路径）
// 口径：css_properties 是每个元素算出来的整份样式对象，这里数「有几个」和「每个多大」。
// 文本节点共享父节点的那份，所以 nodes 与 unique_css 两个数都要报，只报一个会算错。
// ---------------------------------------------------------------------------
struct fun_style_stats
{
    unsigned long long nodes;      // 递归走到的节点数（含文本）
    unsigned long long unique_css; // 去重后的 css_properties 对象数
    unsigned long long css_bytes;  // unique_css x sizeof(css_properties)
};

extern "C" unsigned long long fun_dbg_sizeof_css_properties()
{
    return sizeof(css_properties);
}

extern "C" unsigned long long fun_dbg_sizeof_element()
{
    return sizeof(element);
}

namespace
{
    void walk_css(element* e, std::vector<const void*>& seen, unsigned long long& nodes)
    {
        if (!e)
            return;
        ++nodes;
        seen.push_back(static_cast<const void*>(&e->css()));
        for (const auto& ch : e->children())
            walk_css(ch.get(), seen, nodes);
    }
}

extern "C" void fun_dbg_style_stats(void* doc, fun_style_stats* out)
{
    if (!out)
        return;
    out->nodes      = 0;
    out->unique_css = 0;
    out->css_bytes  = 0;
    if (!doc)
        return;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    std::vector<const void*> seen;
    walk_css(d->root().get(), seen, out->nodes);
    std::sort(seen.begin(), seen.end());
    seen.erase(std::unique(seen.begin(), seen.end()), seen.end());
    out->unique_css = static_cast<unsigned long long>(seen.size());
    out->css_bytes  = out->unique_css * sizeof(css_properties);
}
namespace
{
    inline int32_t to_i(pixel_t v)
    {
        return static_cast<int32_t>(std::lround(v.value()));
    }

    inline fun_rect to_rect(const position& p)
    {
        return fun_rect{to_i(p.x), to_i(p.y), to_i(p.width), to_i(p.height)};
    }

    inline fun_color to_color(const web_color& c)
    {
        return fun_color{c.red, c.green, c.blue, c.alpha};
    }

    // ---------------- 深色模式（2026-12-23） ----------------
    // 目标：把「白底黑字」的页面翻成「深底浅字」，和本来就是暗色的外壳
    // （chrome_bg 0x22252C）对齐。
    //
    // 为什么放在这一层：litehtml 给出的每一个颜色都必须经过 to_color，
    // 在这一个函数里收口就够了 —— 不用改 litehtml 源码，也不用等插件体系。
    // 图片走 draw_image（不经过 to_color），所以照片/插画不会被反色。
    //
    // 参数全部由 Zig 侧注入（见 fun_theme_set），**这里不写死任何配色**：
    // 底色想要纯黑还是深灰、字想要多白，都是用户改 theme.conf 的事，
    // 不该为了换个灰度重编一次程序。
    enum color_role
    {
        role_keep = 0,
        role_bg,   // 背景、边框、渐变 —— 亮色压暗
        role_fg,   // 文字、列表符号、控件标记 —— 暗色提亮
    };

    struct theme_params
    {
        // 默认**关**。必须关：探针（probe_t4_drawlist / probe_t7d_mutate 之类）不调
        // fun_theme_set，如果这里默认开着，它们拿到的颜色会全被翻掉、像素断言整片失败。
        // 只有主程序 main.zig 读完 theme.conf 后显式注入，才会真正开起来。
        int32_t dark  = 0;
        int32_t bg_r  = 0, bg_g = 0, bg_b = 0;          // 默认纯黑底
        int32_t fg_r  = 242, fg_g = 244, fg_b = 248;    // 默认近白字
        int32_t mid   = 12;                             // 中间层次强度 0..100
    };

    static theme_params g_theme;

    // 注意：这里只是"把参数存进 g_theme"。真正对外的 C 入口在文件末尾的
    // extern "C" 块里（fun_theme_set）—— 匿名 namespace 里定义 extern "C"
    // 函数虽然多数编译器能过，但符号链接规则容易踩坑，不放这儿。
    inline void theme_apply(int32_t dark,
                            int32_t bg_r, int32_t bg_g, int32_t bg_b,
                            int32_t fg_r, int32_t fg_g, int32_t fg_b,
                            int32_t mid)
    {
        g_theme.dark = (dark != 0) ? 1 : 0;
        g_theme.bg_r = bg_r;
        g_theme.bg_g = bg_g;
        g_theme.bg_b = bg_b;
        g_theme.fg_r = fg_r;
        g_theme.fg_g = fg_g;
        g_theme.fg_b = fg_b;
        g_theme.mid  = (mid < 0) ? 0 : ((mid > 100) ? 100 : mid);
    }

    inline bool dark_mode()
    {
        return g_theme.dark != 0;
    }

    inline uint32_t luma601(int r, int g, int b)
    {
        return static_cast<uint32_t>(r * 299 + g * 587 + b * 114) / 1000u;
    }

    inline uint8_t clamp_u8(int v)
    {
        return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
    }

    // 阈值按「看起来是不是白底 / 黑字」定，不是精确感知模型。
    // 底色、字色、层次强度都是外部参数；只有"哪一段算白底、哪一段算黑字"这
    // 两条分界线留在这里 —— 它们是算法的一部分，不属于配色。
    inline fun_color to_color_role(const web_color& c, color_role role)
    {
        if (role == color_role::role_keep || !dark_mode() || c.alpha == 0)
            return fun_color{c.red, c.green, c.blue, c.alpha};

        int r = c.red, g = c.green, b = c.blue;
        const uint32_t L = luma601(r, g, b);

        if (role == color_role::role_bg)
        {
            if (L >= 205)                    // 纯白 / 近白底 -> 用户设的底色（默认纯黑）
            {
                r = g_theme.bg_r;
                g = g_theme.bg_g;
                b = g_theme.bg_b;
            }
            else if (L >= 120)               // 中亮块 -> 在底色上加一点层次（mid 控制强度）
            {
                const int k   = static_cast<int>((L - 120) * 100u / 85u);   // 0..100，越亮越大
                const int mul = 100 - k;                                     // 越亮越接近纯底色
                const int or_ = (255 - g_theme.bg_r) * g_theme.mid / 100;
                const int og  = (255 - g_theme.bg_g) * g_theme.mid / 100;
                const int ob  = (255 - g_theme.bg_b) * g_theme.mid / 100;
                r = g_theme.bg_r + static_cast<int>(or_ * mul / 100);
                g = g_theme.bg_g + static_cast<int>(og  * mul / 100);
                b = g_theme.bg_b + static_cast<int>(ob  * mul / 100);
            }
            // L < 120：本来就是深色块 / 深边框，保持原样
        }
        else
        {
            if (L <= 70)                     // 近黑字 -> 用户设的字色（默认近白）
            {
                r = g_theme.fg_r;
                g = g_theme.fg_g;
                b = g_theme.fg_b;
            }
            else if (L < 160)                // 中灰字 -> 从字色往下压 0~16%，保住层次
            {
                const int k     = static_cast<int>((L - 70) * 100u / 90u);
                const int scale = 100 - k * 16 / 100;
                r = g_theme.fg_r * scale / 100;
                g = g_theme.fg_g * scale / 100;
                b = g_theme.fg_b * scale / 100;
            }
            // L >= 160：暗主题站点自己的亮字，保持
        }

        return fun_color{clamp_u8(r), clamp_u8(g), clamp_u8(b), c.alpha};
    }

    inline fun_color to_color_bg(const web_color& c) { return to_color_role(c, color_role::role_bg); }
    inline fun_color to_color_fg(const web_color& c) { return to_color_role(c, color_role::role_fg); }

    // litehtml 的裁剪是单链表（内层在前）。这里摊平成定长数组，交给渲染器逐层求交。
    inline void fill_clip(const clipping* clip, fun_clip* out)
    {
        out->count = 0;
        for (const clipping* c = clip; c != nullptr; c = c->parent())
        {
            if (out->count >= FUN_MAX_CLIP_DEPTH) break;
            out->rects[out->count++] = to_rect(c->pos());
        }
    }

    inline fun_edge to_edge(const border& b)
    {
        fun_edge e;
        e.width = b.width.value();
        e.style = static_cast<int32_t>(b.style);
        e.color = to_color_bg(b.color);
        return e;
    }

    inline void fill_bg_layer(const background_layer& layer, fun_bg_layer* out)
    {
        out->border_box = to_rect(layer.border_box);
        out->clip_box   = to_rect(layer.clip_box);
        out->origin_box = to_rect(layer.origin_box);
        out->repeat     = static_cast<int32_t>(layer.repeat);
        out->is_root    = layer.is_root ? 1 : 0;
    }
} // namespace

class zig_canvas final : public litehtml::document_container
{
  public:
    explicit zig_canvas(const fun_host& h) :
        m_host(h)
    {
    }

    void set_viewport_size(int32_t w, int32_t h)
    {
        m_vw = w;
        m_vh = h;
    }

    // T28-B：给 fun_doc_create 用。根元素的百分比高度需要一个确定值来锚，
    // 而 litehtml 的根盒没有 initial containing block 可参照。
    int32_t vw() const { return m_vw; }
    int32_t vh() const { return m_vh; }

    // ---- 字体 ----
    litehtml::uint_ptr create_font(const litehtml::font_description& descr, const litehtml::document*,
                                   litehtml::font_metrics* fm) override
    {
        ++g_calls_create_font;
        if (!m_host.create_font) return 0;

        fun_font_desc d;
        d.family             = descr.family.c_str();
        d.size               = descr.size.value();
        d.style              = static_cast<int32_t>(descr.style);
        d.weight             = descr.weight;
        d.decoration_line    = descr.decoration_line;
        d.decoration_color   = to_color_fg(descr.decoration_color);
        d.decoration_thickness = -1;

        fun_font_metrics m;
        std::memset(&m, 0, sizeof(m));
        uintptr_t h = m_host.create_font(m_host.user, &d, &m);

        fm->font_size   = pixel_t(m.font_size);
        fm->height      = pixel_t(m.height);
        fm->ascent      = pixel_t(m.ascent);
        fm->descent     = pixel_t(m.descent);
        fm->x_height    = pixel_t(m.x_height);
        fm->ch_width    = pixel_t(m.ch_width);
        fm->line_height = pixel_t(m.line_height);
        fm->draw_spaces = m.draw_spaces != 0;
        fm->sub_shift   = pixel_t(m.sub_shift);
        fm->super_shift = pixel_t(m.super_shift);
        return h;
    }

    void delete_font(litehtml::uint_ptr hFont) override
    {
        if (m_host.delete_font) m_host.delete_font(m_host.user, hFont);
    }

    pixel_t text_width(const char* text, litehtml::uint_ptr hFont) override
    {
        if (!m_host.text_width) return pixel_t(0);
        return pixel_t(m_host.text_width(m_host.user, text ? text : "", hFont));
    }

    // ---- 文字 ----
    void draw_text(litehtml::uint_ptr, const char* text, const litehtml::draw_text_opt& opt) override
    {
        if (!m_host.draw_text || !text) return;
        fun_clip clip;
        fill_clip(opt.clip, &clip);
        m_host.draw_text(m_host.user, text, opt.font, to_color_fg(opt.color), to_rect(opt.pos), &clip);
    }

    // ---- 列表标记 ----
    void draw_list_marker(litehtml::uint_ptr, const litehtml::list_marker& marker,
                          const litehtml::clipping* clip) override
    {
        if (!m_host.draw_list_marker) return;
        fun_list_marker m;
        m.marker_type   = static_cast<int32_t>(marker.marker_type);
        m.color         = to_color_fg(marker.color);
        m.pos           = to_rect(marker.pos);
        m.index         = marker.index;
        m.image_id      = marker.image_id.has_value() ? static_cast<uintptr_t>(*marker.image_id) : 0;
        m.font          = marker.font;
        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_list_marker(m_host.user, &m, &c);
    }

    // ---- 背景 ----
    void draw_solid_fill(litehtml::uint_ptr, const litehtml::background_layer& layer, const litehtml::web_color& color,
                         const litehtml::clipping* clip) override
    {
        if (!m_host.draw_solid_fill) return;
        fun_bg_layer l;
        fill_bg_layer(layer, &l);
        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_solid_fill(m_host.user, &l, to_color_bg(color), &c);
    }

    void draw_linear_gradient(litehtml::uint_ptr, const litehtml::background_layer& layer,
                              const litehtml::background_layer::linear_gradient& gradient,
                              const litehtml::clipping* clip) override
    {
        std::vector<fun_stop> stops;
        stops.reserve(gradient.color_points.size());
        for (const auto& cp : gradient.color_points)
            stops.push_back(fun_stop{cp.offset, to_color_bg(cp.color)});

        fun_gradient g{};
        g.kind       = FUN_GRADIENT_LINEAR;
        g.stop_count = static_cast<int32_t>(stops.size());
        g.stops      = stops.empty() ? nullptr : stops.data();
        g.ax         = gradient.start.x;
        g.ay         = gradient.start.y;
        g.bx         = gradient.end.x;
        g.by         = gradient.end.y;

        emit_gradient(&layer, &g, clip);
    }

    void draw_radial_gradient(litehtml::uint_ptr, const litehtml::background_layer& layer,
                              const litehtml::background_layer::radial_gradient& gradient,
                              const litehtml::clipping* clip) override
    {
        std::vector<fun_stop> stops;
        stops.reserve(gradient.color_points.size());
        for (const auto& cp : gradient.color_points)
            stops.push_back(fun_stop{cp.offset, to_color_bg(cp.color)});

        fun_gradient g{};
        g.kind       = FUN_GRADIENT_RADIAL;
        g.stop_count = static_cast<int32_t>(stops.size());
        g.stops      = stops.empty() ? nullptr : stops.data();
        g.cx         = gradient.position.x;
        g.cy         = gradient.position.y;
        g.rx         = gradient.radius.x;
        g.ry         = gradient.radius.y;

        emit_gradient(&layer, &g, clip);
    }

    void draw_conic_gradient(litehtml::uint_ptr, const litehtml::background_layer& layer,
                             const litehtml::background_layer::conic_gradient& gradient,
                             const litehtml::clipping* clip) override
    {
        std::vector<fun_stop> stops;
        stops.reserve(gradient.color_points.size());
        for (const auto& cp : gradient.color_points)
            stops.push_back(fun_stop{cp.offset, to_color_bg(cp.color)});

        fun_gradient g{};
        g.kind       = FUN_GRADIENT_CONIC;
        g.stop_count = static_cast<int32_t>(stops.size());
        g.stops      = stops.empty() ? nullptr : stops.data();
        g.cx         = gradient.position.x;
        g.cy         = gradient.position.y;
        g.rx         = gradient.radius;
        g.ry         = gradient.angle;

        emit_gradient(&layer, &g, clip);
    }

    // ---- 边框 ----
    void draw_borders(litehtml::uint_ptr, const litehtml::borders& borders, const litehtml::position& draw_pos,
                      bool root, const litehtml::clipping* clip) override
    {
        if (!m_host.draw_borders) return;

        fun_borders b;
        b.top    = to_edge(borders.top);
        b.right  = to_edge(borders.right);
        b.bottom = to_edge(borders.bottom);
        b.left   = to_edge(borders.left);

        const border_radiuses& r = borders.radius;
        b.radius_tl_x = r.top_left_x.value();
        b.radius_tl_y = r.top_left_y.value();
        b.radius_tr_x = r.top_right_x.value();
        b.radius_tr_y = r.top_right_y.value();
        b.radius_br_x = r.bottom_right_x.value();
        b.radius_br_y = r.bottom_right_y.value();
        b.radius_bl_x = r.bottom_left_x.value();
        b.radius_bl_y = r.bottom_left_y.value();

        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_borders(m_host.user, &b, to_rect(draw_pos), root ? 1 : 0, &c);
    }

    // ---- 图片 ----
    litehtml::uint_ptr load_image(const std::string& src, const std::string& baseurl, bool redraw_on_ready) override
    {
        if (!m_host.load_image) return 0;
        return m_host.load_image(m_host.user, src.c_str(), baseurl.c_str(), redraw_on_ready ? 1 : 0);
    }

    void get_image_size(litehtml::uint_ptr image_id, litehtml::size& sz) override
    {
        int32_t w = 0, h = 0;
        if (m_host.get_image_size) m_host.get_image_size(m_host.user, image_id, &w, &h);
        sz.width  = pixel_t(w);
        sz.height = pixel_t(h);
    }

    void draw_image(litehtml::uint_ptr, const litehtml::background_layer& layer, litehtml::uint_ptr image_id,
                    const litehtml::clipping* clip) override
    {
        if (!m_host.draw_image) return;
        fun_bg_layer l;
        fill_bg_layer(layer, &l);
        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_image(m_host.user, &l, image_id, &c);
    }

    // ---- 表单小部件 ----
    void draw_combobox_marker(litehtml::uint_ptr, const litehtml::position& pos, const litehtml::web_color& color,
                              const litehtml::clipping* clip) override
    {
        if (!m_host.draw_combobox_marker) return;
        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_combobox_marker(m_host.user, to_rect(pos), to_color_fg(color), &c);
    }

    void draw_checkbox_marker(litehtml::uint_ptr, const litehtml::position& pos, const litehtml::web_color& color,
                              const litehtml::clipping* clip) override
    {
        if (!m_host.draw_checkbox_marker) return;
        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_checkbox_marker(m_host.user, to_rect(pos), to_color_fg(color), &c);
    }

    // ---- 环境 ----
    pixel_t pt_to_px(float pt) const override
    {
        if (m_host.pt_to_px) return pixel_t(m_host.pt_to_px(m_host.user, pt));
        return pixel_t(pt * 96.0f / 72.0f);
    }

    pixel_t get_default_font_size() const override
    {
        if (m_host.get_default_font_size) return pixel_t(m_host.get_default_font_size(m_host.user));
        return pixel_t(16);
    }

    const char* get_default_font_name() const override
    {
        if (m_host.get_default_font_name) return m_host.get_default_font_name(m_host.user);
        return "Segoe UI";
    }

    void get_viewport(litehtml::position& vp) const override
    {
        vp.x      = 0;
        vp.y      = 0;
        vp.width  = pixel_t(m_vw);
        vp.height = pixel_t(m_vh);
    }

    void get_media_features(litehtml::media_features& media) const override
    {
        int32_t w = m_vw, h = m_vh, bits = 32, dpi = 96;
        if (m_host.get_media_features)
            m_host.get_media_features(m_host.user, &w, &h, &bits, &dpi);
        media.type       = litehtml::media_type_screen;
        media.width      = w;
        media.height     = h;
        media.color      = bits;
        media.color_index = 0;
        media.monochrome = 0;
        media.resolution = dpi;
    }

    void get_language(std::string& language, std::string& culture) const override
    {
        char lang[32]    = {0};
        char cultureBuf[32] = {0};
        if (m_host.get_language)
            m_host.get_language(m_host.user, lang, sizeof(lang), cultureBuf, sizeof(cultureBuf));
        language = lang[0] ? lang : "zh";
        culture  = cultureBuf[0] ? cultureBuf : "CN";
    }

    // ---- 文本处理 ----
    void transform_text(std::string& text, litehtml::text_transform tt) override
    {
        if (!m_host.transform_text || text.empty()) return;
        std::vector<char> buf(text.size() * 4 + 64);
        int32_t n = m_host.transform_text(m_host.user, buf.data(), static_cast<int32_t>(buf.size()),
                                          static_cast<int32_t>(tt));
        if (n > 0 && static_cast<size_t>(n) < buf.size())
        {
            text.assign(buf.data(), static_cast<size_t>(n));
        }
    }

    void import_css(std::string& text, const std::string& url, std::string& baseurl) override
    {
        LITEHTML_PERF_SCOPE("ia: all");
        if (!m_host.import_css) return;
        // 512 KB 的接收缓冲够一张正常样式表；真正的上限在 Zig 侧（css.Caps.max_sheet_bytes）
        //
        // 这里必须**复用**缓冲，不能每次新建：`std::vector<char> v(512*1024)` 是值初始化，
        // 每来一张表就 512 KB 全清零 + 一次大块分配。必应把样式切成 90 多个小表，
        // 连续 94 次 = 48 MB 的重复清零 —— 实测 debug 下吃掉 2.2 秒（el_link 埋点）。
        // 用裸 new char[]（不初始化）+ thread_local 复用，只分配一次。
        static thread_local std::unique_ptr<char[]> css_rx;
        static thread_local std::unique_ptr<char[]> css_base;
        if (!css_rx) css_rx.reset(new char[kCssRxBytes]);
        if (!css_base) css_base.reset(new char[kCssBaseBytes]);
        char* const buf = css_rx.get();
        char* const basebuf = css_base.get();
        basebuf[0] = 0;
        int32_t n;
        {
            LITEHTML_PERF_SCOPE("ia: call");
            n = m_host.import_css(m_host.user, buf, static_cast<int32_t>(kCssRxBytes), url.c_str(),
                                  baseurl.c_str(), basebuf, static_cast<int32_t>(kCssBaseBytes));
        }
        if (n > 0 && static_cast<size_t>(n) < kCssRxBytes)
        {
            LITEHTML_PERF_SCOPE("ia: assign");
            text.assign(buf, static_cast<size_t>(n));
        }
        // 宿主把这张表的绝对地址回填进 basebuf
        // 宿主回填了这张表的绝对地址 → 交给 litehtml 当本表 baseurl；
        // 没回填就沿用传进来的值（<link> 时是空串，@import 时是父表地址）
        if (basebuf[0] != 0)
        {
            LITEHTML_PERF_SCOPE("ia: base");
            baseurl.assign(basebuf);
        }
    }

    // ---- 壳与事件 ----
    void set_caption(const char* caption) override
    {
        if (m_host.set_caption) m_host.set_caption(m_host.user, caption ? caption : "");
    }

    void set_base_url(const char* base_url) override
    {
        if (m_host.set_base_url) m_host.set_base_url(m_host.user, base_url ? base_url : "");
    }

    void link(const std::shared_ptr<litehtml::document>&, const litehtml::element::ptr&) override {}

    void on_anchor_click(const char* url, const litehtml::element::ptr&) override
    {
        if (m_host.on_anchor_click) m_host.on_anchor_click(m_host.user, url ? url : "");
    }

    void on_mouse_event(const litehtml::element::ptr&, litehtml::mouse_event event) override
    {
        if (m_host.on_mouse_event) m_host.on_mouse_event(m_host.user, 0, static_cast<int32_t>(event));
    }

    void set_cursor(const char* cursor) override
    {
        if (m_host.set_cursor) m_host.set_cursor(m_host.user, cursor ? cursor : "");
    }

    litehtml::element::ptr create_element(const char* tag_name, const litehtml::string_map& attributes,
                                          const std::shared_ptr<litehtml::document>&) override
    {
        ++g_calls_create_element;
        if (!m_host.create_element) return nullptr;

        std::vector<const char*> keys;
        std::vector<const char*> vals;
        keys.reserve(attributes.size());
        vals.reserve(attributes.size());
        for (const auto& kv : attributes)
        {
            keys.push_back(kv.first.c_str());
            vals.push_back(kv.second.c_str());
        }
        int32_t made = m_host.create_element(m_host.user, tag_name ? tag_name : "",
                                             keys.empty() ? nullptr : keys.data(),
                                             vals.empty() ? nullptr : vals.data(),
                                             static_cast<int32_t>(keys.size()));
        return made ? litehtml::element::ptr() : nullptr; // 二期由宿主回传真实元素
    }

  private:
    void emit_gradient(const litehtml::background_layer* layer, const fun_gradient* g,
                       const litehtml::clipping* clip)
    {
        if (!m_host.draw_gradient) return;
        fun_bg_layer l;
        fill_bg_layer(*layer, &l);
        fun_clip c;
        fill_clip(clip, &c);
        m_host.draw_gradient(m_host.user, &l, g, &c);
    }

    fun_host m_host;
    int32_t     m_vw = 1024;
    int32_t     m_vh = 768;
};

// ---------------------------------------------------------------------------
// C ABI 实现
// ---------------------------------------------------------------------------
extern "C" {

void* fun_canvas_create(const fun_host* host)
{
    if (!host) return nullptr;
    return new zig_canvas(*host);
}

void fun_canvas_destroy(void* canvas)
{
    delete static_cast<zig_canvas*>(canvas);
}

void fun_canvas_set_viewport(void* canvas, int32_t width, int32_t height)
{
    if (!canvas) return;
    static_cast<zig_canvas*>(canvas)->set_viewport_size(width, height);
}

void* fun_doc_create(void* canvas, const char* html, int32_t html_len)
{
    if (!canvas || !html) return nullptr;
    std::string src(html, html_len > 0 ? static_cast<size_t>(html_len) : std::strlen(html));
    // T28-B：litehtml 的根元素没有 initial containing block，`html{height:100%}` 会被
    // 算成 0，于是 `body{height:100%}`、`.hpapp{height:100%}`、`.hp_body{height:100%}`
    // 这一整条链全塌成 0，再被 `overflow:hidden` 一裁 —— 必应首页因此整页空白（实测
    // elems=274 正常建树、layout 只跑 12.8 ms、可滚高度 0、只剩 position:fixed 的
    // 19 个形状）。把视口高作为 html 的确定高度注进去，让百分比链有基。只对写了
    // `height:100%` 的页面生效，按内容撑高的普通页面不受影响。
    {
        const int32_t vh = static_cast<zig_canvas*>(canvas)->vh();
        g_t28b_inj = 0;
        if (vh > 0) {
            char inj[128];
            std::snprintf(inj, sizeof(inj), "<style>html{height:%dpx !important;}</style>", vh);
            size_t at = src.find("</head>");
            if (at == std::string::npos) at = src.find("<body");
            if (at == std::string::npos) at = 0;
            src.insert(at, inj);
            g_t28b_inj = vh;
        }
    }
    // T24-0：[phase2] 的真实入口在这里 —— gumbo 是 createFromString 内部直接调的，
    // 原来埋在 append_children_from_string（JS 改 DOM 那条路）所以永远是 0。
    g_calls_create_element = 0;
    // P1-CS：三段样式计时按页清零（与 g_t24_* 不同，那对是全局累计、由读方取差值）
    g_p1_cs_ns[0] = g_p1_cs_ns[1] = g_p1_cs_ns[2] = 0;
    g_p1_cs_calls = 0;
    const uint64_t t_create0 = fun_adapter_now_ns();
    auto doc = litehtml::document::createFromString(src, static_cast<zig_canvas*>(canvas));
    // 2026-12-23：从「全局累计」改成「本页值」——原来只累加不清零，[phase2] 打出来的
    // create=533.0 是四页之和，读的人会把它当单页耗时（这一条在 P1-CS 测量里踩过）。
    // 唯一的读方是 page.zig 的 [phase2]，probe_parse 不读，改成按页不影响任何既有断言。
    g_t24_create_ns = fun_adapter_now_ns() - t_create0;
    g_t24_elems = static_cast<uint64_t>(g_calls_create_element);
    if (!doc) return nullptr;
    return new litehtml::document::ptr(doc);
}

void fun_doc_destroy(void* doc)
{
    delete static_cast<litehtml::document::ptr*>(doc);
}

// 注意：document::render() 的返回值是根渲染盒的内容高度，不含 <html>/<body> 外边距，
// 不是页面总高。页面总高要用 document::height()。
float fun_doc_render(void* doc, int32_t max_width)
{
    if (!doc) return 0.0f;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    d->render(pixel_t(max_width));
    return d->height().value();
}

float fun_doc_width(void* doc)
{
    if (!doc) return 0.0f;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    return d->width().value();
}

void fun_doc_draw(void* doc, int32_t offset_x, int32_t offset_y, const fun_rect* clip)
{
    if (!doc) return;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    if (clip)
    {
        litehtml::position pos(pixel_t(clip->x), pixel_t(clip->y), pixel_t(clip->w), pixel_t(clip->h));
        d->draw(0, pixel_t(offset_x), pixel_t(offset_y), &pos);
    }
    else
    {
        d->draw(0, pixel_t(offset_x), pixel_t(offset_y), nullptr);
    }
}

void fun_doc_set_viewport(void* doc, int32_t width, int32_t height)
{
    (void)doc;
    (void)width;
    (void)height;
    // 视口变化通过 fun_canvas_set_viewport 生效，下次 render 会重新排版。
}

// ---------------------------------------------------------------------------
// T28-B：布局体检
//
// 必应首页 elems=274、layout 只跑 12.8 ms、最终只画出 19 个形状。光看 shapes 数
// 判不出「元素被排到哪去了」，所以这里在 render 之后把整棵元素树走一遍，按落点
// 分类计数：宽高是否为正、落点在不在视口里、有文字的节点有几个、文字跑到视口外的
// 有几个。数据经 fun_stat_dom_get 交给 Zig 侧打印，跟 g_t24_elems 同一套做法 ——
// 不让 C++ 自己写日志文件，格式和落点统一归 Zig。
// ---------------------------------------------------------------------------
namespace
{
void dom_stat_walk(const std::shared_ptr<litehtml::element>& root, int32_t vw, int32_t vh)
{
    if (!root) return;
    struct item_t
    {
        std::shared_ptr<litehtml::element> el;
        int32_t depth;
    };
    std::vector<item_t> stack;
    stack.push_back(item_t{root, 0});
    while (!stack.empty())
    {
        const item_t it = stack.back();
        stack.pop_back();
        std::shared_ptr<litehtml::element> el = it.el;
        if (!el) continue;
        g_ds[0] += 1;
        const litehtml::position p = el->get_placement();
        const int64_t pw = static_cast<int64_t>(p.width.value());
        const int64_t ph = static_cast<int64_t>(p.height.value());
        const int64_t px = static_cast<int64_t>(p.x.value());
        const int64_t py = static_cast<int64_t>(p.y.value());
        if (pw > 0 && ph > 0) g_ds[1] += 1;
        if (px + pw > 0 && py + ph > 0 && px < vw && py < vh) g_ds[2] += 1;
        if (ph <= 0) g_ds[3] += 1;
        if (pw <= 0) g_ds[4] += 1;
        std::string text;
        el->get_text(text);
        if (!text.empty())
        {
            g_ds[5] += 1;
            g_ds[6] += static_cast<int64_t>(text.size());
            if (py >= vh || px >= vw) g_ds[7] += 1;
            // 有字 + 有尺寸 + 落点在视口内 —— 这才是「本来就该画出字」的节点。
            // 它跟 shapes 数对不上，就说明问题在绘制/裁剪，不在布局。
            if (pw > 0 && ph > 0 && px + pw > 0 && py + ph > 0 && px < vw && py < vh) g_ds[10] += 1;
        }
        if (py + ph > g_ds[8]) g_ds[8] = py + ph;
        if (px + pw > g_ds[9]) g_ds[9] = px + pw;
        // 浅层塌陷盒子：宽撑开了却高 0，正是裁剪链的源头
        if (it.depth <= 3 && pw > 0 && ph <= 0 && g_zc_n < 8)
        {
            const char* tag = el->get_tagName() ? el->get_tagName() : "?";
            const char* cls = el->get_attr("class");
            char buf[288];
            std::snprintf(buf, sizeof(buf), "%s[%.40s] xy=%d,%d wh=%d,%d d=%d",
                          tag, cls ? cls : "", static_cast<int>(px), static_cast<int>(py),
                          static_cast<int>(pw), static_cast<int>(ph), static_cast<int>(it.depth));
            g_zc_desc[g_zc_n] = buf;
            g_zc_n += 1;
        }
        for (const auto& ch : el->children()) stack.push_back(item_t{ch, it.depth + 1});
    }
}
} // namespace

void fun_doc_stat(void* doc, int32_t viewport_w, int32_t viewport_h)
{
    for (int i = 0; i < 12; ++i) g_ds[i] = 0;
    g_zc_n = 0;
    if (!doc) return;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    dom_stat_walk(d->root(), viewport_w, viewport_h);
}

int64_t fun_stat_dom_get(int32_t which)
{
    if (which == 11) return g_t28b_inj;
    if (which < 0 || which > 10) return 0;
    return g_ds[which];
}

int64_t fun_stat_zc_count(void) { return g_zc_n; }

const char* fun_stat_zc_desc(int32_t idx)
{
    if (idx < 0 || idx >= g_zc_n) return nullptr;
    return g_zc_desc[idx].c_str();
}

// ---------------------------------------------------------------------------
// 可变树（T7-D）
//
// 全部落在 litehtml 的公开 API 上，没有改上游一行代码：
//   属性变化：element::set_attr → parse_attributes → compute_styles → document::invalidate_layout_cache
//   内容变化：document::append_children_from_string（内部 gumbo 解析片段 + 应用样式 + rebuild_render_tree）
// ---------------------------------------------------------------------------
namespace
{
    inline element* as_el(fun_node n)
    {
        return reinterpret_cast<element*>(n);
    }

    inline fun_node as_node(element* e)
    {
        return reinterpret_cast<fun_node>(e);
    }

    // 标签名比较：ASCII 大小写不敏感（litehtml 自己也是这么比的）
    inline bool tag_name_eq(const char* a, const char* b)
    {
        if (!a || !b) return false;
        for (; *a && *b; ++a, ++b)
        {
            char ca = *a, cb = *b;
            if (ca >= 'A' && ca <= 'Z') ca = static_cast<char>(ca - 'A' + 'a');
            if (cb >= 'A' && cb <= 'Z') cb = static_cast<char>(cb - 'A' + 'a');
            if (ca != cb) return false;
        }
        return *a == '\0' && *b == '\0';
    }

    // 深度优先找第 index 个 tag 匹配的后代（不含 node 自身）
    element* find_nth(element* node, const char* tag, int32_t index, int32_t& seen)
    {
        if (!node) return nullptr;
        for (const auto& child : node->children())
        {
            if (!child) continue;
            if (tag_name_eq(child->get_tagName(), tag))
            {
                if (seen == index) return child.get();
                ++seen;
            }
            if (element* hit = find_nth(child.get(), tag, index, seen)) return hit;
        }
        return nullptr;
    }
} // namespace

fun_node fun_doc_root(void* doc)
{
    if (!doc) return 0;
    auto& d  = *static_cast<litehtml::document::ptr*>(doc);
    auto  rt = d->root();
    return as_node(rt.get());
}

fun_node fun_node_find(void* doc, fun_node node, const char* tag, int32_t index)
{
    if (!doc || !tag) return 0;
    auto&     d    = *static_cast<litehtml::document::ptr*>(doc);
    element*  from = node ? as_el(node) : d->root().get();
    int32_t   seen = 0;
    return as_node(find_nth(from, tag, index, seen));
}

int32_t fun_node_child_count(void* doc, fun_node node)
{
    (void)doc;
    element* e = as_el(node);
    if (!e) return 0;
    return static_cast<int32_t>(e->children().size());
}

int32_t fun_node_get_attr(void* doc, fun_node node, const char* name, char* out, int32_t cap)
{
    (void)doc;
    element* e = as_el(node);
    if (!e || !name || !out || cap <= 0) return 0;
    const char* v = e->get_attr(name, nullptr);
    if (!v) return 0;
    const int32_t n = static_cast<int32_t>(std::strlen(v));
    const int32_t w = n < cap - 1 ? n : cap - 1;
    std::memcpy(out, v, static_cast<size_t>(w));
    out[w] = '\0';
    return w;
}

int32_t fun_node_set_attr(void* doc, fun_node node, const char* name, const char* value)
{
    if (!doc || !name) return 0;
    element* e = as_el(node);
    if (!e) return 0;

    e->set_attr(name, value ? value : "");
    // set_attr 只更新属性表：不重算样式、不 invalidate。必须手动补齐后面两步。
    e->parse_attributes();
    e->compute_styles(true);

    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    d->invalidate_layout_cache();
    return 1;
}

int32_t fun_node_set_html(void* doc, fun_node node, const char* html, int32_t replace)
{
    if (!doc || !html) return 0;
    element* e = as_el(node);
    if (!e) return 0;

    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    d->append_children_from_string(*e, html, replace != 0);
    return 1;
}

fun_node fun_node_append_child_html(void* doc, fun_node node, const char* html)
{
    if (!doc || !node || !html) return 0;
    element* e = as_el(node);
    if (!e) return 0;

    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    // replace = false：追加到末尾。内部会 gumbo 解析片段 + 重算样式 + rebuild_render_tree
    // （rebuild_render_tree 是 private，公开路径只有这一个）
    d->append_children_from_string(*e, html, false);

    const auto& kids = e->children();
    if (kids.empty()) return 0;
    return as_node(kids.back().get());
}

uint64_t fun_doc_layout_generation(void* doc)
{
    if (!doc) return 0;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    return d->layout_generation();
}

// ---------------------------------------------------------------------------
// T24-0 埋点读数
//
// 累加全在 document.cpp（parse / rebuild / layout 只有它知道边界），这里只是把
// extern "C" 的全局转出来 —— 结构体不跨 ABI，裸 uint64_t 才跨得干净。
// ---------------------------------------------------------------------------
extern "C"
{
    extern uint64_t fun_stat_dom_n;
    extern uint64_t fun_stat_parse_ns;
extern uint64_t fun_stat_gumbo_ns;
    extern uint64_t fun_stat_rebuild_ns;
    extern uint64_t fun_stat_dom_max_ns;
    extern uint64_t fun_stat_layout_ns;
    extern uint64_t fun_stat_layout_n;

    uint64_t fun_stat_dom_n_get(void) { return fun_stat_dom_n; }
uint64_t fun_stat_gumbo_ns_get(void) { return fun_stat_gumbo_ns; }
uint64_t fun_stat_create_ns_get(void) { return g_t24_create_ns; }
uint64_t fun_stat_elems_get(void) { return g_t24_elems; }
    // P1-CS：compute_styles 三段裸计时（由 html_tag.cpp 定义，读方在 C 链接里导出）
    uint64_t fun_stat_p1_cs_ns_get(int32_t idx) { return (idx >= 0 && idx < 3) ? g_p1_cs_ns[idx] : 0; }
    uint64_t fun_stat_p1_cs_calls_get(void) { return g_p1_cs_calls; }
    uint64_t fun_stat_parse_ns_get(void) { return fun_stat_parse_ns; }
    uint64_t fun_stat_rebuild_ns_get(void) { return fun_stat_rebuild_ns; }
    uint64_t fun_stat_dom_max_ns_get(void) { return fun_stat_dom_max_ns; }
    uint64_t fun_stat_layout_ns_get(void) { return fun_stat_layout_ns; }
    uint64_t fun_stat_layout_n_get(void) { return fun_stat_layout_n; }
}

// 命中测试：只问「这点下面是谁」，不产生任何副作用。
//
// 走 root_render()->get_element_by_point(...)，这是 document::on_mouse_over 内部
// 用的同一个函数；不走 on_mouse_over 是因为那条路会改 m_over_element、设置光标、
// 触发 on_mouse_event 回调，探针里连调几十个点会把状态搅乱。
// client_x/client_y 与 x/y 取同一个值：不滚动时文档坐标 == 视口坐标。
fun_node fun_doc_hit_test(void* doc, int32_t x, int32_t y)
{
    if (!doc) return 0;
    auto& d = *static_cast<litehtml::document::ptr*>(doc);
    auto  rr = d->root_render();
    if (!rr) return 0;
    auto el = rr->get_element_by_point(pixel_t(x), pixel_t(y), pixel_t(x), pixel_t(y),
                                       pixel_t(x), pixel_t(y), nullptr);
    return as_node(el.get());
}

// 调试钩子：FUN_DBG_CHILDAT=1 时把每次调用的句柄打出来（只用于定位悬垂指针，
// 默认关闭，不进产品路径）。
static bool dbg_childat_on()
{
    static int v = -1;
    if (v < 0)
    {
        const char* e = getenv("FUN_DBG_CHILDAT");
        v = (e && e[0] == '1') ? 1 : 0;
    }
    return v == 1;
}

fun_node fun_node_element_child_at(void* doc, fun_node node, int32_t index)
{
    (void)doc;
    if (dbg_childat_on())
        fprintf(stderr, "[childat] node=0x%llx idx=%d\n", (unsigned long long)(uintptr_t)node, (int)index);
    element* e = as_el(node);
    if (!e || index < 0) return 0;
    int32_t seen = 0;
    for (const auto& ch : e->children())
    {
        if (!ch || ch->is_text()) continue;
        if (seen == index) return as_node(ch.get());
        ++seen;
    }
    return 0;
}

int32_t fun_node_placement(void* doc, fun_node node, int32_t* out_xywh)
{
    (void)doc;
    element* e = as_el(node);
    if (!e || !out_xywh) return 0;
    const position p = e->get_placement();
    // position 没有 is_visible()：用「有没有面积」判断（不可见/未布局的元素宽高为 0）
    if (p.width <= 0_px || p.height <= 0_px) return 0;
    out_xywh[0] = to_i(p.x);
    out_xywh[1] = to_i(p.y);
    out_xywh[2] = to_i(p.width);
    out_xywh[3] = to_i(p.height);
    return 1;
}


fun_node fun_node_parent(void* doc, fun_node node)
{
    (void)doc;
    element* e = as_el(node);
    if (!e) return 0;
    auto p = e->parent();
    return p ? as_node(p.get()) : 0;
}
namespace
{
// display 枚举 → CSS 文本。没用到的分支先给最接近的名字，够 JS 判断用。
const char* display_name(style_display d)
{
    switch(d)
    {
        case display_none: return "none";
        case display_block: return "block";
        case display_inline: return "inline";
        case display_inline_block: return "inline-block";
        case display_inline_table: return "inline-table";
        case display_list_item: return "list-item";
        case display_table: return "table";
        case display_table_caption: return "table-caption";
        case display_table_cell: return "table-cell";
        case display_table_column: return "table-column";
        case display_table_column_group: return "table-column-group";
        case display_table_footer_group: return "table-footer-group";
        case display_table_header_group: return "table-header-group";
        case display_table_row: return "table-row";
        case display_table_row_group: return "table-row-group";
        case display_inline_text: return "inline";
        case display_flex: return "flex";
        case display_inline_flex: return "inline-flex";
        case display_grid: return "grid";
        case display_inline_grid: return "inline-grid";
        case display_contents: return "contents";
    }
    return "block";
}

const char* position_name(element_position p)
{
    switch(p)
    {
        case element_position_relative: return "relative";
        case element_position_absolute: return "absolute";
        case element_position_fixed: return "fixed";
        case element_position_sticky: return "sticky";
        case element_position_static: break;
    }
    return "static";
}

const char* visibility_name(visibility v)
{
    switch(v)
    {
        case visibility_visible: return "visible";
        case visibility_hidden: return "hidden";
        case visibility_collapse: return "collapse";
    }
    return "visible";
}

const char* font_style_name(font_style s)
{
    switch(s)
    {
        case font_style_italic: return "italic";
        case font_style_normal: break;
    }
    return "normal";
}

// #rrggbb；带 alpha 时给 rgba(r, g, b, a)
int32_t format_color(web_color c, char* out, int32_t cap)
{
    int n;
    if(c.alpha >= 255)
        n = std::snprintf(out, static_cast<size_t>(cap), "#%02x%02x%02x", c.red, c.green, c.blue);
    else
        n = std::snprintf(out, static_cast<size_t>(cap), "rgba(%d, %d, %d, %.2f)", c.red, c.green, c.blue,
                          static_cast<double>(c.alpha) / 255.0);
    if(n <= 0) return 0;
    return n < cap - 1 ? n : cap - 1;
}

int32_t copy_text(const char* s, char* out, int32_t cap)
{
    if(!s) return 0;
    const int32_t n = static_cast<int32_t>(std::strlen(s));
    const int32_t w = n < cap - 1 ? n : cap - 1;
    std::memcpy(out, s, static_cast<size_t>(w));
    out[w] = '\0';
    return w;
}

// 数值 + px 后缀；b_extra_suffix 为 false 时只给数字（给 opacity / z-index 用）
int32_t format_number(double v, bool px_suffix, char* out, int32_t cap)
{
    int n;
    if(px_suffix)
        n = std::snprintf(out, static_cast<size_t>(cap), "%gpx", v);
    else
        n = std::snprintf(out, static_cast<size_t>(cap), "%g", v);
    if(n <= 0) return 0;
    return n < cap - 1 ? n : cap - 1;
}

bool prop_is(const char* a, const char* b)
{
    return std::strcmp(a, b) == 0;
}
} // namespace

int32_t fun_node_computed_style(void* doc, fun_node node, const char* prop, char* out, int32_t cap)
{
    (void)doc;
    element* e = as_el(node);
    if(!e || !prop || !out || cap <= 1) return 0;
    out[0] = '\0';

    const css_properties& css = e->css();
    const font_description& f = css.get_font_description();

    if(prop_is(prop, "display")) return copy_text(display_name(css.get_display()), out, cap);
    if(prop_is(prop, "position")) return copy_text(position_name(css.get_position()), out, cap);
    if(prop_is(prop, "visibility")) return copy_text(visibility_name(css.get_visibility()), out, cap);
    if(prop_is(prop, "font-style")) return copy_text(font_style_name(f.style), out, cap);
    if(prop_is(prop, "font-family")) return copy_text(f.family.c_str(), out, cap);
    if(prop_is(prop, "color")) return format_color(css.get_color(), out, cap);
    if(prop_is(prop, "background-color")) return format_color(css.get_bg().m_color, out, cap);

    // width/height 给**使用值**（布局之后的 px）：JS 量元素就是干这个的，
    // 报计算值里的 auto / 百分比对调用方没用。
    if(prop_is(prop, "width") || prop_is(prop, "height"))
    {
        const position p = e->get_placement();
        const int32_t px = prop_is(prop, "width") ? to_i(p.width) : to_i(p.height);
        return format_number(static_cast<double>(px), true, out, cap);
    }

    if(prop_is(prop, "font-size")) return format_number(static_cast<double>(f.size), true, out, cap);
    if(prop_is(prop, "font-weight")) return format_number(f.weight, false, out, cap);
    if(prop_is(prop, "opacity")) return format_number(static_cast<double>(css.get_opacity()), false, out, cap);
    if(prop_is(prop, "z-index")) return format_number(css.get_z_index(), false, out, cap);

    return 0;   // 不认识的属性 → 0，JS 侧回 ""
}

// ---------------------------------------------------------------------------
// 树遍历：把 litehtml 已经解析好的树镜像进 JS 层（T7-E C16）
//
// 索引口径一律是 element::children()——元素和文本段混排。上面那个
// fun_node_element_child_at 只走元素，够「贴指针」用，但镜像整棵树必须看得见文本。
// ---------------------------------------------------------------------------

namespace
{
// 文本节点的 m_text 是原文；el_text::get_text 给了 collapse / text-transform 之后的显示文本，
// 站点读 textContent 要的是前者，所以这里取 m_text 的思路是：先试 get_text，
// 若元素不是文本段则返回空。
int32_t text_of(element* e, char* out, int32_t cap)
{
    if(!e || !out || cap <= 1) return 0;
    out[0] = '\0';
    if(!e->is_text()) return 0;
    std::string s;
    e->get_text(s);
    return copy_text(s.c_str(), out, cap);
}
} // namespace

int32_t fun_node_tag(void* doc, fun_node node, char* out, int32_t cap)
{
    (void)doc;
    element* e = as_el(node);
    if(!e || !out || cap <= 1) return 0;
    out[0] = '\0';
    if(e->is_text()) return 0;
    return copy_text(e->get_tagName(), out, cap);
}

int32_t fun_node_is_text(void* doc, fun_node node)
{
    (void)doc;
    element* e = as_el(node);
    return (e && e->is_text()) ? 1 : 0;
}

int32_t fun_node_text(void* doc, fun_node node, char* out, int32_t cap)
{
    (void)doc;
    return text_of(as_el(node), out, cap);
}

namespace
{
// 白名单：按名字问 get_attr。顺序稳定，命中才写。
// 只放「真 HTML 属性」——dump_get_attrs 那套是计算样式，别混进来。
const char* const kAttrNames[] = {
    "id", "class", "style", "href", "src", "srcset", "sizes", "alt", "title", "type",
    "name", "value", "placeholder", "rel", "target", "width", "height", "colspan", "rowspan",
    "lang", "dir", "role", "tabindex", "for", "action", "method", "charset", "content",
    "disabled", "checked", "selected", "readonly", "multiple", "autoplay", "controls",
    "loop", "muted", "poster", "preload", "async", "defer", "crossorigin", "referrerpolicy",
    "download", "form", "list", "min", "max", "step", "pattern", "autocomplete", "autofocus",
    "hidden", "spellcheck", "translate", "draggable", "contenteditable", "slot", "part",
    "itemprop", "itemscope", "itemtype", "data-testid", "aria-label", "aria-hidden",
    "aria-expanded", "aria-controls", "aria-haspopup", "aria-current", "aria-selected",
    "aria-disabled", "aria-checked", "aria-live", "viewBox", "fill", "stroke", "d", "xmlns",
};
} // namespace

int32_t fun_node_attrs_dump(void* doc, fun_node node, char* out, int32_t cap)
{
    (void)doc;
    element* e = as_el(node);
    if(!e || e->is_text() || !out || cap <= 1) return 0;
    int32_t w = 0;
    for(const char* nm : kAttrNames)
    {
        const char* v = e->get_attr(nm);
        if(!v) continue;
        const int32_t nlen = static_cast<int32_t>(std::strlen(nm));
        const int32_t vlen = static_cast<int32_t>(std::strlen(v));
        // 留 3 个字节给分隔符和结尾
        if(w + nlen + vlen + 3 >= cap) { out[w] = 0; return w; }
        std::memcpy(out + w, nm, static_cast<size_t>(nlen));
        w += nlen;
        out[w++] = 0x1F;
        std::memcpy(out + w, v, static_cast<size_t>(vlen));
        w += vlen;
        out[w++] = 0x1E;
    }
    out[w] = 0;
    return w;
}


fun_node fun_node_child_at2(void* doc, fun_node node, int32_t index)
{
    (void)doc;
    element* e = as_el(node);
    if(!e || index < 0) return 0;
    const auto& kids = e->children();
    if(index >= static_cast<int32_t>(kids.size())) return 0;
    return as_node(kids[static_cast<size_t>(index)].get());
}

// T27：主题参数的 C 入口。放在文件末尾这个 extern "C" 块里，和别的对外函数一处，
// 不用担心中间匿名 namespace 的链接属性。
void fun_theme_set(int32_t dark,
                   int32_t bg_r, int32_t bg_g, int32_t bg_b,
                   int32_t fg_r, int32_t fg_g, int32_t fg_b,
                   int32_t mid)
{
    theme_apply(dark, bg_r, bg_g, bg_b, fg_r, fg_g, fg_b, mid);
}

} // extern "C"
