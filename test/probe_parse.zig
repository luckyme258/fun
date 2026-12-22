// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 解析阶段对照实验（诊断，不是门禁）。
//!
//! 回答：`l` 夹具 42 KB 的 `parse` 要 ~110 ms，钱花在哪？
//!   A = 纯 gumbo 解析（词法 + 建 Gumbo 树）
//!   B = `fun_doc_create`（litehtml `createFromString` = A + 建 litehtml 元素树 + 容器回调）
//!   B − A = litehtml 那一层
//!
//! 另外用 0/1/10/100/1000 个 div 的阶梯页拟合一条直线：
//!   截距 = 每份文档的固定成本，斜率 = 每个元素的成本。
//!
//! 跑法：`zig build parse-split -Dfast`

const std = @import("std");
const builtin = @import("builtin");
const gfx = @import("gfx");
const page = @import("page");
const fixtures = @import("fixtures");

const nowNs = gfx.nowNs;
const drawlist = gfx.drawlist;
const text = gfx.text;

const reps: usize = 7;

extern fn fun_probe_gumbo(html: [*:0]const u8) ?*anyopaque;
extern fn fun_probe_gumbo_free(out: ?*anyopaque) void;
extern fn fun_probe_gumbo_elements(out: ?*anyopaque) c_int;
extern fn fun_dbg_reset_calls() void;
extern fn fun_dbg_print_calls() void;
extern fn fun_dbg_perf_start() void;
extern fn fun_dbg_perf_print() void;

fn ms(ns: i64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

fn median(v: []f64) f64 {
    std.mem.sort(f64, v, {}, comptime std.sort.asc(f64));
    if (v.len % 2 == 1) return v[v.len / 2];
    return (v[v.len / 2 - 1] + v[v.len / 2]) / 2.0;
}

const Case = struct { name: []const u8, html: []const u8 };

const Rows = struct {
    name: []const u8,
    bytes: usize,
    elements: c_int,
    a: f64,
    b: f64,
    b_per_elem: f64,
};

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(960, 600);
    defer r.deinit();
    var atlas = try text.Atlas.init(alloc, r.device, 1024);
    defer atlas.deinit(alloc);
    var list = drawlist.DrawList.init(alloc, 960, 600);
    defer list.deinit();
    var host = page.Host.init(alloc, &r, &atlas, &list);
    defer host.deinit();
    host.setViewport(960, 600);
    host.bind();

    // 阶梯页：只为拟合「固定成本 + 每元素成本」
    const ladder = [_]Case{
        .{ .name = "empty", .html = "<html><body></body></html>" },
        .{ .name = "d1", .html = "<html><body><div>x</div></body></html>" },
        .{ .name = "d10", .html = "" },
        .{ .name = "d100", .html = "" },
        .{ .name = "d1000", .html = "" },
    };
    var d10: std.Io.Writer.Allocating = .init(alloc);
    var d100: std.Io.Writer.Allocating = .init(alloc);
    var d1000: std.Io.Writer.Allocating = .init(alloc);
    const ladder_live = [_]Case{
        ladder[0],
        ladder[1],
        .{ .name = "d10", .html = try genDivs(&d10, 10) },
        .{ .name = "d100", .html = try genDivs(&d100, 100) },
        .{ .name = "d1000", .html = try genDivs(&d1000, 1000) },
    };

    std.debug.print("[parse] mode={s} reps={d}  A=gumbo  B=createFromString\n\n", .{
        @tagName(builtin.mode), reps,
    });
    std.debug.print("用例    字节   元素   A gumbo   B 建树    B-A     B/元素\n", .{});

    var rows: [16]Rows = undefined;
    var nrows: usize = 0;

    for (ladder_live) |c| {
        rows[nrows] = try runCase(&host, alloc, c);
        nrows += 1;
    }
    std.debug.print("-- 合成夹具 --\n", .{});
    for (fixtures.fixtures) |fx| {
        const html = try fixtures.buildPage(fx.target, fx.script);
        rows[nrows] = try runCase(&host, alloc, .{ .name = fx.name, .html = html });
        nrows += 1;
    }

    for (rows[0..nrows]) |x| {
        std.debug.print("{s:<7} {d:>6} {d:>5}  {d:>7.3}  {d:>7.3}  {d:>7.3}  {d:>6.1}us\n", .{
            x.name, x.bytes, x.elements, x.a, x.b, x.b - x.a, x.b_per_elem,
        });
    }

    // 只拿阶梯页（元素数 0/1/11/111/1111 附近）拟合直线
    var ladder_rows: [5]Rows = undefined;
    for (0..5) |i| ladder_rows[i] = rows[i];
    const fit = fitLine(&ladder_rows);
    std.debug.print("\n阶梯拟合：固定成本 ≈ {d:.2} ms/文档 + {d:.2} us/元素\n", .{ fit.intercept, fit.slope * 1000.0 });

    std.debug.print("\n[litehtml 自带埋点，单独建一份 l 夹具]（只在 -Dlh-perf=true 时有数）\n", .{});
    {
        const html = try fixtures.buildPage(41_900, false);
        const canvas = page.zf.fun_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
        fun_dbg_perf_start();
        const doc = page.zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;
        fun_dbg_perf_print();
        page.zf.fun_doc_destroy(doc);
        page.zf.fun_canvas_destroy(canvas);
    }

    std.debug.print("\n[容器回调计数，最后一次 createFromString]\n", .{});
    fun_dbg_reset_calls();
    {
        const html = try fixtures.buildPage(41_900, false);
        const canvas = page.zf.fun_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
        const doc = page.zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.DocCreateFailed;
        fun_dbg_print_calls();
        page.zf.fun_doc_destroy(doc);
        page.zf.fun_canvas_destroy(canvas);
    }

    // ---- T24-0：文件模式（1/4 / 1/2 / 全长），量「随字节增长是线性还是平方」 ----
    std.debug.print("\n-- 文件伸缩（A=gumbo / B=createFromString / C=首排）--\n", .{});
    std.debug.print("文件           字节   A gumbo   B 建树    B-A   C 首排   三项和\n", .{});
    const files = [_][]const u8{
        "C:\\Windows\\TEMP\\t24_zh_q.html",
        "C:\\Windows\\TEMP\\t24_zh_h.html",
        "C:\\Windows\\TEMP\\t24_zh_f.html",
    };
    const rbuf = try alloc.alloc(u8, 1 << 20);
    defer alloc.free(rbuf);
    for (files) |path| {
        const data = slurp(path, rbuf) catch {
            std.debug.print("{s}: 读不到，跳过\n", .{path});
            continue;
        };
        const z = try alloc.allocSentinel(u8, data.len, 0);
        defer alloc.free(z);
        @memcpy(z[0..data.len], data);
        var ia: [reps]f64 = undefined;
        var ib: [reps]f64 = undefined;
        var ic: [reps]f64 = undefined;
        for (0..reps) |i| {
            var t = nowNs();
            const gout = fun_probe_gumbo(z.ptr);
            ia[i] = ms(nowNs() - t);
            fun_probe_gumbo_free(gout);

            t = nowNs();
            const canvas = page.zf.fun_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
            const doc = page.zf.fun_doc_create(canvas, z.ptr, @intCast(data.len)) orelse return error.DocCreateFailed;
            ib[i] = ms(nowNs() - t);

            t = nowNs();
            _ = page.zf.fun_doc_render(doc, 960);
            ic[i] = ms(nowNs() - t);
            page.zf.fun_doc_destroy(doc);
            page.zf.fun_canvas_destroy(canvas);
        }
        const ma = median(&ia);
        const mb = median(&ib);
        const mc = median(&ic);
        std.debug.print("{s:<12} {d:>6}  {d:>7.2}  {d:>7.2}  {d:>6.2}  {d:>6.2}  {d:>6.2}\n", .{
            std.fs.path.basename(path), data.len, ma, mb, mb - ma, mc, ma + mb + mc,
        });
    }
}

// ---- T24-0：文件读入（Zig 0.17 顶层 std.fs 没有 cwd()/readFileAlloc，探针直接用 libc stdio）----
extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, f: ?*anyopaque) usize;
extern fn fseek(f: ?*anyopaque, off: c_long, whence: c_int) c_int;
extern fn ftell(f: ?*anyopaque) c_long;
extern fn fclose(f: ?*anyopaque) c_int;

var g_slurp_path: [512]u8 = undefined;

fn slurp(path: []const u8, out: []u8) ![]u8 {
    const n = @min(path.len, g_slurp_path.len - 1);
    @memcpy(g_slurp_path[0..n], path[0..n]);
    g_slurp_path[n] = 0;
    const f = fopen(@ptrCast(&g_slurp_path[0]), "rb") orelse return error.OpenFailed;
    defer _ = fclose(f);
    if (fseek(f, 0, 2) != 0) return error.SeekFailed;
    const size = ftell(f);
    if (size < 0) return error.TellFailed;
    const usize_size: usize = @intCast(size);
    if (usize_size > out.len) return error.TooBig;
    if (fseek(f, 0, 0) != 0) return error.SeekFailed;
    const got = fread(out.ptr, 1, usize_size, f);
    if (got != usize_size) return error.ReadFailed;
    return out[0..usize_size];
}

fn genDivs(b: *std.Io.Writer.Allocating, n: usize) ![]const u8 {
    const w = &b.writer;
    try w.writeAll("<html><body>");
    var i: usize = 0;
    while (i < n) : (i += 1) try w.print("<div>row {d}</div>", .{i});
    try w.writeAll("</body></html>");
    return b.written();
}

fn runCase(host: *page.Host, alloc: std.mem.Allocator, c: Case) !Rows {
    const z = try alloc.alloc(u8, c.html.len + 1);
    defer alloc.free(z);
    @memcpy(z[0..c.html.len], c.html);
    z[c.html.len] = 0;

    var a_samples: [reps]f64 = undefined;
    var elements: c_int = 0;
    for (0..reps) |i| {
        const t = nowNs();
        const out = fun_probe_gumbo(@ptrCast(z.ptr));
        a_samples[i] = ms(nowNs() - t);
        if (i == 0 and out != null) elements = fun_probe_gumbo_elements(out);
        fun_probe_gumbo_free(out);
    }

    var b_samples: [reps]f64 = undefined;
    for (0..reps) |i| {
        const t = nowNs();
        const canvas = page.zf.fun_canvas_create(host.abi()) orelse return error.CanvasCreateFailed;
        const doc = page.zf.fun_doc_create(canvas, c.html.ptr, @intCast(c.html.len)) orelse return error.DocCreateFailed;
        b_samples[i] = ms(nowNs() - t);
        page.zf.fun_doc_destroy(doc);
        page.zf.fun_canvas_destroy(canvas);
    }

    const b = median(&b_samples);
    return .{
        .name = c.name,
        .bytes = c.html.len,
        .elements = elements,
        .a = median(&a_samples),
        .b = b,
        .b_per_elem = if (elements > 0) b * 1000.0 / @as(f64, @floatFromInt(elements)) else 0,
    };
}

const Fit = struct { intercept: f64, slope: f64 };

fn fitLine(rows: []const Rows) Fit {
    var n: f64 = 0;
    var sx: f64 = 0;
    var sy: f64 = 0;
    var sxx: f64 = 0;
    var sxy: f64 = 0;
    for (rows) |r| {
        const x: f64 = @floatFromInt(r.elements);
        const y = r.b;
        n += 1;
        sx += x;
        sy += y;
        sxx += x * x;
        sxy += x * y;
    }
    const den = n * sxx - sx * sx;
    if (@abs(den) < 1e-12) return .{ .intercept = 0, .slope = 0 };
    return .{
        .slope = (n * sxy - sx * sy) / den,
        .intercept = (sy - ((n * sxy - sx * sy) / den) * sx) / n,
    };
}
