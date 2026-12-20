//! 性能仪表（bench）：把「一次页面加载」切成六段，跑多轮，落 JSON。
//!
//! 口径定义在 `docs/PERF-口径.md` —— **改定义必须同步改文档**，代码只是执行者。
//! 六段：
//!   canvas = 建画布 + 设视口
//!   parse  = litehtml 建树（gumbo 解析 + DOM 对象）
//!   layout = 首次样式计算 + 布局
//!   script = 建 QuickJS 运行时 + 跑内联 <script>
//!   draw   = Document → DrawList（含 list.reset）
//!   raster = 清屏 + 提交绘制命令（CPU 侧；GPU 完成另用 readback 卡一次，不计入合计）
//!
//! 为什么这么切：这六段正好能对上 Chrome 的 `ParseHTML / RecalcStyleDuration /
//! LayoutDuration / ScriptDuration / Paint`，跨浏览器对比时不用换尺子。
//!
//! 用法：
//!   zig build bench                     # Debug，默认 20 轮
//!   zig build bench -Drelease           # ReleaseFast，对外报数用这个
//!   zig build bench -Dbench-runs=30 -Dbench-file=C:\path\page.html
//! 产物：`zig-out/bench.json`（机器可读）+ stdout 一张表。

const std = @import("std");
const builtin = @import("builtin");
const gfx = @import("gfx");
const page = @import("page");
const opts = @import("bench_opts");

const drawlist = gfx.drawlist;
const text = gfx.text;
const nowNs = gfx.nowNs;

const viewport_w: u32 = opts.width;
const viewport_h: u32 = opts.height;
const max_runs: usize = 64;
const run_count: usize = @min(max_runs, @max(2, opts.runs));

const bg = drawlist.Color{ .r = 0xFF, .g = 0xFF, .b = 0xFF, .a = 255 };

// ---------------------------------------------------------------------------
// 六段与样本
// ---------------------------------------------------------------------------

const phase_count = 6;
const phase_names = [_][]const u8{ "canvas", "parse", "layout", "script", "draw", "raster" };

const Series = struct {
    v: [max_runs]f64 = undefined,
    n: usize = 0,

    fn add(self: *Series, x: f64) void {
        if (self.n < max_runs) {
            self.v[self.n] = x;
            self.n += 1;
        }
    }

    /// 升序拷贝到 buf 并返回有效段（插入排序：样本 ≤64，且不依赖 std.sort 的 API 变动）
    fn sorted(self: *Series, buf: []f64) []f64 {
        @memcpy(buf[0..self.n], self.v[0..self.n]);
        var i: usize = 1;
        while (i < self.n) : (i += 1) {
            const key = buf[i];
            var j = i;
            while (j > 0 and buf[j - 1] > key) : (j -= 1) buf[j] = buf[j - 1];
            buf[j] = key;
        }
        return buf[0..self.n];
    }

    fn quantile(self: *Series, buf: []f64, p: f64) f64 {
        const s = self.sorted(buf);
        if (s.len == 0) return 0;
        var idx: usize = @intFromFloat(@ceil(p * @as(f64, @floatFromInt(s.len))));
        if (idx == 0) idx = 1;
        if (idx > s.len) idx = s.len;
        return s[idx - 1];
    }

    fn minOf(self: *Series, buf: []f64) f64 {
        const s = self.sorted(buf);
        return if (s.len == 0) 0 else s[0];
    }

    fn median(self: *Series, buf: []f64) f64 {
        const s = self.sorted(buf);
        if (s.len == 0) return 0;
        if (s.len % 2 == 1) return s[s.len / 2];
        return (s[s.len / 2 - 1] + s[s.len / 2]) / 2.0;
    }
};

const PageResult = struct {
    name: []const u8,
    bytes: usize,
    height: i32,
    shapes: usize,
    cold: [phase_count]f64 = [_]f64{ 0, 0, 0, 0, 0, 0 },
    warm: [phase_count]Series = [_]Series{ .{}, .{}, .{}, .{}, .{}, .{} },
    load_ok: bool = false,
    err: []const u8 = "",
};

// ---------------------------------------------------------------------------
// 固定负载集：合成页按字节目标撑到 S/M/L（对齐 T7-D 整页重建的 2.8/11.5/41.9 KB），
// 另加一页脚本负载，单独把 QuickJS 那一段打出来。
// ---------------------------------------------------------------------------

const Workload = struct {
    name: []const u8,
    target: usize,
    script: bool,
};

const workloads = [_]Workload{
    .{ .name = "s", .target = 2_800, .script = false },
    .{ .name = "m", .target = 11_500, .script = false },
    .{ .name = "l", .target = 41_900, .script = false },
    .{ .name = "script", .target = 4_200, .script = true },
};

fn buildPage(target: usize, with_script: bool) ![]const u8 {
    var b = std.Io.Writer.Allocating.init(std.heap.page_allocator);
    const w = &b.writer;

    try w.writeAll("<html><head><meta charset=\"utf-8\"><title>fun bench</title>");
    try w.writeAll(
        \\<style>
        \\  body { margin: 0; padding: 16px; font-family: Segoe UI; font-size: 16px; color: #1A1A1A; }
        \\  h1 { font-size: 26px; color: #23395B; margin: 0 0 12px 0; }
        \\  .card { border: 1px solid #C9CED8; background: #F4F6FA; padding: 10px; margin: 8px 0; }
        \\  .k { color: #7A4E00; font-weight: bold; }
        \\  .row { padding: 4px 0; border-bottom: 1px solid #E1E5EC; }
        \\  table { border-collapse: collapse; }
        \\  td { border: 1px solid #C9CED8; padding: 4px 8px; }
        \\</style></head><body>
        \\<h1>fun 性能夹具</h1>
        \\
    );

    var i: usize = 0;
    while (b.written().len < target and i < 20_000) : (i += 1) {
        if (i % 8 == 0) {
            try w.print(
                "<div class=\"card row\"><span class=\"k\">块 {d}</span> 这一块带表格，让布局有分层：</div>" ++
                    "<table><tr><td>列 A</td><td>列 B</td><td>列 C</td></tr><tr><td>{d}</td><td>{d}</td><td>{d}</td></tr></table>\n",
                .{ i, i, i * 3, i * 7 },
            );
        } else {
            try w.print(
                "<div class=\"card row\"><span class=\"k\">行 {d}</span> 一段用于测量的正文，混入 <b>粗体</b> 与 <i>斜体</i>，以及一个 <a href=\"#x{d}\">锚点</a>，模拟真实段落节奏。</div>\n",
                .{ i, i },
            );
        }
    }

    if (with_script) {
        try w.writeAll("<script>var s = 0; for (var i = 0; i < 20000; i++) { s += i; } window.__bench = s;</script>\n");
    }
    try w.writeAll("</body></html>\n");
    return b.written();
}

// ---------------------------------------------------------------------------
// libc 文件读取：Zig 0.17 顶层 std.fs 已没有 cwd()/readFileAlloc（见 probe_t7e_react.zig）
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

/// 记录快照对应的提交：`.git/HEAD` → `ref: refs/heads/main` → `.git/refs/heads/main`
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
// 单轮：开门 → 画 → 提交，六段各记一次
// ---------------------------------------------------------------------------

const State = struct {
    r: *gfx.Renderer,
    atlas: *text.Atlas,
    list: *drawlist.DrawList,
    host: *page.Host,
};

fn runOnce(st: *State, html: []const u8, out: *[phase_count]f64, shapes_out: *usize, height_out: *i32) !void {
    var ph: page.Page.PhaseNs = .{};
    var p = try page.Page.openTimed(st.host, "bench://page", html, @intCast(viewport_w), @intCast(viewport_h), &ph);
    defer p.close();

    // draw 段的口径是「视口内一次绘制」：litehtml 自己按文档视口高度裁剪，
    // 滚出屏幕的内容不产指令（实测三种页面 size 的指令数都锁在 ~93），
    // 所以这里就按视口给 clip，别假装在量整页。
    st.list.reset(bg);
    const t_draw = nowNs();
    const shapes = p.draw(.{ .x = 0, .y = 0, .w = @intCast(viewport_w), .h = @intCast(viewport_h) });
    const draw_ns = nowNs() - t_draw;

    const t_raster = nowNs();
    st.r.clear(bg);
    st.r.submitList(st.list);
    const raster_ns = nowNs() - t_raster;

    const to_ms = struct {
        fn f(ns: i64) f64 {
            return @as(f64, @floatFromInt(ns)) / 1e6;
        }
    }.f;

    out[0] = to_ms(ph.canvas);
    out[1] = to_ms(ph.parse);
    out[2] = to_ms(ph.layout);
    out[3] = to_ms(ph.script);
    out[4] = to_ms(draw_ns);
    out[5] = to_ms(raster_ns);
    shapes_out.* = shapes;
    height_out.* = p.height;
}

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var r = try gfx.Renderer.init(viewport_w, viewport_h);
    defer r.deinit();

    var atlas = try text.Atlas.init(alloc, r.device, 1024);
    defer atlas.deinit(alloc);

    var list = drawlist.DrawList.init(alloc, viewport_w, viewport_h);
    defer list.deinit();

    var host = page.Host.init(alloc, &r, &atlas, &list);
    defer host.deinit();
    host.setViewport(@intCast(viewport_w), @intCast(viewport_h));
    host.bind();

    var st = State{ .r = &r, .atlas = &atlas, .list = &list, .host = &host };

    const commit = readCommit();
    std.debug.print("[bench] mode={s} runs={d} 视口 {d}x{d} driver={d} commit={s}\n", .{
        @tagName(builtin.mode), run_count, viewport_w, viewport_h, r.driver_type, commit,
    });

    var results: [workloads.len + 1]PageResult = undefined;
    var n_results: usize = 0;

    var file_buf: [4 * 1024 * 1024]u8 = undefined;
    const external: ?[]const u8 = if (opts.file.len > 0)
        (slurp(opts.file, &file_buf) orelse blk: {
            std.debug.print("[bench] 读不到 -Dbench-file={s}，跳过\n", .{opts.file});
            break :blk null;
        })
    else
        null;

    const t_all = nowNs();

    var wi: usize = 0;
    while (wi <= workloads.len) : (wi += 1) {
        var res: PageResult = undefined;
        var html: []const u8 = undefined;

        if (wi < workloads.len) {
            const wl = workloads[wi];
            html = try buildPage(wl.target, wl.script);
            res = .{ .name = wl.name, .bytes = html.len, .height = 0, .shapes = 0 };
        } else {
            if (external == null) break;
            html = external.?;
            res = .{ .name = "file", .bytes = html.len, .height = 0, .shapes = 0 };
        }

        var run: usize = 0;
        while (run < run_count) : (run += 1) {
            var ms: [phase_count]f64 = undefined;
            var shapes: usize = 0;
            var ph: i32 = 0;
            runOnce(&st, html, &ms, &shapes, &ph) catch |e| {
                res.err = @errorName(e);
                res.load_ok = false;
                break;
            };
            res.load_ok = true;
            res.height = ph;
            res.shapes = shapes;
            if (run == 0) {
                res.cold = ms;
            } else {
                var k: usize = 0;
                while (k < phase_count) : (k += 1) res.warm[k].add(ms[k]);
            }
        }

        // 每页跑完卡一次 GPU，别让上一个页面的命令堆到下一个页面里
        const buf = r.readback(alloc) catch null;
        if (buf) |b| alloc.free(b);

        results[n_results] = res;
        n_results += 1;
    }

    const total_ms = @as(f64, @floatFromInt(nowNs() - t_all)) / 1e6;

    // ---- stdout 表 ----
    std.debug.print("\n页面     字节    高     指令    canvas  parse   layout  script  draw    raster  合计(中位)\n", .{});
    var i: usize = 0;
    var tmp: [max_runs]f64 = undefined;
    while (i < n_results) : (i += 1) {
        const res = &results[i];
        if (!res.load_ok) {
            std.debug.print("{s:<8} {d:>6}  打开失败：{s}\n", .{ res.name, res.bytes, res.err });
            continue;
        }
        var med: [phase_count]f64 = undefined;
        var sum: f64 = 0;
        var k: usize = 0;
        while (k < phase_count) : (k += 1) {
            med[k] = res.warm[k].median(&tmp);
            sum += med[k];
        }
        std.debug.print("{s:<8} {d:>6} {d:>5} {d:>6}  {d:>6.3}  {d:>6.3}  {d:>6.3}  {d:>6.3}  {d:>6.3}  {d:>6.3}  {d:>7.3}\n", .{
            res.name,      res.bytes, res.height, res.shapes,
            med[0],        med[1],    med[2],     med[3],
            med[4],        med[5],    sum,
        });
    }
    std.debug.print("\n冷启动（第 1 轮，未进上表）与热态分档都在 JSON 里；总耗时 {d:.2} s\n", .{total_ms / 1000.0});

    // ---- JSON ----
    var jb = std.Io.Writer.Allocating.init(alloc);
    const jw = &jb.writer;
    try jw.writeAll("{\n");
    try jw.print("  \"schema\": 1,\n", .{});
    try jw.print("  \"zig\": \"{s}\",\n", .{builtin.zig_version_string});
    try jw.print("  \"mode\": \"{s}\",\n", .{@tagName(builtin.mode)});
    try jw.print("  \"commit\": \"{s}\",\n", .{commit});
    try jw.print("  \"driver_type\": {d},\n", .{r.driver_type});
    try jw.print("  \"viewport\": [{d}, {d}],\n", .{ viewport_w, viewport_h });
    try jw.print("  \"runs\": {d},\n", .{run_count});
    try jw.print("  \"wall_ms\": {d:.1},\n", .{total_ms});
    try jw.writeAll("  \"phases\": [\"canvas\", \"parse\", \"layout\", \"script\", \"draw\", \"raster\"],\n");
    try jw.writeAll("  \"pages\": [\n");

    i = 0;
    while (i < n_results) : (i += 1) {
        const res = &results[i];
        try jw.print("    {{ \"name\": \"{s}\", \"bytes\": {d}, \"height\": {d}, \"shapes\": {d}, \"ok\": {s}", .{
            res.name, res.bytes, res.height, res.shapes, if (res.load_ok) "true" else "false",
        });
        if (!res.load_ok) {
            try jw.print(", \"error\": \"{s}\" }}", .{res.err});
        } else {
            try jw.writeAll(", \"cold_ms\": [");
            var k: usize = 0;
            while (k < phase_count) : (k += 1) {
                if (k > 0) try jw.writeAll(", ");
                try jw.print("{d:.3}", .{res.cold[k]});
            }
            try jw.writeAll("], \"raw_ms\": [");
            var rk: usize = 0;
            while (rk < phase_count) : (rk += 1) {
                if (rk > 0) try jw.writeAll(", ");
                try jw.writeAll("[");
                var ri: usize = 0;
                while (ri < res.warm[rk].n) : (ri += 1) {
                    if (ri > 0) try jw.writeAll(", ");
                    try jw.print("{d:.3}", .{res.warm[rk].v[ri]});
                }
                try jw.writeAll("]");
            }
            try jw.writeAll("], \"warm_ms\": {");
            k = 0;
            while (k < phase_count) : (k += 1) {
                if (k > 0) try jw.writeAll(", ");
                const med = res.warm[k].median(&tmp);
                const mn = res.warm[k].minOf(&tmp);
                const p95 = res.warm[k].quantile(&tmp, 0.95);
                // 仪表自证：顺序不成立就是统计写错了，直接炸，不许静默出数。
                std.debug.assert(mn <= med + 1e-9 and med <= p95 + 1e-9);
                try jw.print("\"{s}\": {{ \"min\": {d:.3}, \"median\": {d:.3}, \"p95\": {d:.3} }}", .{
                    phase_names[k], mn, med, p95,
                });
            }
            try jw.writeAll("} }");
        }
        if (i + 1 < n_results) try jw.writeAll(",");
        try jw.writeAll("\n");
    }
    try jw.writeAll("  ]\n}\n");

    gfx.writeFile(opts.out, jb.written()) catch |e| {
        std.debug.print("[bench] 写 {s} 失败：{s}\n", .{ opts.out, @errorName(e) });
        return e;
    };
    std.debug.print("[bench] 已写 {s}（{d} B）\n", .{ opts.out, jb.written().len });
}
