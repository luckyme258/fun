# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
import io
import sys

P = r"E:\codes\fun\src\gfx\text.zig"
with io.open(P, "r", encoding="utf-8", newline="") as f:
    s = f.read()
nl = "\r\n" if "\r\n" in s else "\n"

old = nl.join([
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
    "    });",
]) + nl
new = nl.join([
    "        g_glyphs_drawn, g_ras_n, distinct, g_ras_repeat, g_ras_full, ratio, adv_hit, adv_miss, adv_fb, ah, am,",
    "    });",
    "    // advOf miss 内部拆分（QPC tick，只比比例）",
    "    const _tot: f64 = @floatFromInt(adv_probe_ns + adv_fb_ns + adv_put_ns);",
    "    const pb: f64 = if (_tot == 0) 0 else @as(f64, @floatFromInt(adv_probe_ns)) * 100.0 / _tot;",
    "    const fbp: f64 = if (_tot == 0) 0 else @as(f64, @floatFromInt(adv_fb_ns)) * 100.0 / _tot;",
    '    std.debug.print("[adv] miss_split probe={d:.0}% fallback={d:.0}% probe_t={d} fb_t={d} put_t={d}\\n", .{',
    "        pb, fbp, adv_probe_ns, adv_fb_ns, adv_put_ns,",
    "    });",
]) + nl

n = s.count(old)
if n != 1:
    print("FAIL: %d" % n); sys.exit(1)
s = s.replace(old, new)
with io.open(P, "w", encoding="utf-8", newline="") as f:
    f.write(s)
print("ok")
