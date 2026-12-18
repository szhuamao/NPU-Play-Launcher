# NPU Play Launcher

Windows 11 ARM64（骁龙 X）上 [npu-play](https://github.com/AKMessi/npu-game-upscaler)（NPU 游戏超分）的图形化快速启动器，带环境安装与自动升级。界面配色参考 QAI AppBuilder。

## 功能
- **快速启动**：选择预设 / RCAS 锐化 / 适配方式，一键启动热键守护或缩放选中窗口；封装 `npu-play.exe` 命令行，不改动其本身。
- **环境检查 / 安装**（`npu-play-setup.ps1`）：检查并安装 Windows App Runtime 2 与 Windows ML QNN 执行提供程序（经 Windows Update），检查 NPU 驱动；运行前自动检查，缺失时询问是否安装（自动 UAC 提权）。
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
