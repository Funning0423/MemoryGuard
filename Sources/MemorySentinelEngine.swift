import AppKit
import CoreGraphics
import Darwin
import Foundation
import SwiftUI

enum ProcessAnomalyKind: String, Equatable {
    case cpuSpinLeak
    case headlessZombie
    case orphanWorker
    case rendererBloat

    var badgeText: String {
        switch self {
        case .cpuSpinLeak: return "空转泄漏"
        case .headlessZombie: return "无窗驻留"
        case .orphanWorker: return "孤儿残骸"
        case .rendererBloat: return "渲染器膨胀"
        }
    }

    var badgeColor: Color {
        switch self {
        case .cpuSpinLeak: return .red
        case .headlessZombie: return .orange
        case .orphanWorker: return .purple
        case .rendererBloat: return .cyan
        }
    }
}

struct ProcessAnomalyItem: Identifiable {
    var id: String { app.id }
    let app: RunningAppMemoryItem
    let kind: ProcessAnomalyKind
    let reason: String
    let reclaimableBytes: Int64
    let isRendererOnlyRecycle: Bool
}

struct MemoryWavePoint: Identifiable {
    let id = UUID()
    let timestamp: TimeInterval
    let pressurePercent: Int
    let swapBytes: Int64
    let compressedBytes: Int64
    let availableBytes: Int64
}

enum FocusShieldProfile: String, CaseIterable, Identifiable {
    case aiCoding = "ai_coding"
    case mediaRender = "media_render"
    case lightOffice = "light_office"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aiCoding: return "AI 编程护航"
        case .mediaRender: return "视频/重算力护航"
        case .lightOffice: return "轻办公省电"
        }
    }

    var subtitle: String {
        switch self {
        case .aiCoding:
            return "锁定保护 Orca、Antigravity、Codex、Hermes 与代理，清理闲置娱乐/无窗应用与后台膨胀渲染器"
        case .mediaRender:
            return "锁定保护 Python/FFmpeg 渲染管线、当前终端与代理，最大化腾出连续物理内存防止 Swap 爆盘"
        case .lightOffice:
            return "保留企业微信、微信、浏览器与基础办公套件，回收闲置重型工具与后台空转进程"
        }
    }
}

struct FocusCandidateItem: Identifiable {
    var id: String { app.id }
    let app: RunningAppMemoryItem
    let reason: String
}

final class MemorySentinelEngine: ObservableObject {
    static let shared = MemorySentinelEngine()

    @Published var waveHistory: [MemoryWavePoint] = []
    @Published var anomalies: [ProcessAnomalyItem] = []
    @Published var healthScore: Int = 92
    @Published var healthLabel: String = "健康流畅"
    @Published var swapVelocityMBPerMin: Int = 0
    @Published var sentinelActionNote: String? = nil

    @Published var showFocusSheet: Bool = false
    @Published var selectedFocusProfile: FocusShieldProfile = .aiCoding
    @Published var focusCandidates: [FocusCandidateItem] = []
    @Published var checkedFocusIds: Set<String> = []

    @Published var hasCompletedTelemetryOnboarding: Bool = UserDefaults.standard.bool(forKey: "mg_telemetry_onboarding_done") {
        didSet { UserDefaults.standard.set(hasCompletedTelemetryOnboarding, forKey: "mg_telemetry_onboarding_done") }
    }
    @Published var telemetryConsentGranted: Bool = UserDefaults.standard.bool(forKey: "mg_telemetry_consent_granted") {
        didSet {
            UserDefaults.standard.set(telemetryConsentGranted, forKey: "mg_telemetry_consent_granted")
            if !telemetryConsentGranted {
                purgeTelemetryBuffers()
            } else {
                if !hasCompletedTelemetryOnboarding {
                    hasCompletedTelemetryOnboarding = true
                }
                SystemMonitorEngine.shared.refreshAll()
            }
        }
    }
    @Published var showTelemetryConsentSheet: Bool = false
    @Published var draftConsentChecked: Bool = false

    @Published var autoHealStuckSystemIndexers: Bool = UserDefaults.standard.object(forKey: "mg_auto_heal_stuck_indexers") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoHealStuckSystemIndexers, forKey: "mg_auto_heal_stuck_indexers") }
    }
    @Published var swapAlertEnabled: Bool = UserDefaults.standard.object(forKey: "mg_swap_alert_enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(swapAlertEnabled, forKey: "mg_swap_alert_enabled") }
    }
    @Published var swapAlertThresholdGB: Double = {
        let v = UserDefaults.standard.double(forKey: "mg_swap_alert_gb")
        return v >= 4.0 ? v : 10.0
    }() {
        didSet { UserDefaults.standard.set(swapAlertThresholdGB, forKey: "mg_swap_alert_gb") }
    }

    private let cpuLock = NSLock()
    private var prevProcCPUNs: [pid_t: (ns: UInt64, ts: TimeInterval)] = [:]
    private var shortcutsHighSpinStrikes: Int = 0
    private var lastWatchdogAlertAt: TimeInterval = 0

    private static let intentionalMenuBarApps: Set<String> = [
        "openmenubar", "menubarx", "flclash", "clash verge", "clashx",
        "windscribe", "vpn proxy master", "内存守护", "memory guard",
        "bartender", "ice", "raycast", "alfred", "stats", "orbstack"
    ]

    private static let protectedDaemonKeys: Set<String> = [
        "daemon:hermes", "daemon:fixed-proxy"
    ]

    func purgeTelemetryBuffers() {
        waveHistory.removeAll()
        anomalies.removeAll()
        swapVelocityMBPerMin = 0
        shortcutsHighSpinStrikes = 0
        cpuLock.lock()
        prevProcCPUNs.removeAll()
        cpuLock.unlock()
    }

    func presentFirstUseConsentIfNeeded() {
        guard !hasCompletedTelemetryOnboarding, !showTelemetryConsentSheet else { return }
        draftConsentChecked = telemetryConsentGranted
        showTelemetryConsentSheet = true
    }

    func confirmTelemetryOnboarding(granted: Bool) {
        hasCompletedTelemetryOnboarding = true
        draftConsentChecked = granted
        telemetryConsentGranted = granted
        showTelemetryConsentSheet = false
    }

    func setTelemetryConsentFromSettings(_ granted: Bool) {
        hasCompletedTelemetryOnboarding = true
        draftConsentChecked = granted
        telemetryConsentGranted = granted
    }

    /// Computes live per-PID CPU percentage using Mach `PROC_PIDTASKINFO` nanosecond deltas (0 subprocess overhead).
    func sampleCPUPercentByPid(pids: [pid_t]) -> [pid_t: Double] {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let numer = UInt64(max(1, timebase.numer))
        let denom = UInt64(max(1, timebase.denom))

        let now = Date().timeIntervalSince1970
        var nextMap: [pid_t: (ns: UInt64, ts: TimeInterval)] = [:]
        var result: [pid_t: Double] = [:]

        cpuLock.lock()
        let snapshotPrev = prevProcCPUNs
        cpuLock.unlock()

        for pid in pids where pid > 0 {
            var tinfo = proc_taskinfo()
            let sz = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &tinfo, sz) == sz else { continue }
            let rawTicks = tinfo.pti_total_user &+ tinfo.pti_total_system
            let cpuNs = (rawTicks / denom) &* numer
            nextMap[pid] = (cpuNs, now)

            if let prev = snapshotPrev[pid] {
                let dt = now - prev.ts
                if dt >= 0.25 && cpuNs >= prev.ns {
                    let pct = (Double(cpuNs - prev.ns) / (dt * 1_000_000_000.0)) * 100.0
                    result[pid] = min(999.0, max(0.0, pct))
                }
            }
        }
        cpuLock.lock()
        prevProcCPUNs = nextMap
        cpuLock.unlock()
        return result
    }

    /// Queries WindowServer for PIDs that currently own at least one normal layer-0 on-screen window.
    static func pidsWithVisibleLayer0Windows() -> Set<pid_t> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var pids: Set<pid_t> = []
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let ownerPid = entry[kCGWindowOwnerPID as String] as? Int32 else { continue }
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha > 0.05 {
                pids.insert(ownerPid)
            }
        }
        return pids
    }

    func classifyQuickAnomaly(
        name: String, key: String, bundlePath: String?, footprintBytes: Int64,
        cpuPercent: Double, hasWindow: Bool, isFrontmost: Bool, isOrphan: Bool, canTerminate: Bool
    ) -> ProcessAnomalyKind? {
        guard canTerminate else { return nil }
        let low = name.lowercased()
        if Self.protectedDaemonKeys.contains(key) || low.contains("orca") || low.contains("antigravity") {
            return nil
        }

        // 1. CPU spin + memory bloat (e.g. Shortcuts.app WorkflowKit 99.5% CPU + 1.9 GB headless loop)
        if !hasWindow && !isFrontmost && cpuPercent >= 72.0 && footprintBytes >= 314_572_800 {
            return .cpuSpinLeak
        }

        // 2. Detached orphan dev/CLI remnant (PPID == 1, non-bundle CLI script/worker)
        if isOrphan && bundlePath == nil && footprintBytes >= 134_217_728 {
            return .orphanWorker
        }

        // 3. Headless GUI zombie: regular .app with 0 visible windows, not frontmost, not a menu-bar tool, hoarding >= 520 MB
        if let bp = bundlePath,
           (bp.hasPrefix("/Applications/") || bp.hasPrefix("/System/Applications/")),
           !hasWindow && !isFrontmost && !Self.intentionalMenuBarApps.contains(low) && !low.contains("chatgpt") {
            if footprintBytes >= 545_259_520 {
                return .headlessZombie
            }
        }
        return nil
    }

    func ingestTelemetry(mem: MemorySnapshot, apps: [RunningAppMemoryItem]) {
        guard telemetryConsentGranted else { return }
        let now = Date().timeIntervalSince1970
        if waveHistory.last == nil || (now - (waveHistory.last?.timestamp ?? 0)) >= 2.5 {
            waveHistory.append(MemoryWavePoint(
                timestamp: now,
                pressurePercent: mem.pressurePercent,
                swapBytes: mem.swapUsedBytes,
                compressedBytes: mem.compressedBytes,
                availableBytes: mem.availableBytes
            ))
            if waveHistory.count > 48 {
                waveHistory.removeFirst(waveHistory.count - 48)
            }
        }

        // Compute Swap velocity (MB/min) over the rolling window (~30s..140s)
        if let first = waveHistory.first, let last = waveHistory.last, (last.timestamp - first.timestamp) >= 12.0 {
            let dtMin = (last.timestamp - first.timestamp) / 60.0
            let deltaMB = Double(last.swapBytes - first.swapBytes) / 1_048_576.0
            swapVelocityMBPerMin = Int(round(deltaMB / dtMin))
        } else {
            swapVelocityMBPerMin = 0
        }

        // Compute Apple Silicon Unified Memory Health Score (0..100)
        let swapGB = Double(mem.swapUsedBytes) / 1_073_741_824.0
        let compRatio = mem.totalBytes > 0 ? Double(mem.compressedBytes) / Double(mem.totalBytes) : 0.0
        var score = 100.0
        score -= max(0.0, Double(mem.pressurePercent - 25) * 0.68)
        score -= min(28.0, swapGB * 2.4)
        score -= min(15.0, compRatio * 36.0)
        let clampedScore = min(99, max(12, Int(round(score))))
        healthScore = clampedScore
        if clampedScore >= 80 {
            healthLabel = "健康充沛"
        } else if clampedScore >= 58 {
            healthLabel = "轻度压缩"
        } else if clampedScore >= 38 {
            healthLabel = "交换承压"
        } else {
            healthLabel = "高危过载 · 磨损 SSD"
        }

        // Build actionable anomaly prescriptions
        var detected: [ProcessAnomalyItem] = []
        for app in apps {
            if let kind = app.anomalyBadge {
                let reasonText: String
                switch kind {
                case .cpuSpinLeak:
                    reasonText = "后台无窗口持续高负载（CPU \(Int(round(app.cpuPercent)))%），疑似索引或线程死循环泄漏"
                case .headlessZombie:
                    reasonText = "当前无任何打开窗口，仍在后台静默驻留 \(ByteFmt.compact(app.footprintBytes)) 物理内存"
                case .orphanWorker:
                    reasonText = "父终端或任务已退出的孤儿后台进程（PPID=1），可安全回收"
                case .rendererBloat:
                    reasonText = "后台闲置渲染子进程膨胀"
                }
                detected.append(ProcessAnomalyItem(
                    app: app, kind: kind, reason: reasonText,
                    reclaimableBytes: app.footprintBytes, isRendererOnlyRecycle: false
                ))
            } else if !app.isFrontmost && !app.isProtectedDevApp && app.canTerminate {
                let rendererSubs = app.subProcesses.filter { !$0.isMainProcess && ($0.title.contains("Renderer") || $0.title.contains("WebContent")) }
                let rendererBytes = rendererSubs.reduce(Int64(0)) { $0 + $1.footprintBytes }
                if rendererBytes >= 943_718_400 {
                    detected.append(ProcessAnomalyItem(
                        app: app, kind: .rendererBloat,
                        reason: "后台网页/小程序渲染子进程膨胀（共 \(rendererSubs.count) 个渲染器占 \(ByteFmt.compact(rendererBytes))），可仅回收渲染器而不退出主程序",
                        reclaimableBytes: rendererBytes, isRendererOnlyRecycle: true
                    ))
                }
            }
        }
        anomalies = detected
    }

    func healAnomaly(_ item: ProcessAnomalyItem) {
        if item.isRendererOnlyRecycle {
            let targets = item.app.subProcesses.filter { !$0.isMainProcess && ($0.title.contains("Renderer") || $0.title.contains("WebContent")) }
            var freedEst: Int64 = 0
            for sub in targets where sub.canTerminate {
                kill(sub.pid, SIGTERM)
                freedEst += sub.footprintBytes
            }
            sentinelActionNote = "已无损回收「\(item.app.name)」的 \(targets.count) 个后台网页渲染子进程（预计释放 \(ByteFmt.compact(freedEst))，主程序与登录态保留）"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                SystemMonitorEngine.shared.refreshAll()
            }
        } else {
            SystemMonitorEngine.shared.quitApp(item.app, force: item.kind == .cpuSpinLeak)
            sentinelActionNote = "已定点终止异常进程「\(item.app.name)」（释放约 \(ByteFmt.compact(item.reclaimableBytes))）"
        }
    }

    func healAllAnomalies() {
        let current = anomalies
        guard !current.isEmpty else { return }
        var totalEst: Int64 = 0
        for item in current {
            totalEst += item.reclaimableBytes
            if item.isRendererOnlyRecycle {
                let targets = item.app.subProcesses.filter { !$0.isMainProcess && ($0.title.contains("Renderer") || $0.title.contains("WebContent")) }
                for sub in targets where sub.canTerminate { kill(sub.pid, SIGTERM) }
            } else {
                SystemMonitorEngine.shared.quitApp(item.app, force: item.kind == .cpuSpinLeak)
            }
        }
        sentinelActionNote = "已一键自愈 \(current.count) 项异常内存占用（预计回收 \(ByteFmt.compact(totalEst)) 物理内存）"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            SystemMonitorEngine.shared.refreshAll()
        }
    }

    func prepareFocusShield(profile: FocusShieldProfile? = nil) {
        if let p = profile { selectedFocusProfile = p }
        let prof = selectedFocusProfile
        let apps = SystemMonitorEngine.shared.topApps

        var candidates: [FocusCandidateItem] = []
        var autoChecked: Set<String> = []

        for app in apps where app.canTerminate && !app.isFrontmost && app.footprintBytes >= 83_886_080 {
            let low = app.name.lowercased()
            if Self.protectedDaemonKeys.contains(app.id) || low.contains("内存守护") || low.contains("memory guard") {
                continue
            }

            switch prof {
            case .aiCoding:
                if low.contains("orca") || low.contains("antigravity") || low.contains("chatgpt") || low.contains("codex") || low.contains("iterm") || low.contains("terminal") {
                    continue
                }
                let isOptional = !app.hasVisibleWindow || ["抖音", "腾讯视频", "音乐", "music", "快捷指令", "shortcuts", "豆包", "doubao", "grok", "ego", "openmenubar", "mumu"].contains(where: { low.contains($0) })
                candidates.append(FocusCandidateItem(app: app, reason: !app.hasVisibleWindow ? "后台无窗口驻留" : "非核心开发辅助应用"))
                if isOptional { autoChecked.insert(app.id) }

            case .mediaRender:
                if app.id.hasPrefix("script:") || low.contains("ffmpeg") || low.contains("antigravity") || low.contains("orca") || low.contains("terminal") {
                    continue
                }
                candidates.append(FocusCandidateItem(app: app, reason: "暂停后台常驻以释放连续物理内存防 Swap"))
                if !low.contains("微信") && !low.contains("wechat") {
                    autoChecked.insert(app.id)
                }

            case .lightOffice:
                if low.contains("企业微信") || low == "微信" || low == "wechat" || low.contains("wps") || low.contains("safari") || low.contains("alimail") {
                    continue
                }
                candidates.append(FocusCandidateItem(app: app, reason: "非基础办公套件，回收以降低发热与功耗"))
                if !app.isProtectedDevApp { autoChecked.insert(app.id) }
            }
        }

        focusCandidates = candidates
        checkedFocusIds = autoChecked
        showFocusSheet = true
    }

    var selectedFocusReclaimBytes: Int64 {
        focusCandidates
            .filter { checkedFocusIds.contains($0.id) }
            .reduce(0) { $0 + $1.app.footprintBytes }
    }

    func executeFocusShield() {
        let chosen = focusCandidates.filter { checkedFocusIds.contains($0.id) }
        var total: Int64 = 0
        for item in chosen {
            total += item.app.footprintBytes
            SystemMonitorEngine.shared.quitApp(item.app, force: false)
        }
        SystemMonitorEngine.shared.reclaimInactiveMemory()
        showFocusSheet = false
        if !chosen.isEmpty {
            sentinelActionNote = "已启用「\(selectedFocusProfile.title)」：安全关闭 \(chosen.count) 款后台应用，释放约 \(ByteFmt.string(total)) 内存"
        }
    }

    /// Lightweight passive background check (piggybacks on existing 36s status-bar tick; 0 extra timers).
    func evaluatePassiveBackgroundWatchdog(onBanner: @escaping (_ title: String, _ subtitle: String, _ isAlert: Bool) -> Void) {
        guard telemetryConsentGranted else { return }
        let now = Date().timeIntervalSince1970

        // 1. Auto-heal known macOS Shortcuts.app headless WorkflowKit/ToolKit indexing infinite spin-leak!
        if autoHealStuckSystemIndexers {
            let apps = SystemMonitorEngine.readTopMemoryApps(limit: 16)
            if let sc = apps.first(where: { $0.bundlePath == "/System/Applications/Shortcuts.app" }) {
                if !sc.hasVisibleWindow && !sc.isFrontmost && sc.cpuPercent >= 70.0 && sc.footprintBytes >= 838_860_800 {
                    shortcutsHighSpinStrikes += 1
                    if shortcutsHighSpinStrikes >= 2 {
                        shortcutsHighSpinStrikes = 0
                        for p in sc.pids { kill(p, SIGTERM) }
                        onBanner(
                            "内存守护 · 已自动拦截失控进程",
                            "「快捷指令」后台无窗空转（占 \(ByteFmt.compact(sc.footprintBytes)) · CPU \(Int(round(sc.cpuPercent)))%），已安全终止",
                            false
                        )
                        return
                    }
                } else {
                    shortcutsHighSpinStrikes = 0
                }
            } else {
                shortcutsHighSpinStrikes = 0
            }
        }

        // 2. Swap Thrashing Alert (30-min cooldown)
        if swapAlertEnabled && (now - lastWatchdogAlertAt >= 1800) {
            let mem = SystemMonitorEngine.readMemory()
            let thBytes = Int64(swapAlertThresholdGB * 1_073_741_824.0)
            if mem.swapUsedBytes >= thBytes {
                lastWatchdogAlertAt = now
                onBanner(
                    "内存交换区过载预警 · Swap \(ByteFmt.compact(mem.swapUsedBytes))",
                    "物理内存不足正高频读写 SSD，点击打开「专注护航」或清理异常进程",
                    true
                )
            }
        }
    }
}
