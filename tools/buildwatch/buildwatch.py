#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# SPDX-License-Identifier: GPL-3.0-or-later
"""buildwatch —— 每次编译自动留一份「耗时 + CPU」报告，进 builds/ 存档。

为什么要有这个：改一行代码要等 110 秒还是 300 秒，取决于改的是 Zig、单个 .cpp，
还是 litehtml 的公共头（见 AGENTS §9.30）。这个差别只能靠实测，而实测一次就
浪费几分钟。所以把「测量」变成编译的副产品：跑一次编译，顺手落一份 JSON，
以后翻 builds/INDEX.md 就能回答「改 X 类文件到底要多久」「今天 CPU 是不是被
别的任务抢了」，不用再重测。

用法
----
    python tools/buildwatch/buildwatch.py app -Dfast
        → 等价于 zig build app -Dfast（默认前缀就是 zig build）

    python tools/buildwatch/buildwatch.py --label release --release
        → zig build --release，报告标 release

    python tools/buildwatch/buildwatch.py --raw D:\\tools\\zig\\zig.exe build check
        → --raw 之后原样执行，不经 zig build 前缀

    python tools/buildwatch/buildwatch.py --no-report --raw ... 
        → 只跑不落盘（临时用）

选项
----
    --label L        报告里的标签（默认从参数推：有 app 是 app，有 check 是 check）
    --interval S     CPU 采样间隔秒（默认 0.25）
    --cwd DIR        工作目录（默认当前目录；zig build 必须在有 build.zig 的地方）
    --zig PATH       zig 可执行（默认 D:\\tools\\zig\\zig.exe，不存在则用 PATH 里的 zig）
    --raw            后面的参数原样执行
    --no-report      不写文件
    --tail N         报告里保留输出末尾 N 行（默认 40）

产物
----
    builds/<时间戳>_<label>.json     单次明细
    builds/INDEX.md                  一行一次，滚动汇总（旧的在下、新的在下追加）
    builds/latest.json               最近一次（方便脚本读）

退出码
------
    与被执行的命令一致。所以可以拿它当透明包装用。
"""

from __future__ import annotations

import argparse
import ctypes
import datetime as _dt
import json
import os
import re
import subprocess
import sys
import threading
import time
from ctypes import wintypes

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BUILD_DIR = os.path.join(REPO_ROOT, "builds")
INDEX_PATH = os.path.join(BUILD_DIR, "INDEX.md")
LATEST_PATH = os.path.join(BUILD_DIR, "latest.json")


def _rebase_out_dir(path: str) -> None:
    """--out-dir：把报告写到别处（实验记录不掺进主存档）。"""
    global BUILD_DIR, INDEX_PATH, LATEST_PATH
    BUILD_DIR = path if os.path.isabs(path) else os.path.join(REPO_ROOT, path)
    INDEX_PATH = os.path.join(BUILD_DIR, "INDEX.md")
    LATEST_PATH = os.path.join(BUILD_DIR, "latest.json")

# ---------------------------------------------------------------- CPU 采样

class _FILETIME(ctypes.Structure):
    _fields_ = [("dwLowDateTime", wintypes.DWORD),
                ("dwHighDateTime", wintypes.DWORD)]

    def value(self) -> int:
        return (self.dwHighDateTime << 32) | self.dwLowDateTime


_k32 = ctypes.WinDLL("kernel32", use_last_error=True)
_k32.GetSystemTimes.argtypes = [ctypes.POINTER(_FILETIME)] * 3
_k32.GetSystemTimes.restype = wintypes.BOOL
_k32.GetActiveProcessorCount.argtypes = [wintypes.WORD]
_k32.GetActiveProcessorCount.restype = wintypes.DWORD


def _sys_times() -> tuple[int, int, int]:
    """(idle, kernel, user) 累计 100ns。kernel **包含** idle。"""
    i, k, u = _FILETIME(), _FILETIME(), _FILETIME()
    if not _k32.GetSystemTimes(ctypes.byref(i), ctypes.byref(k), ctypes.byref(u)):
        raise OSError(ctypes.get_last_error(), "GetSystemTimes")
    return i.value(), k.value(), u.value()


class CpuSampler(threading.Thread):
    """独立线程采样整机 CPU，避免主线程等编译时采不到。

    机器双核时「单核满载」= 50%，所以报告里同时给百分比和「折合核数」，
    后者跨机器可比。
    """

    def __init__(self, interval: float = 0.25):
        super().__init__(daemon=True)
        self.interval = max(0.05, interval)
        self.samples: list[float] = []
        self._stop = threading.Event()
        self.ncores = int(_k32.GetActiveProcessorCount(0xFFFF)) or os.cpu_count() or 1
        self.t0 = 0.0
        self.t1 = 0.0

    def run(self) -> None:
        i0, k0, u0 = _sys_times()
        self.t0 = time.time()
        while not self._stop.wait(self.interval):
            i1, k1, u1 = _sys_times()
            total = (k1 - k0) + (u1 - u0)          # kernel 已含 idle
            busy = total - (i1 - i0)
            if total > 0:
                self.samples.append(100.0 * busy / total)
            i0, k0, u0 = i1, k1, u1
        self.t1 = time.time()

    def stop(self) -> None:
        self._stop.set()

    def stats(self) -> dict:
        s = sorted(self.samples)
        n = len(s)
        if n == 0:
            return {"samples": 0}
        wall = max(1e-6, (self.t1 - self.t0) if self.t1 else self.interval * n)
        busy_pct = sum(s) / n
        return {
            "samples": n,
            "interval_s": self.interval,
            "cores": self.ncores,
            "avg_pct": round(busy_pct, 1),
            "p50_pct": round(s[n // 2], 1),
            "p95_pct": round(s[min(n - 1, int(n * 0.95))], 1),
            "max_pct": round(s[-1], 1),
            # 整机忙了多少核秒：跨机器可比的「这次编译吃了多少算力」
            "busy_core_s": round(busy_pct / 100.0 * self.ncores * wall, 1),
            "idle_share_pct": round(100.0 - busy_pct, 1),
        }

# ---------------------------------------------------------------- 环境快照

def _git(*args: str) -> str:
    try:
        out = subprocess.run(["git"] + list(args), cwd=REPO_ROOT,
                             capture_output=True, text=True, encoding="utf-8",
                             errors="replace", timeout=30)
        return out.stdout if out.returncode == 0 else ""
    except Exception:
        return ""


def git_snapshot() -> dict:
    """编译前的工作区状态 —— 这是「为什么这次重编了这么多」的唯一证据。

    光记 110 秒没用，必须记下当时改了哪几个文件，才能把「改什么」和「多久」对上。
    """
    head = _git("rev-parse", "--short", "HEAD").strip()
    dirty = [ln[3:] for ln in _git("status", "--porcelain").splitlines() if len(ln) > 3]
    ts = [ln[3:] for ln in _git("status", "--porcelain").splitlines() if ln.startswith("??")]

    def cls(p: str) -> str:
        p = p.lower()
        if p.startswith("third_party/litehtml/include/") or p.startswith("third_party\\litehtml\\include\\"):
            return "lh-header"          # 最贵：77 个 .cpp 全重编
        if p.startswith("third_party/litehtml/") or p.startswith("third_party\\litehtml\\"):
            return "lh-source"          # 贵：1 个 .cpp + 重打库
        if p.startswith("third_party/"):
            return "thirdparty"         # stb / quickjs，多数不动
        if p.endswith(".cpp") or p.endswith(".c") or p.endswith(".h"):
            return "cpp"
        if p.endswith(".zig"):
            return "zig"                # 便宜：只编 Zig
        if p.endswith(".md") or p.endswith(".txt"):
            return "doc"                # 零
        return "other"

    kinds: dict[str, int] = {}
    for p in dirty + ts:
        kinds[cls(p)] = kinds.get(cls(p), 0) + 1
    return {"head": head, "dirty": dirty, "untracked": ts, "kinds": kinds}


def artifacts_snapshot() -> list[dict]:
    out = []
    for rel in ("zig-out/bin/fun.exe", "zig-out/bin/smoke_adapter.exe"):
        p = os.path.join(REPO_ROOT, rel.replace("/", os.sep))
        if os.path.exists(p):
            st = os.stat(p)
            out.append({
                "path": rel,
                "bytes": st.st_size,
                "mtime": _dt.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M:%S"),
            })
    return out

# ---------------------------------------------------------------- 输出解析

# zig build 的 Build Summary 里，某些版本会带每步耗时（形如 "+- install fun 2s"）。
# 拿不到就是空表 —— 不编造数字，宁可没有。
# 行尾可能还挂着别的（新版本 zig 会在耗时后打 "MaxRSS:12M"），所以不锚行尾，只认「名字 + 数字单位」。
_STEP_RE = re.compile(
    r"^\s*[+`|\\-]+\s*([a-z][\w :./-]{2,60}?)\s+(\d+(?:\.\d+)?)\s*(ms|s)\b", re.I)


def parse_steps(text: str) -> list[dict]:
    steps, seen = [], set()
    for ln in text.splitlines():
        m = _STEP_RE.match(ln)
        if not m:
            continue
        name, val, unit = m.group(1).strip(), float(m.group(2)), m.group(3).lower()
        # zig 会在命中的 step 名后面挂 " cached"，这是状态不是名字，剥掉才能按名字聚合。
        name = re.sub(r"\s+cached$", "", name)
        sec = val / 1000.0 if unit == "ms" else val
        key = (name, sec)
        if key in seen:
            continue
        seen.add(key)
        steps.append({"name": name, "s": round(sec, 2)})
    steps.sort(key=lambda x: -x["s"])
    return steps


def parse_summary_line(text: str) -> str:
    for ln in reversed(text.splitlines()):
        if "Build Summary" in ln:
            return ln.strip()
    return ""

# ---------------------------------------------------------------- 主流程

def guess_label(args: list[str]) -> str:
    a = [x.lower().lstrip("-") for x in args]
    for key in ("check", "test", "bench", "app", "t2", "t3", "t4", "t5", "t6", "adapter"):
        if key in a:
            label = key
            break
    else:
        label = "build"
    if any(x in ("release", "releasefast", "releasesafe", "releasesmall") for x in a):
        label += "-release"
    elif "fast" in a:
        label += "-fast"
    return label


def write_report(rep: dict) -> None:
    os.makedirs(BUILD_DIR, exist_ok=True)
    name = f"{rep['id']}_{rep['label']}.json"
    path = os.path.join(BUILD_DIR, name)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(rep, f, ensure_ascii=False, indent=2)
        f.write("\n")
    with open(LATEST_PATH, "w", encoding="utf-8", newline="\n") as f:
        json.dump(rep, f, ensure_ascii=False, indent=2)
        f.write("\n")

    # INDEX.md：一行一次。新的追加在末尾，方便 git diff 看「又跑了什么」。
    fresh = not os.path.exists(INDEX_PATH)
    with open(INDEX_PATH, "a", encoding="utf-8", newline="\n") as f:
        if fresh:
            f.write("# 编译耗时存档（buildwatch 自动追加）\n\n")
            f.write("改动类型是**为什么**这次编这么久的关键：`lh-header` = 动了 litehtml 公共头"
                    "（77 个 .cpp 全重编，最贵）；`zig` = 只编 Zig（最便宜）。\n\n")
            f.write("| 时间 | 标签 | 墙钟(s) | CPU均值 | CPU峰 | 折合核秒 | 退出 | 改动类型 | 产物 |\n")
            f.write("|---|---|---|---|---|---|---|---|---|\n")
        cpu = rep.get("cpu") or {}
        kinds = rep.get("git", {}).get("kinds", {})
        ktxt = " ".join(f"{k}×{v}" for k, v in sorted(kinds.items())) or "clean"
        art = rep.get("artifacts") or []
        atxt = f"{art[0]['bytes']:,}B" if art else "-"
        f.write("| {t} | {l} | {w} | {a}% | {m}% | {b} | {e} | {k} | {p} |\n".format(
            t=rep["start"][5:19].replace("T", " "),
            l=rep["label"],
            w=rep["wall_s"],
            a=cpu.get("avg_pct", "-"),
            m=cpu.get("max_pct", "-"),
            b=cpu.get("busy_core_s", "-"),
            e=rep["exit"],
            k=ktxt,
            p=atxt,
        ))
    print(f"[bw] 报告: {os.path.relpath(path, REPO_ROOT)}")


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(add_help=True, description="给编译套一层计时 + CPU 采集")
    ap.add_argument("--label")
    ap.add_argument("--interval", type=float, default=0.25)
    ap.add_argument("--cwd", default=None)
    ap.add_argument("--zig", default=None)
    ap.add_argument("--raw", action="store_true")
    ap.add_argument("--no-report", action="store_true")
    ap.add_argument("--tail", type=int, default=40)
    ap.add_argument("--out-dir", default=None,
                    help="报告目录（默认 <repo>/builds）；实验记录建议指到独立目录，别掺进主存档")
    ap.add_argument("rest", nargs=argparse.REMAINDER)
    ns = ap.parse_args(argv)

    if ns.out_dir:
        _rebase_out_dir(ns.out_dir)

    rest = [x for x in ns.rest if x != "--"]
    cwd = os.path.abspath(ns.cwd or os.getcwd())

    if ns.raw:
        cmd = rest
        if not cmd:
            ap.error("--raw 之后要跟可执行文件")
    else:
        zig = ns.zig
        if not zig:
            cand = r"D:\tools\zig\zig.exe"
            zig = cand if os.path.exists(cand) else "zig"
        # 自动补 --summary all：否则 zig 只打一行 "Build Summary: N/N steps succeeded"，
        # 拿不到单个 step 的耗时。用户自己传了 --summary 就不动。
        if not any(x.startswith("--summary") for x in rest):
            rest = rest + ["--summary", "all"]
        cmd = [zig, "build"] + rest

    label = ns.label or guess_label(rest)

    print(f"[bw] cmd: {' '.join(cmd)}")
    print(f"[bw] cwd: {cwd}")

    snap_git = git_snapshot()
    snap_art = artifacts_snapshot()

    sampler = CpuSampler(ns.interval)
    sampler.start()

    t0 = time.time()
    start_iso = _dt.datetime.now().astimezone().isoformat(timespec="seconds")
    proc = subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True,
                            encoding="utf-8", errors="replace")
    out_lines: list[str] = []
    assert proc.stdout is not None
    for ln in proc.stdout:            # 边跑边透传，别让用户盯着空白等
        out_lines.append(ln)
        sys.stdout.write(ln)
        sys.stdout.flush()
    exit_code = proc.wait()
    wall = time.time() - t0
    sampler.stop()
    sampler.join(timeout=2.0)

    text = "".join(out_lines)
    rep = {
        "schema": 1,
        "id": _dt.datetime.now().strftime("%Y%m%d-%H%M%S"),
        "label": label,
        "cwd": cwd,
        "cmd": cmd,
        "start": start_iso,
        "wall_s": round(wall, 1),
        "exit": exit_code,
        "cpu": sampler.stats(),
        "git": snap_git,
        "artifacts": artifacts_snapshot(),
        "artifacts_before": snap_art,
        "steps": parse_steps(text),
        "summary": parse_summary_line(text),
        "tail": text.splitlines()[-ns.tail:],
    }

    cpu = rep["cpu"]
    print(f"\n[bw] ==== {label} {wall:.1f}s exit={exit_code} "
          f"cpu avg={cpu.get('avg_pct','-')}% max={cpu.get('max_pct','-')}% "
          f"core·s={cpu.get('busy_core_s','-')} "
          f"改动={rep['git']['kinds'] or 'clean'} ====")
    if rep["steps"]:
        print("[bw] 最慢的几步: " + ", ".join(f"{s['name']}={s['s']}s" for s in rep["steps"][:6]))

    if not ns.no_report:
        write_report(rep)
    return exit_code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
