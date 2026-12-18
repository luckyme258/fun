//! T3/T4：D3D11 离屏渲染器。不开窗口，只做「渲染到纹理 → 读回 CPU → 存盘」。
//!
//! 为什么先离屏：窗口一进来就同时引入消息循环、DPI、交换链 resize、垂直同步、
//! 驱动行为一堆变量，画面不对时无法二分。离屏只有一个变量——像素对不对。
//!
//! 能力边界（刻意的，别在这里长胖）：
//!   T3 有：建设备（硬件优先、WARP 兜底）、清屏、填实心矩形、读回像素、存 BMP
//!   T4 加：DrawList 提交（矩形 / 圆角 / 边框 / 裁剪 scissor / 一次提交合批）
//!   没有：交换链 / 窗口 / 纹理采样 / 字形 / 脏区（T2 字形、T5 图片、T7 窗口再进来）
//!
//! T4 之后这里只剩「管线 + 提交」两件事；图元都归 drawlist.zig 管。

const std = @import("std");
const dx = @import("dx.zig");

pub const drawlist = @import("drawlist.zig");
pub const text = @import("text.zig");
pub const dwrite = @import("dwrite.zig");
pub const image = @import("image.zig");
pub const wic = @import("wic.zig");
pub const damage = @import("damage.zig");
pub const Color = drawlist.Color;

const Vertex = drawlist.Vertex;

/// 顶点缓冲容量（顶点数）。一个形状 6 顶点，3.2 万顶点 ≈ 5400 个图元一批，
/// 超了就分块 Map/Unmap 多趟提交，不丢图元。
pub const vb_capacity: usize = 32768;

/// 同时能绑定的贴图槽数（0 = 字形图集，1.. = 图片）。8 张够一屏，超了就不再登记。
pub const max_textures: usize = 8;

const shader_src =
    \\Texture2D    atlas_tex : register(t0);
    \\SamplerState atlas_smp : register(s0);
    \\
    \\struct VSIn  {
    \\    float2 pos    : POSITION;
    \\    float4 col    : COLOR;
    \\    float2 local  : LOCAL;
    \\    float2 bxy    : BOX;
    \\    float2 params : PARAMS;   // x = 圆角半径, y = 边框宽度(0 = 实心)
    \\    float2 uv     : TEXCOORD;
    \\    float  mode   : TEXMODE;  // 0 = SDF 形状, 1 = 图集采样(字形)
    \\};
    \\struct VSOut {
    \\    float4 pos    : SV_POSITION;
    \\    float4 col    : COLOR;
    \\    float2 local  : LOCAL;
    \\    float2 bxy    : BOX;
    \\    float2 params : PARAMS;
    \\    float2 uv     : TEXCOORD;
    \\    float  mode   : TEXMODE;
    \\};
    \\VSOut vs_main(VSIn i) {
    \\    VSOut o;
    \\    o.pos = float4(i.pos, 0.0, 1.0);
    \\    o.col = i.col;
    \\    o.local = i.local;
    \\    o.bxy = i.bxy;
    \\    o.params = i.params;
    \\    o.uv = i.uv;
    \\    o.mode = i.mode;
    \\    return o;
    \\}
    \\// 圆角矩形的有符号距离：<0 在内，>0 在外，单位是像素
    \\float sd_round_box(float2 p, float2 b, float r) {
    \\    float2 q = abs(p) - b + r;
    \\    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    \\}
    \\float4 ps_main(VSOut i) : SV_TARGET {
    \\    if (i.mode > 1.5) {
    \\        // 图片：BGRA 全彩（预乘 alpha），顶点色做乘算，等于 CSS 的 opacity/蒙版都免费
    \\        float4 t = atlas_tex.Sample(atlas_smp, i.uv);
    \\        return float4(t.rgb * i.col.rgb, t.a * i.col.a);
    \\    }
    \\    if (i.mode > 0.5) {
    \\        // 字形：图集 R8 存的是覆盖度，颜色由顶点给（跟浏览器一样，字形是蒙版）
    \\        float a = atlas_tex.Sample(atlas_smp, i.uv).r;
    \\        return float4(i.col.rgb, i.col.a * a);
    \\    }
    \\    float d = sd_round_box(i.local, i.bxy, i.params.x);
    \\    float cov;
    \\    if (i.params.y > 0.0) {
    \\        // 边框：取 [-w, 0] 这条环带的覆盖率
    \\        cov = saturate(0.5 - d) * saturate(0.5 + d + i.params.y);
    \\    } else {
    \\        // 实心：半像素过渡带即抗锯齿
    \\        cov = saturate(0.5 - d);
    \\    }
    \\    return float4(i.col.rgb, i.col.a * cov);
    \\}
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
    bs: *dx.BlendState,
    /// 实际拿到的驱动类型（1=硬件 5=WARP）与特性级别，供报告用
    driver_type: u32,
    feature_level: u32,
    /// 共用的采样器（双线性 + CLAMP），字形与图片都用它
    sampler: *dx.SamplerState,
    /// 贴图槽：id → SRV。0 号默认给字形图集，1.. 给图片（T5）。只存指针不拥有。
    tex_srvs: [max_textures]?*dx.ShaderResourceView = @splat(null),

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

        // 输入布局：POSITION x2 @0 / COLOR x4 @8 / LOCAL x2 @24 / BOX x2 @32 / PARAMS x2 @40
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
            .{
                .semantic_name = "LOCAL",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32G32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 24,
                .input_slot_class = dx.D3D11_INPUT_PER_VERTEX_DATA,
                .instance_data_step_rate = 0,
            },
            .{
                .semantic_name = "BOX",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32G32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 32,
                .input_slot_class = dx.D3D11_INPUT_PER_VERTEX_DATA,
                .instance_data_step_rate = 0,
            },
            .{
                .semantic_name = "PARAMS",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32G32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 40,
                .input_slot_class = dx.D3D11_INPUT_PER_VERTEX_DATA,
                .instance_data_step_rate = 0,
            },
            .{
                .semantic_name = "TEXCOORD",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32G32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 48,
                .input_slot_class = dx.D3D11_INPUT_PER_VERTEX_DATA,
                .instance_data_step_rate = 0,
            },
            .{
                .semantic_name = "TEXMODE",
                .semantic_index = 0,
                .format = dx.DXGI_FORMAT_R32_FLOAT,
                .input_slot = 0,
                .aligned_byte_offset = 56,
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

        // 动态顶点缓冲（容量按 vb_capacity，一次提交多图元）
        var vb: ?*dx.Buffer = null;
        const vb_desc = dx.BufferDesc{
            .byte_width = @intCast(@sizeOf(Vertex) * vb_capacity),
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
            .scissor_enable = 1, // T4：裁剪靠 scissor，这里必须开
            .multisample_enable = 0,
            .antialiased_line_enable = 0,
        };
        var rs: ?*dx.RasterizerState = null;
        if (!dx.succeeded(device.?.vtbl.CreateRasterizerState(device.?, &rs_desc, &rs)) or rs == null)
            return error.RasterizerFailed;

        // 混合状态：经典 src-alpha / one-minus-src-alpha。
        // SDF 的抗锯齿边就是靠这个落地的，没有它圆角边缘会变成硬台阶。
        var bs_desc = std.mem.zeroes(dx.BlendDesc);
        for (&bs_desc.rt) |*rts| {
            rts.* = .{
                .blend_enable = 1,
                .src_blend = dx.D3D11_BLEND_SRC_ALPHA,
                .dest_blend = dx.D3D11_BLEND_INV_SRC_ALPHA,
                .blend_op = dx.D3D11_BLEND_OP_ADD,
                .src_blend_alpha = dx.D3D11_BLEND_ONE,
                .dest_blend_alpha = dx.D3D11_BLEND_INV_SRC_ALPHA,
                .blend_op_alpha = dx.D3D11_BLEND_OP_ADD,
                .render_target_write_mask = @intCast(dx.D3D11_COLOR_WRITE_ENABLE_ALL),
            };
        }
        var bs: ?*dx.BlendState = null;
        if (!dx.succeeded(device.?.vtbl.CreateBlendState(device.?, &bs_desc, &bs)) or bs == null)
            return error.BlendStateFailed;

        // 采样器：字形图集和图片共用一个（双线性 + CLAMP）。
        // 图片缩放要的就是双线性；字形那边靠「落点取整 + 纹素对齐」保持锐利，不靠 filter。
        const sd = dx.SamplerDesc{
            .filter = dx.D3D11_FILTER_MIN_MAG_MIP_LINEAR,
            .address_u = dx.D3D11_TEXTURE_ADDRESS_CLAMP,
            .address_v = dx.D3D11_TEXTURE_ADDRESS_CLAMP,
            .address_w = dx.D3D11_TEXTURE_ADDRESS_CLAMP,
            .mip_lod_bias = 0,
            .max_anisotropy = 1,
            .comparison_func = dx.D3D11_COMPARISON_NEVER,
            .border_color = .{ 0, 0, 0, 0 },
            .min_lod = 0,
            .max_lod = dx.D3D11_FLOAT32_MAX,
        };
        var smp: ?*dx.SamplerState = null;
        if (!dx.succeeded(device.?.vtbl.CreateSamplerState(device.?, &sd, &smp)) or smp == null)
            return error.SamplerFailed;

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
            .bs = bs.?,
            .sampler = smp.?,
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
        dx.releaseUnknown(@ptrCast(self.bs));
        dx.releaseUnknown(@ptrCast(self.rs));
        dx.releaseUnknown(@ptrCast(self.sampler));
        dx.releaseUnknown(@ptrCast(self.staging));
        self.rtv.release();
        dx.releaseUnknown(@ptrCast(self.rt));
        self.ctx.release();
        self.device.release();
    }

    /// 登记一张贴图（id 与 DrawList.setTexture 的参数一致）。
    /// SRV 的生命周期由调用方（Atlas / Image）管，Renderer 只存指针、不负责释放。
    pub fn attachTexture(self: *Renderer, id: u32, srv: ?*dx.ShaderResourceView) void {
        if (id >= max_textures) return;
        self.tex_srvs[id] = srv;
    }

    /// 清屏到某个颜色（整张渲染目标）
    pub fn clear(self: *Renderer, c: Color) void {
        const f = c.toF32();
        self.ctx.vtbl.ClearRenderTargetView(self.ctx, self.rtv, &f);
    }

    /// 填一个实心矩形（T3 兼容入口）。坐标是像素、左上原点、右下开区间。
    /// T4 之后这条路径只是「建一个一图元的 DrawList 再提交」，不再单独维护管线代码；
    /// **不清屏**，跟 T3 的语义一致（清屏由调用方 clear 或 submit 负责）。
    pub fn fillRect(self: *Renderer, x: f32, y: f32, w: f32, h: f32, c: Color) void {
        var list = drawlist.DrawList.init(std.heap.page_allocator, self.width, self.height);
        defer list.deinit();
        list.fillRect(x, y, w, h, c) catch return;
        self.submitList(&list);
    }

    /// 提交一整张 DrawList：先按它的 clear_color 清屏，再按批次画。
    pub fn submit(self: *Renderer, list: *drawlist.DrawList) void {
        self.clear(list.clear_color);
        self.submitList(list);
    }

    /// 提交但不改清屏色（给 fillRect 这种"只画一笔"的调用留着）。
    pub fn submitList(self: *Renderer, list: *drawlist.DrawList) void {
        self.submitListClipped(list, null);
    }

    /// 只画 `clip` 框住的这一块（脏矩形重绘）。`clip` 与本批次的裁剪区求交，
    /// 框外的像素一个都不碰 —— 屏上已有的内容原样留着，这才叫增量重绘。
    /// `clip == null` 等价于整张画布。
    pub fn submitListClipped(self: *Renderer, list: *drawlist.DrawList, clip: ?drawlist.Rect) void {
        if (clip) |c| {
            if (!(c.w > 0 and c.h > 0)) return; // 空区域直接不发 Draw
        }
        self.bindPipeline();

        const total = list.verts.items.len;
        var base: usize = 0;
        while (base < total) {
            const n = @min(vb_capacity, total - base);

            var mapped: dx.MappedSubresource = undefined;
            if (!dx.succeeded(self.ctx.vtbl.Map(self.ctx, @ptrCast(self.vb), 0, dx.D3D11_MAP_WRITE_DISCARD, 0, &mapped)))
                return;
            const dst: [*]Vertex = @ptrCast(@alignCast(mapped.data.?));
            @memcpy(dst[0..n], list.verts.items[base..][0..n]);
            self.ctx.vtbl.UnMap(self.ctx, @ptrCast(self.vb), 0);

            const chunk_end = base + n;
            for (list.spans.items) |sp| {
                const s0: usize = sp.start;
                const s1: usize = sp.start + sp.count;
                const a = @max(s0, base);
                const b = @min(s1, chunk_end);
                if (b <= a) continue; // 这个批次不在本块里

                var rect = dx.Rect{
                    .left = sp.clip.left,
                    .top = sp.clip.top,
                    .right = sp.clip.right,
                    .bottom = sp.clip.bottom,
                };
                if (clip) |c| {
                    // 与本批次的裁剪求交：脏矩形只能让实际绘制范围变小
                    const cl: i32 = @intFromFloat(@floor(c.x));
                    const ct: i32 = @intFromFloat(@floor(c.y));
                    const cr: i32 = @intFromFloat(@ceil(c.right()));
                    const cb: i32 = @intFromFloat(@ceil(c.bottom()));
                    rect.left = @max(rect.left, cl);
                    rect.top = @max(rect.top, ct);
                    rect.right = @min(rect.right, cr);
                    rect.bottom = @min(rect.bottom, cb);
                    if (rect.right <= rect.left or rect.bottom <= rect.top) continue;
                }
                self.ctx.vtbl.RSSetScissorRects(self.ctx, 1, &rect);
                // 贴图跟着批次走：一个 Draw 只能绑一个 SRV，换图必须已经切过批次
                var srv_opt: ?*dx.ShaderResourceView = if (sp.tex < max_textures) self.tex_srvs[sp.tex] else null;
                self.ctx.vtbl.PSSetShaderResources(self.ctx, 0, 1, &srv_opt);
                self.ctx.vtbl.Draw(self.ctx, @intCast(b - a), @intCast(a - base));
            }
            base = chunk_end;
        }

        // 复位成全画布：D3D 的状态是粘的，忘了复位下一帧就会莫名少一块
        var full = dx.Rect{
            .left = 0,
            .top = 0,
            .right = @intCast(self.width),
            .bottom = @intCast(self.height),
        };
        self.ctx.vtbl.RSSetScissorRects(self.ctx, 1, &full);
    }

    /// 管线状态（每次都设一遍，别指望状态残留）
    fn bindPipeline(self: *Renderer) void {
        const W: f32 = @floatFromInt(self.width);
        const H: f32 = @floatFromInt(self.height);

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

        // 混合态：SDF 抗锯齿边靠它落地（alpha 混合）
        self.ctx.vtbl.OMSetBlendState(self.ctx, @ptrCast(self.bs), null, 0xffff_ffff);

        // 采样器：字形和图片共用（槽 0）
        var smp: ?*dx.SamplerState = self.sampler;
        self.ctx.vtbl.PSSetSamplers(self.ctx, 0, 1, &smp);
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

/// 把一段字节写到相对路径（相对当前工作目录）。探针造夹具、落盘验图都用它。
pub fn writeFile(path: []const u8, data: []const u8) !void {
    try writeFileRaw(path, data);
}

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