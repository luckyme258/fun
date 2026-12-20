// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! RFC3986 §5.2 的相对地址合并：只做 CSS / 链接真正用到的那部分。
//!
//! 不做 IDNA、不改写百分号转义、不排序 query —— 这些对「能打开网页」没有帮助，
//! 但都会带来一片自己发明的坑。
//!
//! base 必须带 authority（`http(s)://host/...`）：`fun://` 这种没有主机的 base
//! 一律判失败，让调用方降级，而不是拼出一个看着像 URL 的东西去发请求。

const std = @import("std");

/// 拆开的绝对地址（fragment 在拆之前就丢掉了）
pub const Parts = struct {
    scheme: []const u8,
    authority: []const u8,
    path: []const u8,
    query: []const u8,
};

pub fn cutFragment(u: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, u, '#')) |h| return u[0..h];
    return u;
}

/// 有没有 scheme 前缀。`a:` 算，`1a:` 不算（首字符必须是字母）。
pub fn hasScheme(u: []const u8) bool {
    if (u.len == 0 or !std.ascii.isAlphabetic(u[0])) return false;
    var i: usize = 1;
    while (i < u.len) : (i += 1) {
        const c = u[i];
        if (c == ':') return true;
        if (!(std.ascii.isAlphanumeric(c) or c == '+' or c == '-' or c == '.')) return false;
    }
    return false;
}

pub fn parse(u: []const u8) ?Parts {
    const sep = std.mem.indexOf(u8, u, "://") orelse return null;
    const scheme = u[0..sep];
    if (scheme.len == 0) return null;
    const rest = cutFragment(u[sep + 3 ..]);

    var auth_end = rest.len;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const c = rest[i];
        if (c == '/' or c == '?') {
            auth_end = i;
            break;
        }
    }
    const authority = rest[0..auth_end];
    if (authority.len == 0) return null; // 没有主机（fun:// 之类）：不可拼

    var path_q = rest[auth_end..];
    if (path_q.len == 0) path_q = "/";
    var path = path_q;
    var query: []const u8 = "";
    if (std.mem.indexOfScalar(u8, path_q, '?')) |q| {
        path = path_q[0..q];
        query = path_q[q + 1 ..];
    }
    if (path.len == 0) path = "/";
    return .{ .scheme = scheme, .authority = authority, .path = path, .query = query };
}

const max_segs = 64;

/// 去掉 `.` / `..` / 重复斜杠，输出以 `/` 开头。超出 64 段直接认输（不截断）。
fn normPath(out: []u8, path: []const u8) ?[]const u8 {
    var segs: [max_segs][]const u8 = undefined;
    var ns: usize = 0;
    var trailing = false;

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) {
            trailing = true;
            continue;
        }
        if (std.mem.eql(u8, seg, ".")) {
            trailing = true;
            continue;
        }
        if (std.mem.eql(u8, seg, "..")) {
            if (ns > 0) ns -= 1; // 越过根就停住，不报错
            trailing = true;
            continue;
        }
        if (ns == max_segs) return null;
        segs[ns] = seg;
        ns += 1;
        trailing = false;
    }

    var n: usize = 0;
    if (out.len < 1) return null;
    out[n] = '/';
    n += 1;
    for (segs[0..ns], 0..) |s, k| {
        if (k > 0) {
            if (n + 1 > out.len) return null;
            out[n] = '/';
            n += 1;
        }
        if (n + s.len > out.len) return null;
        @memcpy(out[n .. n + s.len], s);
        n += s.len;
    }
    if (trailing and ns > 0) {
        if (n + 1 > out.len) return null;
        out[n] = '/';
        n += 1;
    }
    return out[0..n];
}

fn emit(out: []u8, scheme: []const u8, authority: []const u8, path: []const u8, query: []const u8) ?[]const u8 {
    var n: usize = 0;
    const parts = [_][]const u8{ scheme, "://", authority, path, if (query.len > 0) "?" else "", query };
    for (parts) |s| {
        if (n + s.len > out.len) return null;
        @memcpy(out[n .. n + s.len], s);
        n += s.len;
    }
    return out[0..n];
}

fn copyOut(out: []u8, s: []const u8) ?[]const u8 {
    if (s.len == 0 or s.len > out.len) return null;
    @memcpy(out[0..s.len], s);
    return out[0..s.len];
}

/// base 是绝对地址，ref 可以是绝对 / 协议相对 / 根相对 / 路径相对 / `?query`。
/// 成功时返回 `out` 里的绝对地址（不含 fragment），失败返回 null（绝不返回半截）。
pub fn join(out: []u8, base: []const u8, ref_raw: []const u8) ?[]const u8 {
    var path_buf: [768]u8 = undefined;
    const r = cutFragment(ref_raw);

    if (r.len == 0) return copyOut(out, cutFragment(base));

    if (hasScheme(r)) {
        const p = parse(r) orelse return null;
        const np = normPath(&path_buf, p.path) orelse return null;
        return emit(out, p.scheme, p.authority, np, p.query);
    }

    const bp = parse(base) orelse return null;

    // 协议相对：//cdn.test/x.css
    if (std.mem.startsWith(u8, r, "//")) {
        const rest = r[2..];
        var auth_end = rest.len;
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            if (rest[i] == '/' or rest[i] == '?') {
                auth_end = i;
                break;
            }
        }
        const authority = rest[0..auth_end];
        if (authority.len == 0) return null;
        var pq = rest[auth_end..];
        if (pq.len == 0) pq = "/";
        var path = pq;
        var query: []const u8 = "";
        if (std.mem.indexOfScalar(u8, pq, '?')) |q| {
            path = pq[0..q];
            query = pq[q + 1 ..];
        }
        const np = normPath(&path_buf, path) orelse return null;
        return emit(out, bp.scheme, authority, np, query);
    }

    if (r[0] == '?') {
        const np = normPath(&path_buf, bp.path) orelse return null;
        return emit(out, bp.scheme, bp.authority, np, r[1..]);
    }

    if (r[0] == '/') {
        const np = normPath(&path_buf, r) orelse return null;
        return emit(out, bp.scheme, bp.authority, np, "");
    }

    // 路径相对：拼到 base 的目录上，再规范化
    const slash = std.mem.lastIndexOfScalar(u8, bp.path, '/');
    const dir = if (slash) |s| bp.path[0 .. s + 1] else "/";
    var cat: [1024]u8 = undefined;
    if (dir.len + r.len > cat.len) return null;
    @memcpy(cat[0..dir.len], dir);
    @memcpy(cat[dir.len .. dir.len + r.len], r);

    var np = normPath(&path_buf, cat[0 .. dir.len + r.len]) orelse return null;
    var query: []const u8 = "";
    if (std.mem.indexOfScalar(u8, np, '?')) |q| {
        query = np[q + 1 ..];
        np = np[0..q];
    }
    return emit(out, bp.scheme, bp.authority, np, query);
}

test "路径相对：同级 / 上级 / 子目录" {
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings(
        "https://a.test/dir/x.css",
        join(&buf, "https://a.test/dir/page.html", "x.css").?,
    );
    try std.testing.expectEqualStrings(
        "https://a.test/y/z.css",
        join(&buf, "https://a.test/dir/page.html", "../y/z.css").?,
    );
    try std.testing.expectEqualStrings(
        "https://a.test/dir/sub/b.css",
        join(&buf, "https://a.test/dir/page.html", "sub/b.css").?,
    );
    try std.testing.expectEqualStrings(
        "https://a.test/css/a.css",
        join(&buf, "https://a.test", "css/a.css").?,
    );
}

test "根相对 / 协议相对 / 绝对 / 端口保留" {
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings(
        "https://a.test/r.css",
        join(&buf, "https://a.test/dir/page.html", "/r.css").?,
    );
    try std.testing.expectEqualStrings(
        "https://cdn.test/c.css",
        join(&buf, "https://a.test/dir/page.html", "//cdn.test/c.css").?,
    );
    try std.testing.expectEqualStrings(
        "http://b.test/x.css",
        join(&buf, "https://a.test/dir/page.html", "http://b.test/x.css").?,
    );
    try std.testing.expectEqualStrings(
        "http://127.0.0.1:8080/a/b/c.css",
        join(&buf, "http://127.0.0.1:8080/a/b/page.html", "c.css").?,
    );
}

test "越界回退不炸、查询串与小节" {
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings(
        "https://a.test/x.css",
        join(&buf, "https://a.test/a/b/c.css", "../../../x.css").?,
    );
    try std.testing.expectEqualStrings(
        "https://a.test/dir/page.html?v=1",
        join(&buf, "https://a.test/dir/page.html", "?v=1").?,
    );
    // 带 fragment 的 ref：丢掉 fragment 再拼
    try std.testing.expectEqualStrings(
        "https://a.test/dir/x.css",
        join(&buf, "https://a.test/dir/page.html", "x.css#frag").?,
    );
    // 纯 fragment：等于 base 本身
    try std.testing.expectEqualStrings(
        "https://a.test/dir/page.html",
        join(&buf, "https://a.test/dir/page.html", "#top").?,
    );
}

test "非 http 的 base 能拼但调用方要自己挡（fun:// 不进网络层）" {
    var buf: [512]u8 = undefined;
    // join 本身是通用的：拼得出来，但 scheme 不是 http(s)，由 css.load 判成 bad_scheme
    const joined = join(&buf, "fun://offline", "x.css").?;
    try std.testing.expect(!std.ascii.startsWithIgnoreCase(joined, "http://"));
    try std.testing.expect(!std.ascii.startsWithIgnoreCase(joined, "https://"));
    // 压根没有 authority 的写法：拼不出来
    try std.testing.expect(join(&buf, "about:", "x.css") == null);
    try std.testing.expect(join(&buf, "", "x.css") == null);
    try std.testing.expect(parse("fun:page") == null);
}

test "scheme 判定" {
    try std.testing.expect(hasScheme("https://a"));
    try std.testing.expect(hasScheme("data:text/css,"));
    try std.testing.expect(!hasScheme("//a.test/x"));
    try std.testing.expect(!hasScheme("/a.test/x"));
    try std.testing.expect(!hasScheme("1a:x"));
    try std.testing.expect(!hasScheme("a.css"));
}
