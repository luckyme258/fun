const std = @import("std");

// Zigfly 构建入口。
//
// 现状（2026-12-18）：
//   - 本 build.zig 目前只负责**外壳层（src/shell）**与它的单测，因为内核侧
//     （litehtml 适配器 + D3D11 渲染 + DirectWrite）还在 T2/T3 阶段，
//     那一堆 C/C++ 目前仍由 `build/build_probe.bat` 单独验证，没有接进这里。
//   - 等 T4 的 Renderer 接口落地后，再把 `build_probe.bat` 里那套
//     `-isystem` + zig c++ 的逻辑搬进本文件（用 b.addCSourceFiles + addIncludePath）。
//
// 用法：
//   zig build test          跑外壳层单测（不起窗口、不碰 D3D11）
//   zig build              目前没有产物（避免把"还没实现的 exe"伪装出来）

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
    const test_step = b.step("test", "跑外壳层单测");
    test_step.dependOn(&b.addRunArtifact(shell_tests).step);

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
}