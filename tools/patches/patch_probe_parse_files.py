# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T24-0：给 probe_parse.zig 的 main 末尾加「文件模式」——按文件量 A(gumbo)/B(createFromString)/C(首排)。

两处插入：
  1) main 里（闭括号之前）：三个 zh_long 切片各跑 reps 次，取中位；
  2) 容器层（genDivs 之前）：libc stdio 的 slurp —— Zig 0.17 顶层 std.fs 没有 cwd()/readFileAlloc。
"""
import io
import sys

PATH = r"E:\codes\fun\test\probe_parse.zig"
with io.open(PATH, "r", encoding="utf-8", newline="") as f:
    src = f.read()

nl = "\r\n" if "\r\n" in src else "\n"

BODY = r'''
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
'''

HELPERS = r'''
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
'''

gi = src.rfind("fn genDivs(b:")
if gi < 0:
    print("FAIL: 找不到 genDivs")
    sys.exit(1)
bi = src.rfind(nl + "}" + nl, 0, gi)
if bi < 0:
    print("FAIL: 找不到 main 闭括号")
    sys.exit(1)

body = BODY.replace("\n", nl)
helpers = HELPERS.replace("\n", nl)
src = src[:bi] + nl + body.rstrip(nl) + src[bi:gi] + helpers.strip(nl) + nl + nl + src[gi:]

with io.open(PATH, "w", encoding="utf-8", newline="") as f:
    f.write(src)
print("ok")
