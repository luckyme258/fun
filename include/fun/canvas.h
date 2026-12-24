// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// fun 渲染层 C ABI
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
#ifndef FUN_CANVAS_H
#define FUN_CANVAS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct fun_rect
{
    int32_t x;
    int32_t y;
    int32_t w;
    int32_t h;
} fun_rect;

typedef struct fun_color
{
    uint8_t r;
    uint8_t g;
    uint8_t b;
    uint8_t a;
} fun_color;

// 裁剪区是「栈」：count = 0 表示不裁剪，count > 1 表示逐层求交。
#define FUN_MAX_CLIP_DEPTH 4

typedef struct fun_clip
{
    int32_t     count;
    fun_rect rects[FUN_MAX_CLIP_DEPTH];
} fun_clip;

typedef struct fun_font_desc
{
    const char* family; // 已解析的字体族名，可能是 "Segoe UI", "Microsoft YaHei"
    float       size;   // 像素
    int32_t     style;  // 0 = normal, 1 = italic
    int32_t     weight; // 100..900
    int32_t     decoration_line; // 位标志，见 litehtml text_decoration_line
    fun_color decoration_color;
    int32_t     decoration_thickness; // 像素，-1 表示由渲染器自定
} fun_font_desc;

typedef struct fun_font_metrics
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
} fun_font_metrics;

typedef struct fun_stop
{
    float        offset; // 0..1
    fun_color color;
} fun_stop;

typedef enum fun_gradient_kind
{
    FUN_GRADIENT_LINEAR = 0,
    FUN_GRADIENT_RADIAL = 1,
    FUN_GRADIENT_CONIC  = 2,
} fun_gradient_kind;

typedef struct fun_gradient
{
    int32_t               kind;
    int32_t               stop_count;
    const fun_stop*    stops;
    // linear: (ax, ay) -> (bx, by)
    float ax, ay, bx, by;
    // radial: 圆心 (cx, cy)，半径 (rx, ry)
    float cx, cy, rx, ry;
} fun_gradient;

typedef struct fun_edge
{
    float        width;
    int32_t      style; // 0 = none, 1 = solid, 其他见 litehtml border_style
    fun_color color;
} fun_edge;

typedef struct fun_borders
{
    fun_edge top;
    fun_edge right;
    fun_edge bottom;
    fun_edge left;
    // 四角圆角半径（x / y 分开，支持椭圆圆角）
    float radius_tl_x, radius_tl_y;
    float radius_tr_x, radius_tr_y;
    float radius_br_x, radius_br_y;
    float radius_bl_x, radius_bl_y;
} fun_borders;

// 背景层：background 属性的绘制范围与重复方式
typedef struct fun_bg_layer
{
    fun_rect border_box; // 绘制边界，超出即非法
    fun_rect clip_box;   // 额外裁剪
    fun_rect origin_box; // 背景定位原点
    int32_t     repeat;     // 0 repeat-x, 1 repeat-y, 2 repeat, 3 no-repeat, 4 space, 5 round
    int32_t     is_root;    // 根元素背景，可铺满视口
} fun_bg_layer;

typedef struct fun_list_marker
{
    int32_t      marker_type;
    fun_color color;
    fun_rect  pos;
    int32_t      index;
    uintptr_t    image_id; // 0 表示不是图片标记
    uintptr_t    font;
} fun_list_marker;

// ---------------------------------------------------------------------------
// 宿主回调：由 Zig 侧填充。任何字段为 NULL 都视为「不支持，静默跳过」。
// ---------------------------------------------------------------------------
typedef struct fun_host
{
    void* user;

    // == 字体 ==
    uintptr_t (*create_font)(void* user, const fun_font_desc* desc, fun_font_metrics* out_metrics);
    void (*delete_font)(void* user, uintptr_t font);
    float (*text_width)(void* user, const char* text, uintptr_t font);

    // == 文字 ==
    void (*draw_text)(void* user, const char* text, uintptr_t font, fun_color color, fun_rect pos,
                      const fun_clip* clip);

    // == 装饰 ==
    void (*draw_list_marker)(void* user, const fun_list_marker* marker, const fun_clip* clip);
    void (*draw_borders)(void* user, const fun_borders* borders, fun_rect draw_pos, int32_t is_root,
                         const fun_clip* clip);

    // == 背景 ==
    void (*draw_solid_fill)(void* user, const fun_bg_layer* layer, fun_color color, const fun_clip* clip);
    void (*draw_gradient)(void* user, const fun_bg_layer* layer, const fun_gradient* gradient,
                          const fun_clip* clip);

    // == 图片 ==
    uintptr_t (*load_image)(void* user, const char* src, const char* base_url, int32_t redraw_on_ready);
    void (*get_image_size)(void* user, uintptr_t image_id, int32_t* out_w, int32_t* out_h);
    void (*draw_image)(void* user, const fun_bg_layer* layer, uintptr_t image_id, const fun_clip* clip);

    // == 表单小部件（一期可留空） ==
    void (*draw_combobox_marker)(void* user, fun_rect pos, fun_color color, const fun_clip* clip);
    void (*draw_checkbox_marker)(void* user, fun_rect pos, fun_color color, const fun_clip* clip);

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
    // 请求外部 CSS（<link> 与 @import 都走这里）。返回写入 out 的字节数，0 = 没抓到。
    // base_in 是 litehtml 递回来的上级 baseurl（<link> 时为空，@import 时是父表的地址）；
    // base_out 由宿主回填**这张表自己的绝对地址**，litehtml 会拿它当本表的 baseurl，
    // 表里的 url() 与下一层 @import 才能相对到 CSS 自己的目录。base_out 留空则沿用原值。
    int32_t (*import_css)(void* user, char* out, int32_t out_cap, const char* url, const char* base_in, char* base_out, int32_t base_out_cap);

    // == 壳与事件 ==
    void (*set_caption)(void* user, const char* caption);
    void (*set_base_url)(void* user, const char* base_url);
    void (*on_anchor_click)(void* user, const char* url);
    void (*on_mouse_event)(void* user, uintptr_t element_handle, int32_t event); // 0 enter, 1 leave
    void (*set_cursor)(void* user, const char* cursor);
    // 返回 1 表示由宿主自行创建元素（二期接 JS 时用），0 表示用 litehtml 默认实现。
    int32_t (*create_element)(void* user, const char* tag_name, const char* const* attr_keys,
                              const char* const* attr_values, int32_t attr_count);
} fun_host;

// ---------------------------------------------------------------------------
// 画布（= document_container）
// ---------------------------------------------------------------------------
void* fun_canvas_create(const fun_host* host);
void  fun_canvas_destroy(void* canvas);
void  fun_canvas_set_viewport(void* canvas, int32_t width, int32_t height);

// ---------------------------------------------------------------------------
// 文档
// ---------------------------------------------------------------------------
void* fun_doc_create(void* canvas, const char* html, int32_t html_len);
void  fun_doc_destroy(void* doc);

// 返回排版后的页面总高度（document::height()，含根元素外边距）
float fun_doc_render(void* doc, int32_t max_width);

// 页面宽度
float fun_doc_width(void* doc);

// 平移画布原点后整体绘制；clip 传 NULL 表示不裁剪
void fun_doc_draw(void* doc, int32_t offset_x, int32_t offset_y, const fun_rect* clip);

// 视口尺寸变化（会触发重新排版，下次 render 生效）
void fun_doc_set_viewport(void* doc, int32_t width, int32_t height);

// 布局体检（T28-B）：render 之后把整棵元素树按落点分类计数。
// 存在的理由：必应首页 elems=274 却只画出 19 个形状，光看 shapes 数判不出元素被排到哪去了。
// which 取 fun_stat_dom_get：
//   0=元素总数  1=宽高都>0  2=落在视口内  3=高<=0  4=宽<=0
//   5=有文字    6=文字字符数  7=文字在视口外  8=最远下边界  9=最右边界
//  10=有文字+有尺寸+在视口内（本该画出字）  11=实际注入的 html 高度（0=没注入）
void    fun_doc_stat(void* doc, int32_t viewport_w, int32_t viewport_h);
int64_t fun_stat_dom_get(int32_t which);

// 浅层塌陷盒子取样（深度<=3、宽>0 却高<=0 的容器），最多 8 个
int64_t     fun_stat_zc_count(void);
const char* fun_stat_zc_desc(int32_t idx);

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
//   - 属性变化（fun_node_set_attr）：不动树结构，只重算样式并作废布局缓存，
//     **不重建渲染树**，随后 render 即可。
//   - 子树内容变化（fun_node_set_html）：内部走 gumbo 解析片段 + 重算样式
//     + rebuild_render_tree，是 O(文档节点数) 的，比只改属性贵。
// ---------------------------------------------------------------------------
typedef uintptr_t fun_node;

// 文档根元素（<html>）。
fun_node fun_doc_root(void* doc);

// 在 node 的子树里找第 index 个 tag 匹配的元素（tag 名大小写不敏感，index 从 0 起）。
// node 传 0 表示从文档根开始；只匹配 node 自身之后的后代，不含 node 自己。
fun_node fun_node_find(void* doc, fun_node node, const char* tag, int32_t index);

// node 的直接子元素个数。
int32_t fun_node_child_count(void* doc, fun_node node);

// 读属性值，返回写入的字节数；0 表示该属性不存在。
int32_t fun_node_get_attr(void* doc, fun_node node, const char* name, char* out, int32_t cap);

// 写属性并让新样式立即生效：set_attr + parse_attributes + compute_styles + 作废布局缓存。
// 不改结构，所以不重建渲染树。返回 1 成功。
int32_t fun_node_set_attr(void* doc, fun_node node, const char* name, const char* value);

// 用 HTML 片段设置 node 的子节点（= textContent / innerHTML 的底层）：
//   replace = 1 → 清空原有子节点后写入（innerHTML 语义）
//   replace = 0 → 追加到末尾（appendChild 语义）
// 内部会重算样式并重建渲染树。返回 1 成功。
int32_t fun_node_set_html(void* doc, fun_node node, const char* html, int32_t replace);

// 追加一个 HTML 片段到 node 末尾，并返回**新插入的那个节点**的句柄（= 父节点的最后一个子元素）。
// 用途：JS 的 appendChild 需要拿到真指针，之后改样式/属性才能走 fun_node_set_attr 直连，
// 不必再整段重写字符串。片段必须只含一个根元素（调用方保证），否则只返回最后一个。
fun_node fun_node_append_child_html(void* doc, fun_node node, const char* html);

// 文档的排版代号。每次 render 都会自增；任何作废布局缓存的操作也会让它变。
// 用来证伪「测到的是缓存命中的旧布局」。
uint64_t fun_doc_layout_generation(void* doc);

// ---------------------------------------------------------------------------
// 命中测试（T7-E C2 事件系统用）
//
// 坐标是**文档坐标**（左上角为原点，未减滚动）；
// 内部走 render_item::get_element_by_point，不碰 m_over_element、不改 cursor、
// 不触发 on_mouse_event —— 纯粹问「这一点下面是哪个元素」，可以随便调。
//
// 必须在 render 之后调用。返回最深的命中元素；0 表示没命中。
// ---------------------------------------------------------------------------
fun_node fun_doc_hit_test(void* doc, int32_t x, int32_t y);

// 第 index 个**元素**子节点（跳过 el_text 之类的文本节点），没有返回 0。
// 用途：JS 侧改写某个祖先的 innerHTML 之后，litehtml 的元素全部重建，
// 需要按顺序把新指针重新贴回 JS 节点（文本在 litehtml 里是匿名文本段，不占元素序位）。
fun_node fun_node_element_child_at(void* doc, fun_node node, int32_t index);

// 节点的排版矩形（文档坐标），写进 out[0..3] = x, y, w, h。返回 1 成功。
// 未 render 或节点不可见时返回 0（out 不写）。
int32_t fun_node_placement(void* doc, fun_node node, int32_t* out_xywh);

// 父节点句柄；文档根或无效节点返回 0。
// 用途：命中测试返回的可能是文本段或没登记进 JS 注册表的元素，
// JS 侧要沿 parent 往上找到第一个自己认识（有 __p 映射）的节点，才能真正「点哪儿打哪儿」。
fun_node fun_node_parent(void* doc, fun_node node);
// 读计算样式：prop 用 CSS 名（kebab-case），结果写成 CSS 文本（颜色 #rrggbb、长度带 px）。
// 返回写入字节数；0 表示该属性不支持，或节点没有计算样式。
int32_t fun_node_computed_style(void* doc, fun_node node, const char* prop, char* out, int32_t cap);


// ---------------------------------------------------------------------------
// 树遍历（T7-E C16 初始树同步用）
//
// 上面的 fun_node_element_child_at 只走元素、跳过文本段，够「贴指针」用；
// 要把 litehtml 已经解析好的树整棵镜像进 JS 层，还得能看见文本段、标签名、文本和属性表。
// 下面这组补齐这一层，索引口径一律是 element::children()（元素与文本混排）。
// ---------------------------------------------------------------------------

// 标签名（litehtml 原样，一般已小写）。文本段返回 0 并写空串。
int32_t fun_node_tag(void* doc, fun_node node, char* out, int32_t cap);

// 是否文本段（el_text / el_space 这类）。
int32_t fun_node_is_text(void* doc, fun_node node);

// 文本内容（文本段才给，别的返回 0）。返回写入字节数。
int32_t fun_node_text(void* doc, fun_node node, char* out, int32_t cap);

// 属性转储：一次把节点上**原始 HTML 属性**写成 "name\u001Fvalue\u001E" 串。
//
// 为什么不是 attr_count / attr_at：litehtml 的 element 没有公开的属性枚举接口
// （`dump_get_attrs()` 吐的是计算样式，不是 HTML 属性），`html_tag::m_attrs` 是 protected。
// 所以这里按白名单用 `get_attr(name)` 逐个问，命中才写。白名单覆盖到挂载能用到的那批
// （id / class / style / href / src / ... / aria-* / 常见 SVG 属性），`data-*` 这类
// 任意名字的列举不了 —— 这是明确欠账，写在 docs/TODO.md。
//
// 返回写入字节数（不含 '\0'）；0 表示没属性或缓冲区不足。
int32_t fun_node_attrs_dump(void* doc, fun_node node, char* out, int32_t cap);

// 第 index 个子节点（**含文本段**，与 fun_node_element_child_at 区分开）。
// 子节点总数用已有的 fun_node_child_count（它本来就含文本段）。
fun_node fun_node_child_at2(void* doc, fun_node node, int32_t index);

// ---------------------------------------------------------------------------
// T24-0 埋点：结构写的账（docs/T24-JS能力上限抬升-2026-12-22.md §2）
//
// 数字全由 litehtml 自己在 document.cpp 里累加（parse / rebuild / layout），
// 这里只做读与清零。`dom_n` 是结构写次数，`dom_max_ns` 是单次（parse + rebuild）最长。
//
// 纪律：这四个数没出来之前，不许判定「哪里慢」，更不许动结构写路径 ——
// T23-e 那种「用总数推结构」的错就是这么来的。
// ---------------------------------------------------------------------------
void     fun_stat_reset(void);
uint64_t fun_stat_dom_n_get(void);
uint64_t fun_stat_parse_ns_get(void);
uint64_t fun_stat_gumbo_ns_get(void);
uint64_t fun_stat_create_ns_get(void);
uint64_t fun_stat_elems_get(void);
// P1-CS：compute_styles 三段裸计时（0=inline 1=vars 2=css_compute）+ 调用次数
uint64_t fun_stat_p1_cs_ns_get(int32_t idx);
uint64_t fun_stat_p1_cs_calls_get(void);
uint64_t fun_stat_rebuild_ns_get(void);
uint64_t fun_stat_dom_max_ns_get(void);
uint64_t fun_stat_layout_ns_get(void);
uint64_t fun_stat_layout_n_get(void);

// ---------------------------------------------------------------------------
// 主题（深色模式）参数注入
//
// 为什么做成参数而不是写死：底色深浅（纯黑 / 深灰 / 浅灰）和字色是**用户自己要调**
// 的东西，写死在 C++ 里改一次就得重编一次。Zig 侧从
//   %LOCALAPPDATA%\\fun\\theme.conf
// 读出来，启动时调一次；不调就用内部默认值，绝不因为缺配置而崩。
//
//   dark        0 = 关（页面原色），1 = 开
//   bg_r/g/b    浅底（白 / 近白）会被换成这个颜色
//   fg_r/g/b    深字（黑 / 近黑）会被换成这个颜色
//   mid         中间层次强度 0..100：越大，中亮块（浅灰卡片之类）保留的层次越明显
//
// 调用时机：第一次 draw 之前（main 启动早期）。之后再调只影响后续帧。
// ---------------------------------------------------------------------------
void fun_theme_set(int32_t dark,
                   int32_t bg_r, int32_t bg_g, int32_t bg_b,
                   int32_t fg_r, int32_t fg_g, int32_t fg_b,
                   int32_t mid);

#ifdef __cplusplus
}
#endif

#endif // FUN_CANVAS_H