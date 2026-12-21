# npu-play-sys.ps1 — 启动器和性能测试脚本共用的系统辅助函数 (没有界面代码, 只被 dot-source)
#   桌面分辨率: 读取 / 枚举 / 临时切换 / 恢复 (只改当前会话, 不写注册表, 注销或重启后自动恢复)
#   Auto SR 开关: 由「校准」从注册表学到开关的写法, 之后按学到的写法自动开 / 关, 并可恢复原值
#   分辨率下拉选项、日志打包

if (-not ('NpuDisp' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class NpuDisp {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput;
        public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency;
        public int dmICMMethod; public int dmICMIntent; public int dmMediaType; public int dmDitherType;
        public int dmReserved1; public int dmReserved2; public int dmPanningWidth; public int dmPanningHeight;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string dev, int mode, ref DEVMODE dm);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsExW(string dev, ref DEVMODE dm, IntPtr hwnd, uint flags, IntPtr lp);

    static DEVMODE NewDm() { DEVMODE d = new DEVMODE(); d.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return d; }

    // 当前模式 {宽, 高, 刷新率, 位深}; 失败返回 null
    public static int[] Current() {
        DEVMODE d = NewDm();
        if (!EnumDisplaySettingsW(null, -1, ref d)) return null;
        return new int[] { d.dmPelsWidth, d.dmPelsHeight, d.dmDisplayFrequency, d.dmBitsPerPel };
    }
    // 所有模式 {宽, 高, 刷新率, 位深}
    public static List<int[]> All() {
        List<int[]> l = new List<int[]>();
        for (int i = 0; i < 4000; i++) {
            DEVMODE d = NewDm();
            if (!EnumDisplaySettingsW(null, i, ref d)) break;
            l.Add(new int[] { d.dmPelsWidth, d.dmPelsHeight, d.dmDisplayFrequency, d.dmBitsPerPel });
        }
        return l;
    }
    // 切换到 w x h (hz<=0 时选该分辨率下刷新率最高的模式). test=true 只测试不应用. 返回 ChangeDisplaySettings 的结果码 (0 = 成功), 找不到该模式返回 -100
    public static int Set(int w, int h, int hz, bool test) {
        int[] cur = Current(); int bits = (cur != null) ? cur[3] : 32;
        DEVMODE best = NewDm(); bool found = false; int bestHz = -1;
        for (int i = 0; i < 4000; i++) {
            DEVMODE d = NewDm();
            if (!EnumDisplaySettingsW(null, i, ref d)) break;
            if (d.dmPelsWidth != w || d.dmPelsHeight != h || d.dmBitsPerPel != bits) continue;
            if (hz > 0) { if (d.dmDisplayFrequency == hz) { best = d; found = true; break; } }
            else if (d.dmDisplayFrequency > bestHz) { best = d; bestHz = d.dmDisplayFrequency; found = true; }
        }
        if (!found) return -100;
        best.dmFields = 0x80000 | 0x100000 | 0x400000 | 0x40000;   // PELSWIDTH | PELSHEIGHT | DISPLAYFREQUENCY | BITSPERPEL
        return ChangeDisplaySettingsExW(null, ref best, IntPtr.Zero, test ? 2u : 0u, IntPtr.Zero);
    }
}
'@
}

$script:ResRx = '^\s*(\d{3,5})\s*[xX×*]\s*(\d{3,5})\s*$'

# ---------------------------------------------------------------- 分辨率文本 / 下拉选项
function ConvertFrom-ResText([string]$t) {
    $m = [regex]::Match([string]$t, $script:ResRx)
    if (-not $m.Success) { return $null }
    $w = [int]$m.Groups[1].Value; $h = [int]$m.Groups[2].Value
    if ($w -lt 320 -or $h -lt 200 -or $w -gt 15360 -or $h -gt 8640) { return $null }
    return [pscustomobject]@{ W = $w; H = $h; Text = ('{0}x{1}' -f $w, $h) }
}
function Get-DesktopMode {
    try { $c = [NpuDisp]::Current(); if ($c) { return [pscustomobject]@{ W = $c[0]; H = $c[1]; Hz = $c[2]; Bits = $c[3]; Text = ('{0}x{1}' -f $c[0], $c[1]) } } } catch { }
    return $null
}
# 当前显示器支持的分辨率 (去重, 从大到小)
function Get-DesktopModeList {
    $set = @{}
    try { foreach ($m in [NpuDisp]::All()) { if ($m[0] -ge 1024 -and $m[1] -ge 576) { $set[('{0}x{1}' -f $m[0], $m[1])] = [long]$m[0] * $m[1] } } } catch { }
    return @($set.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { $_.Key })
}
# 输出分辨率下拉: 显示器支持的模式 + 常见分辨率
function Get-OutputResOptions {
    $common = @('3840x2160', '2880x1800', '2560x1600', '2560x1440', '2560x1080', '1920x1200', '1920x1080', '1600x900', '1366x768', '1280x720')
    $list = New-Object System.Collections.Generic.List[string]
    # 只列显示器真正支持的分辨率 (拿不到列表时才退回常见分辨率), 避免选到设不上的值
    $modes = @(Get-DesktopModeList)
    foreach ($x in $(if ($modes.Count -gt 0) { $modes } else { $common })) { if ($x -and -not $list.Contains($x)) { $list.Add($x) } }
    return @($list | Sort-Object { $r = ConvertFrom-ResText $_; [long]$r.W * $r.H } -Descending)
}
# 渲染分辨率下拉: 按输出分辨率的 50% / 2/3 / 75% / 5/6 缩放 (取偶数) + 常见 16:9 分辨率, 只保留比输出小的
function Get-RenderResOptions([string]$outText) {
    $o = ConvertFrom-ResText $outText
    $list = New-Object System.Collections.Generic.List[string]
    if ($o) {
        foreach ($f in 0.5, (2.0 / 3.0), 0.75, (5.0 / 6.0)) {
            $w = 2 * [int][math]::Round($o.W * $f / 2.0); $h = 2 * [int][math]::Round($o.H * $f / 2.0)
            $t = '{0}x{1}' -f $w, $h; if (-not $list.Contains($t)) { $list.Add($t) }
        }
    }
    foreach ($t in '960x540', '1280x720', '1600x900', '1920x1080', '2560x1440') {
        $r = ConvertFrom-ResText $t
        if ($o -and ([long]$r.W * $r.H) -ge ([long]$o.W * $o.H)) { continue }
        if (-not $list.Contains($t)) { $list.Add($t) }
    }
    return @($list | Sort-Object { $r = ConvertFrom-ResText $_; [long]$r.W * $r.H })
}

# ---------------------------------------------------------------- 桌面分辨率 (临时切换)
# 返回 @{ ok; changed; orig = 切换前的模式 (供 Restore-DesktopRes 用); msg }
function Set-DesktopRes([string]$resText) {
    $r = ConvertFrom-ResText $resText
    $cur = Get-DesktopMode
    if (-not $r) { return @{ ok = $false; changed = $false; orig = $cur; msg = "分辨率格式不对: $resText (应为 1920x1080)" } }
    if (-not $cur) { return @{ ok = $false; changed = $false; orig = $null; msg = '读不到当前桌面分辨率。' } }
    if ($cur.W -eq $r.W -and $cur.H -eq $r.H) { return @{ ok = $true; changed = $false; orig = $cur; msg = ('桌面分辨率已是 {0}。' -f $r.Text) } }
    # 优先沿用当前刷新率
    $code = [NpuDisp]::Set($r.W, $r.H, $cur.Hz, $true)
    $hz = $cur.Hz
    if ($code -ne 0) { $code = [NpuDisp]::Set($r.W, $r.H, 0, $true); $hz = 0 }
    if ($code -eq -100) { return @{ ok = $false; changed = $false; orig = $cur; msg = ('显示器不支持 {0}。' -f $r.Text) } }
    if ($code -ne 0) { return @{ ok = $false; changed = $false; orig = $cur; msg = ('系统拒绝切换到 {0} (代码 {1})。' -f $r.Text, $code) } }
    $code = [NpuDisp]::Set($r.W, $r.H, $hz, $false)
    if ($code -ne 0) { return @{ ok = $false; changed = $false; orig = $cur; msg = ('切换到 {0} 失败 (代码 {1})。' -f $r.Text, $code) } }
    $now = Get-DesktopMode
    return @{ ok = $true; changed = $true; orig = $cur; msg = ('桌面分辨率 {0}x{1}@{2}Hz → {3}@{4}Hz (仅本次会话, 测试结束后恢复)。' -f $cur.W, $cur.H, $cur.Hz, $r.Text, $now.Hz) }
}
function Restore-DesktopRes($orig) {
    if (-not $orig) { return $false }
    $cur = Get-DesktopMode
    if ($cur -and $cur.W -eq $orig.W -and $cur.H -eq $orig.H) { return $true }
    $code = [NpuDisp]::Set([int]$orig.W, [int]$orig.H, [int]$orig.Hz, $false)
    if ($code -ne 0) { $code = [NpuDisp]::Set([int]$orig.W, [int]$orig.H, 0, $false) }
    return ($code -eq 0)
}

# ---------------------------------------------------------------- Auto SR 开关
# Windows 把每个程序的图形偏好存在 HKCU\Software\Microsoft\DirectX\UserGpuPreferences (值名 = exe 完整路径,
# 值 = "键=值;键=值;"), 全局默认存在 DirectXUserGlobalSettings。「自动超分辨率」具体对应哪个键, 不同 Windows 版本
# 写法不同且没有公开文档, 所以不硬编码: 由用户在 Windows 设置里把开关各切一次, 本函数对比前后差异, 学到「开 / 关」各改了哪些键。
$script:GpuPrefKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'

function ConvertFrom-GpuPref([string]$s) {
    $h = [ordered]@{}
    foreach ($t in ([string]$s -split ';')) {
        $t = $t.Trim(); if (-not $t) { continue }
        $i = $t.IndexOf('='); if ($i -lt 1) { continue }
        $h[$t.Substring(0, $i)] = $t.Substring($i + 1)
    }
    return $h
}
function ConvertTo-GpuPref($h) {
    $parts = @(); foreach ($k in $h.Keys) { $parts += ('{0}={1};' -f $k, $h[$k]) }
    return ($parts -join '')
}
# 读取某个程序 (及全局) 当前的原始值; app / global 为 $null 表示不存在
function Get-GpuPrefRaw([string]$exePath, [string]$key = $script:GpuPrefKey) {
    $r = [ordered]@{ appName = ''; app = $null; global = $null }
    try {
        $k = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
        foreach ($p in $k.PSObject.Properties) {
            if ($p.Name -in 'PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider') { continue }
            if ($p.Name -ieq 'DirectXUserGlobalSettings') { $r.global = [string]$p.Value }
            elseif ($exePath -and $p.Name -ieq $exePath) { $r.appName = $p.Name; $r.app = [string]$p.Value }
        }
    } catch { }
    return $r
}
# 对比「关」「开」两次的原始值, 得到 @{ target = app|global; on = @{键=值或$null(删除)}; off = @{...} }; 没有差异返回 $null
function New-AutoSrProfile($offRaw, $onRaw) {
    foreach ($t in 'app', 'global') {
        $a = ConvertFrom-GpuPref ([string]$offRaw[$t]); $b = ConvertFrom-GpuPref ([string]$onRaw[$t])
        $on = @{}; $off = @{}
        foreach ($k in $b.Keys) { if (-not $a.Contains($k) -or $a[$k] -ne $b[$k]) { $on[$k] = $b[$k]; $off[$k] = $(if ($a.Contains($k)) { $a[$k] } else { $null }) } }
        foreach ($k in $a.Keys) { if (-not $b.Contains($k)) { $on[$k] = $null; $off[$k] = $a[$k] } }
        if ($on.Count -gt 0) { return @{ target = $t; on = $on; off = $off } }
    }
    return $null
}
# settings.json 读回来是 PSCustomObject, 转回哈希表
function ConvertTo-AutoSrProfile($o) {
    if (-not $o -or -not $o.target -or -not $o.on -or -not $o.off) { return $null }
    $f = { param($x) $h = @{}; foreach ($p in $x.PSObject.Properties) { $h[$p.Name] = $(if ($null -eq $p.Value) { $null } else { [string]$p.Value }) }; $h }
    $on = & $f $o.on; $off = & $f $o.off
    if ($on.Count -eq 0) { return $null }
    return @{ target = [string]$o.target; on = $on; off = $off }
}
function Test-AutoSr($prof, [string]$exePath, [bool]$enable, [string]$key = $script:GpuPrefKey) {
    $raw = Get-GpuPrefRaw $exePath $key
    $t = ConvertFrom-GpuPref ([string]$raw[$prof.target])
    $map = $(if ($enable) { $prof.on } else { $prof.off })
    foreach ($k in $map.Keys) {
        if ($null -eq $map[$k]) { if ($t.Contains($k)) { return $false } }
        elseif (-not $t.Contains($k) -or $t[$k] -ne $map[$k]) { return $false }
    }
    return $true
}
# 按学到的写法开 / 关 Auto SR, 写完读回确认; 返回 $true = 注册表里已是目标状态 (不代表游戏已经在用, 部分游戏需重启)
function Set-AutoSr($prof, [string]$exePath, [bool]$enable, [string]$key = $script:GpuPrefKey) {
    if (-not $prof) { return $false }
    if ($prof.target -eq 'app' -and -not $exePath) { return $false }
    $raw = Get-GpuPrefRaw $exePath $key
    $map = $(if ($enable) { $prof.on } else { $prof.off })
    if ($prof.target -eq 'app') { $cur = $raw.app; $name = $(if ($raw.appName) { $raw.appName } else { $exePath }) }
    else { $cur = $raw.global; $name = 'DirectXUserGlobalSettings' }
    $t = ConvertFrom-GpuPref ([string]$cur)
    foreach ($k in @($map.Keys)) { if ($null -eq $map[$k]) { [void]$t.Remove($k) } else { $t[$k] = [string]$map[$k] } }
    if (-not (Test-Path -LiteralPath $key)) { [void](New-Item -Path $key -Force) }
    if ($t.Count -eq 0 -and $prof.target -eq 'app') { Remove-ItemProperty -LiteralPath $key -Name $name -ErrorAction SilentlyContinue }
    else { Set-ItemProperty -LiteralPath $key -Name $name -Value (ConvertTo-GpuPref $t) -Type String }
    return (Test-AutoSr $prof $exePath $enable $key)
}
# 把 Get-GpuPrefRaw 取到的快照原样写回 (原来不存在的值会被删除)
function Restore-GpuPrefRaw($snap, [string]$exePath, [string]$key = $script:GpuPrefKey) {
    if (-not $snap) { return }
    try {
        $cur = Get-GpuPrefRaw $exePath $key
        if ($exePath) {
            $name = $(if ($cur.appName) { $cur.appName } elseif ($snap.appName) { $snap.appName } else { $exePath })
            if ($null -eq $snap.app) { if ($null -ne $cur.app) { Remove-ItemProperty -LiteralPath $key -Name $name -ErrorAction SilentlyContinue } }
            else { Set-ItemProperty -LiteralPath $key -Name $name -Value $snap.app -Type String }
        }
        if ($null -eq $snap.global) { if ($null -ne $cur.global) { Remove-ItemProperty -LiteralPath $key -Name 'DirectXUserGlobalSettings' -ErrorAction SilentlyContinue } }
        else { Set-ItemProperty -LiteralPath $key -Name 'DirectXUserGlobalSettings' -Value $snap.global -Type String }
    } catch { }
}
function Resolve-GamePath([string]$exe) {
    $n = [IO.Path]::GetFileNameWithoutExtension($exe)
    foreach ($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) {
        try { if ($p.Path) { return [string]$p.Path } } catch { }
    }
    return ''
}

# ---------------------------------------------------------------- 日志打包 (方便把现象发给开发者)
function New-DiagBundle([string]$dataDir, [string]$outDir, [string]$version, [string]$extraText = '') {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $stage = Join-Path $env:TEMP ('npu-diag-' + $stamp)
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    try {
        $logs = @(Get-ChildItem -LiteralPath $dataDir -Filter '*.log' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 15)
        if ($logs.Count) { $ld = Join-Path $stage 'logs'; New-Item -ItemType Directory -Force -Path $ld | Out-Null; foreach ($f in $logs) { Copy-Item -LiteralPath $f.FullName -Destination $ld -Force } }
        $st = Join-Path $dataDir 'settings.json'
        if (Test-Path -LiteralPath $st) { Copy-Item -LiteralPath $st -Destination $stage -Force }
        $rd = Join-Path $dataDir 'reports'
        if (Test-Path -LiteralPath $rd) {
            $dirs = @(Get-ChildItem -LiteralPath $rd -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'compare' } | Sort-Object Name -Descending | Select-Object -First 6)
            foreach ($d in $dirs) {
                $dd = Join-Path $stage ('reports\' + $d.Name); New-Item -ItemType Directory -Force -Path $dd | Out-Null
                foreach ($n in 'report.json', 'report.md', 'report.html') { $p = Join-Path $d.FullName $n; if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination $dd -Force } }
            }
            $cd = Join-Path $rd 'compare'
            if (Test-Path -LiteralPath $cd) {
                $cf = @(Get-ChildItem -LiteralPath $cd -Filter '*.html' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 3)
                if ($cf.Count) { $dd = Join-Path $stage 'reports\compare'; New-Item -ItemType Directory -Force -Path $dd | Out-Null; foreach ($f in $cf) { Copy-Item -LiteralPath $f.FullName -Destination $dd -Force } }
            }
        }
        $dm = Get-DesktopMode
        $info = @(
            "launcher: $version", "time: $(Get-Date -Format s)", "PowerShell: $($PSVersionTable.PSVersion)",
            "OS: $([Environment]::OSVersion.VersionString)  arch: $env:PROCESSOR_ARCHITECTURE", "host: $env:COMPUTERNAME",
            $(if ($dm) { 'desktop: {0}x{1}@{2}Hz' -f $dm.W, $dm.H, $dm.Hz } else { 'desktop: ?' })
        )
        if ($extraText) { $info += $extraText }
        Set-Content -LiteralPath (Join-Path $stage 'system.txt') -Value $info -Encoding UTF8
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
        $zip = Join-Path $outDir ('npu-play-diag-' + $stamp + '.zip')
        Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -Force
        return $zip
    } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}

