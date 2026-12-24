// SPDX-License-Identifier: GPL-3.0-or-later

//! T17-C：外链资源**预扫 + 4 路并发抓 + 页内缓存**。
//!
//! 问题：`import_css` 是 litehtml 解析到 `<link>` 时**同步**回调，所以 6 张跨域样式表就是
//! 6 次串行往返，全挡在首屏之前（必应首页实测 840 ms）。脚本则是解析完才跑，不在首屏关键路径上。
//!
//! 于是分两条路走，**这是实测决定的，不是拍脑袋**（T17-C 台账 §1）：
//!   - **样式表同步预热**：html 到手、建文档之前扫出 `<link rel~=stylesheet>`，4 路并发抓完再解析。
//!     解析期 `css_fetcher` 命中缓存 → 一次 memcpy，首屏不再等网络。
//!   - **脚本后台预热**：不在首屏关键路径上，**绝不能挡首屏**（同步预热的 js 页 ttfp 反而
//!     从 32ms 涨到 265ms，见台账）。所以丢给后台线程池去抢，解析期要到了就命中，要不到就走老路。
//!
//! 三个边界，写死在这里：
//!   - 缓存**只活一页**：`clear()` 由每页开头调用（和 CSS 预算同一时机），跨页复用是 T17-D；
//!   - 预扫**不改语义**：只扫 `link[rel~=stylesheet]` / `script[src]` / `img[src]`，不看 `srcset`，
//!     不跟 `@import`（那是解析期才知道的第二层，仍走串行，但有预算闸门兜着）；
//!   - 抓不到**不报错**：预扫只是"提前抓"，落空就让解析期按老路自己再抓一次，行为不变。
//!
//! 会话复用：4 路并发以前会让每个请求各 `WinHttpOpen` 一次（每次都要做代理配置解析，
//! 实测把 4 个请求的起跑时间拉成 200ms 的阶梯），现在每个工作线程开一个会话、整批共用。

const std = @import("std");

const css = @import("css.zig");
const http = @import("http.zig");
const url_join = @import("url_join.zig");

/// 一页最多预扫多少个地址（再多就是垃圾站，按出现顺序取前 N 个）。
/// T19-B（2026-12-22）：32 → 64。样式表与脚本/图片共用这一个额度，32 太窄：
/// 一页 40 张表时后 8 张没被预热，解析期只能同步抓，白等 RTT。真闸仍是缓存字节上限。
/// T28-C（2026-12-23）：64 → 128。必应搜索页实测 HTML 里有 98 个 <link>，64 的额度
/// 被样式表+脚本+图片分摊后只预热到 62 张表，剩下 30+ 张在解析期串行抓，
/// 每次 ~90ms，`pa: el_link` 因此吃掉 3308ms（占 create 7419ms 的 45%）。
/// 这些表合计只有 0.1MB，离 4MB 缓存上限差两个数量级，纯属额度卡死。
pub const max_urls: usize = 128;
/// 并发路数：这台机器 2 核，但抓取是纯等网络（WinHTTP 阻塞式），CPU 几乎不占。
/// T28-C（2026-12-23）实测 90 张表：4 路 1407ms / 8 路 703ms / 16 路 578~1016ms（波动）。
/// 4→8 完全线性（瓶颈是 RTT 堆叠），8→16 开始被 2 核的线程切换吞掉收益且抖动变大，
/// 所以 8 是这台机器的甜点。
pub const max_workers: usize = 8;
/// 预扫占用内存上限：超了就不再往缓存里塞（已塞的仍然可用）
pub const max_total_bytes: usize = 4 << 20;

pub const Entry = struct {
    body: []u8,
    charset: []u8,
};

/// 页内资源缓存。**线程安全**（并发抓的时候四个线程往里写）。
pub const Cache = struct {
    a: std.mem.Allocator = std.heap.page_allocator,
    mu: std.atomic.Mutex = .unlocked,
    map: std.StringHashMapUnmanaged(Entry) = .empty,
    /// 命中次数（解析期真的用上了几次）
    hits: u32 = 0,
    /// 未命中次数
    misses: u32 = 0,
    /// 预扫成功塞进来的条数
    stored: u32 = 0,
    bytes: usize = 0,

    /// 0.17 的 std.atomic.Mutex 只有 tryLock/unlock，没有阻塞 lock。
    /// 临界区只做指针级的短活，自旋比内核锁便宜（和 main.zig 的 g_mu 同一套路）。
    fn lockMu(self: *Cache) void {
        while (!self.mu.tryLock()) std.atomic.spinLoopHint();
    }

    pub fn clear(self: *Cache) void {
        self.lockMu();
        defer self.mu.unlock();
        var it = self.map.iterator();
        while (it.next()) |kv| {
            self.a.free(kv.key_ptr.*);
            self.a.free(kv.value_ptr.body);
            if (kv.value_ptr.charset.len > 0) self.a.free(kv.value_ptr.charset);
        }
        self.map.clearRetainingCapacity();
        self.bytes = 0;
        self.hits = 0;
        self.misses = 0;
        self.stored = 0;
    }

    pub fn deinit(self: *Cache) void {
        self.clear();
        self.map.deinit(self.a);
    }

    pub fn count(self: *Cache) u32 {
        self.lockMu();
        defer self.mu.unlock();
        return self.map.count();
    }

    /// 存一份副本。已存在就不动（先到的赢）。超预算就放弃。
    pub fn put(self: *Cache, url: []const u8, body: []const u8, charset: []const u8) void {
        if (url.len == 0 or body.len == 0) return;
        self.lockMu();
        defer self.mu.unlock();
        if (self.map.contains(url)) return;
        if (self.bytes + body.len > max_total_bytes) return;
        const k = self.a.dupe(u8, url) catch return;
        const b = self.a.dupe(u8, body) catch {
            self.a.free(k);
            return;
        };
        const cs = self.a.dupe(u8, charset) catch {
            self.a.free(k);
            self.a.free(b);
            return;
        };
        self.map.put(self.a, k, .{ .body = b, .charset = cs }) catch {
            self.a.free(k);
            self.a.free(b);
            self.a.free(cs);
            return;
        };
        self.bytes += b.len;
        self.stored += 1;
    }

    /// 取出原始 body（拷给调用方，缓存自己继续持有）。
    /// 返回 null = 没命中或内存不够（后者就当没命中，走网络）。
    pub fn dupBody(self: *Cache, alloc: std.mem.Allocator, url: []const u8) ?css.Fetched {
        self.lockMu();
        defer self.mu.unlock();
        const e = self.map.get(url) orelse {
            self.misses += 1;
            return null;
        };
        self.hits += 1;
        const body = alloc.dupe(u8, e.body) catch return null;
        const cs = alloc.dupe(u8, e.charset) catch {
            alloc.free(body);
            return null;
        };
        return .{ .body = body, .charset = cs };
    }
};

/// `css.Fetcher` 的包装：命中就直接给，未命中才真抓，抓到顺手存进缓存。
pub const GrabCtx = struct {
    cache: *Cache,
    inner: css.Fetcher = .{},
};

pub fn grabCached(
    ctx: ?*anyopaque,
    alloc: std.mem.Allocator,
    url: []const u8,
    max_bytes: usize,
    timeout_ms: u32,
) anyerror!css.Fetched {
    const self: *GrabCtx = @ptrCast(@alignCast(ctx orelse return error.NoPrefetchCtx));
    if (self.cache.dupBody(alloc, url)) |f| return f;
    const f = try self.inner.grab(self.inner.ctx, alloc, url, max_bytes, timeout_ms);
    self.cache.put(url, f.body, f.charset);
    return f;
}

// ---------------------------------------------------------------------------
// 预扫：只认三种标签，不用完整 HTML 解析器
// ---------------------------------------------------------------------------

const Attr = struct { name: []const u8, value: []const u8 };

fn eqi(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\x0c';
}

fn isHttpUrl(u: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(u, "http://") or std.ascii.startsWithIgnoreCase(u, "https://");
}

/// 原始文本元素（script/style/textarea/title/xmp）的内容不是 HTML：
/// 里面有 "<script src=...>" 这种**字符串**，照抄会扫出假地址（单测就抓到过）。
/// 返回 `</tag>` 之后的位置；找不到就当到文末。
fn skipRawText(html: []const u8, from: usize, tag: []const u8) usize {
    var i = from;
    while (std.mem.indexOfScalarPos(u8, html, i, '<')) |lt| {
        var j = lt + 1;
        if (j < html.len and html[j] == '/') {
            j += 1;
            var k: usize = 0;
            while (k < tag.len and j + k < html.len and std.ascii.toLower(html[j + k]) == std.ascii.toLower(tag[k])) : (k += 1) {}
            if (k == tag.len) {
                var e = j + k;
                while (e < html.len and html[e] != '>') : (e += 1) {}
                return if (e < html.len) e + 1 else html.len;
            }
        }
        i = lt + 1;
    }
    return html.len;
}

/// 扫一遍 html：
///   - `sheets`：`<link rel~=stylesheet>`（**首屏关键路径**，调用方要同步预热）
///   - `rest`：`<script src>`（不在首屏关键路径，调用方放后台；`<img>` 不扫，理由见下）
/// 两张表都按出现顺序、已去重（`seen` 由调用方持有并释放）、各限 `max_urls` 条。
pub fn scan(
    alloc: std.mem.Allocator,
    html: []const u8,
    base: []const u8,
    seen: *std.StringHashMapUnmanaged(void),
    sheets: *std.ArrayListUnmanaged([]u8),
    rest: *std.ArrayListUnmanaged([]u8),
) void {
    if (base.len == 0) return;
    var i: usize = 0;
    var attrs: [8]Attr = undefined;
    while (i < html.len) {
        const lt = std.mem.indexOfScalarPos(u8, html, i, '<') orelse return;
        i = lt + 1;
        if (i >= html.len) return;
        if (html[i] == '!' or html[i] == '?' or html[i] == '/') continue;
        const t0 = i;
        while (i < html.len and (std.ascii.isAlphanumeric(html[i]) or html[i] == '-')) : (i += 1) {}
        const tag = html[t0..i];
        // 属性
        var na: usize = 0;
        while (i < html.len) {
            while (i < html.len and isSpace(html[i])) : (i += 1) {}
            if (i >= html.len) break;
            if (html[i] == '>') {
                i += 1;
                break;
            }
            if (html[i] == '/') {
                i += 1;
                continue;
            }
            const a0 = i;
            while (i < html.len and !isSpace(html[i]) and html[i] != '=' and html[i] != '>' and html[i] != '/') : (i += 1) {}
            const aname = html[a0..i];
            while (i < html.len and isSpace(html[i])) : (i += 1) {}
            var aval: []const u8 = "";
            if (i < html.len and html[i] == '=') {
                i += 1;
                while (i < html.len and isSpace(html[i])) : (i += 1) {}
                if (i < html.len and (html[i] == '"' or html[i] == '\'')) {
                    const q = html[i];
                    i += 1;
                    const v0 = i;
                    while (i < html.len and html[i] != q) : (i += 1) {}
                    aval = html[v0..i];
                    if (i < html.len) i += 1;
                } else {
                    const v0 = i;
                    while (i < html.len and !isSpace(html[i]) and html[i] != '>') : (i += 1) {}
                    aval = html[v0..i];
                }
            }
            if (na < attrs.len and aname.len > 0) {
                attrs[na] = .{ .name = aname, .value = aval };
                na += 1;
            }
        }

        var want: ?[]const u8 = null;
        var is_sheet = false;
        if (eqi(tag, "link")) {
            var rel_ok = false;
            var href: []const u8 = "";
            for (attrs[0..na]) |a| {
                if (eqi(a.name, "rel")) {
                    // rel 可能是 "stylesheet" / "preload stylesheet" / "alternate stylesheet"
                    var it = std.mem.tokenizeAny(u8, a.value, " \t\n\r");
                    while (it.next()) |tok| {
                        if (eqi(tok, "stylesheet")) rel_ok = true;
                    }
                } else if (eqi(a.name, "href")) href = a.value;
            }
            if (rel_ok and href.len > 0) {
                want = href;
                is_sheet = true;
            }
        } else if (eqi(tag, "script")) {
            for (attrs[0..na]) |a| {
                if (eqi(a.name, "src") and a.value.len > 0) want = a.value;
            }
        }
        // 注意：**不扫 <img>**。图片有独立 LRU + 异步解码（T16-B/C），不是解析阻塞项，
        // 预扫了也没人从这份缓存里取 —— 白抓网络、白占内存。真要顺手，得先给 img_fetcher 接线。

        // script/style/textarea/title/xmp 的正文不是 HTML，必须先跳过再继续扫
        const raw_text_tag = eqi(tag, "script") or eqi(tag, "style") or eqi(tag, "textarea") or
            eqi(tag, "title") or eqi(tag, "xmp");
        const raw = want orelse {
            if (raw_text_tag) i = skipRawText(html, i, tag);
            continue;
        };
        if (raw.len == 0 or raw[0] == '#' or std.ascii.startsWithIgnoreCase(raw, "data:")) {
            if (raw_text_tag) i = skipRawText(html, i, tag);
            continue;
        }

        var abs_buf: [1024]u8 = undefined;
        const abs: []const u8 = if (url_join.hasScheme(raw))
            raw
        else
            (url_join.join(&abs_buf, base, raw) orelse continue);
        if (!isHttpUrl(abs)) continue;
        if (seen.contains(abs)) continue;
        const key = alloc.dupe(u8, abs) catch continue;
        seen.put(alloc, key, {}) catch {
            alloc.free(key);
            continue;
        };
        const u = alloc.dupe(u8, abs) catch continue;
        const list = if (is_sheet) sheets else rest;
        list.append(alloc, u) catch {
            alloc.free(u);
            continue;
        };
        if (sheets.items.len + rest.items.len >= max_urls) return;
    }
}

// ---------------------------------------------------------------------------
// 并发抓（每个工作线程一个 WinHTTP 会话，整批复用）
// ---------------------------------------------------------------------------

const Warmer = struct {
    urls: []const []const u8,
    cache: *Cache,
    idx: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    max_bytes: usize = 512 << 10,
    timeout_ms: u32 = 4000,
    ok: u32 = 0,
    fail: u32 = 0,
    first_err: i32 = 0,
    /// 第一个失败的错误名。`first_err` 那个整数是 @intFromError 的编码，
    /// 跨编译会变、也没法反查，只打数字等于让人猜（2026-12-23 就因为
    /// `err=202` 猜了半天）。这里直接留名字，日志里一眼看出是 BodyTooLarge 还是 HttpStatus。
    first_err_name: []const u8 = "",

    fn run(self: *Warmer) void {
        const session = http.openSession(.{ .timeout_ms = self.timeout_ms, .max_bytes = self.max_bytes }) catch null;
        defer http.closeSession(session);
        while (true) {
            const i = self.idx.fetchAdd(1, .monotonic);
            if (i >= self.urls.len) return;
            const u = self.urls[i];
            const f = css.grabSession(session, self.cache.a, u, self.max_bytes, self.timeout_ms) catch |e| {
                self.fail += 1;
                if (self.first_err == 0) self.first_err = @intFromError(e);
                if (self.first_err_name.len == 0) self.first_err_name = @errorName(e);
                continue;
            };
            // 缓存自己留副本，这里把抓来的那份还掉
            self.cache.put(u, f.body, f.charset);
            self.cache.a.free(f.body);
            if (f.charset.len > 0) self.cache.a.free(f.charset);
            self.ok += 1;
        }
    }
};

pub const WarmStat = struct { urls: usize = 0, threads: usize = 0, ok: u32 = 0, fail: u32 = 0, ms: i64 = 0, first_err: i32 = 0, first_err_name: []const u8 = "" };

fn runPool(w: *Warmer, want_in: usize) usize {
    const want = @min(@max(want_in, 1), @min(max_workers, w.urls.len));
    var threads: [max_workers]std.Thread = undefined;
    var started: usize = 0;
    while (started < want) : (started += 1) {
        threads[started] = std.Thread.spawn(.{}, Warmer.run, .{w}) catch break;
    }
    if (started == 0) {
        // 起不了线程就跑单线程，功能不能因此消失
        w.run();
        return 1;
    }
    for (threads[0..started]) |t| t.join();
    return started;
}

/// 并发预热一批地址。**阻塞**到全部抓完（或失败），返回统计。首屏关键路径专用。
pub fn warm(cache: *Cache, urls: []const []const u8, max_bytes: usize, timeout_ms: u32, workers: usize) WarmStat {
    var st = WarmStat{ .urls = urls.len };
    if (urls.len == 0) return st;
    const t0 = css.nowMs();
    var w = Warmer{ .urls = urls, .cache = cache, .max_bytes = max_bytes, .timeout_ms = timeout_ms };
    st.threads = runPool(&w, workers);
    st.ok = w.ok;
    st.fail = w.fail;
    st.first_err = w.first_err;
    st.first_err_name = w.first_err_name;
    st.ms = css.nowMs() - t0;
    return st;
}

/// 后台预热：**不阻塞**，解析继续跑；调用方在换页/退出前用 `join()` 收尾。
/// 存在的意义：脚本与图片不在首屏关键路径上，同步等它们只会把 ttfp 拉长（实测 +233ms）。
pub const Job = struct {
    a: std.mem.Allocator,
    warmer: Warmer,
    buf: []u8 = &.{},
    urls: [][]const u8 = &.{},
    threads: []std.Thread = &.{},

    pub fn join(self: *Job) void {
        for (self.threads) |t| t.join();
        const a = self.a;
        a.free(self.threads);
        a.free(self.urls);
        a.free(self.buf);
        a.destroy(self);
    }
};

/// 起一批后台抓取。返回的 Job 必须由调用方 `join()`（否则缓存被释放时线程还在写）。
pub fn startBackground(cache: *Cache, urls: []const []const u8, max_bytes: usize, timeout_ms: u32, workers: usize) ?*Job {
    if (urls.len == 0) return null;
    const a = std.heap.page_allocator;
    const job = a.create(Job) catch return null;
    job.* = .{ .a = a, .warmer = .{ .urls = &.{}, .cache = cache, .max_bytes = max_bytes, .timeout_ms = timeout_ms } };

    var total: usize = 0;
    for (urls) |u| total += u.len;
    job.buf = a.alloc(u8, total) catch {
        a.destroy(job);
        return null;
    };
    job.urls = a.alloc([]const u8, urls.len) catch {
        a.free(job.buf);
        a.destroy(job);
        return null;
    };
    var off: usize = 0;
    for (urls, 0..) |u, k| {
        @memcpy(job.buf[off .. off + u.len], u);
        job.urls[k] = job.buf[off .. off + u.len];
        off += u.len;
    }
    job.warmer.urls = job.urls;

    const want = @min(@max(workers, 1), @min(max_workers, urls.len));
    job.threads = a.alloc(std.Thread, want) catch {
        a.free(job.urls);
        a.free(job.buf);
        a.destroy(job);
        return null;
    };
    var started: usize = 0;
    while (started < want) : (started += 1) {
        job.threads[started] = std.Thread.spawn(.{}, Warmer.run, .{&job.warmer}) catch break;
    }
    if (started == 0) {
        // 起不了线程就当场同步跑完，语义不变（只是不再"后台"）
        job.warmer.run();
        a.free(job.threads);
        a.free(job.urls);
        a.free(job.buf);
        a.destroy(job);
        return null;
    }
    if (started < job.threads.len) job.threads = job.threads[0..started];
    return job;
}

// ---------------------------------------------------------------------------
// 单测：扫描器 + 缓存（不联网）
// ---------------------------------------------------------------------------

const Lists = struct {
    sheets: std.ArrayListUnmanaged([]u8) = .empty,
    rest: std.ArrayListUnmanaged([]u8) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn deinit(self: *Lists, a: std.mem.Allocator) void {
        for (self.sheets.items) |u| a.free(u);
        for (self.rest.items) |u| a.free(u);
        self.sheets.deinit(a);
        self.rest.deinit(a);
        var it = self.seen.keyIterator();
        while (it.next()) |k| a.free(k.*);
        self.seen.deinit(a);
    }
};

test "扫描：样式表进 sheets、脚本与图片进 rest，相对地址按 base 拼绝对，重复只留一次" {
    const a = std.testing.allocator;
    const html =
        \\<html><head>
        \\<link rel="stylesheet" href="/a.css">
        \\<link rel='alternate stylesheet' href='b.css'>
        \\<link rel="icon" href="/favicon.ico">
        \\<script src="https://cdn.example.com/x.js"></script>
        \\<script>var inline = "<script src='nope.js'>";</script>
        \\<style>/* <link rel="stylesheet" href="/fake.css"> */ p{color:red}</style>
        \\</head><body><img src="pic.png"><img src="/a.css"></body></html>
    ;
    var L = Lists{};
    defer L.deinit(a);
    scan(a, html, "http://h.test/dir/page.html", &L.seen, &L.sheets, &L.rest);

    try std.testing.expectEqual(@as(usize, 2), L.sheets.items.len);
    try std.testing.expectEqualStrings("http://h.test/a.css", L.sheets.items[0]);
    try std.testing.expectEqualStrings("http://h.test/dir/b.css", L.sheets.items[1]);
    try std.testing.expectEqual(@as(usize, 1), L.rest.items.len);
    try std.testing.expectEqualStrings("https://cdn.example.com/x.js", L.rest.items[0]);
}

test "扫描：data: 与 # 与没有 base 一律不扫" {
    const a = std.testing.allocator;
    const html = "<img src=\"data:image/png;base64,AAA\"><a href=\"#x\"></a><script src=\"/s.js\"></script>";
    var L = Lists{};
    defer L.deinit(a);
    scan(a, html, "", &L.seen, &L.sheets, &L.rest);
    try std.testing.expectEqual(@as(usize, 0), L.sheets.items.len + L.rest.items.len);
    scan(a, html, "http://h.test/p.html", &L.seen, &L.sheets, &L.rest);
    try std.testing.expectEqual(@as(usize, 0), L.sheets.items.len);
    try std.testing.expectEqual(@as(usize, 1), L.rest.items.len);
    try std.testing.expectEqualStrings("http://h.test/s.js", L.rest.items[0]);
}

test "缓存：put/dupBody/clear 的计数与所有权" {
    var c = Cache{ .a = std.testing.allocator };
    defer c.deinit();

    c.put("http://h/a.css", "body-a", "utf-8");
    c.put("http://h/a.css", "body-ignored", "");
    try std.testing.expectEqual(@as(u32, 1), c.count());

    const f = c.dupBody(std.testing.allocator, "http://h/a.css") orelse return error.ShouldHit;
    defer {
        std.testing.allocator.free(f.body);
        std.testing.allocator.free(f.charset);
    }
    try std.testing.expectEqualStrings("body-a", f.body);
    try std.testing.expectEqual(@as(u32, 1), c.hits);

    try std.testing.expect(c.dupBody(std.testing.allocator, "http://h/b.css") == null);
    try std.testing.expectEqual(@as(u32, 1), c.misses);

    c.clear();
    try std.testing.expectEqual(@as(u32, 0), c.count());
    try std.testing.expectEqual(@as(u32, 0), c.hits);
}
