# 🛡 内存守护 · Memory Guard

> **Ultra-lightweight native macOS Memory Manager, Nspm26 Real-Time Network Monitor, AI Process Inspector & Zero-Resident Low-Disk Auto-Guard.**  
> 专为 Apple Silicon / macOS 14+ 打造的原生级 **内存守护与智能空间管家** —— 纯 Swift 6 + C 内核接口编写，安装包仅 ~3 MB，告别臃肿后台常驻。

---

## ✨ 核心特性 · Key Features

### 1. 内存总览与子进程级精准管控 (`phys_footprint`)
- **真实物理内存口径**：直接调用 Darwin `proc_pid_rusage` (`ri_phys_footprint`) 与 `KERN_PROCARGS2`，与 macOS「活动监视器」内存口径 100% 对齐。
- **父子进程树折叠与单点结束**：点击任意多进程应用（如 Electron / 浏览器 / AI Agent 服务）即可展开内部主要子进程，支持**单独结束任一高占用子进程**而不必关停整个宿主应用。

### 2. 「✦ 问问 AI」进程作用与关闭影响诊断 (`Ask AI Inspector`)
- **解决“这进程干嘛的？能不能关？”的核心痛点**：在主界面或顶部菜单栏悬浮窗对任意应用或子进程**右键 → `✦ 问问 AI`**（或点击行内 `✦ 问 AI`），即刻查看：
  1. **进程作用 (Role)**
  2. **关闭后的影响 (Quit Impact)**
  3. **安全操作建议 (Recommendation)**
- **隐私自动脱敏 + 双引擎架构**：内置零延迟 macOS 进程专家知识库（开箱即用）；同时支持接入任意 OpenAI 兼容接口（OpenAI / DeepSeek / 本地 Ollama），发送前自动将命令行中的 `-s`、`--token`、`--api-key` 等敏感凭证脱敏为 `<REDACTED>`。

### 3. Nspm26 实时网速原生融合 (`0` 子进程菜单栏监控)
- **菜单栏实时网速**：融合 Nspm26 网速监控能力，基于 `SCDynamicStore` 主网卡自动追踪与 `getifaddrs` (`AF_LINK`) 内核链路层计数器，**0 子进程、接近 0% CPU 开销**实时显示 `↓ 下载 / ↑ 上传`（支持单行与上下双行紧凑排版）。
- **按需进程流量排行**：展开顶部菜单栏面板切换至 `实时网速 · Nspm26` 页签时，才按需触发非阻塞进程流量采样与本次累计流量统计，平时绝不后台空跑 `nettop`。

### 4. 亮色 / 暗色双主题自适应图标 (`Adaptive Light & Dark Icons`)
- 采用与 Orca 同源的外观自适应机制：监听 macOS `AppleInterfaceThemeChangedNotification`，在系统切换浅色/深色模式时**自动同步切换程序坞（Dock）与访达（`/Applications`）应用图标**：
  - **亮色模式**：极简白瓷底座 + 冰晶蓝宝石液态琉璃盾牌
  - **暗色模式**：深空阳极氧化黑钛底座 + 烟熏蓝宝石液态琉璃盾牌

### 5. 零驻留低空间自动清理守护 (`Zero-Resident < X GB Auto-Guard`)
- **33 KB 原生 C 微哨兵 (`disk_guard_gate`)**：平时守护系统 **0 MB 常驻内存**；通过微秒级 `statvfs("/")` 检测可用空间，高于阈值时 0.3 毫秒直接退出，不启动任何 Python 或 GUI 进程。
- **自定义触发阈值 (`2.0 GB – 32.0 GB`)**：当磁盘可用空间跌破设定水位时，自动按运行态安全锁清理浏览器/IM/开发工具链缓存、裁剪无引用包存储，并在屏幕右上角弹出原生毛玻璃横幅提醒，全流程写入守护审计日志。

### 6. 全功能空间管理套件
- **智能清理（标准扫描 / 全盘深度扫描）**：支持 APFS 物理块真实大小核算（自动跳过 iCloud `UF_DATALESS` 云端占位文件，绝不误触发云盘下载），深度模式额外覆盖 AI 模型缓存与已卸载应用残留孤儿目录。
- **应用彻底卸载 · 空间透镜 · 启动项管理 · 白名单保护 · 开机静默自启 · GitHub 自动更新检查**。

---

## 🚀 一键编译与安装 · Build & Install

系统要求：**macOS 14.0 (Sonoma) 或更高版本**，已安装 Xcode Command Line Tools (`xcode-select --install`)。

```bash
git clone https://github.com/Funning0423/MemoryGuard.git
cd MemoryGuard

# 编译并直接安装到 /Applications/内存守护.app
./scripts/build_app.sh --install

# 启动应用
open "/Applications/内存守护.app"
```

若仅需在 `./build/内存守护.app` 生成安装包而不覆盖 `/Applications`：

```bash
./scripts/build_app.sh
```

---

## 🧭 架构概览 · Architecture

```text
MemoryGuard/
├── Sources/
│   ├── AppMain.swift                 # 应用生命周期、菜单栏图标+实时网速渲染、启动参数路由
│   ├── MainShellView.swift           # 侧边栏导航壳层与 AI 诊断 Sheet 挂载
│   ├── DashboardView.swift           # Bento 五卡健康总览、内存圆环与可展开父子进程排行
│   ├── MenuBarPopoverView.swift      # 无箭头控制中心毛玻璃悬浮面板（高占用内存 + Nspm26 网速双页签）
│   ├── AIProcessAdvisor.swift        # 进程取证脱敏、内置专家库与 OpenAI 兼容实时诊断引擎
│   ├── NetworkMonitorEngine.swift    # Nspm26 AF_LINK 零子进程网速引擎 + 按需非阻塞进程流量采样
│   ├── SettingsAndAdaptiveIcon.swift # 亮/暗双图标自适应切换、自定义守护阈值、自启动、自动更新与白名单
│   ├── SmartCleanView.swift          # 标准 / 深度垃圾扫描与分级安全清理
│   ├── UninstallerView.swift         # 应用本体与关联残留彻底卸载
│   ├── SpaceLensView.swift           # 目录物理占用交互式空间透镜
│   ├── PerformanceView.swift         # LaunchAgents 后台启动项启停管理
│   ├── HistoryWindow.swift           # 自动守护与手动清理审计记录时间线
│   ├── BannerWindow.swift            # 右上角原生控制中心毛玻璃通知横幅
│   ├── SystemMonitor.swift           # Mach VM / IOKit / libproc 硬件与进程聚合核心
│   └── Models.swift                  # 磁盘指标、审计日志解析与脚本定位器
├── Resources/scripts/
│   ├── mac_cleaner.py                # APFS 感知安全扫描、分级清理与自动守护编排引擎
│   └── disk_guard_gate.c             # 33 KB 零常驻 C statvfs 微哨兵源码
└── scripts/
    ├── generate_icons.swift          # 亮色白瓷 & 暗色黑钛 3D 液态琉璃图标程序化渲染器
    └── build_app.sh                  # 一键图标生成、Swift 6 编译、签名与安装脚本
```

---

## ⚖️ 许可、不可商用与免责声明 · License, Non-Commercial Use & Disclaimer

- **非商用许可 · Non-Commercial License**：本仓库中由作者（`Funning0423`）编写的代码、脚本与文档采用 [Non-Commercial License](./LICENSE)，**仅限个人学习、研究与非商业使用**。未经作者书面授权，禁止用于任何商业用途、收费分发或闭源商业产品集成。
- **第三方声明 · Third-Party Notices**：本项目提及或支持接入的第三方服务与商标（如 Apple、macOS、OpenAI、DeepSeek、Ollama 等）均归各自权利人所有。
- **免责声明 · Disclaimer**：本项目按 **“现状（AS IS）”** 提供，不附带任何明示或暗示担保。本工具涉及系统进程查询/结束、内存管理及磁盘缓存清理等系统级操作，请在充分了解操作影响并做好重要数据备份的前提下自行使用；因使用或修改本项目产生的任何数据丢失、系统异常或其他损失，均由使用者自行承担。
