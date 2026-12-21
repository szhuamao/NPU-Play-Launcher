<#
  打包启动器发布包: dist\NPU-Play-Launcher-v<VERSION>.zip
  内容: bat + 4 个 ps1 + VERSION + README + LICENSE(若有)
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$ver = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw).Trim()
if ($ver -notmatch '^\d+\.\d+\.\d+$') { throw "VERSION 格式不正确: $ver" }
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$stage = Join-Path $dist 'stage'
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
$files = 'npu-play-launcher.bat','npu-play-launcher.ps1','npu-play-setup.ps1','npu-play-update.ps1','npu-play-qnn-test.ps1','npu-play-qnn-test.bat','npu-play-bench.ps1','npu-play-sys.ps1','npu-play-shot.ps1','VERSION','README.md','LICENSE'
foreach ($f in $files) {
    $p = Join-Path $root $f
    if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination $stage } elseif ($f -ne 'LICENSE') { throw "缺少文件: $f" }
}
$zip = Join-Path $dist ("NPU-Play-Launcher-v{0}.zip" -f $ver)
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
Remove-Item -LiteralPath $stage -Recurse -Force
$h = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower()
Write-Output ("{0}`nSHA256 {1}" -f $zip, $h)
