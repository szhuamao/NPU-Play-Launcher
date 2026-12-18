<#
.SYNOPSIS
  npu-play 启动器 升级脚本: 检查更新 / 升级启动器自身 / 升级(或安装) npu-play 本体

.DESCRIPTION
  Action:
    Check     检查两处更新, 结果写入 -OutFile (JSON)
    Launcher  下载最新启动器发布包并解压到暂存目录, 输出 [STAGED] <目录>
    NpuPlay   下载 npu-play 上游最新 win-arm64 发布包, 校验 SHA-256 后并排安装到
              <InstallDir>\npu-play-vX.Y.Z-win-arm64, 输出 [INSTALLED] <exe>
    Apply     (由暂存目录里的新脚本运行) 等待启动器退出, 备份并覆盖程序文件, 再重新启动

  启动器更新源 (按顺序, 取版本最高者):
    github.com/szhuamao/NPU-Play-Launcher
    github.qualcomm.com/zzhuang/NPU-Play-Launcher
  npu-play 上游:  github.com/AKMessi/npu-game-upscaler
  优先使用 gh CLI (已登录时可访问私有仓库), 否则匿名访问 GitHub REST API。

  日志最后一行固定为 "[RESULT] <退出码>"  (0 成功, 1 失败, 2 无可用更新)
#>
[CmdletBinding()]
param(
    [ValidateSet('Check','Launcher','NpuPlay','Apply')][string]$Action = 'Check',
    [string]$Root = '',
    [string]$Exe = '',
    [string]$InstallDir = '',
    [string]$OutFile = '',
    [string]$LogFile = '',
    [string]$Staging = '',
    [int]$WaitPid = 0,
    [switch]$Relaunch
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }   # gh 输出为 UTF-8, 避免中文发布说明乱码
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13 } catch {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
}
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$DataDir = Join-Path $env:LOCALAPPDATA 'npu-play-launcher'
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
if (-not $LogFile) { $LogFile = Join-Path $DataDir ('update-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff')) }
if (-not $InstallDir) { $InstallDir = Join-Path $Root 'npu-play' }

# 更新源 (host, owner/repo)
$LauncherSources = @(
    @{ Host = 'github.com';          Repo = 'szhuamao/NPU-Play-Launcher' },
    @{ Host = 'github.qualcomm.com'; Repo = 'zzhuang/NPU-Play-Launcher' }
)
$UpstreamSource = @{ Host = 'github.com'; Repo = 'AKMessi/npu-game-upscaler' }

function Log([string]$m) {
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
}
function Finish([int]$code) {
    try { Add-Content -LiteralPath $LogFile -Value "[RESULT] $code" -Encoding UTF8 } catch { }
    Write-Host "[RESULT] $code"
    exit $code
}

# ------------------------------------------------------------ 版本 / 网络
function ConvertTo-Ver([string]$s) {
    if (-not $s) { return $null }
    $m = [regex]::Match($s, '(\d+(?:\.\d+){1,3})')
    if (-not $m.Success) { return $null }
    try { return [version]$m.Groups[1].Value } catch { return $null }
}
function Get-LauncherVersion {
    $f = Join-Path $Root 'VERSION'
    if (Test-Path -LiteralPath $f) { $v = (Get-Content -LiteralPath $f -Raw).Trim(); if (ConvertTo-Ver $v) { return $v } }
    return '0.0.0'
}
# 从 exe 所在目录名 (npu-play-v1.0.1-win-arm64) 或 npu-play.version 推断 npu-play 版本
function Get-NpuPlayVersion([string]$exe) {
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { return '' }
    $dir = Split-Path -Parent $exe
    $vf = Join-Path $dir 'npu-play.version'
    if (Test-Path -LiteralPath $vf) { $v = (Get-Content -LiteralPath $vf -Raw).Trim(); if (ConvertTo-Ver $v) { return $v } }
    for ($i = 0; $i -lt 3 -and $dir; $i++) {
        $m = [regex]::Match((Split-Path -Leaf $dir), '^npu-play-v?(\d+(?:\.\d+){1,3})')
        if ($m.Success) { return $m.Groups[1].Value }
        $dir = Split-Path -Parent $dir
    }
    return ''
}
function Test-Gh { [bool](Get-Command gh -ErrorAction SilentlyContinue) }

# 取最新正式发布; 失败返回 $null (错误写入 $script:LastError)
function Get-LatestRelease($src) {
    $script:LastError = ''
    $h = $src.Host; $r = $src.Repo
    if (Test-Gh) {
        try {
            $env:GH_HOST = $h
            $json = & gh api "repos/$r/releases/latest" 2>&1
            if ($LASTEXITCODE -eq 0) { return ($json -join "`n") | ConvertFrom-Json }
            $script:LastError = ($json -join ' ')
        } catch { $script:LastError = $_.Exception.Message }
        finally { Remove-Item Env:\GH_HOST -ErrorAction SilentlyContinue }
    }
    $base = if ($h -eq 'github.com') { 'https://api.github.com' } else { "https://$h/api/v3" }
    try {
        return Invoke-RestMethod -UseBasicParsing -TimeoutSec 15 -Uri "$base/repos/$r/releases/latest" `
            -Headers @{ 'User-Agent' = 'npu-play-launcher'; 'Accept' = 'application/vnd.github+json' }
    } catch {
        $msg = $_.Exception.Message
        if ($script:LastError) { $msg = "gh: $($script:LastError) / REST: $msg" }
        $script:LastError = $msg
        return $null
    }
}
function Save-Asset($src, $rel, $asset, [string]$destDir) {
    New-Item -ItemType Directory -Force -Path $destDir | Out-Null
    $dest = Join-Path $destDir $asset.name
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
    if (Test-Gh) {
        try {
            $env:GH_HOST = $src.Host
            $o = & gh release download $rel.tag_name --repo $src.Repo --pattern $asset.name --dir $destDir --clobber 2>&1
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $dest)) { return $dest }
            Log ("gh 下载失败, 改用直接下载: " + ($o -join ' '))
        } catch { Log ("gh 下载异常: " + $_.Exception.Message) }
        finally { Remove-Item Env:\GH_HOST -ErrorAction SilentlyContinue }
    }
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 600 -Uri $asset.browser_download_url -OutFile $dest `
        -Headers @{ 'User-Agent' = 'npu-play-launcher' }
    return $dest
}
function Test-AssetHash($asset, [string]$file, $src, $rel) {
    $want = ''
    if ($asset.digest -and "$($asset.digest)" -match '^sha256:([0-9a-fA-F]{64})$') { $want = $Matches[1] }
    if (-not $want) {
        $sums = @($rel.assets | Where-Object { $_.name -match 'SHA256SUMS' }) | Select-Object -First 1
        if ($sums) {
            try {
                $p = Save-Asset $src $rel $sums (Join-Path $env:TEMP 'npu-play-sums')
                $mm = [regex]::Match((Get-Content -LiteralPath $p -Raw), '([0-9a-fA-F]{64})\s+\*?' + [regex]::Escape($asset.name))
                if ($mm.Success) { $want = $mm.Groups[1].Value }
            } catch { }
        }
    }
    if (-not $want) { Log '发布页未提供 SHA-256, 跳过校验。'; return $true }
    $got = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    if ($got -ieq $want) { Log "SHA-256 校验通过: $got"; return $true }
    Log "SHA-256 不匹配! 期望 $want, 实际 $got"
    return $false
}
function Expand-ToTemp([string]$zip, [string]$name) {
    $dir = Join-Path $env:TEMP ('npu-play-' + $name + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
    return $dir
}
function Short-Notes($rel) {
    $b = ([string]$rel.body).TrimStart([char]0xFEFF)
    if ($b.Length -gt 600) { $b = $b.Substring(0, 600) + '...' }
    return $b
}

# ------------------------------------------------------------ Check
function Invoke-Check {
    $cur = Get-LauncherVersion
    $res = [ordered]@{ checkedAt = (Get-Date).ToString('s'); launcher = $null; npuplay = $null }

    # 启动器
    $L = [ordered]@{ current = $cur; latest = ''; tag = ''; available = $false; source = ''; notes = ''; error = '' }
    $best = $null; $errs = @()
    foreach ($s in $LauncherSources) {
        Log ("检查启动器更新: {0}/{1}" -f $s.Host, $s.Repo)
        $rel = Get-LatestRelease $s
        if (-not $rel) { $errs += ("{0}: {1}" -f $s.Host, $script:LastError); Log ("  失败: " + $script:LastError); continue }
        $v = ConvertTo-Ver $rel.tag_name
        Log ("  最新: {0}" -f $rel.tag_name)
        if ($v -and (-not $best -or $v -gt $best.v)) { $best = @{ v = $v; rel = $rel; src = $s } }
    }
    if ($best) {
        $L.latest = $best.v.ToString(); $L.tag = $best.rel.tag_name; $L.source = "$($best.src.Host)/$($best.src.Repo)"
        $L.notes = Short-Notes $best.rel
        $cv = ConvertTo-Ver $cur
        $L.available = [bool]($cv -and $best.v -gt $cv)
    } else { $L.error = ($errs -join ' | ') }
    $res.launcher = $L

    # npu-play 本体
    $installed = [bool]($Exe -and (Test-Path -LiteralPath $Exe))
    $ncur = Get-NpuPlayVersion $Exe
    $N = [ordered]@{ installed = $installed; current = $ncur; latest = ''; tag = ''; available = $false; source = ("{0}/{1}" -f $UpstreamSource.Host, $UpstreamSource.Repo); notes = ''; error = '' }
    Log ("检查 npu-play 上游: {0}" -f $N.source)
    $rel = Get-LatestRelease $UpstreamSource
    if ($rel) {
        $v = ConvertTo-Ver $rel.tag_name
        Log ("  最新: {0}" -f $rel.tag_name)
        $N.latest = if ($v) { $v.ToString() } else { $rel.tag_name }; $N.tag = $rel.tag_name; $N.notes = Short-Notes $rel
        $cv = ConvertTo-Ver $ncur
        $N.available = if (-not $installed) { $true } elseif ($cv -and $v) { [bool]($v -gt $cv) } else { $false }
    } else { $N.error = $script:LastError; Log ("  失败: " + $script:LastError) }
    $res.npuplay = $N

    $json = $res | ConvertTo-Json -Depth 5
    if ($OutFile) { Set-Content -LiteralPath $OutFile -Value $json -Encoding UTF8 }
    Log ("启动器: 当前 {0}, 最新 {1}, 可更新={2}" -f $L.current, $L.latest, $L.available)
    Log ("npu-play: 当前 {0}, 最新 {1}, 可更新={2}" -f $N.current, $N.latest, $N.available)
    if ($L.error -and $N.error) { Log '两处更新源均无法访问 (网络/认证问题)。'; Finish 1 }
    Finish 0
}

# ------------------------------------------------------------ Launcher: 下载 + 暂存
function Invoke-Launcher {
    $cur = ConvertTo-Ver (Get-LauncherVersion)
    $best = $null
    foreach ($s in $LauncherSources) {
        Log ("查询: {0}/{1}" -f $s.Host, $s.Repo)
        $rel = Get-LatestRelease $s
        if (-not $rel) { Log ("  失败: " + $script:LastError); continue }
        $v = ConvertTo-Ver $rel.tag_name
        if ($v -and (-not $best -or $v -gt $best.v)) { $best = @{ v = $v; rel = $rel; src = $s } }
    }
    if (-not $best) { Log '无法获取启动器发布信息。'; Finish 1 }
    if ($cur -and $best.v -le $cur) { Log ("已是最新 ({0})。" -f $cur); Finish 2 }
    $asset = @($best.rel.assets | Where-Object { $_.name -match '^NPU-Play-Launcher.*\.zip$' }) | Select-Object -First 1
    if (-not $asset) { Log '发布页没有 NPU-Play-Launcher*.zip 资源。'; Finish 1 }
    Log ("下载 {0} ({1:N0} KB) 来自 {2}" -f $asset.name, ($asset.size / 1KB), $best.src.Host)
    $tmp = Join-Path $env:TEMP 'npu-play-launcher-dl'
    $zip = Save-Asset $best.src $best.rel $asset $tmp
    if (-not (Test-AssetHash $asset $zip $best.src $best.rel)) { Finish 1 }
    $ex = Expand-ToTemp $zip 'launcher'
    $f = Get-ChildItem -LiteralPath $ex -Filter 'npu-play-launcher.ps1' -Recurse -Depth 2 | Select-Object -First 1
    if (-not $f) { Log '更新包内容不完整 (缺少 npu-play-launcher.ps1)。'; Finish 1 }
    Log ("[STAGED] " + $f.DirectoryName)
    Finish 0
}

# ------------------------------------------------------------ NpuPlay: 并排安装
function Invoke-NpuPlay {
    $rel = Get-LatestRelease $UpstreamSource
    if (-not $rel) { Log ("无法获取 npu-play 发布信息: " + $script:LastError); Finish 1 }
    $asset = @($rel.assets | Where-Object { $_.name -match '^npu-play-.*win-arm64\.zip$' }) | Select-Object -First 1
    if (-not $asset) { Log '发布页没有 npu-play-*-win-arm64.zip 资源。'; Finish 1 }
    $ver = ConvertTo-Ver $rel.tag_name
    $dirName = if ($ver) { 'npu-play-v{0}-win-arm64' -f $ver } else { [IO.Path]::GetFileNameWithoutExtension($asset.name) }
    $target = Join-Path $InstallDir $dirName
    $oldExe = $Exe
    if ((Test-Path -LiteralPath (Join-Path $target 'npu-play.exe')) ) {
        Log "目标版本已存在: $target"
        Log ("[INSTALLED] " + (Join-Path $target 'npu-play.exe')); Finish 0
    }
    Log ("下载 {0} ({1:N0} KB)" -f $asset.name, ($asset.size / 1KB))
    $zip = Save-Asset $UpstreamSource $rel $asset (Join-Path $env:TEMP 'npu-play-dl')
    if (-not (Test-AssetHash $asset $zip $UpstreamSource $rel)) { Finish 1 }
    $ex = Expand-ToTemp $zip 'app'
    $exeF = Get-ChildItem -LiteralPath $ex -Filter 'npu-play.exe' -Recurse -Depth 3 | Select-Object -First 1
    if (-not $exeF) { Log '压缩包里没有 npu-play.exe。'; Finish 1 }
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    Move-Item -LiteralPath $exeF.DirectoryName -Destination $target
    Set-Content -LiteralPath (Join-Path $target 'npu-play.version') -Value ([string]$ver) -Encoding ASCII
    Log "已安装到: $target"
    # 保留用户改过的 config.toml
    if ($oldExe -and (Test-Path -LiteralPath $oldExe)) {
        $oc = Join-Path (Split-Path -Parent $oldExe) 'config.toml'
        $nc = Join-Path $target 'config.toml'
        if ((Test-Path -LiteralPath $oc) -and (Test-Path -LiteralPath $nc) -and
            ((Get-FileHash -LiteralPath $oc).Hash -ne (Get-FileHash -LiteralPath $nc).Hash)) {
            Copy-Item -LiteralPath $oc -Destination (Join-Path $target 'config.toml.previous') -Force
            Log '旧版 config.toml 与新版不同: 已保存为 config.toml.previous (新版使用默认配置, 需要的话请手动合并)。'
        }
    }
    Remove-Item -LiteralPath $ex -Recurse -Force -ErrorAction SilentlyContinue
    Log ("[INSTALLED] " + (Join-Path $target 'npu-play.exe'))
    Finish 0
}

# ------------------------------------------------------------ Apply: 覆盖启动器文件 (由暂存目录中的新脚本运行)
function Invoke-Apply {
    if (-not $Staging -or -not (Test-Path -LiteralPath $Staging)) { Log '缺少暂存目录。'; Finish 1 }
    if (-not (Test-Path -LiteralPath (Join-Path $Staging 'npu-play-launcher.ps1'))) { Log '暂存目录不完整。'; Finish 1 }
    if ($WaitPid -gt 0) {
        Log "等待启动器 (PID $WaitPid) 退出..."
        try { Wait-Process -Id $WaitPid -Timeout 30 -ErrorAction SilentlyContinue } catch { }
    }
    $oldV = (Get-Content -LiteralPath (Join-Path $Root 'VERSION') -ErrorAction SilentlyContinue | Select-Object -First 1)
    $backup = Join-Path $DataDir ('backup\launcher-{0}-{1}' -f $oldV, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    $files = @(Get-ChildItem -LiteralPath $Staging -File -Recurse)
    $done = @()
    try {
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($Staging.TrimEnd('\').Length + 1)
            $dst = Join-Path $Root $rel
            if (Test-Path -LiteralPath $dst) {
                $b = Join-Path $backup $rel
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $b) | Out-Null
                Copy-Item -LiteralPath $dst -Destination $b -Force
            }
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
            Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
            $done += $rel
        }
        Log ("已更新 {0} 个文件 (旧文件备份在 {1})" -f $done.Count, $backup)
    } catch {
        Log ("覆盖失败: " + $_.Exception.Message + " —— 正在回滚")
        foreach ($rel in $done) {
            $b = Join-Path $backup $rel
            if (Test-Path -LiteralPath $b) { Copy-Item -LiteralPath $b -Destination (Join-Path $Root $rel) -Force }
        }
        if ($Relaunch) { Start-Process -FilePath (Join-Path $Root 'npu-play-launcher.bat') -WorkingDirectory $Root }
        Finish 1
    }
    if ($Relaunch) { Start-Process -FilePath (Join-Path $Root 'npu-play-launcher.bat') -WorkingDirectory $Root }
    Finish 0
}

try {
    switch ($Action) {
        'Check'    { Invoke-Check }
        'Launcher' { Invoke-Launcher }
        'NpuPlay'  { Invoke-NpuPlay }
        'Apply'    { Invoke-Apply }
    }
} catch {
    Log ("错误: " + $_.Exception.Message + " @ " + $_.InvocationInfo.PositionMessage)
    Finish 1
}
