# npu-play-shot.ps1 — 屏幕截图 (超分前 / 超分后画面对比). 单独成文件: 即使被安全软件拦截, 也只是少了截图功能, 不影响其他功能.
# 只被 dot-source; 不发送任何按键, 只读取当前屏幕内容 (GDI), 保存到用户指定的文件.
function Initialize-ShotLib {
    if ($script:ShotReady) { return }
    Add-Type -AssemblyName System.Drawing
    Add-Type -AssemblyName System.Windows.Forms
    if (-not ('NpuPlay.ShotNative' -as [type])) {
        Add-Type -Namespace NpuPlay -Name ShotNative -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct POINT { public int X, Y; }
'@
    }
    try { [void][NpuPlay.ShotNative]::SetProcessDPIAware() } catch { }
    $script:ShotReady = $true
}
function Get-ForegroundInfo {
    Initialize-ShotLib
    $h = [NpuPlay.ShotNative]::GetForegroundWindow()
    if ($h -eq [IntPtr]::Zero) { return $null }
    [uint32]$procId = 0
    [void][NpuPlay.ShotNative]::GetWindowThreadProcessId($h, [ref]$procId)
    $n = ''; try { $n = (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch { }
    return [pscustomobject]@{ Handle = $h; Pid = $procId; Name = $n }
}
# 画面几乎全黑 (抽样平均亮度 < 3): 独占全屏 / 受保护内容用屏幕截图常常得到黑屏
function Test-BitmapDark($bmp) {
    $sum = 0.0; $n = 0
    for ($yy = 0; $yy -lt 18; $yy++) { for ($xx = 0; $xx -lt 32; $xx++) {
        $c = $bmp.GetPixel([int](($xx + 0.5) * $bmp.Width / 32), [int](($yy + 0.5) * $bmp.Height / 18))
        $sum += 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B; $n++ } }
    return (($sum / [math]::Max(1, $n)) -lt 3.0)
}
# 前台窗口的客户区 (不含标题栏 / 边框) 在屏幕上的矩形, 并限制在窗口所在显示器内; 取不到或太小返回 $null
function Get-WindowClientBounds($fg) {
    try {
        if ([NpuPlay.ShotNative]::IsIconic($fg.Handle)) { return $null }
        $r = New-Object NpuPlay.ShotNative+RECT
        if (-not [NpuPlay.ShotNative]::GetClientRect($fg.Handle, [ref]$r)) { return $null }
        $pt = New-Object NpuPlay.ShotNative+POINT
        if (-not [NpuPlay.ShotNative]::ClientToScreen($fg.Handle, [ref]$pt)) { return $null }
        $rect = New-Object Drawing.Rectangle($pt.X, $pt.Y, ($r.Right - $r.Left), ($r.Bottom - $r.Top))
        $mon = [Windows.Forms.Screen]::FromHandle($fg.Handle).Bounds
        $rect.Intersect($mon)
        if ($rect.Width -lt 160 -or $rect.Height -lt 90) { return $null }
        return $rect
    } catch { return $null }
}
# 只截取游戏窗口的画面区域 (窗口化时不含桌面 / 其他窗口; 无边框全屏时就是整个屏幕; 取不到窗口区域时退回整个显示器) 到 $path (PNG). allowNames 非空时, 前台窗口必须是其中的进程 (避免截到启动器自己).
# 返回 @{ ok; msg; w; h }
function Save-ScreenShot([string]$path, [string[]]$allowNames = @()) {
    Initialize-ShotLib
    $fg = Get-ForegroundInfo
    if ($allowNames.Count -gt 0 -and (-not $fg -or $allowNames -notcontains $fg.Name)) {
        return @{ ok = $false; msg = ('前台窗口是 {0}, 不是游戏, 没有截图 (请保持游戏在前台)' -f $(if ($fg -and $fg.Name) { $fg.Name } else { '未知' })) }
    }
    $bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    if ($fg) { try { $bounds = [Windows.Forms.Screen]::FromHandle($fg.Handle).Bounds } catch { } }
    $cb = $(if ($fg) { Get-WindowClientBounds $fg } else { $null })
    if ($cb) { $bounds = $cb }
    $bmp = $null
    try {
        $b = New-Object Drawing.Bitmap($bounds.Width, $bounds.Height)
        $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen($bounds.Location, [Drawing.Point]::Empty, $bounds.Size); $g.Dispose()
        if (Test-BitmapDark $b) { $b.Dispose() } else { $bmp = $b }
    } catch { }
    if (-not $bmp) { return @{ ok = $false; msg = '截到的是黑屏 / 截图失败 (独占全屏游戏常见; 改成窗口化 / 无边框全屏后可以截到)' } }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        $bmp.Save($path, [Drawing.Imaging.ImageFormat]::Png)
        return @{ ok = $true; msg = ''; w = $bmp.Width; h = $bmp.Height }
    } finally { $bmp.Dispose() }
}
