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

### 4. 原生中英双语实时切换与亮/暗自适应图标 (`True Bilingual UI & Adaptive Icons`)
- **中英双语界面 (`跟随系统 / 简体中文 / English`)**：默认自动检测并匹配 macOS 系统语言，支持在「偏好设置」内一键免重启热切换全界面、菜单栏、悬浮窗、通知横幅与历史审计日志语言。
- **亮色 / 暗色自适应程序坞图标**：监听 macOS 外观主题变化在内存中无损切换程序坞（Dock）浅色白瓷 / 深色黑钛液态琉璃盾牌图标，保持 `.app` 代码签名完整性。

### 5. 零驻留低空间自动清理守护 (`Zero-Resident < X GB Auto-Guard`)
- **33 KB 原生 C 微哨兵 (`disk_guard_gate`)**：平时守护系统 **0 MB 常驻内存**；通过微秒级 `statvfs("/")` 检测可用空间，高于阈值时 0.3 毫秒直接退出，不启动任何 Python 或 GUI 进程。
- **自定义触发阈值 (`2.0 GB – 32.0 GB`)**：当磁盘可用空间跌破设定水位时，自动按运行态安全锁清理浏览器/IM/开发工具链缓存、裁剪无引用包存储，并在屏幕右上角弹出原生毛玻璃横幅提醒，全流程写入守护审计日志。

### 6. 全功能空间管理套件与暴增追踪
- **智能清理（标准扫描 / 全盘深度扫描）**：支持 APFS 物理块真实大小核算（自动跳过 iCloud `UF_DATALESS` 云端占位文件，绝不误触发云盘下载），内置三段式同心圆清理动画与文件边界原子暂停/恢复/安全提前终止。
- **暴增追踪（Surge）与应用 5 级下钻瘦身**：追踪 24h / 3d / 7d 物理空间与运行内存突增元凶；自动关联外部虚拟机大镜像（如 `.pvm` / `.utm` / `.vdi`）并支持一键勾选瘦身子项。
- **空间透镜 · 启动项管理 · 白名单保护 · 开机静默自启 · GitHub 自动更新检查**。

### 7. 前瞻内存哨兵 · Autonomous Memory Sentinel (v2.6+)
- **内核级异常指纹捕获与自动自愈**：零子进程（Mach `PROC_PIDTASKINFO` + WindowServer 层级检测）实时识别 **`空转泄漏`**（如 macOS `Shortcuts.app` 后台无窗 `WorkflowKit` 索引死循环）、**`无窗驻留`**、**`孤儿残骸 (PPID=1)`** 与 **`渲染器膨胀`**，支持后台被动自动拦截失控系统索引进程。
- **保登录态「仅回收后台膨胀渲染器」**：针对后台应用膨胀的 `Renderer` / `WebContent` 子进程一键无损回收物理内存，不退出宿主主程序、不丢会话与登录态。
- **Apple Silicon 统一内存健康指数与 Swap 磨损预警**：动态压力波形、健康评分（`0–100`）与 Swap 交换速率（`MB/分`）追踪，高频借用 SSD 交换时主动预警。
- **专注护航清场（Focus Shield）**：内置 **AI 编程护航**、**视频/重算力护航**、**轻办公省电** 三套白盒场景策略，自动锁定核心开发环境与网络代理，一键腾出连续物理内存。

### 8. Apple HIG 验收规范与红队级安全加固 (v2.7+)
- **Apple macOS 原生体验**：完整原生主菜单栏（`⌘,`、`⌘W`、`⌘M`、`⌘H`、`⌘Q`）、菜单栏图标右键快捷菜单、VoiceOver 无障碍标签、减弱动态效果（Reduce Motion）适配、破坏性操作二次确认与多显示器/刘海屏安全边界钳制。
- **纵深安全防护**：API 密钥移入 macOS Keychain（自动迁移并擦除旧版明文配置）、`PROC_PIDTBSDINFO` 启动时间戳防 PID 复用误杀、符号链接/跨 UID 逃逸硬拦截、命名管道（FIFO）防阻塞预检、本地通知 HMAC 等时令牌鉴权与 `ENOSPC` 零空间原子落盘保护。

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
│   ├── AppMain.swift                 # 应用生命周期、原生菜单栏体系、托盘图标+实时网速渲染与 IPC 鉴权
│   ├── Localization.swift            # 中英双语热切换引擎、Keychain 凭证库、安全进程信号器与零重扫翻译器
│   ├── MainShellView.swift           # 侧边栏导航壳层、无障碍焦点与 AI 诊断 Sheet 挂载
│   ├── DashboardView.swift           # Bento 五卡健康总览、前瞻哨兵处方舱、动态波形与父子进程排行
│   ├── MemorySentinelEngine.swift    # 前瞻内存哨兵：异常指纹识别、保登录态渲染器回收、专注清场与被动自愈
│   ├── MemorySentinelViews.swift     # 统一内存健康指数波形图、异常自愈处方舱与专注护航清场面板
│   ├── StorageSurgeView.swift        # 24h/3d/7d 磁盘与内存暴增元凶追踪
│   ├── UninstallerDrillDown.swift    # 应用关联目录 5 级递归下钻与智能瘦身引擎
│   ├── CleanAnimationViews.swift     # 三段式同心圆清理动画与原子暂停/提前停止控制
│   ├── MenuBarPopoverView.swift      # 无箭头控制中心毛玻璃悬浮面板（高占用内存 + Nspm26 网速双页签）
│   ├── AIProcessAdvisor.swift        # 进程取证脱敏、内置专家库与 OpenAI 兼容实时诊断引擎
│   ├── NetworkMonitorEngine.swift    # Nspm26 AF_LINK 零子进程网速引擎 + 按需非阻塞进程流量采样
│   ├── SettingsAndAdaptiveIcon.swift # 亮/暗双图标自适应切换、自定义守护阈值、自启动、自动更新与白名单
│   ├── SmartCleanView.swift          # 标准 / 深度垃圾扫描与分级安全清理
│   ├── UninstallerView.swift         # 应用本体与关联残留彻底卸载
│   ├── SpaceLensView.swift           # 目录物理占用交互式空间透镜
│   ├── PerformanceView.swift         # 全域自启动代理/守护进程筛选、一键维护与启停管理
│   ├── LaunchAgentIntelligence.swift # 自启动归属识别、真实脚本穿透解析与四级处理建议引擎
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

---

## ⭐ 支持项目 & 更多作品 · Support & More

- 如果这个工具帮你省下了时间，欢迎点击右上角 **⭐ Star** 支持持续维护与更新！
- 更多 Mac 原生效率应用、演示视频与 AI 短片，请访问我的个人作品集：[**FunnyAI (funnyai.ggff.net)**](https://funnyai.ggff.net/#works)
- 制作过程与 AI 科普短片：抖音搜索 **FunnyAI**

---

## ⚖️ 许可、不可商用与免责声明 · License, Non-Commercial Use & Disclaimer

- **非商用许可 · Non-Commercial License**：本仓库中由作者（`Funning0423`）编写的代码、脚本与文档采用 [Non-Commercial License](./LICENSE)，**仅限个人学习、研究与非商业使用**。未经作者书面授权，禁止用于任何商业用途、收费分发或闭源商业产品集成。
- **第三方声明 · Third-Party Notices**：本项目提及或支持接入的第三方服务与商标（如 Apple、macOS、OpenAI、DeepSeek、Ollama 等）均归各自权利人所有。
- **免责声明 · Disclaimer**：本项目按 **“现状（AS IS）”** 提供，不附带任何明示或暗示担保。本工具涉及系统进程查询/结束、内存管理及磁盘缓存清理等系统级操作，请在充分了解操作影响并做好重要数据备份的前提下自行使用；因使用或修改本项目产生的任何数据丢失、系统异常或其他损失，均由使用者自行承担。
