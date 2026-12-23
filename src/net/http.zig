// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! 最小 HTTP 客户端：WinHTTP 同步 GET。
//!
//! 不引第三方库，不自己实现 TLS —— 全靠系统 WinHTTP，所以：
//!   · HTTPS 证书链、SNI、代理设置（跟随系统）都是现成的
//!   · 重定向、chunked 传输由 WinHTTP 在 ReadData 里透明处理
//!   · gzip 不解压：请求里显式带 `Accept-Encoding: identity`，省掉解压路径
//!
//! 同步阻塞，**必须在工作线程里调**（产品路径不许在 UI 线程等网络）。
//! 这一层只出字节，不理解 HTML；字符集判定在 `encoding.zig`。

const std = @import("std");

extern "winhttp" fn WinHttpOpen(
    agent: ?[*:0]const u16,
    access_type: u32,
    proxy: ?[*:0]const u16,
    bypass: ?[*:0]const u16,
    flags: u32,
) callconv(.winapi) ?*anyopaque;
extern "winhttp" fn WinHttpConnect(
    session: ?*anyopaque,
    host: [*:0]const u16,
    port: u16,
    reserved: u32,
) callconv(.winapi) ?*anyopaque;
extern "winhttp" fn WinHttpOpenRequest(
    connect: ?*anyopaque,
    verb: [*:0]const u16,
    path: [*:0]const u16,
    version: ?[*:0]const u16,
    referrer: ?[*:0]const u16,
    accept: ?[*]const [*:0]const u16,
    flags: u32,
) callconv(.winapi) ?*anyopaque;
extern "winhttp" fn WinHttpSendRequest(
    req: ?*anyopaque,
    headers: ?[*]const u16,
    headers_len: u32,
    optional: ?*anyopaque,
    optional_len: u32,
    total_len: u32,
    ctx: usize,
) callconv(.winapi) i32;
extern "winhttp" fn WinHttpReceiveResponse(req: ?*anyopaque, reserved: ?*anyopaque) callconv(.winapi) i32;
extern "winhttp" fn WinHttpQueryHeaders(
    req: ?*anyopaque,
    info_level: u32,
    name: ?[*:0]const u16,
    buf: ?*anyopaque,
    len: *u32,
    index: *u32,
) callconv(.winapi) i32;
extern "winhttp" fn WinHttpReadData(req: ?*anyopaque, buf: *anyopaque, to_read: u32, read: *u32) callconv(.winapi) i32;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "winhttp" fn WinHttpCloseHandle(h: ?*anyopaque) callconv(.winapi) i32;
extern "winhttp" fn WinHttpSetTimeouts(session: ?*anyopaque, resolve: i32, connect: i32, send: i32, receive: i32) callconv(.winapi) i32;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;

const WINHTTP_ACCESS_TYPE_DEFAULT_PROXY: u32 = 0;
const WINHTTP_FLAG_SECURE: u32 = 0x0080_0000;
const WINHTTP_QUERY_STATUS_CODE: u32 = 19;
const WINHTTP_QUERY_CONTENT_TYPE: u32 = 5;
const WINHTTP_QUERY_FLAG_NUMBER: u32 = 0x2000_0000;

/// 最近一次失败的系统错误码（GetLastError），诊断用
pub var last_error: u32 = 0;

pub const Options = struct {
    timeout_ms: u32 = 10_000,
    /// 整次抓取（含 DNS/握手/全程收流）的**总**预算。
    /// WinHttpSetTimeouts 的 receive 只是「单次 WinHttpReadData 阻塞上限」，
    /// 对方一点点滴流时每个 recv 都在限内返回，总时长没有边界 —— 2026-12-23 实测
    /// 一个站抓了 16,812 ms（首屏一次导航就卡 16.8 秒）。这里按墙钟兜底。
    total_ms: u32 = 12_000,
    max_bytes: usize = 8 << 20,
    user_agent: []const u8 = "fun/0.1",
};

pub const Response = struct {
    alloc: std.mem.Allocator,
    bytes: []u8,
    status: u32,
    /// Content-Type 的 MIME 段（已小写，去掉参数），可能为空
    content_type: []u8,
    /// Content-Type 里的 charset 原样标签，可能为空
    charset: []u8,

    pub fn deinit(self: *Response) void {
        self.alloc.free(self.bytes);
        self.alloc.free(self.content_type);
        self.alloc.free(self.charset);
        self.* = undefined;
    }
};

const Parsed = struct {
    secure: bool,
    host: []const u8,
    port: u16,
    path: []const u8,
};

/// 只认 http/https，够用了。非 ASCII 域名不做 IDNA，先原样交给 WinHTTP。
fn parseUrl(url: []const u8) !Parsed {
    var rest: []const u8 = undefined;
    var secure = false;
    if (std.ascii.startsWithIgnoreCase(url, "https://")) {
        secure = true;
        rest = url["https://".len..];
    } else if (std.ascii.startsWithIgnoreCase(url, "http://")) {
        rest = url["http://".len..];
    } else {
        return error.UnsupportedScheme;
    }

    var host_end = rest.len;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const c = rest[i];
        if (c == '/' or c == '?' or c == '#') {
            host_end = i;
            break;
        }
    }
    var host_part = rest[0..host_end];
    var path: []const u8 = "/";
    if (host_end < rest.len) {
        if (rest[host_end] == '/') {
            path = rest[host_end..];
        } else {
            // ?query 形式：补一个根路径
            path = rest[host_end..];
        }
    }

    var port: u16 = if (secure) 443 else 80;
    if (std.mem.lastIndexOfScalar(u8, host_part, ':')) |cpos| {
        const p = std.fmt.parseInt(u16, host_part[cpos + 1 ..], 10) catch return error.BadPort;
        port = p;
        host_part = host_part[0..cpos];
    }
    if (host_part.len == 0) return error.BadHost;
    return .{ .secure = secure, .host = host_part, .port = port, .path = path };
}

fn mimeOf(ct: []const u8, out: []u8) []const u8 {
    var s = ct;
    if (std.mem.indexOfScalar(u8, s, ';')) |semi| s = s[0..semi];
    s = std.mem.trim(u8, s, " \t");
    const n = @min(s.len, out.len);
    for (s[0..n], 0..) |c, k| out[k] = std.ascii.toLower(c);
    return out[0..n];
}

fn charsetOf(ct: []const u8, out: []u8) []const u8 {
    const needle = "charset=";
    var lo: usize = 0;
    while (lo < ct.len) : (lo += 1) {
        if (ct.len - lo < needle.len) break;
        if (std.ascii.eqlIgnoreCase(ct[lo .. lo + needle.len], needle)) {
            var s = ct[lo + needle.len ..];
            if (s.len > 0 and (s[0] == '"' or s[0] == '\'')) s = s[1..];
            var e: usize = 0;
            while (e < s.len and s[e] != ';' and s[e] != '"' and s[e] != '\'' and s[e] != ' ') : (e += 1) {}
            const n = @min(e, out.len);
            for (s[0..n], 0..) |c, k| out[k] = std.ascii.toLower(c);
            return out[0..n];
        }
    }
    return out[0..0];
}

/// 开一个可复用的会话（4 路并发的时候每个工作线程开一次，别再每次请求都开）。
pub fn openSession(opts: Options) !?*anyopaque {
    const agent = std.heap.page_allocator;
    const agent_w = try std.unicode.utf8ToUtf16LeAllocZ(agent, opts.user_agent);
    defer agent.free(agent_w);
    const session = WinHttpOpen(agent_w.ptr, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0) orelse {
        last_error = GetLastError();
        return error.HttpOpenFailed;
    };
    const t: i32 = @intCast(opts.timeout_ms);
    _ = WinHttpSetTimeouts(session, t, t, t, t);
    return session;
}

pub fn closeSession(session: ?*anyopaque) void {
    if (session) |s| _ = WinHttpCloseHandle(s);
}

pub fn fetch(alloc: std.mem.Allocator, url: []const u8, opts: Options) !Response {
    const session = try openSession(opts);
    defer closeSession(session);
    return fetchOnSession(alloc, session, url, opts);
}

/// 在**既有会话**上抓一次（并发抓的主力路径）。会话的 timeout 在 openSession 里已设好。
pub fn fetchOnSession(alloc: std.mem.Allocator, session_in: ?*anyopaque, url: []const u8, opts: Options) !Response {
    const u = try parseUrl(url);

    const agent = try std.unicode.utf8ToUtf16LeAllocZ(alloc, opts.user_agent);
    defer alloc.free(agent);
    const host_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, u.host);
    defer alloc.free(host_w);
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, u.path);
    defer alloc.free(path_w);

    const session = session_in;
    const conn = WinHttpConnect(session, host_w.ptr, u.port, 0) orelse {
        last_error = GetLastError();
        return error.HttpConnectFailed;
    };
    defer _ = WinHttpCloseHandle(conn);

    const verb = std.unicode.utf8ToUtf16LeStringLiteral("GET");
    const req = WinHttpOpenRequest(
        conn,
        verb,
        path_w.ptr,
        null,
        null,
        null,
        if (u.secure) WINHTTP_FLAG_SECURE else 0,
    ) orelse {
        last_error = GetLastError();
        return error.HttpOpenRequestFailed;
    };
    defer _ = WinHttpCloseHandle(req);

    // 显式要求 identity：WinHTTP 不会替我们解 gzip。
    // dwHeadersLength 在 WinHttpSendRequestW 里是**字符数**，不是字节数；
    // 传字节数会让它读过缓冲区尾巴，直接 ERROR_INVALID_PARAMETER(87)。
    // 缓冲区自带 NUL，所以传 0xFFFFFFFF 让它自己算，最稳。
    const headers = std.unicode.utf8ToUtf16LeStringLiteral("Accept-Encoding: identity\r\n");
    if (WinHttpSendRequest(req, headers.ptr, 0xFFFFFFFF, null, 0, 0, 0) == 0) {
        last_error = GetLastError();
        return error.HttpSendFailed;
    }
    if (WinHttpReceiveResponse(req, null) == 0) {
        last_error = GetLastError();
        return error.HttpReceiveFailed;
    }

    var status: u32 = 0;
    var slen: u32 = @sizeOf(u32);
    var sidx: u32 = 0;
    if (WinHttpQueryHeaders(
        req,
        WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
        null,
        &status,
        &slen,
        &sidx,
    ) == 0) {
        last_error = GetLastError();
        return error.HttpQueryStatusFailed;
    }

    var ct_buf: [512]u16 = undefined;
    var ct_len: u32 = @intCast(ct_buf.len * 2);
    var ct_idx: u32 = 0;
    var ct_slice: []const u8 = "";
    var ct_owned: ?[]u8 = null;
    if (WinHttpQueryHeaders(req, WINHTTP_QUERY_CONTENT_TYPE, null, &ct_buf, &ct_len, &ct_idx) != 0) {
        const units = ct_len / 2;
        if (units > 0) {
            ct_owned = std.unicode.utf16LeToUtf8Alloc(alloc, ct_buf[0..units]) catch null;
            if (ct_owned) |s| ct_slice = s;
        }
    }
    defer if (ct_owned) |s| alloc.free(s);

    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(alloc);
    var chunk: [64 * 1024]u8 = undefined;
    const t_start: u64 = GetTickCount64();
    while (true) {
        var got: u32 = 0;
        if (WinHttpReadData(req, &chunk, chunk.len, &got) == 0) {
            last_error = GetLastError();
            return error.HttpReadFailed;
        }
        if (got == 0) break;
        // 墙钟总预算：滴流式对端（或经代理的坏链路）不能靠 per-recv 上限关住
        if (opts.total_ms > 0 and GetTickCount64() - t_start > opts.total_ms) {
            return error.HttpTimeout;
        }
        if (list.items.len + got > opts.max_bytes) return error.BodyTooLarge;
        try list.appendSlice(alloc, chunk[0..got]);
    }

    var mime_buf: [128]u8 = undefined;
    const mime = mimeOf(ct_slice, &mime_buf);
    var cs_buf: [64]u8 = undefined;
    const cs = charsetOf(ct_slice, &cs_buf);

    const bytes = try list.toOwnedSlice(alloc);
    errdefer alloc.free(bytes);
    return .{
        .alloc = alloc,
        .bytes = bytes,
        .status = status,
        .content_type = try alloc.dupe(u8, mime),
        .charset = try alloc.dupe(u8, cs),
    };
}

test "URL 解析：https 默认 443、路径补 /" {
    const u = try parseUrl("https://example.com");
    try std.testing.expect(u.secure);
    try std.testing.expectEqual(@as(u16, 443), u.port);
    try std.testing.expectEqualStrings("example.com", u.host);
    try std.testing.expectEqualStrings("/", u.path);
}

test "URL 解析：端口与查询串" {
    const u = try parseUrl("http://127.0.0.1:8080/a?b=c");
    try std.testing.expect(!u.secure);
    try std.testing.expectEqual(@as(u16, 8080), u.port);
    try std.testing.expectEqualStrings("/a?b=c", u.path);
}

test "URL 解析：拒绝非 http(s)" {
    try std.testing.expectError(error.UnsupportedScheme, parseUrl("ftp://x/y"));
}

test "Content-Type 拆 MIME 与 charset" {
    var mb: [64]u8 = undefined;
    var cb: [32]u8 = undefined;
    try std.testing.expectEqualStrings("text/html", mimeOf("Text/HTML; charset=GBK", &mb));
    try std.testing.expectEqualStrings("gbk", charsetOf("Text/HTML; charset=GBK", &cb));
    try std.testing.expectEqualStrings("utf-8", charsetOf("text/html;charset=\"UTF-8\"", &cb));
    try std.testing.expectEqual(@as(usize, 0), charsetOf("text/html", &cb).len);
}
