# -*- coding: utf-8 -*-
# T24-V1（只加埋点，不改光栅）：在 appendRun 发字形四边形的地方，把「真盒子」和当前裁剪区求交
# 输出 [paint] ... visible= total= ratio= clip=
import io

T = r"E:\codes\fun\src\gfx\text.zig"
P = r"E:\codes\fun\src\page\page.zig"


def rd(p):
    return io.open(p, "r", encoding="utf-8", newline="").read()


def wr(p, s):
    io.open(p, "w", encoding="utf-8", newline="").write(s)


def cr(t):
    return t.replace("\n", "\r\n")


def sub1(s, old, new):
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:70])
    return s.replace(old, new, 1)


t = rd(T)

t = sub1(t, cr("""/// 这一帧真正进图集（含命中）的非空白字形数
pub var g_glyphs_drawn: usize = 0;
"""), cr("""/// 这一帧真正进图集（含命中）的非空白字形数
pub var g_glyphs_drawn: usize = 0;
/// T24-V1：本次 paint 的字形盒子与裁剪区求交结果
/// p_tot = 真的发出去的字形四边形数；p_vis = 与裁剪区相交；p_clipd = 被裁掉
pub var p_vis: u64 = 0;
pub var p_tot: u64 = 0;
pub var p_clipd: u64 = 0;
pub fn resetPaintVis() void {
    p_vis = 0;
    p_tot = 0;
    p_clipd = 0;
}
"""))

t = sub1(t, cr("""            if (c.g.rect) |r| {
                try list.drawGlyphQuad(
"""), cr("""            if (c.g.rect) |r| {
                // T24-V1：拿「真正要发的那个四边形」跟当前裁剪区求交，不按字符数×行数估
                {
                    const gx = @round(pen + c.g.bearing_x);
                    const gy = @round(baseline - c.g.bearing_y);
                    const box = drawlist.Rect{ .x = gx, .y = gy, .w = c.g.w, .h = c.g.h };
                    const crc = list.clipRect();
                    p_tot += 1;
                    if (crc.isEmpty() or box.intersect(crc).isEmpty()) {
                        p_clipd += 1;
                    } else {
                        p_vis += 1;
                    }
                }
                try list.drawGlyphQuad(
"""))

wr(T, t)

p = rd(P)
p = sub1(p, cr("""            std.debug.print("[paint] doc={d:.2} shapes={d} glyphs={d}\\n", .{
                nsToMs(d_doc),
                self.host.list.shapeCount() - before,
                self.host.stats.glyphs - gl0,
            });
"""), cr("""            std.debug.print("[paint] doc={d:.2} shapes={d} glyphs={d} visible={d} total={d} ratio={d:.1}% clip={d:.1}%\\n", .{
                nsToMs(d_doc),
                self.host.list.shapeCount() - before,
                self.host.stats.glyphs - gl0,
                gfx.text.p_vis,
                gfx.text.p_tot,
                if (gfx.text.p_tot == 0) 0.0 else @as(f64, @floatFromInt(gfx.text.p_vis)) * 100.0 / @as(f64, @floatFromInt(gfx.text.p_tot)),
                if (gfx.text.p_tot == 0) 0.0 else @as(f64, @floatFromInt(gfx.text.p_clipd)) * 100.0 / @as(f64, @floatFromInt(gfx.text.p_tot)),
            });
            gfx.text.resetPaintVis();
"""))

# trace_split 分支也要清账，否则两个分支混在一起
p = sub1(p, cr("""        if (host_mod.trace_split) {
            tracePaintDoc(
"""), cr("""        if (host_mod.trace_split) {
            gfx.text.resetPaintVis();
            tracePaintDoc(
"""))

wr(P, p)
print("OK")
