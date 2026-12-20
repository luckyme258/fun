// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! T4：DrawList —— CPU 侧的绘制列表，把「一个矩形一次 Draw」泛化成可批处理的图元流。
//!
//! 三个设计决定（都是为了让 T2 的字形、T5 的图片能直接挂进来）：
//!
//!  1. **形状参数跟顶点走**。每个顶点自带 local / half / radius / border，圆角与边框
//!     在像素着色器里用 SDF 算，CPU 永远只发 6 个顶点。好处：圆角不掉三角形数量，
//!     边缘还能拿 SDF 白送 1px 抗锯齿（不需要 MSAA，老核显也吃得住）。
//!  2. **裁剪走 scissor**。D3D11 的 scissor 是轴对齐整数矩形，跟 CSS overflow:hidden
//!     的语义天然一致；一次裁剪切换 = 一个新批次（Span），提交时按 Span 逐个设
//!     scissor 再 Draw，不需要额外着色器分支。
//!  3. **不依赖 D3D11**。这个文件只吃 std，`zig build test` 就能测，不用起设备。
//!
//! 像素坐标系：左上原点、y 向下、右下开区间。NDC 换算在 append 顶点时一次做完。

const std = @import("std");

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub fn toF32(self: Color) [4]f32 {
        return .{
            @as(f32, @floatFromInt(self.r)) / 255.0,
            @as(f32, @floatFromInt(self.g)) / 255.0,
            @as(f32, @floatFromInt(self.b)) / 255.0,
            @as(f32, @floatFromInt(self.a)) / 255.0,
        };
    }
};

/// 像素矩形（f32，允许半像素；裁剪时再取整到 scissor）
pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn right(self: Rect) f32 {
        return self.x + self.w;
    }
    pub fn bottom(self: Rect) f32 {
        return self.y + self.h;
    }
    pub fn isEmpty(self: Rect) bool {
        return !(self.w > 0.0) or !(self.h > 0.0);
    }

    /// 交集；不相交时返回空矩形（w/h <= 0），调用方用 isEmpty 判。
    pub fn intersect(self: Rect, other: Rect) Rect {
        const x0 = @max(self.x, other.x);
        const y0 = @max(self.y, other.y);
        const x1 = @min(self.right(), other.right());
        const y1 = @min(self.bottom(), other.bottom());
        if (x1 <= x0 or y1 <= y0)
            return .{ .x = x0, .y = y0, .w = 0.0, .h = 0.0 };
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }
};

/// 整数裁剪矩形，直接对应 D3D11_RECT（提交时转 dx.Rect）
pub const Clip = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
};

/// 顶点布局（stride 60，全 f32）：
///   pos   @0   像素→NDC 后的裁剪空间坐标
///   col   @8   RGBA
///   local @24  相对形状中心的像素偏移（y 向下，SDF 靠 abs 抹掉方向）
///   half  @32  形状半宽半高
///   radius@40  圆角半径（px）
///   border@44  边框宽度（px），0 = 实心填充
///   uv    @48  图集坐标（仅 mode=1 的字形图元用）
///   mode  @56  0 = SDF 形状，1 = 纹理采样（字形）
pub const Vertex = extern struct {
    pos: [2]f32,
    col: [4]f32,
    local: [2]f32,
    half: [2]f32,
    radius: f32,
    border: f32,
    uv: [2]f32,
    mode: f32,
};

/// 一个批次：同一裁剪矩形 + 同一张贴图下的一段连续顶点。
/// 贴图变化也必须切批（一次 Draw 只能绑一个 SRV 槽 0）。
pub const Span = struct {
    clip: Clip,
    tex: u32 = 0,
    start: u32,
    count: u32,
};

pub const max_clip_depth = 16;

pub const DrawList = struct {
    width: u32,
    height: u32,
    clear_color: Color = .{ .r = 0, .g = 0, .b = 0 },
    verts: std.ArrayList(Vertex) = .empty,
    spans: std.ArrayList(Span) = .empty,
    clip_stack: [max_clip_depth]Rect = undefined,
    clip_depth: usize = 0,
    /// 当前要绑的贴图 id（0 = 字形图集，1.. = 图片；具体映射由 Renderer 维护）
    cur_tex: u32 = 0,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, width: u32, height: u32) DrawList {
        return .{ .width = width, .height = height, .alloc = alloc };
    }

    pub fn deinit(self: *DrawList) void {
        self.verts.deinit(self.alloc);
        self.spans.deinit(self.alloc);
    }

    /// 开始新的一帧：清空图元、复位裁剪栈，只留清屏色
    pub fn reset(self: *DrawList, clear_color: Color) void {
        self.verts.clearRetainingCapacity();
        self.spans.clearRetainingCapacity();
        self.clip_depth = 0;
        self.cur_tex = 0;
        self.clear_color = clear_color;
    }

    /// 切换后续图元用的贴图（同一裁剪下换图会切一个新批次）
    pub fn setTexture(self: *DrawList, id: u32) void {
        self.cur_tex = id;
    }

    // ---- 统计（验收时要打数字，不靠肉眼）---------------------------------
    pub fn shapeCount(self: *const DrawList) usize {
        return self.verts.items.len / 6;
    }
    pub fn batchCount(self: *const DrawList) usize {
        return self.spans.items.len;
    }
    pub fn clipDepth(self: *const DrawList) usize {
        return self.clip_depth;
    }

    // ---- 裁剪栈 ----------------------------------------------------------
    pub fn clipRect(self: *const DrawList) Rect {
        if (self.clip_depth == 0) {
            return .{
                .x = 0,
                .y = 0,
                .w = @floatFromInt(self.width),
                .h = @floatFromInt(self.height),
            };
        }
        return self.clip_stack[self.clip_depth - 1];
    }

    /// 压栈时与当前裁剪求交（跟浏览器一样：父级 overflow 先把子级切掉一半，
    /// 子级再 push 只能更小，不会变大）
    pub fn pushClip(self: *DrawList, r: Rect) void {
        if (self.clip_depth >= max_clip_depth) return;
        const hit = self.clipRect().intersect(r);
        self.clip_stack[self.clip_depth] = hit;
        self.clip_depth += 1;
    }

    pub fn pushClipRect(self: *DrawList, x: f32, y: f32, w: f32, h: f32) void {
        self.pushClip(.{ .x = x, .y = y, .w = w, .h = h });
    }

    pub fn popClip(self: *DrawList) void {
        if (self.clip_depth > 0) self.clip_depth -= 1;
    }

    // ---- 图元 ------------------------------------------------------------
    pub fn fillRect(self: *DrawList, x: f32, y: f32, w: f32, h: f32, c: Color) !void {
        try self.emit(x + w * 0.5, y + h * 0.5, w * 0.5, h * 0.5, 0.0, 0.0, c);
    }

    pub fn fillRoundRect(self: *DrawList, x: f32, y: f32, w: f32, h: f32, radius: f32, c: Color) !void {
        try self.emit(x + w * 0.5, y + h * 0.5, w * 0.5, h * 0.5, radius, 0.0, c);
    }

    /// 边框：沿形状边缘向内 t 像素的一条环带（CSS border 就是向内画的）
    pub fn strokeRoundRect(self: *DrawList, x: f32, y: f32, w: f32, h: f32, radius: f32, thickness: f32, c: Color) !void {
        if (!(thickness > 0.0)) return;
        const hw = w * 0.5;
        const hh = h * 0.5;
        const t = @min(thickness, @min(hw, hh));
        try self.emit(x + hw, y + hh, hw, hh, radius, t, c);
    }

    /// 字形图元：把图集里的一块 R8 覆盖度按 `c` 上色铺到这个矩形上（mode = 1）。
    /// 坐标是像素、左上原点；uv 是图集归一化坐标。
    ///
    /// 落点对齐整像素：图集里只有一份（单相位）光栅结果，如果四边形落在小数坐标上，
    /// 双线性采样会把边缘再插值一遍——表现就是字发软、个别笔画一亮一暗。
    /// 取整后 1 纹素 = 1 像素，采样点在纹素中心，锐度回到光栅时的水平。
    /// 代价是笔位有 ≤0.5px 的量化误差（长行最多差半像素），肉眼不可见；
    /// 真要消除它得上分相位缓存（每字形 4 份），那是后面的优化，不是正确性。
    pub fn drawGlyphQuad(
        self: *DrawList,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        uv0: [2]f32,
        uv1: [2]f32,
        c: Color,
    ) !void {
        const gx = @round(x);
        const gy = @round(y);
        try self.emitEx(gx + w * 0.5, gy + h * 0.5, w * 0.5, h * 0.5, 0, 0, uv0, uv1, 1.0, c);
    }

    /// 图片图元：把贴图（id 由 setTexture 指定）的 uv 区域铺到这个矩形上（mode = 2）。
    /// 跟字形不同，这里采样的是 BGRA 全彩 + alpha，颜色直接来自纹理，顶点色只做乘算
    /// （这样以后做 hover 遮罩/半透明图片不用改管线）。
    /// 不取整：图片本来就要缩放，取整只会让缩放比例失真。
    pub fn drawImage(
        self: *DrawList,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        uv0: [2]f32,
        uv1: [2]f32,
        tint: Color,
    ) !void {
        try self.emitEx(x + w * 0.5, y + h * 0.5, w * 0.5, h * 0.5, 0, 0, uv0, uv1, 2.0, tint);
    }

    // ---- 内部 ------------------------------------------------------------
    fn clipOf(self: *const DrawList, r: Rect) Clip {
        // 往外取整：裁剪区的右/下边界按 ceil，保证「半像素的裁剪边」不会漏一行
        const l: i32 = @intFromFloat(@floor(r.x));
        const t: i32 = @intFromFloat(@floor(r.y));
        const rr: i32 = @intFromFloat(@ceil(r.right()));
        const bb: i32 = @intFromFloat(@ceil(r.bottom()));
        const w: i32 = @intCast(self.width);
        const h: i32 = @intCast(self.height);
        return .{
            .left = std.math.clamp(l, 0, w),
            .top = std.math.clamp(t, 0, h),
            .right = std.math.clamp(rr, 0, w),
            .bottom = std.math.clamp(bb, 0, h),
        };
    }

    fn sameClip(a: Clip, b: Clip) bool {
        return a.left == b.left and a.top == b.top and a.right == b.right and a.bottom == b.bottom;
    }

    /// 发一个形状：永远 6 个顶点（两个三角形），形状差异全在顶点属性里
    fn emit(self: *DrawList, cx: f32, cy: f32, hw: f32, hh: f32, radius: f32, border: f32, c: Color) !void {
        try self.emitEx(cx, cy, hw, hh, radius, border, .{ 0, 0 }, .{ 0, 0 }, 0.0, c);
    }

    fn emitEx(
        self: *DrawList,
        cx: f32,
        cy: f32,
        hw: f32,
        hh: f32,
        radius: f32,
        border: f32,
        uv0: [2]f32,
        uv1: [2]f32,
        mode: f32,
        c: Color,
    ) !void {
        // `!(x > 0)` 顺带挡掉 NaN
        if (!(hw > 0.0) or !(hh > 0.0)) return;

        const clip = self.clipRect();
        if (clip.isEmpty()) return;
        // 完全在裁剪区外就不进顶点流（省 Draw，也免得脏批次）
        if (cx + hw <= clip.x or cx - hw >= clip.right()) return;
        if (cy + hh <= clip.y or cy - hh >= clip.bottom()) return;

        const sc = self.clipOf(clip);
        if (sc.right <= sc.left or sc.bottom <= sc.top) return;

        const need_new_span = self.spans.items.len == 0 or
            !sameClip(self.spans.items[self.spans.items.len - 1].clip, sc) or
            self.spans.items[self.spans.items.len - 1].tex != self.cur_tex;
        if (need_new_span) {
            try self.spans.append(self.alloc, .{
                .clip = sc,
                .tex = self.cur_tex,
                .start = @intCast(self.verts.items.len),
                .count = 0,
            });
        }

        // 形状：四边形外扩 1px（SDF 在边缘 1px 内做过渡，不外扩会把抗锯齿边切掉）。
        // 字形（mode=1）：不扩，四边形严格贴合图集块，靠线性采样对齐纹素。
        const pad: f32 = if (mode > 0.5) 0.0 else 1.0;
        const ex = hw + pad;
        const ey = hh + pad;
        const r = @min(radius, @min(hw, hh));
        const col = c.toF32();
        const W: f32 = @floatFromInt(self.width);
        const H: f32 = @floatFromInt(self.height);

        const xs = [4]f32{ cx - ex, cx + ex, cx + ex, cx - ex };
        const ys = [4]f32{ cy - ey, cy - ey, cy + ey, cy + ey };
        // 与 xs/ys 对应的 uv 角
        const us = [4]f32{ uv0[0], uv1[0], uv1[0], uv0[0] };
        const vs = [4]f32{ uv0[1], uv0[1], uv1[1], uv1[1] };
        const order = [6]u8{ 0, 1, 2, 0, 2, 3 };

        try self.verts.ensureUnusedCapacity(self.alloc, 6);
        for (order) |i| {
            const px = xs[i];
            const py = ys[i];
            self.verts.appendAssumeCapacity(.{
                .pos = .{ px / W * 2.0 - 1.0, 1.0 - py / H * 2.0 },
                .col = col,
                .local = .{ px - cx, py - cy },
                .half = .{ hw, hh },
                .radius = r,
                .border = border,
                .uv = .{ us[i], vs[i] },
                .mode = mode,
            });
        }
        self.spans.items[self.spans.items.len - 1].count += 6;
    }
};
