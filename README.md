# NPU Play Launcher

Windows 11 ARM64（骁龙 X）上 [npu-play](https://github.com/AKMessi/npu-game-upscaler)（NPU 游戏超分）的图形化快速启动器，带环境安装与自动升级。界面配色参考 QAI AppBuilder。

## 功能
- **快速启动**：选择预设 / RCAS 锐化 / 适配方式，一键启动热键守护或缩放选中窗口；封装 `npu-play.exe` 命令行，不改动其本身。
- **环境检查 / 安装**（`npu-play-setup.ps1`）：检查并安装 Windows App Runtime 2 与 Windows ML QNN 执行提供程序（经 Windows Update），检查 NPU 驱动；运行前自动检查，缺失时询问是否安装（自动 UAC 提权）。
- **性能测试与对比**（`npu-play-bench.ps1`，启动器里的「性能测试与对比」卡片）：三种方式各自独立采集、各自生成性能报告，再任选几份做对比。
  - **一键测试**：选好游戏后点「一键测试 3 种方式并对比」，按 原生 → Auto SR → npu-play 的顺序逐个采集（每步前会提示该步要做的游戏设置，可跳过 / 终止；npu-play 由启动器自动启动和停止），最后自动生成对比报告。也可以用「仅采集所选方式」单独跑某一种。
  - **原生**：游戏直接用输出分辨率渲染，不开超分。
  - **Auto SR**：游戏用较低分辨率渲染，由 Windows 自带「自动超分辨率」放大。开关在 Windows 里（设置 > 系统 > 屏幕 > 图形，卡片里有「Auto SR 设置」快捷入口），本工具无法替你打开或确认，采集前会提示。
  - **npu-play**：游戏用较低分辨率渲染，由 npu-play 用 Hexagon NPU 放大；采集时若 npu-play 没运行，会按你选的游戏窗口自动启动缩放。
  - 指标：显示 / 提交帧率、1% Low / 0.1% Low、帧时间 avg/P95/P99/最大、卡顿帧占比、未显示帧占比、提交→显示延迟，以及 GPU 3D / NPU / CPU 占用率。npu-play 方式的主指标取 `npu-play.exe` 叠加层的出帧（你实际看到的画面），同时记录游戏自身渲染帧率。
  - 帧数据来自 [Intel PresentMon](https://github.com/GameTechDev/PresentMon)（首次采集时按固定 SHA-256 从其官方 Release 下载到 `%LOCALAPPDATA%\npu-play-launcher\tools`；目前官方只发布 x64 版，在 ARM64 上经仿真运行）。需要管理员权限时会自动弹 UAC。
  - 报告保存在 `%LOCALAPPDATA%\npu-play-launcher\reports\<时间>-<方式>-<游戏>\`（`report.json` / `report.md` / `report.html` 与原始 `presentmon.csv`）；在「报告对比」页勾选 2 份以上，点「对比所选」，生成带增减百分比和条形图的对比页（基准默认取第一个「原生」报告；游戏或输出分辨率不一致会在页内提示）。该页还可打开 / 删除所选报告、打开最近一次对比和报告目录。对比时会提示游戏 / 输出分辨率 / 系统 / 电源模式不一致。
  - 命令行：`npu-play-bench.ps1 -Action Capture -Mode native|autosr|npuplay -Game xxx.exe -Seconds 60`、`-Action Analyze -Csv <PresentMon.csv> ...`、`-Action Compare -Reports a,b,c`、`-Action Selftest`（离线自检）。
- **升级**（`npu-play-update.ps1`）：
  - 升级启动器自身：从本仓库最新 Release 下载并就地替换（旧文件备份在 `%LOCALAPPDATA%\npu-play-launcher\backup`，失败自动回滚），完成后自动重启。
  - 升级 / 安装 npu-play 本体：从上游 `AKMessi/npu-game-upscaler` 最新 Release 下载 `win-arm64` 包，校验 SHA-256，并排安装到 `<启动器目录>\npu-play\npu-play-vX.Y.Z-win-arm64`，不删除旧版本；旧版 `config.toml` 有改动会另存为 `config.toml.previous`。
  - 启动时自动检查更新（可关闭）。更新源按顺序：`github.com/szhuamao/NPU-Play-Launcher`、`github.qualcomm.com/zzhuang/NPU-Play-Launcher`，取版本最高者。优先使用 `gh` CLI（已登录时可访问私有仓库），否则匿名访问 GitHub API（仓库需为公开）。

## 使用
1. 下载 Release 里的 `NPU-Play-Launcher-vX.Y.Z.zip`，解压到任意目录。
2. 双击 `npu-play-launcher.bat`。
3. 还没有 npu-play？点「版本与升级」卡片里的「安装 npu-play」。
4. 首次使用点「安装/修复环境」，再点「环境检测」。

> npu-play 仅支持 Windows 11 ARM64 + 骁龙 X；在 x64 机器上启动器可以打开，但无法运行 npu-play。

## 开发 / 发布
```
scripts\release\upload_github.bat   "commit message"    # 推送代码到 github.com/szhuamao
scripts\release\upload_qualcomm.bat "commit message"    # 推送代码到 github.qualcomm.com/zzhuang
scripts\release\publish_github.bat                       # 打包 + tag + Release（tag 取自 VERSION 文件）
scripts\release\publish_qualcomm.bat
```
发布新版本：修改 `VERSION` → 提交 → 运行 `publish_*.bat`。设置环境变量 `NOPAUSE=1` 可免交互。

自检：`powershell -File npu-play-launcher.ps1 -SelfTest`；界面截图：`-Screenshot out.png`。

## 许可
MIT（见 LICENSE）。npu-play 本体版权归其作者所有。
