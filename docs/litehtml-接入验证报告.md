# litehtml 接入验证报告

日期：2026-12-18
验证环境：Windows 10/11 本机，Zig 0.17.1（`D:\tools\zig\zig.exe`），目标三元组 `x86_64-windows-msvc` 默认（使用 Zig 自带 MinGW 头文件，未安装 Windows SDK / CMake / MSVC）
验证物：`ref/litehtml`（上游 commit `646872a`，2026-12-16）

## 一、结论

**通过。** litehtml 可以用 `zig c++` 完整编译成静态可链接的产物，无需 CMake 和任何第三方依赖，`解析 HTML → 排版 → 遍历绘制回调` 全链路已跑通。

| 项目 | 结果 |
|---|---|
| 源码文件 | 77 个 `.cpp` + 12 个 `.c`（含内置 gumbo） |
| 编译产物 | 89 个 `.o`，合计约 **52.5 MB**（含调试信息） |
| 编译失败文件 | **0** |
| 单文件最长编译 | `document.cpp` **48.2 秒**（目标文件 3.9 MB） |
| 链接耗时 | **1.3 秒** |
| 最终 exe | **3,283,968 字节（3.13 MB）**，纯静态无外部 DLL 依赖 |
| 协议 | **BSD-3-Clause**（Yuri Kobets），无需 NOTICE，保留 LICENSE 即可 |

## 二、实测数据

探针程序 `test/smoke_litehtml.cpp`，输入一段包含标题、中英混排段落、粗斜体、圆角边框盒子、无序列表、边框表格、超链接的 HTML，视口宽度 1024：

```
createFromString: OK
render: height = 328.0 px
draw: solid_fill=2 borders=5 text=90 image=0 list_marker=2 gradient=0
fonts created = 5
```

含义：

- 排版高度 328 px，符合预期（内容不多，无异常撑高）
- 一次绘制产生 **99 条绘制指令**（90 文字 + 5 边框 + 2 背景 + 2 列表标记），指令粒度与 `DrawList` 设计吻合
- 只创建了 **5 个字体对象**（16px 正文、28px 标题、粗体、斜体等去重后），字体缓存由 litehtml 上游负责，我们只需按 `font_description` 做去重映射

## 三、踩过的坑（已解决，写进构建脚本即可）

1. **头文件路径有三处**，缺一不可：
   - `include/`（对 `litehtml.h`）
   - `include/litehtml/`（对 `background.h`、`html.h` 这类同级引用）
   - `src/`（对 `control_text_layout.h` 等内部头）
2. **gumbo 头文件在 `src/gumbo/src/`**，不在 `include/`，`document.cpp` 单独需要这个路径。
3. **`char_ref_gperf.c` 不能跳过**。它是 gperf 预生成的查表代码，提供 `gumbo_named_char_ref_find`，漏掉会在链接期报未定义符号。它有 `.gperf` 源文件但**不需要真跑 gperf**，仓库里已带生成好的 `.c`。
4. PowerShell 里 **`$args` 是自动变量**，赋值会被静默忽略，导致编译器参数丢失（表现为所有文件都报「头文件找不到」）。构建脚本里必须换变量名。

## 四、架构影响（重要）

### 1. litehtml 是 C++ 类接口，Zig 无法直接继承

`document_container` 用了 `std::shared_ptr`、`std::function`、`std::string`、虚函数表，Zig 直接实现它的 vtable 属于未定义行为。**必须在中间加一层 C++ 适配器**：

```
litehtml (C++)  →  zig_canvas.cpp（C++，继承 document_container，~300 行）
                →  C ABI 回调（extern "C"）
                →  Zig（DrawList 构建 + D3D11 提交）
```

这一层只写一次，之后所有渲染工作都在 Zig 侧。

### 2. 必须实现的虚函数：30 个

纯虚（不实现就编不过）：

| 类别 | 函数 |
|---|---|
| 字体 | `create_font`、`delete_font`、`text_width` |
| 文字 | `draw_text`、`draw_list_marker` |
| 背景 | `draw_solid_fill`、`draw_linear_gradient`、`draw_radial_gradient`、`draw_conic_gradient` |
| 装饰 | `draw_borders`、`draw_combobox_marker`、`draw_checkbox_marker` |
| 图片 | `load_image`、`get_image_size`、`draw_image` |
| 环境 | `pt_to_px`、`get_default_font_size`、`get_default_font_name`、`get_viewport`、`get_media_features`、`get_language` |
| 文本处理 | `transform_text`、`import_css` |
| 事件/壳 | `set_caption`、`set_base_url`、`link`、`on_anchor_click`、`on_mouse_event`、`set_cursor`、`create_element` |

有默认空实现、一期可以先不管：文字阴影、滚动条、拖拽、盒阴影、透明度、蒙版、混合模式、2D 变换、tooltip、选区、表单联动、行内 SVG。

### 3. `DrawList` 原语清单（由接口反推，够用了）

`fill_rect` / `fill_round_rect` / `stroke_rect`（支持四边不同宽色）/ `draw_text`（含 clip 与 bidi 方向）/ `draw_image`（含 background_layer 的 repeat/size/position）/ `draw_list_marker` / 三种渐变 / `push_clip` / `pop_clip`。

注意 `position` 是整数像素、`pixel_t` 是 float 包装类（`pixel_float_t`），坐标转换不会是个问题。

### 4. 意外收获：UA 样式表自带

`third_party/litehtml/include/litehtml/master_css.h` 内置了完整的默认样式表，`createFromString` 默认就用它。**这块不用自己写了**，之前 README 里列的「基础 UA 样式表」可以划掉。

## 五、还没验证的

- 字体度量真实化：探针用的是估算公式（高 = 字号 × 1.35）。接 DirectWrite 后要用真实 `DWRITE_FONT_METRICS`，届时行高和换行位置会变。
- 增量重排：`render_if_needed()` 和 `request_redraw()` 的脏矩形机制还没测，这直接关系到滚动性能。
- 真实网页：探针 HTML 是手写的，还没喂过带大量 CSS 的真实页面（flex/grid/table 混合）。
- litehtml 不做 JS：DOM 修改后需要自己触发重排，与 QuickJS 的联动还没设计。

## 六、复现命令

编译（89 个目标文件）：

```
zig c++ -std=c++17 -O1 -c src\<file>.cpp -o out\<file>.o ^
  -Iinclude -Iinclude\litehtml -Isrc
zig cc -O1 -c src\gumbo\src\<file>.c -o out\gumbo_<file>.o -Isrc\gumbo\src
```

链接 + 运行：

```
zig c++ -O1 -o smoke_litehtml.exe smoke_litehtml.o <全部 .o>
```

脚本见会话工作目录下的 `build_litehtml.ps1`、`run_all.ps1`（后续会整理进仓库 `build.zig`）。