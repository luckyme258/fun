//! T3：D3D11 离屏渲染器。不开窗口，只做「渲染到纹理 → 读回 CPU → 存盘」。
//!
//! 为什么先离屏：窗口一进来就同时引入消息循环、DPI、交换链 resize、垂直同步、
//! 驱动行为一堆变量，画面不对时无法二分。离屏只有一个变量——像素对不对。
//!
//! 能力边界（刻意的，别在这里长胖）：
//!   有：建设备（硬件优先、WARP 兜底）、清屏、填实心矩形、读回像素、存 BMP
//!   没有：交换链 / 窗口 / 纹理采样 / 混合 / 圆角 / 字形 / 脏区
//! 后面 T4 会把「矩形」泛化成 DrawList 原语，T2 接 DirectWrite，T7 接窗口。

const std = @import("std");
const dx = @import("dx.zig");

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

/// 顶点：像素空间直接给 NDC（CPU 换算，省掉常量缓冲）
const Vertex = extern struct {
    pos: [2]f32,
    col: [4]f32,
};

const max_verts = 6; // 一个矩形 = 两个三角形

const shader_src =
    \\struct VSIn  { float2 pos : POSITION; float4 col : COLOR; };
    \\struct VSOut { float4 pos : SV_POSITION; float4 col : COLOR; };
    \\VSOut vs_main(VSIn i) { VSOut o; o.pos = float4(i.pos, 0.0, 1.0); o.col = i.col; return o; }
    \\float4 ps_main(VSOut i) : SV_TARGET { return i.col; }
;

pub const Renderer = struct {
    width: u32,
    height: u32,
    device: *dx.Device,
    ctx: *dx.Context,
    rt: *dx.Texture2D,
    rtv: *dx.RenderTargetView,
    staging: *dx.Texture2D,
    vs: *dx.VertexShader,
    ps: *dx.PixelShader,
    layout: *dx.InputLayout,
    vb: *dx.Buffer,
    rs: *dx.RasterizerState,
    /// 实际拿到的驱动类型（1=硬件 5=WARP）与特性级别，供报告用
    driver_type: u32,
    feature_level: u32,

    pub fn init(width: u32, height: u32) !Renderer {
        var device: ?*dx.Device = null;
        var ctx: ?*dx.Context = null;
        var fl: u32 = 0;

        const levels = [_]u32{ dx.D3D_FEATURE_LEVEL_11_0, dx.D3D_FEATURE_LEVEL_10_1, dx.D3D_FEATURE_LEVEL_10_0 };

        // 先硬件，失败再 WARP。老核显（HD 7480D）驱动偶尔不给面子，必须留兜底。
        var hr = dx.D3D11CreateDevice(
            null,
            dx.D3D_DRIVER_TYPE_HARDWARE,
            null,
            0,
            &levels,
            levels.len,
            dx.D3D11_SDK_VERSION,
            &device,
            &fl,
            &ctx,
        );
        var driver: u32 = dx.D3D_DRIVER_TYPE_HARDWARE;
        if (!dx.succeeded(hr) or device == null or ctx == null) {
            std.debug.print("[gfx] 硬件设备失败 hr=0x{X:0>8}，退 WARP\n", .{@as(u32, @bitCast(hr))});
            device = null;
            ctx = null;
            fl = 0;
            hr = dx.D3D11CreateDevice(
                null,
                dx.D3D_DRIVER_TYPE_WARP,
                null,
                0,
                &levels,
                levels.len,
                dx.D3D11_SDK_VERSION,
                &device,
                &fl,
                &ctx,
            );
            driver = dx.D3D_DRIVER_TYPE_WARP;
            if (!dx.succeeded(hr) or device == null or ctx == null) {
                return error.DeviceCreateFailed;
            }
        }

        // 渲染目标纹理
        var rt: ?*dx.Texture2D = null;
        const rt_desc = dx.Texture2DDesc{
            .width = width,
            .height = height,
            .mip_levels = 1,
            .array_size = 1,
            .format = dx.DXGI_FORMAT_R8G8B8A8_UNORM,
            .sample_count = 1,
            .sample_quality = 0,
            .usage = dx.D3D11_USAGE_DEFAULT,
            .bind_flags = dx.D3D11_BIND_RENDER_TARGET,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        if (!dx.succeeded(device.?.vtbl.CreateTexture2D(device.?, &rt_desc, null, &rt)) or rt == null)
            return error.TextureCreateFailed;
        // 用纹理创建 RTV
        var rtv: ?*dx.RenderTargetView = null;
        if (!dx.succeeded(device.?.vtbl.CreateRenderTargetView(device.?, @ptrCast(rt.?), null, &rtv)) or rtv == null)
            return error.RtvCreateFailed;

        // 读回用的 staging 纹理
        var staging: ?*dx.Texture2D = null;
        const st_desc = dx.Texture2DDesc{
            .width = width,
            .height = height,
            .mip_levels = 1,
            .array_size = 1,
            .format = dx.DXGI_FORMAT_R8G8B8A8_UNORM,
            .sample_count = 1,
            .sample_quality = 0,
            .usage = dx.D3D11_USAGE_STAGING,
            .bind_flags = 0,
            .cpu_access_flags = dx.D3D11_CPU_ACCESS_READ,
            .misc_flags = 0,
        };
        if (!dx.succeeded(device.?.vtbl.CreateTexture2D(device.?, &st_desc, null, &staging)) or staging == null)
            return error.TextureCreateFailed;

        // 着色器
        const vs_blob = dx.compileBlob(shader_src, "vs_main", "vs_4_0") orelse return error.ShaderCompileFailed;
        defer vs_blob.release();
        const ps_blob = dx.compileBlob(shader_src, "ps_main", "ps_4_0") orelse return error.ShaderCompileFailed;
        defer ps_blob.release();

        var vs: ?*dx.VertexShader = null;
        if (!dx.succeeded(device.?.vtbl.CreateVertexShader(device.?, vs_blob.ptr(), vs_blob.len(), null, &vs)) or vs == null)
            return error.ShaderCreateFailed;
        var ps: ?*dx.PixelShader = null;
        if (!dx.succeeded(device.?.vtbl.CreatePixelShader(device.?, ps_blob.ptr(), ps_blob.len(), null, &ps)) or ps == null)
            return error.ShaderCreateFailed;

        // 输入布局（POSITION x2 @0，COLOR x4 @8）
        const elems = [_]dx.InputElementDesc{
            .{
                .semantic_name = "POSITION",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32G32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 0,
                .input_slot_class = dx.D3D11_INPUT_PER_VERTEX_DATA,
                .instance_data_step_rate = 0,
            },
            .{
                .semantic_name = "COLOR",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32G32B32A32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 8,
                .input_slot_class = dx.D3D11_INPUT_PER_VERTEX_DATA,
                .instance_data_step_rate = 0,
            },
        };
        var layout: ?*dx.InputLayout = null;
        if (!dx.succeeded(device.?.vtbl.CreateInputLayout(
            device.?,
            &elems,
            elems.len,
            vs_blob.ptr(),
            vs_blob.len(),
            &layout,
        )) or layout == null) return error.InputLayoutFailed;

        // 动态顶点缓冲
        var vb: ?*dx.Buffer = null;
        const vb_desc = dx.BufferDesc{
            .byte_width = @sizeOf(Vertex) * max_verts,
            .usage = dx.D3D11_USAGE_DYNAMIC,
            .bind_flags = dx.D3D11_BIND_VERTEX_BUFFER,
            .cpu_access_flags = dx.D3D11_CPU_ACCESS_WRITE,
            .misc_flags = 0,
            .structure_byte_stride = 0,
        };
        if (!dx.succeeded(device.?.vtbl.CreateBuffer(device.?, &vb_desc, null, &vb)) or vb == null)
            return error.BufferCreateFailed;

        // 光栅化状态：不剔除（矩形两个三角形绕序不敏感）、关深度裁剪
        const rs_desc = dx.RasterizerDesc{
            .fill_mode = dx.FILL_SOLID,
            .cull_mode = dx.CULL_NONE,
            .front_counter_clockwise = 0,
            .depth_bias = 0,
            .depth_bias_clamp = 0,
            .slope_scaled_depth_bias = 0,
            .depth_clip_enable = 0,
            .scissor_enable = 0,
            .multisample_enable = 0,
            .antialiased_line_enable = 0,
        };
        var rs: ?*dx.RasterizerState = null;
        if (!dx.succeeded(device.?.vtbl.CreateRasterizerState(device.?, &rs_desc, &rs)) or rs == null)
            return error.RasterizerFailed;

        return .{
            .width = width,
            .height = height,
            .device = device.?,
            .ctx = ctx.?,
            .rt = rt.?,
            .rtv = rtv.?,
            .staging = staging.?,
            .vs = vs.?,
            .ps = ps.?,
            .layout = layout.?,
            .vb = vb.?,
            .rs = rs.?,
            .driver_type = driver,
            .feature_level = fl,
        };
    }

    pub fn deinit(self: *Renderer) void {
        // 释放顺序：先放自己创建的子对象，最后放 context / device
        dx.releaseUnknown(@ptrCast(self.vb));
        dx.releaseUnknown(@ptrCast(self.layout));
        dx.releaseUnknown(@ptrCast(self.ps));
        dx.releaseUnknown(@ptrCast(self.vs));
        dx.releaseUnknown(@ptrCast(self.rs));
        dx.releaseUnknown(@ptrCast(self.staging));
        self.rtv.release();
        dx.releaseUnknown(@ptrCast(self.rt));
        self.ctx.release();
        self.device.release();
    }

    /// 清屏到某个颜色（整张渲染目标）
    pub fn clear(self: *Renderer, c: Color) void {
        const f = c.toF32();
        self.ctx.vtbl.ClearRenderTargetView(self.ctx, self.rtv, &f);
    }

    /// 填一个实心矩形。坐标是像素、左上原点、右下开区间（x+w, y+h）。
    /// 超出画布的会被裁掉（D3D 自己按视口裁），不用手动 clamp。
    pub fn fillRect(self: *Renderer, x: f32, y: f32, w: f32, h: f32, c: Color) void {
        const W: f32 = @floatFromInt(self.width);
        const H: f32 = @floatFromInt(self.height);

        // 像素 → NDC：x 向右、y 向下（屏幕坐标），NDC 的 y 向上，所以 y 要翻
        const x0 = x / W * 2.0 - 1.0;
        const x1 = (x + w) / W * 2.0 - 1.0;
        const y0 = 1.0 - y / H * 2.0;
        const y1 = 1.0 - (y + h) / H * 2.0;
        const col = c.toF32();

        const verts = [6]Vertex{
            .{ .pos = .{ x0, y0 }, .col = col },
            .{ .pos = .{ x1, y0 }, .col = col },
            .{ .pos = .{ x1, y1 }, .col = col },
            .{ .pos = .{ x0, y0 }, .col = col },
            .{ .pos = .{ x1, y1 }, .col = col },
            .{ .pos = .{ x0, y1 }, .col = col },
        };

        var mapped: dx.MappedSubresource = undefined;
        if (!dx.succeeded(self.ctx.vtbl.Map(self.ctx, @ptrCast(self.vb), 0, dx.D3D11_MAP_WRITE_DISCARD, 0, &mapped)))
            return;
        const dst: [*]Vertex = @ptrCast(@alignCast(mapped.data.?));
        @memcpy(dst[0..verts.len], verts[0..]);
        self.ctx.vtbl.UnMap(self.ctx, @ptrCast(self.vb), 0);

        // 管线上状态（每帧设一遍，别指望状态残留）
        var rtv_opt: ?*dx.RenderTargetView = self.rtv;
        self.ctx.vtbl.OMSetRenderTargets(self.ctx, 1, &rtv_opt, null);

        const vp = dx.Viewport{
            .top_left_x = 0,
            .top_left_y = 0,
            .width = W,
            .height = H,
            .min_depth = 0,
            .max_depth = 1,
        };
        self.ctx.vtbl.RSSetViewports(self.ctx, 1, &vp);
        self.ctx.vtbl.RSSetState(self.ctx, self.rs);

        const stride: u32 = @sizeOf(Vertex);
        const offset: u32 = 0;
        var vb_opt: ?*dx.Buffer = self.vb;
        self.ctx.vtbl.IASetVertexBuffers(self.ctx, 0, 1, &vb_opt, &stride, &offset);
        self.ctx.vtbl.IASetInputLayout(self.ctx, self.layout);
        self.ctx.vtbl.IASetPrimitiveTopology(self.ctx, dx.D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

        self.ctx.vtbl.VSSetShader(self.ctx, self.vs, null, 0);
        self.ctx.vtbl.PSSetShader(self.ctx, self.ps, null, 0);
        self.ctx.vtbl.Draw(self.ctx, 6, 0);
    }

    /// 把渲染目标读回 CPU。返回 RGBA8、行紧凑（pitch = width*4）的拷贝。
    /// 调用方负责 free。行跨距按 `row_pitch` 走，不能假设等于 width*4。
    pub fn readback(self: *Renderer, alloc: std.mem.Allocator) ![]u8 {
        self.ctx.vtbl.CopyResource(self.ctx, @ptrCast(self.staging), @ptrCast(self.rt));

        var mapped: dx.MappedSubresource = undefined;
        const hr = self.ctx.vtbl.Map(self.ctx, @ptrCast(self.staging), 0, dx.D3D11_MAP_READ, 0, &mapped);
        if (!dx.succeeded(hr)) return error.MapFailed;
        defer self.ctx.vtbl.UnMap(self.ctx, @ptrCast(self.staging), 0);

        const row_bytes: usize = @as(usize, self.width) * 4;
        const out = try alloc.alloc(u8, row_bytes * @as(usize, self.height));
        const src: [*]const u8 = @ptrCast(mapped.data.?);
        var yy: usize = 0;
        while (yy < self.height) : (yy += 1) {
            const s = src + yy * @as(usize, mapped.row_pitch);
            @memcpy(out[yy * row_bytes ..][0..row_bytes], s[0..row_bytes]);
        }
        return out;
    }
};

/// 取 RGBA 缓冲里某点的 4 个字节。越界返回全 0（单测用，不 panic）。
pub fn pixelAt(buf: []const u8, width: u32, x: u32, y: u32) [4]u8 {
    const off = (@as(usize, y) * @as(usize, width) + @as(usize, x)) * 4;
    if (off + 4 > buf.len) return .{ 0, 0, 0, 0 };
    return .{ buf[off], buf[off + 1], buf[off + 2], buf[off + 3] };
}

/// 存 24 位 BMP（零依赖，只为肉眼核对；PNG 等 T5 接 WIC 时一起做，避免写两遍 WIC 绑定）。
/// 输入是 RGBA8、行紧凑；BMP 要求 BGRA、行自底向上。
pub fn saveBmp(path: []const u8, buf: []const u8, width: u32, height: u32, alloc: std.mem.Allocator) !void {
    const row_raw: usize = @as(usize, width) * 3;
    const pad: usize = (4 - (row_raw % 4)) % 4;
    const row_stride: usize = row_raw + pad;
    const pixel_bytes: usize = row_stride * @as(usize, height);
    const file_size: usize = 14 + 40 + pixel_bytes;

    const out = try alloc.alloc(u8, file_size);
    defer alloc.free(out);
    @memset(out, 0);

    // BITMAPFILEHEADER
    out[0] = 'B';
    out[1] = 'M';
    std.mem.writeInt(u32, out[2..6], @intCast(file_size), .little);
    std.mem.writeInt(u32, out[10..14], 54, .little);
    // BITMAPINFOHEADER
    std.mem.writeInt(u32, out[14..18], 40, .little);
    std.mem.writeInt(i32, out[18..22], @intCast(width), .little);
    std.mem.writeInt(i32, out[22..26], @intCast(height), .little);
    std.mem.writeInt(u16, out[26..28], 1, .little);
    std.mem.writeInt(u16, out[28..30], 24, .little);
    std.mem.writeInt(u32, out[34..38], @intCast(pixel_bytes), .little);

    var y: usize = 0;
    while (y < height) : (y += 1) {
        const src_y = height - 1 - y; // 自底向上
        const src_off = @as(usize, src_y) * @as(usize, width) * 4;
        const dst_off = 54 + y * row_stride;
        var x: usize = 0;
        while (x < width) : (x += 1) {
            const s = src_off + x * 4;
            const d = dst_off + x * 3;
            out[d + 0] = buf[s + 2]; // B
            out[d + 1] = buf[s + 1]; // G
            out[d + 2] = buf[s + 0]; // R
        }
    }

    try writeFileRaw(path, out);
}

// ---------------------------------------------------------------------------
// 落盘：0.17.1 的 std.fs 已改为 std.Io.Dir + Io 实例（旧 std.fs.cwd() 不存在），
// 这里直接走 kernel32，零依赖、也不引入 Io 运行时，够用就行。
// ---------------------------------------------------------------------------
const HANDLE = *anyopaque;
const INVALID_HANDLE_VALUE: usize = std.math.maxInt(usize);

extern "kernel32" fn CreateFileW(
    lp_file_name: [*:0]const u16,
    desired_access: u32,
    share_mode: u32,
    sec_attrs: ?*anyopaque,
    creation_disposition: u32,
    flags_and_attributes: u32,
    template_file: ?HANDLE,
) callconv(.winapi) HANDLE;

extern "kernel32" fn WriteFile(
    file: HANDLE,
    buf: [*]const u8,
    to_write: u32,
    written: ?*u32,
    overlapped: ?*anyopaque,
) callconv(.winapi) i32;

extern "kernel32" fn CloseHandle(obj: HANDLE) callconv(.winapi) i32;

fn writeFileRaw(path: []const u8, data: []const u8) !void {
    var wide: [1024]u16 = undefined;
    if (path.len >= wide.len) return error.PathTooLong;
    for (path, 0..) |ch, i| wide[i] = ch;
    wide[path.len] = 0;

    const h = CreateFileW(
        @ptrCast(&wide),
        0x4000_0000, // GENERIC_WRITE
        0,
        null,
        2, // CREATE_ALWAYS
        0x80, // FILE_ATTRIBUTE_NORMAL
        null,
    );
    if (@intFromPtr(h) == INVALID_HANDLE_VALUE) return error.CreateFileFailed;
    defer _ = CloseHandle(h);

    var off: usize = 0;
    while (off < data.len) {
        const chunk: u32 = @intCast(@min(data.len - off, 1 << 20));
        var written: u32 = 0;
        if (WriteFile(h, data.ptr + off, chunk, &written, null) == 0) return error.WriteFailed;
        if (written == 0) return error.WriteFailed;
        off += written;
    }
}