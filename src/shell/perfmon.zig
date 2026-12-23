// SPDX-License-Identifier: GPL-3.0-or-later
//! fun 的运行期性能采集（`FUN_MON=1` 开，默认关，关掉时只剩一次 bool 判断）。
//!
//! 为什么要有它：用户在任务管理器里看到「45%」说不清是内存还是 CPU，靠截图和猜没意义。
//! 这里每秒打一行**本进程**的真实数字，退出再打峰值，泄漏与否看 priv 是否单调涨。
//!
//! 口径：
//! - `cpu`  = (内核+用户时间增量) / 墙钟增量 → **单核百分比**；这颗 U 是双核，满载 = 200%。
//! - `ws`   = WorkingSet（驻留物理内存），`priv` = PrivateUsage（已提交私有字节，
//!            泄漏主要看它，比 ws 更早暴露）。
//! - `vram` = DXGI `QueryVideoMemoryInfo` 的本适配器占用 / Budget（Local + NonLocal 两段），
//!            查的是**整机适配器口径**（不只本进程），fun 独占 D3D 时约等于自己。
//! - `fps`  = 主循环实际 tick 频率（含空闲阻塞，静止页面会掉到 0~1，属正常）。
//!
//! 本文件**不 import gfx**：build.zig 给 shell 模块定的边界是「只依赖 std + libc」，
//! 为了取一段显存数字把整个 gfx（d3d11/dxgi/d3dcompiler）拖进外壳层不值得，
//! 所以这里只自带需要的 4 个 DXGI 符号。
//!
//! 没做 GPU 引擎利用率（PDH `\GPU Engine(*)\Utilization Percentage`）：要额外链 pdh
//! 并遍历所有实例；先拿显存+CPU+内存把「45% 到底是什么」定死，再决定要不要加。

const std = @import("std");

const HANDLE = ?*anyopaque;
const HRESULT = i32;

fn succeeded(hr: HRESULT) bool {
    return hr >= 0;
}

const FILETIME = extern struct {
    dwLowDateTime: u32 = 0,
    dwHighDateTime: u32 = 0,
};

extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn GetProcessTimes(
    h: HANDLE,
    creation: *FILETIME,
    exit_time: *FILETIME,
    kernel: *FILETIME,
    user: *FILETIME,
) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceCounter(v: *i64) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceFrequency(v: *i64) callconv(.winapi) i32;
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, n: u32) callconv(.winapi) u32;

/// PROCESS_MEMORY_COUNTERS_EX（比 main.zig 那个多一个 PrivateUsage）
const PMC_EX = extern struct {
    cb: u32 = 0,
    PageFaultCount: u32 = 0,
    PeakWorkingSetSize: usize = 0,
    WorkingSetSize: usize = 0,
    QuotaPeakPagedPoolUsage: usize = 0,
    QuotaPagedPoolUsage: usize = 0,
    QuotaPeakNonPagedPoolUsage: usize = 0,
    QuotaNonPagedPoolUsage: usize = 0,
    PagefileUsage: usize = 0,
    PeakPagefileUsage: usize = 0,
    PrivateUsage: usize = 0,
};
extern "kernel32" fn K32GetProcessMemoryInfo(h: HANDLE, c: *PMC_EX, cb: u32) callconv(.winapi) i32;

// ---- 最小 DXGI 面（只为读显存用量）---------------------------------------
const Guid = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,
};

// dxgi 走运行期解析，不在 build.zig 给 shell 模块加链接依赖 —— 否则 `zig build test`
// 里 shell 的单测目标会为了一个显存探针拖上 dxgi.lib。
extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.winapi) HANDLE;
extern "kernel32" fn GetProcAddress(h: HANDLE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

/// IID_IDXGIFactory1 = {770aae78-f26f-4dba-a829-253c83d1b387}
const IID_IDXGIFactory1 = Guid{
    .data1 = 0x770aae78,
    .data2 = 0xf26f,
    .data3 = 0x4dba,
    .data4 = .{ 0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87 },
};
/// IID_IDXGIAdapter3 = {645967A4-1392-4310-A798-8053CE3E93FD}
const IID_IDXGIAdapter3 = Guid{
    .data1 = 0x645967A4,
    .data2 = 0x1392,
    .data3 = 0x4310,
    .data4 = .{ 0xA7, 0x98, 0x80, 0x53, 0xCE, 0x3E, 0x93, 0xFD },
};

fn releaseUnknown(o: *anyopaque) void {
    const Vtbl = extern struct {
        qi: *const anyopaque,
        addref: *const anyopaque,
        release: *const fn (*anyopaque) callconv(.winapi) u32,
    };
    const vp: *const Vtbl = @ptrCast(@alignCast(o));
    _ = vp.release(o);
}

const VMemInfo = extern struct {
    Budget: u64 = 0,
    CurrentUsage: u64 = 0,
    AvailableForReservation: u64 = 0,
    CurrentReservation: u64 = 0,
};

const SEG_LOCAL: u32 = 0;
const SEG_NON_LOCAL: u32 = 1;

const Factory = extern struct {
    vtbl: *const Vtbl,
    const Vtbl = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*Factory) callconv(.winapi) u32,
        SetPrivateData: *const anyopaque, // 3
        SetPrivateDataInterface: *const anyopaque, // 4
        GetPrivateData: *const anyopaque, // 5
        GetParent: *const anyopaque, // 6
        EnumAdapters: *const anyopaque, // 7
        MakeWindowAssociation: *const anyopaque, // 8
        GetWindowAssociation: *const anyopaque, // 9
        CreateSwapChain: *const anyopaque, // 10
        CreateSoftwareAdapter: *const anyopaque, // 11
        EnumAdapters1: *const anyopaque, // 12
        IsCurrent: *const anyopaque, // 13
    };
};

const Adapter3 = extern struct {
    vtbl: *const Vtbl,
    const Vtbl = extern struct {
        QueryInterface: *const fn (*Adapter3, *const Guid, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const anyopaque,
        Release: *const fn (*Adapter3) callconv(.winapi) u32,
        SetPrivateData: *const anyopaque, // 3
        SetPrivateDataInterface: *const anyopaque, // 4
        GetPrivateData: *const anyopaque, // 5
        GetParent: *const anyopaque, // 6
        EnumOutputs: *const anyopaque, // 7
        GetDesc: *const anyopaque, // 8
        CheckInterfaceSupport: *const anyopaque, // 9
        GetDesc1: *const anyopaque, // 10
        GetDesc2: *const anyopaque, // 11
        RegisterHwTeardown: *const anyopaque, // 12
        UnregisterHwTeardown: *const anyopaque, // 13
        QueryVideoMemoryInfo: *const fn (*Adapter3, u32, u32, *VMemInfo) callconv(.winapi) HRESULT, // 14
    };
};

fn envOn(name: [*:0]const u16) bool {
    var wb: [8]u16 = undefined;
    const n = GetEnvironmentVariableW(name, &wb, wb.len);
    return n > 0 and wb[0] != '0';
}

/// 「显式设成 0」才算关：未设和 =1 都算开（默认开要靠它区分）。
fn envIsZero(name: [*:0]const u16) bool {
    var wb: [8]u16 = undefined;
    const n = GetEnvironmentVariableW(name, &wb, wb.len);
    return n == 1 and wb[0] == '0';
}

fn ftToU64(f: FILETIME) u64 {
    return (@as(u64, f.dwHighDateTime) << 32) | @as(u64, f.dwLowDateTime);
}

fn readCpu100ns() u64 {
    var c: FILETIME = .{};
    var e: FILETIME = .{};
    var k: FILETIME = .{};
    var u: FILETIME = .{};
    if (GetProcessTimes(GetCurrentProcess(), &c, &e, &k, &u) == 0) return 0;
    return ftToU64(k) + ftToU64(u);
}

/// 取主适配器的 IDXGIAdapter3。失败就安静地没有显存数据，不影响其它三项。
fn openAdapter3() ?*Adapter3 {
    const h = LoadLibraryA("dxgi.dll") orelse return null;
    const p = GetProcAddress(h, "CreateDXGIFactory1") orelse return null;
    const create: *const fn (*const Guid, *?*anyopaque) callconv(.winapi) HRESULT =
        @ptrCast(@alignCast(p));
    var raw: ?*anyopaque = null;
    if (!succeeded(create(&IID_IDXGIFactory1, &raw)) or raw == null) return null;
    const f: *Factory = @ptrCast(@alignCast(raw.?));
    defer _ = f.vtbl.Release(f);

    const enumFn: *const fn (*Factory, u32, *?*anyopaque) callconv(.winapi) HRESULT =
        @ptrCast(@alignCast(f.vtbl.EnumAdapters1));
    var ad0: ?*anyopaque = null;
    if (!succeeded(enumFn(f, 0, &ad0)) or ad0 == null) return null;

    const adAny: *anyopaque = ad0.?;
    // vtable 槽 0 就是 IUnknown::QueryInterface
    const Vtbl0 = extern struct {
        qi: *const fn (*anyopaque, *const Guid, *?*anyopaque) callconv(.winapi) HRESULT,
    };
    const vp: *const Vtbl0 = @ptrCast(@alignCast(adAny));
    var ad3: ?*anyopaque = null;
    const hr = vp.qi(adAny, &IID_IDXGIAdapter3, &ad3);
    releaseUnknown(adAny); // QI 成功时引用计数已 +1，原引用照旧要放
    if (!succeeded(hr) or ad3 == null) return null;
    return @ptrCast(@alignCast(ad3.?));
}

pub const Mon = struct {
    on: bool = false,
    qpc_freq: i64 = 0,
    t0: i64 = 0,
    t_last: i64 = 0,
    cpu_last: u64 = 0,
    frames: u64 = 0,
    frames_last: u64 = 0,
    peak_ws: usize = 0,
    peak_priv: usize = 0,
    peak_vram: u64 = 0,
    peak_cpu: f64 = 0,
    ad: ?*Adapter3 = null,

    pub fn init() Mon {
        var self = Mon{};
        // 默认开：用户按双击跑，日志已在落盘（AGENTS §9.29），CPU/内存曲线必须进同一条流，
        // 否则「45% 到底哪来的」永远只能靠猜。开销是 1 Hz 一次 GetProcessTimes，可忽略。
        // FUN_MON=0 可关。
        if (envIsZero(std.unicode.utf8ToUtf16LeStringLiteral("FUN_MON"))) return self;
        self.on = true;
        if (QueryPerformanceFrequency(&self.qpc_freq) == 0 or self.qpc_freq <= 0) {
            self.on = false;
            return self;
        }
        _ = QueryPerformanceCounter(&self.t0);
        self.t_last = self.t0;
        self.cpu_last = readCpu100ns();
        // GPU 显存探测保守化：默认关闭（FUN_MON_GPU=1 才开）。
        // 2026-12-23 实测：开了它进程静默崩溃（exitcode 空），关掉后稳定 alive@6s。
        if (envOn(std.unicode.utf8ToUtf16LeStringLiteral("FUN_MON_GPU"))) self.ad = openAdapter3();
        std.debug.print(
            "[mon] on 1Hz  cpu=本进程单核%（双核满载=200） ws/priv/vram=MB  vram={s}\n",
            .{if (self.ad != null) "adapter3 ok" else "n/a"},
        );
        return self;
    }

    /// 每帧调一次；内部按 1 秒节流。
    pub fn tick(self: *Mon) void {
        self.frames += 1;
        if (!self.on) return;
        var now: i64 = 0;
        _ = QueryPerformanceCounter(&now);
        const dt_ticks = now - self.t_last;
        if (dt_ticks < self.qpc_freq) return; // 不到 1 秒不打
        self.t_last = now;
        const dt_s = @as(f64, @floatFromInt(dt_ticks)) / @as(f64, @floatFromInt(self.qpc_freq));

        const cpu_now = readCpu100ns();
        const dcpu = cpu_now -| self.cpu_last;
        self.cpu_last = cpu_now;
        // dcpu 单位 100ns → 秒 = dcpu*1e-7；百分比 = dcpu*1e-7/dt_s*100 = dcpu*1e-5/dt_s
        const cpu_pct = @as(f64, @floatFromInt(dcpu)) * 1e-5 / dt_s;

        var ws: usize = 0;
        var priv: usize = 0;
        var mcex: PMC_EX = .{};
        mcex.cb = @sizeOf(PMC_EX);
        if (K32GetProcessMemoryInfo(GetCurrentProcess(), &mcex, mcex.cb) != 0) {
            ws = mcex.WorkingSetSize;
            priv = mcex.PrivateUsage;
            if (mcex.PeakWorkingSetSize > self.peak_ws) self.peak_ws = mcex.PeakWorkingSetSize;
        }
        if (priv > self.peak_priv) self.peak_priv = priv;
        if (cpu_pct > self.peak_cpu) self.peak_cpu = cpu_pct;

        var vloc: VMemInfo = .{};
        var vnl: VMemInfo = .{};
        var have_v = false;
        if (self.ad) |a| {
            if (succeeded(a.vtbl.QueryVideoMemoryInfo(a, 0, SEG_LOCAL, &vloc)) and
                succeeded(a.vtbl.QueryVideoMemoryInfo(a, 0, SEG_NON_LOCAL, &vnl)))
            {
                have_v = true;
                if (vloc.CurrentUsage > self.peak_vram) self.peak_vram = vloc.CurrentUsage;
            }
        }

        const fps = @as(f64, @floatFromInt(self.frames - self.frames_last)) / dt_s;
        self.frames_last = self.frames;
        const t_s = @as(f64, @floatFromInt(now - self.t0)) / @as(f64, @floatFromInt(self.qpc_freq));
        const mb: f64 = 1.0 / (1024.0 * 1024.0);

        if (have_v) {
            std.debug.print(
                "[mon] t={d:.1}s cpu={d:.1}% ws={d:.1}M priv={d:.1}M vram={d:.1}/{d:.1}M vram_nl={d:.1}/{d:.1}M fps={d:.1}\n",
                .{
                    t_s,                                             cpu_pct,
                    @as(f64, @floatFromInt(ws)) * mb,                 @as(f64, @floatFromInt(priv)) * mb,
                    @as(f64, @floatFromInt(vloc.CurrentUsage)) * mb,  @as(f64, @floatFromInt(vloc.Budget)) * mb,
                    @as(f64, @floatFromInt(vnl.CurrentUsage)) * mb,   @as(f64, @floatFromInt(vnl.Budget)) * mb,
                    fps,
                },
            );
        } else {
            std.debug.print(
                "[mon] t={d:.1}s cpu={d:.1}% ws={d:.1}M priv={d:.1}M fps={d:.1}\n",
                .{
                    t_s,                             cpu_pct,
                    @as(f64, @floatFromInt(ws)) * mb, @as(f64, @floatFromInt(priv)) * mb,
                    fps,
                },
            );
        }
    }

    pub fn exit(self: *Mon) void {
        if (!self.on) return;
        var now: i64 = 0;
        _ = QueryPerformanceCounter(&now);
        const t_s = @as(f64, @floatFromInt(now - self.t0)) / @as(f64, @floatFromInt(self.qpc_freq));
        const mb: f64 = 1.0 / (1024.0 * 1024.0);
        std.debug.print(
            "[mon] exit t={d:.1}s frames={d} peak_cpu={d:.1}% peak_ws={d:.1}M peak_priv={d:.1}M peak_vram={d:.1}M\n",
            .{
                t_s,                                        self.frames,
                self.peak_cpu,
                @as(f64, @floatFromInt(self.peak_ws)) * mb,
                @as(f64, @floatFromInt(self.peak_priv)) * mb,
                @as(f64, @floatFromInt(self.peak_vram)) * mb,
            },
        );
        if (self.ad) |a| _ = a.vtbl.Release(a);
        self.ad = null;
    }
};
