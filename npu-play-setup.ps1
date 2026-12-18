<#
.SYNOPSIS
  npu-play 环境检查 / 自动安装脚本 (Windows 11 ARM64 + 骁龙 X)

.DESCRIPTION
  npu-play.exe 运行依赖三样东西, 它自己不会安装:
    1. Windows App Runtime 2.x (ARM64)  -> 提供 onnxruntime.dll
         包名  Microsoft.WindowsAppRuntime.2          本脚本用 winget 安装
    2. Windows ML 高通 QNN 执行提供程序 (ARM64)
         包名  Microsoft.WinML.Qualcomm.QNN.EP.2      本脚本通过 Windows Update 安装
         (对应更新 KB5096135「Qualcomm QNN Execution Provider update」)
    3. 高通 Hexagon NPU 驱动 >= 30.0.140.0            本脚本只检查并提示, 不自动装驱动

  默认只检查; 加 -Install 才会安装缺失项 (需要管理员, 脚本会自己弹 UAC 提权)。

.PARAMETER Install   安装缺失组件
.PARAMETER Exe       npu-play.exe 路径; 提供时在环境就绪后运行 `doctor` 做最终验证
.PARAMETER LogFile   日志文件 (默认 %LOCALAPPDATA%\npu-play-launcher\setup-时间.log)
.PARAMETER Fast      跳过较慢的 NPU 驱动查询和 doctor (启动器自动检查用)
.PARAMETER SkipPlatformCheck  仅用于测试: 跳过 "必须是 ARM64" 的判断

.NOTES  退出码
   0  环境就绪
  10  缺少组件 (仅检查模式)
  11  已尝试安装, 仍缺少组件
  12  安装完成但需要重启系统
  13  平台不支持 (不是 Windows 11 ARM64 / 版本过低)
  14  需要管理员权限但未获得 (UAC 被拒绝)
  日志最后一行固定为 "[RESULT] <退出码>"。
#>
[CmdletBinding()]
param(
    [switch]$Install,
    [string]$Exe = '',
    [string]$LogFile = '',
    [switch]$Fast,
    [switch]$SkipPlatformCheck,
    [switch]$Elevated
)

$ErrorActionPreference = 'Stop'
$script:Self = $MyInvocation.MyCommand.Path
if (-not $LogFile) {
    $dir = Join-Path $env:LOCALAPPDATA 'npu-play-launcher'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $LogFile = Join-Path $dir ('setup-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
$utf8 = New-Object Text.UTF8Encoding($false)

$WarName = 'Microsoft.WindowsAppRuntime.2'
$QnnName = 'Microsoft.WinML.Qualcomm.QNN.EP.2'
$QnnRel  = 'ExecutionProvider\onnxruntime_providers_qnn.dll'
$MinNpuDriver = [version]'30.0.140.0'

# 官方 onnxruntime-qnn (QAIRT) 的 QNN EP: 系统没有 Microsoft.WinML.Qualcomm.QNN.EP.2 时的后备 (已在 Snapdragon X Elite 上验证 doctor 通过)
$OrtQnnVer  = '2.9.0'
$OrtQnnUrl  = 'https://files.pythonhosted.org/packages/28/e6/e4b4be576d321cb1729246a1ad7edafa664f7fa23bd4acbae59b9e7fc682/onnxruntime_qnn-2.9.0-cp313-cp313-win_arm64.whl'
$OrtQnnSize = 65043497
$OrtQnnBase = Join-Path $env:LOCALAPPDATA 'npu-play-launcher'
$OrtQnnDll  = Join-Path $OrtQnnBase ("qnn-ep-$OrtQnnVer\onnxruntime_providers_qnn.dll")

# ------------------------------------------------------------ 输出
function Say([string]$Level, [string]$Msg) {
    $color = switch ($Level) { 'OK' {'Green'} 'WARN' {'Yellow'} 'FAIL' {'Red'} 'STEP' {'Cyan'} default {'Gray'} }
    $line = '[{0}] {1}' -f $Level, $Msg
    Write-Host $line -ForegroundColor $color
    try { [IO.File]::AppendAllText($LogFile, $line + [Environment]::NewLine, $utf8) } catch { }
}
function Finish([int]$Code) {
    Say 'RESULT' $Code
    exit $Code
}
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ------------------------------------------------------------ 状态探测
function Get-NativeArch {
    $a = $env:PROCESSOR_ARCHITEW6432
    if (-not $a) { $a = $env:PROCESSOR_ARCHITECTURE }
    return $a
}

function Get-WarState {
    $p = Get-AppxPackage -Name $WarName -ErrorAction SilentlyContinue |
         Where-Object { "$($_.Architecture)" -eq 'Arm64' -and $_.InstallLocation -and
                        (Test-Path -LiteralPath (Join-Path $_.InstallLocation 'onnxruntime.dll')) } |
         Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
    return $p
}

function Get-QnnState {
    $p = Get-AppxPackage -Name $QnnName -ErrorAction SilentlyContinue |
         Where-Object { "$($_.Architecture)" -eq 'Arm64' -and $_.InstallLocation -and
                        (Test-Path -LiteralPath (Join-Path $_.InstallLocation $QnnRel)) } |
         Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
    return $p
}

# 名字对不上时的兜底: 任何带 QNN EP 的 WinML 包
function Install-OrtQnnEp {
    Say 'STEP' "系统没有可用的 QNN EP 包, 改用官方 onnxruntime-qnn $OrtQnnVer (约 62 MB, 下载一次) ..."
    try {
        $ProgressPreference = 'SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        New-Item -ItemType Directory -Force -Path $OrtQnnBase | Out-Null
        $whl = Join-Path $OrtQnnBase "onnxruntime_qnn-$OrtQnnVer.zip"
        Invoke-WebRequest -Uri $OrtQnnUrl -OutFile $whl -UseBasicParsing
        if ((Get-Item -LiteralPath $whl).Length -ne $OrtQnnSize) { Remove-Item -LiteralPath $whl -Force; Say 'FAIL' '下载文件大小不对 (检查网络 / 代理), 请重试。'; return $null }
        $tmp = Join-Path $OrtQnnBase 'qnn-extract'
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        Expand-Archive -LiteralPath $whl -DestinationPath $tmp -Force
        $dest = Split-Path $OrtQnnDll
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
        Move-Item -LiteralPath (Join-Path $tmp 'onnxruntime_qnn') -Destination $dest
        Remove-Item -LiteralPath $tmp -Recurse -Force; Remove-Item -LiteralPath $whl -Force
    } catch { Say 'FAIL' ('下载 / 解压 onnxruntime-qnn 失败: ' + $_.Exception.Message); return $null }
    if (Test-Path -LiteralPath $OrtQnnDll) { return $OrtQnnDll }
    Say 'FAIL' "解压后没有找到 $OrtQnnDll"; return $null
}

function Use-QnnDll([string]$Dll, [string]$Label) {
    [Environment]::SetEnvironmentVariable('NPU_PLAY_QNN_DLL', $Dll, 'User')
    $env:NPU_PLAY_QNN_DLL = $Dll
    Say 'OK' "已设置用户环境变量 NPU_PLAY_QNN_DLL = $Dll (新开的程序生效)"
    return [pscustomobject]@{ Name = $Label; Version = $Label; InstallLocation = (Split-Path (Split-Path $Dll)) }
}

function Get-QnnAlternatives {
    @(Get-AppxPackage -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match 'WinML.*(Qualcomm|QNN)|Qualcomm.*QNN.*EP' -and "$($_.Architecture)" -eq 'Arm64' })
}

function Get-NpuDriver {
    try {
        Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop |
            Where-Object { $_.DeviceName -match '(?<![A-Za-z])NPU(?![A-Za-z])|Hexagon|Neural\s*Process' } |
            Select-Object -First 1
    } catch { $null }
}

# ------------------------------------------------------------ 安装步骤
function Install-War {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Say 'FAIL' 'winget (应用安装程序) 不可用, 无法自动安装 Windows App Runtime 2。'
        Say 'INFO' '请从 Microsoft Store 更新「应用安装程序」, 或手动安装: https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads'
        return
    }
    Say 'STEP' '用 winget 安装 Windows App Runtime 2.x (ARM64) ...'
    $ErrorActionPreference = 'Continue'
    $out = & winget install --id Microsoft.WindowsAppRuntime.2 --exact --silent `
            --accept-package-agreements --accept-source-agreements 2>&1
    $out | ForEach-Object { $s = "$_".Trim(); if ($s -and $s -notmatch '^[\\|/\-\s█▒]+$') { Say 'INFO' "winget: $s" } }
    # winget 对 "已安装 / 无需升级" 也会返回非 0, 所以以重新探测结果为准
}

function Install-QnnViaWindowsUpdate {
    Say 'STEP' '通过 Windows Update 查找 Qualcomm QNN Execution Provider 更新 (可能需要几十秒) ...'
    $session  = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()

    # 先看更新历史, 帮助判断「装过但包不可见」的情况
    try {
        $hist = $searcher.QueryHistory(0, 200)
        for ($i = 0; $i -lt $hist.Count; $i++) {
            $h = $hist.Item($i)
            if ($h.Title -match 'QNN|Qualcomm.*Execution Provider') {
                Say 'INFO' ("更新历史: {0}  结果码={1}  {2:yyyy-MM-dd}" -f $h.Title, $h.ResultCode, $h.Date)
            }
        }
    } catch { }

    function Find-Updates {
        $r = $searcher.Search('IsInstalled=0 and IsHidden=0')
        $found = @()
        for ($i = 0; $i -lt $r.Updates.Count; $i++) {
            $u = $r.Updates.Item($i)
            if ($u.Title -match 'QNN|Qualcomm.*Execution Provider') { $found += $u }
        }
        return ,$found
    }

    $updates = Find-Updates
    if ($updates.Count -eq 0) {
        Say 'INFO' 'Windows Update 目前没有提供 QNN EP 更新, 触发一次扫描后重试 ...'
        try { Start-Process -FilePath "$env:SystemRoot\System32\UsoClient.exe" -ArgumentList 'StartScan' -WindowStyle Hidden } catch { }
        Start-Sleep -Seconds 40
        $updates = Find-Updates
    }
    if ($updates.Count -eq 0) {
        Say 'WARN' 'Windows Update 仍未提供 QNN EP 更新。常见原因:'
        Say 'INFO' '  1) 系统不是最新累积更新 (需 Windows 11 24H2/25H2 并装好最新补丁) -> 先在「设置 > Windows 更新」里更新并重启'
        Say 'INFO' '  2) 更新被暂停 / 被组织策略(WSUS)限制'
        Say 'INFO' '  3) 高通 NPU 驱动过旧或未安装 (需 >= 30.0.140.0), Windows Update 会按硬件匹配组件'
        return $false
    }

    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $updates) {
        Say 'INFO' ("发现更新: {0}" -f $u.Title)
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        [void]$coll.Add($u)
    }
    Say 'STEP' '下载更新 ...'
    $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll
    $dr = $dl.Download()
    if ($dr.ResultCode -ne 2) { Say 'FAIL' ("下载失败, 结果码 {0} (HRESULT 0x{1:X8})" -f $dr.ResultCode, $dr.HResult); return $false }
    Say 'STEP' '安装更新 ...'
    $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
    $ir = $inst.Install()
    if ($ir.ResultCode -ne 2 -and $ir.ResultCode -ne 3) { Say 'FAIL' ("安装失败, 结果码 {0} (HRESULT 0x{1:X8})" -f $ir.ResultCode, $ir.HResult); return $false }
    Say 'OK' ("更新安装完成 (结果码 {0})" -f $ir.ResultCode)
    if ($ir.RebootRequired) { $script:NeedReboot = $true; Say 'WARN' '该更新要求重启系统后才生效。' }
    return $true
}

function Wait-ForQnn([int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        $q = Get-QnnState
        if ($q) { return $q }
        Start-Sleep -Seconds 3
    }
    return $null
}

# ------------------------------------------------------------ 运行环境快照 (QNN HTP 失败时, 一次性收集定位所需信息)
function Show-QnnEnvReport([string]$DoctorOutput) {
    Say 'STEP' '收集运行环境信息 (用于定位 QNN HTP 失败原因) ...'
    $ErrorActionPreference = 'Continue'
    try {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        Say 'INFO' ("Windows: {0} {1}  构建 {2}.{3}" -f $cv.ProductName, $cv.DisplayVersion, $cv.CurrentBuildNumber, $cv.UBR)
    } catch { }
    $pend = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pend += 'WindowsUpdate' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pend += 'CBS' }
    if ($pend.Count) { Say 'WARN' ("系统有待重启的更新 ({0}): 请先重启系统再点「环境检测」, 未重启时新装的组件 / 驱动可能不生效。" -f ($pend -join ',')) }
    else { Say 'INFO' '没有待重启的系统更新。' }
    foreach ($pk in @(Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^Microsoft(CorporationII)?\.(WindowsAppRuntime\.(2|CBS\.2)|WinML)' } | Sort-Object Name, Version)) {
        Say 'INFO' ("包: {0}  {1}  {2}" -f $pk.Name, $pk.Version, $pk.Architecture)
    }
    $war = Get-WarState; $qnn = Get-QnnState
    if ($war) {
        $o = Join-Path $war.InstallLocation 'onnxruntime.dll'
        try { Say 'INFO' ("onnxruntime.dll 版本: {0}  ({1})" -f (Get-Item -LiteralPath $o).VersionInfo.FileVersion, $o) } catch { }
    }
    if ($qnn) {
        $dir = Join-Path $qnn.InstallLocation 'ExecutionProvider'
        Say 'INFO' ("QNN EP 目录: {0}" -f $dir)
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Select-Object -First 40)) {
            Say 'INFO' ("  {0}  {1}  {2:N0} KB" -f $f.Name, $f.VersionInfo.FileVersion, ($f.Length / 1KB))
        }
        if (-not (Get-ChildItem -LiteralPath $dir -Filter 'QnnHtp*.dll' -ErrorAction SilentlyContinue)) { Say 'WARN' 'QNN EP 目录里没有 QnnHtp*.dll: QNN EP 包不完整, 可尝试卸载后经 Windows Update 重装。' }
    }
    # NPU 驱动包里的 DSP 端库 (Skel) 和签名目录: 缺失说明驱动包不完整
    try {
        $repo = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
        foreach ($dd in @(Get-ChildItem -LiteralPath $repo -Directory -Filter 'qcnspmcdm*' -ErrorAction SilentlyContinue)) {
            $sk = @(Get-ChildItem -LiteralPath $dd.FullName -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'Skel|qnnhtp|htp.*\.(so|cat)$' } | Select-Object -ExpandProperty Name)
            Say 'INFO' ("NPU 驱动包: {0}  (Skel/HTP 相关文件: {1})" -f $dd.Name, $(if ($sk.Count) { $sk -join ', ' } else { '无' }))
            if (-not $sk.Count) { Say 'WARN' '该驱动包里没有找到 HTP Skel 文件, 驱动可能不完整 / 版本不匹配, 请从设备厂商处重装完整的 NPU 驱动。' }
        }
    } catch { }
    # doctor 输出里真正的失败原因 (ORT / QNN 日志与各档配置的拒绝原因)
    $keys = @($DoctorOutput -split "`r?`n" | Where-Object { $_ -match '\[E:|\bE:|rejected by driver|Failed to|failed to|error code|QNN_|Qnn.*(error|fail)' -and $_ -notmatch 'All QNN HTP config profiles failed' } |
              ForEach-Object { ($_ -replace '^\[INFO\]\s*', '').Trim() } | Select-Object -Unique -First 12)
    if ($keys.Count) { Say 'WARN' '日志中的关键错误 (按出现顺序):'; foreach ($k in $keys) { Say 'WARN' ('  ' + $k) } }
    else { Say 'INFO' '日志中没有额外的 ORT / QNN 错误行。' }
}

# ------------------------------------------------------------ NPU 驱动诊断 (doctor 报 QNN HTP 失败时)
function Show-NpuDiagnosis([bool]$TryInstall) {
    Say 'STEP' '诊断 Hexagon NPU 驱动 (QNN HTP 创建失败, 多数是驱动过旧 / 未装 / 设备异常) ...'
    $ErrorActionPreference = 'Continue'
    $ents = @()
    try { $ents = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.Name -match '(?<![A-Za-z])NPU(?![A-Za-z])|Hexagon|Neural\s*Process' }) } catch { }
    if ($ents.Count -eq 0) {
        Say 'WARN' '设备管理器里没有找到 NPU / Hexagon / 神经处理器 设备: 未安装 NPU 驱动, 或设备被禁用 / 本机无 Hexagon NPU。'
    }
    foreach ($e in $ents) {
        $lvl = if ($e.ConfigManagerErrorCode -eq 0) { 'INFO' } else { 'WARN' }
        Say $lvl ("NPU 设备: {0}  状态={1}  错误码={2}" -f $e.Name, $e.Status, $e.ConfigManagerErrorCode)
    }
    $drvs = @()
    try { $drvs = @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop | Where-Object { $_.DeviceName -match '(?<![A-Za-z])NPU(?![A-Za-z])|Hexagon|Neural\s*Process' } | Sort-Object DeviceName, DriverVersion -Unique) } catch { }
    foreach ($d in $drvs) {
        $dt = ''; try { $dt = ([Management.ManagementDateTimeConverter]::ToDateTime($d.DriverDate)).ToString('yyyy-MM-dd') } catch { }
        Say 'INFO' ("NPU 驱动: {0}  版本 {1}  日期 {2}  提供商 {3}  ({4})" -f $d.DeviceName, $d.DriverVersion, $dt, $d.DriverProviderName, $d.InfName)
        $dv = $null; [void][version]::TryParse($d.DriverVersion, [ref]$dv)
        if ($dv -and $dv -lt $MinNpuDriver) { Say 'WARN' ("该驱动版本低于 npu-play 要求的 {0}, 这就是 QNN HTP 失败的原因。" -f $MinNpuDriver) }
    }
    # Windows Update 上的驱动更新
    Say 'STEP' '通过 Windows Update 查找 NPU 驱动更新 ...'
    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $r = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Driver'")
        $found = @()
        for ($i = 0; $i -lt $r.Updates.Count; $i++) {
            $u = $r.Updates.Item($i)
            if ($u.Title -match 'Qualcomm|Hexagon|(?<![A-Za-z])NPU(?![A-Za-z])|Neural\s*Process|Snapdragon') { $found += $u }
        }
        if ($found.Count -eq 0) {
            Say 'INFO' 'Windows Update 没有提供 NPU 驱动更新。'
        } else {
            $coll = New-Object -ComObject Microsoft.Update.UpdateColl
            foreach ($u in $found) { Say 'INFO' ("可用驱动更新: {0}" -f $u.Title); if (-not $u.EulaAccepted) { $u.AcceptEula() }; [void]$coll.Add($u) }
            if ($TryInstall) {
                Say 'STEP' '下载并安装 NPU 驱动更新 ...'
                $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll
                $dr = $dl.Download()
                if ($dr.ResultCode -ne 2) { Say 'FAIL' ("驱动下载失败, 结果码 {0} (HRESULT 0x{1:X8})" -f $dr.ResultCode, $dr.HResult) }
                else {
                    $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
                    $ir = $inst.Install()
                    if ($ir.ResultCode -eq 2 -or $ir.ResultCode -eq 3) {
                        Say 'OK' '驱动更新已安装。'
                        $script:NeedReboot = $true
                        Say 'WARN' '请重启系统后, 再点「环境检测」确认。'
                    } else { Say 'FAIL' ("驱动安装失败, 结果码 {0} (HRESULT 0x{1:X8})" -f $ir.ResultCode, $ir.HResult) }
                }
            } else { Say 'INFO' '点「安装/修复环境」可自动安装这些驱动更新。' }
        }
    } catch { Say 'WARN' ('查询 Windows Update 驱动失败: ' + $_.Exception.Message) }
    Say 'INFO' '仍未解决时: 1) 设置 > Windows 更新 > 高级选项 > 可选更新 里安装 Qualcomm NPU 驱动  2) 从设备厂商(OEM)官网下载并安装最新 NPU 驱动  3) 重启后再点「环境检测」'
}

# ------------------------------------------------------------ 主流程
$script:NeedReboot = $false
Say 'STEP' ('npu-play 环境{0} (日志: {1})' -f $(if ($Install) { '安装' } else { '检查' }), $LogFile)

# 1. 平台
$arch  = Get-NativeArch
$build = [Environment]::OSVersion.Version.Build
Say 'INFO' ("系统: 架构={0}, Windows 构建号={1}" -f $arch, $build)
if (-not $SkipPlatformCheck) {
    if ($arch -ne 'ARM64') { Say 'FAIL' "npu-play 仅支持 Windows 11 ARM64 (骁龙 X), 当前为 $arch, 无法安装/运行。"; Finish 13 }
    if ($build -lt 26100)  { Say 'FAIL' "需要 Windows 11 24H2 (构建 26100) 或更新, 当前构建 $build。请先升级系统。"; Finish 13 }
}

# 2. NPU 驱动 (只检查)
if (-not $Fast) {
    $drv = Get-NpuDriver
    if ($drv) {
        $dv = $null; [void][version]::TryParse($drv.DriverVersion, [ref]$dv)
        if ($dv -and $dv -lt $MinNpuDriver) { Say 'WARN' ("NPU 驱动 {0} 版本 {1} 低于要求的 {2}, 请通过 Windows Update 或 Surface/OEM 官网更新驱动。" -f $drv.DeviceName, $drv.DriverVersion, $MinNpuDriver) }
        else { Say 'OK' ("NPU 驱动: {0} {1}" -f $drv.DeviceName, $drv.DriverVersion) }
    } else {
        Say 'WARN' '没有检测到 Qualcomm Hexagon NPU 设备 (设备管理器 > 神经处理器)。QNN EP 无法工作, 请先安装/更新 NPU 驱动。'
    }
}

# 3. 现状
$war = Get-WarState
$qnn = Get-QnnState
if ($war) { Say 'OK' ("Windows App Runtime 2: {0} (含 onnxruntime.dll)" -f $war.Version) } else { Say 'WARN' '缺少: Windows App Runtime 2.x (ARM64)' }
if ($qnn) { Say 'OK' ("Windows ML QNN EP: {0}" -f $qnn.Version) } else { Say 'WARN' ("缺少: Windows ML QNN EP ({0})" -f $QnnName) }

# 用户 / 实验脚本 (npu-play-qnn-test.ps1 -Persist) 自己指定的 QNN EP: 存在就尊重, 不要被系统包覆盖回去
$userQnn = [Environment]::GetEnvironmentVariable('NPU_PLAY_QNN_DLL', 'User')
if (-not $qnn -and $userQnn -and (Test-Path -LiteralPath $userQnn) -and $userQnn -notmatch '\\WindowsApps\\') {
    $env:NPU_PLAY_QNN_DLL = $userQnn
    Say 'OK' "使用用户指定的 QNN EP (NPU_PLAY_QNN_DLL): $userQnn"
    $qnn = [pscustomobject]@{ Name = 'custom'; Version = 'custom'; InstallLocation = (Split-Path (Split-Path $userQnn)) }
}

# 已经下载过官方 onnxruntime-qnn (例如 npu-play-qnn-test 跑过): 直接用, 不重复下载
if (-not $qnn -and (Test-Path -LiteralPath $OrtQnnDll)) {
    if ($Install) { $qnn = Use-QnnDll $OrtQnnDll "onnxruntime-qnn $OrtQnnVer" }
    else { Say 'INFO' "本机已有官方 onnxruntime-qnn $OrtQnnVer ($OrtQnnDll), 加 -Install 即可设为 npu-play 使用的 QNN EP。" }
}

if (-not $qnn) {
    $alt = Get-QnnAlternatives
    foreach ($a in $alt) {
        $dll = Join-Path $a.InstallLocation $QnnRel
        if (Test-Path -LiteralPath $dll) {
            Say 'WARN' ("发现名字不同的 QNN EP 包 {0} {1}, npu-play 按固定包名查找所以不认它。" -f $a.Name, $a.Version)
            if ($Install) {
                [Environment]::SetEnvironmentVariable('NPU_PLAY_QNN_DLL', $dll, 'User')
                $env:NPU_PLAY_QNN_DLL = $dll
                Say 'OK' "已设置用户环境变量 NPU_PLAY_QNN_DLL = $dll (新开的程序生效)"
                $qnn = $a
            } else { Say 'INFO' "可加 -Install 自动设置 NPU_PLAY_QNN_DLL 指向: $dll" }
        } else { Say 'INFO' ("相关包: {0} {1} (未找到 {2})" -f $a.Name, $a.Version, $QnnRel) }
    }
}

if ($war -and $qnn) {
    Say 'OK' '依赖组件齐全。'
} elseif (-not $Install) {
    Say 'WARN' '有组件缺失。运行 .\npu-play-setup.ps1 -Install 自动安装 (或在启动器里点「安装/修复环境」)。'
    Finish 10
} else {
    # 4. 需要安装 -> 提权
    if (-not (Test-Admin)) {
        if ($Elevated) { Say 'FAIL' '提权后仍不是管理员, 放弃。'; Finish 14 }
        Say 'STEP' '安装需要管理员权限, 请在弹出的 UAC 窗口中点「是」...'
        $argList = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script:Self),'-Install','-Elevated','-LogFile',('"{0}"' -f $LogFile))
        if ($Exe)  { $argList += @('-Exe', ('"{0}"' -f $Exe)) }
        if ($Fast) { $argList += '-Fast' }
        if ($SkipPlatformCheck) { $argList += '-SkipPlatformCheck' }
        try { $child = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs -PassThru }
        catch { Say 'FAIL' ('未获得管理员权限: ' + $_.Exception.Message); Finish 14 }
        # 提权进程的输出在日志里, 这里只把它回显到控制台并等待结束
        $pos = (Get-Item -LiteralPath $LogFile).Length
        while (-not $child.HasExited) {
            Start-Sleep -Milliseconds 500
            $len = (Get-Item -LiteralPath $LogFile).Length
            if ($len -gt $pos) {
                $fs = [IO.File]::Open($LogFile, 'Open', 'Read', 'ReadWrite'); [void]$fs.Seek($pos, 'Begin')
                $txt = (New-Object IO.StreamReader($fs, $utf8)).ReadToEnd(); $pos = $fs.Position; $fs.Dispose()
                Write-Host $txt -NoNewline
            }
        }
        exit $child.ExitCode
    }

    # 已是管理员
    if (-not $war) {
        Install-War
        $war = Get-WarState
        if ($war) { Say 'OK' ("Windows App Runtime 2 已安装: {0}" -f $war.Version) } else { Say 'FAIL' 'Windows App Runtime 2 仍未检测到。' }
    }
    if (-not $qnn) {
        try { $ok = Install-QnnViaWindowsUpdate } catch { $ok = $false; Say 'FAIL' ('Windows Update 调用失败: ' + $_.Exception.Message) }
        if ($ok) {
            Say 'STEP' '等待系统注册 QNN EP 包 (最多 90 秒) ...'
            $qnn = Wait-ForQnn 90
        }
        if (-not $qnn -and -not $script:NeedReboot) {
            $dl = Install-OrtQnnEp
            if ($dl) { $qnn = Use-QnnDll $dl "onnxruntime-qnn $OrtQnnVer" }
        }
        if ($qnn) { Say 'OK' ("QNN EP 已就绪: {0}" -f $qnn.Version) }
        elseif ($script:NeedReboot) { Say 'WARN' '请重启系统后再运行本脚本或启动器确认。'; Finish 12 }
        else {
            Say 'FAIL' 'QNN EP 仍未安装成功。'
            Say 'INFO' '备选办法: 1) 先更新系统并重启, 再运行本脚本  2) 更新 NPU 驱动  3) 把本日志发给我分析。'
        }
    }
}

# 5. 复核 + 可选 doctor
$war = Get-WarState; $qnn = Get-QnnState
if (-not ($war -and $qnn) -and -not $env:NPU_PLAY_QNN_DLL) {
    Finish 11
}
if ($Exe -and (Test-Path -LiteralPath $Exe) -and -not $Fast) {
    Say 'STEP' '运行 npu-play doctor 做最终验证 ...'
    $ErrorActionPreference = 'Continue'
    $out = & $Exe doctor 2>&1 | Out-String
    $out.TrimEnd().Split("`n") | ForEach-Object { Say 'INFO' ($_.TrimEnd()) }
    if ($out -match 'Overall Doctor Verdict:\s*READY') { Say 'OK' 'doctor 通过, 可以使用。' }
    else {
        Say 'WARN' 'doctor 仍报告问题, 请查看上面的输出。'
        if ($out -match 'QNN HTP|HTP config profiles|Hexagon NPU driver') {
            Say 'WARN' 'Windows App Runtime 与 QNN EP 已就绪, 但 Hexagon NPU 无法创建会话: 问题出在 NPU 驱动 / 设备, 不在这两个组件。'
            Show-QnnEnvReport $out
            Show-NpuDiagnosis ([bool]($Install -and (Test-Admin)))
            if ($script:NeedReboot) { Finish 12 }
        }
        Finish 11
    }
}
if ($script:NeedReboot) { Finish 12 }
Finish 0
