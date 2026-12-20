// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 资源仪表（bench-res）：量「建一页要多少字节、多少次分配、多少 CPU」。
//!
//! 口径定义在 `docs/PERF-资源.md` —— **改定义必须同步改文档**。
//! 四个指标：
//!   rss_page          进程私有字节增量（只看第 1 次开页，后续轮次有池化效应）
//!   alloc_per_elem    建页期间 new 次数 ÷ 元素数
//!   live_bytes_per_elem  建页后仍存活的 new 字节 ÷ 元素数
//!   cpu_page_ms       GetProcessTimes(user+kernel) 增量（比墙钟稳，本机墙钟抖 ±20%）
//!
//! 为什么不用墙钟：同一份代码 parse 在 108–118 ms 之间跳，CPU 时间跨日期还能比。
//! 为什么分配次数比时间重要：低端机的「重」来自碎片与缺页，不来自毫秒。
//!
//! 用法（必须带 -Dalloc-perf=true，否则分配/存活两列恒为 0）：
//!   zig build bench-res -Dfast -Dalloc-perf=true -Dbench-runs=10
//! 产物：`zig-out/bench_res.json` + stdout 一张表。

const std = @import("std");
const builtin = @import("builtin");
const fixtures = @import("fixtures");
const gfx = @import("gfx");
const page = @import("page");
const opts = @import("res_opts");

const drawlist = gfx.drawlist;
const text = gfx.text;
const nowNs = gfx.nowNs;

const viewport_w: u32 = opts.width;
const viewport_h: u32 = opts.height;
const max_runs: usize = 64;
const run_count: usize = @min(max_runs, @max(1, opts.runs));

const bg = drawlist.Color{ .r = 0xFF, .g = 0xFF, .b = 0xFF, .a = 255 };

// 验收线（v1，见文档 §2）：超线只标，不 fail —— 这是仪表，不是门禁
const limit_rss_mb: f64 = 30.0;
const limit_alloc_per_elem: f64 = 2.0;
const limit_live_kb_per_elem: f64 = 1.5;
const limit_cpu_ms: f64 = 200.0;

const atlas_px: u32 = 1024; // text.Atlas.init(..., 1024)：1024² × 1 字节（R8_UNORM）= 1 MB 常驻

// ---------------------------------------------------------------------------
// Windows 资源读数
// ---------------------------------------------------------------------------

const FILETIME = extern struct { lo: u32, hi: u32 };

const PMC = extern struct {
    cb: u32,
    page_faults: u32,
    peak_working_set: usize,
    working_set: usize,
    quota_peak_paged: usize,
    quota_paged: usize,
    quota_peak_nonpaged: usize,
    quota_nonpaged: usize,
    pagefile: usize,
    peak_pagefile: usize,
};

extern "kernel32" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcessTimes(h: ?*anyopaque, create: *FILETIME, exit: *FILETIME, kern: *FILETIME, user: *FILETIME) callconv(.winapi) i32;
extern "kernel32" fn GetModuleFileNameW(h: ?*anyopaque, buf: [*]u16, n: u32) callconv(.winapi) u32;
extern "kernel32" fn CreateFileW(path: [*:0]const u16, access: u32, share: u32, sa: ?*anyopaque, disp: u32, flags: u32, tmpl: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetFileSizeEx(h: ?*anyopaque, size: *i64) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(h: ?*anyopaque) callconv(.winapi) i32;
extern "psapi" fn GetProcessMemoryInfo(h: ?*anyopaque, pmc: *PMC, cb: u32) callconv(.winapi) i32;

// 适配器钩子（符号恒存在，未开 -Dalloc-perf 时返回 0）
extern fn fun_dbg_alloc_reset() void;
extern fn fun_dbg_alloc_snapshot(out: *AllocSnap) void;
extern fn fun_dbg_reset_calls() void;
extern fn fun_dbg_create_element_count() c_long;
extern fn fun_dbg_style_stats(doc: ?*anyopaque, out: *StyleStats) void;
extern fn fun_dbg_sizeof_css_properties() u64;
extern fn fun_dbg_sizeof_element() u64;

/// 样式拆解口径：unique_css = 去重后的 css_properties 对象数（文本节点共享父节点那份）
const StyleStats = extern struct {
    nodes: u64,
    unique_css: u64,
    css_bytes: u64,
};

const AllocSnap = extern struct {
    allocs: u64,
    frees: u64,
    bytes: u64,
    live_bytes: u64,
    peak_live: u64,
};

fn memInfo() PMC {
    var m: PMC = std.mem.zeroes(PMC);
    m.cb = @sizeOf(PMC);
    _ = GetProcessMemoryInfo(GetCurrentProcess(), &m, @sizeOf(PMC));
    return m;
}

fn ftTicks(ft: FILETIME) u64 {
    return (@as(u64, ft.hi) << 32) | @as(u64, ft.lo);
}

fn cpuMs() f64 {
    var c: FILETIME = undefined;
    var e: FILETIME = undefined;
    var k: FILETIME = undefined;
    var u: FILETIME = undefined;
    if (GetProcessTimes(GetCurrentProcess(), &c, &e, &k, &u) == 0) return 0;
    const ticks = ftTicks(k) + ftTicks(u); // 100 ns 单位
    return @as(f64, @floatFromInt(ticks)) / 10000.0;
}

fn selfExeBytes() u64 {
    var buf: [1024]u16 = undefined;
    const n = GetModuleFileNameW(null, &buf, buf.len);
    if (n == 0 or n >= buf.len) return 0;
    buf[n] = 0;
    const h = CreateFileW(@ptrCast(&buf), 0x80000000, 7, null, 3, 0x80, null) orelse return 0;
    defer _ = CloseHandle(h);
    var size: i64 = 0;
    if (GetFileSizeEx(h, &size) == 0) return 0;
    return @intCast(size);
}

// ---------------------------------------------------------------------------
// 单轮采样
// ---------------------------------------------------------------------------

const Sample = struct {
    cpu_ms: f64 = 0,
    wall_ms: f64 = 0,
    allocs: u64 = 0,
    alloc_bytes: u64 = 0,
    live_bytes: u64 = 0,
    peak_live: u64 = 0,
    rss_delta: i64 = 0, // 私有字节增量（字节，可能为负：开了页反而回收了缓存）
    private_bytes: usize = 0,
    elements: u64 = 0,
    nodes: u64 = 0,
    style_objs: u64 = 0,
    style_bytes: u64 = 0,
};

const PageResult = struct {
    name: []const u8,
    bytes: usize,
    elements: u64 = 0,
    ok: bool = false,
    err: []const u8 = "",
    cold: Sample = .{},
    warm: [max_runs]Sample = std.mem.zeroes([max_runs]Sample),
    warm_n: usize = 0,
    private_after_close: usize = 0,
};

fn sampleOnce(st: *State, html: []const u8) !Sample {
    fun_dbg_alloc_reset();
    fun_dbg_reset_calls();

    const c0 = cpuMs();
    const w0 = nowNs();
    const p0 = memInfo().pagefile; // PrivateUsage ≈ 私有提交字节

    var ph: page.Page.PhaseNs = .{};
    var p = try page.Page.openTimed(st.host, "bench://res", html, @intCast(viewport_w), @intCast(viewport_h), &ph);
    defer p.close();

    const after = memInfo();
    const c1 = cpuMs();
    const w1 = nowNs();

    var a: AllocSnap = undefined;
    fun_dbg_alloc_snapshot(&a);

    // 样式拆解：必须在 p 还开着的时候量
    var ss: StyleStats = .{ .nodes = 0, .unique_css = 0, .css_bytes = 0 };
    fun_dbg_style_stats(p.doc, &ss);

    return .{
        .cpu_ms = c1 - c0,
        .wall_ms = @as(f64, @floatFromInt(w1 - w0)) / 1e6,
        .allocs = a.allocs,
        .alloc_bytes = a.bytes,
        .live_bytes = a.live_bytes,
        .peak_live = a.peak_live,
        .rss_delta = @as(i64, @intCast(after.pagefile)) - @as(i64, @intCast(p0)),
        .private_bytes = after.pagefile,
        .elements = @intCast(fun_dbg_create_element_count()),
        .nodes = ss.nodes,
        .style_objs = ss.unique_css,
        .style_bytes = ss.css_bytes,
    };
}

// ---------------------------------------------------------------------------
// 统计
// ---------------------------------------------------------------------------

fn median(buf: []f64) f64 {
    if (buf.len == 0) return 0;
    var i: usize = 1;
    while (i < buf.len) : (i += 1) {
        const key = buf[i];
        var j = i;
        while (j > 0 and buf[j - 1] > key) : (j -= 1) buf[j] = buf[j - 1];
        buf[j] = key;
    }
    if (buf.len % 2 == 1) return buf[buf.len / 2];
    return (buf[buf.len / 2 - 1] + buf[buf.len / 2]) / 2.0;
}

fn medianU64(samples: []const Sample, comptime field: []const u8) f64 {
    var buf: [max_runs]f64 = undefined;
    if (samples.len == 0) return 0;
    for (samples, 0..) |s, i| buf[i] = @floatFromInt(@field(s, field));
    return median(buf[0..samples.len]);
}

fn medianF64(samples: []const Sample, comptime field: []const u8) f64 {
    var buf: [max_runs]f64 = undefined;
    if (samples.len == 0) return 0;
    for (samples, 0..) |s, i| buf[i] = @field(s, field);
    return median(buf[0..samples.len]);
}

// ---------------------------------------------------------------------------
// 文件 / 提交号（与 bench.zig 同口径，不共享代码：两边都只是三十行胶水）
// ---------------------------------------------------------------------------

extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, f: ?*anyopaque) usize;
extern fn fseek(f: ?*anyopaque, off: c_long, whence: c_int) c_int;
extern fn ftell(f: ?*anyopaque) c_long;
extern fn fclose(f: ?*anyopaque) c_int;

const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;

var g_path_buf: [1024]u8 = undefined;

fn toCString(s: []const u8) [*:0]const u8 {
    const n = @min(s.len, g_path_buf.len - 1);
    @memcpy(g_path_buf[0..n], s[0..n]);
    g_path_buf[n] = 0;
    return @ptrCast(&g_path_buf[0]);
}

fn slurp(path: []const u8, out: []u8) ?[]const u8 {
    const f = fopen(toCString(path), "rb") orelse return null;
    defer _ = fclose(f);
    if (fseek(f, 0, SEEK_END) != 0) return null;
    const size = ftell(f);
    if (size < 0 or @as(usize, @intCast(size)) > out.len) return null;
    if (fseek(f, 0, SEEK_SET) != 0) return null;
    const got = fread(out.ptr, 1, @intCast(size), f);
    return out[0..got];
}

var g_head_buf: [256]u8 = undefined;
var g_ref_buf: [512]u8 = undefined;
var g_hash_buf: [128]u8 = undefined;
var g_ref_path_buf: [256]u8 = undefined;

fn readCommit() []const u8 {
    const head = slurp(".git/HEAD", &g_head_buf) orelse return "unknown";
    const h = std.mem.trim(u8, head, " \r\n");
    if (!std.mem.startsWith(u8, h, "ref: ")) return h;
    const ref = std.mem.trim(u8, h[5..], " \r\n");
    const prefix = ".git/";
    const n = @min(ref.len, g_ref_path_buf.len - prefix.len);
    @memcpy(g_ref_path_buf[0..prefix.len], prefix);
    @memcpy(g_ref_path_buf[prefix.len .. prefix.len + n], ref[0..n]);
    const full = g_ref_path_buf[0 .. prefix.len + n];
    const hash = slurp(full, &g_hash_buf) orelse return "unborn";
    return std.mem.trim(u8, hash, " \r\n");
}

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------

const State = struct {
    r: *gfx.Renderer,
    atlas: *text.Atlas,
    list: *drawlist.DrawList,
    host: *page.Host,
};

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(viewport_w, viewport_h);
    defer r.deinit();

    var atlas = try text.Atlas.init(alloc, r.device, atlas_px);
    defer atlas.deinit(alloc);

    var list = drawlist.DrawList.init(alloc, viewport_w, viewport_h);
    defer list.deinit();

    var host = page.Host.init(alloc, &r, &atlas, &list);
    defer host.deinit();
    host.setViewport(@intCast(viewport_w), @intCast(viewport_h));
    host.bind();

    var st = State{ .r = &r, .atlas = &atlas, .list = &list, .host = &host };

    const commit = readCommit();
    const exe_bytes = selfExeBytes();
    const atlas_mb = @as(f64, @floatFromInt(atlas_px * atlas_px * text.atlas_format_bytes)) / (1024.0 * 1024.0);

    std.debug.print("[bench-res] mode={s} runs={d} 视口 {d}x{d} alloc_perf={} commit={s}\n", .{
        @tagName(builtin.mode), run_count, viewport_w, viewport_h, opts.alloc_perf, commit,
    });
    if (!opts.alloc_perf) {
        std.debug.print("[bench-res] 注意：未开 -Dalloc-perf=true，分配/存活两列为 0\n", .{});
    }

    var results: [fixtures.fixtures.len + 1]PageResult = undefined;
    var n_results: usize = 0;

    var file_buf: [4 * 1024 * 1024]u8 = undefined;
    const external: ?[]const u8 = if (opts.file.len > 0)
        (slurp(opts.file, &file_buf) orelse blk: {
            std.debug.print("[bench-res] 读不到 -Dbench-file={s}，跳过\n", .{opts.file});
            break :blk null;
        })
    else
        null;

    var wi: usize = 0;
    while (wi <= fixtures.fixtures.len) : (wi += 1) {
        var html: []const u8 = undefined;
        var res: PageResult = undefined;

        if (wi < fixtures.fixtures.len) {
            const wl = fixtures.fixtures[wi];
            html = try fixtures.buildPage(wl.target, wl.script);
            res = .{ .name = wl.name, .bytes = html.len };
        } else {
            if (external == null) break;
            html = external.?;
            res = .{ .name = "file", .bytes = html.len };
        }

        var run: usize = 0;
        while (run < run_count) : (run += 1) {
            const s = sampleOnce(&st, html) catch |e| {
                res.err = @errorName(e);
                res.ok = false;
                break;
            };
            res.ok = true;
            res.elements = s.elements;
            if (run == 0) {
                res.cold = s;
            } else {
                res.warm[res.warm_n] = s;
                res.warm_n += 1;
            }
            // 每轮卡一次 GPU，别让上一页的命令堆到下一页
            const buf = r.readback(alloc) catch null;
            if (buf) |b| alloc.free(b);
        }

        res.private_after_close = memInfo().pagefile;
        results[n_results] = res;
        n_results += 1;
    }

    // 连开 10 页不关：低端机最真实的场景（用户就是会开一堆标签）
    var rss_10_mb: f64 = 0;
    var rss_10_delta_mb: f64 = 0;
    {
        const html = try fixtures.buildPage(fixtures.fixtures[0].target, fixtures.fixtures[0].script);
        const p0 = memInfo().pagefile;
        var pages: [10]page.Page = undefined;
        var opened: usize = 0;
        while (opened < 10) : (opened += 1) {
            pages[opened] = page.Page.open(st.host, "bench://p10", html, @intCast(viewport_w), @intCast(viewport_h)) catch break;
        }
        const p1 = memInfo().pagefile;
        rss_10_mb = @as(f64, @floatFromInt(p1)) / (1024.0 * 1024.0);
        rss_10_delta_mb = (@as(f64, @floatFromInt(p1)) - @as(f64, @floatFromInt(p0))) / (1024.0 * 1024.0);
        while (opened > 0) {
            opened -= 1;
            pages[opened].close();
        }
        const buf = r.readback(alloc) catch null;
        if (buf) |b| alloc.free(b);
    }

    // ---- stdout 表 ----
    const css_sz = fun_dbg_sizeof_css_properties();
    const el_sz = fun_dbg_sizeof_element();
    std.debug.print("\nsizeof(css_properties) = {d} B   sizeof(element) = {d} B\n", .{ css_sz, el_sz });
    std.debug.print("\n页面     字节   元素   rss+MB  分配次数  /元素  存活KB  /元素  peakMB  CPU ms  wall ms  样式KB  样式/元素  对象数  objKB  nodes\n", .{});
    var i: usize = 0;
    while (i < n_results) : (i += 1) {
        const res = &results[i];
        if (!res.ok) {
            std.debug.print("{s:<8} {d:>6}  打开失败：{s}\n", .{ res.name, res.bytes, res.err });
            continue;
        }
        const warm = res.warm[0..res.warm_n];
        const allocs = if (warm.len > 0) medianU64(warm, "allocs") else @as(f64, @floatFromInt(res.cold.allocs));
        const live = if (warm.len > 0) medianU64(warm, "live_bytes") else @as(f64, @floatFromInt(res.cold.live_bytes));
        const peak = if (warm.len > 0) medianU64(warm, "peak_live") else @as(f64, @floatFromInt(res.cold.peak_live));
        const cpu = if (warm.len > 0) medianF64(warm, "cpu_ms") else res.cold.cpu_ms;
        const wall = if (warm.len > 0) medianF64(warm, "wall_ms") else res.cold.wall_ms;

        const elems: f64 = if (res.elements == 0) 1 else @floatFromInt(res.elements);
        const objs = res.cold.style_objs;
        std.debug.print("{s:<8} {d:>6} {d:>5} {d:>7.2}  {d:>8.0}  {d:>5.1}  {d:>6.1}  {d:>5.2}  {d:>6.2}  {d:>6.1}  {d:>7.1}  {d:>8.2}  {d:>5.2}  {d:>6}  {d:>5.1}  {d:>5}\n", .{
            res.name,
            res.bytes,
            res.elements,
            @as(f64, @floatFromInt(res.cold.rss_delta)) / (1024.0 * 1024.0),
            allocs,
            allocs / elems,
            live / 1024.0,
            live / 1024.0 / elems,
            peak / (1024.0 * 1024.0),
            cpu,
            wall,
            @as(f64, @floatFromInt(res.cold.style_bytes)) / 1024.0,
            @as(f64, @floatFromInt(res.cold.style_bytes)) / 1024.0 / elems,
            objs,
            @as(f64, @floatFromInt(res.cold.style_bytes)) / 1024.0 / @as(f64, if (objs == 0) 1 else @floatFromInt(objs)),
            res.cold.nodes,
        });
    }

    std.debug.print("\n连开 10 页（s 夹具，不关）：私有 {d:.2} MB，增量 {d:.2} MB\n", .{ rss_10_mb, rss_10_delta_mb });
    std.debug.print("exe {d:.2} MB   atlas {d:.2} MB   验收线：rss≤{d}MB/页 分配≤{d}/元素 存活≤{d}KB/元素 CPU≤{d}ms\n", .{
        @as(f64, @floatFromInt(exe_bytes)) / (1024.0 * 1024.0), atlas_mb,
        limit_rss_mb, limit_alloc_per_elem, limit_live_kb_per_elem, limit_cpu_ms,
    });

    // ---- JSON ----
    var jb = std.Io.Writer.Allocating.init(alloc);
    const jw = &jb.writer;
    try jw.writeAll("{\n");
    try jw.print("  \"schema\": 1,\n", .{});
    try jw.print("  \"zig\": \"{s}\",\n", .{builtin.zig_version_string});
    try jw.print("  \"mode\": \"{s}\",\n", .{@tagName(builtin.mode)});
    try jw.print("  \"commit\": \"{s}\",\n", .{commit});
    try jw.print("  \"alloc_perf\": {s},\n", .{if (opts.alloc_perf) "true" else "false"});
    try jw.print("  \"viewport\": [{d}, {d}],\n", .{ viewport_w, viewport_h });
    try jw.print("  \"runs\": {d},\n", .{run_count});
    try jw.print("  \"exe_bytes\": {d},\n", .{exe_bytes});
    try jw.print("  \"atlas_mb\": {d:.3},\n", .{atlas_mb});
    try jw.print("  \"sizeof_css_properties\": {d},\n", .{fun_dbg_sizeof_css_properties()});
    try jw.print("  \"sizeof_element\": {d},\n", .{fun_dbg_sizeof_element()});
    try jw.print("  \"rss_10pages_mb\": {d:.3},\n", .{rss_10_mb});
    try jw.print("  \"rss_10pages_delta_mb\": {d:.3},\n", .{rss_10_delta_mb});
    try jw.writeAll("  \"limits\": { \"rss_mb\": 30.0, \"alloc_per_elem\": 2.0, \"live_kb_per_elem\": 1.5, \"cpu_ms\": 200.0 },\n");
    try jw.writeAll("  \"pages\": [\n");

    i = 0;
    while (i < n_results) : (i += 1) {
        const res = &results[i];
        try jw.print("    {{ \"name\": \"{s}\", \"bytes\": {d}, \"elements\": {d}, \"ok\": {s}", .{
            res.name, res.bytes, res.elements, if (res.ok) "true" else "false",
        });
        if (!res.ok) {
            try jw.print(", \"error\": \"{s}\" }}", .{res.err});
        } else {
            const warm = res.warm[0..res.warm_n];
            const allocs = if (warm.len > 0) medianU64(warm, "allocs") else @as(f64, @floatFromInt(res.cold.allocs));
            const live = if (warm.len > 0) medianU64(warm, "live_bytes") else @as(f64, @floatFromInt(res.cold.live_bytes));
            const peak = if (warm.len > 0) medianU64(warm, "peak_live") else @as(f64, @floatFromInt(res.cold.peak_live));
            const cpu = if (warm.len > 0) medianF64(warm, "cpu_ms") else res.cold.cpu_ms;
            const wall = if (warm.len > 0) medianF64(warm, "wall_ms") else res.cold.wall_ms;
            const elems: f64 = if (res.elements == 0) 1 else @floatFromInt(res.elements);

            try jw.print(", \"rss_delta_mb\": {d:.3}", .{@as(f64, @floatFromInt(res.cold.rss_delta)) / (1024.0 * 1024.0)});
            try jw.print(", \"private_mb\": {d:.3}", .{@as(f64, @floatFromInt(res.cold.private_bytes)) / (1024.0 * 1024.0)});
            try jw.print(", \"private_after_close_mb\": {d:.3}", .{@as(f64, @floatFromInt(res.private_after_close)) / (1024.0 * 1024.0)});
            try jw.print(", \"allocs\": {d:.0}", .{allocs});
            try jw.print(", \"allocs_per_elem\": {d:.2}", .{allocs / elems});
            try jw.print(", \"live_bytes\": {d:.0}", .{live});
            try jw.print(", \"live_bytes_per_elem\": {d:.0}", .{live / elems});
            try jw.print(", \"peak_live_mb\": {d:.3}", .{peak / (1024.0 * 1024.0)});
            try jw.print(", \"cpu_ms\": {d:.2}", .{cpu});
            try jw.print(", \"wall_ms\": {d:.2}", .{wall});
            try jw.print(", \"nodes\": {d}", .{res.cold.nodes});
            try jw.print(", \"style_objs\": {d}", .{res.cold.style_objs});
            try jw.print(", \"style_bytes\": {d}", .{res.cold.style_bytes});
            try jw.print(", \"style_kb_per_elem\": {d:.2}", .{@as(f64, @floatFromInt(res.cold.style_bytes)) / 1024.0 / elems});
            try jw.print(", \"style_kb_per_obj\": {d:.2}", .{@as(f64, @floatFromInt(res.cold.style_bytes)) / 1024.0 / @as(f64, if (res.cold.style_objs == 0) 1 else @floatFromInt(res.cold.style_objs))});
            // 超线标记：真值进 JSON，判读交给看的人
            try jw.print(", \"over\": {{ \"rss\": {s}, \"alloc\": {s}, \"live\": {s}, \"cpu\": {s} }}", .{
                if (@as(f64, @floatFromInt(res.cold.rss_delta)) / (1024.0 * 1024.0) > limit_rss_mb) "true" else "false",
                if (allocs / elems > limit_alloc_per_elem) "true" else "false",
                if (live / 1024.0 / elems > limit_live_kb_per_elem) "true" else "false",
                if (cpu > limit_cpu_ms) "true" else "false",
            });
            try jw.writeAll(", \"raw_cpu_ms\": [");
            var k: usize = 0;
            while (k < res.warm_n) : (k += 1) {
                if (k > 0) try jw.writeAll(", ");
                try jw.print("{d:.2}", .{res.warm[k].cpu_ms});
            }
            try jw.writeAll("] }");
        }
        if (i + 1 < n_results) try jw.writeAll(",");
        try jw.writeAll("\n");
    }
    try jw.writeAll("  ]\n}\n");

    gfx.writeFile(opts.out, jb.written()) catch |e| {
        std.debug.print("[bench-res] 写 {s} 失败：{s}\n", .{ opts.out, @errorName(e) });
        return e;
    };
    std.debug.print("[bench-res] 已写 {s}（{d} B）\n", .{ opts.out, jb.written().len });
}
