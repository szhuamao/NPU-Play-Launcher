<#
  npu-play-qnn-test.ps1 —— 实验: 用 onnxruntime-qnn 官方 QNN EP (QAIRT 2.53) 替换系统自带的旧 QNN EP, 看 doctor 能否通过。
  用法 (不需要管理员):  .\npu-play-qnn-test.ps1 [-Exe <npu-play.exe 路径>] [-Persist]
    不带 -Persist  只对本次 doctor 生效, 不改系统。
    带   -Persist  doctor 通过后, 把 NPU_PLAY_QNN_DLL 写入用户环境变量, 以后启动 npu-play 就用这套 EP。
#>
param([string]$Exe, [switch]$Persist)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Ver  = '2.9.0'
$Url  = 'https://files.pythonhosted.org/packages/28/e6/e4b4be576d321cb1729246a1ad7edafa664f7fa23bd4acbae59b9e7fc682/onnxruntime_qnn-2.9.0-cp313-cp313-win_arm64.whl'
$Size = 65043497
$base = Join-Path $env:LOCALAPPDATA 'npu-play-launcher'
$dest = Join-Path $base ("qnn-ep-$Ver")
$dll  = Join-Path $dest 'onnxruntime_providers_qnn.dll'

if ($env:PROCESSOR_ARCHITECTURE -ne 'ARM64' -and $env:PROCESSOR_ARCHITEW6432 -ne 'ARM64') { Write-Host '[FAIL] 仅限 Windows ARM64 机器。' -ForegroundColor Red; exit 1 }

if (-not $Exe) {
    $c = Get-ChildItem -LiteralPath $PSScriptRoot -Filter 'npu-play.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { $c = Get-ChildItem -LiteralPath (Split-Path $PSScriptRoot) -Filter 'npu-play.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if ($c) { $Exe = $c.FullName }
}
if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) { Write-Host '[FAIL] 找不到 npu-play.exe, 请用 -Exe 指定。' -ForegroundColor Red; exit 1 }
Write-Host "[INFO] npu-play.exe: $Exe"

if (-not (Test-Path -LiteralPath $dll)) {
    New-Item -ItemType Directory -Force -Path $base | Out-Null
    $whl = Join-Path $base "onnxruntime_qnn-$Ver.zip"
    Write-Host "[STEP] 下载 onnxruntime-qnn $Ver (约 62 MB) ..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $Url -OutFile $whl -UseBasicParsing
    if ((Get-Item -LiteralPath $whl).Length -ne $Size) { Write-Host '[FAIL] 下载文件大小不对, 请重试 (检查网络/代理)。' -ForegroundColor Red; exit 1 }
    Write-Host '[STEP] 解压 ...' -ForegroundColor Cyan
    $tmp = Join-Path $base 'qnn-extract'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    Expand-Archive -LiteralPath $whl -DestinationPath $tmp -Force
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    Move-Item -LiteralPath (Join-Path $tmp 'onnxruntime_qnn') -Destination $dest
    Remove-Item -LiteralPath $tmp -Recurse -Force; Remove-Item -LiteralPath $whl -Force
}
Write-Host "[OK] QNN EP: $dll"

$env:NPU_PLAY_QNN_DLL = $dll
Write-Host '[STEP] 用这套 QNN EP 运行 npu-play doctor ...' -ForegroundColor Cyan
$ErrorActionPreference = 'Continue'
$out = & $Exe doctor 2>&1 | Out-String
$logf = Join-Path $base ('qnn-test-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$out | Set-Content -LiteralPath $logf -Encoding UTF8
$out
Write-Host "[INFO] 完整输出已保存: $logf"
if ($out -match 'Overall Doctor Verdict:\s*READY') {
    Write-Host '[OK] doctor 通过: 这套官方 QNN EP 在本机可用 (不代表系统自带 EP 有问题, 需另跑一次不带 NPU_PLAY_QNN_DLL 的 doctor 对比)。' -ForegroundColor Green
    if ($Persist) {
        [Environment]::SetEnvironmentVariable('NPU_PLAY_QNN_DLL', $dll, 'User')
        Write-Host "[OK] 已写入用户环境变量 NPU_PLAY_QNN_DLL (新开的程序生效)。" -ForegroundColor Green
    } else { Write-Host '[INFO] 加 -Persist 重新运行即可永久使用 (不会重新下载)。' }
    exit 0
}
Write-Host '[WARN] doctor 仍未通过。请把上面的输出 / 日志文件发给我。' -ForegroundColor Yellow
exit 11
