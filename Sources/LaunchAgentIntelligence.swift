import AppKit
import Foundation
import SwiftUI

enum LaunchAdviceTier: Int, CaseIterable, Identifiable {
    case orphanOrBroken = 0
    case idleScript = 1
    case optionalOnDemand = 2
    case keepRecommended = 3

    var id: Int { rawValue }

    var badgeText: String {
        switch self {
        case .orphanOrBroken: return L("残留/失效 · 建议清理", "Orphan · Clean Up")
        case .idleScript: return L("闲置脚本 · 建议停用", "Idle Task · Disable")
        case .optionalOnDemand: return L("按需停用", "Optional")
        case .keepRecommended: return L("建议保留", "Keep")
        }
    }

    var badgeColor: Color {
        switch self {
        case .orphanOrBroken: return .red
        case .idleScript: return .orange
        case .optionalOnDemand: return .cyan
        case .keepRecommended: return .green
        }
    }

    var aiSafetyLevel: String {
        switch self {
        case .orphanOrBroken, .idleScript: return "safe"
        case .optionalOnDemand: return "caution"
        case .keepRecommended: return "core"
        }
    }

    var isActionableOptimization: Bool {
        self == .orphanOrBroken || self == .idleScript || self == .optionalOnDemand
    }
}

enum LaunchAgentFilterMode: String, CaseIterable, Identifiable {
    case all
    case running
    case optimizable
    case keep

    var id: String { rawValue }

    func title(counts: (all: Int, running: Int, opt: Int, keep: Int)) -> String {
        switch self {
        case .all: return L("全部 (\(counts.all))", "All (\(counts.all))")
        case .running: return L("运行中 (\(counts.running))", "Running (\(counts.running))")
        case .optimizable: return L("可优化/残留 (\(counts.opt))", "Optimizable (\(counts.opt))")
        case .keep: return L("建议保留 (\(counts.keep))", "Keep (\(counts.keep))")
        }
    }
}

struct LaunchAgentParsedFacts {
    let executablePath: String
    let payloadPath: String
    let fullCommandDisplay: String
    let compactTargetDisplay: String
    let associatedBundleId: String?
    let resolvedAppURL: URL?
    let resolvedAppName: String?
    let icon: NSImage
    let runAtLoad: Bool
    let keepAlive: Bool
    let startIntervalSec: Int?
    let hasMachServices: Bool
    let targetExistsOnDisk: Bool
    let isUninstalledAppOrphan: Bool
}

enum LaunchAgentIntelligence {
    private static let interpreterNames: Set<String> = [
        "sh", "bash", "zsh", "fish", "python", "python3", "node", "bun", "deno", "ruby", "perl", "osascript", "env"
    ]

    static func analyzePlist(dict: [String: Any], label: String, plistURL: URL) -> LaunchAgentParsedFacts {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        var rawArgs: [String] = []
        if let args = dict["ProgramArguments"] as? [String], !args.isEmpty {
            rawArgs = args
        } else if let prog = dict["Program"] as? String, !prog.isEmpty {
            rawArgs = [prog]
        }
        let progExplicit = (dict["Program"] as? String) ?? ""
        let execPath = !progExplicit.isEmpty ? progExplicit : (rawArgs.first ?? "")
        let bundleProg = (dict["BundleProgram"] as? String) ?? ""
        let hasMach = (dict["MachServices"] as? [String: Any])?.isEmpty == false

        let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
        let keepAlive: Bool = {
            if let b = dict["KeepAlive"] as? Bool { return b }
            if let d = dict["KeepAlive"] as? [String: Any] { return !d.isEmpty }
            return false
        }()
        let startInterval = dict["StartInterval"] as? Int

        var assocBid: String? = nil
        if let arr = dict["AssociatedBundleIdentifiers"] as? [String], let first = arr.first {
            assocBid = first
        } else if let s = dict["AssociatedBundleIdentifiers"] as? String, !s.isEmpty {
            assocBid = s
        }

        let payload = extractPrimaryPayload(execPath: execPath, args: rawArgs)
        let sanitizedFull: String = {
            if !rawArgs.isEmpty {
                return AIProcessAdvisor.redactSecrets(in: rawArgs.joined(separator: " "))
            }
            if !bundleProg.isEmpty { return "BundleProgram: \(bundleProg)" }
            if hasMach { return "MachServices XPC Agent (\(label))" }
            return plistURL.path
        }()

        let compactTarget: String = {
            let chosen = !payload.isEmpty ? payload : (!execPath.isEmpty ? execPath : sanitizedFull)
            return shortenHome(chosen, home: home)
        }()

        let existsOnDisk: Bool = {
            if execPath.isEmpty { return true } // Pure MachServices/BundleProgram XPC plist
            if !fm.fileExists(atPath: execPath) { return false }
            if !payload.isEmpty && payload.hasPrefix("/") && !fm.fileExists(atPath: payload) {
                return false
            }
            return true
        }()

        let (appURL, appName) = resolveParentApp(label: label, execPath: execPath, payloadPath: payload, assocBid: assocBid)
        let uninstalledOrphan = detectUninstalledAppOrphan(label: label, execPath: execPath, assocBid: assocBid, resolvedAppURL: appURL)
        let icon = resolveIcon(appURL: appURL, execPath: execPath, payloadPath: payload)

        return LaunchAgentParsedFacts(
            executablePath: execPath,
            payloadPath: payload,
            fullCommandDisplay: sanitizedFull,
            compactTargetDisplay: compactTarget,
            associatedBundleId: assocBid,
            resolvedAppURL: appURL,
            resolvedAppName: appName,
            icon: icon,
            runAtLoad: runAtLoad,
            keepAlive: keepAlive,
            startIntervalSec: startInterval,
            hasMachServices: hasMach,
            targetExistsOnDisk: existsOnDisk,
            isUninstalledAppOrphan: uninstalledOrphan
        )
    }

    private static func shortenHome(_ text: String, home: String) -> String {
        text.replacingOccurrences(of: home, with: "~")
    }

    private static func extractPrimaryPayload(execPath: String, args: [String]) -> String {
        guard !args.isEmpty else { return execPath }
        let base = URL(fileURLWithPath: execPath.isEmpty ? args[0] : execPath).lastPathComponent.lowercased()

        // Unwrap osascript -e '... exec /path/to/bin ...'
        if base == "osascript" {
            let joined = args.joined(separator: " ")
            if let rx = try? NSRegularExpression(pattern: #"(/Users/[^\s"'\\]+|/Applications/[^\s"'\\]+|/opt/[^\s"'\\]+)"#),
               let m = rx.firstMatch(in: joined, range: NSRange(joined.startIndex..., in: joined)),
               let r = Range(m.range(at: 1), in: joined) {
                return String(joined[r])
            }
        }

        if interpreterNames.contains(base) && args.count > 1 {
            var skipNext = false
            for idx in 1..<args.count {
                if skipNext { skipNext = false; continue }
                let tok = args[idx]
                if ["-l", "-e", "-c", "-m"].contains(tok) {
                    if tok == "-m" && idx + 1 < args.count { return "\(base) -m \(args[idx + 1])" }
                    skipNext = true
                    continue
                }
                if tok.hasPrefix("-") { continue }
                return tok
            }
        }
        return execPath
    }

    private static func resolveParentApp(label: String, execPath: String, payloadPath: String, assocBid: String?) -> (URL?, String?) {
        let fm = FileManager.default
        let ws = NSWorkspace.shared

        // 1. Direct .app ancestor in executable or payload path
        for p in [payloadPath, execPath] where p.contains(".app/") {
            if let range = p.range(of: ".app/") {
                let bundlePath = String(p[..<range.upperBound].dropLast())
                if fm.fileExists(atPath: bundlePath) {
                    let name = fm.displayName(atPath: bundlePath).replacingOccurrences(of: ".app", with: "")
                    return (URL(fileURLWithPath: bundlePath), name)
                }
            }
        }

        // 2. AssociatedBundleIdentifiers or Label lookup
        for candidateBid in [assocBid, label].compactMap({ $0 }) where !candidateBid.isEmpty {
            if let u = ws.urlForApplication(withBundleIdentifier: candidateBid) {
                let name = fm.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
                return (u, name)
            }
        }

        // 3. Known ecosystem applications installed in /Applications
        let combined = "\(label) \(execPath) \(payloadPath)".lowercased()
        let knownApps: [(token: String, appPaths: [String])] = [
            ("memory-guard", ["/Applications/内存守护.app", "/Applications/Memory Guard.app"]),
            ("hermes", ["/Applications/Hermes.app"]),
            ("antigravity", ["/Applications/Antigravity.app"]),
            ("claude", ["/Applications/Claude.app"]),
            ("codex", ["/Applications/Codex.app", "/Applications/ChatGPT.app"]),
            ("typeless", ["/Applications/Typeless.app"]),
            ("orca", ["/Applications/Orca.app"]),
            ("citrolabs", ["/Applications/ego lite.app", "/Applications/Ego.app"]),
            ("google", ["/Applications/Google Chrome.app"]),
            ("clash", ["/Applications/ClashMac.app", "/Applications/FlClash.app", "/Applications/Clash Verge.app"]),
            ("windscribe", ["/Applications/Windscribe.app"]),
            ("macaudiofocus", ["/Applications/MacAudioFocus.app"]),
            ("cleanmymac", ["/Applications/CleanMyMac.app", "/Applications/CleanMyMac X.app", "/Applications/CleanMyMac_5.app"])
        ]
        for entry in knownApps where combined.contains(entry.token) {
            for ap in entry.appPaths where fm.fileExists(atPath: ap) {
                let name = fm.displayName(atPath: ap).replacingOccurrences(of: ".app", with: "")
                return (URL(fileURLWithPath: ap), name)
            }
        }
        return (nil, nil)
    }

    private static func detectUninstalledAppOrphan(label: String, execPath: String, assocBid: String?, resolvedAppURL: URL?) -> Bool {
        if resolvedAppURL != nil { return false }
        let low = "\(label) \(execPath) \(assocBid ?? "")".lowercased()
        let fm = FileManager.default
        if low.contains("cleanmymac") {
            let paths = ["/Applications/CleanMyMac.app", "/Applications/CleanMyMac X.app", "/Applications/CleanMyMac-MAS.app", "/Applications/CleanMyMac_5.app"]
            return !paths.contains(where: { fm.fileExists(atPath: $0) })
        }
        return false
    }

    private static func resolveIcon(appURL: URL?, execPath: String, payloadPath: String) -> NSImage {
        let ws = NSWorkspace.shared
        if let appURL = appURL {
            let ic = ws.icon(forFile: appURL.path)
            ic.size = NSSize(width: 28, height: 28)
            return ic
        }
        for p in [payloadPath, execPath] where !p.isEmpty && FileManager.default.fileExists(atPath: p) {
            let ic = ws.icon(forFile: p)
            ic.size = NSSize(width: 28, height: 28)
            return ic
        }
        let fallback = ws.icon(forFile: "/bin/launchctl")
        fallback.size = NSSize(width: 28, height: 28)
        return fallback
    }
}

struct LaunchAgentGuidance {
    let friendlyTitle: String
    let tier: LaunchAdviceTier
    let roleSummary: String
    let impactSummary: String
    let adviceSummary: String
    let triggerBadgeText: String
}

extension LaunchAgentIntelligence {
    static func evaluateGuidance(
        label: String,
        facts: LaunchAgentParsedFacts,
        isLoaded: Bool,
        runningPid: pid_t?,
        footprintBytes: Int64
    ) -> LaunchAgentGuidance {
        let low = "\(label) \(facts.executablePath) \(facts.payloadPath)".lowercased()
        let isRunning = (runningPid ?? 0) > 0
        let triggerBadge = buildTriggerBadge(facts: facts)
        let payloadBase = URL(fileURLWithPath: facts.payloadPath.isEmpty ? facts.executablePath : facts.payloadPath).lastPathComponent

        // 0. Broken path or uninstalled app leftover
        if !facts.targetExistsOnDisk {
            return LaunchAgentGuidance(
                friendlyTitle: L("失效启动项 · \(humanizeLabel(label))", "Broken Launch Item · \(humanizeLabel(label))"),
                tier: .orphanOrBroken,
                roleSummary: L("指向的可执行文件或脚本在磁盘上已不存在（\(facts.compactTargetDisplay)）。", "Target binary or script no longer exists on disk (\(facts.compactTargetDisplay))."),
                impactSummary: L("停用或移至废纸篓不会影响任何现有软件，反而能消除 launchd 反复启动报错。", "Removing this broken plist eliminates launchd respawn errors with zero side effects."),
                adviceSummary: L("目标文件已丢失 · 建议直接清理移除", "Target file missing — safe to remove"),
                triggerBadgeText: triggerBadge
            )
        }
        if facts.isUninstalledAppOrphan {
            let name = low.contains("cleanmymac") ? "CleanMyMac" : humanizeLabel(label)
            return LaunchAgentGuidance(
                friendlyTitle: L("\(name) · 已卸载软件残留服务", "\(name) · Uninstalled App Leftover"),
                tier: .orphanOrBroken,
                roleSummary: L("原主程序已从 /Applications 卸载，但系统特权目录与后台守护配置仍遗留在磁盘中。", "The main app is uninstalled from /Applications, leaving behind an orphaned privileged helper plist."),
                impactSummary: L("清理该残留项可彻底解除旧软件的后台常驻权限，无任何负面影响。", "Removing this leftover reclaims system background permissions safely."),
                adviceSummary: L("主软件已卸载 · 建议定位并清理残留 plist 与 Helper", "Parent app uninstalled — clean up leftover plist & helper"),
                triggerBadgeText: triggerBadge
            )
        }

        // 1. Memory Guard self services
        if label.hasSuffix(".disk-guard") || label.hasSuffix(".macos-disk-guard") {
            return LaunchAgentGuidance(
                friendlyTitle: L("内存守护 · 零驻留低空间微哨兵", "Memory Guard · 0 MB Disk Micro-Gate"),
                tier: .keepRecommended,
                roleSummary: L("33 KB 原生 C 水位门禁，平时 0 MB 内存常驻，仅在可用磁盘跌破设定阈值时被动触发清理。", "33 KB native C statvfs micro-gate with 0 MB resident RAM; wakes cleaner only when free disk drops below threshold."),
                impactSummary: L("停用后磁盘将失去低空间自动清理保护（可在偏好设置中调整触发水位）。", "Disabling turns off unattended low-disk auto-cleanup protection."),
                adviceSummary: L("0 MB 常驻核心守护 · 强烈建议保留", "0 MB resident core protection — keep enabled"),
                triggerBadgeText: triggerBadge
            )
        }
        if label == "com.funning0423.memory-guard.login" {
            return LaunchAgentGuidance(
                friendlyTitle: L("内存守护 · 登录静默自启动", "Memory Guard · Silent Login Launcher"),
                tier: .keepRecommended,
                roleSummary: L("登录 macOS 时在后台静默挂载顶部菜单栏内存盾牌与实时网速监控。", "Silently launches Memory Guard menu bar monitor and live network speed at login."),
                impactSummary: L("停用后开机不再自动显示菜单栏守护图标（可在偏好设置随时开关）。", "Disabling stops automatic menu bar launch at login."),
                adviceSummary: L("核心守护入口 · 建议保留", "Core menu bar launcher — keep enabled"),
                triggerBadgeText: triggerBadge
            )
        }

        // 2. Hermes AI
        if low.contains("hermes") {
            if low.contains("wecom") || low.contains("healer") {
                return LaunchAgentGuidance(
                    friendlyTitle: L("Hermes AI · 企业微信网关巡检自愈", "Hermes AI · WeCom Gateway Watchdog"),
                    tier: .keepRecommended,
                    roleSummary: L("定时轻量检测 Hermes 企业微信网关连接健康度，异常断连时自动恢复。", "Periodically checks Hermes WeCom gateway health and auto-recovers dropped sessions."),
                    impactSummary: L("停用后企微自动化掉线时无法自动重连；平时按需休眠不占内存。", "Disabling stops automatic WeCom gateway recovery; uses 0 B RAM between checks."),
                    adviceSummary: L("企微自动化自愈巡检（按需休眠）· 建议保留", "WeCom auto-recovery probe (0 B idle) — keep if using WeCom"),
                    triggerBadgeText: triggerBadge
                )
            }
            return LaunchAgentGuidance(
                friendlyTitle: L("Hermes AI · 核心自动化网关服务", "Hermes AI · Core Automation Gateway"),
                tier: .keepRecommended,
                roleSummary: L("Hermes AI 后台主守护网关，负责调度定时自动化流程、技能执行与本地服务。", "Primary Hermes AI background gateway scheduling automated workflows and local agent services."),
                impactSummary: L("停用后 Hermes 定时任务与后台 AI 机器人响应将停止工作。", "Disabling stops Hermes scheduled tasks and background agent workflows."),
                adviceSummary: L("主力 AI 自动化核心网关 · 日常使用建议保留", "Primary AI workflow gateway — keep enabled while in use"),
                triggerBadgeText: triggerBadge
            )
        }

        // 3. Antigravity ecosystem
        if low.contains("antigravity") {
            if low.contains("cdp-relay") {
                return LaunchAgentGuidance(
                    friendlyTitle: L("Antigravity · 浏览器 CDP 协同桥接", "Antigravity · Browser CDP Relay"),
                    tier: .keepRecommended,
                    roleSummary: L("为 Antigravity Agent 提供本地浏览器调试协议（CDP）中继通道。", "Provides local Chrome DevTools Protocol relay for Antigravity browser tasks."),
                    impactSummary: L("停用后 AI Agent 无法直接复用已登录的本地浏览器标签页。", "Disabling prevents AI agents from connecting to local browser tabs via CDP."),
                    adviceSummary: L("AI 浏览器协同桥接（仅数 MB）· 建议保留", "Lightweight AI browser bridge — recommended to keep"),
                    triggerBadgeText: triggerBadge
                )
            }
            if low.contains("dock-localization") || low.contains("contextmeter") {
                return LaunchAgentGuidance(
                    friendlyTitle: L("Antigravity · 程序坞汉化与状态辅助", "Antigravity · Dock Localization Helper"),
                    tier: .optionalOnDemand,
                    roleSummary: L("维护 Antigravity 程序坞中文名称与上下文状态辅助展示。", "Maintains localized Dock metadata and context meter integration for Antigravity."),
                    impactSummary: L("停用不影响 Antigravity 核心编码功能，仅恢复默认英文图标显示。", "Disabling does not affect coding features; only reverts Dock localization."),
                    adviceSummary: L("界面汉化辅助守护（轻量）· 可保留或按需停用", "UI localization helper — safe to keep or disable on demand"),
                    triggerBadgeText: triggerBadge
                )
            }
            return LaunchAgentGuidance(
                friendlyTitle: L("Antigravity · 主题与字体渲染守护", "Antigravity · Theme & Font Daemon"),
                tier: .optionalOnDemand,
                roleSummary: L("运行 \(payloadBase) 维护 Antigravity 编辑器自定义字体与界面主题样式。", "Runs \(payloadBase) to maintain custom editor fonts and theme styling in Antigravity."),
                impactSummary: L("停用可节省约 \(ByteFmt.compact(max(footprintBytes, 50_000_000))) Node 常驻内存，但更新后自定义字体/主题不再自动重注入。", "Disabling frees Node daemon RAM, though custom font/theme patches won't auto-reapply after updates."),
                adviceSummary: L("编辑器美化守护 · 需保持自定义字体时保留，追求极致省内存可停用", "Editor theme patcher — keep for custom fonts, or disable to save RAM"),
                triggerBadgeText: triggerBadge
            )
        }

        // 4. Claude local proxy & DNS relay
        if low.contains("claude") {
            if low.contains("browser-diagnostic") {
                return LaunchAgentGuidance(
                    friendlyTitle: L("Claude · 浏览器诊断辅助服务", "Claude · Browser Diagnostic Helper"),
                    tier: .optionalOnDemand,
                    roleSummary: L("用于排查 Claude 网页/连接故障的本地诊断脚本（\(payloadBase)）。", "Local diagnostic server (\(payloadBase)) for troubleshooting Claude browser connectivity."),
                    impactSummary: L("平时排障结束后无需常驻，停用不影响正常对话。", "Not needed during normal operation; safe to keep disabled unless debugging."),
                    adviceSummary: L("排障诊断辅助 · 平时建议保持停用", "Diagnostic utility — keep disabled when not troubleshooting"),
                    triggerBadgeText: triggerBadge
                )
            }
            let subRole = low.contains("dns") ? L("桌面端 DNS 解析中继", "Desktop DNS Relay") : L("本地固定代理转发服务", "Local Fixed Proxy")
            return LaunchAgentGuidance(
                friendlyTitle: "Claude · \(subRole)",
                tier: .keepRecommended,
                roleSummary: L("运行 \(payloadBase)，保障 Claude 客户端与接口的网络连通性与防阻断转发。", "Runs \(payloadBase) to maintain reliable local proxy/DNS routing for Claude."),
                impactSummary: L("停用后 Claude 桌面端或 CLI 可能出现连接超时、403 或域名解析失败。", "Disabling may cause connection timeouts or 403 errors in Claude desktop/CLI."),
                adviceSummary: L("Claude 网络连通核心组件 · 使用 Claude 时建议保留", "Core Claude connectivity relay — keep enabled if using Claude"),
                triggerBadgeText: triggerBadge
            )
        }

        // 5. One-off / batch build task scripts (e.g. com.grokbot.*, cursor-tasks, build*.sh, run-*.sh)
        if low.contains("grokbot") || low.contains("cursor-tasks") ||
            (!facts.keepAlive && facts.startIntervalSec == nil && !isRunning && (payloadBase.hasPrefix("run-") || payloadBase.hasPrefix("build"))) {
            return LaunchAgentGuidance(
                friendlyTitle: L("一次性构建/批处理任务 · \(payloadBase)", "One-Off Build/Task Script · \(payloadBase)"),
                tier: .idleScript,
                roleSummary: L("历史自动化或构建任务写入的登录自启脚本（\(facts.compactTargetDisplay)），当前并未运行。", "Historical batch/build script (\(facts.compactTargetDisplay)) registered with RunAtLoad, currently idle."),
                impactSummary: L("若任务早已完结，保留它会导致每次开机重新触发旧脚本，浪费启动资源。", "Leaving finished task plists active re-runs old build scripts on every macOS login."),
                adviceSummary: L("历史一次性任务脚本 · 若任务已完结建议停用或移至废纸篓", "Idle one-off task script — disable or move to Trash if task is finished"),
                triggerBadgeText: triggerBadge
            )
        }

        // 6. Codex / Typeless helpers
        if low.contains("typeless") || low.contains("codex") {
            let title = low.contains("typeless")
                ? L("Typeless · 本地状态巡检脚本", "Typeless · Local State Watcher")
                : L("Codex · 登录凭证提取同步", "Codex · Token Sync Script")
            return LaunchAgentGuidance(
                friendlyTitle: title,
                tier: .optionalOnDemand,
                roleSummary: L("后台运行 \(payloadBase) 维护对应工具的本地配置或凭证状态。", "Runs \(payloadBase) to sync or patch local tool configuration state."),
                impactSummary: L("不使用对应工具时停用可减少后台定时唤醒，需要时可随时一键重新启用。", "Safe to disable when you aren't using this tool to reduce periodic background wakeups."),
                adviceSummary: L("工具辅助脚本 · 常用则保留，不用时可按需停用", "Utility helper script — keep if actively used, or disable on demand"),
                triggerBadgeText: triggerBadge
            )
        }

        // 7. Auto-updaters (GoogleUpdater, EgoUpdater, Keystone, Sparkle)
        if low.contains("updater") || low.contains("keystone") || low.contains("sparkle") {
            let vendor = low.contains("google") ? "Google Chrome" : (low.contains("citro") || low.contains("ego") ? "Ego Browser" : humanizeLabel(label))
            return LaunchAgentGuidance(
                friendlyTitle: L("\(vendor) · 后台自动更新服务", "\(vendor) · Background Auto-Updater"),
                tier: .optionalOnDemand,
                roleSummary: L("定时在后台静默检查并下载 \(vendor) 的版本更新。", "Periodically checks for and stages \(vendor) software updates in the background."),
                impactSummary: L("停用不影响浏览器/软件正常打开使用，仅需定期在软件「关于」页手动检查更新。", "Disabling does not affect app usage; you can check for updates manually inside the app."),
                adviceSummary: L("后台更新器 · 追求零后台唤醒可停用，重视自动安全更新可保留", "Background updater — optional; disable to reduce periodic wakeups"),
                triggerBadgeText: triggerBadge
            )
        }

        // 8. Homebrew databases & dev daemons
        if low.contains("homebrew.mxcl.") || low.contains("postgres") || low.contains("redis") || low.contains("mysql") || low.contains("mongodb") {
            let svc = label.replacingOccurrences(of: "homebrew.mxcl.", with: "").uppercased()
            return LaunchAgentGuidance(
                friendlyTitle: L("Homebrew · \(svc) 本地数据库服务", "Homebrew · \(svc) Local Database"),
                tier: .optionalOnDemand,
                roleSummary: L("由 Homebrew 托管的本地开发数据库/缓存守护服务（\(facts.compactTargetDisplay)）。", "Local development database/cache daemon managed via Homebrew (\(facts.compactTargetDisplay))."),
                impactSummary: L("停用后依赖本地 \(svc) 的开发项目无法连库；不写相关项目时停用可节省常驻内存。", "Local projects requiring \(svc) won't connect while stopped; disabling saves RAM when not coding."),
                adviceSummary: L("开发基础设施 · 正在开发相关项目时保留，长期不用可停用", "Local dev database — keep while developing, or disable when idle"),
                triggerBadgeText: triggerBadge
            )
        }

        // 9. Network Proxy & VPN Privileged Helpers
        if low.contains("clash") || low.contains("mihomo") || low.contains("windscribe") || low.contains("surge") || low.contains("tailscale") {
            let appTitle = facts.resolvedAppName ?? humanizeLabel(label)
            return LaunchAgentGuidance(
                friendlyTitle: L("\(appTitle) · 网络代理与路由特权助手", "\(appTitle) · Network Proxy & VPN Helper"),
                tier: .keepRecommended,
                roleSummary: L("为网络代理/VPN 客户端提供系统路由表修改与 TUN 虚拟网卡接管权限。", "Privileged helper granting system proxy, routing, and TUN adapter access to \(appTitle)."),
                impactSummary: L("停用或移除后对应客户端无法开启增强/TUN 模式或系统级代理。", "Removing it prevents \(appTitle) from enabling TUN or system-wide routing."),
                adviceSummary: L("网络底层特权服务 · 仍在使用该代理软件时建议保留", "Network routing helper — keep enabled if you use \(appTitle)"),
                triggerBadgeText: triggerBadge
            )
        }

        // 10. Generic resolved app or third-party service
        let baseTitle: String = {
            if let appName = facts.resolvedAppName, !appName.isEmpty {
                return L("\(appName) · 后台自启动服务", "\(appName) · Background Login Service")
            }
            return L("\(humanizeLabel(label)) · 后台服务", "\(humanizeLabel(label)) · Background Agent")
        }()

        let tier: LaunchAdviceTier = isRunning ? .keepRecommended : .optionalOnDemand
        return LaunchAgentGuidance(
            friendlyTitle: baseTitle,
            tier: tier,
            roleSummary: L("第三方应用注册的后台代理/守护服务（执行目标：\(facts.compactTargetDisplay)）。", "Third-party background launch agent/daemon executing \(facts.compactTargetDisplay)."),
            impactSummary: L("停用后该软件不再随系统自动后台驻留；主程序通常仍可手动打开使用。", "Disabling stops automatic background launch; the main app can still be opened manually."),
            adviceSummary: isRunning
                ? L("正在后台运行（\(ByteFmt.compact(footprintBytes))）· 常用软件建议保留，不常用可停用", "Active in background (\(ByteFmt.compact(footprintBytes))) — keep if used daily, or disable")
                : L("当前未占内存 · 不常使用对应软件时可按需停用", "Currently sleeping (0 B) — disable on demand if rarely used"),
            triggerBadgeText: triggerBadge
        )
    }

    private static func buildTriggerBadge(facts: LaunchAgentParsedFacts) -> String {
        if facts.keepAlive {
            return L("常驻保活", "KeepAlive")
        }
        if let sec = facts.startIntervalSec, sec > 0 {
            if sec >= 3600 && sec % 3600 == 0 {
                return L("每 \(sec / 3600)h 唤醒", "Every \(sec / 3600)h")
            }
            if sec >= 60 && sec % 60 == 0 {
                return L("每 \(sec / 60)m 唤醒", "Every \(sec / 60)m")
            }
            return L("每 \(sec)s 唤醒", "Every \(sec)s")
        }
        if facts.runAtLoad {
            return L("登录自启", "RunAtLoad")
        }
        if facts.hasMachServices {
            return L("按需 XPC", "On-Demand XPC")
        }
        return L("手动触发", "Manual")
    }

    private static func humanizeLabel(_ label: String) -> String {
        let parts = label.split(separator: ".").map(String.init)
        let filtered = parts.filter { !["com", "org", "net", "io", "ai", "local", "app", "macos", "agent", "daemon", "helper"].contains($0.lowercased()) }
        if filtered.isEmpty { return label }
        return filtered.prefix(2).map { s in
            s.prefix(1).uppercased() + s.dropFirst()
        }.joined(separator: " ")
    }
}
