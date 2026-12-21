<#
.SYNOPSIS
  npu-play 性能采集 / 报告 / 对比: 三种方式 (原生 / Auto SR / npu-play) 各自独立采集, 生成报告, 并可对任意几份报告做对比。

.DESCRIPTION
  帧数据来自 Intel PresentMon (开源, 首次使用时按固定哈希从其官方 GitHub Release 下载到 %LOCALAPPDATA%\npu-play-launcher\tools)。
  GPU / NPU / CPU 占用来自 Windows 性能计数器 (WMI 的 Win32_PerfFormattedData_*, 与系统语言无关)。
  三种方式的含义:
    native   原生: 游戏直接用目标 (输出) 分辨率渲染, 不开任何超分。
    autosr   Auto SR: 游戏用较低分辨率渲染, 由 Windows 自带的「自动超分辨率」放大 (需在 Windows 图形设置里为该游戏手动开启)。
    npuplay  npu-play: 游戏用较低分辨率渲染, 由 npu-play 抓屏后用 Hexagon NPU 放大并叠加显示 (需先让 npu-play 缩放该游戏)。
  为了让对比有意义: 请用同一游戏、同一场景 / 同一路线、同一输出分辨率, 每种方式各采集一次。

.PARAMETER Action   Capture 采集并生成报告 | Analyze 用已有 PresentMon CSV 生成报告 | Compare 对比多份报告 | Selftest 离线自检
.PARAMETER Mode     native | autosr | npuplay
.PARAMETER Game     游戏进程名 (如 MadMax.exe)
.PARAMETER Seconds  采集时长 (秒, 默认 60)
.PARAMETER Warmup   采集前预热 (秒, 默认 10; Analyze 时仅在显式指定时裁掉 CSV 开头这么多秒)
.PARAMETER Reports  Compare 用: 报告目录或 report.json 路径, 逗号分隔
.PARAMETER Baseline Compare 用: 基准报告 (序号从 1 开始, 或报告标签/目录名片段); 默认取第一个 native 报告, 没有则取第一个

.NOTES  退出码: 0 成功  2 参数/前置条件不满足  3 没有采到帧数据  4 PresentMon 不可用  5 对比失败
        日志最后一行固定为 "[RESULT] <退出码>"; 生成报告后输出一行 "[REPORT] <html 路径>"。
#>
[CmdletBinding()]
param(
    [ValidateSet('Capture','Analyze','Compare','Selftest')][string]$Action = 'Capture',
    [ValidateSet('native','autosr','npuplay')][string]$Mode = 'native',
    [string]$Game = '',
    [string]$GameTitle = '',
    [int]$Seconds = 60,
    [int]$Warmup = 10,
    [string]$Label = '',
    [string]$RenderRes = '',
    [string]$OutputRes = '',
    [string]$NpuPlayArgs = '',
    [string]$Notes = '',
    [string]$Csv = '',
    [string]$Reports = '',
    [string]$Baseline = '',
    [string]$ReportsDir = '',
    [string]$PresentMon = '',
    [string]$LogFile = '',
    [switch]$Force,
    [switch]$Elevated
)

$ErrorActionPreference = 'Stop'
$inv  = [Globalization.CultureInfo]::InvariantCulture
$utf8 = New-Object Text.UTF8Encoding($false)
$script:Self = $MyInvocation.MyCommand.Path
$script:Root = Split-Path -Parent $script:Self
$DataDir = Join-Path $env:LOCALAPPDATA 'npu-play-launcher'
if (-not $ReportsDir) { $ReportsDir = Join-Path $DataDir 'reports' }
if (-not $LogFile) {
    New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
    $LogFile = Join-Path $DataDir ('bench-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
$Version = '0.0.0'
try { $vf = Join-Path $script:Root 'VERSION'; if (Test-Path -LiteralPath $vf) { $Version = (Get-Content -LiteralPath $vf -Raw).Trim() } } catch { }

$PmVer = '2.6.1'
$PmUrl = "https://github.com/GameTechDev/PresentMon/releases/download/v$PmVer/PresentMon-$PmVer-x64.exe"
$PmSha = '809c339627136cb618b1c702a330045614d90bed42a9a4c74f0d817d8142845a'
$PmDir = Join-Path $DataDir 'tools'
$ModeLabel = @{ native = '原生 (Native)'; autosr = 'Auto SR (系统自带)'; npuplay = 'npu-play (NPU 超分)' }

# ------------------------------------------------------------ 输出
function Say([string]$Level, [string]$Msg) {
    $color = switch ($Level) { 'OK' {'Green'} 'WARN' {'Yellow'} 'FAIL' {'Red'} 'STEP' {'Cyan'} default {'Gray'} }
    $line = '[{0}] {1}' -f $Level, $Msg
    Write-Host $line -ForegroundColor $color
    try { [IO.File]::AppendAllText($LogFile, $line + [Environment]::NewLine, $utf8) } catch { }
}
function Finish([int]$Code) { Say 'RESULT' $Code; exit $Code }
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ------------------------------------------------------------ 统计
function ToD($s) {
    $d = 0.0
    if ($null -ne $s -and [double]::TryParse([string]$s, [Globalization.NumberStyles]::Float, $inv, [ref]$d)) { return $d }
    return $null
}
function F($v, [int]$d = 1) { if ($null -eq $v) { return '-' }; return ([double]$v).ToString("F$d", $inv) }
function Get-Pctl($sorted, [double]$p) {
    if ($sorted.Count -eq 0) { return 0.0 }
    $i = [int][math]::Ceiling($p / 100.0 * $sorted.Count) - 1
    if ($i -lt 0) { $i = 0 }; if ($i -ge $sorted.Count) { $i = $sorted.Count - 1 }
    return [double]$sorted[$i]
}
# 最慢的 frac 比例帧的平均帧时间 (用于 1% Low / 0.1% Low)
function Get-WorstMean($desc, [double]$frac) {
    $n = [int][math]::Max(1, [math]::Ceiling($desc.Count * $frac))
    $sum = 0.0; for ($i = 0; $i -lt $n; $i++) { $sum += $desc[$i] }
    return $sum / $n
}
function Get-Series($list) {
    # 数值序列 -> mean / p95 / max
    $a = @($list | Where-Object { $null -ne $_ })
    if ($a.Count -eq 0) { return $null }
    $s = [double[]]$a; [Array]::Sort($s)
    return [ordered]@{ mean = [math]::Round((($s | Measure-Object -Average).Average), 2); p95 = [math]::Round((Get-Pctl $s 95), 2); max = [math]::Round($s[$s.Length - 1], 2); samples = $s.Length }
}

# 一个进程 (取其帧数最多的交换链) 的帧统计
function Get-ProcStats($rows, [string]$app) {
    $sc = $rows | Group-Object SwapChainAddress | Sort-Object Count -Descending | Select-Object -First 1
    $r = @($sc.Group)
    $ft = New-Object 'System.Collections.Generic.List[double]'
    $lat = New-Object 'System.Collections.Generic.List[double]'
    $gpu = New-Object 'System.Collections.Generic.List[double]'
    $disp = 0; $hasDisp = $false
    foreach ($x in $r) {
        $m = ToD $x.MsBetweenPresents
        if ($null -ne $m -and $m -gt 0) { $ft.Add($m) }
        if ($null -ne $x.MsBetweenDisplayChange -and "$($x.MsBetweenDisplayChange)" -ne 'NA') { $hasDisp = $true }
        $d = ToD $x.MsBetweenDisplayChange
        if ($null -ne $d -and $d -gt 0) { $disp++ }
        $u = ToD $x.MsUntilDisplayed
        if ($null -ne $u -and $u -gt 0) { $lat.Add($u) }
        $g = ToD $x.MsGPUTime
        if ($null -ne $g -and $g -gt 0) { $gpu.Add($g) }
    }
    if ($ft.Count -lt 2) { return $null }
    $sumMs = ($ft | Measure-Object -Sum).Sum
    $sec = $sumMs / 1000.0
    $asc = $ft.ToArray(); [Array]::Sort($asc)
    $desc = $asc.Clone(); [Array]::Reverse($desc)
    $avg = $sumMs / $ft.Count
    $med = Get-Pctl $asc 50
    $var = 0.0; foreach ($v in $asc) { $var += ($v - $avg) * ($v - $avg) }
    $std = [math]::Sqrt($var / $ft.Count)
    $stut = @($asc | Where-Object { $_ -gt 2 * $med }).Count
    $mode = ($r | Group-Object PresentMode | Sort-Object Count -Descending | Select-Object -First 1).Name
    $dispN = if ($hasDisp) { $disp } else { $r.Count }
    return [ordered]@{
        app = $app; pid = [string]($r[0].ProcessID); swapChain = [string]$sc.Name
        runtime = [string]$r[0].PresentRuntime; presentMode = [string]$mode
        frames = $r.Count; displayedFrames = $dispN; durationSec = [math]::Round($sec, 2)
        fps = [math]::Round($ft.Count / $sec, 2)
        displayedFps = [math]::Round($dispN / $sec, 2)
        low1 = [math]::Round(1000.0 / (Get-WorstMean $desc 0.01), 2)
        low01 = [math]::Round(1000.0 / (Get-WorstMean $desc 0.001), 2)
        ftAvg = [math]::Round($avg, 2); ftP50 = [math]::Round($med, 2)
        ftP95 = [math]::Round((Get-Pctl $asc 95), 2); ftP99 = [math]::Round((Get-Pctl $asc 99), 2)
        ftMax = [math]::Round($asc[$asc.Length - 1], 2); ftStd = [math]::Round($std, 2)
        stutterPct = [math]::Round(100.0 * $stut / $ft.Count, 2)
        dropPct = [math]::Round(100.0 * ($r.Count - $dispN) / $r.Count, 2)
        latencyMs = $(if ($lat.Count -gt 0) { [math]::Round(($lat | Measure-Object -Average).Average, 2) } else { $null })
        gpuTimeMs = $(if ($gpu.Count -gt 0) { [math]::Round(($gpu | Measure-Object -Average).Average, 2) } else { $null })
    }
}

# ------------------------------------------------------------ 系统信息
function Get-SystemInfo([string]$gameExe) {
    $i = [ordered]@{ os = ''; build = ''; cpu = ''; npuDriver = ''; power = ''; ac = ''; battery = ''; display = ''; arch = $env:PROCESSOR_ARCHITECTURE; host = $env:COMPUTERNAME }
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $ubr = ''; try { $ubr = '.' + (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR } catch { }
        $i.os = [string]$os.Caption; $i.build = [string]$os.BuildNumber + $ubr
    } catch { }
    try { $i.cpu = [string](Get-CimInstance Win32_Processor | Select-Object -First 1).Name } catch { }
    try {
        $d = Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceName -match 'Hexagon|NPU' } | Select-Object -First 1
        if ($d) { $i.npuDriver = [string]$d.DriverVersion }
    } catch { }
    try { $i.power = ((powercfg /getactivescheme) -join ' ') -replace '^.*\((.+)\).*$', '$1' } catch { }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $ps = [Windows.Forms.SystemInformation]::PowerStatus
        $i.ac = [string]$ps.PowerLineStatus; $i.battery = [string][int]($ps.BatteryLifePercent * 100)
    } catch { }
    try {
        $v = Get-CimInstance Win32_VideoController | Where-Object { $_.CurrentHorizontalResolution } | Select-Object -First 1
        if ($v) { $i.display = '{0}x{1}@{2}Hz' -f $v.CurrentHorizontalResolution, $v.CurrentVerticalResolution, $v.CurrentRefreshRate }
    } catch { }
    return $i
}
# Auto SR 开关没有稳定的公开接口, 这里只把注册表里能看到的原始值记进报告, 不据此下结论
function Get-AutoSrHint([string]$gamePath) {
    $h = [ordered]@{ global = ''; app = '' }
    try {
        $k = Get-ItemProperty 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -ErrorAction Stop
        if ($k.PSObject.Properties['DirectXUserGlobalSettings']) { $h.global = [string]$k.DirectXUserGlobalSettings }
        if ($gamePath) {
            $p = $k.PSObject.Properties | Where-Object { $_.Name -ieq $gamePath } | Select-Object -First 1
            if ($p) { $h.app = [string]$p.Value }
        }
    } catch { }
    return $h
}

# ------------------------------------------------------------ 性能计数器 (WMI, 与系统语言无关)
function Get-CounterSample($pidList) {
    $s = [ordered]@{ gpu3d = $null; gpuProc = @{}; npu = $null; npuProc = @{}; cpu = $null }
    try {
        $inst = Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop
        $g3 = 0.0; $npuMax = 0.0
        foreach ($x in $inst) {
            if ($x.Name -notmatch 'pid_(\d+)_.*engtype_(\w+)$') { continue }
            $ipid = [int]$Matches[1]; $typ = $Matches[2]; $u = [double]$x.UtilizationPercentage
            if ($typ -ieq '3D') {
                $g3 += $u
                if ($pidList -contains $ipid) { $s.gpuProc[$ipid] = [double]$s.gpuProc[$ipid] + $u }
            } elseif ($typ -ieq 'Compute') {
                if ($u -gt $npuMax) { $npuMax = $u }
                if ($pidList -contains $ipid) { $s.npuProc[$ipid] = [double]$s.npuProc[$ipid] + $u }
            }
        }
        $s.gpu3d = [math]::Min(100.0, $g3); $s.npu = [math]::Min(100.0, $npuMax)
    } catch { }
    try {
        $c = Get-CimInstance -Query "SELECT PercentProcessorTime FROM Win32_PerfFormattedData_PerfOS_Processor WHERE Name='_Total'" -ErrorAction Stop
        $s.cpu = [double]$c.PercentProcessorTime
    } catch { }
    return $s
}

# ------------------------------------------------------------ PresentMon
function Get-PresentMonExe {
    if ($PresentMon) { if (Test-Path -LiteralPath $PresentMon) { return $PresentMon } else { Say 'FAIL' "指定的 PresentMon 不存在: $PresentMon"; return $null } }
    $cands = @()
    $cands += @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'tools') -Filter 'PresentMon*.exe' -ErrorAction SilentlyContinue)
    $cands += @(Get-ChildItem -LiteralPath $PmDir -Filter 'PresentMon*.exe' -ErrorAction SilentlyContinue)
    foreach ($c in $cands) {
        if ($c.Name -match 'arm64' -or (Get-FileHash -LiteralPath $c.FullName -Algorithm SHA256).Hash -ieq $PmSha) { return $c.FullName }
    }
    Say 'STEP' "下载 PresentMon $PmVer (开源帧率采集工具, 约 1 MB) ..."
    try {
        $ProgressPreference = 'SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        New-Item -ItemType Directory -Force -Path $PmDir | Out-Null
        $dest = Join-Path $PmDir "PresentMon-$PmVer-x64.exe"
        Invoke-WebRequest -Uri $PmUrl -OutFile $dest -UseBasicParsing
        $h = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
        if ($h -ine $PmSha) { Remove-Item -LiteralPath $dest -Force; Say 'FAIL' "PresentMon 校验失败 (SHA-256 $h), 已删除。"; return $null }
        Say 'OK' "PresentMon 已就绪: $dest"
        return $dest
    } catch {
        Say 'FAIL' ('下载 PresentMon 失败: ' + $_.Exception.Message)
        Say 'INFO' "可手动下载 $PmUrl 放到 $PmDir (或启动器目录的 tools 子目录), 再重试。"
        return $null
    }
}

function Invoke-SelfElevated {
    Say 'STEP' 'PresentMon 需要管理员权限 (或把当前用户加入「Performance Log Users」组), 请在弹出的 UAC 窗口中点「是」...'
    $al = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script:Self))
    foreach ($k in $PSBoundParameters.Keys) {
        if ($k -in 'LogFile','Elevated') { continue }
        $v = $PSBoundParameters[$k]
        if ($v -is [switch]) { if ($v.IsPresent) { $al += "-$k" } }
        else { $al += @("-$k", ('"{0}"' -f (([string]$v) -replace '"', ''))) }
    }
    $al += @('-Elevated', '-LogFile', ('"{0}"' -f $LogFile))
    try { $child = Start-Process -FilePath 'powershell.exe' -ArgumentList $al -Verb RunAs -PassThru }
    catch { Say 'FAIL' ('未获得管理员权限: ' + $_.Exception.Message); Finish 4 }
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

# ------------------------------------------------------------ 报告生成
function New-Report($csvPath, [string]$mode, [string]$game, $counters, [double]$trimSec, $extra) {
    $all = @(Import-Csv -LiteralPath $csvPath)
    if ($all.Count -eq 0) { return $null }
    if ($trimSec -gt 0 -and $all[0].PSObject.Properties['TimeInMs']) {
        $t0 = ToD $all[0].TimeInMs
        if ($null -ne $t0) { $all = @($all | Where-Object { $v = ToD $_.TimeInMs; $null -ne $v -and $v -ge $t0 + $trimSec * 1000 }) }
    }
    $byApp = @{}
    foreach ($g in ($all | Group-Object Application)) { $st = Get-ProcStats $g.Group $g.Name; if ($st) { $byApp[$g.Name.ToLowerInvariant()] = $st } }
    $gameKey = $game.ToLowerInvariant()
    $gameSt = $byApp[$gameKey]; $npuSt = $byApp['npu-play.exe']
    $primary = $gameSt; $primaryName = $game
    if ($mode -eq 'npuplay' -and $npuSt) { $primary = $npuSt; $primaryName = 'npu-play.exe' }
    if (-not $primary) { return $null }
    $warn = New-Object System.Collections.Generic.List[string]
    if ($mode -eq 'npuplay' -and -not $npuSt) { $warn.Add('没有采到 npu-play.exe 的帧 (它的叠加窗口没有呈现?), 主指标退回为游戏进程。') }
    if ($mode -ne 'npuplay' -and $npuSt) { $warn.Add('采集期间 npu-play.exe 仍在呈现帧, 本次结果可能被它污染。') }
    if ($primary.frames -lt 120) { $warn.Add("采到的帧数很少 ($($primary.frames)), 统计意义有限。") }
    if ($extra.warnings) { foreach ($w in $extra.warnings) { $warn.Add([string]$w) } }
    $id = '{0}-{1}-{2}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $mode, ([IO.Path]::GetFileNameWithoutExtension($game) -replace '[^\w\-]', '_')
    $label = $extra.label
    if (-not $label) {
        $res = ''
        if ($extra.renderRes -or $extra.outputRes) { $res = ' {0}→{1}' -f $(if ($extra.renderRes) { $extra.renderRes } else { '?' }), $(if ($extra.outputRes) { $extra.outputRes } else { '?' }) }
        $label = $ModeLabel[$mode] + $res
    }
    return [ordered]@{
        schema = 1; id = $id; created = (Get-Date).ToString('s'); tool = "npu-play-launcher $Version"
        mode = $mode; modeLabel = $ModeLabel[$mode]; label = $label
        game = [ordered]@{ process = $game; title = $extra.gameTitle; path = $extra.gamePath }
        renderRes = $extra.renderRes; outputRes = $extra.outputRes
        durationSec = $extra.seconds; warmupSec = $extra.warmup
        npuPlayArgs = $extra.npuPlayArgs; notes = $extra.notes
        system = $extra.system; autoSrHint = $extra.autoSr
        primaryProcess = $primaryName
        primary = $primary; game_stats = $gameSt; npuplay_stats = $npuSt
        counters = $counters
        warnings = @($warn)
    }
}

function Get-CounterSummary($samples, $gamePids, $npuPids) {
    $c = [ordered]@{ available = ($samples.Count -gt 0); samples = $samples.Count; gpu3dPct = $null; gpu3dGamePct = $null; gpu3dNpuPlayPct = $null; npuPct = $null; npuPlayNpuPct = $null; cpuPct = $null }
    if ($samples.Count -eq 0) { return $c }
    $c.gpu3dPct = Get-Series @($samples | ForEach-Object { $_.gpu3d })
    $c.npuPct   = Get-Series @($samples | ForEach-Object { $_.npu })
    $c.cpuPct   = Get-Series @($samples | ForEach-Object { $_.cpu })
    $c.gpu3dGamePct = Get-Series @($samples | ForEach-Object { $s = $_; $t = 0.0; foreach ($p in $gamePids) { $t += [double]$s.gpuProc[$p] }; [math]::Min(100.0, $t) })
    if ($npuPids.Count -gt 0) {
        $c.gpu3dNpuPlayPct = Get-Series @($samples | ForEach-Object { $s = $_; $t = 0.0; foreach ($p in $npuPids) { $t += [double]$s.gpuProc[$p] }; [math]::Min(100.0, $t) })
        $c.npuPlayNpuPct   = Get-Series @($samples | ForEach-Object { $s = $_; $t = 0.0; foreach ($p in $npuPids) { $t += [double]$s.npuProc[$p] }; [math]::Min(100.0, $t) })
    }
    return $c
}

# ------------------------------------------------------------ 指标定义 / 输出
$Metrics = @(
    @{ p = 'primary.displayedFps'; l = '显示帧率 FPS';            hb = $true;  pp = $false; d = 1 },
    @{ p = 'primary.fps';          l = '提交帧率 FPS';            hb = $true;  pp = $false; d = 1 },
    @{ p = 'primary.low1';         l = '1% Low FPS';             hb = $true;  pp = $false; d = 1 },
    @{ p = 'primary.low01';        l = '0.1% Low FPS';           hb = $true;  pp = $false; d = 1 },
    @{ p = 'primary.ftAvg';        l = '平均帧时间 ms';           hb = $false; pp = $false; d = 2 },
    @{ p = 'primary.ftP95';        l = '帧时间 P95 ms';          hb = $false; pp = $false; d = 2 },
    @{ p = 'primary.ftP99';        l = '帧时间 P99 ms';          hb = $false; pp = $false; d = 2 },
    @{ p = 'primary.ftMax';        l = '最大帧时间 ms';           hb = $false; pp = $false; d = 2 },
    @{ p = 'primary.stutterPct';   l = '卡顿帧占比 % (>2×中位数)'; hb = $false; pp = $true;  d = 2 },
    @{ p = 'primary.dropPct';      l = '未显示帧占比 %';          hb = $false; pp = $true;  d = 2 },
    @{ p = 'primary.latencyMs';    l = '提交→显示延迟 ms';        hb = $false; pp = $false; d = 2 },
    @{ p = 'game_stats.fps';       l = '游戏自身渲染帧率 FPS';     hb = $null;  pp = $false; d = 1 },
    @{ p = 'counters.gpu3dPct.mean';     l = 'GPU 3D 占用 % (系统)';  hb = $null; pp = $true; d = 1 },
    @{ p = 'counters.gpu3dGamePct.mean'; l = 'GPU 3D 占用 % (游戏)';  hb = $null; pp = $true; d = 1 },
    @{ p = 'counters.npuPct.mean';       l = 'NPU 占用 % (系统)';     hb = $null; pp = $true; d = 1 },
    @{ p = 'counters.cpuPct.mean';       l = 'CPU 占用 % (系统)';     hb = $null; pp = $true; d = 1 }
)
function Get-Prop($o, [string]$path) {
    foreach ($seg in $path.Split('.')) { if ($null -eq $o) { return $null }; $o = $o.$seg }
    return $o
}
function Get-Delta($v, $b, $m) {
    if ($null -eq $v -or $null -eq $b) { return $null }
    $v = [double]$v; $b = [double]$b
    if ($m.pp) { return @{ text = ('{0}{1} pp' -f $(if ($v - $b -ge 0) { '+' } else { '' }), (F ($v - $b) 1)); val = ($v - $b) } }
    if ($b -eq 0) { return $null }
    $pct = ($v - $b) / $b * 100.0
    return @{ text = ('{0}{1}%' -f $(if ($pct -ge 0) { '+' } else { '' }), (F $pct 1)); val = $pct }
}
# 颜色只看正负: + 红, - 绿, 持平灰 (红涨绿跌). 指标是否"更好"另用 ★ 标注 (帧率越高越好, 帧时间 / 延迟 / 卡顿越低越好)
function Get-DeltaClass($delta, $m) {
    if ($null -eq $delta) { return 'n' }
    $r = [math]::Round([double]$delta.val, 1)
    if ($r -gt 0) { return 'up' }
    if ($r -lt 0) { return 'dn' }
    return 'n'
}
# 某指标表现最好的列下标 (数值差在容差内算并列); 无法判断优劣 / 全部持平 / 不足 2 个有效值时返回空
function Get-BestIdx($vals, $m) {
    if ($null -eq $m.hb) { return @() }
    $idx = @(); for ($k = 0; $k -lt $vals.Count; $k++) { if ($null -ne $vals[$k]) { $idx += $k } }
    if ($idx.Count -lt 2) { return @() }
    $nums = @($idx | ForEach-Object { [double]$vals[$_] })
    $best = if ($m.hb) { ($nums | Measure-Object -Maximum).Maximum } else { ($nums | Measure-Object -Minimum).Minimum }
    $tol = if ($m.pp) { 0.1 } else { [math]::Abs($best) * 0.005 }
    $win = @($idx | Where-Object { [math]::Abs([double]$vals[$_] - $best) -le $tol })
    if ($win.Count -ge $idx.Count) { return @() }
    return $win
}
# 综合结论: 统计每种方式在多少个可判断优劣的指标上领先
function Get-Verdict($reps) {
    $n = $reps.Count
    $wins = New-Object 'int[]' $n
    $won = @(); for ($k = 0; $k -lt $n; $k++) { $won += ,(New-Object System.Collections.Generic.List[string]) }
    $total = 0
    foreach ($m in $Metrics) {
        if ($null -eq $m.hb) { continue }
        $vals = @($reps | ForEach-Object { Get-Prop $_ $m.p })
        $bi = @(Get-BestIdx $vals $m)
        if ($m.p -eq 'primary.fps') { continue }   # 与显示帧率重复, 不重复计分
        if (@($vals | Where-Object { $null -ne $_ }).Count -ge 2) { $total++ }
        foreach ($k in $bi) { $wins[$k]++; $won[$k].Add(($m.l -replace ' \(.*$', '')) }
    }
    $lines = New-Object System.Collections.Generic.List[string]
    $max = ($wins | Measure-Object -Maximum).Maximum
    $tops = @(); for ($k = 0; $k -lt $n; $k++) { if ($wins[$k] -eq $max) { $tops += $k } }
    $head = ''
    if ($max -eq 0) { $head = '各方式在所有指标上基本持平, 没有明显更好的一方。' }
    elseif ($tops.Count -eq 1) { $head = '综合表现最好: ' + $reps[$tops[0]].label + ' (在 ' + $total + ' 项可比较指标中领先 ' + $max + ' 项)。' }
    else { $head = '综合表现并列最好: ' + (($tops | ForEach-Object { $reps[$_].label }) -join ' / ') + ' (各领先 ' + $max + ' 项, 共 ' + $total + ' 项可比较指标)。' }
    # 显示帧率基本相同 -> 多半被刷新率 / 垂直同步限制
    $fv = @($reps | ForEach-Object { Get-Prop $_ 'primary.displayedFps' } | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
    $capNote = ''
    if ($fv.Count -ge 2) {
        $fmax = ($fv | Measure-Object -Maximum).Maximum; $fmin = ($fv | Measure-Object -Minimum).Minimum
        if ($fmax -gt 0 -and (($fmax - $fmin) / $fmax) -lt 0.01) { $capNote = '各方式平均帧率基本相同 (可能被刷新率 / 垂直同步限制), 流畅度差异主要看 1% Low 和帧时间。' }
    }
    $per = @()
    for ($k = 0; $k -lt $n; $k++) {
        $t = if ($won[$k].Count -gt 0) { ($won[$k] -join '、') } else { '无' }
        $per += [pscustomobject]@{ label = $reps[$k].label; wins = $wins[$k]; items = $t }
    }
    return [pscustomobject]@{ head = $head; per = $per; capNote = $capNote; total = $total; wins = $wins; tops = $tops }
}

function Select-Baseline($reps, [string]$spec) {
    if ($spec) {
        $n = 0
        if ([int]::TryParse($spec, [ref]$n) -and $n -ge 1 -and $n -le $reps.Count) { return $n - 1 }
        for ($i = 0; $i -lt $reps.Count; $i++) { if ($reps[$i].label -like "*$spec*" -or $reps[$i].id -like "*$spec*") { return $i } }
    }
    for ($i = 0; $i -lt $reps.Count; $i++) { if ($reps[$i].mode -eq 'native') { return $i } }
    return 0
}
function Get-CompareNotes($reps) {
    $n = New-Object System.Collections.Generic.List[string]
    $games = @($reps | ForEach-Object { $_.game.process } | Sort-Object -Unique)
    if ($games.Count -gt 1) { $n.Add('报告来自不同游戏 (' + ($games -join ', ') + '), 对比没有意义。') }
    $outs = @($reps | ForEach-Object { $_.outputRes } | Where-Object { $_ } | Sort-Object -Unique)
    if ($outs.Count -gt 1) { $n.Add('输出分辨率不一致 (' + ($outs -join ', ') + '), 画面像素数不同, 帧率不可直接比较。') }
    $sys = @($reps | ForEach-Object { '{0}|{1}|{2}' -f $_.system.build, $_.system.npuDriver, $_.system.host } | Sort-Object -Unique)
    if ($sys.Count -gt 1) { $n.Add('报告来自不同系统版本 / NPU 驱动 / 机器。') }
    $pw = @($reps | ForEach-Object { '{0}/{1}' -f $_.system.ac, $_.system.power } | Sort-Object -Unique)
    if ($pw.Count -gt 1) { $n.Add('采集时的供电 / 电源模式不一致 (' + ($pw -join ' ; ') + ')。') }
    $modes = @($reps | ForEach-Object { $_.mode })
    if (@($modes | Sort-Object -Unique).Count -lt $modes.Count) { $n.Add('有相同方式的报告, 请确认是有意重复对比。') }
    foreach ($r in $reps) { foreach ($w in @($r.warnings)) { if ($w) { $n.Add("[$($r.label)] $w") } } }
    return @($n)
}

function ConvertTo-Md($reps, [int]$bi) {
    $sb = New-Object Text.StringBuilder
    $title = if ($reps.Count -gt 1) { 'npu-play 性能对比报告' } else { 'npu-play 性能报告' }
    [void]$sb.AppendLine("# $title"); [void]$sb.AppendLine()
    [void]$sb.AppendLine(('游戏: {0}   生成: {1}   工具: {2}' -f $reps[0].game.process, (Get-Date -Format 'yyyy-MM-dd HH:mm'), "npu-play-launcher $Version")); [void]$sb.AppendLine()
    if ($reps.Count -gt 1) {
        $v = Get-Verdict $reps
        [void]$sb.AppendLine('## 综合结论'); [void]$sb.AppendLine()
        [void]$sb.AppendLine('**' + $v.head + '**'); [void]$sb.AppendLine()
        foreach ($pp in $v.per) { [void]$sb.AppendLine(('- {0}: 领先 {1} 项{2}' -f $pp.label, $pp.wins, $(if ($pp.wins -gt 0) { ' — ' + $pp.items } else { '' }))) }
        if ($v.capNote) { [void]$sb.AppendLine('- ' + $v.capNote) }
        [void]$sb.AppendLine('- 只比较性能, 不含画质; Auto SR / npu-play 先用较低分辨率渲染再放大, 画质请自行观察。')
        [void]$sb.AppendLine(); [void]$sb.AppendLine('## 指标'); [void]$sb.AppendLine()
        [void]$sb.AppendLine('括号内为相对基准的变化: ▲ = 比基准高, ▼ = 比基准低; ★ = 该指标表现最好 (帧率越高越好; 帧时间 / 延迟 / 卡顿越低越好, 相差 0.5% 以内算并列)。'); [void]$sb.AppendLine()
    }
    $hdr = '| 指标 |'; $sep = '|---|'
    for ($i = 0; $i -lt $reps.Count; $i++) { $hdr += ' ' + $reps[$i].label + $(if ($i -eq $bi -and $reps.Count -gt 1) { ' (基准)' } else { '' }) + ' |'; $sep += '---:|' }
    [void]$sb.AppendLine($hdr); [void]$sb.AppendLine($sep)
    $row = '| 方式 |'; foreach ($r in $reps) { $row += ' ' + $r.modeLabel + ' |' }; [void]$sb.AppendLine($row)
    $row = '| 渲染→输出分辨率 |'; foreach ($r in $reps) { $row += ' {0}→{1} |' -f $(if ($r.renderRes) { $r.renderRes } else { '?' }), $(if ($r.outputRes) { $r.outputRes } else { '?' }) }; [void]$sb.AppendLine($row)
    foreach ($m in $Metrics) {
        $vals = @($reps | ForEach-Object { Get-Prop $_ $m.p })
        if (@($vals | Where-Object { $null -ne $_ }).Count -eq 0) { continue }
        $row = '| ' + $m.l + ' |'
        $bestIdx = @(); if ($reps.Count -gt 1) { $bestIdx = @(Get-BestIdx $vals $m) }
        for ($i = 0; $i -lt $reps.Count; $i++) {
            $cell = F $vals[$i] $m.d
            if ($bestIdx -contains $i) { $cell = '★ ' + $cell }
            if ($i -ne $bi -and $reps.Count -gt 1) { $d = Get-Delta $vals[$i] $vals[$bi] $m; if ($d) { $cls = Get-DeltaClass $d $m; $cell += ' (' + $(if ($cls -eq 'up') { '▲' } elseif ($cls -eq 'dn') { '▼' } else { '' }) + $d.text + ')' } }
            $row += ' ' + $cell + ' |'
        }
        [void]$sb.AppendLine($row)
    }
    if ($reps.Count -gt 1) { $row = '| ★ 领先指标数 |'; for ($i = 0; $i -lt $reps.Count; $i++) { $row += ' {0} / {1} |' -f $v.wins[$i], $v.total }; [void]$sb.AppendLine($row) }
    [void]$sb.AppendLine()
    $notes = Get-CompareNotes $reps
    if ($notes.Count -gt 0) { [void]$sb.AppendLine('## 注意'); foreach ($n in $notes) { [void]$sb.AppendLine("- $n") }; [void]$sb.AppendLine() }
    [void]$sb.AppendLine('## 采集环境')
    foreach ($r in $reps) {
        $s = $r.system
        [void]$sb.AppendLine(('- **{0}**: {1} / {2} (build {3}) / NPU 驱动 {4} / 显示 {5} / 电源 {6} {7}% {8}' -f $r.label, $s.cpu, $s.os, $s.build, $s.npuDriver, $s.display, $s.ac, $s.battery, $s.power))
        [void]$sb.AppendLine(('  - 采集 {0}s (预热 {1}s), 主指标进程 {2}, 呈现模式 {3}{4}' -f $r.durationSec, $r.warmupSec, $r.primaryProcess, $r.primary.presentMode, $(if ($r.npuPlayArgs) { ', npu-play 参数: ' + $r.npuPlayArgs } else { '' })))
        if ($r.mode -eq 'autosr' -and ($r.autoSrHint.global -or $r.autoSrHint.app)) { [void]$sb.AppendLine(('  - Auto SR 相关注册表原始值 (仅供参考): 全局 `{0}` 应用 `{1}`' -f $r.autoSrHint.global, $r.autoSrHint.app)) }
        if ($r.notes) { [void]$sb.AppendLine("  - 备注: $($r.notes)") }
    }
    return $sb.ToString()
}

function ConvertTo-Html5($reps, [int]$bi) {
    $e = { param($t) [Net.WebUtility]::HtmlEncode([string]$t) }
    $sb = New-Object Text.StringBuilder
    $title = if ($reps.Count -gt 1) { 'npu-play 性能对比报告' } else { 'npu-play 性能报告' }
    [void]$sb.Append('<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>' + (& $e $title) + '</title><style>')
    [void]$sb.Append('body{background:#0b1210;color:#e8f2ec;font:14px "Segoe UI",sans-serif;margin:24px}h1{color:#1ec8a5;font-size:22px}h2{color:#1ec8a5;font-size:16px;margin-top:28px}')
    [void]$sb.Append('table{border-collapse:collapse;background:#12201c}th,td{border:1px solid #243832;padding:6px 12px;text-align:right}th:first-child,td:first-child{text-align:left}th{color:#1ec8a5;background:#0e1a16}')
    [void]$sb.Append('.up{color:#ff6b6b}.dn{color:#3dd68c}.n{color:#8aa398}.d{font-size:12px;margin-left:6px}.best{background:#143a2e;font-weight:600}.star{color:#f5c542;margin-right:4px}.sum{background:#12201c;border:1px solid #243832;border-left:4px solid #1ec8a5;padding:12px 18px;margin:16px 0;max-width:980px}.sum .big{font-size:16px;font-weight:600;color:#e8f2ec}.sum li{margin:4px 0}.legend{font-size:12px;color:#8aa398;margin:8px 0}.warn{color:#e6b84d}.muted{color:#8aa398}')
    [void]$sb.Append('.bar{height:14px;background:#1ec8a5;border-radius:2px;min-width:2px}.barbg{background:#0c1512;border:1px solid #243832;width:420px}.lab{width:380px;display:inline-block;overflow:hidden;text-overflow:ellipsis}.row{margin:6px 0;white-space:nowrap}.row>*{vertical-align:middle}')
    [void]$sb.Append('code{background:#0a100e;padding:1px 5px}li{margin:3px 0}</style></head><body>')
    [void]$sb.Append('<h1>' + (& $e $title) + '</h1><div class="muted">游戏: ' + (& $e $reps[0].game.process) + ' &nbsp;·&nbsp; 生成: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') + ' &nbsp;·&nbsp; ' + (& $e "npu-play-launcher $Version") + '</div>')
    # 综合结论
    if ($reps.Count -gt 1) {
        $v = Get-Verdict $reps
        [void]$sb.Append('<div class="sum"><div class="big">' + (& $e $v.head) + '</div><ul>')
        foreach ($pp in $v.per) { [void]$sb.Append('<li><b>' + (& $e $pp.label) + '</b>: 领先 ' + $pp.wins + ' 项' + $(if ($pp.wins -gt 0) { ' — ' + (& $e $pp.items) } else { '' }) + '</li>') }
        if ($v.capNote) { [void]$sb.Append('<li class="warn">' + (& $e $v.capNote) + '</li>') }
        if (@(Get-CompareNotes $reps).Count -gt 0) { [void]$sb.Append('<li class="warn">下方「注意」列出了测试条件不一致的地方, 结论仅供参考。</li>') }
        [void]$sb.Append('<li class="muted">只比较性能, 不含画质; Auto SR / npu-play 先用较低分辨率渲染再放大, 画质请自行观察。</li></ul></div>')
    }
    # 摘要
    if ($reps.Count -gt 1) {
        $b = $reps[$bi]; $parts = @()
        for ($i = 0; $i -lt $reps.Count; $i++) {
            if ($i -eq $bi) { continue }
            $d = Get-Delta (Get-Prop $reps[$i] 'primary.displayedFps') (Get-Prop $b 'primary.displayedFps') $Metrics[0]
            $d2 = Get-Delta (Get-Prop $reps[$i] 'primary.low1') (Get-Prop $b 'primary.low1') $Metrics[2]
            if ($d) { $parts += ('{0}: 显示帧率 {1}{2}' -f $reps[$i].label, $d.text, $(if ($d2) { ', 1% Low ' + $d2.text } else { '' })) }
        }
        if ($parts.Count -gt 0) { [void]$sb.Append('<p>相对基准 <b>' + (& $e $b.label) + '</b>: ' + (& $e ($parts -join ' ; ')) + '</p>') }
    }
    # 表格
    [void]$sb.Append('<h2>指标</h2>')
    if ($reps.Count -gt 1) { [void]$sb.Append('<div class="legend">括号里的百分比是相对基准的变化: <span class="up">红色 = 比基准高 (+)</span>, <span class="dn">绿色 = 比基准低 (−)</span>, 灰色 = 持平。<span class="star">★</span>表示该指标表现最好 (帧率越高越好; 帧时间、延迟、卡顿越低越好), 数值相差 0.5% 以内算并列。</div>') }
    [void]$sb.Append('<table><tr><th>指标</th>')
    for ($i = 0; $i -lt $reps.Count; $i++) { [void]$sb.Append('<th>' + (& $e $reps[$i].label) + $(if ($i -eq $bi -and $reps.Count -gt 1) { '<br><span class="muted">(基准)</span>' } else { '' }) + '</th>') }
    [void]$sb.Append('</tr><tr><td>方式</td>'); foreach ($r in $reps) { [void]$sb.Append('<td>' + (& $e $r.modeLabel) + '</td>') }
    [void]$sb.Append('</tr><tr><td>渲染→输出分辨率</td>'); foreach ($r in $reps) { [void]$sb.Append('<td>' + (& $e ('{0}→{1}' -f $(if ($r.renderRes) { $r.renderRes } else { '?' }), $(if ($r.outputRes) { $r.outputRes } else { '?' }))) + '</td>') }
    [void]$sb.Append('</tr>')
    foreach ($m in $Metrics) {
        $vals = @($reps | ForEach-Object { Get-Prop $_ $m.p })
        if (@($vals | Where-Object { $null -ne $_ }).Count -eq 0) { continue }
        [void]$sb.Append('<tr><td>' + (& $e $m.l) + '</td>')
        $bestIdx = @(); if ($reps.Count -gt 1) { $bestIdx = @(Get-BestIdx $vals $m) }
        for ($i = 0; $i -lt $reps.Count; $i++) {
            $cell = & $e (F $vals[$i] $m.d)
            $isBest = ($bestIdx -contains $i)
            if ($isBest) { $cell = '<span class="star">★</span>' + $cell }
            if ($i -ne $bi -and $reps.Count -gt 1) { $d = Get-Delta $vals[$i] $vals[$bi] $m; if ($d) { $cell += '<span class="d ' + (Get-DeltaClass $d $m) + '">' + (& $e $d.text) + '</span>' } }
            [void]$sb.Append($(if ($isBest) { '<td class="best">' } else { '<td>' }) + $cell + '</td>')
        }
        [void]$sb.Append('</tr>')
    }
    if ($reps.Count -gt 1) {
        [void]$sb.Append('<tr><td><b>★ 领先指标数</b></td>')
        for ($i = 0; $i -lt $reps.Count; $i++) { [void]$sb.Append('<td><b>' + $v.wins[$i] + ' / ' + $v.total + '</b></td>') }
        [void]$sb.Append('</tr>')
    }
    [void]$sb.Append('</table>')
    # 条形图
    foreach ($bm in @(@('primary.displayedFps', '显示帧率 FPS'), @('primary.low1', '1% Low FPS'))) {
        $vals = @($reps | ForEach-Object { $v = Get-Prop $_ $bm[0]; if ($null -eq $v) { 0.0 } else { [double]$v } })
        $mx = ($vals | Measure-Object -Maximum).Maximum; if (-not $mx -or $mx -le 0) { continue }
        [void]$sb.Append('<h2>' + (& $e $bm[1]) + '</h2>')
        for ($i = 0; $i -lt $reps.Count; $i++) {
            $w = [int][math]::Round(100.0 * $vals[$i] / $mx)
            [void]$sb.Append('<div class="row"><span class="lab">' + (& $e $reps[$i].label) + '</span><span class="barbg" style="display:inline-block"><div class="bar" style="width:' + $w + '%"></div></span> <b>' + (F $vals[$i] 1) + '</b></div>')
        }
    }
    $notes = Get-CompareNotes $reps
    if ($notes.Count -gt 0) { [void]$sb.Append('<h2>注意</h2><ul>'); foreach ($n in $notes) { [void]$sb.Append('<li class="warn">' + (& $e $n) + '</li>') }; [void]$sb.Append('</ul>') }
    [void]$sb.Append('<h2>采集环境</h2><ul>')
    foreach ($r in $reps) {
        $s = $r.system
        [void]$sb.Append('<li><b>' + (& $e $r.label) + '</b>: ' + (& $e ('{0} / {1} (build {2}) / NPU 驱动 {3} / 显示 {4} / 电源 {5} {6}% {7}' -f $s.cpu, $s.os, $s.build, $s.npuDriver, $s.display, $s.ac, $s.battery, $s.power)) + '<br><span class="muted">' +
            (& $e ('采集 {0}s (预热 {1}s), 主指标进程 {2}, 呈现模式 {3}{4}{5}' -f $r.durationSec, $r.warmupSec, $r.primaryProcess, $r.primary.presentMode, $(if ($r.npuPlayArgs) { ', npu-play 参数: ' + $r.npuPlayArgs } else { '' }), $(if ($r.notes) { ', 备注: ' + $r.notes } else { '' }))) + '</span></li>')
    }
    [void]$sb.Append('</ul><p class="muted">帧数据: Intel PresentMon; 占用率: Windows 性能计数器 (NPU 占用为 Compute 引擎的估算值)。</p></body></html>')
    return $sb.ToString()
}

function Save-ReportFiles($rep, [string]$dir) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $json = Join-Path $dir 'report.json'
    [IO.File]::WriteAllText($json, ($rep | ConvertTo-Json -Depth 8), $utf8)
    $obj = Get-Content -LiteralPath $json -Raw -Encoding UTF8 | ConvertFrom-Json
    [IO.File]::WriteAllText((Join-Path $dir 'report.md'), (ConvertTo-Md @($obj) 0), $utf8)
    [IO.File]::WriteAllText((Join-Path $dir 'report.html'), (ConvertTo-Html5 @($obj) 0), $utf8)
    return (Join-Path $dir 'report.html')
}
function Show-ReportSummary($rep) {
    $p = $rep.primary
    Say 'OK' ('{0}: 显示 {1} FPS (提交 {2}), 1% Low {3}, 0.1% Low {4}, 帧时间 avg/P95/P99 = {5}/{6}/{7} ms, 卡顿帧 {8}%, 共 {9} 帧 / {10}s' -f $rep.label, (F $p.displayedFps), (F $p.fps), (F $p.low1), (F $p.low01), (F $p.ftAvg 2), (F $p.ftP95 2), (F $p.ftP99 2), (F $p.stutterPct 2), $p.frames, (F $p.durationSec 0))
    $c = $rep.counters
    if ($c -and $c.available) { Say 'INFO' ('占用率: GPU 3D {0}% (游戏 {1}%), NPU {2}%, CPU {3}%' -f (F $c.gpu3dPct.mean), (F $c.gpu3dGamePct.mean), (F $c.npuPct.mean), (F $c.cpuPct.mean)) }
    foreach ($w in $rep.warnings) { Say 'WARN' $w }
}

# ------------------------------------------------------------ 动作: 对比
function Read-Reports([string]$spec) {
    $list = @()
    foreach ($s in ($spec -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        $f = $s
        if (Test-Path -LiteralPath $s -PathType Container) { $f = Join-Path $s 'report.json' }
        elseif (-not (Test-Path -LiteralPath $s) -and (Test-Path -LiteralPath (Join-Path $ReportsDir "$s\report.json"))) { $f = Join-Path $ReportsDir "$s\report.json" }
        if (-not (Test-Path -LiteralPath $f)) { Say 'FAIL' "找不到报告: $s"; return $null }
        try { $list += ,(Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { Say 'FAIL' "报告无法解析: $f"; return $null }
    }
    return $list
}
function Invoke-Compare {
    $reps = Read-Reports $Reports
    if ($null -eq $reps -or $reps.Count -lt 2) { Say 'FAIL' '对比至少需要 2 份报告 (-Reports a,b,...)。'; Finish 5 }
    $bi = Select-Baseline $reps $Baseline
    Say 'STEP' ('对比 {0} 份报告, 基准: {1}' -f $reps.Count, $reps[$bi].label)
    foreach ($line in ((ConvertTo-Md $reps $bi) -split "`r?`n")) { if ($line) { Say 'INFO' $line } }
    $dir = Join-Path $ReportsDir 'compare'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    [IO.File]::WriteAllText((Join-Path $dir "compare-$stamp.md"), (ConvertTo-Md $reps $bi), $utf8)
    $html = Join-Path $dir "compare-$stamp.html"
    [IO.File]::WriteAllText($html, (ConvertTo-Html5 $reps $bi), $utf8)
    Say 'OK' "对比报告已生成: $html"
    Say 'REPORT' $html
    Finish 0
}

# ------------------------------------------------------------ 动作: 分析已有 CSV
function Invoke-Analyze {
    if (-not $Csv -or -not (Test-Path -LiteralPath $Csv)) { Say 'FAIL' '请用 -Csv 指定 PresentMon 输出的 CSV。'; Finish 2 }
    if (-not $Game) { Say 'FAIL' '请用 -Game 指定游戏进程名 (如 MadMax.exe)。'; Finish 2 }
    $trim = 0; if ($PSBoundParameters.ContainsKey('Warmup')) { $trim = $Warmup }
    $extra = @{ label = $Label; renderRes = $RenderRes; outputRes = $OutputRes; seconds = $Seconds; warmup = $Warmup; npuPlayArgs = $NpuPlayArgs; notes = $Notes
                gameTitle = $GameTitle; gamePath = ''; system = (Get-SystemInfo $Game); autoSr = (Get-AutoSrHint ''); warnings = @('由已有 CSV 分析得到 (未包含 GPU / NPU / CPU 占用率)。') }
    $rep = New-Report $Csv $Mode $Game ([ordered]@{ available = $false }) $trim $extra
    if (-not $rep) { Say 'FAIL' "CSV 中没有 $Game 的有效帧数据。"; Finish 3 }
    $dir = Join-Path $ReportsDir $rep.id
    Copy-Item -LiteralPath $Csv -Destination (New-Item -ItemType Directory -Force -Path $dir).FullName -Force
    $html = Save-ReportFiles $rep $dir
    Show-ReportSummary $rep
    Say 'OK' "报告已保存: $dir"
    Say 'REPORT' $html
    Finish 0
}

# ------------------------------------------------------------ 动作: 采集
function Invoke-Capture {
    if (-not $Game) { Say 'FAIL' '请指定游戏进程名 (-Game MadMax.exe)。'; Finish 2 }
    if ($Game -notmatch '\.exe$') { $Game = $Game + '.exe' }
    $gname = [IO.Path]::GetFileNameWithoutExtension($Game)
    Say 'STEP' ('采集: 方式 = {0}, 游戏 = {1}, 预热 {2}s + 采集 {3}s' -f $ModeLabel[$Mode], $Game, $Warmup, $Seconds)
    $gameProcs = @(Get-Process -Name $gname -ErrorAction SilentlyContinue)
    if ($gameProcs.Count -eq 0) { Say 'FAIL' "没有找到正在运行的 $Game, 请先启动游戏并进入要测试的场景。"; Finish 2 }
    $npuProcs = @(Get-Process -Name 'npu-play' -ErrorAction SilentlyContinue)
    if ($Mode -eq 'npuplay' -and $npuProcs.Count -eq 0) { Say 'FAIL' 'npu-play 没有在运行: 请先用 npu-play 缩放该游戏 (启动器里的「缩放上方选中窗口」), 再采集。'; Finish 2 }
    if ($Mode -ne 'npuplay' -and $npuProcs.Count -gt 0 -and -not $Force) { Say 'FAIL' 'npu-play 仍在运行, 会污染「原生 / Auto SR」的结果。请先停止 npu-play (启动器里的「停止 npu-play」)。'; Finish 2 }
    if ($Mode -eq 'autosr') { Say 'INFO' '提示: Auto SR 需要你已在 Windows「设置 > 系统 > 屏幕 > 图形」里为该游戏打开「自动超分辨率」, 并把游戏分辨率设为较低的渲染分辨率。本工具无法替你确认开关状态。' }
    if ($Mode -eq 'native') { Say 'INFO' '提示: 原生模式请把游戏分辨率设为目标 (输出) 分辨率, 且不要开启任何超分。' }

    $pm = Get-PresentMonExe
    if (-not $pm) { Finish 4 }
    $gamePath = ''; try { $gamePath = [string]$gameProcs[0].Path } catch { }
    $dir0 = Join-Path $ReportsDir ('{0}-{1}-{2}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $Mode, ($gname -replace '[^\w\-]', '_'))
    New-Item -ItemType Directory -Force -Path $dir0 | Out-Null
    $csv = Join-Path $dir0 'presentmon.csv'
    $pmOut = Join-Path $dir0 'presentmon.stdout.txt'; $pmErr = Join-Path $dir0 'presentmon.stderr.txt'

    $a = @('--process_name', $Game)
    if ($Mode -eq 'npuplay') { $a += @('--process_name', 'npu-play.exe') }
    $a += @('--output_file', ('"{0}"' -f $csv), '--delay', $Warmup, '--timed', $Seconds, '--terminate_after_timed', '--no_console_stats', '--session_name', 'npuplay_bench', '--stop_existing_session')
    Say 'STEP' "开始采集 (请保持游戏在前台、画面场景稳定)..."
    $sys = Get-SystemInfo $Game
    $hint = Get-AutoSrHint $gamePath
    $pmProc = Start-Process -FilePath $pm -ArgumentList $a -WindowStyle Hidden -PassThru -RedirectStandardOutput $pmOut -RedirectStandardError $pmErr
    $t0 = Get-Date
    $gamePids = @($gameProcs | ForEach-Object { $_.Id }); $npuPids = @($npuProcs | ForEach-Object { $_.Id })
    $samples = New-Object System.Collections.Generic.List[object]
    $nextLog = 10; $limit = $Warmup + $Seconds + 45
    while (-not $pmProc.HasExited) {
        $el = ((Get-Date) - $t0).TotalSeconds
        if ($el -ge ($Warmup + 1) -and $el -le ($Warmup + $Seconds + 1)) { $samples.Add((Get-CounterSample ($gamePids + $npuPids))) }
        if ($el -ge $nextLog) { Say 'INFO' ('  已进行 {0:N0}s / {1}s ...' -f $el, ($Warmup + $Seconds)); $nextLog += 10 }
        if ($el -gt $limit) { Say 'WARN' 'PresentMon 超时未结束, 强制停止。'; try { $pmProc.Kill() } catch { }; break }
        Start-Sleep -Milliseconds 600
    }
    try { [void]$pmProc.WaitForExit(5000) } catch { }
    $err = ''; foreach ($f in $pmOut, $pmErr) { if (Test-Path -LiteralPath $f) { $err += (Get-Content -LiteralPath $f -Raw -ErrorAction SilentlyContinue) } }
    $haveCsv = (Test-Path -LiteralPath $csv) -and ((Get-Item -LiteralPath $csv).Length -gt 200)
    if (-not $haveCsv) {
        if (-not (Test-Admin) -and -not $Elevated -and $err -match '(?i)privilege|elevat|administrator|Performance Log Users|access.*denied') {
            Remove-Item -LiteralPath $dir0 -Recurse -Force -ErrorAction SilentlyContinue
            Invoke-SelfElevated
        }
        Say 'FAIL' 'PresentMon 没有产生数据。'
        if ($err) { foreach ($l in (($err -split "`r?`n") | Where-Object { $_ } | Select-Object -First 8)) { Say 'INFO' ('  ' + $l) } }
        Finish 3
    }
    Say 'STEP' '分析数据 ...'
    $counters = Get-CounterSummary $samples.ToArray() $gamePids $npuPids
    if (-not $counters.available) { Say 'WARN' '没有读到 GPU / CPU 占用率计数器, 报告里将缺少占用率。' }
    $extra = @{ label = $Label; renderRes = $RenderRes; outputRes = $OutputRes; seconds = $Seconds; warmup = $Warmup; npuPlayArgs = $NpuPlayArgs; notes = $Notes
                gameTitle = $GameTitle; gamePath = $gamePath; system = $sys; autoSr = $hint; warnings = @() }
    $rep = New-Report $csv $Mode $Game $counters 0 $extra
    if (-not $rep) {
        Say 'FAIL' "采集到的数据里没有 $Game 的有效帧 (游戏是否在呈现画面? 是否被最小化?)。"
        Finish 3
    }
    $html = Save-ReportFiles $rep $dir0
    Show-ReportSummary $rep
    Say 'OK' "报告已保存: $dir0"
    Say 'REPORT' $html
    Finish 0
}

# ------------------------------------------------------------ 动作: 离线自检
function Invoke-Selftest {
    $tmp = Join-Path $env:TEMP ('npu-bench-selftest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $script:ReportsDir = Join-Path $tmp 'reports'
    $rng = New-Object Random 42
    $hdr = 'Application,ProcessID,SwapChainAddress,PresentRuntime,SyncInterval,PresentFlags,AllowsTearing,PresentMode,TimeInMs,MsBetweenSimulationStart,MsBetweenPresents,MsBetweenDisplayChange,MsInPresentAPI,MsRenderPresentLatency,MsUntilDisplayed,CPUStartTimeInMs,MsBetweenAppStart,MsCPUBusy,MsCPUWait,MsGPULatency,MsGPUTime,MsGPUBusy,MsGPUWait,MsAnimationError,AnimationTime,MsFlipDelay,MsAllInputToPhotonLatency,MsClickToPhotonLatency'
    function New-FakeCsv([string]$path, $procs) {
        # procs: @{ app; pid; sc; ft (平均帧时间); jitter; spikeEvery; dropEvery }
        $sb = New-Object Text.StringBuilder; [void]$sb.AppendLine($hdr)
        foreach ($p in $procs) {
            $t = 0.0
            $n = 1800; if ($p.n) { $n = $p.n }
            for ($i = 1; $i -le $n; $i++) {
                $ft = $p.ft + ($rng.NextDouble() - 0.5) * $p.jitter
                if ($p.spikeEvery -gt 0 -and $i % $p.spikeEvery -eq 0) { $ft = $p.ft * 4 }
                $t += $ft
                $disp = if ($p.dropEvery -gt 0 -and $i % $p.dropEvery -eq 0) { 'NA' } else { $ft.ToString('F4', $inv) }
                [void]$sb.AppendLine(('{0},{1},{2},DXGI,0,0,0,Hardware Composed: Independent Flip,{3},NA,{4},{5},0.1,1.0,{6},{3},{4},{4},0.1,0.9,10,9,1,NA,NA,NA,NA,NA' -f $p.app, $p.pid, $p.sc, $t.ToString('F4', $inv), $ft.ToString('F4', $inv), $disp, ($ft * 1.2).ToString('F4', $inv)))
            }
        }
        [IO.File]::WriteAllText($path, $sb.ToString(), $utf8)
    }
    $specs = @(
        @{ mode = 'native';  render = '1920x1080'; out = '1920x1080'; procs = @(@{ app = 'MadMax.exe'; pid = 100; sc = '0xA'; ft = 25.0; jitter = 4; spikeEvery = 300; dropEvery = 0 }) },
        @{ mode = 'autosr';  render = '1280x720';  out = '1920x1080'; procs = @(@{ app = 'MadMax.exe'; pid = 100; sc = '0xA'; ft = 19.2; jitter = 3; spikeEvery = 450; dropEvery = 0 }) },
        @{ mode = 'npuplay'; render = '1280x720';  out = '1920x1080'; procs = @(@{ app = 'MadMax.exe'; pid = 100; sc = '0xA'; ft = 14.0; jitter = 3; spikeEvery = 0; dropEvery = 0 }, @{ app = 'npu-play.exe'; pid = 200; sc = '0xB'; ft = 25.0; jitter = 8; spikeEvery = 200; dropEvery = 20 }, @{ app = 'npu-play.exe'; pid = 200; sc = '0xC'; ft = 500.0; jitter = 1; spikeEvery = 0; dropEvery = 0; n = 100 }) }
    )
    $dirs = @(); $ok = $true
    foreach ($s in $specs) {
        $c = Join-Path $tmp ($s.mode + '.csv'); New-FakeCsv $c $s.procs
        $extra = @{ label = ''; renderRes = $s.render; outputRes = $s.out; seconds = 60; warmup = 10; npuPlayArgs = ''; notes = ''; gameTitle = 'Mad Max'; gamePath = ''; system = (Get-SystemInfo 'MadMax.exe'); autoSr = (Get-AutoSrHint ''); warnings = @() }
        $rep = New-Report $c $s.mode 'MadMax.exe' ([ordered]@{ available = $true; samples = 3; gpu3dPct = (Get-Series @(50, 60, 55)); gpu3dGamePct = (Get-Series @(40, 50, 45)); npuPct = (Get-Series @(0, 30, 20)); cpuPct = (Get-Series @(30, 35, 33)) }) 0 $extra
        if (-not $rep) { Say 'FAIL' "自检: $($s.mode) 报告生成失败"; $ok = $false; continue }
        $d = Join-Path $script:ReportsDir $rep.id; $html = Save-ReportFiles $rep $d; $dirs += $d
        Say 'INFO' ('{0}: primary={1} displayedFps={2} low1={3} stutter={4}%' -f $s.mode, $rep.primaryProcess, $rep.primary.displayedFps, $rep.primary.low1, $rep.primary.stutterPct)
        foreach ($f in 'report.json', 'report.md', 'report.html') { if (-not (Test-Path -LiteralPath (Join-Path $d $f))) { Say 'FAIL' "缺少 $f"; $ok = $false } }
        # 预期: native≈40 FPS, autosr≈52, npuplay 主进程=npu-play≈40 (显示帧率因每 20 帧丢 1 帧而更低)
        $exp = @{ native = 40.0; autosr = 52.0; npuplay = 40.0 }[$s.mode]
        if ([math]::Abs($rep.primary.fps - $exp) -gt 3.0) { Say 'FAIL' "自检: $($s.mode) 提交帧率 $($rep.primary.fps) 偏离预期 $exp"; $ok = $false }
        if ($s.mode -eq 'npuplay') {
            if ($rep.primaryProcess -ne 'npu-play.exe') { Say 'FAIL' '自检: npuplay 主进程应为 npu-play.exe'; $ok = $false }
            if ($rep.primary.swapChain -ne '0xB') { Say 'FAIL' '自检: 应选帧数最多的交换链 0xB'; $ok = $false }
            if ($rep.primary.dropPct -lt 4 -or $rep.primary.dropPct -gt 6) { Say 'FAIL' "自检: dropPct $($rep.primary.dropPct) 应约 5"; $ok = $false }
            if ([math]::Abs($rep.game_stats.fps - 71.4) -gt 4) { Say 'FAIL' "自检: 游戏自身帧率 $($rep.game_stats.fps) 应约 71"; $ok = $false }
        }
        if ($s.mode -eq 'native' -and ($rep.primary.low1 -ge $rep.primary.fps -or $rep.primary.low01 -gt $rep.primary.low1)) { Say 'FAIL' '自检: 1% Low 应小于平均帧率, 且 0.1% Low <= 1% Low'; $ok = $false }
    }
    if ($ok) {
        $script:Reports = ($dirs -join ','); $script:Baseline = ''
        $reps = Read-Reports $script:Reports
        $bi = Select-Baseline $reps ''
        if ($reps[$bi].mode -ne 'native') { Say 'FAIL' '自检: 基准应为 native'; $ok = $false }
        $md = ConvertTo-Md $reps $bi; $html = ConvertTo-Html5 $reps $bi
        if ($md -notmatch '显示帧率 FPS' -or $md -notmatch '\([▲▼]?[+-]\d' -or $html -notmatch 'class="d (up|dn)"' -or $html -notmatch 'class="best"' -or $html -notmatch '综合表现' -or $md -notmatch '## 综合结论') { Say 'FAIL' '自检: 对比输出缺少预期内容 (指标行 / 增减百分比 / 着色)'; $ok = $false }
        $bi2 = Select-Baseline $reps 'autosr'
        if ($reps[$bi2].mode -ne 'autosr') { Say 'FAIL' '自检: 按标签选择基准失败'; $ok = $false }
        Write-Host $md
    }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    if ($ok) { Write-Output 'SELFTEST PASS'; exit 0 }
    Write-Output 'SELFTEST FAIL'; exit 1
}

try {
    switch ($Action) {
        'Capture'  { Invoke-Capture }
        'Analyze'  { Invoke-Analyze }
        'Compare'  { Invoke-Compare }
        'Selftest' { Invoke-Selftest }
    }
} catch {
    Say 'FAIL' ('内部错误: ' + $_.Exception.Message)
    Say 'INFO' ($_.ScriptStackTrace -replace "`r?`n", ' | ')
    Finish 1
}
