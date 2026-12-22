#!/usr/bin/env python
# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""仓库文本编码自检：本项目文件一律 UTF-8 无 BOM。

为什么要有这玩意：2026-12-20 扫出 13 个文件带 BOM（README / build.zig / bridge.zig /
host.zig / images.zig / probe_images.zig / probe_t7b_window.zig ...），都是不同工具
写入时留下的。BOM 不影响 Zig 编译，但会让 PowerShell 5.1 的 `Get-Content` / `Select-String`
显示乱码、让 diff 第一行无端变形，肉眼排查时极易误判。于是定规矩 + 留个能一条命令查的哨兵。

用法：
    python tools\check_text.py          # 查，有 BOM 就 exit 1 并列出文件
    python tools\check_text.py -v       # 连"每个文件多少字节、是否含中文"一起打

豁免（有理由的，不是漏网）：
    third_party/  上游代码，保持原样，方便日后同步/对比，不去动它的字节
    ref/          litehtml 的 MSVC 工程副本，不属于本项目源码
    *.ps1         PowerShell 5.1 按 ANSI 读无 BOM 文件，含中文的 .ps1 必须留 BOM
    .git / zig-out / .zig-cache / .zig-cache 等构建产物
退出码：0 = 干净；1 = 发现带 BOM 的项目文件；2 = 运行异常。
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

SKIP_DIRS = {".git", "zig-out", ".zig-cache", "zig-cache", "third_party", "ref", "__pycache__"}
SKIP_EXT = {
    # 二进制/资源
    ".png", ".jpg", ".jpeg", ".gif", ".ico", ".bmp", ".webp",
    ".ttf", ".otf", ".woff", ".woff2", ".zip", ".gz", ".7z",
    ".exe", ".dll", ".lib", ".obj", ".pdb", ".wasm",
    # PS 5.1 必须带 BOM 的那一类（见文件头说明）
    ".ps1",
}
BOM = b"\xef\xbb\xbf"


def iter_files():
    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for fn in filenames:
            if os.path.splitext(fn)[1].lower() in SKIP_EXT:
                continue
            yield os.path.join(dirpath, fn)


def main(argv):
    verbose = "-v" in argv
    bad = []
    total = 0
    for path in iter_files():
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError as e:
            print("读不了：%s (%s)" % (path, e))
            return 2
        total += 1
        if data.startswith(BOM):
            bad.append((os.path.relpath(path, ROOT), len(data)))
        elif verbose:
            nonascii = any(b > 0x7F for b in data)
            print("  ok  %-52s %7d B  非 ASCII:%s" % (os.path.relpath(path, ROOT), len(data), nonascii))

    print("扫描 %d 个文件（跳过 third_party/、ref/、*.ps1、二进制）" % total)
    if bad:
        print("发现 %d 个带 BOM 的文件：" % len(bad))
        for rel, n in sorted(bad):
            print("  BOM  %s  (%d B)" % (rel, n))
        print("修法：把文件头 3 字节 EF BB BF 去掉，正文一个字节都不用动。")
        return 1
    print("全部 UTF-8 无 BOM，干净。")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
