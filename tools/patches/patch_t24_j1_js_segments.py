# -*- coding: utf-8 -*-
# T24-J1（纯埋点）：[js] rt / shim / page / total 四段分开
# rt = JS_NewRuntime + JS_NewContext；shim = bridge.install；page = 页面脚本+微任务；total = init→runAll 结束
# 无脚本页不打噪声。script.zig 是 LF
import io

S = r"E:\codes\fun\src\js\script.zig"
s = io.open(S, "r", encoding="utf-8", newline="").read()
assert s.count("\r\n") == 0


def sub1(old, new):
    global s
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:60])
    s = s.replace(old, new, 1)


sub1(
    "    last_scripts: u32 = 0,\n",
    "    last_scripts: u32 = 0,\n"
    "    /// T24-J1：三段预热判据（ns）。rt/shim 在 init 里定，page 每轮 runAll 定\n"
    "    init_t0: i64 = 0,\n"
    "    seg_rt_ns: i64 = 0,\n"
    "    seg_shim_ns: i64 = 0,\n",
)

sub1(
    "        const t0: i64 = if (split) nowNs() else 0;\n",
    "        const t0: i64 = if (split) nowNs() else 0;\n        self.init_t0 = t0;\n",
)

sub1(
    "        self.ok = true;\n"
    "        if (split) {\n"
    "            const t2 = nowNs();\n"
    '            std.debug.print("[js] rt={d}us install={d}us\\n", .{\n'
    "                @divTrunc(t1 - t0, 1000),\n"
    "                @divTrunc(t2 - t1, 1000),\n"
    "            });\n"
    "        }\n",
    "        self.ok = true;\n"
    "        if (split) {\n"
    "            const t2 = nowNs();\n"
    "            self.seg_rt_ns = t1 - t0;\n"
    "            self.seg_shim_ns = t2 - t1;\n"
    "        }\n",
)

sub1(
    "        self.last_scripts = ran;\n"
    '        std.debug.print("[js] scripts={d} wall={d:.1} cutoff={d} max={d:.1} ms\\n", .{\n'
    "            ran,\n"
    "            self.last_wall_ms,\n"
    "            @intFromBool(self.timed_out),\n"
    "            self.last_max_ms,\n"
    "        });\n",
    "        self.last_scripts = ran;\n"
    '        std.debug.print("[js] scripts={d} wall={d:.1} cutoff={d} max={d:.1} ms\\n", .{\n'
    "            ran,\n"
    "            self.last_wall_ms,\n"
    "            @intFromBool(self.timed_out),\n"
    "            self.last_max_ms,\n"
    "        });\n"
    "        // T24-J1：三段预热判据。无脚本页不打噪声（三段本来就全是 0）\n"
    "        if (splitOn() and (ran > 0 or self.external > 0 or self.skipped > 0)) {\n"
    "            const t_end = nowNs();\n"
    '            std.debug.print("[js] rt={d} shim={d} page={d} total={d} scripts={d} bytes={d}\\n", .{\n'
    "                @divTrunc(self.seg_rt_ns, 1000),\n"
    "                @divTrunc(self.seg_shim_ns, 1000),\n"
    "                @divTrunc(t_end - t_all0, 1000),\n"
    "                @divTrunc(t_end - self.init_t0, 1000),\n"
    "                ran,\n"
    "                html.len,\n"
    "            });\n"
    "        }\n",
)

io.open(S, "w", encoding="utf-8", newline="").write(s)
print("OK")
