# 🛡 内存守护 · Memory Guard

在菜单栏查看内存压力和实时网速，展开浏览器等多进程应用，找出占用较高的子进程。也可以查询进程用途，跟踪磁盘空间变化。

[**下载 Mac 版 DMG**](https://github.com/Funning0423/MemoryGuard/releases/download/v2.7.3/MemoryGuard-2.7.3-macOS-universal.dmg) · [ZIP](https://github.com/Funning0423/MemoryGuard/releases/download/v2.7.3/MemoryGuard-2.7.3-macOS-universal.zip) · [发行记录](https://github.com/Funning0423/MemoryGuard/releases/latest) · [观看演示](https://funnyai.ggff.net/#memory) · [非商用许可](LICENSE)

## 安装内存守护 2.7.3

支持 **Apple 芯片和 Intel Mac**，系统要求 macOS 14 或更高版本。安装和查看内存、网速无需编译。磁盘清理和低空间守护功能另需可用的系统 Python 3.9 或更高版本。

1. 下载 DMG 和同一发行版的 [SHA256SUMS.txt](https://github.com/Funning0423/MemoryGuard/releases/download/v2.7.3/SHA256SUMS.txt)。在下载目录运行 `shasum -a 256 MemoryGuard-2.7.3-macOS-universal.dmg`，核对对应文件的校验值。
2. 如正在使用旧版本，请先退出。打开 DMG，把「内存守护」拖到「应用程序」，弹出磁盘映像。
3. 从「应用程序」打开内存守护。第一次使用建议先查看占用。低空间自动清理和自动结束异常进程在新安装时默认关闭，更新会保留已有的明确设置。

本版采用临时签名，未经 Apple 公证。校验值用于核对下载内容，不代表开发者身份。若系统阻止打开或校验值不符，请先停止安装并核实来源。也可以[查看构建方法](#build)。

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

如果要自行修改代码，需安装支持 Swift 6 的 Xcode Command Line Tools。运行 `./scripts/package_release.sh` 可依次编译两个架构，验证最低系统版本，生成通用 DMG、ZIP 和校验文件到 `build/release/`。本机架构构建见下方。

建议先在新的工作目录里构建和试用。脚本会重建仓库内的 `build/` 目录。

```bash
git clone https://github.com/Funning0423/MemoryGuard.git
cd MemoryGuard
./scripts/build_app.sh
open "./build/内存守护.app"
```

如需安装到「应用程序」，请先确认旧版已退出，按需备份，再运行 `./scripts/build_app.sh --install`。如果目标位置已有应用，该选项会停止，保留原来的版本。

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
