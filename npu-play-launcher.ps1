<#
  npu-play 快速启动器 (WinForms GUI, 深色主题 - 参考 QAI AppBuilder 配色)
  由 npu-play-launcher.bat 调用。仅封装 npu-play.exe 的命令行, 不修改其本身。
  配套脚本: npu-play-setup.ps1 (环境检查/安装)  npu-play-update.ps1 (检查更新/升级)
  参数:
    -SelfTest        构建界面并做自检后退出
    -Screenshot <f>  构建界面, 截图保存为 PNG 后退出 (用于验证界面外观)
    -UiScale <x>     强制界面缩放倍数 (如 1.75, 仅用于在低 DPI 机器上复现高 DPI 外观; 默认按系统 DPI)
#>
param([switch]$SelfTest, [string]$Screenshot = '', [double]$UiScale = 0)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try {
    Add-Type -Namespace NpuPlay -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attr, ref int val, int size);
'@
    [void][NpuPlay.Native]::SetProcessDPIAware()
} catch { }
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------- DPI 缩放
# 不用 WinForms 的 AutoScale (在 PowerShell 里只缩放窗口和字体, 子控件不会跟着缩放, 高 DPI 下会错位/截断),
# 而是把所有布局数值 (设计值按 96 DPI) 手动乘以缩放倍数, 字体统一用像素单位。
$script:Scale = 1.0
try {
    $g0 = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $script:Scale = $g0.DpiX / 96.0; $g0.Dispose()
} catch { }
if ($UiScale -gt 0) { $script:Scale = $UiScale }
if ($script:Scale -lt 1.0) { $script:Scale = 1.0 }
function S([double]$v) { [int][math]::Round($v * $script:Scale) }
function New-Font([string]$name, [double]$px, [Drawing.FontStyle]$style = [Drawing.FontStyle]::Regular) {
    New-Object Drawing.Font($name, [single]($px * $script:Scale), $style, [Drawing.GraphicsUnit]::Pixel)
}

$script:Root      = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:DataDir   = Join-Path $env:LOCALAPPDATA 'npu-play-launcher'
$script:Settings  = Join-Path $script:DataDir 'settings.json'
$script:LogFile   = $null
$script:LogPos    = 0
$script:SetupPs1  = Join-Path $script:Root 'npu-play-setup.ps1'
$script:UpdatePs1 = Join-Path $script:Root 'npu-play-update.ps1'
$script:SetupProc = $null
$script:AfterSetup = $null
$script:UpProc    = $null     # 更新相关后台进程
$script:UpKind    = ''        # check | launcher | npuplay
$script:UpSilent  = $false
$script:UpOut     = ''
$script:UpLog     = ''
$script:UpInfo    = $null
$script:BenchPs1  = Join-Path $script:Root 'npu-play-bench.ps1'
$script:ReportsDir = Join-Path $script:DataDir 'reports'
$script:BenchProc  = $null     # 性能采集 / 对比后台进程
$script:BenchKind  = ''        # capture | compare
$script:Suite      = $null     # 一键测试三种方式的流程状态
$script:CmpChecked = 0         # 「报告对比」页当前勾选的报告数
$script:CmpLoading = $false
$script:CmpAll     = @()       # 报告对比页: 全部报告 / 勾选状态 (按目录) / 筛选文字
$script:CmpSel     = @{}
$script:CmpFilter  = ''
$script:AutoSrProfile = $null  # 「校准 Auto SR」学到的开关写法 (没校准则为 $null)
$script:AutoSrSnap = $null     # 测试开始前 Auto SR 相关注册表值的快照 (结束后原样写回)
$script:AutoSrPath = ''
$script:CurAutoSr  = 'manual'  # 本次采集的 Auto SR 状态: on | off | manual
$script:DeskOrig   = $null     # 测试前的桌面分辨率 (结束后恢复)
$script:NoCompareForBench = $false   # 本次测试临时忽略「启动即分屏对比」
$script:BenchStart = $null; $script:BenchWarm = 0; $script:BenchSec = 0
$script:Counting   = $false    # 采集前倒计时中
$script:CountCancel = $false
$script:BenchCancelled = $false
$script:ShotBefore = ''
$script:LastSuite  = $null     # 上次未完成的一键测试: game / done / reports
. (Join-Path $script:Root 'npu-play-sys.ps1')
try { . (Join-Path $script:Root 'npu-play-shot.ps1') } catch { }   # 截图功能单独成文件, 被拦截只是少了截图
$script:BenchLog   = ''
$inv = [Globalization.CultureInfo]::InvariantCulture
$script:Version = '0.0.0'
try { $vf = Join-Path $script:Root 'VERSION'; if (Test-Path -LiteralPath $vf) { $script:Version = (Get-Content -LiteralPath $vf -Raw).Trim() } } catch { }

# ---------------------------------------------------------------- 主题 (QAI AppBuilder 深青绿)
function Hex([string]$h) { [Drawing.ColorTranslator]::FromHtml($h) }
$T = @{
    bg = Hex '#0b1210'; panel = Hex '#12201c'; input = Hex '#0c1512'; hover = Hex '#15241f'
    line = Hex '#243832'; lineStrong = Hex '#355248'; text = Hex '#e8f2ec'; text2 = Hex '#c9d8cf'
    muted = Hex '#8aa398'; faint = Hex '#728b80'; accent = Hex '#1ec8a5'; accent2 = Hex '#0e9f82'
    onAccent = Hex '#04140f'; pass = Hex '#3dd68c'; warn = Hex '#e6b84d'; fail = Hex '#ff6b6b'
    run = Hex '#4db7ff'; codeBg = Hex '#0a100e'; danger = Hex '#7a2f2f'; dangerHover = Hex '#9a3b3b'
}
$script:PenLine = New-Object Drawing.Pen($T.line)
$fontUi    = New-Font 'Segoe UI' 12
$fontBold  = New-Font 'Segoe UI Semibold' 12
$fontTitle = New-Font 'Segoe UI Semibold' 23
$fontMono  = New-Font 'Consolas' 12

# ---------------------------------------------------------------- helpers
function Find-Exe {
    $cands = @(
        (Join-Path $script:Root 'npu-play.exe'),
        (Join-Path $script:Root 'build\Release\npu-play.exe'),
        (Join-Path $script:Root 'build\RelWithDebInfo\npu-play.exe'),
        (Join-Path $script:Root 'bin\npu-play.exe')
    )
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { return $c } }
    # 在 <启动器目录>\npu-play 下优先取版本号最高的 (升级功能并排安装的目录)
    $inst = Join-Path $script:Root 'npu-play'
    if (Test-Path -LiteralPath $inst) {
        $f = Get-ChildItem -LiteralPath $inst -Filter 'npu-play.exe' -Recurse -Depth 2 -ErrorAction SilentlyContinue |
             Sort-Object { try { [version](([regex]::Match($_.DirectoryName, 'v(\d+(?:\.\d+){1,3})')).Groups[1].Value) } catch { [version]'0.0' } } -Descending |
             Select-Object -First 1
        if ($f) { return $f.FullName }
    }
    $f = Get-ChildItem -LiteralPath $script:Root -Filter 'npu-play.exe' -Recurse -Depth 3 -ErrorAction SilentlyContinue |
         Select-Object -First 1
    if ($f) { return $f.FullName }
    return ''
}

function Get-ProcName { [IO.Path]::GetFileNameWithoutExtension($txtExe.Text) }

function Get-Running {
    $n = Get-ProcName
    if (-not $n) { return @() }
    @(Get-Process -Name $n -ErrorAction SilentlyContinue)
}

function Append-Log([string]$text) {
    if (-not $text) { return }
    foreach ($part in ($text -split '(?<=\n)')) {
        if ($part -eq '') { continue }
        $col = $T.text2
        if     ($part -match '(?i)失败|错误|error|fail|未找到|SKIPPED|无法|不匹配|不支持') { $col = $T.fail }
        elseif ($part -match '(?i)警告|warn|提示|需要重启|缺少')                      { $col = $T.warn }
        elseif ($part -match '(?i)通过|成功|就绪|READY|\bPASS\b|已找到|已更新|已安装|已是最新') { $col = $T.pass }
        elseif ($part -match '^\s*>|^\s*\[STEP\]|^\s*==')                              { $col = $T.accent }
        $txtLog.SelectionStart = $txtLog.TextLength
        $txtLog.SelectionLength = 0
        $txtLog.SelectionColor = $col
        $txtLog.AppendText($part)
    }
    $txtLog.SelectionStart = $txtLog.TextLength
    $txtLog.ScrollToCaret()
}
function Write-Log([string]$msg) { Append-Log ($msg + [Environment]::NewLine) }

function Test-Exe {
    if (-not $txtExe.Text -or -not (Test-Path -LiteralPath $txtExe.Text -PathType Leaf)) {
        [void][Windows.Forms.MessageBox]::Show("找不到 npu-play.exe。`n可以:`n  · 点「浏览...」选择已有的 npu-play.exe`n  · 点「安装 npu-play」(版本与升级卡片) 自动下载最新版",
            'npu-play 启动器', 'OK', 'Warning')
        return $false
    }
    return $true
}

# 以隐藏窗口运行 exe, 输出重定向到日志文件, 由定时器读到界面里
function Start-Job-Exe([string[]]$cliArgs) {
    if (-not (Test-Exe)) { return $false }
    $exe = $txtExe.Text
    New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null
    $script:LogFile = Join-Path $script:DataDir ('run-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    $script:LogPos  = 0
    # 启动器进程是在设置 NPU_PLAY_QNN_DLL 之前打开的话, 它自己的环境里没有这个变量 (setup 写的是用户级变量, 只对新进程生效),
    # 子进程 npu-play.exe 会找不到 QNN EP -> 这里每次启动前从用户环境刷新一下
    $userQnn = [Environment]::GetEnvironmentVariable('NPU_PLAY_QNN_DLL', 'User')
    if ($userQnn -and (Test-Path -LiteralPath $userQnn)) { $env:NPU_PLAY_QNN_DLL = $userQnn }
    elseif (-not $userQnn -and $env:NPU_PLAY_QNN_DLL -and -not (Test-Path -LiteralPath $env:NPU_PLAY_QNN_DLL)) { Remove-Item Env:NPU_PLAY_QNN_DLL -ErrorAction SilentlyContinue }
    $quoted = ($cliArgs | ForEach-Object { if ($_ -match '\s') { '"' + ($_ -replace '"','') + '"' } else { $_ } }) -join ' '
    Write-Log ('> npu-play.exe ' + $quoted)
    $cmd = '/s /c ""{0}" {1} > "{2}" 2>&1"' -f $exe, $quoted, $script:LogFile
    try {
        Start-Process -FilePath 'cmd.exe' -ArgumentList $cmd -WorkingDirectory (Split-Path -Parent $exe) -WindowStyle Hidden | Out-Null
    } catch {
        Write-Log ('启动失败: ' + $_.Exception.Message)
        return $false
    }
    return $true
}

function Read-NewLog {
    if (-not $script:LogFile -or -not (Test-Path -LiteralPath $script:LogFile)) { return }
    try {
        $fs = [IO.File]::Open($script:LogFile, 'Open', 'Read', 'ReadWrite')
        try {
            if ($fs.Length -le $script:LogPos) { return }
            [void]$fs.Seek($script:LogPos, 'Begin')
            $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
            $text = $sr.ReadToEnd()
            $script:LogPos = $fs.Position
            if ($text) { Append-Log $text }
        } finally { $fs.Dispose() }
    } catch { }
}

function Get-LogResult([string]$file) {
    if ($file -and (Test-Path -LiteralPath $file)) {
        $raw = Get-Content -LiteralPath $file -Raw -Encoding UTF8
        $m = [regex]::Match($raw, '\[RESULT\]\s+(\d+)\s*$')
        if ($m.Success) { return [int]$m.Groups[1].Value }
    }
    return -1
}

# ---- 环境检查 / 安装 (npu-play-setup.ps1) ----
function New-SetupLog {
    New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null
    Join-Path $script:DataDir ('setup-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
}
function Get-SetupArgs([string]$log, [bool]$install, [bool]$fast) {
    $a = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script:SetupPs1),'-LogFile',('"{0}"' -f $log))
    if ($install) { $a += '-Install' }
    if ($fast)    { $a += '-Fast' }
    if ($txtExe.Text -and (Test-Path -LiteralPath $txtExe.Text)) { $a += @('-Exe', ('"{0}"' -f $txtExe.Text)) }
    return $a
}
# 同步快速检查, 返回 setup 脚本的退出码 (0=就绪 10=缺组件 13=平台不支持)
function Test-Environment {
    if (-not (Test-Path -LiteralPath $script:SetupPs1)) { Write-Log '未找到 npu-play-setup.ps1, 跳过环境检查。'; return 0 }
    $log = New-SetupLog
    $form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    try {
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList (Get-SetupArgs $log $false $true) -WindowStyle Hidden -PassThru -Wait
    } finally { $form.Cursor = [Windows.Forms.Cursors]::Default }
    $script:LogFile = $log; $script:LogPos = 0; Read-NewLog
    return [int]$p.ExitCode
}
# 异步安装; 结束后执行 $then (可为 $null)
function Start-EnvSetup([scriptblock]$then) {
    if (-not (Test-Path -LiteralPath $script:SetupPs1)) { Write-Log '未找到 npu-play-setup.ps1。'; return }
    $log = New-SetupLog
    $script:LogFile = $log; $script:LogPos = 0
    Write-Log '开始安装/修复环境 (会弹出管理员权限 UAC 提示, Windows Update 可能耗时数分钟)...'
    $script:SetupProc  = Start-Process -FilePath 'powershell.exe' -ArgumentList (Get-SetupArgs $log $true $false) -WindowStyle Hidden -PassThru
    $script:AfterSetup = $then
    Update-State
}
function Invoke-WithEnvCheck([scriptblock]$action) {
    if (-not $chkAutoEnv.Checked) { & $action; return }
    $code = Test-Environment
    switch ($code) {
        0  { & $action }
        13 { Write-Log '提示: 环境检查判定本机不是受支持的平台 (需要 Windows 11 ARM64), 仍按你的操作继续。'; & $action }
        default {
            $r = [Windows.Forms.MessageBox]::Show("环境检查发现缺少运行依赖 (Windows App Runtime 2 / QNN 执行提供程序, 退出码 $code)。`n是否现在自动安装?(需要管理员权限)`n`n是 = 自动安装后继续`n否 = 不安装, 直接继续`n取消 = 放弃本次操作",
                'npu-play 启动器', 'YesNoCancel', 'Question')
            if ($r -eq 'Yes') { Start-EnvSetup $action }
            elseif ($r -eq 'No') { & $action }
        }
    }
}
function Complete-EnvSetup {
    Read-NewLog
    $code = Get-LogResult $script:LogFile
    $then = $script:AfterSetup
    $script:SetupProc = $null; $script:AfterSetup = $null
    switch ($code) {
        0  { Write-Log '== 环境就绪 =='; if ($then) { & $then } }
        12 { Write-Log '== 安装完成, 但需要重启系统后才生效 ==' }
        11 {
            Write-Log '== 依赖组件已就绪, 但 NPU 自检 (doctor) 未通过, 原因见上方「诊断」「运行环境信息」输出; 排查时请把完整日志发给开发者 =='
            Write-Log ('完整日志: ' + $script:LogFile)
            if ($then -and ([Windows.Forms.MessageBox]::Show('NPU 自检未通过, 仍要继续执行刚才的操作吗?','npu-play 启动器','YesNo','Warning') -eq 'Yes')) { & $then }
        }
        default {
            Write-Log "== 环境安装未完成 (退出码 $code), 详情见上方输出 =="
            if ($then -and ([Windows.Forms.MessageBox]::Show('环境未能安装完整, 仍要继续执行刚才的操作吗?','npu-play 启动器','YesNo','Warning') -eq 'Yes')) { & $then }
        }
    }
    Update-State
}

# ---- 检查更新 / 升级 (npu-play-update.ps1) ----
function Start-UpdateProc([string]$kind, [bool]$silent) {
    if ($script:UpProc) { return $false }
    if (-not (Test-Path -LiteralPath $script:UpdatePs1)) { if (-not $silent) { Write-Log '未找到 npu-play-update.ps1。' }; return $false }
    New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $script:UpLog = Join-Path $script:DataDir "update-$stamp.log"
    $script:UpOut = Join-Path $script:DataDir "update-$stamp.json"
    $action = switch ($kind) { 'check' { 'Check' } 'launcher' { 'Launcher' } 'npuplay' { 'NpuPlay' } }
    $a = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script:UpdatePs1),
           '-Action',$action,'-Root',('"{0}"' -f $script:Root),'-LogFile',('"{0}"' -f $script:UpLog),'-OutFile',('"{0}"' -f $script:UpOut))
    if ($txtExe.Text) { $a += @('-Exe', ('"{0}"' -f $txtExe.Text)) }
    if ($kind -eq 'npuplay') { $a += @('-InstallDir', ('"{0}"' -f (Join-Path $script:Root 'npu-play'))) }
    $script:UpKind = $kind; $script:UpSilent = $silent
    if (-not $silent) { $script:LogFile = $script:UpLog; $script:LogPos = 0 }
    $script:UpProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $a -WindowStyle Hidden -PassThru
    Set-UpdateBusyText
    Update-State
    return $true
}
function Set-UpdateBusyText {
    if ($script:UpKind -eq 'check') { $lblVerL.Text = '正在检查更新...'; $lblVerN.Text = '正在检查更新...'; $lblVerL.ForeColor = $T.muted; $lblVerN.ForeColor = $T.muted }
    elseif ($script:UpKind -eq 'launcher') { $lblVerL.Text = '正在下载启动器更新...'; $lblVerL.ForeColor = $T.run }
    elseif ($script:UpKind -eq 'npuplay')  { $lblVerN.Text = '正在下载并安装 npu-play...'; $lblVerN.ForeColor = $T.run }
}
function Format-UpErr($e) {
    $t = [string]$e
    if ($t -match '404|Not Found') { return '更新源不可访问 (仓库为私有或尚无发布, 可安装 gh 并登录)' }
    if ($t -match '401|403|认证|auth') { return '更新源拒绝访问 (需登录 gh)' }
    if ($t -match '(?i)timed out|超时|无法连接|remote name|resolve|network|网络') { return '网络不可达' }
    if ($t.Length -gt 40) { $t = $t.Substring(0, 40) + '...' }
    return $t
}
function Show-UpdateInfo($info, [bool]$silent) {
    $script:UpInfo = $info
    $L = $info.launcher; $N = $info.npuplay
    # 启动器
    $btnUpL.Enabled = $false
    if ($L.error -and -not $L.latest) {
        $lblVerL.Text = ('启动器  v{0}   (检查失败: {1})' -f $L.current, (Format-UpErr $L.error)); $lblVerL.ForeColor = $T.faint
    } elseif ($L.available) {
        $lblVerL.Text = ('启动器  v{0}  →  v{1}  可更新' -f $L.current, $L.latest); $lblVerL.ForeColor = $T.warn; $btnUpL.Enabled = $true
    } else {
        $lblVerL.Text = ('启动器  v{0}  已是最新' -f $L.current); $lblVerL.ForeColor = $T.pass
    }
    # npu-play
    $btnUpN.Enabled = $false
    if ($N.error -and -not $N.latest) {
        $lblVerN.Text = ('npu-play  {0}   (检查失败: {1})' -f $(if ($N.installed) { 'v' + $N.current } else { '未安装' }), (Format-UpErr $N.error)); $lblVerN.ForeColor = $T.faint
        $btnUpN.Text = '安装 npu-play'
    } elseif (-not $N.installed) {
        $lblVerN.Text = ('npu-play  未找到    最新 v{0}' -f $N.latest); $lblVerN.ForeColor = $T.warn
        $btnUpN.Text = '安装 npu-play'; $btnUpN.Enabled = $true
    } elseif ($N.available) {
        $cur = if ($N.current) { 'v' + $N.current } else { '版本未知' }
        $lblVerN.Text = ('npu-play  {0}  →  v{1}  可更新' -f $cur, $N.latest); $lblVerN.ForeColor = $T.warn
        $btnUpN.Text = '升级 npu-play'; $btnUpN.Enabled = $true
    } else {
        $cur = if ($N.current) { 'v' + $N.current } else { '版本未知' }
        $lblVerN.Text = ('npu-play  {0}  已是最新 (上游最新 v{1})' -f $cur, $N.latest); $lblVerN.ForeColor = $T.pass
        $btnUpN.Text = '升级 npu-play'
    }
    $any = ($L.available -or $N.available)
    $lblBadge.Text = if ($any) { '● 有可用更新' } else { '' }
    if (-not $silent) {
        Write-Log ('== 启动器: 当前 v{0}, 最新 {1}{2}' -f $L.current, $(if ($L.latest) { 'v' + $L.latest } else { '未知' }), $(if ($L.available) { ' (可更新)' } else { '' }))
        Write-Log ('== npu-play: 当前 {0}, 最新 {1}{2}' -f $(if ($N.current) { 'v' + $N.current } else { '未知/未安装' }), $(if ($N.latest) { 'v' + $N.latest } else { '未知' }), $(if ($N.available) { ' (可更新)' } else { '' }))
        if ($L.error -and $L.latest -eq '') { Write-Log ('提示: 启动器更新源不可达: ' + $L.error) }
    }
    Update-State
}
function Complete-UpdateProc {
    $kind = $script:UpKind; $silent = $script:UpSilent
    $log = $script:UpLog; $out = $script:UpOut
    if (-not $silent) { Read-NewLog }
    $code = Get-LogResult $log
    $script:UpProc = $null; $script:UpKind = ''
    switch ($kind) {
        'check' {
            if ($out -and (Test-Path -LiteralPath $out)) {
                try { Show-UpdateInfo (Get-Content -LiteralPath $out -Raw -Encoding UTF8 | ConvertFrom-Json) $silent } catch { if (-not $silent) { Write-Log ('解析更新结果失败: ' + $_.Exception.Message) } }
            } else {
                $lblVerL.Text = '启动器  v' + $script:Version + '   (检查更新失败, 网络不可达?)'; $lblVerL.ForeColor = $T.faint
                $lblVerN.Text = 'npu-play  (检查更新失败)'; $lblVerN.ForeColor = $T.faint
                if (-not $silent) { Write-Log '检查更新失败, 详情见上方输出。' }
            }
        }
        'launcher' {
            $st = ''
            if (Test-Path -LiteralPath $log) { $m = [regex]::Match((Get-Content -LiteralPath $log -Raw -Encoding UTF8), '\[STAGED\]\s+(.+)'); if ($m.Success) { $st = $m.Groups[1].Value.Trim() } }
            if ($code -eq 0 -and $st -and (Test-Path -LiteralPath $st)) {
                $r = [Windows.Forms.MessageBox]::Show("新版启动器已下载完成。`n点「是」将关闭本窗口, 完成替换后自动重新打开。", 'npu-play 启动器', 'YesNo', 'Question')
                if ($r -eq 'Yes') {
                    $helper = Join-Path $st 'npu-play-update.ps1'
                    $ap = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $helper),'-Action','Apply',
                            '-Root',('"{0}"' -f $script:Root),'-Staging',('"{0}"' -f $st),'-WaitPid',[string]$PID,'-Relaunch',
                            '-LogFile',('"{0}"' -f (Join-Path $script:DataDir 'apply-update.log')))
                    Start-Process -FilePath 'powershell.exe' -ArgumentList $ap -WindowStyle Hidden | Out-Null
                    $script:ClosingForUpdate = $true
                    $form.Close(); return
                }
            } elseif ($code -eq 2) { Write-Log '启动器已是最新版本。' }
            else { Write-Log '== 启动器升级失败, 详情见上方输出 ==' }
            if ($script:UpInfo) { Show-UpdateInfo $script:UpInfo $true }
        }
        'npuplay' {
            $ins = ''
            if (Test-Path -LiteralPath $log) { $m = [regex]::Match((Get-Content -LiteralPath $log -Raw -Encoding UTF8), '\[INSTALLED\]\s+(.+)'); if ($m.Success) { $ins = $m.Groups[1].Value.Trim() } }
            if ($code -eq 0 -and $ins -and (Test-Path -LiteralPath $ins)) {
                $txtExe.Text = $ins; Save-Settings
                Write-Log "== npu-play 已安装并切换到: $ins =="
                Write-Log '提示: 建议接着点「安装/修复环境」或「环境检测」确认新版可运行。'
                [void](Start-UpdateProc 'check' $true)
            } else { Write-Log '== npu-play 升级/安装失败, 详情见上方输出 =='; if ($script:UpInfo) { Show-UpdateInfo $script:UpInfo $true } }
        }
    }
    Update-State
}

# ---- 性能测试与对比 (npu-play-bench.ps1) ----
function Get-BenchModeKey { @('native','autosr','npuplay')[[math]::Max(0, $cmbBMode.SelectedIndex)] }
function Get-BenchSel {
    $t = $cmbBGame.Text.Trim()
    $m = [regex]::Match($t, '^(?<exe>\S+?\.exe)\s*(\|\s*(?<title>.*))?$')
    if ($m.Success) { return [pscustomobject]@{ Exe = $m.Groups['exe'].Value; Title = $m.Groups['title'].Value.Trim() } }
    return [pscustomobject]@{ Exe = ''; Title = '' }
}
function Refresh-BenchGames {
    $cur = $cmbBGame.Text
    $cmbBGame.Items.Clear()
    Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle } |
        Where-Object { $_.ProcessName -notin @('npu-play-launcher','npu-play','explorer','ApplicationFrameHost','TextInputHost','SystemSettings','powershell','WindowsTerminal','Cursor','Code') } |
        Sort-Object ProcessName -Unique |
        ForEach-Object { [void]$cmbBGame.Items.Add(('{0}.exe  |  {1}' -f $_.ProcessName, $_.MainWindowTitle)) }
    $cmbBGame.Text = $cur
}
function Start-BenchProc([string]$kind, [string[]]$benchArgs) {
    if ($script:BenchProc) { return $false }
    if (-not (Test-Path -LiteralPath $script:BenchPs1)) { Write-Log '未找到 npu-play-bench.ps1。'; return $false }
    New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null
    $script:BenchLog = Join-Path $script:DataDir ('bench-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    $a = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"{0}"' -f $script:BenchPs1)) + $benchArgs + @('-ReportsDir',('"{0}"' -f $script:ReportsDir),'-LogFile',('"{0}"' -f $script:BenchLog))
    $script:LogFile = $script:BenchLog; $script:LogPos = 0
    $script:BenchKind = $kind
    try { $script:BenchProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $a -WindowStyle Hidden -PassThru }
    catch { Write-Log ('启动失败: ' + $_.Exception.Message); $script:BenchKind = ''; return $false }
    if ($kind -eq 'capture') { $script:BenchStart = Get-Date; $script:BenchWarm = [int]$numBWarm.Value; $script:BenchSec = [int]$numBSec.Value } else { $script:BenchStart = $null }
    Update-State
    return $true
}
$script:BenchModeNames = [ordered]@{ native = '原生 (Native)'; autosr = 'Auto SR (系统自带)'; npuplay = 'npu-play (NPU 超分)' }
# 弹窗 (挂在启动器上并置顶, 避免被全屏游戏挡住); NPU_SUITE_AUTOYES 仅供自动化自检使用
function Ask-Box([string]$text, [string]$buttons, [string]$icon, [string]$autoAnswer) {
    if ($env:NPU_SUITE_AUTOYES) { return $autoAnswer }
    $form.TopMost = $true; $form.Activate()
    try { return [string][Windows.Forms.MessageBox]::Show($form, $text, 'npu-play 启动器', $buttons, $icon) }
    finally { $form.TopMost = $false }
}
# ---- 测试环境: 进度 / 倒计时 / 桌面分辨率 / Auto SR / 预检
function Get-BenchProgress([double]$elapsed, [int]$warm, [int]$sec) {
    $tot = [math]::Max(1, $warm + $sec)
    $frac = [math]::Min(0.98, [math]::Max(0.0, $elapsed / $tot))
    if ($elapsed -lt $warm) { $txt = '预热 {0:N0}/{1}s' -f $elapsed, $warm }
    elseif ($elapsed -lt $warm + $sec) { $txt = '采集 {0:N0}/{1}s' -f ($elapsed - $warm), $sec }
    else { $txt = '正在整理数据并生成报告...' }
    return [pscustomobject]@{ Frac = $frac; Text = $txt }
}
function Set-BenchProgressUi([double]$frac, [string]$text) {
    $pnlBFill.Width = [int][math]::Round($pnlBTrack.Width * [math]::Max(0.0, [math]::Min(1.0, $frac)))
    if ($lblBProg.Text -ne $text) { $lblBProg.Text = $text }
}
function Update-BenchProgress {
    if ($script:Counting) { return }
    if ($script:BenchProc -and $script:BenchKind -eq 'capture' -and $script:BenchStart) {
        $p = Get-BenchProgress (((Get-Date) - $script:BenchStart).TotalSeconds) $script:BenchWarm $script:BenchSec
        $pre = ''
        if ($script:Suite -and $script:Suite.Idx -ge 0) { $pre = '步骤 {0}/{1} · {2}: ' -f ($script:Suite.Idx + 1), $script:Suite.Modes.Count, $script:BenchModeNames[$script:Suite.Modes[$script:Suite.Idx]] }
        Set-BenchProgressUi $p.Frac ($pre + $p.Text + ' (估算, 请保持游戏在前台)')
    } elseif ($script:BenchProc -and $script:BenchKind -eq 'compare') { Set-BenchProgressUi 0.98 '正在生成对比报告...' }
    elseif (-not $script:Suite) { Set-BenchProgressUi 0 '空闲' }
}
# 倒计时给用户时间切回游戏; 返回 $false 表示被「停止」取消
function Wait-Countdown([int]$sec, [string]$what) {
    if ($env:NPU_SUITE_AUTOYES -or $sec -le 0) { return $true }
    $script:Counting = $true; $script:CountCancel = $false; Update-State
    $end = (Get-Date).AddSeconds($sec)
    try {
        while ($true) {
            $left = ($end - (Get-Date)).TotalSeconds
            if ($left -le 0 -or $script:CountCancel) { break }
            Set-BenchProgressUi (1.0 - $left / $sec) ('{0}: {1:N0} 秒后开始, 请现在切回游戏 ...' -f $what, [math]::Ceiling($left))
            [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100
        }
    } finally { $script:Counting = $false }
    $cancel = $script:CountCancel; $script:CountCancel = $false
    Update-State
    return (-not $cancel)
}
# 把桌面分辨率设为输出分辨率 (仅本次会话), 记下原值供 Restore-BenchEnv 恢复. 返回 $false = 用户选择放弃
function Enter-BenchDesktop {
    if (-not $chkBDesk.Checked) { return $true }
    $r = Set-DesktopRes $txtBOut.Text.Trim()
    if (-not $r.ok) {
        Write-Log ('! ' + $r.msg)
        return ((Ask-Box ($r.msg + "`n`n仍按当前桌面分辨率继续吗? (几种方式的输出分辨率可能不一致)") 'YesNo' 'Warning' 'Yes') -eq 'Yes')
    }
    Write-Log $r.msg
    if ($r.changed) {
        if (-not $script:DeskOrig) { $script:DeskOrig = $r.orig }
        $end = (Get-Date).AddMilliseconds(1800); while ((Get-Date) -lt $end) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 60 }
    }
    return $true
}
# 按校准结果自动开 / 关 Auto SR; 返回 on | off | manual (manual = 没校准或没成功, 需要用户手动)
function Prepare-AutoSr([string]$mode) {
    if (-not $script:AutoSrProfile) { return 'manual' }
    $want = ($mode -eq 'autosr')
    $sel = Get-BenchSel; $path = Resolve-GamePath $sel.Exe
    if (-not $path -and $script:AutoSrProfile.target -eq 'app') { Write-Log '读不到游戏的程序路径, Auto SR 请手动设置。'; return 'manual' }
    if (-not $script:AutoSrSnap) { $script:AutoSrSnap = Get-GpuPrefRaw $path; $script:AutoSrPath = $path }
    $ok = $false
    try { $ok = Set-AutoSr $script:AutoSrProfile $path $want } catch { Write-Log ('Auto SR 写入失败: ' + $_.Exception.Message) }
    if ($ok) {
        Write-Log ('Auto SR 已由启动器设为「{0}」 (注册表已读回确认; 部分游戏需要重启后才会应用)。' -f $(if ($want) { '开' } else { '关' }))
        return $(if ($want) { 'on' } else { 'off' })
    }
    Write-Log 'Auto SR 自动设置没有生效, 请手动设置。'
    return 'manual'
}
# 倒计时结束 (游戏已回到前台) 后复查桌面分辨率: 独占全屏的游戏会自己改显示模式, 这时不强改 (会让游戏最小化 / 黑屏), 只提醒
function Test-DesktopAfterCountdown {
    if (-not $chkBDesk.Checked) { return }
    $o = ConvertFrom-ResText $txtBOut.Text; $dm = Get-DesktopMode
    if (-not $o -or -not $dm -or ($dm.W -eq $o.W -and $dm.H -eq $o.H)) { return }
    if ((Get-DesktopModeList) -notcontains $o.Text) { return }
    Write-Log ('! 游戏回到前台后桌面分辨率变成了 {0} (应为 {1}): 游戏很可能是「独占全屏」, 自己改了显示模式。本次数据的分辨率条件不成立 (报告会标注), 建议先把游戏改成「窗口化 / 无边框全屏」再测。' -f $dm.Text, $o.Text)
}
function Restore-BenchEnv {
    if ($script:DeskOrig) {
        $ok = Restore-DesktopRes $script:DeskOrig
        Write-Log $(if ($ok) { '桌面分辨率已恢复。' } else { '! 桌面分辨率没能自动恢复, 请在 设置 > 系统 > 屏幕 里手动改回。' })
        $script:DeskOrig = $null
    }
    if ($script:AutoSrSnap) {
        Restore-GpuPrefRaw $script:AutoSrSnap $script:AutoSrPath
        Write-Log 'Auto SR 开关已恢复到测试前的状态。'
        $script:AutoSrSnap = $null
    }
    $script:NoCompareForBench = $false
}
function Fail-Capture([bool]$suite) { if (-not $suite) { Restore-BenchEnv }; return $false }
# 采集前检查: Errors 必须修正, Warns 只提醒, CompareOn = npu-play 的「启动即分屏对比」开着
function Get-BenchPrecheck([string]$mode, [bool]$suite) {
    $err = @(); $warn = @()
    $sel = Get-BenchSel
    if (-not $sel.Exe) { $err += '请先启动游戏, 点「刷新」, 然后在「游戏进程」里选择它。' }
    elseif (-not (Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($sel.Exe)) -ErrorAction SilentlyContinue)) { $err += ('没有找到正在运行的 {0}, 请先启动游戏并进入测试场景。' -f $sel.Exe) }
    $o = ConvertFrom-ResText $txtBOut.Text; $rr = ConvertFrom-ResText $txtBRender.Text
    if (-not $o) { $err += '输出分辨率格式不对 (应为 1920x1080)。' }
    if ($mode -ne 'native' -or $suite) {
        if (-not $rr) { $err += '渲染分辨率格式不对 (应为 1280x720)。' }
        elseif ($o -and $rr.W -ge $o.W -and $rr.H -ge $o.H) { $warn += '渲染分辨率不小于输出分辨率, 超分没有意义 (Auto SR / npu-play 要用更低的渲染分辨率)。' }
        elseif ($o -and [math]::Abs($rr.W / $rr.H - $o.W / $o.H) -gt 0.02) { $warn += '渲染分辨率和输出分辨率的宽高比不同, 画面会被拉伸或留黑边。' }
    }
    if ($o) {
        $dm = Get-DesktopMode
        if ($dm -and ($dm.W -ne $o.W -or $dm.H -ne $o.H)) {
            if (-not $chkBDesk.Checked) { $warn += ('当前桌面分辨率 {0} 与输出分辨率 {1} 不一致, 几种方式的对比可能不公平 (可勾选「自动设置桌面分辨率」)。' -f $dm.Text, $o.Text) }
            elseif ((Get-DesktopModeList) -notcontains $o.Text) { $warn += ('显示器不支持 {0}, 无法自动设置桌面分辨率, 将按当前的 {1} 测试。' -f $o.Text, $dm.Text) }
        }
    }
    return @{ Errors = $err; Warns = $warn; CompareOn = [bool]($chkCompare.Checked -and ($mode -eq 'npuplay' -or $suite)) }
}
# 上次未完成的一键测试: 返回 @{ Dirs; Done; Left } 或 $null
function Get-ResumeInfo($ls, [string]$exe) {
    if (-not $ls -or [string]$ls.game -ne $exe) { return $null }
    $dirs = @($ls.reports | Where-Object { $_ }); $done = @($ls.done | Where-Object { $_ })
    if ($dirs.Count -eq 0 -or $dirs.Count -ne $done.Count) { return $null }
    $okd = @(); $okm = @()
    for ($i = 0; $i -lt $dirs.Count; $i++) { if (Test-Path -LiteralPath ([IO.Path]::Combine([string]$dirs[$i], 'report.json'))) { $okd += $dirs[$i]; $okm += $done[$i] } }
    if ($okd.Count -eq 0) { return $null }
    $left = @('native', 'autosr', 'npuplay' | Where-Object { $okm -notcontains $_ })
    if ($left.Count -eq 0) { return $null }
    return @{ Dirs = $okd; Done = $okm; Left = $left }
}
function Update-AutoSrLabel {
    if ($script:AutoSrProfile) {
        $lblBAuto.Text = 'Auto SR 开关: 已校准, 测试时自动开 / 关, 结束后恢复原状态'; $lblBAuto.ForeColor = $T.pass; $btnBCal.Text = '重新校准 Auto SR'
    } else {
        $lblBAuto.Text = 'Auto SR 开关: 未校准, 需手动开关。点「校准 Auto SR」让启动器学会后可自动切换'; $lblBAuto.ForeColor = $T.muted; $btnBCal.Text = '校准 Auto SR'
    }
}
# 校准: 让用户在 Windows 设置里把该游戏的 Auto SR 各切一次, 对比注册表差异, 学到开关的写法
function Invoke-AutoSrCalibration {
    if ($script:BenchProc -or $script:Suite) { return }
    $sel = Get-BenchSel
    $path = $(if ($sel.Exe) { Resolve-GamePath $sel.Exe } else { '' })
    if (-not $path) { [void][Windows.Forms.MessageBox]::Show("请先启动游戏, 点「刷新」并在「游戏进程」里选中它, 再校准 (需要读取它的程序路径)。", 'npu-play 启动器', 'OK', 'Information'); return }
    $m1 = "校准只需做一次, 让启动器学会 Windows 把「自动超分辨率」存在哪里。`n`n第 1 步: 点「确定」后会打开 设置 > 系统 > 屏幕 > 图形。找到这个游戏 (没有就点「添加桌面应用」选下面的文件), 把它的「自动超分辨率」设为【关闭】, 然后回到这里点「确定」。`n`n$path"
    if ([Windows.Forms.MessageBox]::Show($m1, 'npu-play 启动器 - 校准 Auto SR (1/2)', 'OKCancel', 'Information') -ne 'OK') { return }
    try { Start-Process 'ms-settings:display-advancedgraphics' } catch { }
    if ([Windows.Forms.MessageBox]::Show("请在设置里把该游戏的「自动超分辨率」设为【关闭】。`n设好后点「确定」。", 'npu-play 启动器 - 校准 Auto SR (1/2)', 'OKCancel', 'Information') -ne 'OK') { return }
    $off = Get-GpuPrefRaw $path
    if ([Windows.Forms.MessageBox]::Show("第 2 步: 现在把同一个游戏的「自动超分辨率」设为【开启】。`n设好后点「确定」。", 'npu-play 启动器 - 校准 Auto SR (2/2)', 'OKCancel', 'Information') -ne 'OK') { return }
    $on = Get-GpuPrefRaw $path
    $prof = New-AutoSrProfile $off $on
    if (-not $prof) {
        Write-Log 'Auto SR 校准失败: 开 / 关前后注册表没有变化。'
        [void][Windows.Forms.MessageBox]::Show("没有检测到变化: 要么开关没切换, 要么这个 Windows 版本不把它存在 UserGpuPreferences 里。`n测试时仍需要你手动开 / 关 Auto SR。", 'npu-play 启动器', 'OK', 'Warning')
        return
    }
    $script:AutoSrProfile = $prof
    Save-Settings; Update-AutoSrLabel
    $desc = (($prof.on.Keys | ForEach-Object { '{0}={1}' -f $_, $(if ($null -eq $prof.on[$_]) { '(删除)' } else { $prof.on[$_] }) }) -join ', ')
    Write-Log ('Auto SR 校准完成: 目标={0}; 开启时设置 {1}' -f $(if ($prof.target -eq 'app') { '该游戏' } else { '全局' }), $desc)
    [void][Windows.Forms.MessageBox]::Show(("校准完成。以后一键测试 / 单项采集会自动开关 Auto SR, 结束后恢复原状态。`n`n注意: 部分游戏要重启后才会应用新的开关状态。"), 'npu-play 启动器', 'OK', 'Information')
}
function Invoke-PackDiag([string]$outDir) {
    $extra = 'autoSrProfile: ' + $(if ($script:AutoSrProfile) { ($script:AutoSrProfile | ConvertTo-Json -Depth 5 -Compress) } else { '(none)' })
    return (New-DiagBundle $script:DataDir $outDir $script:Version $extra)
}

# 测试结束的提示: 响一声 + 弹窗置顶到游戏前面 (报告在浏览器里打开, 全屏游戏会把它挡住, 否则不知道有没有完成)
# 一键测试采完后检查各报告的测试条件: 桌面分辨率与声明不一致 / npu-play 没采到输出画面
function Get-SuiteQualityWarnings($dirs) {
    $w = @()
    foreach ($d in @($dirs)) {
        try {
            $r = Get-Content -LiteralPath (Join-Path $d 'report.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $dr = [string]$r.desktopRes; $o = [string]$r.outputRes
            if ($dr -and $o -and $dr -ne $o) { $w += ('{0}: 采集时桌面分辨率是 {1}, 不是 {2}' -f $r.label, $dr, $o) }
            if ($r.primaryFallback -eq $true) { $w += ('{0}: 没采到 npu-play 的输出画面, 数据是游戏进程的帧' -f $r.label) }
        } catch { }
    }
    return $w
}
function Show-BenchDone([string]$text, [string]$icon = 'Information') {
    try { [Media.SystemSounds]::Asterisk.Play() } catch { }
    [void](Ask-Box $text 'OK' $icon 'OK')
}
function Complete-Bench {
    Read-NewLog
    $code = Get-LogResult $script:BenchLog
    $kind = $script:BenchKind
    $rep = ''
    if (Test-Path -LiteralPath $script:BenchLog) {
        $m = [regex]::Match((Get-Content -LiteralPath $script:BenchLog -Raw -Encoding UTF8), '\[REPORT\]\s+(.+)')
        if ($m.Success) { $rep = $m.Groups[1].Value.Trim() }
    }
    $script:BenchProc = $null; $script:BenchKind = ''; $script:BenchStart = $null
    if ($script:ShotBefore) { Remove-Item -LiteralPath $script:ShotBefore -Force -ErrorAction SilentlyContinue; $script:ShotBefore = '' }
    $ok = ($code -eq 0 -and $rep -and (Test-Path -LiteralPath $rep))
    $S = $script:Suite
    if (-not $S -and $kind -eq 'capture') { Restore-BenchEnv }
    if ($S -and $kind -eq 'capture') {
        $mode = $S.Modes[$S.Idx]
        if ($S.Aborted) { Write-Log '== 一键测试已终止 =='; End-BenchSuite; return }
        if ($ok) {
            $S.Reports = @($S.Reports) + (Split-Path -Parent $rep)
            $S.Done = @($S.Done) + $mode
            $script:LastSuite = @{ game = $S.Game; done = @($S.Done); reports = @($S.Reports) }; Save-Settings
            Write-Log ('== [{0}] 采集完成 ({1}/{2}) ==' -f $script:BenchModeNames[$mode], ($S.Idx + 1), $S.Modes.Count)
            Advance-BenchSuite; return
        }
        Write-Log ('== [{0}] 采集未完成 (退出码 {1}), 原因见上方输出; 完整日志: {2} ==' -f $script:BenchModeNames[$mode], $code, $script:BenchLog)
        $r = Ask-Box ("「{0}」采集失败, 原因见窗口下方日志。`n`n是 = 重试这一步`n否 = 跳过这种方式, 继续下一步`n取消 = 终止整个一键测试" -f $script:BenchModeNames[$mode]) 'YesNoCancel' 'Warning' 'No'
        if ($r -eq 'Cancel') { Write-Log '== 一键测试已终止 =='; End-BenchSuite; return }
        if ($r -eq 'Yes') { $S.Idx-- }
        Advance-BenchSuite; return
    }
    $what = if ($kind -eq 'compare') { '对比' } else { '采集' }
    if ($ok) {
        if ($env:NPU_SUITE_AUTOYES) { Write-Log ('== {0}完成: {1} ==' -f $what, $rep) }
        else {
            Write-Log ('== {0}完成, 已在浏览器中打开: {1} ==' -f $what, $rep)
            try { Start-Process -FilePath $rep } catch { Write-Log ('无法自动打开报告: ' + $_.Exception.Message) }
        }
    } else {
        Write-Log "== 性能${what}未完成 (退出码 $code), 原因见上方输出 =="
        Write-Log ('完整日志: ' + $script:BenchLog)
    }
    $nSuite = $(if ($S) { @($S.Reports).Count } else { 0 })
    if ($S -and $kind -eq 'compare') {
        $qw = @(Get-SuiteQualityWarnings @($S.Reports))
        End-BenchSuite
        if ($ok -and $qw.Count -gt 0) { Show-BenchDone ("一键测试已完成, 但测试条件有问题, 结果不可靠:`n`n - " + ($qw -join "`n - ") + "`n`n多半是游戏用了「独占全屏」: 它会自己改显示器分辨率, Auto SR 无法放大, npu-play 的叠加画面也出不来。请把游戏改成「窗口化 / 无边框全屏」后重测。`n桌面分辨率和 Auto SR 开关已恢复。`n`n报告: " + $rep) 'Warning' }
        elseif ($ok) { Show-BenchDone ("一键测试全部完成。`n`n已采集 {0} 种方式并生成对比报告 (已在浏览器中打开, 若看不到请切换窗口)。`n桌面分辨率和 Auto SR 开关已恢复, 可以关闭游戏了。`n`n报告: {1}" -f $nSuite, $rep) }
        else { Show-BenchDone "各方式已采集完成, 但对比报告生成失败, 原因见窗口下方日志。`n各份报告仍可在「报告对比」页勾选后重新对比。" 'Warning' }
    } else {
        if ($kind -eq 'capture') { Refresh-Reports $true }
        Update-State
        if (-not $S -and $kind -eq 'capture') {
            if ($ok) { Show-BenchDone ("采集完成, 报告已在浏览器中打开 (若看不到请切换窗口)。`n桌面分辨率和 Auto SR 开关已恢复。`n`n{0}" -f $rep) }
            else { Show-BenchDone '采集没有完成, 原因见窗口下方日志。' 'Warning' }
        }
    }
}

# ---- 一键测试三种方式: 原生 -> Auto SR -> npu-play, 采完自动生成对比报告
function Stop-SuiteNpu {
    if ($script:Suite -and $script:Suite.StartedNpu) {
        foreach ($p in (Get-Running)) { try { Stop-Process -Id $p.Id -Force } catch { } }
        $script:Suite.StartedNpu = $false
        Write-Log '已停止测试期间启动的 npu-play。'
    }
}
function End-BenchSuite {
    Stop-SuiteNpu
    Restore-BenchEnv
    $script:Suite = $null
    Refresh-Reports $true
    Update-State
}
function Start-BenchSuite {
    if ($script:BenchProc -or $script:Suite) { return }
    $sel = Get-BenchSel
    if (-not $sel.Exe -or -not $sel.Title) {
        [void](Ask-Box "请先启动游戏, 点「刷新」, 然后在「游戏进程」下拉列表里选择它 (需要带窗口标题的那一项, npu-play 要靠标题找到游戏窗口)。" 'OK' 'Information' 'OK'); return
    }
    if (-not (Test-Exe)) { return }
    $pc = Get-BenchPrecheck 'native' $true
    if ($pc.Errors.Count -gt 0) { [void](Ask-Box ("开始前请先处理:`n`n - " + ($pc.Errors -join "`n - ")) 'OK' 'Warning' 'OK'); return }
    # 续测: 上次一键测试中途停了, 已经采好的方式不用重测
    $modes = @('native', 'autosr', 'npuplay'); $done = @(); $reps = @()
    $ri = Get-ResumeInfo $script:LastSuite $sel.Exe
    if ($ri) {
        $names = ($ri.Done | ForEach-Object { $script:BenchModeNames[$_] }) -join '、'
        $left = ($ri.Left | ForEach-Object { $script:BenchModeNames[$_] }) -join '、'
        $r0 = Ask-Box ("上次对 {0} 的一键测试没有做完, 已经采好: {1}。`n`n是 = 只测剩下的 ({2}), 然后和已有报告一起对比`n否 = 全部重新测`n取消 = 返回" -f $sel.Exe, $names, $left) 'YesNoCancel' 'Question' 'No'
        if ($r0 -eq 'Cancel') { return }
        if ($r0 -eq 'Yes') { $modes = @($ri.Left); $done = @($ri.Done); $reps = @($ri.Dirs) }
    }
    if ($pc.CompareOn) {
        $rc = Ask-Box "npu-play 的「启动即分屏对比」已勾选。它会让 npu-play 额外画对比画面, 带来额外开销, 测出的性能会偏低。`n`n是 = 本次测试临时关闭它 (不改动你的设置)`n否 = 保持开启, 照常测试`n取消 = 返回" 'YesNoCancel' 'Warning' 'Yes'
        if ($rc -eq 'Cancel') { return }
        if ($rc -eq 'Yes') { $script:NoCompareForBench = $true }
    }
    $warm = [int]$numBWarm.Value; $sec = [int]$numBSec.Value; $cnt = [int]$numBCount.Value
    $mins = [math]::Ceiling($modes.Count * ($warm + $sec + $cnt + 25) / 60.0)
    $o = $txtBOut.Text.Trim(); $rr = $txtBRender.Text.Trim()
    $lines = @()
    foreach ($m in $modes) {
        switch ($m) {
            'native'  { $lines += "  原生:    游戏分辨率 = $o, Auto SR 关闭" }
            'autosr'  { $lines += "  Auto SR:  游戏分辨率 = $rr, Auto SR 开启" }
            'npuplay' { $lines += "  npu-play: 游戏分辨率 = $rr, Auto SR 关闭, 由启动器自动启动 npu-play 缩放" }
        }
    }
    $auto = @()
    if ($chkBDesk.Checked) { $auto += "桌面分辨率: 自动设为 $o (仅本次, 结束后恢复)" } else { $auto += '桌面分辨率: 不自动调整' }
    $auto += $(if ($script:AutoSrProfile) { 'Auto SR 开关: 每步自动开 / 关 (结束后恢复原状态)' } else { 'Auto SR 开关: 未校准, 需要你手动开 / 关 (可先点「校准 Auto SR」)' })
    $auto += '游戏自己的分辨率: 需要你在游戏里手动改'
    $intro = ("将对 {0} 依次测试 {1} 种方式, 全部完成后自动生成对比报告:`n`n{2}`n`n启动器会自动处理:`n  - {3}`n`n每种方式倒计时 {4}s + 预热 {5}s + 采集 {6}s, 全程约 {7} 分钟。每一步开始前会先让你确认 / 调整游戏设置。`n测试期间请保持游戏在同一场景、不要操作其他窗口; 若 npu-play 正在运行, 会被自动停止。" -f $sel.Exe, $modes.Count, ($lines -join "`n"), ($auto -join "`n  - "), $cnt, $warm, $sec, $mins)
    if ($pc.Warns.Count -gt 0) { $intro += "`n`n注意:`n - " + ($pc.Warns -join "`n - ") }
    $intro += "`n`n开始吗?"
    if ((Ask-Box $intro 'YesNo' 'Question' 'Yes') -ne 'Yes') { Restore-BenchEnv; return }
    Save-Settings
    $script:Suite = @{ Modes = $modes; Idx = -1; Reports = $reps; Done = $done; Game = $sel.Exe; Aborted = $false; Phase = 'capture'; StartedNpu = $false }
    Write-Log ('> 一键测试 {0} 种方式: {1}' -f $modes.Count, $sel.Exe)
    if (-not (Enter-BenchDesktop)) { Write-Log '== 一键测试已取消 =='; End-BenchSuite; return }
    Advance-BenchSuite
}
function Advance-BenchSuite {
    $S = $script:Suite
    while ($true) {
        $S.Idx++
        if ($S.Idx -ge $S.Modes.Count) { break }
        $r = Start-SuiteStep $S.Modes[$S.Idx] ($S.Idx + 1)
        if ($r -eq 'started') { Update-State; return }
        if ($r -eq 'abort') { Write-Log '== 一键测试已终止 =='; End-BenchSuite; return }
    }
    Finish-BenchSuite
}
# 每种方式开始前的提示文字 (一键测试的每一步 / 单项采集共用)
function Get-ModeStepText([string]$mode, [string]$head, [string]$choices) {
    $sel = Get-BenchSel
    $o = $txtBOut.Text.Trim(); $rr = $txtBRender.Text.Trim()
    $warm = [int]$numBWarm.Value; $sec = [int]$numBSec.Value; $cnt = [int]$numBCount.Value
    $hasAuto = [bool]$script:AutoSrProfile
    switch ($mode) {
        'native'  { $body = "1. 游戏里把分辨率设为 $o (直接以输出分辨率渲染)`n2. " + $(if ($hasAuto) { 'Auto SR: 点「是」后由启动器自动关闭' } else { '确认 Windows「自动超分辨率」对该游戏是关闭的' }) + "`n3. 让游戏停在要测试的场景" }
        'autosr'  { $body = "1. 游戏里把分辨率降为 $rr`n2. " + $(if ($hasAuto) { 'Auto SR: 点「是」后由启动器自动开启 (部分游戏需重启后才应用)' } else { '打开 设置 > 系统 > 屏幕 > 图形, 为该游戏开启「自动超分辨率」 (未校准, 启动器无法替你开关或确认)' }) + "`n3. 让游戏回到同一个测试场景" }
        'npuplay' { $body = "1. 游戏分辨率保持 $rr`n2. " + $(if ($hasAuto) { 'Auto SR: 点「是」后由启动器自动关闭, 避免和 npu-play 叠加' } else { '把该游戏的「自动超分辨率」关掉, 否则会和 npu-play 叠加' }) + "`n3. 启动器会自动用 npu-play 缩放窗口「$($sel.Title)」, 采集结束后自动停止它" }
    }
    $shot = $(if ($chkBShot.Checked) { "`n`n采集时会自动截取游戏画面放进报告" + $(if ($mode -eq 'npuplay') { ' (含 npu-play 启动前的「超分前」画面)' } elseif ($mode -eq 'autosr' -and $hasAuto) { ' (含 Auto SR 暂时关闭时的「超分前」画面, 采集前会短暂开关一次)' } else { '' }) + ', 请不要让其他窗口挡住游戏。' } else { '' })
    $tail = "`n`n点「是」后有 ${cnt} 秒倒计时, 请在倒计时内切回游戏; 随后先预热 ${warm}s, 再采集 ${sec}s。`n" + $choices
    return ($head + $body + $shot + $tail)
}
# 截一张屏幕画面 (游戏必须在前台); 返回文件路径, 失败返回 ''
function Take-BenchShot([string]$tag, [string]$exe) {
    if (-not (Get-Command Save-ScreenShot -ErrorAction SilentlyContinue)) { Write-Log '截图功能不可用 (npu-play-shot.ps1 缺失或被安全软件拦截), 报告里不含画面截图。'; return '' }
    $p = Join-Path (Join-Path $script:DataDir 'shots') ('{0}-{1}.png' -f $tag, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $r = Save-ScreenShot $p @([IO.Path]::GetFileNameWithoutExtension($exe))
    if ($r.ok) { Write-Log ('已截取「超分前」画面 ({0}x{1})。' -f $r.w, $r.h); return $p }
    Write-Log ('超分前截图跳过: ' + $r.msg); return ''
}
# 返回 started | skipped | abort
function Start-SuiteStep([string]$mode, [int]$no) {
    $total = $script:Suite.Modes.Count
    $text = Get-ModeStepText $mode ("步骤 $no/$total · $($script:BenchModeNames[$mode])`n`n") "`n是 = 开始    否 = 跳过这种方式    取消 = 终止整个测试"
    # 弹窗之前先把桌面设成输出分辨率, 你去调游戏设置时桌面已经是目标分辨率了
    if (-not (Enter-BenchDesktop)) { return 'abort' }
    $r = Ask-Box $text 'YesNoCancel' 'Information' 'Yes'
    if ($r -eq 'Cancel') { return 'abort' }
    if ($r -ne 'Yes') { Write-Log ('已跳过: ' + $script:BenchModeNames[$mode]); return 'skipped' }
    # 弹窗期间游戏可能又改了显示模式: 不一致且显示器支持时再设一遍
    $o2 = ConvertFrom-ResText $txtBOut.Text; $dm2 = Get-DesktopMode
    if ($chkBDesk.Checked -and $o2 -and $dm2 -and ($dm2.W -ne $o2.W -or $dm2.H -ne $o2.H) -and ((Get-DesktopModeList) -contains $o2.Text)) { if (-not (Enter-BenchDesktop)) { return 'abort' } }
    $script:CurAutoSr = Prepare-AutoSr $mode
    $script:BenchCancelled = $false
    $started = Begin-BenchCapture $mode $true
    if ($started -eq $true) { return 'started' }
    if ($script:BenchCancelled -or $script:Suite.Aborted) { return 'abort' }
    $r2 = Ask-Box ("「{0}」没能开始采集, 原因见窗口下方日志。`n`n是 = 跳过这种方式, 继续    否 / 取消 = 终止整个测试" -f $script:BenchModeNames[$mode]) 'YesNo' 'Warning' 'Yes'
    if ($r2 -eq 'Yes') { return 'skipped' }
    return 'abort'
}
function Finish-BenchSuite {
    $S = $script:Suite
    $script:LastSuite = $null; Save-Settings
    Stop-SuiteNpu
    $n = @($S.Reports).Count
    if ($n -ge 2) {
        $S.Phase = 'compare'
        Write-Log ('== 采集完毕 ({0} 份报告), 正在生成对比报告 ==' -f $n)
        if (Start-BenchProc 'compare' @('-Action', 'Compare', '-Reports', ('"{0}"' -f (@($S.Reports) -join ',')))) { return }
    } elseif ($n -eq 1) {
        Write-Log '== 只有 1 份报告, 无法对比, 已打开该报告 =='
        $f = Join-Path $S.Reports[0] 'report.html'
        if ((Test-Path -LiteralPath $f) -and -not $env:NPU_SUITE_AUTOYES) { try { Start-Process -FilePath $f } catch { } }
        End-BenchSuite
        Show-BenchDone '一键测试结束: 只采集到 1 份报告, 无法对比 (已在浏览器中打开该报告)。其余方式被跳过或失败, 原因见窗口下方日志。' 'Warning'
        return
    } else {
        Write-Log '== 没有采集到任何报告 =='
        End-BenchSuite
        Show-BenchDone '一键测试结束: 没有采集到任何报告, 原因见窗口下方日志。' 'Warning'
        return
    }
    End-BenchSuite
}
# 开始一次采集; $suite=$true 时不再逐项确认 (由一键测试的步骤对话框代替). 返回 $true 表示采集进程已启动
function Begin-BenchCapture([string]$mode, [bool]$suite) {
    if ($script:BenchProc) { return $false }
    $script:BenchCancelled = $false
    $sel = Get-BenchSel
    if (-not $sel.Exe) {
        [void][Windows.Forms.MessageBox]::Show("请先启动游戏, 点「刷新」, 然后在「游戏进程」里选择它 (也可直接输入 xxx.exe)。", 'npu-play 启动器', 'OK', 'Information'); return $false
    }
    if (-not $suite) {
        $pc = Get-BenchPrecheck $mode $false
        if ($pc.Errors.Count -gt 0) { [void][Windows.Forms.MessageBox]::Show(("请先处理:`n`n - " + ($pc.Errors -join "`n - ")), 'npu-play 启动器', 'OK', 'Warning'); return $false }
        if ($pc.Warns.Count -gt 0) {
            if ([Windows.Forms.MessageBox]::Show(("注意:`n`n - " + ($pc.Warns -join "`n - ") + "`n`n仍要继续采集吗?"), 'npu-play 启动器', 'YesNo', 'Warning') -ne 'Yes') { return $false }
        }
        if ($pc.CompareOn) {
            $rc = [Windows.Forms.MessageBox]::Show("npu-play 的「启动即分屏对比」已勾选, 会带来额外开销、让性能偏低。`n`n是 = 本次采集临时关闭它 (不改动你的设置)`n否 = 保持开启`n取消 = 返回", 'npu-play 启动器', 'YesNoCancel', 'Warning')
            if ($rc -eq 'Cancel') { return $false }
            if ($rc -eq 'Yes') { $script:NoCompareForBench = $true }
        }
    }
    if (-not $suite) {
        # 和一键测试一样: 先把桌面设好, 再给出这一种方式的操作提示
        if (-not (Enter-BenchDesktop)) { return (Fail-Capture $suite) }
        $txt = Get-ModeStepText $mode ("单项采集 · $($script:BenchModeNames[$mode])`n`n") "是 = 开始    否 = 取消"
        if ((Ask-Box $txt 'YesNo' 'Information' 'Yes') -ne 'Yes') { Write-Log '已取消采集。'; return (Fail-Capture $suite) }
    }
    $running = @(Get-Running)
    if ($mode -ne 'npuplay' -and $running.Count -gt 0) {
        if (-not $suite) {
            if ([Windows.Forms.MessageBox]::Show("npu-play 正在运行, 会污染「原生 / Auto SR」的结果。`n是否先停止 npu-play 再采集?", 'npu-play 启动器', 'YesNo', 'Question') -ne 'Yes') { return (Fail-Capture $suite) }
        } else { Write-Log '停止正在运行的 npu-play, 避免污染结果 ...' }
        foreach ($p in $running) { try { Stop-Process -Id $p.Id -Force } catch { } }
        Start-Sleep -Milliseconds 800
    }
    if (-not $suite) { $script:CurAutoSr = Prepare-AutoSr $mode }
    if (-not (Wait-Countdown ([int]$numBCount.Value) '采集')) {
        $script:BenchCancelled = $true; Write-Log '已取消采集。'; return (Fail-Capture $suite)
    }
    Test-DesktopAfterCountdown
    # Auto SR 的「超分前」画面: 已校准时, 先短暂关闭 Auto SR 截一张, 再开回来 (游戏不一定实时响应开关, 报告会检测前后两张是否几乎一样)
    $script:ShotBefore = ''
    if ($chkBShot.Checked -and $mode -eq 'autosr' -and $script:CurAutoSr -eq 'on' -and $script:AutoSrProfile) {
        $gp = Resolve-GamePath $sel.Exe
        if ((Set-AutoSr $script:AutoSrProfile $gp $false)) {
            $until = (Get-Date).AddMilliseconds(2500); while ((Get-Date) -lt $until) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
            $script:ShotBefore = Take-BenchShot 'before' $sel.Exe
            [void](Set-AutoSr $script:AutoSrProfile $gp $true)
            $until = (Get-Date).AddMilliseconds(2500); while ((Get-Date) -lt $until) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
        }
    }
    if ($mode -eq 'npuplay' -and $running.Count -eq 0) {
        if (-not (Test-Exe)) { return (Fail-Capture $suite) }
        if (-not $sel.Title) { [void][Windows.Forms.MessageBox]::Show("npu-play 没有运行, 且没有窗口标题可用于启动缩放。`n请先在「游戏进程」里从列表中选择该游戏 (带窗口标题), 或手动用「缩放上方选中窗口」启动 npu-play。", 'npu-play 启动器', 'OK', 'Information'); return (Fail-Capture $suite) }
        # 超分前画面: npu-play 启动之前, 游戏以渲染分辨率直接显示的样子
        if ($chkBShot.Checked) { $script:ShotBefore = Take-BenchShot 'before' $sel.Exe }
        Save-Settings
        if (-not (Start-Job-Exe (@('scale', '--window', $sel.Title) + (Get-CommonArgs)))) { return (Fail-Capture $suite) }
        if ($suite) { $script:Suite.StartedNpu = $true }
        $until = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $until -and (Get-Running).Count -eq 0) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 200 }
        if ((Get-Running).Count -eq 0) { Read-NewLog; Write-Log 'npu-play 没有成功启动, 取消采集。'; return (Fail-Capture $suite) }
        Write-Log '等待 npu-play 开始输出画面 (3 秒) ...'
        $until = (Get-Date).AddSeconds(3); while ((Get-Date) -lt $until) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
    }
    Save-Settings
    $clean = { param($t) ([string]$t) -replace '"', '' }
    # 原生方式直接以输出分辨率渲染, 渲染分辨率 = 输出分辨率
    $renderRes = if ($mode -eq 'native') { $txtBOut.Text.Trim() } else { $txtBRender.Text.Trim() }
    $a = @('-Action','Capture','-Mode',$mode,'-Game',('"{0}"' -f (& $clean $sel.Exe)),'-GameTitle',('"{0}"' -f (& $clean $sel.Title)),
           '-Seconds',[string][int]$numBSec.Value,'-Warmup',[string][int]$numBWarm.Value,
           '-RenderRes',('"{0}"' -f (& $clean $renderRes)),'-OutputRes',('"{0}"' -f (& $clean $txtBOut.Text.Trim())),
           '-AutoSrState',$script:CurAutoSr)
    if ($mode -eq 'npuplay') { $a += @('-NpuPlayArgs', ('"{0}"' -f (& $clean ((Get-CommonArgs) -join ' ')))) }
    if (-not $chkBShot.Checked) { $a += '-NoShot' }
    elseif ($script:ShotBefore -and (Test-Path -LiteralPath $script:ShotBefore)) { $a += @('-ShotBefore', ('"{0}"' -f $script:ShotBefore)) }
    Write-Log ('> 采集 [{0}] {1}  预热 {2}s + 采集 {3}s' -f $script:BenchModeNames[$mode], $sel.Exe, [int]$numBWarm.Value, [int]$numBSec.Value)
    $started = [bool](Start-BenchProc 'capture' $a)
    if (-not $started) { return (Fail-Capture $suite) }
    return $true
}
function Get-ReportList {
    $out = @()
    if (-not (Test-Path -LiteralPath $script:ReportsDir)) { return $out }
    foreach ($d in (Get-ChildItem -LiteralPath $script:ReportsDir -Directory -ErrorAction SilentlyContinue)) {
        $f = Join-Path $d.FullName 'report.json'
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $r = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
            $out += [pscustomobject]@{ Dir = $d.FullName; Created = [string]$r.created; Label = [string]$r.label; Mode = [string]$r.mode
                                       ModeLabel = $(if ($r.modeLabel) { [string]$r.modeLabel } else { [string]$r.mode }); Game = [string]$r.game.process
                                       RenderRes = [string]$r.renderRes; OutRes = [string]$r.outputRes
                                       Fps = [double]$r.primary.displayedFps; Low1 = [double]$r.primary.low1 }
        } catch { }
    }
    return @($out | Sort-Object Created -Descending)
}

# ---- 「报告对比」页
$script:CmpCols = @(@('时间', 130), @('方式', 150), @('游戏', 150), @('渲染 → 输出', 140), @('显示 FPS', 80), @('1% Low', 70))
$script:ModeOrder = @{ native = 0; autosr = 1; npuplay = 2 }
function Fit-CmpCard {
    if ($pageCmp -and $cardCmp) { $cardCmp.Height = [math]::Max((S 300), $pageCmp.ClientSize.Height - (S 24)) }
}
function Get-CmpChecked { @($script:CmpAll | Where-Object { $script:CmpSel[$_.Dir] }) }
# 勾选的报告; 一份都没勾时退而取点选的行
function Get-CmpTargets {
    $t = @(Get-CmpChecked)
    if ($t.Count -eq 0) { $t = @($lvRep.SelectedItems | ForEach-Object { $_.Tag }) }
    return $t
}
# 按 原生 -> Auto SR -> npu-play, 同方式新的在前 排序 (对比页的列顺序与基准都按此顺序)
function Sort-CmpReports($list) {
    @($list | Sort-Object @{ Expression = { if ($script:ModeOrder.ContainsKey($_.Mode)) { $script:ModeOrder[$_.Mode] } else { 9 } } }, @{ Expression = { $_.Created }; Descending = $true })
}
function Update-CmpSummary {
    $c = @(Get-CmpChecked)
    $script:CmpChecked = $c.Count
    $col = $T.muted
    if ($c.Count -lt 2) {
        $txt = if ($c.Count -eq 0) { '勾选 2 份以上报告, 再点「对比所选」。' } else { '已勾选 1 份, 至少需要 2 份才能对比。' }
    } else {
        $sorted = @(Sort-CmpReports $c)
        $base = $sorted | Where-Object { $_.Mode -eq 'native' } | Select-Object -First 1
        $baseTxt = if ($base) { '基准: ' + $base.ModeLabel + ' (' + $base.Created.Replace('T', ' ') + ')' } else { '没有「原生」报告, 以第一份为基准' }
        $w = @()
        if (@($c | ForEach-Object { $_.Game } | Sort-Object -Unique).Count -gt 1) { $w += '游戏不一致' }
        if (@($c | ForEach-Object { $_.OutRes } | Where-Object { $_ } | Sort-Object -Unique).Count -gt 1) { $w += '输出分辨率不一致' }
        if (@($c | ForEach-Object { $_.Mode } | Sort-Object -Unique).Count -lt $c.Count) { $w += '同一种方式勾选了多份' }
        $txt = ('已勾选 {0} 份。{1}' -f $c.Count, $baseTxt)
        if ($w.Count -gt 0) { $txt += "`n⚠ " + ($w -join '、') + ': 对比结果可能没有参考价值, 请只对比同一游戏、同一场景、同一输出分辨率的报告。'; $col = $T.warn }
    }
    $lblCSum.Text = $txt; $lblCSum.ForeColor = $col
    Update-State
}
# $preselect=$true: 默认勾选最近一个游戏、每种方式最新的一份; 否则保留原有勾选. 筛选只影响显示, 不影响勾选
function Refresh-Reports([bool]$preselect = $false) {
    $list = @(Get-ReportList)
    $script:CmpAll = $list
    if ($preselect) {
        $script:CmpSel = @{}
        $newest = if ($list.Count) { $list[0].Game } else { '' }; $seen = @{}
        foreach ($r in $list) { if ($r.Game -eq $newest -and -not $seen.ContainsKey($r.Mode)) { $seen[$r.Mode] = $true; $script:CmpSel[$r.Dir] = $true } }
    } else {
        $keep = @{}; foreach ($r in $list) { if ($script:CmpSel[$r.Dir]) { $keep[$r.Dir] = $true } }; $script:CmpSel = $keep
    }
    $flt = ([string]$script:CmpFilter).Trim()
    $view = $list
    if ($flt) { $view = @($list | Where-Object { ('{0} {1} {2} {3} {4}' -f $_.Created, $_.ModeLabel, $_.Label, $_.Game, $_.RenderRes).IndexOf($flt, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) }
    $script:CmpLoading = $true
    try {
        $lvRep.BeginUpdate(); $lvRep.Items.Clear()
        foreach ($r in $view) {
            $tm = $r.Created.Replace('T', ' '); if ($tm.Length -gt 16) { $tm = $tm.Substring(0, 16) }
            $it = New-Object Windows.Forms.ListViewItem($tm)
            [void]$it.SubItems.Add($r.ModeLabel)
            [void]$it.SubItems.Add($r.Game)
            [void]$it.SubItems.Add($(if ($r.RenderRes -or $r.OutRes) { '{0} → {1}' -f $(if ($r.RenderRes) { $r.RenderRes } else { '?' }), $(if ($r.OutRes) { $r.OutRes } else { '?' }) } else { '-' }))
            [void]$it.SubItems.Add(('{0:N1}' -f $r.Fps))
            [void]$it.SubItems.Add(('{0:N1}' -f $r.Low1))
            $it.Tag = $r
            $it.Checked = [bool]$script:CmpSel[$r.Dir]
            [void]$lvRep.Items.Add($it)
        }
    } finally { $lvRep.EndUpdate(); $script:CmpLoading = $false }
    $lblCEmpty.Text = $(if ($list.Count -eq 0) { '还没有报告。到「性能测试」页采集一次 (一键测试或单项), 报告会出现在这里。' } else { '没有符合筛选条件的报告。' })
    $lblCEmpty.Visible = ($view.Count -eq 0)
    Update-CmpSummary
}
# 删除报告目录 (只删报告目录下、含 report.json 的子目录); 返回删除的份数
function Remove-ReportDirs($dirs, [string]$root = $script:ReportsDir) {
    $rootFull = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\'
    $n = 0
    foreach ($d in @($dirs)) {
        $full = [IO.Path]::GetFullPath([string]$d)
        if ($full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath (Join-Path $full 'report.json'))) {
            try { Remove-Item -LiteralPath $full -Recurse -Force; $n++; Write-Log ('已删除报告: ' + (Split-Path -Leaf $full)) } catch { Write-Log ('删除失败: ' + $_.Exception.Message) }
        }
    }
    return $n
}
function Get-LastCompareFile {
    $d = Join-Path $script:ReportsDir 'compare'
    if (-not (Test-Path -LiteralPath $d)) { return $null }
    return (Get-ChildItem -LiteralPath $d -Filter *.html -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
}
function Open-ReportHtml($r) {
    $f = Join-Path $r.Dir 'report.html'
    if (Test-Path -LiteralPath $f) { try { Start-Process -FilePath $f } catch { Write-Log ('无法打开报告: ' + $_.Exception.Message) } }
    else { Write-Log ('报告文件不存在: ' + $f) }
}

function Get-CommonArgs {
    $a = New-Object System.Collections.Generic.List[string]
    $a.Add('--preset'); $a.Add([string]$cmbPreset.SelectedItem)
    $a.Add('--rcas');   $a.Add(([decimal]$numRcas.Value).ToString('0.00', $inv))
    $a.Add('--fit');    $a.Add([string]$cmbFit.SelectedItem)
    if ($chkTemporal.Checked) { $a.Add('--temporal') } else { $a.Add('--no-temporal') }
    if ($chkExclude.Checked)  { $a.Add('--exclude-capture') }
    if ($chkNoHud.Checked)    { $a.Add('--no-hud') }
    if ($chkCompare.Checked -and -not $script:NoCompareForBench) { $a.Add('--compare') }
    return ,$a.ToArray()
}

function Refresh-Windows {
    $cur = $cmbWin.Text
    $cmbWin.Items.Clear()
    Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle } |
        Where-Object { $_.ProcessName -notin @('npu-play-launcher','explorer','ApplicationFrameHost','TextInputHost','SystemSettings') } |
        ForEach-Object { $_.MainWindowTitle } | Sort-Object -Unique |
        ForEach-Object { [void]$cmbWin.Items.Add($_) }
    $cmbWin.Text = $cur
    Write-Log ('已刷新窗口列表: {0} 个' -f $cmbWin.Items.Count)
}

function Update-State {
    $run = Get-Running
    $isRun = ($run.Count -gt 0)
    $busy  = ($null -ne $script:SetupProc)
    $upBusy = ($null -ne $script:UpProc)
    $btnDaemon.Enabled = -not $isRun -and -not $busy
    $btnScale.Enabled  = -not $isRun -and -not $busy
    $btnDoctor.Enabled = -not $busy
    $btnPrep.Enabled   = -not $busy
    $btnSetup.Enabled  = -not $busy
    $btnEnvChk.Enabled = -not $busy
    $btnStop.Enabled   = $isRun
    $benchBusy = ($null -ne $script:BenchProc)
    $suiteOn = ($null -ne $script:Suite)
    $counting = [bool]$script:Counting
    $btnBStart.Enabled = -not $benchBusy -and -not $busy -and -not $suiteOn -and -not $counting
    $btnBAll.Enabled   = -not $benchBusy -and -not $busy -and -not $suiteOn -and -not $counting
    $btnBStop.Enabled  = $benchBusy -or $counting
    $btnBCal.Enabled   = -not $benchBusy -and -not $suiteOn -and -not $counting
    $btnCGo.Enabled    = ($script:CmpChecked -ge 2) -and -not $benchBusy -and -not $suiteOn
    $btnChkUp.Enabled  = -not $upBusy
    if ($upBusy) { $btnUpL.Enabled = $false; $btnUpN.Enabled = $false }
    elseif ($script:UpInfo) {
        $btnUpL.Enabled = [bool]$script:UpInfo.launcher.available
        $btnUpN.Enabled = [bool]($script:UpInfo.npuplay.available -or (-not $script:UpInfo.npuplay.installed -and $script:UpInfo.npuplay.latest))
    }
    if ($busy)      { $lblState.Text = '正在安装/修复环境, 请稍候...'; $lblState.ForeColor = $T.run }
    elseif ($counting) { $lblState.Text = '倒计时中, 请切回游戏 ...'; $lblState.ForeColor = $T.run }
    elseif ($benchBusy) { $lblState.Text = $(if ($script:BenchKind -eq 'compare') { '正在生成对比报告...' } elseif ($script:Suite) { '一键测试 {0}/{1}: {2}, 请保持游戏在前台...' -f ($script:Suite.Idx + 1), $script:Suite.Modes.Count, $script:BenchModeNames[$script:Suite.Modes[$script:Suite.Idx]] } else { '正在采集性能数据, 请保持游戏在前台...' }); $lblState.ForeColor = $T.run }
    elseif ($upBusy -and $script:UpKind -ne 'check') { $lblState.Text = '正在下载更新, 请稍候...'; $lblState.ForeColor = $T.run }
    elseif ($isRun) { $lblState.Text = ('● 运行中 (PID {0})  Ctrl+Alt+S 缩放 / Ctrl+Alt+Esc 退出' -f $run[0].Id); $lblState.ForeColor = $T.pass }
    else            { $lblState.Text = '○ 未运行'; $lblState.ForeColor = $T.muted }
}

function Save-Settings {
    if ($SelfTest) { return }   # 自检不能改写用户的真实设置
    try {
        New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null
        [pscustomobject]@{
            exe = $txtExe.Text; preset = [string]$cmbPreset.SelectedItem; rcas = [double]$numRcas.Value
            fit = [string]$cmbFit.SelectedItem; temporal = $chkTemporal.Checked; exclude = $chkExclude.Checked
            nohud = $chkNoHud.Checked; compare = $chkCompare.Checked; window = $cmbWin.Text
            res = $txtRes.Text; verbose = $chkVerbose.Checked; autoenv = $chkAutoEnv.Checked
            autoupdate = $chkAutoUpd.Checked
            tab = $script:CurTab; bmode = $cmbBMode.SelectedIndex; bgame = $cmbBGame.Text; brender = $txtBRender.Text; bout = $txtBOut.Text
            bsec = [int]$numBSec.Value; bwarm = [int]$numBWarm.Value; bdesk = $chkBDesk.Checked; bshot = $chkBShot.Checked; bcount = [int]$numBCount.Value
            autosr = $script:AutoSrProfile; lastSuite = $script:LastSuite
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:Settings -Encoding UTF8
    } catch { }
}

# ---------------------------------------------------------------- UI 控件样式
function Set-BtnStyle($b) {
    $k = [string]$b.Tag
    $f = $b.FlatAppearance
    $b.FlatStyle = 'Flat'; $b.Cursor = [Windows.Forms.Cursors]::Hand; $b.Font = $fontUi
    if (-not $b.Enabled) {
        $b.BackColor = $T.panel; $b.ForeColor = $T.faint; $f.BorderColor = $T.line
        $f.MouseOverBackColor = $T.panel; $f.MouseDownBackColor = $T.panel; $b.Cursor = [Windows.Forms.Cursors]::Default
        return
    }
    switch ($k) {
        'primary' { $b.BackColor = $T.accent; $b.ForeColor = $T.onAccent; $f.BorderColor = $T.accent; $f.MouseOverBackColor = $T.accent2; $f.MouseDownBackColor = $T.accent2; $b.Font = $fontBold }
        'danger'  { $b.BackColor = $T.danger; $b.ForeColor = $T.text; $f.BorderColor = $T.danger; $f.MouseOverBackColor = $T.dangerHover; $f.MouseDownBackColor = $T.dangerHover }
        default   { $b.BackColor = $T.hover; $b.ForeColor = $T.text; $f.BorderColor = $T.lineStrong; $f.MouseOverBackColor = $T.line; $f.MouseDownBackColor = $T.lineStrong }
    }
    $f.BorderSize = 1
}
function New-Ctl($type, $text, $x, $y, $w, $h) {
    $c = New-Object $type
    if ($text -ne $null -and $type -notmatch 'ComboBox|NumericUpDown') { $c.Text = $text }
    $c.Location = New-Object Drawing.Point((S $x), (S $y))
    $c.Size = New-Object Drawing.Size((S $w), (S $h))
    return $c
}
function New-Btn($text, $x, $y, $w, $h, [string]$kind = 'secondary') {
    $b = New-Ctl Windows.Forms.Button $text $x $y $w $h
    $b.Tag = $kind
    $b.UseVisualStyleBackColor = $false
    Set-BtnStyle $b
    $b.Add_EnabledChanged({ param($s, $e) Set-BtnStyle $s })
    return $b
}
function New-Label($text, $x, $y, $w, $h, $color = $null) {
    $l = New-Ctl Windows.Forms.Label $text $x $y $w $h
    $l.AutoSize = $false
    $l.TextAlign = 'MiddleLeft'
    $l.ForeColor = if ($color) { $color } else { $T.text2 }
    return $l
}
function Style-Input($c) {
    $c.BackColor = $T.input; $c.ForeColor = $T.text; $c.Font = $fontUi
    if ($c -is [Windows.Forms.TextBox]) { $c.BorderStyle = 'FixedSingle' }
    if ($c -is [Windows.Forms.ComboBox]) { $c.FlatStyle = 'Flat' }
    return $c
}
function Style-Check($c) {
    $c.ForeColor = $T.text2; $c.FlatStyle = 'Flat'; $c.Font = $fontUi
    $c.FlatAppearance.BorderColor = $T.lineStrong; $c.FlatAppearance.CheckedBackColor = $T.accent
    $c.FlatAppearance.MouseOverBackColor = $T.hover
    $c.BackColor = [Drawing.Color]::Transparent
    # 自绘复选框: 系统扁平复选框的勾选框不随 DPI 缩放, 高分屏下只有一个小黑点
    $c.Add_Paint({ param($s, $e)
        $g = $e.Graphics
        $g.Clear($T.panel)
        $bs = S 14
        $by = [int](($s.Height - $bs) / 2)
        $rc = New-Object Drawing.Rectangle(0, $by, $bs, $bs)
        $fill = if ($s.Checked) { $T.accent } else { $T.input }
        $br = New-Object Drawing.SolidBrush($fill); $g.FillRectangle($br, $rc); $br.Dispose()
        $pen = New-Object Drawing.Pen($(if ($s.Checked) { $T.accent } else { $T.lineStrong }))
        $g.DrawRectangle($pen, 0, $by, $bs - 1, $bs - 1); $pen.Dispose()
        if ($s.Checked) {
            $g.SmoothingMode = 'AntiAlias'
            $cp = New-Object Drawing.Pen($T.onAccent, [single][math]::Max(1.5, 2 * $script:Scale))
            $g.DrawLines($cp, [Drawing.PointF[]]@(
                (New-Object Drawing.PointF([single]($bs * 0.24), [single]($by + $bs * 0.52))),
                (New-Object Drawing.PointF([single]($bs * 0.43), [single]($by + $bs * 0.72))),
                (New-Object Drawing.PointF([single]($bs * 0.78), [single]($by + $bs * 0.28)))))
            $cp.Dispose()
        }
        $tr = New-Object Drawing.Rectangle(($bs + (S 6)), 0, ($s.Width - $bs - (S 6)), $s.Height)
        [Windows.Forms.TextRenderer]::DrawText($g, $s.Text, $s.Font, $tr, $s.ForeColor,
            [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::NoPrefix)
    })
    $c.Add_CheckedChanged({ param($s, $e) $s.Invalidate() })
    return $c
}
function New-Card([string]$title, $y, $h) {
    $p = New-Object Windows.Forms.Panel
    $p.Location = New-Object Drawing.Point((S 16), (S $y))
    $p.Size = New-Object Drawing.Size((S 788), (S $h))
    $p.Anchor = 'Top,Left,Right'
    $p.BackColor = $T.panel
    $p.Add_Paint({ param($s, $e) $e.Graphics.DrawRectangle($script:PenLine, 0, 0, $s.Width - 1, $s.Height - 1) })
    $t = New-Label $title 14 6 300 22 $T.accent
    $t.Font = $fontBold
    $p.Controls.Add($t)
    return $p
}

# ---------------------------------------------------------------- UI
$form = New-Object Windows.Forms.Form
$form.Text = 'npu-play 快速启动器'
$form.AutoScaleMode = 'None'
$form.ClientSize = New-Object Drawing.Size((S 820), (S 640))
$form.MinimumSize = New-Object Drawing.Size((S 836), (S 560))
$form.StartPosition = 'CenterScreen'
$form.Font = $fontUi
$form.BackColor = $T.bg
$form.ForeColor = $T.text
$wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
if ($form.Height -gt $wa.Height) { $form.Height = $wa.Height - (S 20) }

# --- 页头
$header = New-Object Windows.Forms.Panel
$header.Size = New-Object Drawing.Size((S 820), (S 66)); $header.Dock = 'Top'; $header.BackColor = $T.panel
$header.Add_Paint({ param($s, $e)
    $br = New-Object Drawing.SolidBrush($T.accent); $e.Graphics.FillRectangle($br, 0, $s.Height - 2, $s.Width, 2); $br.Dispose() })
$lblTitle = New-Label 'NPU Play' 16 8 200 34 $T.accent; $lblTitle.Font = $fontTitle
$lblSub = New-Label '骁龙 X · Hexagon NPU 游戏超分 · 快速启动器' 18 40 400 20 $T.muted
$lblState = New-Label '' 360 10 440 22 $T.muted; $lblState.TextAlign = 'MiddleRight'; $lblState.Anchor = 'Top,Right'
$lblBadge = New-Label '' 460 36 340 22 $T.warn; $lblBadge.TextAlign = 'MiddleRight'; $lblBadge.Anchor = 'Top,Right'; $lblBadge.Cursor = [Windows.Forms.Cursors]::Hand
$lblBadge.Font = $fontBold
$header.Controls.AddRange(@($lblTitle, $lblSub, $lblState, $lblBadge))

# --- 底部日志
$logPanel = New-Object Windows.Forms.Panel
$logPanel.Size = New-Object Drawing.Size((S 820), (S 130)); $logPanel.Dock = 'Bottom'; $logPanel.BackColor = $T.bg
$logPanel.Padding = New-Object Windows.Forms.Padding((S 16), (S 6), (S 16), (S 14))
$txtLog = New-Object Windows.Forms.RichTextBox
$txtLog.Dock = 'Fill'; $txtLog.ReadOnly = $true; $txtLog.BorderStyle = 'FixedSingle'
$txtLog.BackColor = $T.codeBg; $txtLog.ForeColor = $T.text2; $txtLog.Font = $fontMono; $txtLog.DetectUrls = $false
$txtLog.ScrollBars = 'Vertical'; $txtLog.WordWrap = $true
$logPanel.Controls.Add($txtLog)

# --- 中部: 三个页签页 (启动 / 性能测试 / 工具与更新), 每页可独立滚动
function New-Page {
    $pg = New-Object Windows.Forms.Panel
    $pg.Size = New-Object Drawing.Size((S 820), (S 400)); $pg.Dock = 'Fill'; $pg.AutoScroll = $true; $pg.BackColor = $T.bg
    return $pg
}
$pageMain  = New-Page
$pageBench = New-Page
$pageCmp   = New-Page; $pageCmp.AutoScroll = $false
$pageTool  = New-Page

# 卡片1: 程序
$cardExe = New-Card '程序' 12 90
$txtExe = Style-Input (New-Ctl Windows.Forms.TextBox '' 14 34 520 24); $txtExe.Anchor = 'Top,Left,Right'
$btnBrowse = New-Btn '浏览...' 546 31 100 28; $btnBrowse.Anchor = 'Top,Right'
$btnFind   = New-Btn '自动查找' 654 31 120 28; $btnFind.Anchor = 'Top,Right'
$lblEnv = New-Label '' 14 62 760 22 $T.muted; $lblEnv.Anchor = 'Top,Left,Right'
$cardExe.Controls.AddRange(@($txtExe, $btnBrowse, $btnFind, $lblEnv))

# 卡片2: 缩放参数
$cardOpt = New-Card '缩放参数' 110 98
$cardOpt.Controls.Add((New-Label '预设' 14 34 44 24))
$cmbPreset = Style-Input (New-Ctl Windows.Forms.ComboBox $null 60 35 140 24); $cmbPreset.DropDownStyle = 'DropDownList'
[void]$cmbPreset.Items.AddRange(@('npu-sharp','npu-quality','npu-anime','gpu-sgsr','gpu-bicubic')); $cmbPreset.SelectedIndex = 0
$cardOpt.Controls.Add($cmbPreset)
$cardOpt.Controls.Add((New-Label '锐化 RCAS' 222 34 76 24))
$numRcas = Style-Input (New-Ctl Windows.Forms.NumericUpDown $null 300 35 76 24)
$numRcas.Minimum = 0; $numRcas.Maximum = 1; $numRcas.DecimalPlaces = 2; $numRcas.Increment = 0.05; $numRcas.Value = 0.35
$cardOpt.Controls.Add($numRcas)
$cardOpt.Controls.Add((New-Label '适配' 400 34 40 24))
$cmbFit = Style-Input (New-Ctl Windows.Forms.ComboBox $null 442 35 120 24); $cmbFit.DropDownStyle = 'DropDownList'
[void]$cmbFit.Items.AddRange(@('aspect','integer','fill')); $cmbFit.SelectedIndex = 0
$cardOpt.Controls.Add($cmbFit)
$chkTemporal = Style-Check (New-Ctl Windows.Forms.CheckBox '时域抗闪烁' 14 66 118 24)
$chkExclude  = Style-Check (New-Ctl Windows.Forms.CheckBox '录屏中隐藏覆盖层' 140 66 160 24)
$chkNoHud    = Style-Check (New-Ctl Windows.Forms.CheckBox '隐藏 HUD' 308 66 100 24)
$chkCompare  = Style-Check (New-Ctl Windows.Forms.CheckBox '启动即分屏对比' 416 66 140 24)
$cardOpt.Controls.AddRange(@($chkTemporal, $chkExclude, $chkNoHud, $chkCompare))

# 卡片3: 启动
$cardRun = New-Card '启动' 216 104
$cardRun.Controls.Add((New-Label '目标窗口' 14 34 64 24))
$cmbWin = Style-Input (New-Ctl Windows.Forms.ComboBox $null 80 35 566 24); $cmbWin.DropDownStyle = 'DropDown'; $cmbWin.Anchor = 'Top,Left,Right'
$btnRefresh = New-Btn '刷新' 654 31 120 28; $btnRefresh.Anchor = 'Top,Right'
$btnDaemon = New-Btn '启动热键守护' 14 66 160 30 'primary'
$btnScale  = New-Btn '缩放上方选中窗口' 182 66 160 30
$btnStop   = New-Btn '停止 npu-play' 350 66 130 30 'danger'
$chkAutoEnv = Style-Check (New-Ctl Windows.Forms.CheckBox '运行前自动检查/安装环境' 500 69 270 24); $chkAutoEnv.Checked = $true
$cardRun.Controls.AddRange(@($cmbWin, $btnRefresh, $btnDaemon, $btnScale, $btnStop, $chkAutoEnv))

# 卡片4: 工具与环境
$cardTool = New-Card '工具与环境' 12 104
$btnDoctor  = New-Btn '环境检测 (doctor)' 14 34 150 30
$btnPrep    = New-Btn '预编译模型缓存' 172 34 140 30
$cardTool.Controls.Add((New-Label '分辨率' 326 34 52 30))
$txtRes = Style-Input (New-Ctl Windows.Forms.TextBox '720p,900p' 380 37 120 24)
$chkVerbose = Style-Check (New-Ctl Windows.Forms.CheckBox '详细输出' 516 37 100 24)
$btnList    = New-Btn '列出可抓取窗口' 14 68 140 28
$btnCfg     = New-Btn '打开配置' 162 68 100 28
$btnLog     = New-Btn '运行日志' 270 68 100 28
$btnDir     = New-Btn '程序目录' 378 68 100 28
$btnSetup   = New-Btn '安装/修复环境' 486 68 150 28 'primary'
$btnEnvChk  = New-Btn '仅检查环境' 640 68 118 28
$cardTool.Controls.AddRange(@($btnDoctor, $btnPrep, $txtRes, $chkVerbose, $btnList, $btnCfg, $btnLog, $btnDir, $btnSetup, $btnEnvChk))

# 页2 卡片: 测试目标
$cardBench = New-Card '测试目标' 12 168
$cardBench.Controls.Add((New-Label '游戏进程' 14 34 64 24))
$cmbBGame = Style-Input (New-Ctl Windows.Forms.ComboBox $null 80 35 574 24); $cmbBGame.DropDownStyle = 'DropDown'; $cmbBGame.Anchor = 'Top,Left,Right'
$btnBRefresh = New-Btn '刷新' 662 31 112 28; $btnBRefresh.Anchor = 'Top,Right'
$cardBench.Controls.AddRange(@($cmbBGame, $btnBRefresh))
$cardBench.Controls.Add((New-Label '渲染分辨率' 14 68 76 24))
$txtBRender = Style-Input (New-Ctl Windows.Forms.ComboBox $null 92 69 104 24); $txtBRender.DropDownStyle = 'DropDown'; $txtBRender.Text = '1280x720'
$cardBench.Controls.Add((New-Label '输出分辨率' 206 68 76 24))
$txtBOut = Style-Input (New-Ctl Windows.Forms.ComboBox $null 284 69 104 24); $txtBOut.DropDownStyle = 'DropDown'; $txtBOut.Text = '1920x1080'
$cardBench.Controls.Add((New-Label '采集(秒)' 400 68 60 24))
$numBSec = Style-Input (New-Ctl Windows.Forms.NumericUpDown $null 462 69 60 24); $numBSec.Minimum = 10; $numBSec.Maximum = 600; $numBSec.Value = 60
$cardBench.Controls.Add((New-Label '预热(秒)' 532 68 60 24))
$numBWarm = Style-Input (New-Ctl Windows.Forms.NumericUpDown $null 594 69 60 24); $numBWarm.Minimum = 0; $numBWarm.Maximum = 120; $numBWarm.Value = 10
$cardBench.Controls.AddRange(@($txtBRender, $txtBOut, $numBSec, $numBWarm))
$chkBDesk = Style-Check (New-Ctl Windows.Forms.CheckBox '采集前自动把桌面分辨率设为输出分辨率 (结束后恢复)' 14 102 440 24); $chkBDesk.Checked = $true
$cardBench.Controls.Add((New-Label '切回游戏倒计时(秒)' 464 102 134 24))
$numBCount = Style-Input (New-Ctl Windows.Forms.NumericUpDown $null 602 103 60 24); $numBCount.Minimum = 0; $numBCount.Maximum = 30; $numBCount.Value = 5
$cardBench.Controls.AddRange(@($chkBDesk, $numBCount))
$chkBShot = Style-Check (New-Ctl Windows.Forms.CheckBox '采集时截取游戏画面放进报告 (含 npu-play 启动前的「超分前」画面, 用于画质对比)' 14 130 700 24); $chkBShot.Checked = $true
$cardBench.Controls.Add($chkBShot)

# 页2 卡片: 开始测试
$cardBRun = New-Card '开始测试' 188 236
$btnBAll  = New-Btn '一键测试 3 种方式并对比' 14 34 240 36 'primary'
$btnBStop = New-Btn '停止' 262 34 100 36 'danger'
$lblBAuto = New-Label '' 374 34 400 36 $T.muted; $lblBAuto.Anchor = 'Top,Left,Right'
$cardBRun.Controls.AddRange(@($btnBAll, $btnBStop, $lblBAuto))
$cardBRun.Controls.Add((New-Label '依次 原生 → Auto SR → npu-play, 每步开始前提示你调整游戏设置, 全部采完自动生成对比报告。' 14 76 760 22 $T.muted))
$pnlBTrack = New-Object Windows.Forms.Panel
$pnlBTrack.Location = New-Object Drawing.Point((S 14), (S 104)); $pnlBTrack.Size = New-Object Drawing.Size((S 760), (S 8)); $pnlBTrack.Anchor = 'Top,Left,Right'; $pnlBTrack.BackColor = $T.input
$pnlBFill = New-Object Windows.Forms.Panel
$pnlBFill.Location = New-Object Drawing.Point(0, 0); $pnlBFill.Size = New-Object Drawing.Size(0, (S 8)); $pnlBFill.BackColor = $T.accent
$pnlBTrack.Controls.Add($pnlBFill)
$lblBProg = New-Label '空闲' 14 116 760 22 $T.muted; $lblBProg.Anchor = 'Top,Left,Right'
$cardBRun.Controls.AddRange(@($pnlBTrack, $lblBProg))
$cardBRun.Controls.Add((New-Label '单项' 14 148 40 24))
$cmbBMode = Style-Input (New-Ctl Windows.Forms.ComboBox $null 56 149 180 24); $cmbBMode.DropDownStyle = 'DropDownList'
[void]$cmbBMode.Items.AddRange(@('原生 (Native)', 'Auto SR (系统自带)', 'npu-play (NPU 超分)')); $cmbBMode.SelectedIndex = 0
$cardBRun.Controls.Add($cmbBMode)
$btnBStart = New-Btn '仅采集所选方式' 246 146 140 30
$btnBSr    = New-Btn 'Auto SR 设置' 394 146 112 30
$btnBCal   = New-Btn '校准 Auto SR' 514 146 136 30
$btnBPack  = New-Btn '打包日志' 658 146 100 30
$cardBRun.Controls.AddRange(@($btnBStart, $btnBSr, $btnBCal, $btnBPack))
$lblBTip = New-Label '单项采集结束后会自动打开该次报告; 要把几次结果放在一起比, 到「报告对比」页勾选。游戏自己的分辨率需要你在游戏里手动改; Auto SR 开关校准一次后可自动切换。出问题时点「打包日志」, 把桌面上生成的 zip 发给开发者。' 14 184 760 46 $T.muted
$lblBTip.Anchor = 'Top,Left,Right'; $lblBTip.TextAlign = 'TopLeft'
$cardBRun.Controls.Add($lblBTip)

# 页3 卡片: 报告对比
$cardCmp = New-Card '报告对比' 12 400
$btnCGo      = New-Btn '对比所选' 14 31 110 30 'primary'
$btnCRefresh = New-Btn '刷新' 130 31 60 30
$btnCOpen    = New-Btn '打开所选报告' 196 31 112 30
$btnCDel     = New-Btn '删除所选' 314 31 84 30
$btnCLast    = New-Btn '最近一次对比' 404 31 110 30
$btnCExport  = New-Btn '导出对比...' 520 31 100 30
$btnCDir     = New-Btn '报告目录' 626 31 90 30
$cardCmp.Controls.AddRange(@($btnCGo, $btnCRefresh, $btnCOpen, $btnCDel, $btnCLast, $btnCExport, $btnCDir))
$cardCmp.Controls.Add((New-Label '筛选' 14 66 40 24))
$txtCFilter = Style-Input (New-Ctl Windows.Forms.TextBox '' 56 67 300 24)
$cardCmp.Controls.Add($txtCFilter)
$cardCmp.Controls.Add((New-Label '按游戏 / 方式 / 时间过滤, 不影响已经勾选的报告' 366 66 400 24 $T.muted))
# 列头自绘 (系统列头在深色主题下发白), 列宽与下面的列表一致
$pnlCHead = New-Object Windows.Forms.Panel
$pnlCHead.Location = New-Object Drawing.Point((S 14), (S 96)); $pnlCHead.Size = New-Object Drawing.Size((S 760), (S 24)); $pnlCHead.Anchor = 'Top,Left,Right'; $pnlCHead.BackColor = $T.panel
$pnlCHead.Add_Paint({ param($s, $e)
    $x = 0
    for ($k = 0; $k -lt $script:CmpCols.Count; $k++) {
        $w = S $script:CmpCols[$k][1]
        $off = $(if ($k -eq 0) { 22 } else { S 4 })   # 第一列让出系统复选框的位置 (复选框不随 DPI 缩放)
        $rc = New-Object Drawing.Rectangle(($x + $off), 0, [math]::Max(1, $w - $off), $s.Height)
        [Windows.Forms.TextRenderer]::DrawText($e.Graphics, $script:CmpCols[$k][0], $fontBold, $rc, $T.muted,
            [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::NoPrefix)
        $x += $w
    }
    $e.Graphics.DrawLine($script:PenLine, 0, $s.Height - 1, $s.Width, $s.Height - 1) })
$lvRep = New-Object Windows.Forms.ListView
$lvRep.Location = New-Object Drawing.Point((S 14), (S 120)); $lvRep.Size = New-Object Drawing.Size((S 760), (S 218))
$lvRep.Anchor = 'Top,Bottom,Left,Right'
$lvRep.View = 'Details'; $lvRep.CheckBoxes = $true; $lvRep.FullRowSelect = $true; $lvRep.HideSelection = $false; $lvRep.HeaderStyle = 'None'
$lvRep.BackColor = $T.input; $lvRep.ForeColor = $T.text; $lvRep.BorderStyle = 'FixedSingle'; $lvRep.Font = $fontUi
foreach ($cdef in $script:CmpCols) { [void]$lvRep.Columns.Add('', (S $cdef[1])) }
$lblCEmpty = New-Label '还没有报告。到「性能测试」页采集一次 (一键测试或单项), 报告会出现在这里。' 24 150 740 40 $T.muted
$lblCEmpty.TextAlign = 'TopCenter'; $lblCEmpty.Anchor = 'Top,Left,Right'; $lblCEmpty.BackColor = $T.input
$lblCSum = New-Label '' 14 344 760 46 $T.muted
$lblCSum.Anchor = 'Bottom,Left,Right'; $lblCSum.TextAlign = 'TopLeft'
$cardCmp.Controls.AddRange(@($pnlCHead, $lvRep, $lblCEmpty, $lblCSum))
$lblCEmpty.BringToFront()

# 卡片5: 版本与升级
$cardVer = New-Card '版本与升级' 124 106
$chkAutoUpd = Style-Check (New-Ctl Windows.Forms.CheckBox '启动时自动检查更新' 480 6 170 22); $chkAutoUpd.Checked = $true; $chkAutoUpd.Anchor = 'Top,Right'
$btnChkUp = New-Btn '检查更新' 662 4 112 26; $btnChkUp.Anchor = 'Top,Right'
$lblVerL = New-Label ('启动器  v' + $script:Version) 14 36 540 26 $T.text2
$lblVerN = New-Label 'npu-play' 14 68 540 26 $T.text2
$lblVerL.Anchor = 'Top,Left,Right'; $lblVerN.Anchor = 'Top,Left,Right'
$btnUpL = New-Btn '升级启动器' 654 35 120 28 'primary'; $btnUpL.Anchor = 'Top,Right'; $btnUpL.Enabled = $false
$btnUpN = New-Btn '升级 npu-play' 654 67 120 28 'primary'; $btnUpN.Anchor = 'Top,Right'; $btnUpN.Enabled = $false
$cardVer.Controls.AddRange(@($chkAutoUpd, $btnChkUp, $lblVerL, $lblVerN, $btnUpL, $btnUpN))

$pageMain.Controls.AddRange(@($cardExe, $cardOpt, $cardRun))
$pageBench.Controls.AddRange(@($cardBench, $cardBRun))
$pageCmp.Controls.Add($cardCmp)
$pageTool.Controls.AddRange(@($cardTool, $cardVer))
# 末尾留白, 使滚动区底部不贴边
foreach ($pg in @($pageMain, $pageBench, $pageTool)) {
    $maxB = 0; foreach ($c in $pg.Controls) { if ($c.Bottom -gt $maxB) { $maxB = $c.Bottom } }
    $sp = New-Object Windows.Forms.Label; $sp.Location = New-Object Drawing.Point((S 16), ($maxB + (S 4))); $sp.Size = New-Object Drawing.Size(1, (S 8)); $pg.Controls.Add($sp)
}

# --- 页签栏 (自绘: 系统 TabControl 在深色主题下表头发白)
$script:TabPages = @($pageMain, $pageBench, $pageCmp, $pageTool)
$script:TabLabels = @()
$script:CurTab = 0
$tabBar = New-Object Windows.Forms.Panel
$tabBar.Size = New-Object Drawing.Size((S 820), (S 38)); $tabBar.Dock = 'Top'; $tabBar.BackColor = $T.bg
$tabBar.Add_Paint({ param($s, $e) $e.Graphics.DrawLine($script:PenLine, 0, $s.Height - 1, $s.Width, $s.Height - 1) })
$tabTitles = @('启动', '性能测试', '报告对比', '工具与更新')
for ($i = 0; $i -lt $tabTitles.Count; $i++) {
    $tl = New-Label $tabTitles[$i] (16 + $i * 130) 4 124 34 $T.muted
    $tl.TextAlign = 'MiddleCenter'; $tl.Font = $fontBold; $tl.Cursor = [Windows.Forms.Cursors]::Hand; $tl.Tag = $i
    $tl.Add_Paint({ param($s, $e)
        if ($script:CurTab -eq $s.Tag) {
            $br = New-Object Drawing.SolidBrush($T.accent); $e.Graphics.FillRectangle($br, 0, $s.Height - 3, $s.Width, 3); $br.Dispose()
        } })
    $tl.Add_Click({ param($s, $e) Select-Tab ([int]$s.Tag) })
    $tl.Add_MouseEnter({ param($s, $e) if ($script:CurTab -ne $s.Tag) { $s.ForeColor = $T.text } })
    $tl.Add_MouseLeave({ param($s, $e) if ($script:CurTab -ne $s.Tag) { $s.ForeColor = $T.muted } })
    $script:TabLabels += $tl
    $tabBar.Controls.Add($tl)
}
function Select-Tab([int]$i) {
    $script:CurTab = $i
    for ($k = 0; $k -lt $script:TabPages.Count; $k++) {
        $script:TabPages[$k].Visible = ($k -eq $i)
        $script:TabLabels[$k].ForeColor = $(if ($k -eq $i) { $T.accent } else { $T.muted })
        $script:TabLabels[$k].Invalidate()
    }
    if ($i -eq 2) { Fit-CmpCard }
}
$pageCmp.Add_Resize({ Fit-CmpCard })
Select-Tab 0

# 停靠顺序: 先 Fill, 再 Bottom, 最后 Top (越晚添加越靠边)
$form.Controls.AddRange(@($pageMain, $pageBench, $pageCmp, $pageTool))
$form.Controls.Add($logPanel)
$form.Controls.Add($tabBar)
$form.Controls.Add($header)

# ---------------------------------------------------------------- 初始状态
$exeFromSettings = ''
if (Test-Path -LiteralPath $script:Settings) {
    try {
        $s = Get-Content -LiteralPath $script:Settings -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($s.preset -and $cmbPreset.Items.Contains($s.preset)) { $cmbPreset.SelectedItem = $s.preset }
        if ($s.fit -and $cmbFit.Items.Contains($s.fit)) { $cmbFit.SelectedItem = $s.fit }
        if ($null -ne $s.rcas) { $numRcas.Value = [decimal][math]::Min(1.0, [math]::Max(0.0, [double]$s.rcas)) }
        $chkTemporal.Checked = [bool]$s.temporal; $chkExclude.Checked = [bool]$s.exclude
        $chkNoHud.Checked = [bool]$s.nohud; $chkCompare.Checked = [bool]$s.compare
        if ($s.window) { $cmbWin.Text = [string]$s.window }
        if ($s.res) { $txtRes.Text = [string]$s.res }
        $chkVerbose.Checked = [bool]$s.verbose
        if ($null -ne $s.autoenv) { $chkAutoEnv.Checked = [bool]$s.autoenv }
        if ($null -ne $s.autoupdate) { $chkAutoUpd.Checked = [bool]$s.autoupdate }
        if ($null -ne $s.bmode -and [int]$s.bmode -ge 0 -and [int]$s.bmode -lt 3) { $cmbBMode.SelectedIndex = [int]$s.bmode }
        if ($s.bgame) { $cmbBGame.Text = [string]$s.bgame }
        if ($s.brender) { $txtBRender.Text = [string]$s.brender }
        if ($s.bout) { $txtBOut.Text = [string]$s.bout; $script:HadSavedOut = $true }
        if ($null -ne $s.bdesk) { $chkBDesk.Checked = [bool]$s.bdesk }
        if ($null -ne $s.bshot) { $chkBShot.Checked = [bool]$s.bshot }
        if ($null -ne $s.bcount) { $numBCount.Value = [decimal][math]::Min(30, [math]::Max(0, [int]$s.bcount)) }
        if ($s.autosr) { $script:AutoSrProfile = ConvertTo-AutoSrProfile $s.autosr }
        if ($s.lastSuite -and $s.lastSuite.game) { $script:LastSuite = @{ game = [string]$s.lastSuite.game; done = @($s.lastSuite.done); reports = @($s.lastSuite.reports) } }
        if ($s.bsec) { $numBSec.Value = [decimal][math]::Min(600, [math]::Max(10, [int]$s.bsec)) }
        if ($null -ne $s.bwarm) { $numBWarm.Value = [decimal][math]::Min(120, [math]::Max(0, [int]$s.bwarm)) }
        if ($null -ne $s.tab -and [int]$s.tab -ge 0 -and [int]$s.tab -lt $script:TabPages.Count) { Select-Tab ([int]$s.tab) }
        $exeFromSettings = [string]$s.exe
    } catch { }
}
# 第一次运行: 输出分辨率默认取当前桌面分辨率, 渲染分辨率默认取它的 2/3
# 上次保存的输出分辨率若是这台显示器不支持的 (换了屏幕 / 笔记本是 3:2 屏等), 也改用当前桌面分辨率
$dm0 = Get-DesktopMode; $ml0 = @(Get-DesktopModeList)
$savedBad = $script:HadSavedOut -and $ml0.Count -gt 0 -and ($ml0 -notcontains (ConvertFrom-ResText $txtBOut.Text).Text)
if ($dm0 -and (-not $script:HadSavedOut -or $savedBad)) {
    if ($savedBad) { Write-Log ('输出分辨率 {0} 不是当前显示器支持的模式, 已改为当前桌面分辨率 {1}。' -f $txtBOut.Text, $dm0.Text) }
    $txtBOut.Text = $dm0.Text; $ro = @(Get-RenderResOptions $dm0.Text); if ($ro.Count -ge 2) { $txtBRender.Text = $ro[1] }
}
if ($exeFromSettings -and (Test-Path -LiteralPath $exeFromSettings -PathType Leaf)) { $txtExe.Text = $exeFromSettings }
else { $txtExe.Text = Find-Exe }

try {
    $arch = [string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture
} catch { $arch = $env:PROCESSOR_ARCHITECTURE }
if ($arch -eq 'Arm64' -or $arch -eq 'ARM64') {
    $lblEnv.Text = '系统架构: ARM64 (满足要求)。首次使用请先点「环境检测」。'; $lblEnv.ForeColor = $T.pass
} else {
    $lblEnv.Text = "警告: 当前系统架构为 $arch, npu-play 仅支持 Windows 11 ARM64 + 骁龙 X (Hexagon NPU), 在本机无法运行。"
    $lblEnv.ForeColor = $T.warn
}
if (-not $txtExe.Text) { Write-Log '未找到 npu-play.exe: 点「浏览...」选择, 或点下方「安装 npu-play」自动下载最新版。' }

# ---------------------------------------------------------------- 事件
$btnBrowse.Add_Click({
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Filter = 'npu-play.exe|npu-play.exe|可执行文件|*.exe'
    if ($dlg.ShowDialog() -eq 'OK') { $txtExe.Text = $dlg.FileName; Update-State }
})
$btnFind.Add_Click({
    $p = Find-Exe
    if ($p) { $txtExe.Text = $p; Write-Log "已找到: $p" } else { Write-Log '未找到 npu-play.exe。' }
    Update-State
})
$btnRefresh.Add_Click({ Refresh-Windows })
$btnDaemon.Add_Click({
    Save-Settings
    Invoke-WithEnvCheck { [void](Start-Job-Exe (Get-CommonArgs)) }
})
$btnScale.Add_Click({
    $t = $cmbWin.Text.Trim()
    if (-not $t) { [void][Windows.Forms.MessageBox]::Show('请先在「目标窗口」里选择或输入游戏窗口标题(先启动游戏并点「刷新」)。','npu-play 启动器','OK','Information'); return }
    Save-Settings
    $a = @('scale','--window',$t) + (Get-CommonArgs)
    Invoke-WithEnvCheck { [void](Start-Job-Exe $a) }.GetNewClosure()
})
$btnStop.Add_Click({
    foreach ($p in (Get-Running)) { try { Stop-Process -Id $p.Id -Force; Write-Log "已结束进程 PID $($p.Id)" } catch { Write-Log $_.Exception.Message } }
    Start-Sleep -Milliseconds 300; Update-State
})
$btnDoctor.Add_Click({
    $a = @('doctor'); if ($chkVerbose.Checked) { $a += '--verbose' }
    Invoke-WithEnvCheck { [void](Start-Job-Exe $a) }.GetNewClosure()
})
$btnPrep.Add_Click({
    $r = $txtRes.Text.Trim(); if (-not $r) { $r = '720p,900p' }
    $a = @('prepare-models','--res',$r); if ($chkVerbose.Checked) { $a += '--verbose' }
    Write-Log '预编译可能需要几十秒到数分钟, 请耐心等待输出...'
    Invoke-WithEnvCheck { [void](Start-Job-Exe $a) }.GetNewClosure()
})
$btnSetup.Add_Click({
    $a = @('doctor'); if ($chkVerbose.Checked) { $a += '--verbose' }
    Start-EnvSetup ({ [void](Start-Job-Exe $a) }.GetNewClosure())
})
$btnEnvChk.Add_Click({
    $code = Test-Environment
    $msg = switch ($code) { 0 {'环境就绪'} 10 {'缺少组件 (可点「安装/修复环境」)'} 13 {'平台不支持 (需 Windows 11 ARM64)'} default {"退出码 $code"} }
    Write-Log "== 检查结果: $msg =="
})
$btnList.Add_Click({ [void](Start-Job-Exe @('list-windows')) })
$btnCfg.Add_Click({
    $c = $null
    if ($txtExe.Text) { $c = Join-Path (Split-Path -Parent $txtExe.Text) 'config.toml' }
    if (-not ($c -and (Test-Path -LiteralPath $c))) { $c = Join-Path $script:Root 'config.toml' }
    if (Test-Path -LiteralPath $c) { Start-Process notepad.exe -ArgumentList ('"{0}"' -f $c) } else { Write-Log '未找到 config.toml。' }
})
$btnLog.Add_Click({
    $d = Join-Path $env:LOCALAPPDATA 'npu-play'
    $f = Join-Path $d 'npu-play.log'
    if (Test-Path -LiteralPath $f) { Start-Process notepad.exe -ArgumentList ('"{0}"' -f $f) }
    elseif (Test-Path -LiteralPath $d) { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $d) }
    else { Write-Log "日志尚未生成: $f" }
})
$btnDir.Add_Click({
    if ($txtExe.Text -and (Test-Path -LiteralPath $txtExe.Text)) { Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $txtExe.Text) }
    else { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $script:Root) }
})
# --- 性能测试与对比
$script:ResLoading = $false
function Refresh-ResOptions {
    if ($script:ResLoading) { return }
    $script:ResLoading = $true
    try {
        $o = $txtBOut.Text; $r = $txtBRender.Text
        $txtBOut.Items.Clear(); foreach ($x in (Get-OutputResOptions)) { [void]$txtBOut.Items.Add($x) }; $txtBOut.Text = $o
        $txtBRender.Items.Clear(); foreach ($x in (Get-RenderResOptions $o)) { [void]$txtBRender.Items.Add($x) }; $txtBRender.Text = $r
    } finally { $script:ResLoading = $false }
}
$txtBOut.Add_TextChanged({
    if ($script:ResLoading) { return }
    $script:ResLoading = $true
    try { $r = $txtBRender.Text; $txtBRender.Items.Clear(); foreach ($x in (Get-RenderResOptions $txtBOut.Text)) { [void]$txtBRender.Items.Add($x) }; $txtBRender.Text = $r } finally { $script:ResLoading = $false }
})
$btnBRefresh.Add_Click({ Refresh-BenchGames })
$btnBCal.Add_Click({ Invoke-AutoSrCalibration })
$btnBPack.Add_Click({
    try {
        $zip = Invoke-PackDiag ([Environment]::GetFolderPath('Desktop'))
        Write-Log ('已打包日志和最近的报告 (不含原始 CSV): ' + $zip)
        Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $zip)
    } catch { Write-Log ('打包失败: ' + $_.Exception.Message) }
})
$btnBSr.Add_Click({ try { Start-Process 'ms-settings:display-advancedgraphics' } catch { Write-Log '无法打开设置: 请手动打开 设置 > 系统 > 屏幕 > 图形。' } })
$btnBStop.Add_Click({
    if ($script:Counting) { $script:CountCancel = $true }
    if ($script:Suite) { $script:Suite.Aborted = $true }
    if ($script:BenchProc) {
        try { Stop-Process -Id $script:BenchProc.Id -Force } catch { }
        foreach ($p in (Get-Process -Name 'PresentMon*' -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $p.Id -Force } catch { } }
        Write-Log '已请求停止采集。'
    }
})
$lvRep.Add_ItemChecked({ param($s, $e) if (-not $script:CmpLoading) { $script:CmpSel[$e.Item.Tag.Dir] = $e.Item.Checked; Update-CmpSummary } })
$txtCFilter.Add_TextChanged({ $script:CmpFilter = $txtCFilter.Text; Refresh-Reports $false })
$lvRep.Add_DoubleClick({ if ($lvRep.SelectedItems.Count -gt 0) { Open-ReportHtml $lvRep.SelectedItems[0].Tag } })
$btnCRefresh.Add_Click({ Refresh-Reports $false })
$btnCDir.Add_Click({ New-Item -ItemType Directory -Force -Path $script:ReportsDir | Out-Null; Start-Process explorer.exe -ArgumentList ('"{0}"' -f $script:ReportsDir) })
$btnCLast.Add_Click({
    $f = Get-LastCompareFile
    if ($f) { try { Start-Process -FilePath $f.FullName } catch { Write-Log ('无法打开: ' + $_.Exception.Message) } }
    else { [void][Windows.Forms.MessageBox]::Show('还没有生成过对比报告。勾选 2 份以上报告, 点「对比所选」。', 'npu-play 启动器', 'OK', 'Information') }
})
$btnCOpen.Add_Click({
    $t = @(Get-CmpTargets)
    if ($t.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show('请先勾选或点选要打开的报告 (也可以双击一行)。', 'npu-play 启动器', 'OK', 'Information'); return }
    if ($t.Count -gt 4) { [void][Windows.Forms.MessageBox]::Show('一次最多打开 4 份报告, 请少选几份。', 'npu-play 启动器', 'OK', 'Information'); return }
    foreach ($r in $t) { Open-ReportHtml $r }
})
$btnCDel.Add_Click({
    $t = @(Get-CmpTargets)
    if ($t.Count -eq 0) { [void][Windows.Forms.MessageBox]::Show('请先勾选或点选要删除的报告。', 'npu-play 启动器', 'OK', 'Information'); return }
    if ([Windows.Forms.MessageBox]::Show(("确定删除这 {0} 份报告吗?`n会连同原始数据 (presentmon.csv) 一起删除, 无法恢复。" -f $t.Count), 'npu-play 启动器', 'YesNo', 'Warning') -ne 'Yes') { return }
    [void](Remove-ReportDirs @($t | ForEach-Object { $_.Dir }))
    Refresh-Reports $false
})
$btnCExport.Add_Click({
    $f = Get-LastCompareFile
    if (-not $f) { [void][Windows.Forms.MessageBox]::Show('还没有生成过对比报告。勾选 2 份以上报告, 点「对比所选」。', 'npu-play 启动器', 'OK', 'Information'); return }
    $dlg = New-Object Windows.Forms.SaveFileDialog
    $dlg.Filter = 'HTML 报告 (*.html)|*.html'; $dlg.FileName = $f.Name; $dlg.InitialDirectory = [Environment]::GetFolderPath('Desktop'); $dlg.Title = '导出最近一次对比报告 (单个 HTML 文件, 可直接发给别人)'
    if ($dlg.ShowDialog($form) -eq 'OK') {
        try { Copy-Item -LiteralPath $f.FullName -Destination $dlg.FileName -Force; Write-Log ('已导出: ' + $dlg.FileName); Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $dlg.FileName) }
        catch { Write-Log ('导出失败: ' + $_.Exception.Message) }
    }
    $dlg.Dispose()
})
$btnCGo.Add_Click({
    $c = @(Get-CmpChecked)
    if ($c.Count -lt 2) { return }
    $dirs = @(Sort-CmpReports $c | ForEach-Object { $_.Dir })
    Write-Log ('> 对比 {0} 份报告' -f $dirs.Count)
    [void](Start-BenchProc 'compare' @('-Action', 'Compare', '-Reports', ('"{0}"' -f ($dirs -join ','))))
})
$btnBStart.Add_Click({ [void](Begin-BenchCapture (Get-BenchModeKey) $false) })
$btnBAll.Add_Click({ Start-BenchSuite })

# --- 更新
$btnChkUp.Add_Click({ if (-not (Start-UpdateProc 'check' $false)) { } })
$btnUpL.Add_Click({
    $L = $script:UpInfo.launcher
    if ([Windows.Forms.MessageBox]::Show(("启动器 v{0} → v{1}`n来源: {2}`n`n{3}`n`n现在下载并升级吗?" -f $L.current, $L.latest, $L.source, $L.notes), 'npu-play 启动器', 'YesNo', 'Question') -eq 'Yes') {
        [void](Start-UpdateProc 'launcher' $false)
    }
})
$btnUpN.Add_Click({
    if ((Get-Running).Count -gt 0) { [void][Windows.Forms.MessageBox]::Show('npu-play 正在运行, 请先点「停止 npu-play」再升级。','npu-play 启动器','OK','Information'); return }
    $N = $script:UpInfo.npuplay
    $what = if ($N.installed) { "npu-play v$($N.current) → v$($N.latest)" } else { "安装 npu-play v$($N.latest)" }
    if ([Windows.Forms.MessageBox]::Show(("{0}`n来源: {1}`n`n新版本会并排安装在 <启动器目录>\npu-play\ 下, 不会删除旧版本; 旧版 config.toml 若有改动会另存为 config.toml.previous。`n`n{2}`n`n继续吗?" -f $what, $N.source, $N.notes), 'npu-play 启动器', 'YesNo', 'Question') -eq 'Yes') {
        [void](Start-UpdateProc 'npuplay' $false)
    }
})
$lblBadge.Add_Click({ Select-Tab 3; $pageTool.ScrollControlIntoView($cardVer) })

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
    Read-NewLog
    Update-BenchProgress
    if ($script:SetupProc -and $script:SetupProc.HasExited) { Complete-EnvSetup }
    elseif ($script:UpProc -and $script:UpProc.HasExited) { Complete-UpdateProc }
    elseif ($script:BenchProc -and $script:BenchProc.HasExited) { Complete-Bench }
    else { Update-State }
})
$timer.Start()

$form.Add_HandleCreated({
    try { $v = 1; [void][NpuPlay.Native]::DwmSetWindowAttribute($form.Handle, 20, [ref]$v, 4) } catch { }
})
$form.Add_Shown({
    if ($chkAutoUpd.Checked -and -not $SelfTest -and -not $Screenshot) { [void](Start-UpdateProc 'check' $true) }
})
$form.Add_FormClosing({
    param($sender, $e)
    Save-Settings
    Restore-BenchEnv
    if (-not $script:ClosingForUpdate) {
        $run = Get-Running
        if ($run.Count -gt 0) {
            $r = [Windows.Forms.MessageBox]::Show("npu-play 仍在运行。`n是=同时停止 npu-play 并退出启动器`n否=仅关闭启动器, 让 npu-play 继续运行", 'npu-play 启动器', 'YesNoCancel', 'Question')
            if ($r -eq 'Cancel') { $e.Cancel = $true; return }
            if ($r -eq 'Yes') { foreach ($p in $run) { try { Stop-Process -Id $p.Id -Force } catch { } } }
        }
    }
    $timer.Stop()
})

Refresh-ResOptions
Update-AutoSrLabel
Refresh-Reports $true
Update-State
Refresh-Windows
Refresh-BenchGames

# 仅供截图 / 自检: 生成几份演示报告 (只含列表需要的字段)
function New-DemoReports([string]$dir) {
    $defs = @(
        @('native',  '原生 (Native)',        '1920x1080', '1920x1080', 39.7, 19.5, 'MadMax.exe', '2026-12-21T10:00:00'),
        @('autosr',  'Auto SR (系统自带)',   '1280x720',  '1920x1080', 51.8, 30.2, 'MadMax.exe', '2026-12-21T10:05:00'),
        @('npuplay', 'npu-play (NPU 超分)',  '1280x720',  '1920x1080', 37.4, 15.5, 'MadMax.exe', '2026-12-21T10:10:00'),
        @('native',  '原生 (Native)',        '1920x1080', '1920x1080', 60.0, 55.0, 'Other.exe',  '2026-12-20T09:00:00'))
    $n = 0
    foreach ($d in $defs) {
        $n++
        $sub = Join-Path $dir ('demo-{0}-{1}' -f $n, $d[0]); New-Item -ItemType Directory -Force -Path $sub | Out-Null
        $o = [ordered]@{ created = $d[7]; mode = $d[0]; modeLabel = $d[1]; label = $d[1]; game = [ordered]@{ process = $d[6] }; renderRes = $d[2]; outputRes = $d[3]; primary = [ordered]@{ displayedFps = $d[4]; low1 = $d[5] } }
        $o | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $sub 'report.json') -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $sub 'report.html') -Value '<html></html>' -Encoding UTF8
    }
}

if ($Screenshot) {
    # 仅用于验证外观: 填入演示数据后截图
    $script:ReportsDir = Join-Path $env:TEMP 'npu-play-shot-reports'
    if (Test-Path -LiteralPath $script:ReportsDir) { Remove-Item -LiteralPath $script:ReportsDir -Recurse -Force }
    New-DemoReports $script:ReportsDir
    Refresh-Reports $true
    $demo = '{"launcher":{"current":"1.0.0","latest":"1.1.0","tag":"v1.1.0","available":true,"source":"github.com/szhuamao/NPU-Play-Launcher","notes":"","error":""},"npuplay":{"installed":true,"current":"1.0.1","latest":"1.0.1","tag":"v1.0.1","available":false,"source":"github.com/AKMessi/npu-game-upscaler","notes":"","error":""}}' | ConvertFrom-Json
    Show-UpdateInfo $demo $true
    Write-Log '> npu-play.exe doctor'
    Write-Log '[PASS] 模型预设 READY'
    Write-Log '警告: QNN 初始化失败'
    $form.TopMost = $true; $form.Show(); $form.Activate(); if ($env:NPU_SHOT_TAB) { Select-Tab ([int]$env:NPU_SHOT_TAB) }
    $end = (Get-Date).AddMilliseconds(1200); while ((Get-Date) -lt $end) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 30 }
    $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($form.Location, [Drawing.Point]::Empty, $form.Size)
    $g.Dispose(); $bmp.Save($Screenshot, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    $timer.Stop(); $form.Close()
    Remove-Item -LiteralPath $script:ReportsDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Output "screenshot: $Screenshot  ($($form.Width)x$($form.Height))"
    exit 0
}

if ($SelfTest) {
    # 自检: 用一个假的 "exe" (cmd 脚本) 验证 命令构造 -> 隐藏运行 -> 日志回显
    $fake = Join-Path $env:TEMP 'npu-play-fake.cmd'
    Set-Content -LiteralPath $fake -Value '@echo off&echo ARGS: %*&echo OK-LINE-2' -Encoding ASCII
    $txtExe.Text = $fake
    $cmbWin.Text = 'Mad Max'
    [void](Start-Job-Exe (@('scale','--window','Mad Max') + (Get-CommonArgs)))
    $deadline = (Get-Date).AddSeconds(8)
    while ((Get-Date) -lt $deadline -and $txtLog.Text -notmatch 'OK-LINE-2') { Start-Sleep -Milliseconds 200; Read-NewLog }
    $form.CreateControl()
    $out = $txtLog.Text
    Remove-Item -LiteralPath $fake -ErrorAction SilentlyContinue
    Write-Output $out
    # 环境检查 / 安装流程 (非 ARM64 机器上应得到 13 且不会提权或安装任何东西)
    $chkAutoEnv.Checked = $true
    $code = Test-Environment
    Write-Output ("Test-Environment exit code = $code")
    $ran = $false
    Invoke-WithEnvCheck { $script:ran = $true }
    $ran2 = $script:ran
    Start-EnvSetup $null
    $deadline = (Get-Date).AddSeconds(60)
    while ($script:SetupProc -and -not $script:SetupProc.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    Complete-EnvSetup
    Write-Output $txtLog.Text.Substring($txtLog.Text.LastIndexOf('[STEP]'))
    $envOk = ($code -in 0,10,13) -and $ran2 -and ($null -eq $script:SetupProc)
    if (-not $envOk) { Write-Output 'ENV FLOW FAIL'; Write-Output 'SELFTEST FAIL'; exit 1 }
    # 自检产生的报告一律放临时目录, 不碰用户真实的报告
    $script:ReportsDir = Join-Path $env:TEMP 'npu-play-selftest-reports'
    if (Test-Path -LiteralPath $script:ReportsDir) { Remove-Item -LiteralPath $script:ReportsDir -Recurse -Force }
    # 性能测试: 控件存在 + 离线自检 (合成数据 -> 三种方式报告 -> 对比)
    if (-not ($btnBStart -and $btnBAll -and $btnCGo -and $lvRep -and $cmbBMode.Items.Count -eq 3 -and $script:TabPages.Count -eq 4)) { Write-Output 'BENCH UI FAIL'; Write-Output 'SELFTEST FAIL'; exit 1 }
    $bo = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:BenchPs1 -Action Selftest 2>&1 | Out-String)
    if ($bo -notmatch 'SELFTEST PASS') { Write-Output $bo; Write-Output 'BENCH SELFTEST FAIL'; Write-Output 'SELFTEST FAIL'; exit 1 }
    Write-Output 'BENCH SELFTEST PASS'
    # 「报告对比」页: 演示报告 -> 列表 / 默认勾选 / 排序 / 不一致提示
    New-DemoReports $script:ReportsDir
    Refresh-Reports $true
    $c1 = ($lvRep.Items.Count -eq 4) -and ($script:CmpChecked -eq 3) -and ($lblCSum.Text -match '基准: 原生') -and ($lblCSum.Text -notmatch '⚠')
    $c2 = (@(Sort-CmpReports (Get-CmpChecked))[0].Mode -eq 'native')
    $lvRep.Items[3].Checked = $true
    $script:CmpSel[$lvRep.Items[3].Tag.Dir] = $true   # 自检时事件不触发, 手动同步勾选状态
    Update-CmpSummary   # 自检时窗口句柄未创建, ItemChecked 事件不会触发, 手动刷新
    $c3 = ($script:CmpChecked -eq 4) -and ($lblCSum.Text -match '游戏不一致')
    Refresh-Reports $false
    $c4 = ($script:CmpChecked -eq 4)
    if (-not ($c1 -and $c2 -and $c3 -and $c4)) { Write-Output ("CMP TAB FAIL: $c1 $c2 $c3 $c4 | " + $lblCSum.Text); Write-Output 'SELFTEST FAIL'; exit 1 }
    Write-Output 'CMP TAB PASS'
    # 进度 / 续测 / 预检 / 筛选 / 删除
    $g1 = Get-BenchProgress 5 10 60; $g2 = Get-BenchProgress 30 10 60; $g3 = Get-BenchProgress 200 10 60
    $pOk = ($g1.Text -match '^预热') -and ($g2.Text -match '^采集 20/60') -and ($g3.Text -match '整理') -and ($g3.Frac -le 0.98)
    $demo = @(Get-ReportList)
    $dn = $demo | Where-Object { $_.Mode -eq 'native' } | Select-Object -First 1
    $ls = @{ game = $dn.Game; done = @('native'); reports = @($dn.Dir) }
    $ri = Get-ResumeInfo $ls $dn.Game
    $rOk = $ri -and ($ri.Left -join ',') -eq 'autosr,npuplay' -and $null -eq (Get-ResumeInfo $ls 'other.exe') -and $null -eq (Get-ResumeInfo @{ game = $dn.Game; done = @('native'); reports = @('Z:\nope') } $dn.Game)
    $txtBOut.Text = '1920x1080'; $txtBRender.Text = '2560x1440'; $cmbBGame.Text = 'definitely-not-running.exe  |  x'
    $pc = Get-BenchPrecheck 'autosr' $false
    $cOk = ($pc.Errors.Count -ge 1) -and ($pc.Warns | Where-Object { $_ -match '不小于输出' })
    $script:CmpFilter = 'native'; Refresh-Reports $false
    $fOk = ($lvRep.Items.Count -ge 1) -and ($lvRep.Items.Count -lt $demo.Count) -and ($script:CmpChecked -eq 4)
    $script:CmpFilter = ''; Refresh-Reports $false
    $delDir = $demo[0].Dir; $n0 = Remove-ReportDirs @($delDir, (Join-Path $env:TEMP 'x-not-in-reports'))
    $dOk = ($n0 -eq 1) -and -not (Test-Path -LiteralPath $delDir)
    Refresh-Reports $true
    if (-not ($pOk -and $rOk -and $cOk -and $fOk -and $dOk)) { Write-Output ("NEW FEATURES FAIL: progress=$pOk resume=$rOk precheck=$cOk filter=$fOk delete=$dOk"); Write-Output 'SELFTEST FAIL'; exit 1 }
    $stx = Get-ModeStepText 'autosr' 'H`n' '是 = 开始'
    if (-not ($chkBShot -and $stx -match '2560x1440' -and $stx -match '自动截取游戏画面' -and $stx -match '是 = 开始')) { Write-Output ('STEP TEXT FAIL: ' + $stx); Write-Output 'SELFTEST FAIL'; exit 1 }
    Write-Output 'NEW FEATURES PASS'
    Remove-Item -LiteralPath $script:ReportsDir -Recurse -Force -ErrorAction SilentlyContinue
    if ($env:NPU_SUITE_SELFTEST_GAME) {
        # 一键测试流程 (需要一个正在出帧的真实进程; 弹窗自动应答, 不会打开浏览器)
        $env:NPU_SUITE_AUTOYES = '1'
        $fake2 = Join-Path $env:TEMP 'npu-play-fake.cmd'
        Set-Content -LiteralPath $fake2 -Value '@echo off' -Encoding ASCII
        $txtExe.Text = $fake2
        $cmbBGame.Text = $env:NPU_SUITE_SELFTEST_GAME + '  |  suite-test'
        $numBSec.Value = 10; $numBWarm.Value = 2; $numBCount.Value = 0; $chkBDesk.Checked = $false; $chkCompare.Checked = $false
        $mark = $txtLog.TextLength
        Start-BenchSuite
        $deadline = (Get-Date).AddSeconds(300)
        while ($script:Suite -and (Get-Date) -lt $deadline) {
            if ($script:BenchProc -and $script:BenchProc.HasExited) { Complete-Bench }
            [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 300
            Read-NewLog
        }
        Write-Output $txtLog.Text.Substring($mark)
        Write-Output ('SUITE LEFTOVER: ' + [bool]$script:Suite)
        Remove-Item Env:NPU_SUITE_AUTOYES -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $fake2 -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:ReportsDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    # 更新检查流程 (需要网络; 网络不可达只提示, 不判失败)
    [void](Start-UpdateProc 'check' $false)
    $deadline = (Get-Date).AddSeconds(90)
    while ($script:UpProc -and -not $script:UpProc.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
    if ($script:UpProc) { Complete-UpdateProc }
    Write-Output ('UPDATE LABELS: [{0}] [{1}]' -f $lblVerL.Text, $lblVerN.Text)
    if ($out -match 'ARGS: scale --window "Mad Max" --preset npu-sharp --rcas 0\.35 --fit aspect --no-temporal' -and $out -match 'OK-LINE-2') { Write-Output 'SELFTEST PASS'; exit 0 }
    Write-Output 'SELFTEST FAIL'; exit 1
}

[void]$form.ShowDialog()
