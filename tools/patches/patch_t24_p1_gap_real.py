# -*- coding: utf-8 -*-
# T24-P1-2：把 gap 变成真测出来的，不是按构造的
# 做法：外层窗口搬进 text.measure() 自己（m_ns_all + m_calls），
#       分段（decode/hit/miss/prewarm）全是它的子项，other 是同一窗口内的残差；
#       host 那份总时同时打出来做交叉核对：两者之差 = 不经 cbTextWidth 的 measure。
import io

T = r"E:\codes\fun\src\gfx\text.zig"
H = r"E:\codes\fun\src\page\host.zig"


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

t = sub1(t, cr("""pub var m_ns_prewarm: u64 = 0;
"""), cr("""pub var m_ns_prewarm: u64 = 0;
/// measure() 自己的外层窗口（所有分段都是它的子项），以及调用次数
pub var m_ns_all: u64 = 0;
pub var m_calls: u64 = 0;
"""))

t = sub1(t, cr("""    pub fn measure(self: *TextSystem, text: []const u8) !f32 {
"""), cr("""    pub fn measure(self: *TextSystem, text: []const u8) !f32 {
        // T24-P1-2：外层窗口就在这里，decode/hit/miss/prewarm 都是它的子项
        const _st_all = statsOn();
        const _m0 = if (_st_all) qpcNs() else 0;
        defer if (_st_all) {
            m_calls += 1;
            m_ns_all += qpcNs() - _m0;
        };
"""))

old = cr("""pub fn printMeasureSplit(total_ns: u64) void {
    // extent 是 adv_miss 的子项（父 >= 子），sum 只加父，所以 sum == total 必须成立
    const known = m_ns_decode + m_ns_hit + m_ns_miss;
    const other: u64 = if (total_ns > known) total_ns - known else 0;
    const sum = known + other;
""")
new = cr("""pub fn printMeasureSplit(host_ns: u64, host_calls: u64) void {
    // T24-P1-2：窗口 = measure() 自己。known/prewarm 是它的子项，other 是同一窗口内的残差。
    // host 那份（cbTextWidth 外层）单独打出来对账：host < all 说明有 measure 不经宿主回调。
    const known = m_ns_decode + m_ns_hit + m_ns_miss;
    const seg = known + m_ns_prewarm;
    const other: u64 = if (m_ns_all > seg) m_ns_all - seg else 0;
    const sum = seg + other;
""")
t = sub1(t, old, new)

old2 = cr("""    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} other={d} sum={d} total={d} gap={d:.2}% prewarm={d} known={d}\\n", .{
        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, other, sum, total_ns,
""")
new2 = cr("""    std.debug.print("[m] decode={d} adv_hit={d} adv_miss={d} of_which_extent={d} prewarm={d} other={d} known={d} sum={d} all={d} host={d} gap={d:.2}% calls={d}/{d}\\n", .{
        m_ns_decode, m_ns_hit, m_ns_miss, m_ns_extent, m_ns_prewarm, other, known, sum, m_ns_all, host_ns,
""")
t = sub1(t, old2, new2)

old3 = cr("""        if (total_ns == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(total_ns))) * 100.0 / @as(f64, @floatFromInt(total_ns)),
        m_ns_prewarm, known,
    });
""")
new3 = cr("""        if (m_ns_all == 0) 0.0 else (@as(f64, @floatFromInt(sum)) - @as(f64, @floatFromInt(m_ns_all))) * 100.0 / @as(f64, @floatFromInt(m_ns_all)),
        m_calls, host_calls,
    });
""")
t = sub1(t, old3, new3)

wr(T, t)

h = rd(H)
h = sub1(h, "gfx.text.printMeasureSplit(hstat_measure_ns);", "gfx.text.printMeasureSplit(hstat_measure_ns, hstat_measure_n);")
wr(H, h)

print("OK")
