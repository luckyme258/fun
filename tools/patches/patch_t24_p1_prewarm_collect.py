# -*- coding: utf-8 -*-
# T24-P1-1：prewarm 的收集段改成一次预分配（page_allocator 逐条 append 是 mptr_set 老坑）
# 只作留档：源码已含结果，不要再跑
import io

P = r"E:\codes\fun\src\gfx\text.zig"
s = io.open(P, "r", encoding="utf-8", newline="").read()
V = "c" + "p"            # 源码里的码点变量名
A = V + "s"              # 旧数组名
IT = A + ".items"


def sub1(old, new):
    global s
    assert s.count(old) == 1, "hit=%d %r" % (s.count(old), old[:70])
    s = s.replace(old, new, 1)


def cr(t):
    return t.replace("\n", "\r\n")


old1 = cr("""        var @A@: std.ArrayListUnmanaged(u32) = .empty;
        defer @A@.deinit(alloc);
        var i: usize = 0;
        while (i < src.len) {
            if (src[i] < 0x80) {
                i += 1;
                continue;
            }
            const need: usize = std.unicode.utf8ByteSequenceLength(src[i]) catch {
                i += 1;
                continue;
            };
            if (i + need > src.len) break;
            const @V@: u32 = std.unicode.utf8Decode(src[i .. i + need]) catch {
                i += need;
                continue;
            };
            i += need;
            if (@V@ < 0x20) continue;
            if (self.advs.contains(@V@)) continue;
            if (@IT@.len >= 20000) break;
            @A@.append(alloc, @V@) catch break;
        }
""").replace("@A@", A).replace("@V@", V).replace("@IT@", IT)

new1 = cr("""        // 一次预分配：page_allocator 上逐条 append，每次扩容都是一次 VirtualAlloc（mptr_set 老坑）
        const cap: usize = @min(src.len + 1, 65536);
        const cbuf = alloc.alloc(u32, cap) catch return;
        defer alloc.free(cbuf);
        var cn: usize = 0;
        var i: usize = 0;
        while (i < src.len) {
            if (src[i] < 0x80) {
                i += 1;
                continue;
            }
            const need: usize = std.unicode.utf8ByteSequenceLength(src[i]) catch {
                i += 1;
                continue;
            };
            if (i + need > src.len) break;
            const @V@: u32 = std.unicode.utf8Decode(src[i .. i + need]) catch {
                i += need;
                continue;
            };
            i += need;
            if (@V@ < 0x20) continue;
            if (self.advs.contains(@V@)) continue;
            if (cn >= cap) break;
            cbuf[cn] = @V@;
            cn += 1;
        }
""").replace("@V@", V)
sub1(old1, new1)

old2 = cr("""        // 去重：同一个字量一次就够（bulk 是按字符收费的）
        if (@IT@.len > 1) {
            std.mem.sort(u32, @IT@, {}, std.sort.asc(u32));
            var w: usize = 1;
            var r: usize = 1;
            while (r < @IT@.len) : (r += 1) {
                if (@IT@[r] == @IT@[w - 1]) continue;
                @IT@[w] = @IT@[r];
                w += 1;
            }
            @A@.shrinkRetainingCapacity(w);
        }
        g_prew_n = @IT@.len;
        _t1 = qpcNs();
        if (@IT@.len == 0) return;
        const n = @IT@.len;
""").replace("@A@", A).replace("@IT@", IT)

new2 = cr("""        // 去重：同一个字量一次就够（bulk 是按字符收费的）
        var cn2: usize = cn;
        if (cn2 > 1) {
            std.mem.sort(u32, cbuf[0..cn2], {}, std.sort.asc(u32));
            var w2: usize = 1;
            var r2: usize = 1;
            while (r2 < cn2) : (r2 += 1) {
                if (cbuf[r2] == cbuf[w2 - 1]) continue;
                cbuf[w2] = cbuf[r2];
                w2 += 1;
            }
            cn2 = w2;
        }
        const cs = cbuf[0..cn2];
        g_prew_n = cn2;
        _t1 = qpcNs();
        if (cn2 == 0) return;
        const n = cn2;
""")
sub1(old2, new2)

pairs = [
    ("self.face.glyphIndices(" + IT, "self.face.glyphIndices(cs"),
    ("mcp.append(alloc, " + IT + "[k]) catch continue;", "mcp.append(alloc, cs[k]) catch continue;"),
    ("rest.append(alloc, " + IT + "[k]) catch {};", "rest.append(alloc, cs[k]) catch {};"),
]
for a, b in pairs:
    sub1(a, b)

assert IT not in s, "还有残留"
io.open(P, "w", encoding="utf-8", newline="").write(s)
print("OK")
