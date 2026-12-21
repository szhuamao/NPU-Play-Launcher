## NPU Play Launcher v1.3.0

- 界面分为四个页签: 启动 / 性能测试 / 报告对比 / 工具与更新
- 新增「报告对比」页: 列出所有已采集的报告 (时间 / 方式 / 游戏 / 渲染→输出 / 显示 FPS / 1% Low), 勾选后「对比所选」; 双击或「打开所选报告」查看单份报告, 「删除所选」清理旧报告, 「最近一次对比」「报告目录」快捷入口; 勾选游戏或输出分辨率不一致、同一方式重复时会就地提示, 并显示基准
- 采集结束 (单项 / 一键) 后该页自动刷新并默认勾选最近一个游戏每种方式最新的报告
- 「性能测试」页拆成「测试目标」和「开始测试」两块, 去掉原先挤在一起的对比 / 报告目录按钮
- 启动器记住上次所在的页签; 自检的报告写入临时目录, 不再混进真实报告

### v1.2.0

- 新增「一键测试 3 种方式并对比」(性能测试页): 对同一个游戏依次采集 原生 → Auto SR → npu-play, 每步开始前弹窗提示该步需要的游戏设置 (可跳过 / 终止), npu-play 由启动器自动启动、采完自动停止, 全部完成后自动生成对比报告并打开。某一步失败可重试 / 跳过 / 终止
- 原生方式的渲染分辨率自动取输出分辨率
- 自检不再改写用户的真实设置文件
- 注意: Auto SR 的开关仍需你在 Windows 里手动设置, 工具无法替你开关或验证

### v1.1.1

- 界面改为三个页签: 「启动」(程序 / 缩放参数 / 启动)、「性能测试」、「工具与更新」(工具与环境 / 版本与升级), 不再把所有卡片堆在一页; 日志区始终显示在底部
- 点击页头「有可用更新」会直接跳到「工具与更新」页

### v1.1.0

- 新增「性能测试与对比」: 原生 / Auto SR / npu-play 三种方式可分别独立采集 (PresentMon 帧数据 + GPU/NPU/CPU 占用), 各自生成报告 (JSON / Markdown / HTML), 并可任选 2 份以上报告生成对比页 (相对基准的增减百分比、条形图、不可比项提示)。详见 README
- 新增 `npu-play-bench.ps1` (命令行: Capture / Analyze / Compare / Selftest)
- 注意: Auto SR 的开关由 Windows 控制, 工具只能提示并在报告里记录相关注册表原始值, 无法替你开关或验证; PresentMon 官方只有 x64 版, 在 ARM64 机器上经仿真运行 (尚未在 ARM64 + 真实游戏上验证)

### v1.0.9

- 修复: 「安装/修复环境」设置了 `NPU_PLAY_QNN_DLL` 后, 已经打开的启动器仍启动不了带 QNN EP 的 `npu-play.exe` (预编译模型缓存报 `Could not locate ARM64 onnxruntime_providers_qnn.dll`)。启动器现在每次运行 npu-play 前都会从用户环境变量刷新它, 不需要重开启动器

### v1.0.8

- 修复: 系统没有 `Microsoft.WinML.Qualcomm.QNN.EP.2` 且 Windows Update 也提供不了时, 「安装/修复环境」不再直接报 `QNN EP 仍未安装成功`; 现在会自动下载官方 onnxruntime-qnn 2.9.0 (约 62 MB, 一次) 作为 QNN EP, 并写入用户环境变量 `NPU_PLAY_QNN_DLL`。已有 `npu-play-qnn-test` 下载过的会直接复用
- `npu-play-qnn-test.ps1`: 修正通过时的提示措辞 (通过只说明这套官方 EP 可用, 不代表系统自带 EP 有问题)

### v1.0.7

- 新增 `npu-play-qnn-test.bat`: 双击即可运行 QNN EP 对照测试 (调用 `npu-play-qnn-test.ps1`, 支持 `-Persist` / `-Exe` 参数透传, 结束后暂停并提示日志位置)

### v1.0.6

- 修复: 用户已通过 `npu-play-qnn-test.ps1 -Persist` (或手动) 设置了 `NPU_PLAY_QNN_DLL` 时, 「安装/修复环境」不再把它覆盖回系统自带的旧 `Framework.2` 包

### v1.0.5

- 新增 `npu-play-qnn-test.ps1`: 用 onnxruntime-qnn 官方 QNN EP (QAIRT 2.53) 替换系统自带的旧 QNN EP 跑一次 doctor, 用于排查 `QNN_DEVICE_ERROR_INVALID_CONFIG` (系统自带 QNN EP 只有 `Microsoft.WinML.Qualcomm.QNN.EP.Framework.2 2.2510.x`, 与新版 ONNX Runtime 不匹配时所有 HTP 配置档都会失败)。不需要管理员; 加 `-Persist` 在 doctor 通过后永久启用
- 修复: 运行环境快照现在也列出 `MicrosoftCorporationII.WinML.*` 包

### v1.0.4

- 新增: doctor 报 `QNN HTP` 失败时, 自动收集并输出运行环境快照 —— Windows 构建号、是否有待重启的更新、Windows App Runtime 2 / QNN EP 包版本及文件、onnxruntime 版本、NPU 驱动包里的 HTP Skel 文件, 以及 ORT / QNN 日志里的关键错误行, 便于定位「驱动正常但 NPU 会话仍创建失败」的情况
- 优化: 失败时在界面里显示完整日志路径

### v1.0.3

- 修复: NPU 驱动检测会把「USB Input Device」等名字里含 "npu" 的设备(Input)误认成 NPU, 导致驱动过旧 / 未装时被误判为正常
- 新增: 「安装/修复环境」后 doctor 报 `QNN HTP` 创建失败时, 自动诊断 NPU 设备状态 / 驱动版本, 并通过 Windows Update 查找、安装 NPU 驱动更新 (装完需重启)
- 优化: 此情况下界面明确提示「依赖已就绪, 问题在 NPU 驱动」, 不再笼统报安装失败

### v1.0.2

- 修复: 高分屏 (125% / 150% / 175% 等缩放) 下界面错位、文字被截断、控件重叠 —— 现在所有控件按系统 DPI 等比缩放
- 修复: 高 DPI 下复选框只显示一个小黑点, 改为自绘清晰的复选框
- 优化: 更新检查失败时给出简短提示 (如「更新源不可访问」), 不再显示一长串英文错误
- 优化: 禁用按钮文字对比度提高

### v1.0.1
- 修复: 升级脚本中日志输出混入返回值, 导致下载 / SHA-256 校验流程出错 (v1.0.0 的「升级 npu-play」会失败, 且校验结果不可靠)
- 修复: 中文发布说明乱码
- v1.0.0 用户: 「升级启动器」即可更新到本版本

### v1.0.0
- 深色主题 GUI (参考 QAI AppBuilder 配色), 带彩色日志
- 环境检查 / 一键安装 (Windows App Runtime 2、QNN 执行提供程序)
- 检查更新、升级启动器自身、升级 / 安装 npu-play 本体
