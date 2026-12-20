# 🛡 内存守护 · Memory Guard

在菜单栏查看内存压力和实时网速，展开浏览器等多进程应用，找出占用较高的子进程。也可以查询进程用途，跟踪磁盘空间变化。

[观看演示](https://funnyai.ggff.net/#memory) · [从源码构建](#build) · [非商用许可](LICENSE)

## 先看占用，再决定怎么处理

- **内存**。从菜单栏或主窗口展开应用，查看各个子进程的占用。进程内存取自 Darwin 的 `ri_phys_footprint`，采样时间和分组方式会影响它与「活动监视器」的差异。
- **网络**。菜单栏以单行或双行显示实时上下行速度。打开「实时网速 · Nspm26」面板，查看进程流量排行和本次累计流量。
- **内存哨兵**。结合内存压力、交换速率和进程状态提示异常，支持后台处理和按编程、视频制作、轻办公场景选择清理策略。评分仅供参考，不能用于判断硬件寿命。
- **磁盘**。通过空间透镜查看目录占用，按 24 小时、3 天或 7 天追踪变化。标准和深度扫描支持暂停、继续和提前停止。还可以检查应用关联文件、管理启动项和卸载应用。
- **低空间自动清理**。可将阈值设为 2 到 32 GB。检查程序通过 `statvfs` 读取可用空间，低于设定值时可触发缓存清理。处理记录可在历史窗口查看。
- **偏好设置**。支持白名单、登录时启动、更新检查、中英文界面、深浅色图标、VoiceOver 标签和减弱动态效果。

## 数据与操作范围

在应用或子进程上右键选择「问问 AI」，可以查看进程用途、退出影响和操作建议。内置知识库可在本地查询。使用外部 OpenAI 兼容接口时，进程上下文会发送给所选服务。程序会尝试遮盖部分命令行凭据，仍可能包含路径和项目名。涉及敏感环境时请使用本地查询。

扫描结果受当前用户和目录访问权限限制。清理前请检查文件列表并备份重要数据。首次使用建议先手动扫描，确认范围后再启用自动处理。结束子进程可能导致页面重载、会话中断或未保存的编辑丢失。

<a id="build"></a>
## 从源码构建 · Build & Install

适用于 macOS 14.0 或更高版本。先安装 Xcode Command Line Tools，清理脚本需要 Python 3。主分支的版本号见 [构建脚本](scripts/build_app.sh)。[v2.5.0 发布页](https://github.com/Funning0423/MemoryGuard/releases/tag/v2.5.0) 提供的是该版本源码，没有预编译安装包。

建议先在新的工作目录里构建和试用。脚本会重建仓库内的 `build/` 目录。

```bash
git clone https://github.com/Funning0423/MemoryGuard.git
cd MemoryGuard
./scripts/build_app.sh
open "./build/内存守护.app"
```

如需安装到「应用程序」，请先确认旧版已退出，按需备份，再运行 `./scripts/build_app.sh --install`。该选项会终止已有的 MemoryGuard 进程，并替换 `/Applications/内存守护.app`。

---

## 源码导航

- [系统采样](Sources/SystemMonitor.swift) · [内存哨兵](Sources/MemorySentinelEngine.swift) · [网络监测](Sources/NetworkMonitorEngine.swift)
- [进程查询](Sources/AIProcessAdvisor.swift) · [菜单栏](Sources/MenuBarPopoverView.swift) · [偏好设置](Sources/SettingsAndAdaptiveIcon.swift)
- [磁盘空间检查](Resources/scripts/disk_guard_gate.c) · [清理脚本](Resources/scripts/mac_cleaner.py) · [启动项分析](Sources/LaunchAgentIntelligence.swift)

## 更多作品

如果这个工具对你有帮助，欢迎给仓库点 Star。你可以在 [FunnyAI](https://funnyai.ggff.net/#works) 看其他作品，或在抖音搜索 FunnyAI 了解制作过程。

## ⚖️ 许可、不可商用与免责声明 · License, Non-Commercial Use & Disclaimer

- **非商用许可 · Non-Commercial License**：本仓库中由作者（`Funning0423`）编写的代码、脚本与文档采用 [Non-Commercial License](./LICENSE)，**仅限个人学习、研究与非商业使用**。未经作者书面授权，禁止用于任何商业用途、收费分发或闭源商业产品集成。
- **第三方声明 · Third-Party Notices**：本项目提及或支持接入的第三方服务与商标（如 Apple、macOS、OpenAI、DeepSeek、Ollama 等）均归各自权利人所有。
- **免责声明 · Disclaimer**：本项目按 **“现状（AS IS）”** 提供，不附带任何明示或暗示担保。本工具涉及系统进程查询/结束、内存管理及磁盘缓存清理等系统级操作，请在充分了解操作影响并做好重要数据备份的前提下自行使用；因使用或修改本项目产生的任何数据丢失、系统异常或其他损失，均由使用者自行承担。
