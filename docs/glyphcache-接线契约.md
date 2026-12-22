# glyphcache 接线契约（给 1 号）

> **第 0 条 · 失败语义（最高优先，写在最前面）：缓存的一切失败都是软的。**
> 读盘失败 / CRC 不过 / 版本不符 / 写盘失败 —— **一律回落光栅，不抛错、不 panic、不 assert、不弹窗**。缓存是纯加速品，最坏结果是慢。

只读依据：主树 `E:\codes\fun\src\gfx\text.zig`（1087 行）——`rasterize:570`、`cellFor:734`、`advOf:688`、`bulkAdvs:777`。
磁盘格式不重写：见 `docs/字形磁盘缓存格式规格.md`（186 行，v3：28 B 头 + 32 B entry + hdr_crc + entry crc32）。
落地事实（`88e0814`，以代码为准）：`magic="FGLY"`（`src/gfx/glyphcache.zig:87`）、`version=3`（`:92`）、`header_size=28`（`:94`）、`entry_header_size=32`（`:98`）、`max_file=8 MB`（`:102`）。

---

## 1　`pub fn` 暴露面定稿（五个，直接抄，不许加第六个）

`src/gfx/glyphcache.zig` 实际导出的签名（逐字抄自模块，非伪代码）：

```zig
pub fn open(alloc: std.mem.Allocator, path: []const u8) Cache;   // 不返回错误
pub fn deinit(self: *Cache) void;                                  // 只释放内存，不写盘
pub fn lookup(self: *Cache, key: Key) ?Cell;                       // null = 未中（含 CRC 不符）
pub fn put(self: *Cache, key: Key, cell: Cell) void;               // 非法条目静默丢弃
pub fn flush(self: *Cache) bool;                                   // true = 已在盘上
```

配套类型（同上，逐字）：

```zig
pub const Params = struct { font_hash: u64 = 0, px: u16 = 0, weight: u16 = 400, ss: u8 = 1, gamma: u8 = 0 };
pub const Key    = struct { cp: u32 = 0, params: Params = .{} };
pub const Cell   = struct { adv: f32 = 0, w: u16 = 0, h: u16 = 0,
                            bearing_x: f32 = 0, bearing_y: f32 = 0, bitmap: []const u8 = &.{} };
```

**分工**：`open/lookup/put/flush` 四个业务入口 + `deinit` 一个生命周期入口。
`deinit` 不能并进 `flush`：`Cache` 持 8 MB blob + 哈希索引，不显式释放会随换字号累积泄漏；而"既释放又继续用"会违反第 0 条（flush 失败后内存态必须仍可用）。

---

## 2　缓存键字段表（四个字段：字节宽度 + 计算方式）

| 字段 | 类型/宽度 | 计算方式 | 变化后 |
|---|---|---|---|
| `cp` | `u32`，4 B | Unicode 码点原值 | 不同字 |
| `px` | `u16`，2 B | **`@intFromFloat(@round(px))`** —— 与主树 `makeFont` 的 `lfHeight = -round(px*1.0)`（`text.zig:535`）同源。**不许用 f32 原值**：13.4 与 13.6 得到同一张位图，存两份是浪费且会分叉 | 字号变 → 位图完全不同 |
| `ss` | `u8`，1 B | `TextSystem.ss`（`text.zig:489`，**现状恒 1**，见 §5 R2） | 变 → 位图分辨率与 bearing 缩放变 |
| `face_id` | 折进 `font_hash` 的**高 8 位** | 主字体 = 0；回退链 `fbs[k]` 命中 = `k+1`（`text.zig:759`） | **同一 cp 在不同字体里是不同的位图**，不折会撞键画错字形 |

`font_hash`（`u64`）= `Wyhash.hash(0, 字体字节) & 0x00FF_FFFF_FFFF_FFFF | (face_id << 56)`。

**`face_id` 与字体指纹怎么算（回答"路径哈希还是字段组合"）**：
1. **首选内容哈希，不是路径哈希**：`GetFontData(hdc, 0, 0, buf, size)` 取该 HFONT 背后的 TrueType 字节 → `std.hash.Wyhash.hash(0, bytes)`。理由：字体文件名/路径相同不代表内容相同（系统升级会换文件），路径哈希会把新字体认成旧缓存。
2. 取不到（内存字体 / 非 TrueType / 返回 `GDI_ERROR`）→ 退化为**字段组合哈希**：`Wyhash( family 的 UTF-16LE 字节 ++ lfHeight ++ lfWeight ++ lfCharSet ++ lfQuality )`，并打一行 `[glyphcache] font_hash fallback face_id=<n>`。
3. **绝不许写 0**：写 0 = 所有字体共用一份缓存 = 换字体后读回别的字形的位图（P0 级错误）。
4. `weight`（`u16`）现状固定 `DWRITE_FONT_WEIGHT_NORMAL`（`text.zig:541`），`gamma`（`u8`）固定 0 —— 两者照写进 `Params`，不要留 0/400 以外的值。

---

## 3　失败语义分级（四种，各自的返回值与回落）

| 情形 | `open`/`lookup`/`flush` 的返回 | 是否回落光栅 | 磁盘后果 |
|---|---|---|---|
| **读盘失败**（文件不存在 / 打不开 / 长度 < 28 B） | `open` **不返回错误**，给空缓存（`valid=false, count=0`）；`lookup` 返回 `null` | **是**，逐字走原 `rasterize` | 无，下次 `flush` 整文件重写 |
| **CRC 不过**（`hdr_crc` 或任一 entry `crc32` 不符） | 同上；`lookup` 返回 `null` 且 `crc_rejects += 1` | **是** | 整文件视为坏，重写 |
| **版本不符**（`version != 3`，含 v1/v2 与 24 B 旧头） | 同上，整份丢弃 | **是** | 重写为 v3 |
| **写盘失败**（写 tmp 失败 / 落盘自检不过 / `MoveFileEx` 失败） | `flush` 返回 **`false`**；**内存缓存仍完整可用** | 不必回落（内存命中照常） | 删 tmp，正式文件一字节未动 |

调用侧铁律：`flush()==true` 才有权认为数据在盘上；`false` 时**只打一行日志继续，不许重试、不许报错退出**。

---

## 4　`diffpx=0` 的四个必要条件 → 1 号怎么验

| # | 必要条件 | 破坏后果 | **1 号怎么验（可执行）** |
|---|---|---|---|
| 1 | 存的是 **box 平均之后的 `dw*dh` R8（0..255）**，即 `text.zig:609-638` 的 `out`，**不是** `GGO_GRAY8` 原始 0..64 缓冲 | 少一次 0..64→0..255 换算，灰度整体偏暗 | 同一字跑两遍：一次命中、一次删 `.bin` 走光栅，把两次喂给 `atlas.addGray` 的字节 `mem.eql` 比；再把该字在屏上单画，`diffpx` 必须 0 |
| 2 | `w/h/bearing_x/bearing_y` 与 `rasterize` 返回值**逐位相同**（`bearing = gm.origin * 1/ss`，`:651-652`） | 只存位图不存 bearing → 字整体位移 1–2 px | 在 `cellFor` 命中分支与 miss 分支各打一行 `w/h/bearing_x/bearing_y`，同字两行必须完全一致；再对比两帧 `diffpx=0` |
| 3 | 键含 `face_id`（回退链 `:759` 可能换字体画同一 cp） | 主字体与回退字体撞键 → 同一个字画成另一个字形 | 选一个只有回退字体能画出的字（主字体 miss 的汉字/emoji），命中前后 `diffpx=0`；并打印该字的 `(font_hash, face_id)`，确认与主字体不同 |
| 4 | 命中路径**仍要调** `atlas.addGray(w,h,bitmap,w)`（`:640` 在 `rasterize` 内部，命中时没人替你做） | `rect=null` → 该字直接不画 | 命中路径检查 `rect != null`；再对整页 `diffpx=0`（漏字会立刻变成成千像素差） |

**不受影响的三项**（放心改）：`adv`（命中取缓存值，与 `:755`/`:763` 同源）；图集摆放位置（shelf 打包随命中顺序变，但每个 rect 自带 UV，最终像素不变）；遥测计数（`g_ras_n`/`atlas_miss` 会变，那是仪表不是像素）。

**空白字形**（`:593-596`：`w==0/h==0`）：规格 §6.1 拒收 `w/h==0`，**不入磁盘缓存**，进程内由内存 `self.cache`（`:736`）兜住，每进程最多光栅一次。

---

## 5　接线位置与时机（四条）

| 项 | 决定 | 理由 |
|---|---|---|
| 插哪里 | `cellFor:734` 在 `self.cache.get`（`:736`）之前查磁盘，miss 后走原 `rasterize` 并 `put` | 只有它同时知道 `cp` 与"用了哪个后端"（`face_id`）；`rasterize` 内没有 `cp` 之外的键信息 |
| 不插哪里 | `advOf:688` / `bulkAdvs:777`（measure 期，`FUN_ASSERT_MEASURE` 会在 `:735` panic） | 量宽不建位图，接进来就是白做 |
| 读盘 | `TextSystem.init`（`:503`）末尾一次 `open` | 此时 `face/dc/font/fbs` 已建好、指纹算得出；`open` 本身已是"整文件读入 + 全量 CRC"，540 字 ≈ 0.1–0.3 ms 量级 |
| 写盘 | 首帧后一次 + 空闲（≥2 s）一次 + `deinit` 前一次；**禁止边栅格边写** | 每次 `flush` = 整文件重写 8 MB + 全量自检，540 次会把 132 ms 变成几秒 |

---

## 6　已知偏差（接线前必须知道，都是主树只读取证）

- **R1｜批量测宽已在主树**：`bulkAdvs:777` 已用 `GetTextExtentExPointW`（`:802`，计数 `g_bulk_calls:801`）。**别重复改 measure。**
- **R2｜`ss` 现状恒 1**：`ss: u32 = 1`（`:489`）全文件无其他赋值，`makeFont` 的 `lfHeight = -round(px*1.0)`（`:535`）也未乘 `ss`。即"4x 超采样 + 4x4 box 平均"当前等价 1×1，公式只做 0..64→0..255 映射（`:635`）。**键里留 `ss` 是为将来真上 4x，别以为盘上是 4x 位图。**
- **R3｜`deinit` 顺序**：`deinit:556` 先删 `fbs` 的 DC/字体，再 `cache.deinit`。`disk.flush` 与 `disk.deinit` 必须在那之前完成。
- **R4｜两个宽度来源**：主字体 `adv` 来自 DWrite `glyphMetrics`（`:755`），回退字体来自 `extentAdv`（`:763`）。**`adv` 必须进磁盘、命中时不许重算。**
