const std = @import("std");

// Zigfly 构建入口。
//
// 现状（2026-12-18）：
//   - 外壳层（src/shell）与它的单测在这里；
//   - gfx（手写 D3D11 绑定 + 离屏渲染 + DrawList + DirectWrite 度量 + GDI 字形 + WIC 解图）作为具名模块 `gfx` 供探针 import；
//   - C/C++ 侧（litehtml 适配器）目前仍由 `build/build_probe.bat` 单独验证，还没接进来。
//
// 用法：
//   zig build check         全量验收：外壳层单测 + T3 离屏 + T4 DrawList + T2 字体 + T5 图片
//   zig build test          只跑外壳层单测（不起窗口、不碰 D3D11）
//   zig build smoke         T3：D3D11 离屏探针（出 zig-out\t3_offscreen.bmp）
//   zig build t4            T4：DrawList 探针（出 zig-out\t4_drawlist.bmp）
//   zig build t2            T2：字体层探针（出 zig-out\t2_text.bmp）
//   zig build t5            T5：图片探针（出 zig-out\t5_image.bmp）
//   zig build               目前没有产物（避免把"还没实现的 exe"伪装出来）

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
    });
    const optimize = b.standardOptimizeOption(.{
        .preferred_optimize_mode = .ReleaseSmall,
    });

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
    const smoke = b.addExecutable(.{ .name = "smoke_d3d11", .root_module = smoke_mod });
    b.installArtifact(smoke);

    const smoke_run = b.addRunArtifact(smoke);
    smoke_run.step.dependOn(b.getInstallStep());
    b.step("smoke", "跑 D3D11 离屏探针（出 BMP + 像素对账）").dependOn(&smoke_run.step);

    // T4 探针：DrawList（矩形/圆角/边框/裁剪栈/alpha 混合）→ 提交 → 像素对账。
    const probe4_mod = b.createModule(.{
        .root_source_file = b.path("test/probe_t4_drawlist.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe4_mod.addImport("gfx", gfx_mod);
    const probe4 = b.addExecutable(.{ .name = "probe_t4_drawlist", .root_module = probe4_mod });
    b.installArtifact(probe4);

    const probe4_run = b.addRunArtifact(probe4);
    probe4_run.step.dependOn(b.getInstallStep());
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
    b.installArtifact(probe2);

    const probe2_run = b.addRunArtifact(probe2);
    probe2_run.step.dependOn(b.getInstallStep());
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
    b.installArtifact(probe5);

    const probe5_run = b.addRunArtifact(probe5);
    probe5_run.step.dependOn(b.getInstallStep());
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
    b.installArtifact(probe6);

    const probe6_run = b.addRunArtifact(probe6);
    probe6_run.step.dependOn(b.getInstallStep());
    b.step("t6", "跑 T6 脏矩形探针（合并 + 区域提交 + 增量==全量像素对账）").dependOn(&probe6_run.step);
    check_step.dependOn(&probe6_run.step);
}