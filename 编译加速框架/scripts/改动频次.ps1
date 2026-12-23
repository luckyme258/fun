# 统计 src 下每个 .zig 被改过多少次（按提交数）。
# 用法：pwsh -File scripts\改动频次.ps1  [路径]
param([string]$Repo = "E:\codes\fun")

$git = "D:\Git\cmd\git.exe"
Set-Location -LiteralPath $Repo

Write-Output "=== 改动频次Top20 ==="
$all = & $git log --pretty=format: --name-only -- 'src/*.zig' 'src/**/*.zig' |
    Where-Object { $_ -match '\.zig$' }

$all | Group-Object | Sort-Object Count -Descending |
    Select-Object -First 20 @{n='次数'; e={$_.Count}}, @{n='文件'; e={$_.Name}} |
    Format-Table -AutoSize

$uniq = ($all | Sort-Object -Unique).Count
Write-Output ("不同文件 {0} 个，改动共 {1} 次，提交 {2} 次" -f $uniq, $all.Count, (& $git rev-list --count HEAD))

Write-Output "=== 前N个文件的累计占比 ==="
$sorted = $all | Group-Object | Sort-Object Count -Descending
$total = $all.Count
$sum = 0
$i = 0
foreach ($g in $sorted) {
    $i++
    if ($i -gt 8) { break }
    $sum += $g.Count
    Write-Output ("{0}. {1,-34} {2,3} 次  累计 {3,5:P1}" -f $i, $g.Name, $g.Count, ($sum / $total))
}

Write-Output "=== 各目录代码量 ==="
Get-ChildItem "$Repo\src" -Recurse -Filter *.zig |
    Group-Object { $_.Directory.Name } |
    ForEach-Object {
        [pscustomobject]@{
            目录   = $_.Name
            文件数 = $_.Count
            字节   = ($_.Group | Measure-Object Length -Sum).Sum
        }
    } | Sort-Object 字节 -Descending | Format-Table -AutoSize
