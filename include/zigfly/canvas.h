// Zigfly 渲染层 C ABI
//
// 设计意图：
//   litehtml 是 C++ 类接口（std::shared_ptr / std::function / 虚函数表），Zig 无法安全继承。
//   这里把 document_container 的 30 个纯虚函数全部归一成 C 函数指针，由 Zig 侧提供实现。
//   适配器（src/platform/litehtml_adapter.cpp）只做类型转换，不含任何绘制逻辑。
//
// 约定：
//   - 所有字符串都是 UTF-8，以 '\0' 结尾，生命周期只在本次回调内有效（Zig 侧要用必须拷贝）。
//   - 所有矩形都是「文档坐标」，单位像素，原点在页面左上角。
//   - 所有颜色都是非预乘的 8 位 RGBA。
#ifndef ZIGFLY_CANVAS_H
#define ZIGFLY_CANVAS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct zigfly_rect
{
    int32_t x;
    int32_t y;
    int32_t w;
    int32_t h;
} zigfly_rect;

typedef struct zigfly_color
{
    uint8_t r;
    uint8_t g;
    uint8_t b;
    uint8_t a;
} zigfly_color;

// 裁剪区是「栈」：count = 0 表示不裁剪，count > 1 表示逐层求交。
#define ZIGFLY_MAX_CLIP_DEPTH 4

typedef struct zigfly_clip
{
    int32_t     count;
    zigfly_rect rects[ZIGFLY_MAX_CLIP_DEPTH];
} zigfly_clip;

typedef struct zigfly_font_desc
{
    const char* family; // 已解析的字体族名，可能是 "Segoe UI", "Microsoft YaHei"
    float       size;   // 像素
    int32_t     style;  // 0 = normal, 1 = italic
    int32_t     weight; // 100..900
    int32_t     decoration_line; // 位标志，见 litehtml text_decoration_line
    zigfly_color decoration_color;
    int32_t     decoration_thickness; // 像素，-1 表示由渲染器自定
} zigfly_font_desc;

typedef struct zigfly_font_metrics
{
    float   font_size;
    float   height;
    float   ascent;
    float   descent;
    float   x_height;
    float   ch_width;
    float   line_height;
    float   sub_shift;
    float   super_shift;
    int32_t draw_spaces;
} zigfly_font_metrics;

typedef struct zigfly_stop
{
    float        offset; // 0..1
    zigfly_color color;
} zigfly_stop;

typedef enum zigfly_gradient_kind
{
    ZIGFLY_GRADIENT_LINEAR = 0,
    ZIGFLY_GRADIENT_RADIAL = 1,
    ZIGFLY_GRADIENT_CONIC  = 2,
} zigfly_gradient_kind;

typedef struct zigfly_gradient
{
    int32_t               kind;
    int32_t               stop_count;
    const zigfly_stop*    stops;
    // linear: (ax, ay) -> (bx, by)
    float ax, ay, bx, by;
    // radial: 圆心 (cx, cy)，半径 (rx, ry)
    float cx, cy, rx, ry;
} zigfly_gradient;

typedef struct zigfly_edge
{
    float        width;
    int32_t      style; // 0 = none, 1 = solid, 其他见 litehtml border_style
    zigfly_color color;
} zigfly_edge;

typedef struct zigfly_borders
{
    zigfly_edge top;
    zigfly_edge right;
    zigfly_edge bottom;
    zigfly_edge left;
    // 四角圆角半径（x / y 分开，支持椭圆圆角）
    float radius_tl_x, radius_tl_y;
    float radius_tr_x, radius_tr_y;
    float radius_br_x, radius_br_y;
    float radius_bl_x, radius_bl_y;
} zigfly_borders;

// 背景层：background 属性的绘制范围与重复方式
typedef struct zigfly_bg_layer
{
    zigfly_rect border_box; // 绘制边界，超出即非法
    zigfly_rect clip_box;   // 额外裁剪
    zigfly_rect origin_box; // 背景定位原点
    int32_t     repeat;     // 0 repeat-x, 1 repeat-y, 2 repeat, 3 no-repeat, 4 space, 5 round
    int32_t     is_root;    // 根元素背景，可铺满视口
} zigfly_bg_layer;

typedef struct zigfly_list_marker
{
    int32_t      marker_type;
    zigfly_color color;
    zigfly_rect  pos;
    int32_t      index;
    uintptr_t    image_id; // 0 表示不是图片标记
    uintptr_t    font;
} zigfly_list_marker;

// ---------------------------------------------------------------------------
// 宿主回调：由 Zig 侧填充。任何字段为 NULL 都视为「不支持，静默跳过」。
// ---------------------------------------------------------------------------
typedef struct zigfly_host
{
    void* user;

    // == 字体 ==
    uintptr_t (*create_font)(void* user, const zigfly_font_desc* desc, zigfly_font_metrics* out_metrics);
    void (*delete_font)(void* user, uintptr_t font);
    float (*text_width)(void* user, const char* text, uintptr_t font);

    // == 文字 ==
    void (*draw_text)(void* user, const char* text, uintptr_t font, zigfly_color color, zigfly_rect pos,
                      const zigfly_clip* clip);

    // == 装饰 ==
    void (*draw_list_marker)(void* user, const zigfly_list_marker* marker, const zigfly_clip* clip);
    void (*draw_borders)(void* user, const zigfly_borders* borders, zigfly_rect draw_pos, int32_t is_root,
                         const zigfly_clip* clip);

    // == 背景 ==
    void (*draw_solid_fill)(void* user, const zigfly_bg_layer* layer, zigfly_color color, const zigfly_clip* clip);
    void (*draw_gradient)(void* user, const zigfly_bg_layer* layer, const zigfly_gradient* gradient,
                          const zigfly_clip* clip);

    // == 图片 ==
    uintptr_t (*load_image)(void* user, const char* src, const char* base_url, int32_t redraw_on_ready);
    void (*get_image_size)(void* user, uintptr_t image_id, int32_t* out_w, int32_t* out_h);
    void (*draw_image)(void* user, const zigfly_bg_layer* layer, uintptr_t image_id, const zigfly_clip* clip);

    // == 表单小部件（一期可留空） ==
    void (*draw_combobox_marker)(void* user, zigfly_rect pos, zigfly_color color, const zigfly_clip* clip);
    void (*draw_checkbox_marker)(void* user, zigfly_rect pos, zigfly_color color, const zigfly_clip* clip);

    // == 环境 ==
    float (*pt_to_px)(void* user, float pt);
    float (*get_default_font_size)(void* user);
    const char* (*get_default_font_name)(void* user);
    void (*get_viewport)(void* user, int32_t* out_w, int32_t* out_h);
    void (*get_media_features)(void* user, int32_t* out_width, int32_t* out_height, int32_t* out_color_bits,
                               int32_t* out_resolution_dpi);
    void (*get_language)(void* user, char* lang, int32_t lang_cap, char* culture, int32_t culture_cap);

    // == 文本处理 ==
    // 就地转换（大写/小写等），text 缓冲区容量 cap，返回写入字节数（不含 '\0'）。
    int32_t (*transform_text)(void* user, char* text, int32_t cap, int32_t text_transform_kind);
    // 请求外部 CSS。返回新文本长度（写入 out 缓冲区）或 0 表示未处理。
    int32_t (*import_css)(void* user, char* out, int32_t out_cap, const char* url, const char* base_url);

    // == 壳与事件 ==
    void (*set_caption)(void* user, const char* caption);
    void (*set_base_url)(void* user, const char* base_url);
    void (*on_anchor_click)(void* user, const char* url);
    void (*on_mouse_event)(void* user, uintptr_t element_handle, int32_t event); // 0 enter, 1 leave
    void (*set_cursor)(void* user, const char* cursor);
    // 返回 1 表示由宿主自行创建元素（二期接 JS 时用），0 表示用 litehtml 默认实现。
    int32_t (*create_element)(void* user, const char* tag_name, const char* const* attr_keys,
                              const char* const* attr_values, int32_t attr_count);
} zigfly_host;

// ---------------------------------------------------------------------------
// 画布（= document_container）
// ---------------------------------------------------------------------------
void* zigfly_canvas_create(const zigfly_host* host);
void  zigfly_canvas_destroy(void* canvas);
void  zigfly_canvas_set_viewport(void* canvas, int32_t width, int32_t height);

// ---------------------------------------------------------------------------
// 文档
// ---------------------------------------------------------------------------
void* zigfly_doc_create(void* canvas, const char* html, int32_t html_len);
void  zigfly_doc_destroy(void* doc);

// 返回排版后的页面总高度（document::height()，含根元素外边距）
float zigfly_doc_render(void* doc, int32_t max_width);

// 页面宽度
float zigfly_doc_width(void* doc);

// 平移画布原点后整体绘制；clip 传 NULL 表示不裁剪
void zigfly_doc_draw(void* doc, int32_t offset_x, int32_t offset_y, const zigfly_rect* clip);

// 视口尺寸变化（会触发重新排版，下次 render 生效）
void zigfly_doc_set_viewport(void* doc, int32_t width, int32_t height);

// ---------------------------------------------------------------------------
// 可变树（T7-D）
//
// litehtml 的树本来就是可改的，只是没对外暴露。这组接口把 element 树包成不透明句柄，
// 让宿主（以及将来的 JS 绑定层）能改节点后重新排版，而不必整份 HTML 重新解析。
//
// 句柄是 element* 的裸值，生命周期跟随文档：**文档销毁后所有句柄立即失效**。
// 句柄 0 表示无效。
//
// 两条改动的代价完全不同，别混用：
//   - 属性变化（zigfly_node_set_attr）：不动树结构，只重算样式并作废布局缓存，
//     **不重建渲染树**，随后 render 即可。
//   - 子树内容变化（zigfly_node_set_html）：内部走 gumbo 解析片段 + 重算样式
//     + rebuild_render_tree，是 O(文档节点数) 的，比只改属性贵。
// ---------------------------------------------------------------------------
typedef uintptr_t zigfly_node;

// 文档根元素（<html>）。
zigfly_node zigfly_doc_root(void* doc);

// 在 node 的子树里找第 index 个 tag 匹配的元素（tag 名大小写不敏感，index 从 0 起）。
// node 传 0 表示从文档根开始；只匹配 node 自身之后的后代，不含 node 自己。
zigfly_node zigfly_node_find(void* doc, zigfly_node node, const char* tag, int32_t index);

// node 的直接子元素个数。
int32_t zigfly_node_child_count(void* doc, zigfly_node node);

// 读属性值，返回写入的字节数；0 表示该属性不存在。
int32_t zigfly_node_get_attr(void* doc, zigfly_node node, const char* name, char* out, int32_t cap);

// 写属性并让新样式立即生效：set_attr + parse_attributes + compute_styles + 作废布局缓存。
// 不改结构，所以不重建渲染树。返回 1 成功。
int32_t zigfly_node_set_attr(void* doc, zigfly_node node, const char* name, const char* value);

// 用 HTML 片段设置 node 的子节点（= textContent / innerHTML 的底层）：
//   replace = 1 → 清空原有子节点后写入（innerHTML 语义）
//   replace = 0 → 追加到末尾（appendChild 语义）
// 内部会重算样式并重建渲染树。返回 1 成功。
int32_t zigfly_node_set_html(void* doc, zigfly_node node, const char* html, int32_t replace);

// 追加一个 HTML 片段到 node 末尾，并返回**新插入的那个节点**的句柄（= 父节点的最后一个子元素）。
// 用途：JS 的 appendChild 需要拿到真指针，之后改样式/属性才能走 zigfly_node_set_attr 直连，
// 不必再整段重写字符串。片段必须只含一个根元素（调用方保证），否则只返回最后一个。
zigfly_node zigfly_node_append_child_html(void* doc, zigfly_node node, const char* html);

// 文档的排版代号。每次 render 都会自增；任何作废布局缓存的操作也会让它变。
// 用来证伪「测到的是缓存命中的旧布局」。
uint64_t zigfly_doc_layout_generation(void* doc);

// ---------------------------------------------------------------------------
// 命中测试（T7-E C2 事件系统用）
//
// 坐标是**文档坐标**（左上角为原点，未减滚动）；
// 内部走 render_item::get_element_by_point，不碰 m_over_element、不改 cursor、
// 不触发 on_mouse_event —— 纯粹问「这一点下面是哪个元素」，可以随便调。
//
// 必须在 render 之后调用。返回最深的命中元素；0 表示没命中。
// ---------------------------------------------------------------------------
zigfly_node zigfly_doc_hit_test(void* doc, int32_t x, int32_t y);

// 第 index 个**元素**子节点（跳过 el_text 之类的文本节点），没有返回 0。
// 用途：JS 侧改写某个祖先的 innerHTML 之后，litehtml 的元素全部重建，
// 需要按顺序把新指针重新贴回 JS 节点（文本在 litehtml 里是匿名文本段，不占元素序位）。
zigfly_node zigfly_node_element_child_at(void* doc, zigfly_node node, int32_t index);

// 节点的排版矩形（文档坐标），写进 out[0..3] = x, y, w, h。返回 1 成功。
// 未 render 或节点不可见时返回 0（out 不写）。
int32_t zigfly_node_placement(void* doc, zigfly_node node, int32_t* out_xywh);

// 父节点句柄；文档根或无效节点返回 0。
// 用途：命中测试返回的可能是文本段或没登记进 JS 注册表的元素，
// JS 侧要沿 parent 往上找到第一个自己认识（有 __p 映射）的节点，才能真正「点哪儿打哪儿」。
zigfly_node zigfly_node_parent(void* doc, zigfly_node node);
// 读计算样式：prop 用 CSS 名（kebab-case），结果写成 CSS 文本（颜色 #rrggbb、长度带 px）。
// 返回写入字节数；0 表示该属性不支持，或节点没有计算样式。
int32_t zigfly_node_computed_style(void* doc, zigfly_node node, const char* prop, char* out, int32_t cap);


// ---------------------------------------------------------------------------
// 树遍历（T7-E C16 初始树同步用）
//
// 上面的 zigfly_node_element_child_at 只走元素、跳过文本段，够「贴指针」用；
// 要把 litehtml 已经解析好的树整棵镜像进 JS 层，还得能看见文本段、标签名、文本和属性表。
// 下面这组补齐这一层，索引口径一律是 element::children()（元素与文本混排）。
// ---------------------------------------------------------------------------

// 标签名（litehtml 原样，一般已小写）。文本段返回 0 并写空串。
int32_t zigfly_node_tag(void* doc, zigfly_node node, char* out, int32_t cap);

// 是否文本段（el_text / el_space 这类）。
int32_t zigfly_node_is_text(void* doc, zigfly_node node);

// 文本内容（文本段才给，别的返回 0）。返回写入字节数。
int32_t zigfly_node_text(void* doc, zigfly_node node, char* out, int32_t cap);

// 属性转储：一次把节点上**原始 HTML 属性**写成 "name\u001Fvalue\u001E" 串。
//
// 为什么不是 attr_count / attr_at：litehtml 的 element 没有公开的属性枚举接口
// （`dump_get_attrs()` 吐的是计算样式，不是 HTML 属性），`html_tag::m_attrs` 是 protected。
// 所以这里按白名单用 `get_attr(name)` 逐个问，命中才写。白名单覆盖到挂载能用到的那批
// （id / class / style / href / src / ... / aria-* / 常见 SVG 属性），`data-*` 这类
// 任意名字的列举不了 —— 这是明确欠账，写在 docs/TODO.md。
//
// 返回写入字节数（不含 '\0'）；0 表示没属性或缓冲区不足。
int32_t zigfly_node_attrs_dump(void* doc, zigfly_node node, char* out, int32_t cap);

// 第 index 个子节点（**含文本段**，与 zigfly_node_element_child_at 区分开）。
// 子节点总数用已有的 zigfly_node_child_count（它本来就含文本段）。
zigfly_node zigfly_node_child_at2(void* doc, zigfly_node node, int32_t index);

#ifdef __cplusplus
}
#endif

#endif // ZIGFLY_CANVAS_H