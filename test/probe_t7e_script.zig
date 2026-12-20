// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// T7-E 探针：页面脚本宿主（Script）+ 初始树镜像（C16）
//
// 验收：
//   1. 内联 `<script>` 能被扫出来执行（带 `src=` 的跳过，不计数不报错）；
//   2. **初始树镜像**：litehtml 解析出来的 `<div id="pre" class="box">` 在 JS 侧
//      `getElementById` 拿得到、`className`/`textContent` 对得上——这是挂载 React/Vue 的前提；
//   3. 脚本通过镜像节点的真指针改 `textContent`，改动要真的进 litehtml 树并重新出字；
//   4. 脚本 createElement 的节点照旧能挂上、能画；
//   5. 微任务被抽干（Promise.then 里的 setAttribute 落地）；
//   6. 抛异常的脚本被吞掉且错因可读；
//   7. `setScroll` 注入后 `getBoundingClientRect().y` 平移，文档坐标不动。
//
// 输出全 ASCII。

const std = @import("std");
const zf = @import("fun_canvas");
const script_mod = @import("script");

var g_txt_n: usize = 0;
var g_txt: [64][64]u8 = undefined;
var g_txt_len: [64]usize = undefined;

fn cbCreateFont(user: ?*anyopaque, desc: [*c]const zf.fun_font_desc, out: [*c]zf.fun_font_metrics) callconv(.c) usize {
    _ = user;
    var size: f32 = 16;
    if (desc != null and desc.*.size > 0) size = desc.*.size;
    out.* = .{
        .font_size = size,
        .height = size * 1.2,
        .ascent = size * 0.88,
        .descent = size * 0.32,
        .x_height = size * 0.5,
        .ch_width = size * 0.5,
        .line_height = size * 1.2,
        .sub_shift = size * 0.25,
        .super_shift = -size * 0.25,
        .draw_spaces = 1,
    };
    return @as(usize, @intFromFloat(size * 16));
}

fn cbDeleteFont(user: ?*anyopaque, font: usize) callconv(.c) void {
    _ = user;
    _ = font;
}

fn cbTextWidth(user: ?*anyopaque, text: [*c]const u8, font: usize) callconv(.c) f32 {
    _ = user;
    _ = font;
    if (text == null) return 0;
    const s = std.mem.span(text);
    var n: f32 = 0;
    for (s) |b| {
        if ((b & 0xC0) != 0x80) n += 1;
    }
    return n * 8;
}

fn cbDrawText(user: ?*anyopaque, text: [*c]const u8, font: usize, color: zf.fun_color, pos: zf.fun_rect, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = font;
    _ = color;
    _ = pos;
    _ = clip;
    if (g_txt_n >= g_txt.len) return;
    g_txt_len[g_txt_n] = 0;
    if (text != null) {
        const s = std.mem.span(text);
        const n = @min(s.len, g_txt[g_txt_n].len);
        @memcpy(g_txt[g_txt_n][0..n], s[0..n]);
        g_txt_len[g_txt_n] = n;
    }
    g_txt_n += 1;
}

fn cbSolidFill(user: ?*anyopaque, layer: [*c]const zf.fun_bg_layer, color: zf.fun_color, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = layer;
    _ = color;
    _ = clip;
}

fn cbBorders(user: ?*anyopaque, borders: [*c]const zf.fun_borders, pos: zf.fun_rect, is_root: i32, clip: [*c]const zf.fun_clip) callconv(.c) void {
    _ = user;
    _ = borders;
    _ = pos;
    _ = is_root;
    _ = clip;
}

fn cbViewport(user: ?*anyopaque, out_w: [*c]i32, out_h: [*c]i32) callconv(.c) void {
    _ = user;
    out_w.* = 800;
    out_h.* = 600;
}

fn cbDefaultFontSize(user: ?*anyopaque) callconv(.c) f32 {
    _ = user;
    return 16;
}

fn cbDefaultFontName(user: ?*anyopaque) callconv(.c) [*c]const u8 {
    _ = user;
    return "Segoe UI";
}

fn sawText(needle: []const u8) bool {
    var i: usize = 0;
    while (i < g_txt_n) : (i += 1) {
        if (std.mem.indexOf(u8, g_txt[i][0..g_txt_len[i]], needle) != null) return true;
    }
    return false;
}

fn dumpTexts() void {
    var i: usize = 0;
    while (i < g_txt_n) : (i += 1) {
        std.debug.print("  text[{d}] = \"{s}\"\n", .{ i, g_txt[i][0..g_txt_len[i]] });
    }
}

fn leadInt(s: []const u8) i32 {
    const cut = std.mem.indexOfScalar(u8, s, ',') orelse s.len;
    return std.fmt.parseInt(i32, std.mem.trim(u8, s[0..cut], " "), 10) catch -999;
}

pub fn main() !void {
    var host = std.mem.zeroes(zf.fun_host);
    host.create_font = &cbCreateFont;
    host.delete_font = &cbDeleteFont;
    host.text_width = &cbTextWidth;
    host.draw_text = &cbDrawText;
    host.draw_solid_fill = &cbSolidFill;
    host.draw_borders = &cbBorders;
    host.get_viewport = &cbViewport;
    host.get_default_font_size = &cbDefaultFontSize;
    host.get_default_font_name = &cbDefaultFontName;

    const canvas = zf.fun_canvas_create(&host);
    if (canvas == null) return error.NoCanvas;
    defer zf.fun_canvas_destroy(canvas);
    zf.fun_canvas_set_viewport(canvas, 800, 600);

    const html =
        \\<html><head><title>t7e-script</title></head><body>
        \\<div id="pre" class="box">pre</div>
        \\<script>
        \\  var pre = document.getElementById('pre');
        \\  if (pre) { pre.textContent = 'hooked'; }
        \\  var d = document.createElement('div');
        \\  d.setAttribute('id', 'made');
        \\  d.style.height = '40px';
        \\  d.style.width = '200px';
        \\  d.textContent = 'new';
        \\  document.body.appendChild(d);
        \\  Promise.resolve().then(function(){ d.setAttribute('data-x', '1'); });
        \\</script>
        \\<script src="skip-me.js"></script>
        \\</body></html>
    ;
    const doc = zf.fun_doc_create(canvas, html.ptr, @intCast(html.len)) orelse return error.NoDoc;
    defer zf.fun_doc_destroy(doc);

    var sc = script_mod.Script.init(doc);
    defer sc.deinit();
    if (!sc.ok) {
        std.debug.print("T7-E script: FAIL (bridge install failed: {s})\n", .{sc.lastError()});
        std.process.exit(1);
    }

    var buf: [512]u8 = undefined;

    // 1. 脚本执行
    const ran = sc.runInline(html);
    std.debug.print("inline scripts run = {d} (want 1, src= skipped)\n", .{ran});
    if (ran != 1) {
        std.debug.print("err = '{s}'\n", .{sc.lastError()});
        std.debug.print("T7-E script: FAIL (inline count)\n", .{});
        std.process.exit(1);
    }

    // 2. 初始树镜像：JS 侧必须看得见 litehtml 已经解析出来的 #pre
    const pre_native: usize = zf.fun_node_find(doc, zf.fun_doc_root(doc), "div", 0);
    const pre_js = sc.evalStr("(function(){ var p = document.getElementById('pre'); return p ? (p.className + '|' + p.textContent + '|' + p.__p) : '#none'; })()", &buf);
    std.debug.print("initial #pre: litehtml={d} js='{s}'\n", .{ pre_native, pre_js });
    if (pre_native == 0) {
        std.debug.print("T7-E script: FAIL (litehtml did not parse the initial div)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, pre_js, "#none") != null) {
        std.debug.print("T7-E script: FAIL (initial tree not mirrored into JS)\n", .{});
        std.process.exit(1);
    }
    if (std.mem.indexOf(u8, pre_js, "box|hooked|") == null) {
        std.debug.print("T7-E script: FAIL (mirrored node className/textContent wrong)\n", .{});
        std.process.exit(1);
    }

    // 3. 镜像节点上的改动必须进 litehtml 树并重新出字（'hooked' + 'new'）
    _ = zf.fun_doc_render(doc, 800);
    zf.fun_doc_draw(doc, 0, 0, null);
    std.debug.print("draw_text = {d}\n", .{g_txt_n});
    dumpTexts();
    if (!sawText("hooked")) {
        std.debug.print("T7-E script: FAIL (mirrored node text change not laid out)\n", .{});
        std.process.exit(1);
    }
    if (!sawText("new")) {
        std.debug.print("T7-E script: FAIL (created node text not laid out)\n", .{});
        std.process.exit(1);
    }

    // 4. 微任务抽干
    const attr = sc.evalStr("document.getElementById('made').getAttribute('data-x')", &buf);
    std.debug.print("microtask attr = '{s}'\n", .{attr});
    if (!std.mem.eql(u8, attr, "1")) {
        std.debug.print("T7-E script: FAIL (microtask job was not drained)\n", .{});
        std.process.exit(1);
    }

    // 5. 异常被吞、错因可读
    const bad_ok = sc.eval("var = ;");
    const err = sc.lastError();
    std.debug.print("syntax error -> ok={} err='{s}'\n", .{ bad_ok, err });
    if (bad_ok or err.len == 0) {
        std.debug.print("T7-E script: FAIL (syntax error handling)\n", .{});
        std.process.exit(1);
    }

    // 6. 滚动量注入 -> rect.y 平移 40
    const before = sc.evalStr("(function(){ var r = document.getElementById('made').getBoundingClientRect(); return r.y + ',' + r.height; })()", &buf);
    var before_copy: [64]u8 = undefined;
    const bl = @min(before.len, before_copy.len);
    @memcpy(before_copy[0..bl], before[0..bl]);
    std.debug.print("rect before scroll = {s}\n", .{before_copy[0..bl]});

    sc.setScroll(0, 40);
    const after = sc.evalStr("(function(){ var r = document.getElementById('made').getBoundingClientRect(); return r.y + ',' + r.height + ',' + scrollY; })()", &buf);
    std.debug.print("rect after scroll  = {s}\n", .{after});
    sc.setScroll(0, 0);

    const before_y = leadInt(before_copy[0..bl]);
    const after_y = leadInt(after);
    const dy = before_y - after_y;
    std.debug.print("dy = {d} (want 40), scrollY seen = {s}\n", .{ dy, after });
    if (dy != 40 or std.mem.indexOf(u8, after, ",40") == null) {
        std.debug.print("T7-E script: FAIL (rect did not follow scroll)\n", .{});
        std.process.exit(1);
    }

    // 7. 树的规模对账：JS 侧 body 的子节点数要等于 litehtml 侧（含文本段）
    const kids = sc.evalInt("document.body.children.length");
    const native_kids: i32 = zf.fun_node_child_count(doc, zf.fun_node_find(doc, zf.fun_doc_root(doc), "body", 0));
    std.debug.print("body kids: js={d} litehtml={d}\n", .{ kids, native_kids });
    if (kids != native_kids) {
        std.debug.print("T7-E script: FAIL (mirrored child count mismatch)\n", .{});
        std.process.exit(1);
    }

    std.debug.print("T7-E script probe: PASS\n", .{});
}
