# -*- coding: utf-8 -*-
# 把 text.zig 里被上一版补丁塞进去的 LF 行统一成 CRLF（原文件本来就是 CRLF），
# 否则后续补丁的 \r\n 锚点全部找不到
import io

p = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(p, "r", encoding="utf-8", newline="").read()
before_lf = s.count("\n") - s.count("\r\n")
s = s.replace("\r\n", "\n").replace("\n", "\r\n")
io.open(p, "w", encoding="utf-8", newline="").write(s)
print("normalized, lone_LF_before=%d" % before_lf)
