// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

//! D3D11 最小 COM 绑定（手写 extern，不用 @cImport —— 0.17.1 已移除它）。
//!
//! 来源：**移植自 zfly（原 MyZig / zcat，AGPL-3.0，https://github.com/luckyme258/zfly）** 的 `src/d3d11_backend/dx.zig`
//! （自家代码，同样的 Zig 0.17.1，已在该机 AMD 老核显 + WARP 上实战验证）。
//! 逐条差异：只保留 T3 用到的那部分槽位，交换链 / DXGI 工厂 / 采样器 / 混合态全部没搬
//! （离屏路径不需要它们，等 T7 开窗口时再补回来）。
//!
//! 规矩（这条比代码重要）：**虚表槽位顺序必须与 mingw 的 d3d11.h 一致**，
//! 未使用的槽位一律用 `*const anyopaque` 占位、绝不索引。少一个占位、错一个顺序，
//! 表现都是访问违例，而且崩得毫无线索。

const std = @import("std");

pub const HRESULT = i32;
pub const S_OK: HRESULT = 0;

pub inline fn succeeded(hr: HRESULT) bool {
    return hr >= 0;
}

pub const Guid = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,
};

// ---- 常量（数值取自 d3d11.h / dxgi.h / dxgiformat.h）----------------------
pub const D3D11_SDK_VERSION: u32 = 7;
pub const D3D_DRIVER_TYPE_HARDWARE: u32 = 1;
pub const D3D_DRIVER_TYPE_WARP: u32 = 5;
pub const D3D_FEATURE_LEVEL_10_0: u32 = 0xa000;
pub const D3D_FEATURE_LEVEL_10_1: u32 = 0xa100;
pub const D3D_FEATURE_LEVEL_11_0: u32 = 0xb000;

pub const DXGI_FORMAT_R8G8B8A8_UNORM: u32 = 28;
pub const DXGI_FORMAT_B8G8R8A8_UNORM: u32 = 0x57;
pub const DXGI_FORMAT_R8_UNORM: u32 = 61;
pub const DXGI_FORMAT_R32G32_FLOAT: u32 = 16;
pub const DXGI_FORMAT_R32_FLOAT: u32 = 41;
pub const DXGI_FORMAT_R32G32B32A32_FLOAT: u32 = 2;

pub const D3D11_USAGE_DEFAULT: u32 = 0;
pub const D3D11_USAGE_IMMUTABLE: u32 = 1;
pub const D3D11_USAGE_DYNAMIC: u32 = 2;
pub const D3D11_USAGE_STAGING: u32 = 3;

pub const D3D11_BIND_VERTEX_BUFFER: u32 = 0x1;
pub const D3D11_BIND_SHADER_RESOURCE: u32 = 0x8;
pub const D3D11_BIND_RENDER_TARGET: u32 = 0x20;

pub const D3D11_CPU_ACCESS_WRITE: u32 = 0x10000;
pub const D3D11_CPU_ACCESS_READ: u32 = 0x20000;

pub const D3D11_MAP_READ: u32 = 1;
pub const D3D11_MAP_WRITE_DISCARD: u32 = 4;

pub const D3D11_INPUT_PER_VERTEX_DATA: u32 = 0;
pub const D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST: u32 = 4;

pub const FILL_SOLID: u32 = 3;
pub const CULL_NONE: u32 = 1;

// ---- 采样（T2 字形图集要用）---------------------------------------------
pub const D3D11_FILTER_MIN_MAG_MIP_LINEAR: u32 = 0x15;
pub const D3D11_FILTER_MIN_MAG_MIP_POINT: u32 = 0x00;
pub const D3D11_TEXTURE_ADDRESS_CLAMP: u32 = 3;
pub const D3D11_COMPARISON_NEVER: u32 = 1;
pub const D3D11_FLOAT32_MAX: f32 = 3.402823466e38;

// ---- 混合（T4 起要用：SDF 抗锯齿边缘靠 alpha 混合落地）------------------
pub const D3D11_BLEND_ONE: u32 = 2;
pub const D3D11_BLEND_SRC_ALPHA: u32 = 5;
pub const D3D11_BLEND_INV_SRC_ALPHA: u32 = 6;
pub const D3D11_BLEND_OP_ADD: u32 = 1;
pub const D3D11_COLOR_WRITE_ENABLE_ALL: u32 = 0x0f;

// ---- 结构体 -------------------------------------------------------------
pub const Texture2DDesc = extern struct {
    width: u32,
    height: u32,
    mip_levels: u32,
    array_size: u32,
    format: u32,
    sample_count: u32,
    sample_quality: u32,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
};

pub const SubresourceData = extern struct {
    sys_mem: ?*const anyopaque,
    sys_mem_pitch: u32,
    sys_mem_slice_pitch: u32,
};

pub const MappedSubresource = extern struct {
    data: ?*anyopaque,
    row_pitch: u32,
    depth_pitch: u32,
};

pub const Viewport = extern struct {
    top_left_x: f32,
    top_left_y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
};

pub const BufferDesc = extern struct {
    byte_width: u32,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
    structure_byte_stride: u32,
};

pub const InputElementDesc = extern struct {
    semantic_name: [*:0]const u8,
    semantic_index: u32,
    format: u32,
    input_slot: u32,
    aligned_byte_offset: u32,
    input_slot_class: u32,
    instance_data_step_rate: u32,
};

pub const RenderTargetBlendDesc = extern struct {
    blend_enable: i32,
    src_blend: u32,
    dest_blend: u32,
    blend_op: u32,
    src_blend_alpha: u32,
    dest_blend_alpha: u32,
    blend_op_alpha: u32,
    render_target_write_mask: u8,
    _pad: [3]u8 = .{ 0, 0, 0 },
};

pub const BlendDesc = extern struct {
    alpha_to_coverage_enable: i32,
    independent_blend_enable: i32,
    rt: [8]RenderTargetBlendDesc,
};

/// D3D11_BOX：CopySubresourceRegion 的源区域（纹理坐标，非客户区坐标）。
/// 用它只搬变化矩形，避免为了 160 KB 的局部上屏去 CopyResource 整屏 2.8 MB
/// —— 后者会让随后的 Map 多等几十毫秒（实测 48~78 ms，见 [rb] rect 行）。
pub const Box = extern struct {
    left: u32,
    top: u32,
    front: u32,
    right: u32,
    bottom: u32,
    back: u32,
};

/// 裁剪矩形。注意 D3D11_RECT 的 LONG 在 Windows 上是 32 位，所以是 i32 不是 c_long。
pub const Rect = extern struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
};

pub const SamplerDesc = extern struct {
    filter: u32,
    address_u: u32,
    address_v: u32,
    address_w: u32,
    mip_lod_bias: f32,
    max_anisotropy: u32,
    comparison_func: u32,
    border_color: [4]f32,
    min_lod: f32,
    max_lod: f32,
};

pub const RasterizerDesc = extern struct {
    fill_mode: u32,
    cull_mode: u32,
    front_counter_clockwise: i32,
    depth_bias: i32,
    depth_bias_clamp: f32,
    slope_scaled_depth_bias: f32,
    depth_clip_enable: i32,
    scissor_enable: i32,
    multisample_enable: i32,
    antialiased_line_enable: i32,
};

// ---- 接口 ---------------------------------------------------------------
pub const Blob = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Blob) callconv(.winapi) u32,
        GetBufferPointer: *const fn (*Blob) callconv(.winapi) *anyopaque,
        GetBufferSize: *const fn (*Blob) callconv(.winapi) usize,
    };
    pub fn ptr(self: *Blob) *anyopaque {
        return self.vtbl.GetBufferPointer(self);
    }
    pub fn len(self: *Blob) usize {
        return self.vtbl.GetBufferSize(self);
    }
    pub fn release(self: *Blob) void {
        _ = self.vtbl.Release(self);
    }
};

/// 只当句柄持有、只需要 Release 的对象
pub const Buffer = extern struct { vtbl: *const *const anyopaque };
pub const Texture2D = extern struct { vtbl: *const *const anyopaque };
pub const VertexShader = extern struct { vtbl: *const *const anyopaque };
pub const PixelShader = extern struct { vtbl: *const *const anyopaque };
pub const InputLayout = extern struct { vtbl: *const *const anyopaque };
pub const RasterizerState = extern struct { vtbl: *const *const anyopaque };
pub const BlendState = extern struct { vtbl: *const *const anyopaque };
pub const ShaderResourceView = extern struct { vtbl: *const *const anyopaque };
pub const SamplerState = extern struct { vtbl: *const *const anyopaque };

pub const RenderTargetView = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*RenderTargetView) callconv(.winapi) u32,
        GetDevice: *const anyopaque,
        GetPrivateData: *const anyopaque,
        SetPrivateData: *const anyopaque,
        SetPrivateDataInterface: *const anyopaque,
        GetResource: *const anyopaque,
        GetDesc: *const anyopaque,
    };
    pub fn release(self: *RenderTargetView) void {
        _ = self.vtbl.Release(self);
    }
};

/// ID3D11Device（槽位 0..40，只填我们用到的）
pub const Device = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Device) callconv(.winapi) u32,
        CreateBuffer: *const fn (*Device, *const BufferDesc, ?*const SubresourceData, *?*Buffer) callconv(.winapi) HRESULT, // 3
        CreateTexture1D: *const anyopaque,
        CreateTexture2D: *const fn (*Device, *const Texture2DDesc, ?*const SubresourceData, *?*Texture2D) callconv(.winapi) HRESULT, // 5
        CreateTexture3D: *const anyopaque,
        CreateShaderResourceView: *const fn (*Device, *anyopaque, ?*const anyopaque, *?*ShaderResourceView) callconv(.winapi) HRESULT, // 7
        CreateUnorderedAccessView: *const anyopaque,
        CreateRenderTargetView: *const fn (*Device, ?*anyopaque, ?*const anyopaque, *?*RenderTargetView) callconv(.winapi) HRESULT, // 9
        CreateDepthStencilView: *const anyopaque,
        CreateInputLayout: *const fn (*Device, [*]const InputElementDesc, u32, *const anyopaque, usize, *?*InputLayout) callconv(.winapi) HRESULT, // 11
        CreateVertexShader: *const fn (*Device, *const anyopaque, usize, ?*anyopaque, *?*VertexShader) callconv(.winapi) HRESULT, // 12
        CreateGeometryShader: *const anyopaque,
        CreateGeometryShaderWithStreamOutput: *const anyopaque,
        CreatePixelShader: *const fn (*Device, *const anyopaque, usize, ?*anyopaque, *?*PixelShader) callconv(.winapi) HRESULT, // 15
        CreateHullShader: *const anyopaque,
        CreateDomainShader: *const anyopaque,
        CreateComputeShader: *const anyopaque,
        CreateClassLinkage: *const anyopaque,
        CreateBlendState: *const fn (*Device, *const BlendDesc, *?*BlendState) callconv(.winapi) HRESULT, // 20
        CreateDepthStencilState: *const anyopaque,
        CreateRasterizerState: *const fn (*Device, *const RasterizerDesc, *?*RasterizerState) callconv(.winapi) HRESULT, // 22
        CreateSamplerState: *const fn (*Device, *const SamplerDesc, *?*SamplerState) callconv(.winapi) HRESULT, // 23
        CreateQuery: *const anyopaque,
        CreatePredicate: *const anyopaque,
        CreateCounter: *const anyopaque,
        CreateDeferredContext: *const anyopaque,
        OpenSharedResource: *const anyopaque,
        CheckFormatSupport: *const anyopaque,
        CheckMultisampleQualityLevels: *const anyopaque,
        CheckCounterInfo: *const anyopaque,
        CheckCounter: *const anyopaque,
        CheckFeatureSupport: *const anyopaque,
        GetPrivateData: *const anyopaque,
        SetPrivateData: *const anyopaque,
        SetPrivateDataInterface: *const anyopaque,
        GetFeatureLevel: *const anyopaque,
        GetCreationFlags: *const anyopaque,
        GetDeviceRemovedReason: *const anyopaque,
        GetImmediateContext: *const fn (*Device, *?*Context) callconv(.winapi) void, // 40
    };
    pub fn release(self: *Device) void {
        _ = self.vtbl.Release(self);
    }
};

/// ID3D11DeviceContext（槽位 0..50，只填我们用到的）
pub const Context = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Context) callconv(.winapi) u32,
        GetDevice: *const anyopaque,
        GetPrivateData: *const anyopaque,
        SetPrivateData: *const anyopaque,
        SetPrivateDataInterface: *const anyopaque,
        VSSetConstantBuffers: *const anyopaque, // 7
        PSSetShaderResources: *const fn (*Context, u32, u32, *const ?*ShaderResourceView) callconv(.winapi) void, // 8
        PSSetShader: *const fn (*Context, ?*PixelShader, ?*const ?*anyopaque, u32) callconv(.winapi) void, // 9
        PSSetSamplers: *const fn (*Context, u32, u32, *const ?*SamplerState) callconv(.winapi) void, // 10
        VSSetShader: *const fn (*Context, ?*VertexShader, ?*const ?*anyopaque, u32) callconv(.winapi) void, // 11
        DrawIndexed: *const anyopaque,
        Draw: *const fn (*Context, u32, u32) callconv(.winapi) void, // 13
        Map: *const fn (*Context, *anyopaque, u32, u32, u32, *MappedSubresource) callconv(.winapi) HRESULT, // 14
        UnMap: *const fn (*Context, *anyopaque, u32) callconv(.winapi) void, // 15
        PSSetConstantBuffers: *const anyopaque, // 16
        IASetInputLayout: *const fn (*Context, ?*InputLayout) callconv(.winapi) void, // 17
        IASetVertexBuffers: *const fn (*Context, u32, u32, *const ?*Buffer, *const u32, *const u32) callconv(.winapi) void, // 18
        IASetIndexBuffer: *const anyopaque,
        DrawIndexedInstanced: *const anyopaque,
        DrawInstanced: *const anyopaque,
        GSSetConstantBuffers: *const anyopaque,
        GSSetShader: *const anyopaque,
        IASetPrimitiveTopology: *const fn (*Context, u32) callconv(.winapi) void, // 24
        VSSetShaderResources: *const anyopaque,
        VSSetSamplers: *const anyopaque,
        Begin: *const anyopaque,
        End: *const anyopaque,
        GetData: *const anyopaque,
        SetPredication: *const anyopaque,
        GSSetShaderResources: *const anyopaque,
        GSSetSamplers: *const anyopaque,
        OMSetRenderTargets: *const fn (*Context, u32, ?*const ?*RenderTargetView, ?*anyopaque) callconv(.winapi) void, // 33
        OMSetRenderTargetsAndUnorderedAccessViews: *const anyopaque,
        OMSetBlendState: *const fn (*Context, ?*anyopaque, ?*const [4]f32, u32) callconv(.winapi) void, // 35
        OMSetDepthStencilState: *const anyopaque,
        SOSetTargets: *const anyopaque,
        DrawAuto: *const anyopaque,
        DrawIndexedInstancedIndirect: *const anyopaque,
        DrawInstancedIndirect: *const anyopaque,
        Dispatch: *const anyopaque,
        DispatchIndirect: *const anyopaque,
        RSSetState: *const fn (*Context, ?*RasterizerState) callconv(.winapi) void, // 43
        RSSetViewports: *const fn (*Context, u32, *const Viewport) callconv(.winapi) void, // 44
        RSSetScissorRects: *const fn (*Context, u32, *const Rect) callconv(.winapi) void, // 45
        CopySubresourceRegion: *const fn (*Context, *anyopaque, u32, u32, u32, u32, *anyopaque, u32, ?*const Box) callconv(.winapi) void, // 46
        CopyResource: *const fn (*Context, *anyopaque, *anyopaque) callconv(.winapi) void, // 47
        UpdateSubresource: *const fn (*Context, *anyopaque, u32, ?*const anyopaque, ?*const anyopaque, u32, u32) callconv(.winapi) void, // 48
        CopyStructureCount: *const anyopaque,
        ClearRenderTargetView: *const fn (*Context, *RenderTargetView, *const [4]f32) callconv(.winapi) void, // 50
    };
    pub fn release(self: *Context) void {
        _ = self.vtbl.Release(self);
    }
};

// ---- DLL 入口 -----------------------------------------------------------
pub extern "d3d11" fn D3D11CreateDevice(
    adapter: ?*anyopaque,
    driver_type: u32,
    software: ?*anyopaque,
    flags: u32,
    feature_levels: ?[*]const u32,
    num_feature_levels: u32,
    sdk_version: u32,
    out_device: *?*Device,
    out_feature_level: ?*u32,
    out_context: *?*Context,
) callconv(.winapi) HRESULT;

pub extern "d3dcompiler_47" fn D3DCompile(
    src_data: *const anyopaque,
    src_size: usize,
    src_name: ?[*:0]const u8,
    defines: ?*const anyopaque,
    include: ?*anyopaque,
    entrypoint: [*:0]const u8,
    target: [*:0]const u8,
    flags1: u32,
    flags2: u32,
    out_code: *?*Blob,
    out_error: *?*Blob,
) callconv(.winapi) HRESULT;

/// 通用 IUnknown::Release（只当句柄持有的 COM 对象用）
pub fn releaseUnknown(obj: *anyopaque) void {
    const vtbl: *const *const IUnknownVtbl = @ptrCast(@alignCast(obj));
    _ = vtbl.*.Release(obj);
}

const IUnknownVtbl = extern struct {
    QueryInterface: *const anyopaque,
    AddRef: *const anyopaque,
    Release: *const fn (*anyopaque) callconv(.winapi) u32,
};

// ---- DXGI：swapchain（T7-B）---------------------------------------------
pub const DXGI_USAGE_RENDER_TARGET_OUTPUT: u32 = 0x20;
pub const DXGI_SWAP_EFFECT_DISCARD: u32 = 0;
pub const DXGI_SWAP_EFFECT_SEQUENTIAL: u32 = 1;

pub const Rational = extern struct { Numerator: u32, Denominator: u32 };
pub const SampleDesc = extern struct { Count: u32, Quality: u32 };
pub const ModeDesc = extern struct {
    Width: u32,
    Height: u32,
    RefreshRate: Rational,
    Format: u32,
    ScanlineOrdering: u32,
    Scaling: u32,
};
pub const SwapChainDesc = extern struct {
    BufferDesc: ModeDesc,
    SampleDesc: SampleDesc,
    BufferUsage: u32,
    BufferCount: u32,
    OutputWindow: ?*anyopaque,
    Windowed: i32,
    SwapEffect: u32,
    Flags: u32,
};

/// IDXGISwapChain（槽位 0..17，只填我们用到的）
pub const SwapChain = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*SwapChain) callconv(.winapi) u32,
        SetPrivateData: *const anyopaque,
        SetPrivateDataInterface: *const anyopaque,
        GetPrivateData: *const anyopaque,
        GetParent: *const anyopaque, // 6
        GetDevice: *const anyopaque, // 7
        Present: *const fn (*SwapChain, u32, u32) callconv(.winapi) HRESULT, // 8
        GetBuffer: *const fn (*SwapChain, u32, *const Guid, *?*anyopaque) callconv(.winapi) HRESULT, // 9
        SetFullscreenState: *const anyopaque, // 10
        GetFullscreenState: *const anyopaque, // 11
        GetDesc: *const anyopaque, // 12
        ResizeBuffers: *const fn (*SwapChain, u32, u32, u32, u32, u32) callconv(.winapi) HRESULT, // 13
        ResizeTarget: *const anyopaque, // 14
        GetContainingOutput: *const anyopaque, // 15
        GetFrameStatistics: *const anyopaque, // 16
        GetLastPresentCount: *const anyopaque, // 17
    };
    pub fn release(self: *SwapChain) void {
        _ = self.vtbl.Release(self);
    }
    pub fn present(self: *SwapChain, sync_interval: u32, flags: u32) HRESULT {
        return self.vtbl.Present(self, sync_interval, flags);
    }
};

/// IDXGIFactory1（槽位 0..13；CreateSwapChain 在 10）
pub const Factory = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Factory) callconv(.winapi) u32,
        SetPrivateData: *const anyopaque,
        SetPrivateDataInterface: *const anyopaque,
        GetPrivateData: *const anyopaque,
        GetParent: *const anyopaque, // 6
        EnumAdapters: *const anyopaque, // 7
        MakeWindowAssociation: *const fn (*Factory, ?*anyopaque, u32) callconv(.winapi) HRESULT, // 8
        GetWindowAssociation: *const anyopaque, // 9
        CreateSwapChain: *const fn (*Factory, ?*anyopaque, *const SwapChainDesc, *?*SwapChain) callconv(.winapi) HRESULT, // 10
        CreateSoftwareAdapter: *const anyopaque, // 11
        EnumAdapters1: *const anyopaque, // 12
        IsCurrent: *const anyopaque, // 13
    };
    pub fn release(self: *Factory) void {
        _ = self.vtbl.Release(self);
    }
};

pub extern "dxgi" fn CreateDXGIFactory1(riid: *const Guid, out: *?*anyopaque) callconv(.winapi) HRESULT;

/// IID_IDXGIFactory1 = {770aae78-f26f-4dba-a829-253c83d1b387}
pub const IID_IDXGIFactory1 = Guid{
    .data1 = 0x770aae78,
    .data2 = 0xf26f,
    .data3 = 0x4dba,
    .data4 = .{ 0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87 },
};

/// IID_ID3D11Texture2D = {6f15aaf2-d208-4e89-9ab4-489535d34f9c}
pub const IID_ID3D11Texture2D = Guid{
    .data1 = 0x6f15aaf2,
    .data2 = 0xd208,
    .data3 = 0x4e89,
    .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
};

/// 编译一段 HLSL。失败时把编译器给的错误原文打出来（别自己猜为什么失败）。
pub fn compileBlob(src: []const u8, entry: [*:0]const u8, profile: [*:0]const u8) ?*Blob {
    var code: ?*Blob = null;
    var err: ?*Blob = null;
    const hr = D3DCompile(src.ptr, src.len, null, null, null, entry, profile, 0, 0, &code, &err);
    if (!succeeded(hr) or code == null) {
        if (err) |e| {
            std.debug.print("[dx] shader {s} 编译失败: {s}\n", .{
                entry,
                @as([*:0]const u8, @ptrCast(e.ptr())),
            });
            e.release();
        } else {
            std.debug.print("[dx] shader {s} 编译失败，hr=0x{X:0>8}（无错误信息）\n", .{ entry, @as(u32, @bitCast(hr)) });
        }
        if (code) |c| c.release();
        return null;
    }
    if (err) |e| e.release();
    return code;
}