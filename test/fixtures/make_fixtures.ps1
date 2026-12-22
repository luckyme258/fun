# SPDX-License-Identifier: GPL-3.0-or-later
# 生成 T5 探针用的 JPEG 夹具（像素值写死，对账才能算准）。
# PNG 夹具不走这里：GDI+ 存带 alpha 的小图时会把纯蓝象限写成全透明（A0），
# 所以 PNG 由探针自己按规范拼字节生成（probe_t5_image.zig 的 writeQuadPng）。
# 用法：powershell -ExecutionPolicy Bypass -File test\fixtures\make_fixtures.ps1
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path

# JPEG：16x16，四象限 8x8（有损，对账给容差 10）
$bmp = New-Object System.Drawing.Bitmap 16, 16, ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$quad = @(
    @{ x0 = 0; y0 = 0; c = [System.Drawing.Color]::FromArgb(200, 60, 30) },
    @{ x0 = 8; y0 = 0; c = [System.Drawing.Color]::FromArgb(30, 180, 90) },
    @{ x0 = 0; y0 = 8; c = [System.Drawing.Color]::FromArgb(40, 80, 220) },
    @{ x0 = 8; y0 = 8; c = [System.Drawing.Color]::FromArgb(240, 240, 240) }
)
foreach ($q in $quad) {
    for ($y = 0; $y -lt 8; $y++) { for ($x = 0; $x -lt 8; $x++) { $bmp.SetPixel($q.x0 + $x, $q.y0 + $y, $q.c) } }
}
$enc = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
$ps = New-Object System.Drawing.Imaging.EncoderParameters 1
$ps.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), 95
$bmp.Save((Join-Path $dir 'jpeg_quad.jpg'), $enc, $ps)
$bmp.Dispose()

Write-Output ("wrote " + (Join-Path $dir 'jpeg_quad.jpg'))
