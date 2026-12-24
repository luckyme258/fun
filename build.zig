// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

const std = @import("std");

// fun 构建入口。
//
// 现状（2026-12-19）：
//   - 外壳层（src/shell）与它的单测在这里；
//   - gfx（手写 D3D11 绑定 + 离屏渲染 + DrawList + DirectWrite 度量 + GDI 字形 + WIC 解图）作为具名模块 `gfx` 供探针 import；
//   - C/C++ 侧已经接进来：litehtml 固定在 third_party/litehtml（3.68 MB，77 个 .cpp + gumbo 12 个 .c）
//     编成静态库，适配层 src/platform/litehtml_adapter.cpp 与纯 C 探针 test/smoke_adapter.c 一起出 smoke_adapter.exe。
//     原先的 build\build_probe.bat 已删除——它链接的 .zig-cache\lh_obj\*.o 是更早手工产出的，早已不存在。
//
// 用法：
//   zig build check         全量验收：外壳层单测 + T3 + T4 + T2 + T5 + T6 + T7-A 适配层
//   zig build test          只跑外壳层单测（不起窗口、不碰 D3D11）
//   zig build adapter       T7-A：litehtml 适配层 C ABI 探针（纯 C 驱动）
//   zig build smoke         T3：D3D11 离屏探针（出 zig-out\t3_offscreen.bmp）
//   zig build t4            T4：DrawList 探针（出 zig-out\t4_drawlist.bmp）
//   zig build t2            T2：字体层探针（出 zig-out\t2_text.bmp）
//   zig build t5            T5：图片探针（出 zig-out\t5_image.bmp）
//   zig build t6            T6：脏矩形探针（出 zig-out\t6_damage.bmp）
//   zig build               目前没有产物（避免把"还没实现的 exe"伪装出来）

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
    });
    // 优化档：默认走 standardOptimizeOption（-Drelease → ReleaseSmall，发布体积优先）。
    // 性能测量要的是速度优先，所以另给一个 -Dfast 开关，把「所有模块」一起提到 ReleaseFast
    // —— 只给 bench 自己提档没意义，page/gfx/script 模块也得同档，否则量出来的是混编。
    const optimize = blk: {
        if (b.option(bool, "fast", "用 ReleaseFast 构建（性能口径，只用于 bench/对比）") orelse false) {
            break :blk std.builtin.OptimizeMode.ReleaseFast;
        }
        break :blk b.standardOptimizeOption(.{
            .preferred_optimize_mode = .ReleaseSmall,
        });
    };

    // 外壳层：只依赖 std + libc（history/bookmarks 用 C 的 stdio 做 TSV 落盘）
    const shell_mod = b.createModule(.{
        .root_source_file = b.path("src/shell/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    shell_mod.link_libc = true;

    const shell_tests = b.addTest(.{ .root_module = shell_mod });
    const test_step = b.step("test", "跑单测（外壳层 + 脏矩形）");
    test_step.dependOn(&b.addRunArtifact(shell_tests).step);

    // 脏矩形是纯 CPU 逻辑（不碰 D3D），单独一个 test 目标，跟着 `zig build test` 一起跑
    const dmg_mod = b.createModule(.{
        .root_source_file = b.path("src/gfx/damage.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = dmg_mod })).step);

    // 字体指纹 font_id：GDI 真调用（GetFontData 取 TrueType 字节），所以要 libc + gdi32。
    // **stdio = .inherit**：默认 addRunArtifact 会把成功时的输出吞掉，只剩「静默退出 0」，
    // 那样这 10 条等于没进门——接线后谁改坏 font_id 都没人看得见。
    // inherit 让 zig build test 里直接逐条打出「N/10 …OK」，也顺带把 GDI 实测那三行 hash 打出来。
    const font_id_mod = b.createModule(.{
        .root_source_file = b.path("src/gfx/font_id_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    font_id_mod.link_libc = true;
    font_id_mod.linkSystemLibrary("gdi32", .{});
    const font_id_tests = b.addTest(.{ .root_module = font_id_mod });
    const run_font_id = b.addRunArtifact(font_id_tests);
    run_font_id.stdio = .inherit;
    test_step.dependOn(&run_font_id.step);

    // T3 探针：D3D11 离屏渲染 → 读回 → 像素对账 → 存 BMP。
    // 依赖系统 d3d11.dll / d3dcompiler_47.dll（Windows 自带），不打包、不需要 SDK。
    const smoke_mod = b.createModule(.{
        .root_source_file = b.path("test/smoke_d3d11.zig"),
        .target = target,
        .optimize = optimize,
    });
    // 探针在 test/ 下，Zig 不允许越过模块根往外 import，所以把 gfx 变成一个具名模块
    const gfx_mod = b.createModule(.{
        .root_source_file = b.path("src/gfx/offscreen.zig"),
        .target = target,
        .optimize = optimize,
    });
    smoke_mod.addImport("gfx", gfx_mod);
    // T16：图片解码（stb_image）挂在 gfx 模块上 —— 谁 import gfx 谁就带上这份 C 源
    addStbImage(b, gfx_mod, target, optimize);
    const smoke = b.addExecutable(.{ .name = "smoke_d3d11", .root_module = smoke_mod });
    const smoke_install = b.addInstallArtifact(smoke, .{});
    b.getInstallStep().dependOn(&smoke_install.step);

    const smoke_run = b.addRunArtifact(smoke);
    smoke_run.step.dependOn(&smoke_install.step);
    b.step("smoke", "跑 D3D11 离屏探针（出 BMP + 像素对账）").dependOn(&smoke_run.step);

    // T4 探针：DrawList（矩形/圆角/边框/裁剪栈/alpha 混合）→ 提交 → 像素对账。
    const probe4_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t4_drawlist.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe4_mod.addImport("gfx", gfx_mod);
    const probe4 = b.addExecutable(.{ .name = "probe_t4_drawlist", .root_module = probe4_mod });
    const probe4_install = b.addInstallArtifact(probe4, .{});
    b.getInstallStep().dependOn(&probe4_install.step);

    const probe4_run = b.addRunArtifact(probe4);
    probe4_run.step.dependOn(&probe4_install.step);
    b.step("t4", "跑 T4 DrawList 探针（圆角/边框/裁剪/混合 + 像素对账）").dependOn(&probe4_run.step);

    // 一把梭：外壳层单测 + T3 离屏 + T4 DrawList，提交前跑这个
    const check_step = b.step("check", "全量验收：外壳层单测 + T3 离屏 + T4 DrawList");
    check_step.dependOn(&b.addRunArtifact(shell_tests).step);
    check_step.dependOn(&smoke_run.step);
    check_step.dependOn(&probe4_run.step);

    // T2 探针：DWrite 度量 + GDI 灰度字形 → 图集 → 文本图元 → 对账。
    const probe2_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t2_text.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe2_mod.addImport("gfx", gfx_mod);
    const probe2 = b.addExecutable(.{ .name = "probe_t2_text", .root_module = probe2_mod });
    const probe2_install = b.addInstallArtifact(probe2, .{});
    b.getInstallStep().dependOn(&probe2_install.step);

    const probe2_run = b.addRunArtifact(probe2);
    probe2_run.step.dependOn(&probe2_install.step);
    b.step("t2", "跑 T2 文字探针（DWrite 度量 + 字形图集 + 像素对账）").dependOn(&probe2_run.step);
    check_step.dependOn(&probe2_run.step);

    // T5 探针：WIC 解图（PNG/JPEG）→ 纹理 → DrawList 图片图元 → 像素对账。
    const probe5_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t5_image.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe5_mod.addImport("gfx", gfx_mod);
    const probe5 = b.addExecutable(.{ .name = "probe_t5_image", .root_module = probe5_mod });
    const probe5_install = b.addInstallArtifact(probe5, .{});
    b.getInstallStep().dependOn(&probe5_install.step);

    const probe5_run = b.addRunArtifact(probe5);
    probe5_run.step.dependOn(&probe5_install.step);
    b.step("t5", "跑 T5 图片探针（WIC 解图 + 纹理 + background-size 几何）").dependOn(&probe5_run.step);
    check_step.dependOn(&probe5_run.step);

    // T6 探针：脏矩形合并 → 只补画一块 → 与整帧重画逐字节对比。
    const probe6_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t6_damage.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe6_mod.addImport("gfx", gfx_mod);
    const probe6 = b.addExecutable(.{ .name = "probe_t6_damage", .root_module = probe6_mod });
    const probe6_install = b.addInstallArtifact(probe6, .{});
    b.getInstallStep().dependOn(&probe6_install.step);

    const probe6_run = b.addRunArtifact(probe6);
    probe6_run.step.dependOn(&probe6_install.step);
    b.step("t6", "跑 T6 脏矩形探针（合并 + 区域提交 + 增量==全量像素对账）").dependOn(&probe6_run.step);
    check_step.dependOn(&probe6_run.step);

    // T7-B 探针：真窗口 + DXGI swapchain + 事件驱动脏区。
    // 不进 check（会开窗口、要人看）；单独 zig build t7b 跑。
    const win32_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/win32_window.zig"),
        .target = target,
        .optimize = optimize,
    });
    const probe7b_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7b_window.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe7b_mod.addImport("gfx", gfx_mod);
    probe7b_mod.addImport("win32", win32_mod);
    const probe7b = b.addExecutable(.{ .name = "probe_t7b_window", .root_module = probe7b_mod });
    const probe7b_install = b.addInstallArtifact(probe7b, .{});
    b.getInstallStep().dependOn(&probe7b_install.step);
    const probe7b_run = b.addRunArtifact(probe7b);
    probe7b_run.step.dependOn(&probe7b_install.step);
    b.step("t7b", "跑 T7-B 真窗口探针（swapchain + 事件驱动脏区 + 关窗 left=0）").dependOn(&probe7b_run.step);

    // ------------------------------------------------------------------
    // T7-A：litehtml（C++）侧进主构建
    //
    // 以前 C/C++ 侧只能靠 build\build_probe.bat 手工编，而且它链接的
    // .zig-cache\lh_obj\*.o 是更早手工产出的、清缓存后就没了 —— 那条路已经断。
    // 现在源码固定在 third_party/litehtml，一条 `zig build check` 全覆盖。
    //
    // 来源：litehtml/litehtml @ 646872a4（2026-12-16），只保留 include/、src/、LICENSE。
    // ------------------------------------------------------------------
    const lh_root = b.path("third_party/litehtml");
    const lh_incs = [_][]const u8{ "include", "include/litehtml", "src", "src/gumbo/src" };

    // ① litehtml 本体：C++ 核心 + gumbo 的 C 解析器，编成静态库给适配层和后续主程序共用
    // -Dlh-perf=true 会给上游打开自带的 LITEHTML_ENABLE_PERF 埋点（perf.h），
    // 只给诊断用；默认关，常规构建与 bench 数字不受影响。
    const alloc_perf = b.option(bool, "alloc-perf", "统计全局 C++ new/delete（资源仪表用，默认关）") orelse false;
    const lh_perf = b.option(bool, "lh-perf", "给 litehtml 打开 LITEHTML_ENABLE_PERF（诊断用）") orelse false;
    const lh_cpp_flags: []const []const u8 = if (lh_perf)
        &.{ "-std=c++17", "-DLITEHTML_ENABLE_PERF" }
    else
        &.{"-std=c++17"};
    const litehtml_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    litehtml_mod.link_libc = true;
    litehtml_mod.link_libcpp = true;
    for (lh_incs) |p| litehtml_mod.addSystemIncludePath(lh_root.path(b, p));
    litehtml_mod.addCSourceFiles(.{
        .root = lh_root.path(b, "src"),
        .files = &.{
            "background.cpp",          "codepoint.cpp",     "control_text_layout.cpp",
            "css_borders.cpp",         "css_grid.cpp",      "css_length.cpp",
            "css_parser.cpp",          "css_properties.cpp", "css_selector.cpp",
            "css_tokenizer.cpp",       "document.cpp",      "document_container.cpp",
            "el_anchor.cpp",           "el_base.cpp",       "el_before_after.cpp",
            "el_body.cpp",             "el_break.cpp",      "el_button.cpp",
            "el_cdata.cpp",            "el_comment.cpp",    "el_div.cpp",
            "el_font.cpp",             "el_form.cpp",       "el_image.cpp",
            "el_input.cpp",            "el_label.cpp",      "el_link.cpp",
            "el_optgroup.cpp",         "el_option.cpp",     "el_para.cpp",
            "el_script.cpp",           "el_select.cpp",     "el_space.cpp",
            "el_style.cpp",            "el_svg.cpp",        "el_table.cpp",
            "el_td.cpp",               "el_text.cpp",       "el_textarea.cpp",
            "el_title.cpp",            "el_tr.cpp",         "element.cpp",
            "encodings.cpp",           "flex_item.cpp",     "flex_line.cpp",
            "formatting_context.cpp",  "gradient.cpp",      "grid_placement.cpp",
            "grid_sizing.cpp",         "html.cpp",          "html_microsyntaxes.cpp",
            "html_tag.cpp",            "iterators.cpp",     "line_box.cpp",
            "mask.cpp",                "media_query.cpp",   "num_cvt.cpp",
            "render_block.cpp",        "render_block_context.cpp", "render_flex.cpp",
            "render_grid.cpp",         "render_image.cpp",  "render_inline_context.cpp",
            "render_item.cpp",         "render_multicol.cpp", "render_table.cpp",
            "render_text.cpp",         "string_id.cpp",     "strtod.cpp",
            "style.cpp",               "stylesheet.cpp",    "svg_paint.cpp",
            "table.cpp",               "url.cpp",           "url_path.cpp",
            "utf8_strings.cpp",        "web_color.cpp",
        },
        .flags = lh_cpp_flags,
    });
    litehtml_mod.addCSourceFiles(.{
        .root = lh_root.path(b, "src/gumbo/src"),
        .files = &.{
            "attribute.c",       "char_ref.c",    "char_ref_gperf.c",
            "error.c",           "parser.c",      "string_buffer.c",
            "string_piece.c",    "tag.c",         "tokenizer.c",
            "utf8.c",            "util.c",        "vector.c",
        },
        .flags = &.{ "-std=c11" },
    });
    const litehtml_lib = b.addLibrary(.{
        .name = "litehtml",
        .root_module = litehtml_mod,
        .linkage = .static,
    });

    // ②-b 适配层只编一次（T20）。以前 25 个 module 各编一遍这个 5000 行 C++：
    //     全量 9 分钟，改一次 host.zig 要赔 20 分钟（2026-12-22 实测）。
    //     现在编成 object，各 module addObject 引用，链接期自然去重。
    //     注意 flags 必须跟 litehtml 共用 lh_cpp_flags：perf.h 的 LITEHTML_PERF_SCOPE
    //     只在 LITEHTML_ENABLE_PERF 下有实体（漏了会全展开成空宏，AGENTS §9.7 坑 1）。
    const adapter_obj = b.addObject(.{
        .name = "litehtml_adapter",
        .root_module = blk: {
            const m = b.createModule(.{ .target = target, .optimize = optimize });
            m.link_libc = true;
            m.link_libcpp = true;
            m.addIncludePath(b.path("include"));
            for (lh_incs) |q| m.addSystemIncludePath(lh_root.path(b, q));
            m.addCSourceFiles(.{
                .root = b.path("src/platform"),
                .files = &.{"litehtml_adapter.cpp"},
                .flags = lh_cpp_flags,
            });
            break :blk m;
        },
    });

    // alloc-perf 只作用于 bench-res：单独编一份，绝不把 -DFUN_ALLOC_PERF 传染给其它 exe
    const adapter_obj_alloc = if (alloc_perf) b.addObject(.{
        .name = "litehtml_adapter_alloc",
        .root_module = blk: {
            const m = b.createModule(.{ .target = target, .optimize = optimize });
            m.link_libc = true;
            m.link_libcpp = true;
            m.addIncludePath(b.path("include"));
            for (lh_incs) |q| m.addSystemIncludePath(lh_root.path(b, q));
            m.addCSourceFiles(.{
                .root = b.path("src/platform"),
                .files = &.{"litehtml_adapter.cpp"},
                .flags = &.{ "-std=c++17", "-DFUN_ALLOC_PERF=1" },
            });
            break :blk m;
        },
    }) else null;

    // ② 适配层 + 纯 C 驱动探针：证明 fun/canvas.h 这套 C ABI 能被非 C++ 代码直接调用
    const adapter_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    adapter_mod.link_libc = true;
    adapter_mod.link_libcpp = true;
    adapter_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| adapter_mod.addSystemIncludePath(lh_root.path(b, p));
    // 必须跟 litehtml 共用同一套 flags：perf.h 的 LITEHTML_PERF_SCOPE 只在
    // LITEHTML_ENABLE_PERF 下才有实体。漏了这层，adapter 里的埋点会全被展开成空宏
    // （2026-12-22 实测踩过：-Dlh-perf 打开后 ia: 一行都没输出）。
    // adapter 已在上面编成共享 object（T20），这里只引用
    adapter_mod.addObject(adapter_obj);
    adapter_mod.addCSourceFiles(.{
        .root = b.path("test"),
        .files = &.{"smoke_adapter.c"},
        .flags = &.{ "-std=c11" },
    });
    adapter_mod.linkLibrary(litehtml_lib);

    const adapter_exe = b.addExecutable(.{
        .name = "smoke_adapter",
        .root_module = adapter_mod,
    });
    const adapter_exe_install = b.addInstallArtifact(adapter_exe, .{});
    b.getInstallStep().dependOn(&adapter_exe_install.step);

    const adapter_run = b.addRunArtifact(adapter_exe);
    adapter_run.step.dependOn(&adapter_exe_install.step);
    b.step("adapter", "T7-A：litehtml 适配层 C ABI 探针（纯 C 驱动）").dependOn(&adapter_run.step);
    check_step.dependOn(&adapter_run.step);

    // ------------------------------------------------------------------
    // T7-C 决策探针：整页重建（解析 + 排版 + 遍历绘制）到底多贵
    //
    // 接 JS 的前置问题——litehtml 的树不是 W3C DOM，JS 改 DOM 只能整页重建。
    // 这条路线成不成立，全看一次重建的 p95 落在 10ms / 50ms 哪一侧。
    // 这个探针只测量，不进 check（耗时几十秒，且不参与回归）。
    // ------------------------------------------------------------------
    const probe7c_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    probe7c_mod.link_libc = true;
    probe7c_mod.link_libcpp = true;
    probe7c_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7c_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7c_mod.addObject(adapter_obj);
    probe7c_mod.addCSourceFiles(.{
        .root = b.path("test"),
        .files = &.{"probe_t7c_rebuild.c"},
        .flags = &.{ "-std=c11" },
    });
    probe7c_mod.linkLibrary(litehtml_lib);

    const probe7c_exe = b.addExecutable(.{
        .name = "probe_t7c_rebuild",
        .root_module = probe7c_mod,
    });
    const probe7c_exe_install = b.addInstallArtifact(probe7c_exe, .{});
    b.getInstallStep().dependOn(&probe7c_exe_install.step);

    const probe7c_run = b.addRunArtifact(probe7c_exe);
    probe7c_run.step.dependOn(&probe7c_exe_install.step);
    b.step("t7c", "T7-C：整页重建耗时实测（create/render/draw 分段计时）").dependOn(&probe7c_run.step);

    // ------------------------------------------------------------------
    // T7-D：可变树验证
    //
    // 验的是「改完树 render 认不认」，四组用例各自测重排耗时 + 绘制指令对账。
    // 全部走 litehtml 的公开 API（append_children_from_string / set_attr /
    // parse_attributes / compute_styles / invalidate_layout_cache），无上游补丁。
    // ------------------------------------------------------------------
    const probe7d_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    probe7d_mod.link_libc = true;
    probe7d_mod.link_libcpp = true;
    probe7d_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7d_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7d_mod.addObject(adapter_obj);
    probe7d_mod.addCSourceFiles(.{
        .root = b.path("test"),
        .files = &.{"probe_t7d_mutate.c"},
        .flags = &.{ "-std=c11" },
    });
    probe7d_mod.linkLibrary(litehtml_lib);

    const probe7d_exe = b.addExecutable(.{
        .name = "probe_t7d_mutate",
        .root_module = probe7d_mod,
    });
    const probe7d_exe_install = b.addInstallArtifact(probe7d_exe, .{});
    b.getInstallStep().dependOn(&probe7d_exe_install.step);

    const probe7d_run = b.addRunArtifact(probe7d_exe);
    probe7d_run.step.dependOn(&probe7d_exe_install.step);
    b.step("t7d", "T7-D：可变树验证（改文本/样式/追加/清空 + 重排 + 指令对账）").dependOn(&probe7d_run.step);
    check_step.dependOn(&probe7d_run.step);

    // ------------------------------------------------------------------
    // T7-SITE：真实站点体检
    //
    // 把抓下来的真页面塞进 litehtml，只出数字：解析/布局/绘制耗时、页面总高、
    // 各类绘制指令条数、文本片段。用来回答「普通电商站到底能不能看」。
    // 依赖外部 HTML 文件，所以不挂进 check。
    // ------------------------------------------------------------------
    const probeSite_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    probeSite_mod.link_libc = true;
    probeSite_mod.link_libcpp = true;
    probeSite_mod.linkSystemLibrary("gdi32", .{});
    probeSite_mod.linkSystemLibrary("user32", .{});
    probeSite_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probeSite_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probeSite_mod.addObject(adapter_obj);
    probeSite_mod.addCSourceFiles(.{
        .root = b.path("test"),
        .files = &.{"probe_site.c"},
        .flags = &.{ "-std=c11" },
    });
    probeSite_mod.linkLibrary(litehtml_lib);

    const probeSite_exe = b.addExecutable(.{
        .name = "probe_site",
        .root_module = probeSite_mod,
    });
    const probeSite_exe_install = b.addInstallArtifact(probeSite_exe, .{});
    b.getInstallStep().dependOn(&probeSite_exe_install.step);
    b.step("t7site", "T7-SITE：真实站点体检（解析/布局/绘制耗时 + 指令统计）").dependOn(&probeSite_exe_install.step);

    // ------------------------------------------------------------------
    // T7-E：QuickJS-ng（JS 引擎）接入
    //
    // 源码固定在 third_party/quickjs（quickjs-ng，2025 版），编译 5 个 C 文件成静态库，
    // 头文件用 translate-c 生成 Zig 可 import 的模块 `quickjs_c`。
    // 规格见 docs/T7-E-DOM绑定规格.md。
    //
    // zig build t7e      跑 JS 引擎接入探针（求值 + 原生函数回调 + 文本回读）
    // ------------------------------------------------------------------
    const qjs_root = b.path("third_party/quickjs");

    // 引擎的 C 代码**不跟宿主档走**：宿主默认是 Debug（-O0），而 -O0 的 quickjs.c 实测
    // 慢 25–70 倍（1e6 空循环 571 ms vs 正常十几 ms），会把 WPT 的全量耗时和单文件耗时
    // 全部污染成「产品很慢」的假象。这里默认 ReleaseFast，需要调试引擎本身用 -Dqjs-opt=debug。
    const qjs_optimize = b.option(
        std.builtin.Optimize,
        "qjs-opt",
        "QuickJS-ng 的 C 代码优化档（默认 ReleaseFast；调试引擎用 debug）",
    ) orelse .fast;
    const qjs_lib = b.addLibrary(.{
        .name = "quickjs-ng",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = qjs_optimize,
        }),
        .linkage = .static,
    });
    qjs_lib.root_module.link_libc = true;
    qjs_lib.root_module.addIncludePath(qjs_root.path(b, ""));
    qjs_lib.root_module.addCSourceFiles(.{
        .root = qjs_root.path(b, ""),
        .files = &.{
            "dtoa.c",
            "libregexp.c",
            "libunicode.c",
            "quickjs.c",
        },
        .flags = &.{
            "-D_GNU_SOURCE",
            "-funsigned-char",
            "-fno-omit-frame-pointer",
            "-std=c11",
        },
    });

    // T26-A：`JS_VALUE_GET_PTR` 是宏，translate-c 不生成，模块加载器要用它把
    // 「编译成函数对象的模块」还原成 JSModuleDef*。放一个小 C 口，跟引擎一起编。
    qjs_lib.root_module.addCSourceFiles(.{
        .root = b.path("src/js"),
        .files = &.{"qjs_mod.c"},
        .flags = &.{ "-std=c11", "-funsigned-char" },
    });

    const qjs_tc = b.addTranslateC(.{
        .root_source_file = qjs_root.path(b, "quickjs.h"),
        .target = target,
        .optimize = optimize,
    });
    qjs_tc.addIncludePath(qjs_root.path(b, ""));
    const qjs_c_mod = qjs_tc.addModule("quickjs_c");

    const probe7e_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_js.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
        },
    });
    probe7e_mod.link_libc = true;
    probe7e_mod.linkLibrary(qjs_lib);

    const probe7e = b.addExecutable(.{
        .name = "probe_t7e_js",
        .root_module = probe7e_mod,
    });
    const probe7e_install = b.addInstallArtifact(probe7e, .{});
    b.getInstallStep().dependOn(&probe7e_install.step);

    const probe7e_run = b.addRunArtifact(probe7e);
    probe7e_run.step.dependOn(&probe7e_install.step);
    b.step("t7e", "T7-E：JS 引擎接入探针（QuickJS 求值 + 原生函数 + 状态回读）").dependOn(&probe7e_run.step);

    // --- T7-E A 级：DOM 桥（JS 建树 -> litehtml 树 -> 出字）---
    // Zig 0.17 没有 @cImport 了，canvas.h 只能走 translate-c 出一个具名模块。
    const canvas_tc = b.addTranslateC(.{
        .root_source_file = b.path("include/fun/canvas.h"),
        .target = target,
        .optimize = optimize,
    });
    canvas_tc.addIncludePath(b.path("include"));
    const canvas_c_mod = canvas_tc.addModule("fun_canvas");

    // ------------------------------------------------------------------
    // DOM 桥与脚本宿主：page 层要用，所以先建。
    const bridge_mod = b.createModule(.{
        .root_source_file = b.path("src/js/bridge.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    bridge_mod.link_libc = true;
    bridge_mod.addIncludePath(b.path("include"));
    // 页面脚本宿主：内联 <script> + 微任务抽干 + 滚动量注入。故意不依赖 gfx，
    // 这样探针可以在无窗口环境里把脚本跑在真文档上对账。
    const script_mod = b.createModule(.{
        .root_source_file = b.path("src/js/script.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
        },
    });
    script_mod.link_libc = true;

    // T7-C：真页面 + 上屏 + 地址栏 + 前进/后退/刷新
    //
    // 页面层（src/page）是 litehtml 与 DrawList 之间唯一的一层：
    //   host.zig    30 个容器回调 → DrawList（字体走 DWrite+GDI 图集，有界缓存）
    //   page.zig    一份文档的排版高度 / 滚动 / 画
    //   nav.zig     历史栈 + 已解析文档复用（后退不重新解包）
    //   address.zig 地址栏模型（可脱 GUI 单测）
    // 会开窗口，所以不进 check。
    // ------------------------------------------------------------------
    // 网络层要先于 page 层建好：host.zig 要靠 net.css 抓外链样式表
    const net_mod = b.createModule(.{
        .root_source_file = b.path("src/net/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    net_mod.link_libc = true;

    // T26-A：脚本层要靠网络层的 url_join 把模块内相对 import 拼成绝对地址
    // （script_mod 建在 net_mod 之前，所以在这里补接线）
    script_mod.addImport("net", net_mod);

    // 网络层单测（prefetch 扫描器/缓存、script 预算闸门、css 决策）：全程不联网、纯逻辑。
    // T17-C 之前这些测试**从没进过 test step**（net_mod 只是被 page 引用的模块，没人 addTest），
    // 所以「All 10 tests passed」里其实只有 font_id 那 10 条。现在补上，stdio=inherit 让逐条可见。
    const net_tests = b.addTest(.{ .root_module = net_mod });
    const run_net = b.addRunArtifact(net_tests);
    run_net.stdio = .inherit;
    test_step.dependOn(&run_net.step);

    const page_mod = b.createModule(.{
        .root_source_file = b.path("src/page/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
            .{ .name = "script", .module = script_mod },
            .{ .name = "net", .module = net_mod },
        },
    });

    const probe7cpage_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7c_page.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "win32", .module = win32_mod },
            .{ .name = "page", .module = page_mod },
        },
    });
    probe7cpage_mod.link_libc = true;
    probe7cpage_mod.link_libcpp = true;
    probe7cpage_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7cpage_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7cpage_mod.addObject(adapter_obj);
    probe7cpage_mod.linkLibrary(qjs_lib);
    probe7cpage_mod.linkLibrary(litehtml_lib);

    const probe7cpage = b.addExecutable(.{
        .name = "probe_t7c_page",
        .root_module = probe7cpage_mod,
    });
    const probe7cpage_install = b.addInstallArtifact(probe7cpage, .{});
    b.getInstallStep().dependOn(&probe7cpage_install.step);

    const probe7cpage_run = b.addRunArtifact(probe7cpage);
    probe7cpage_run.step.dependOn(&probe7cpage_install.step);
    b.step("t7c-page", "T7-C：真页面 + 地址栏 + 滚动 + 前进/后退（像素与内存对账）").dependOn(&probe7cpage_run.step);

    // ------------------------------------------------------------------
    // 主程序：fun.exe（v1 壳）
    //
    // 这是**唯一一个给人用的可执行文件**：双击打开、地址栏上网、前进后退、
    // 收藏、历史列表。其余 probe_* 都是验收探针，不是产品。
    //   zig build app            出 zig-out\bin\fun.exe
    //   zig build app -Drelease  体积优先（发布用）
    // ------------------------------------------------------------------
    const app_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "win32", .module = win32_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "net", .module = net_mod },
            .{ .name = "shell", .module = shell_mod },
        },
    });
    app_mod.link_libc = true;
    app_mod.link_libcpp = true;
    // T27：标题栏跟随主题要 DwmSetWindowAttribute。mingw 默认库里有 user32/gdi32，
    // 但**不含** dwmapi —— 不显式链，链接期就报 undefined symbol。
    app_mod.linkSystemLibrary("dwmapi", .{});
    app_mod.addIncludePath(b.path("include"));
    for (lh_incs) |q| app_mod.addSystemIncludePath(lh_root.path(b, q));
    // adapter 已在上面编成共享 object（T20），这里只引用
    app_mod.addObject(adapter_obj);
    app_mod.linkLibrary(qjs_lib);
    app_mod.linkLibrary(litehtml_lib);

    const app_exe = b.addExecutable(.{ .name = "fun", .root_module = app_mod });

    // -Dstrip-exe：默认 false —— 打出来一律是 Debug 版（带调试符号，能双击、能断点、能看栈）。
    //   2026-12-23 用户定调：软件还没成型，默认产物必须能调试，不许为编译速度默认剥符号。
    //   这里显式赋 false 而不是留 null：Zig 0.17 在 strip == null 且 optimize == .small 时
    //   仍会自动剥掉 pdb（std/Build/Step/Compile.zig:633 producesPdbFile），留空就漏了。
    //   要提速只能手动 -Dstrip-exe=true：改一行 Zig 实测 81.9 s → 37.9 s（163.9 → 40.8 核秒），
    //   因为 fun.pdb（32.2 MB）不再重写，而 exe 只有 5.52 MB —— 那是 I/O bound，不是 CPU bound。
    app_mod.strip = b.option(bool, "strip-exe", "不生成调试符号（提速，代价是没法用调试器）；默认关闭 = 默认打 Debug 版") orelse false;

    // 关于 Zig 增量编译 —— 2026-12-23 实测过，两条都别试（详见 编译加速框架/06-E0-增量编译实测.md）：
    //   ① `zig build -fincremental`：zig build 自己认这个参数，但实测**没有加速**
    //      （同样改一行 Zig：带参数 74.4 s，不带 69.4 s，反而慢 7%，属噪声范围）；
    //      增量状态确实写了（.zig-cache/z 有 210 项），但跨进程复用时整块重算。
    //   ② build.zig 里 `app_exe.incremental = true` 是**死字段**：
    //      std/Build/Step/Compile.zig:242 只有定义，整个 std/Build 没有一处把它拼进 zig 命令行，
    //      写了等于没写。所以这里不再提供开关，省得以后误以为有。
    // 直接跑 `zig build app` 就要把 exe 装进 zig-out/bin，否则只编译不落盘
    const app_install = b.addInstallArtifact(app_exe, .{});
    b.step("app", "出主程序 zig-out\\bin\\fun.exe（v1 壳：地址栏 / 前进后退 / 收藏 / 历史）").dependOn(&app_install.step);

    // ------------------------------------------------------------------
    // T13：网络（WinHTTP GET + 字符集）
    //
    // `net` 要联网，所以不挂进 check；单测（URL 解析 / Content-Type / 字符集）
    // 不碰网络，挂进 check。
    // ------------------------------------------------------------------

    const net_unit = b.addTest(.{ .root_module = net_mod });
    const net_unit_run = b.addRunArtifact(net_unit);
    check_step.dependOn(&net_unit_run.step);

    // T14：地址栏解析（网址 vs 关键词）。纯函数，无依赖，挂 check。
    const url_mod = b.createModule(.{
        .root_source_file = b.path("src/page/url.zig"),
        .target = target,
        .optimize = optimize,
    });
    const url_unit = b.addTest(.{ .root_module = url_mod });
    const url_unit_run = b.addRunArtifact(url_unit);
    check_step.dependOn(&url_unit_run.step);

    const probe_net_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_net.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "net", .module = net_mod },
        },
    });
    probe_net_mod.link_libc = true;
    probe_net_mod.link_libcpp = true;
    probe_net_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe_net_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe_net_mod.addObject(adapter_obj);
    probe_net_mod.linkLibrary(qjs_lib);
    probe_net_mod.linkLibrary(litehtml_lib);

    const probe_net = b.addExecutable(.{
        .name = "probe_net",
        .root_module = probe_net_mod,
    });
    const probe_net_install = b.addInstallArtifact(probe_net, .{});
    b.getInstallStep().dependOn(&probe_net_install.step);

    const probe_net_run = b.addRunArtifact(probe_net);
    probe_net_run.step.dependOn(&probe_net_install.step);
    // 本版 Build 没有 b.args，URL 走环境变量：set FUN_NET_URL=https://... && zig build net
    b.step("net", "T13：WinHTTP 抓真网页 + 字符集转换 + 排版（需要联网）").dependOn(&probe_net_run.step);
    // --- T7-F-B：iframe 子文档真上屏（多文档 + 盒子裁剪）---
    const probe_frames_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_frames.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fun_canvas", .module = canvas_c_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "gfx", .module = gfx_mod },
        },
    });
    probe_frames_mod.link_libc = true;
    probe_frames_mod.link_libcpp = true;
    probe_frames_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p3| probe_frames_mod.addSystemIncludePath(lh_root.path(b, p3));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe_frames_mod.addObject(adapter_obj);
    probe_frames_mod.linkLibrary(qjs_lib);
    probe_frames_mod.linkLibrary(litehtml_lib);

    const probe_frames = b.addExecutable(.{
        .name = "probe_frames",
        .root_module = probe_frames_mod,
    });

    const probe_frames_run = b.addRunArtifact(probe_frames);
    b.step("frames", "T7-F-B：iframe 子文档真上屏（多文档 + 盒子裁剪 + 命中翻译）").dependOn(&probe_frames_run.step);
    check_step.dependOn(&probe_frames_run.step);

    // ------------------------------------------------------------------
    // T15：外链 CSS（<link> + @import + 四道闸）
    //
    // 离线段（假抓取器）可确定性回归，所以挂进 check；
    // 真站段要联网，靠环境变量 FUN_CSS_URL 触发，没设就跳过。
    // ------------------------------------------------------------------
    const probe_css_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_css.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "net", .module = net_mod },
        },
    });
    probe_css_mod.link_libc = true;
    probe_css_mod.link_libcpp = true;
    probe_css_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe_css_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe_css_mod.addObject(adapter_obj);
    probe_css_mod.linkLibrary(qjs_lib);
    probe_css_mod.linkLibrary(litehtml_lib);

    const probe_css = b.addExecutable(.{ .name = "probe_css", .root_module = probe_css_mod });
    const probe_css_install = b.addInstallArtifact(probe_css, .{});
    b.getInstallStep().dependOn(&probe_css_install.step);
    const probe_css_run = b.addRunArtifact(probe_css);
    probe_css_run.step.dependOn(&probe_css_install.step);
    b.step("css", "T15：外链 CSS（link / @import / 四道闸；真站靠 FUN_CSS_URL）").dependOn(&probe_css_run.step);
    check_step.dependOn(&probe_css_run.step);

    // ------------------------------------------------------------------
    // T16：图片管线（<img> 抓取 + 解码即缩放 + 64 MB LRU + 张数/字节/时间闸）
    //
    // 离线段（假抓取器 + 自拼 PNG）可确定性回归 → 挂 check；
    // 真站段靠 FUN_IMG_URL 触发，没设就跳过。
    // ------------------------------------------------------------------
    const probe_images_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_images.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "net", .module = net_mod },
        },
    });
    // images.zig 自己的 3 条单测（坏地址只试一次 / bad_scheme 不发请求 / 张数闸与预算闸）
    // 它只 import gfx + net，不需要 litehtml，单独一个测试目标最省
    const images_unit_mod = b.createModule(.{
        .root_source_file = b.path("src/page/images.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "net", .module = net_mod },
        },
    });
    images_unit_mod.link_libc = true;
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = images_unit_mod })).step);

    probe_images_mod.link_libc = true;
    probe_images_mod.link_libcpp = true;
    probe_images_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe_images_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe_images_mod.addObject(adapter_obj);
    probe_images_mod.linkLibrary(qjs_lib);
    probe_images_mod.linkLibrary(litehtml_lib);

    const probe_images = b.addExecutable(.{ .name = "probe_images", .root_module = probe_images_mod });
    const probe_images_install = b.addInstallArtifact(probe_images, .{});
    b.getInstallStep().dependOn(&probe_images_install.step);
    const probe_images_run = b.addRunArtifact(probe_images);
    probe_images_run.step.dependOn(&probe_images_install.step);
    b.step("images", "T16：图片抓取/解码即缩放/LRU（真站靠 FUN_IMG_URL）").dependOn(&probe_images_run.step);
    check_step.dependOn(&probe_images_run.step);
    const probe7edom_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_dom.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7edom_mod.link_libc = true;
    probe7edom_mod.link_libcpp = true;
    probe7edom_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7edom_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7edom_mod.addObject(adapter_obj);
    probe7edom_mod.linkLibrary(litehtml_lib);
    probe7edom_mod.linkLibrary(qjs_lib);

    const probe7edom = b.addExecutable(.{
        .name = "probe_t7e_dom",
        .root_module = probe7edom_mod,
    });
    const probe7edom_install = b.addInstallArtifact(probe7edom, .{});
    b.getInstallStep().dependOn(&probe7edom_install.step);

    const probe7edom_run = b.addRunArtifact(probe7edom);
    probe7edom_run.step.dependOn(&probe7edom_install.step);
    b.step("t7e-dom", "T7-E A 级：JS 建树 -> 排版 -> 出字对账").dependOn(&probe7edom_run.step);

    // --- T7-E B 级：样式生效（内联 style / classList / 挂树后改色）---
    const probe7estyle_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_style.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7estyle_mod.link_libc = true;
    probe7estyle_mod.link_libcpp = true;
    probe7estyle_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7estyle_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7estyle_mod.addObject(adapter_obj);
    probe7estyle_mod.linkLibrary(litehtml_lib);
    probe7estyle_mod.linkLibrary(qjs_lib);

    const probe7estyle = b.addExecutable(.{
        .name = "probe_t7e_style",
        .root_module = probe7estyle_mod,
    });
    const probe7estyle_install = b.addInstallArtifact(probe7estyle, .{});
    b.getInstallStep().dependOn(&probe7estyle_install.step);

    const probe7estyle_run = b.addRunArtifact(probe7estyle);
    probe7estyle_run.step.dependOn(&probe7estyle_install.step);
    b.step("t7e-style", "T7-E B 级：内联样式 / classList / 挂树后改色对账").dependOn(&probe7estyle_run.step);


    // --- T7-E：getBoundingClientRect + getComputedStyle 对账 ---
    const probe7erect_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_rect.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7erect_mod.link_libc = true;
    probe7erect_mod.link_libcpp = true;
    probe7erect_mod.addIncludePath(b.path("include"));
    for (lh_incs) |pp| probe7erect_mod.addSystemIncludePath(lh_root.path(b, pp));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7erect_mod.addObject(adapter_obj);
    probe7erect_mod.linkLibrary(litehtml_lib);
    probe7erect_mod.linkLibrary(qjs_lib);

    const probe7erect = b.addExecutable(.{
        .name = "probe_t7e_rect",
        .root_module = probe7erect_mod,
    });
    const probe7erect_install = b.addInstallArtifact(probe7erect, .{});
    b.getInstallStep().dependOn(&probe7erect_install.step);

    const probe7erect_run = b.addRunArtifact(probe7erect);
    probe7erect_run.step.dependOn(&probe7erect_install.step);
    b.step("t7e-rect", "T7-E：getBoundingClientRect / getComputedStyle 对账").dependOn(&probe7erect_run.step);
    check_step.dependOn(&probe7erect_run.step);

    // --- T7-E：页面脚本宿主（内联 <script> + 微任务 + 滚动注入）---
    const probe7escript_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_script.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "script", .module = script_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7escript_mod.link_libc = true;
    probe7escript_mod.link_libcpp = true;
    probe7escript_mod.addIncludePath(b.path("include"));
    for (lh_incs) |pp| probe7escript_mod.addSystemIncludePath(lh_root.path(b, pp));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7escript_mod.addObject(adapter_obj);
    probe7escript_mod.linkLibrary(litehtml_lib);
    probe7escript_mod.linkLibrary(qjs_lib);

    const probe7escript = b.addExecutable(.{
        .name = "probe_t7e_script",
        .root_module = probe7escript_mod,
    });
    const probe7escript_install = b.addInstallArtifact(probe7escript, .{});
    b.getInstallStep().dependOn(&probe7escript_install.step);

    const probe7escript_run = b.addRunArtifact(probe7escript);
    probe7escript_run.step.dependOn(&probe7escript_install.step);
    b.step("t7e-script", "T7-E：内联脚本 / 微任务抽干 / 滚动注入对账").dependOn(&probe7escript_run.step);
    check_step.dependOn(&probe7escript_run.step);

    // --- T26-A：`<script type="module">` 真跑 + import 真解析（进程内模块表，不联网）---
    const probe26a_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t26a_module.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "script", .module = script_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe26a_mod.link_libc = true;
    probe26a_mod.link_libcpp = true;
    probe26a_mod.addIncludePath(b.path("include"));
    for (lh_incs) |pp| probe26a_mod.addSystemIncludePath(lh_root.path(b, pp));
    probe26a_mod.addObject(adapter_obj);
    probe26a_mod.linkLibrary(litehtml_lib);
    probe26a_mod.linkLibrary(qjs_lib);

    const probe26a = b.addExecutable(.{
        .name = "probe_t26a_module",
        .root_module = probe26a_mod,
    });
    const probe26a_install = b.addInstallArtifact(probe26a, .{});
    b.getInstallStep().dependOn(&probe26a_install.step);

    const probe26a_run = b.addRunArtifact(probe26a);
    probe26a_run.step.dependOn(&probe26a_install.step);
    b.step("t26a", "T26-A：module 脚本执行 + import 解析").dependOn(&probe26a_run.step);
    check_step.dependOn(&probe26a_run.step);
    // --- T7-E 哨兵：真 React 18.2 跑一遍，把第一个卡点找出来 ---
    // 不走 install step（React 的 UMD 有 140 KB，装进 zig-out 没意义），
    // 直接跑 addExecutable + 传两个 UMD 文件的路径。
    const probe7ereact_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_react.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });    probe7ereact_mod.link_libc = true;
    probe7ereact_mod.link_libcpp = true;
    probe7ereact_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7ereact_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7ereact_mod.addObject(adapter_obj);
    probe7ereact_mod.linkLibrary(litehtml_lib);
    probe7ereact_mod.linkLibrary(qjs_lib);

    // React UMD 放仓库外的临时目录。Zig 0.17 的 std.process 没有 args()，
    // 路径走 build option 编进二进制，别在探针里解析命令行。
    // 素材来源（2026-12-19）：
    //   https://unpkg.com/react@18.2.0/umd/react.production.min.js        -> react.js
    //   https://unpkg.com/react-dom@18.2.0/umd/react-dom.production.min.js -> react-dom.js
    // 注意本机这个 Agent 是 SYSTEM 跑的，$env:TEMP 是 C:\Windows\TEMP，不是用户目录。
    const react_dir = b.option([]const u8, "react-dir", "目录里要有 react.js 和 react-dom.js（React 18.2 UMD 生产版）") orelse "E:/codes/fun/.zig-cache/react182";
    const react_opts = b.addOptions();
    react_opts.addOption([]const u8, "react_js", b.pathJoin(&.{ react_dir, "react.js" }));
    react_opts.addOption([]const u8, "react_dom_js", b.pathJoin(&.{ react_dir, "react-dom.js" }));
    probe7ereact_mod.addImport("opts", react_opts.createModule());

    const probe7ereact = b.addExecutable(.{
        .name = "probe_t7e_react",
        .root_module = probe7ereact_mod,
    });
    // QuickJS 的栈配额是拿 C 栈指针算的（stack_top - stack_size），默认 1MB 实测只够
    // 14 层 JS 递归，React 一 commit 就 RangeError。线程栈放到 16MB，配额给到 4MB。
    probe7ereact.stack_size = 16 * 1024 * 1024;

    const probe7ereact_run = b.addRunArtifact(probe7ereact);
    b.step("t7e-react", "T7-E 哨兵：真 React 18.2 在桥上的第一个卡点").dependOn(&probe7ereact_run.step);

    // --- T7-E 里程碑：真页面（litehtml 解析出的 #root）里挂 React 18.2 ---
    const probe7emount_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_mount.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "script", .module = script_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7emount_mod.link_libc = true;
    probe7emount_mod.link_libcpp = true;
    probe7emount_mod.addIncludePath(b.path("include"));
    for (lh_incs) |pp| probe7emount_mod.addSystemIncludePath(lh_root.path(b, pp));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7emount_mod.addObject(adapter_obj);
    probe7emount_mod.linkLibrary(litehtml_lib);
    probe7emount_mod.linkLibrary(qjs_lib);
    probe7emount_mod.addImport("opts", react_opts.createModule());

    const probe7emount = b.addExecutable(.{
        .name = "probe_t7e_mount",
        .root_module = probe7emount_mod,
    });
    probe7emount.stack_size = 16 * 1024 * 1024;

    const probe7emount_run = b.addRunArtifact(probe7emount);
    b.step("t7e-mount", "T7-E：真页面 #root 挂 React 18.2（C14/C15/C16 联合作战）").dependOn(&probe7emount_run.step);

    // --- T7-E C2：事件系统（命中测试 + 捕获/冒泡 + React onClick）---
    const probe7eevent_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_event.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7eevent_mod.link_libc = true;
    probe7eevent_mod.link_libcpp = true;
    probe7eevent_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7eevent_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7eevent_mod.addObject(adapter_obj);
    probe7eevent_mod.linkLibrary(litehtml_lib);
    probe7eevent_mod.linkLibrary(qjs_lib);
    probe7eevent_mod.addImport("opts", react_opts.createModule());

    const probe7eevent = b.addExecutable(.{
        .name = "probe_t7e_event",
        .root_module = probe7eevent_mod,
    });
    probe7eevent.stack_size = 16 * 1024 * 1024;

    const probe7eevent_run = b.addRunArtifact(probe7eevent);
    b.step("t7e-event", "T7-E C2：命中测试 + 事件派发（React onClick + useState）").dependOn(&probe7eevent_run.step);
    // --- T7-F-A：iframe 子文档探针 ---
    const probe7eiframe_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_iframe.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7eiframe_mod.link_libc = true;
    probe7eiframe_mod.link_libcpp = true;
    probe7eiframe_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p2| probe7eiframe_mod.addSystemIncludePath(lh_root.path(b, p2));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7eiframe_mod.addObject(adapter_obj);
    probe7eiframe_mod.linkLibrary(litehtml_lib);
    probe7eiframe_mod.linkLibrary(qjs_lib);

    const probe7eiframe = b.addExecutable(.{
        .name = "probe_t7e_iframe",
        .root_module = probe7eiframe_mod,
    });
    probe7eiframe.stack_size = 16 * 1024 * 1024;

    const probe7eiframe_run = b.addRunArtifact(probe7eiframe);
    b.step("t7e-iframe", "T7-F-A：iframe 子文档（contentDocument/contentWindow/load）").dependOn(&probe7eiframe_run.step);
    check_step.dependOn(&probe7eiframe_run.step);

    // --- T7-E C12：Range 诊断探针 ---
    const probe7erange_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_range.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7erange_mod.link_libc = true;
    probe7erange_mod.link_libcpp = true;
    probe7erange_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7erange_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7erange_mod.addObject(adapter_obj);
    probe7erange_mod.linkLibrary(litehtml_lib);
    probe7erange_mod.linkLibrary(qjs_lib);

    const probe7erange = b.addExecutable(.{
        .name = "probe_t7e_range",
        .root_module = probe7erange_mod,
    });
    probe7erange.stack_size = 16 * 1024 * 1024;
    const probe7erange_run = b.addRunArtifact(probe7erange);
    b.step("t7e-range", "T7-E C12：Range 诊断（PI 部分选区 / 活体边界）").dependOn(&probe7erange_run.step);

    // --- T7-E 诊断：Vue 3.5（只诊断，不算 C 档）---
    // 素材：https://unpkg.com/vue@3.5.13/dist/vue.global.prod.js  (157,924 B)
    const vue_dir = b.option([]const u8, "vue-dir", "目录里要有 vue.global.prod.js（Vue 3.5 完整版）") orelse "E:/codes/fun/.zig-cache/vue35";
    const vue_opts = b.addOptions();
    vue_opts.addOption([]const u8, "vue_js", b.pathJoin(&.{ vue_dir, "vue.global.prod.js" }));

    const probe7evue_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_vue.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7evue_mod.link_libc = true;
    probe7evue_mod.link_libcpp = true;
    probe7evue_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7evue_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7evue_mod.addObject(adapter_obj);
    probe7evue_mod.linkLibrary(litehtml_lib);
    probe7evue_mod.linkLibrary(qjs_lib);
    probe7evue_mod.addImport("opts", vue_opts.createModule());

    const probe7evue = b.addExecutable(.{
        .name = "probe_t7e_vue",
        .root_module = probe7evue_mod,
    });
    probe7evue.stack_size = 16 * 1024 * 1024;

    const probe7evue_run = b.addRunArtifact(probe7evue);
    b.step("t7e-vue", "T7-E 诊断：Vue 3.5 能不能挂上去（注释占位 + keyed 移动）").dependOn(&probe7evue_run.step);

    // --- T7-E C3：点哪儿打哪儿（真实坐标命中 -> 最近的已登记节点 -> 派发）---
    const probe7ehit_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t7e_hit.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    probe7ehit_mod.link_libc = true;
    probe7ehit_mod.link_libcpp = true;
    probe7ehit_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| probe7ehit_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    probe7ehit_mod.addObject(adapter_obj);
    probe7ehit_mod.linkLibrary(litehtml_lib);
    probe7ehit_mod.linkLibrary(qjs_lib);
    probe7ehit_mod.addImport("opts", react_opts.createModule());

    const probe7ehit = b.addExecutable(.{
        .name = "probe_t7e_hit",
        .root_module = probe7ehit_mod,
    });
    probe7ehit.stack_size = 16 * 1024 * 1024;

    const probe7ehit_run = b.addRunArtifact(probe7ehit);
    b.step("t7e-hit", "T7-E C3：按真实坐标命中并派发（点哪儿打哪儿）").dependOn(&probe7ehit_run.step);

    // --- T7-E C4：WPT 跑测器（度量工具，不是门禁）---
    const wpt_list = b.option([]const u8, "wpt-list", "每行一个 .html 绝对路径的清单") orelse "C:/Windows/TEMP/wpt_filelist.txt";
    const wpt_harness = b.option([]const u8, "wpt-harness", "harness 子集路径") orelse "test/wpt_harness.js";
    const wpt_opts = b.addOptions();
    wpt_opts.addOption([]const u8, "list", wpt_list);
    wpt_opts.addOption([]const u8, "harness", wpt_harness);

    const wpt_run_mod = b.createModule(.{
        .root_source_file = b.path("tools/wpt_run.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "quickjs_c", .module = qjs_c_mod },
            .{ .name = "bridge", .module = bridge_mod },
            .{ .name = "fun_canvas", .module = canvas_c_mod },
        },
    });
    wpt_run_mod.link_libc = true;
    wpt_run_mod.link_libcpp = true;
    wpt_run_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| wpt_run_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    wpt_run_mod.addObject(adapter_obj);
    wpt_run_mod.linkLibrary(litehtml_lib);
    wpt_run_mod.linkLibrary(qjs_lib);
    wpt_run_mod.addImport("opts", wpt_opts.createModule());

    const wpt_run = b.addExecutable(.{
        .name = "wpt_run",
        .root_module = wpt_run_mod,
    });
    wpt_run.stack_size = 32 * 1024 * 1024;

    // 不直接 run：清单要先由外部生成，用 zig build wpt 只出可执行文件
    const wpt_install = b.addInstallArtifact(wpt_run, .{});
    b.step("wpt", "T7-E C4：编出 WPT 跑测器（需要先准备 -Dwpt-list 指向的清单）").dependOn(&wpt_install.step);
    b.step("wpt-run", "T7-E C4：跑清单里的 WPT 用例并把结果打到 stdout").dependOn(&b.addRunArtifact(wpt_run).step);
    // ------------------------------------------------------------------
    // T10：性能仪表（bench）——六段计时 + JSON，口径见 docs/PERF-口径.md
    // 不进 check：它要真开 D3D11、跑几十轮，属于「度量工具」不是门禁。
    // ------------------------------------------------------------------
    const bench_runs = b.option(u32, "bench-runs", "每页热态轮数（默认 20）") orelse 20;
    const bench_file = b.option([]const u8, "bench-file", "可选：额外测一份真实 HTML 的绝对路径") orelse "";
    const bench_out = b.option([]const u8, "bench-out", "JSON 输出路径") orelse "zig-out/bench.json";
    const bench_w = b.option(u32, "bench-width", "视口宽（默认 960）") orelse 960;
    const bench_h = b.option(u32, "bench-height", "视口高（默认 600）") orelse 600;
    // 离线档：把所有 HTTP 抓取短路掉，量「纯解析」到底多少。
    // 不加这个开关，必应页那 6 个 r.bing.com 的样式表会被真发出去，
    // 每次 100~180ms，全被记进 parse（2026-12-22 实测，见 docs/PERF-口径.md）。
    const bench_offline = b.option(bool, "bench-offline", "bench 期间禁止一切 HTTP 抓取（量纯解析）") orelse false;
    const bench_opts = b.addOptions();
    bench_opts.addOption(bool, "offline", bench_offline);
    bench_opts.addOption(usize, "runs", bench_runs);
    bench_opts.addOption([]const u8, "file", bench_file);
    bench_opts.addOption([]const u8, "out", bench_out);
    bench_opts.addOption(u32, "width", bench_w);
    bench_opts.addOption(u32, "height", bench_h);

    // 夹具生成器：bench 与解析对照实验共用一份，别让两处的测量页面各自长歪
    const fixtures_mod = b.createModule(.{
        .root_source_file = b.path("test/fixtures.zig"),
        .target = target,
        .optimize = optimize,
    });

    const bench_mod = b.createModule(.{
        .root_source_file = b.path("test/bench.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "fixtures", .module = fixtures_mod },
        },
    });
    bench_mod.link_libc = true;
    bench_mod.link_libcpp = true;
    bench_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| bench_mod.addSystemIncludePath(lh_root.path(b, p));
    // adapter 已在上面编成共享 object（T20），这里只引用
    bench_mod.addObject(adapter_obj);
    bench_mod.linkLibrary(qjs_lib);
    bench_mod.linkLibrary(litehtml_lib);
    bench_mod.addImport("bench_opts", bench_opts.createModule());

    const bench_exe = b.addExecutable(.{ .name = "bench", .root_module = bench_mod });
    const bench_exe_install = b.addInstallArtifact(bench_exe, .{});
    b.getInstallStep().dependOn(&bench_exe_install.step);
    const bench_run = b.addRunArtifact(bench_exe);
    bench_run.step.dependOn(&bench_exe_install.step);
    b.step("bench", "T10：性能仪表（canvas/parse/layout/script/draw/raster 六段 + JSON）").dependOn(&bench_run.step);
    // ------------------------------------------------------------------
    // T10-B：资源仪表（bench-res）——内存 / 分配 / CPU / 体积，口径见 docs/PERF-资源.md
    // 必须 -Dalloc-perf=true 才有分配与存活数字；不开也能跑，那两列恒 0。
    // 不进 check：要真开 D3D11、连开 10 页，属于度量工具不是门禁。
    // ------------------------------------------------------------------
    const bench_res_out = b.option([]const u8, "bench-res-out", "资源仪表 JSON 输出路径") orelse "zig-out/bench_res.json";

    const res_opts = b.addOptions();
    res_opts.addOption(usize, "runs", bench_runs);
    res_opts.addOption([]const u8, "file", bench_file);
    res_opts.addOption([]const u8, "out", bench_res_out);
    res_opts.addOption(u32, "width", bench_w);
    res_opts.addOption(u32, "height", bench_h);
    res_opts.addOption(bool, "alloc_perf", alloc_perf);

    // 分配计数只编进 bench_res 这一个可执行文件，常规构建与 bench 完全不受影响
    // flags 已并进 adapter_obj_alloc（T20），这里不再单独声明

    const res_mod = b.createModule(.{
        .root_source_file = b.path("test/bench_res.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "fixtures", .module = fixtures_mod },
        },
    });
    res_mod.link_libc = true;
    res_mod.link_libcpp = true;
    res_mod.addIncludePath(b.path("include"));
    for (lh_incs) |ip| res_mod.addSystemIncludePath(lh_root.path(b, ip));
    // adapter 已在上面编成共享 object（T20），这里只引用。
    // alloc_perf 开时用带 -DFUN_ALLOC_PERF 的那份，否则用通用那份。
    if (adapter_obj_alloc) |ao| res_mod.addObject(ao) else res_mod.addObject(adapter_obj);
    res_mod.linkLibrary(qjs_lib);
    res_mod.linkLibrary(litehtml_lib);
    res_mod.addImport("res_opts", res_opts.createModule());

    const res_exe = b.addExecutable(.{ .name = "bench_res", .root_module = res_mod });
    const res_exe_install = b.addInstallArtifact(res_exe, .{});
    b.getInstallStep().dependOn(&res_exe_install.step);
    const res_run = b.addRunArtifact(res_exe);
    res_run.step.dependOn(&res_exe_install.step);
    b.step("bench-res", "T10-B：资源仪表（rss/分配/存活/CPU/体积 + JSON）").dependOn(&res_run.step);

    // ------------------------------------------------------------------
    // 解析阶段对照实验：A=纯 gumbo，B=createFromString，一次性诊断不进 check
    // ------------------------------------------------------------------
    const parse_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_parse.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "gfx", .module = gfx_mod },
            .{ .name = "page", .module = page_mod },
            .{ .name = "fixtures", .module = fixtures_mod },
        },
    });
    parse_mod.link_libc = true;
    parse_mod.link_libcpp = true;
    parse_mod.addIncludePath(b.path("include"));
    for (lh_incs) |p| parse_mod.addSystemIncludePath(lh_root.path(b, p));
    parse_mod.addCSourceFiles(.{
        .root = b.path("test"),
        .files = &.{"gumbo_probe.cpp"},
        .flags = &.{ "-std=c++17", "-Ithird_party/litehtml/src/gumbo/src" },
    });
    // adapter 已在上面编成共享 object（T20），这里只引用
    parse_mod.addObject(adapter_obj);
    parse_mod.linkLibrary(qjs_lib);
    parse_mod.linkLibrary(litehtml_lib);

    const parse_exe = b.addExecutable(.{ .name = "parse_split", .root_module = parse_mod });
    const parse_exe_install = b.addInstallArtifact(parse_exe, .{});
    b.getInstallStep().dependOn(&parse_exe_install.step);
    const parse_run = b.addRunArtifact(parse_exe);
    parse_run.step.dependOn(&parse_exe_install.step);
    b.step("parse-split", "诊断：拆开 parse 段（纯 gumbo vs createFromString），一次性实验").dependOn(&parse_run.step);
}

// ---------------------------------------------------------------------------
// T16：stb_image（PNG/JPEG 内存解码）
//
// 为什么 C 源要挂在 module 上而不是 Zig 里带 IMPLEMENTATION：
// translate-c 只翻**声明**，实现（大量 static 函数体）必须由 C 编译器真编一遍，
// 所以走 addCSourceFile + 一个独立的 stb_impl.c。两边宏必须完全一致（只开 PNG/JPEG），
// 否则声明集合和实现集合会错位。
//
// 为什么 link_libc：stb 内部走 malloc/realloc。曾经为省构建时间改成进程堆，
// PNG 解码一律静默 "outofmem"（myzig 的坑 80，踩过一次就够了）。
// ---------------------------------------------------------------------------
fn addStbImage(
    b: *std.Build,
    mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    mod.addCSourceFile(.{ .file = b.path("third_party/stb/stb_impl.c"), .flags = &.{"-w"} });
    mod.addIncludePath(b.path("third_party/stb"));
    // 不链 CRT 时 C 编译单元没有标准头搜索路径，但 stb 要 <string.h>/<math.h> 的声明。
    // 借 Zig 自带那份 mingw 头（只用声明），路径从构建图派生，不硬编码安装位置。
    const mingw_inc = std.Build.LazyPath.zig_lib.join(b.allocator, "libc/include/any-windows-any") catch @panic("OOM");
    const mingw_hdr = std.Build.LazyPath.zig_lib.join(b.allocator, "libc/mingw/include") catch @panic("OOM");
    mod.addIncludePath(mingw_inc);
    mod.addIncludePath(mingw_hdr);

    const tc = b.addTranslateC(.{
        .root_source_file = b.path("third_party/stb/stb_c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
    });
    tc.addIncludePath(b.path("third_party/stb"));
    tc.addIncludePath(mingw_inc);
    tc.addIncludePath(mingw_hdr);
    mod.addImport("stb", tc.createModule());

    mod.link_libc = true;
}
