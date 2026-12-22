# SPDX-License-Identifier: GPL-3.0-or-later
# 生成 T16 探针用的大 JPEG 夹具：1600x1200，四象限。
#
# 为什么单开一个脚本：make_fixtures.ps1 那张 16x16 是给 T5 对账像素用的（尺寸要小、
# 值要准）；这张是给「解码即缩放」用的（尺寸要大、档位要整）。两件事的取舍不一样。
#
# 为什么是 1600x1200：JPEG 解码器的 DCT 缩放档位只有 1、1/2、1/4、1/8。
# 1600x1200 的 1/4 正好是 400x300，测出来的尺寸是确定的，不是「大概变小了」。
#
# 用法：powershell -ExecutionPolicy Bypass -File test\fixtures\make_big_jpeg.ps1
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path

$bigW = 1600
$bigH = 1200
$big = New-Object System.Drawing.Bitmap $bigW, $bigH, ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($big)
$g.Clear([System.Drawing.Color]::FromArgb(240, 240, 240))

$q1 = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(200, 60, 30))   # 左上红
$q2 = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(30, 180, 90))   # 右上绿
$q3 = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(40, 80, 220))   # 左下蓝
$g.FillRectangle($q1, 0, 0, ($bigW / 2), ($bigH / 2))
$g.FillRectangle($q2, ($bigW / 2), 0, ($bigW / 2), ($bigH / 2))
$g.FillRectangle($q3, 0, ($bigH / 2), ($bigW / 2), ($bigH / 2))
$g.Dispose()

$enc = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
$ps = New-Object System.Drawing.Imaging.EncoderParameters 1
$ps.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), 95
$out = Join-Path $dir 'jpeg_big.jpg'
$big.Save($out, $enc, $ps)
$big.Dispose()
$q1.Dispose(); $q2.Dispose(); $q3.Dispose()

Write-Output ("wrote " + $out + " (" + (Get-Item $out).Length + " B)")
