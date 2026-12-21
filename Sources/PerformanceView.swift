import AppKit
import Darwin
import SwiftUI

enum LaunchAgentScope: String, CaseIterable, Identifiable {
    case userAgents
    case systemAgents
    case systemDaemons

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userAgents: return L("用户自启动 (~/Library/LaunchAgents)", "User LaunchAgents (~/Library/LaunchAgents)")
        case .systemAgents: return L("系统全局代理 (/Library/LaunchAgents)", "Global LaunchAgents (/Library/LaunchAgents)")
        case .systemDaemons: return L("系统后台守护 (/Library/LaunchDaemons)", "System LaunchDaemons (/Library/LaunchDaemons)")
        }
    }

    var isSystemScope: Bool {
        self != .userAgents
    }
}

struct LaunchAgentEntry: Identifiable {
    let id: String
    let scope: LaunchAgentScope
    var isSystemScope: Bool { scope.isSystemScope }
    let label: String
    let plistURL: URL
    let facts: LaunchAgentParsedFacts
    let isLoaded: Bool
    let runningPid: pid_t?
    let footprintBytes: Int64
    let isSelfGuard: Bool

    var guidance: LaunchAgentGuidance {
        LaunchAgentIntelligence.evaluateGuidance(
            label: label,
            facts: facts,
            isLoaded: isLoaded,
            runningPid: runningPid,
            footprintBytes: footprintBytes
        )
    }
}

enum PerformanceConfirmAction: Identifiable {
    case trashAgent(LaunchAgentEntry)
    case batchDisableIdle(Int)

    var id: String {
        switch self {
        case .trashAgent(let ag): return "trash:\(ag.id)"
        case .batchDisableIdle: return "batchDisableIdle"
        }
    }
}

final class PerformanceViewModel: ObservableObject {
    @Published var agents: [LaunchAgentEntry] = []
    @Published var filterMode: LaunchAgentFilterMode = .all
    @Published var searchText: String = ""
    @Published var expandedIds: Set<String> = []
    @Published var confirmAction: PerformanceConfirmAction? = nil
    @Published var toastMessage: String? = nil
    @Published var runningTaskKey: String? = nil

    var filterCounts: (all: Int, running: Int, opt: Int, keep: Int) {
        let all = agents.count
        let running = agents.filter { ($0.runningPid ?? 0) > 0 }.count
        let opt = agents.filter { !$0.isSelfGuard && $0.guidance.tier.isActionableOptimization }.count
        let keep = agents.filter { $0.isSelfGuard || $0.guidance.tier == .keepRecommended }.count
        return (all, running, opt, keep)
    }

    var activeIdleOrOrphanAgents: [LaunchAgentEntry] {
        agents.filter {
            !$0.isSelfGuard &&
            ($0.guidance.tier == .idleScript || $0.guidance.tier == .orphanOrBroken)
        }
    }

    var loadedUserIdleScripts: [LaunchAgentEntry] {
        agents.filter {
            !$0.isSystemScope && !$0.isSelfGuard && $0.isLoaded &&
            ($0.guidance.tier == .idleScript || $0.guidance.tier == .orphanOrBroken)
        }
    }

    var filteredAgents: [LaunchAgentEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return agents.filter { ag in
            let g = ag.guidance
            let modeMatch: Bool = {
                switch filterMode {
                case .all: return true
                case .running: return (ag.runningPid ?? 0) > 0
                case .optimizable: return !ag.isSelfGuard && g.tier.isActionableOptimization
                case .keep: return ag.isSelfGuard || g.tier == .keepRecommended
                }
            }()
            guard modeMatch else { return false }
            guard !q.isEmpty else { return true }
            let hay = "\(ag.label) \(g.friendlyTitle) \(g.adviceSummary) \(ag.facts.fullCommandDisplay)".lowercased()
            return hay.contains(q)
        }
    }

    func toggleExpanded(_ id: String) {
        if expandedIds.contains(id) {
            expandedIds.remove(id)
        } else {
            expandedIds.insert(id)
        }
    }

    func loadLaunchAgents() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let fm = FileManager.default
            let roots: [(LaunchAgentScope, URL)] = [
                (.userAgents, home.appendingPathComponent("Library/LaunchAgents")),
                (.systemAgents, URL(fileURLWithPath: "/Library/LaunchAgents")),
                (.systemDaemons, URL(fileURLWithPath: "/Library/LaunchDaemons"))
            ]

            let loadedOut = Self.runCmd("/bin/launchctl", ["list"])
            var loadedPidMap: [String: pid_t?] = [:]
            for line in loadedOut.split(whereSeparator: \.isNewline) {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard cols.count >= 3 else { continue }
                let label = String(cols[2])
                if label == "Label" { continue }
                loadedPidMap[label] = pid_t(cols[0])
            }

            var list: [LaunchAgentEntry] = []
            for (scope, dir) in roots {
                guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
                for url in files where url.pathExtension == "plist" {
                    guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
                    let label = (dict["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
                    if label.hasPrefix("com.apple.") { continue }
                    let facts = LaunchAgentIntelligence.analyzePlist(dict: dict, label: label, plistURL: url)
                    let isLoaded = loadedPidMap.keys.contains(label)
                    let pidOpt = loadedPidMap[label] ?? nil
                    let memBytes: Int64 = (pidOpt != nil && pidOpt! > 0) ? Self.pidFootprint(pidOpt!) : 0

                    list.append(LaunchAgentEntry(
                        id: url.path, scope: scope, label: label, plistURL: url, facts: facts,
                        isLoaded: isLoaded, runningPid: pidOpt, footprintBytes: memBytes,
                        isSelfGuard: label.hasSuffix(".disk-guard") || label.hasSuffix(".macos-disk-guard") || label == "com.funning0423.memory-guard.login"
                    ))
                }
            }
            list.sort { a, b in
                let aRun = (a.runningPid ?? 0) > 0
                let bRun = (b.runningPid ?? 0) > 0
                if a.guidance.tier == .orphanOrBroken && b.guidance.tier != .orphanOrBroken { return true }
                if b.guidance.tier == .orphanOrBroken && a.guidance.tier != .orphanOrBroken { return false }
                if aRun != bRun { return aRun && !bRun }
                if a.footprintBytes != b.footprintBytes { return a.footprintBytes > b.footprintBytes }
                if a.isLoaded != b.isLoaded { return a.isLoaded && !b.isLoaded }
                return a.label < b.label
            }
            DispatchQueue.main.async { self?.agents = list }
        }
    }

    private static func pidFootprint(_ pid: pid_t) -> Int64 {
        var rusage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &rusage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? Int64(rusage.ri_phys_footprint) : 0
    }

    func toggleAgent(_ item: LaunchAgentEntry) {
        guard !item.isSystemScope else {
            NSWorkspace.shared.selectFile(item.plistURL.path, inFileViewerRootedAtPath: "")
            return
        }
        let uid = getuid()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if item.isLoaded {
                _ = Self.runCmd("/bin/launchctl", ["bootout", "gui/\(uid)", item.plistURL.path])
            } else {
                _ = Self.runCmd("/bin/launchctl", ["bootstrap", "gui/\(uid)", item.plistURL.path])
            }
            DispatchQueue.main.async {
                self?.toastMessage = item.isLoaded
                    ? L("已停用后台项：\(item.guidance.friendlyTitle)", "Disabled: \(item.guidance.friendlyTitle)")
                    : L("已启用后台项：\(item.guidance.friendlyTitle)", "Enabled: \(item.guidance.friendlyTitle)")
                self?.loadLaunchAgents()
            }
        }
    }

    func trashUserAgentPlist(_ item: LaunchAgentEntry) {
        guard !item.isSystemScope, !item.isSelfGuard else { return }
        var st = stat()
        guard lstat(item.plistURL.path, &st) == 0, st.st_uid == getuid(), (st.st_mode & S_IFMT) != S_IFLNK else { return }
        let uid = getuid()
        let title = item.guidance.friendlyTitle
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if item.isLoaded {
                _ = Self.runCmd("/bin/launchctl", ["bootout", "gui/\(uid)", item.plistURL.path])
            }
            let ok = (try? FileManager.default.trashItem(at: item.plistURL, resultingItemURL: nil)) != nil
            DispatchQueue.main.async {
                if ok {
                    self?.toastMessage = L("已停用并将「\(title)」配置移至废纸篓（随时可在废纸篓放回）",
                                           "Unloaded and moved \"\(title)\" plist to Trash (restorable anytime)")
                }
                self?.loadLaunchAgents()
            }
        }
    }

    func batchDisableIdleUserScripts() {
        let targets = loadedUserIdleScripts
        guard !targets.isEmpty else { return }
        let uid = getuid()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for t in targets {
                _ = Self.runCmd("/bin/launchctl", ["bootout", "gui/\(uid)", t.plistURL.path])
            }
            DispatchQueue.main.async {
                self?.toastMessage = L("已一键停用 \(targets.count) 项闲置/失效登录自启脚本",
                                       "Disabled \(targets.count) idle or broken login scripts")
                self?.loadLaunchAgents()
            }
        }
    }

    func askAI(for item: LaunchAgentEntry) {
        let g = item.guidance
        AIProcessAdvisor.shared.inspectLaunchAgent(
            title: g.friendlyTitle,
            label: item.label,
            pid: item.runningPid,
            bytes: item.footprintBytes,
            safetyLevel: g.tier.aiSafetyLevel,
            safetyTitle: g.tier.badgeText,
            role: g.roleSummary,
            impact: g.impactSummary,
            recommendation: g.adviceSummary,
            commandSummary: item.facts.fullCommandDisplay
        )
    }

    func runMaintenance(key: String, title: String, bin: String, args: [String]) {
        guard runningTaskKey == nil else { return }
        runningTaskKey = key
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.runCmd(bin, args)
            DispatchQueue.main.async {
                self?.runningTaskKey = nil
                self?.toastMessage = L("已完成：\(title)", "Completed: \(title)")
            }
        }
    }

    private static func runCmd(_ bin: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

struct PerformanceView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @StateObject private var vm = PerformanceViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let msg = vm.toastMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(msg).font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                        Spacer()
                        Button(action: { vm.toastMessage = nil }) {
                            Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.tertiary)
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                }

                Text(L("macOS 系统维护例程", "macOS System Maintenance Routines"))
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 12) {
                    maintCard(key: "dns", icon: "network", title: L("刷新 DNS 缓存", "Flush DNS Cache"), desc: L("解决域名解析异常或网页连接缓慢", "Fix stale domain resolution or slow connections")) {
                        vm.runMaintenance(key: "dns", title: L("刷新 DNS 解析缓存", "Flush DNS Cache"), bin: "/usr/bin/dscacheutil", args: ["-flushcache"])
                    }
                    maintCard(key: "ql", icon: "eye", title: L("重建快速预览缓存", "Rebuild QuickLook Cache"), desc: L("修复访达空格预览与文件缩略图错乱", "Repair broken Finder thumbnails & QuickLook previews")) {
                        vm.runMaintenance(key: "ql", title: L("重建 QuickLook 缩略图缓存", "Rebuild QuickLook Cache"), bin: "/usr/bin/qlmanage", args: ["-r", "cache"])
                    }
                    maintCard(key: "font", icon: "paintbrush.pointed", title: L("清理用户字体缓存", "Clear User Font Cache"), desc: L("修复软件字体渲染发虚或乱码问题", "Fix garbled or blurry user font rendering")) {
                        vm.runMaintenance(key: "font", title: L("清理用户级字体缓存数据库", "Clear User Font Database"), bin: "/usr/bin/atsutil", args: ["databases", "-removeUser"])
                    }
                }

                headerAndFilterSection

                if !vm.activeIdleOrOrphanAgents.isEmpty && vm.filterMode != .keep {
                    smartDiagnosticBanner
                }

                let displayed = vm.filteredAgents
                if displayed.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.shield").font(.system(size: 28)).foregroundStyle(.secondary)
                        Text(L("当前筛选条件下没有匹配的后台自启动项", "No background launch items match the current filter"))
                            .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else {
                    ForEach(LaunchAgentScope.allCases) { sc in
                        let group = displayed.filter { $0.scope == sc }
                        if !group.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(L("\(sc.title) · \(group.count) 项", "\(sc.title) · \(group.count)"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                VStack(spacing: 0) {
                                    ForEach(Array(group.enumerated()), id: \.element.id) { idx, ag in
                                        agentRow(ag)
                                        if idx < group.count - 1 { Divider().padding(.leading, 56) }
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.025)))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear { if vm.agents.isEmpty { vm.loadLaunchAgents() } }
        .alert(item: $vm.confirmAction) { action in
            switch action {
            case .trashAgent(let target):
                return Alert(
                    title: Text(L("移除自启动项「\(target.guidance.friendlyTitle)」？", "Move \"\(target.guidance.friendlyTitle)\" Plist to Trash?")),
                    message: Text(L("将先安全卸载后台服务，再把配置文件（\(target.plistURL.lastPathComponent)）移入废纸篓。需要时可在废纸篓随时还原。",
                                    "Unloads the agent first and moves \(target.plistURL.lastPathComponent) to Trash (restorable anytime).")),
                    primaryButton: .destructive(Text(L("移至废纸篓", "Move to Trash"))) {
                        vm.trashUserAgentPlist(target)
                    },
                    secondaryButton: .cancel(Text(L("取消", "Cancel")))
                )
            case .batchDisableIdle(let count):
                return Alert(
                    title: Text(L("一键停用全部闲置登录脚本？", "Disable All Idle Login Scripts?")),
                    message: Text(L("仅停用已识别为历史一次性任务或路径失效的用户级自启项，保留所有正在运行的核心服务与配置文件（可随时重新启用）。",
                                    "Only unloads idle one-off task scripts and broken plists under ~/Library/LaunchAgents. All active services and plist files remain intact.")),
                    primaryButton: .destructive(Text(L("确认停用 (\(count) 项)", "Disable (\(count))"))) {
                        vm.batchDisableIdleUserScripts()
                    },
                    secondaryButton: .cancel(Text(L("取消", "Cancel")))
                )
            }
        }
    }

    private var headerAndFilterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("全域自启动代理与后台守护服务（共 \(vm.agents.count) 项）",
                           "LaunchAgents & Background Daemons (\(vm.agents.count))"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L("自动识别所属软件、真实执行脚本与物理内存占用，并提供分级处理建议（点击任意行可展开完整命令与停用影响）",
                           "Identifies parent app, target script, live RAM footprint & actionable advice (click any row to inspect full command & impact)"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: { vm.loadLaunchAgents() }) {
                    Label(L("刷新", "Refresh"), systemImage: "arrow.clockwise").font(.system(size: 11.5))
                }.buttonStyle(.bordered).controlSize(.small).fixedSize()
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    filterPillsBar
                    Spacer(minLength: 8)
                    searchBox(width: 220)
                }
                VStack(alignment: .leading, spacing: 8) {
                    filterPillsBar
                    searchBox(width: nil)
                }
            }
        }
    }

    private var filterPillsBar: some View {
        let counts = vm.filterCounts
        return HStack(spacing: 4) {
            ForEach(LaunchAgentFilterMode.allCases) { mode in
                let active = (vm.filterMode == mode)
                Button(action: { vm.filterMode = mode }) {
                    Text(mode.title(counts: counts))
                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(active ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                                .shadow(color: active ? Color.black.opacity(0.08) : .clear, radius: 1.5, x: 0, y: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
        .fixedSize()
    }

    private func searchBox(width: CGFloat?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
            TextField(L("筛选名称、标识符或脚本…", "Filter by app, label or script…"), text: $vm.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !vm.searchText.isEmpty {
                Button(action: { vm.searchText = "" }) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var smartDiagnosticBanner: some View {
        let orphanCount = vm.agents.filter { !$0.isSelfGuard && $0.guidance.tier == .orphanOrBroken }.count
        let idleCount = vm.agents.filter { !$0.isSelfGuard && $0.guidance.tier == .idleScript }.count
        let loadedIdle = vm.loadedUserIdleScripts.count
        return HStack(spacing: 10) {
            Image(systemName: orphanCount > 0 ? "exclamationmark.triangle.fill" : "sparkles")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(orphanCount > 0 ? Color.red : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("自启动智能巡检建议", "Startup Intelligence Recommendations"))
                    .font(.system(size: 12, weight: .semibold))
                Text(L("识别出 \(orphanCount > 0 ? "\(orphanCount) 项卸载残留/路径失效项" : "")\(orphanCount > 0 && idleCount > 0 ? "、" : "")\(idleCount > 0 ? "\(idleCount) 项历史一次性闲置脚本" : "")，建议停用或移至废纸篓以加快登录并保持系统干净。",
                       "Detected \(orphanCount) uninstalled/broken leftover(s) and \(idleCount) idle one-off login script(s). Disabling or trashing them keeps login clean."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if vm.filterMode != .optimizable {
                Button(L("仅看可优化项", "Show Optimizable")) { vm.filterMode = .optimizable }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            }
            if loadedIdle > 0 {
                Button(L("一键停用闲置 (\(loadedIdle))", "Disable Idle (\(loadedIdle))")) {
                    vm.confirmAction = .batchDisableIdle(loadedIdle)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.orange.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.7))
    }

    private func agentRow(_ ag: LaunchAgentEntry) -> some View {
        let g = ag.guidance
        let isRunning = (ag.runningPid ?? 0) > 0
        let isExp = vm.expandedIds.contains(ag.id)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExp ? 90 : 0))
                    .frame(width: 11)

                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: ag.facts.icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                    Circle()
                        .fill(isRunning ? Color.green : (ag.isLoaded ? Color.cyan : Color.secondary.opacity(0.45)))
                        .frame(width: 8.5, height: 8.5)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(g.friendlyTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .layoutPriority(2)

                        Text(g.tier.badgeText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(g.tier.badgeColor)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Capsule().fill(g.tier.badgeColor.opacity(0.13)))
                            .fixedSize()
                    }

                    HStack(spacing: 6) {
                        if ag.isSelfGuard {
                            Text(L("0 MB 微哨兵", "0 MB Micro-Gate"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                .fixedSize()
                        } else if let pid = ag.runningPid, pid > 0 {
                            Text(verbatim: "PID \(pid)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5.5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                                .fixedSize()
                        }

                        Text(g.triggerBadgeText)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.045)))
                            .fixedSize()

                        Text(ag.label)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Text(g.adviceSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(ag.facts.compactTargetDisplay)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    VStack(alignment: .trailing, spacing: 2) {
                        if ag.footprintBytes > 0 {
                            Text(ByteFmt.compact(ag.footprintBytes))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(ag.footprintBytes >= 209_715_200 ? Color.orange : .primary)
                        } else if ag.isLoaded {
                            Text(L("按需休眠 (0 B)", "Sleeping (0 B)"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        } else {
                            Text(L("已停用", "Disabled"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .fixedSize()

                    Button(action: { vm.askAI(for: ag) }) {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles").font(.system(size: 9.5, weight: .semibold))
                            Text(L("问 AI", "Ask AI")).font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(L("问问 AI：这个自启动项起什么作用？停用会有什么影响？", "Ask AI: Role & impact of disabling this launch item"))

                    Button(action: { NSWorkspace.shared.selectFile(ag.plistURL.path, inFileViewerRootedAtPath: "") }) {
                        Image(systemName: "folder").font(.system(size: 11.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L("在访达中定位 plist", "Reveal plist in Finder"))
                    .accessibilityLabel(L("在访达中定位 plist", "Reveal plist in Finder"))

                    if !ag.isSystemScope && !ag.isSelfGuard && (g.tier == .orphanOrBroken || g.tier == .idleScript || !ag.isLoaded) {
                        Button(action: { vm.confirmAction = .trashAgent(ag) }) {
                            Image(systemName: "trash").font(.system(size: 11.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.red.opacity(0.8))
                        .help(L("停用并将 plist 移至废纸篓", "Unload & move plist to Trash"))
                        .accessibilityLabel(L("移至废纸篓", "Move to Trash"))
                    }

                    if !ag.isSystemScope {
                        Button(ag.isLoaded ? L("停用", "Disable") : L("启用", "Enable")) { vm.toggleAgent(ag) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                    } else {
                        Button(L("定位管理", "Reveal")) { vm.toggleAgent(ag) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.16)) { vm.toggleExpanded(ag.id) }
            }
            .contextMenu {
                Button { vm.askAI(for: ag) } label: {
                    Label(L("✦ 问问 AI：服务作用与停用影响", "✦ Ask AI: Service Role & Disable Impact"), systemImage: "sparkles")
                }
                Button(isExp ? L("收起完整命令与详情", "Collapse Details") : L("展开完整命令与详情", "Show Full Command & Details")) {
                    vm.toggleExpanded(ag.id)
                }
                Button { NSWorkspace.shared.selectFile(ag.plistURL.path, inFileViewerRootedAtPath: "") } label: {
                    Label(L("在访达中显示 Plist 配置文件", "Reveal Plist in Finder"), systemImage: "folder")
                }
                if !ag.isSystemScope && !ag.isSelfGuard {
                    Divider()
                    Button(role: .destructive) { vm.confirmAction = .trashAgent(ag) } label: {
                        Label(L("卸载并将 Plist 移至废纸篓…", "Unload & Move Plist to Trash…"), systemImage: "trash")
                    }
                }
            }

            if isExp {
                agentExpandedDetail(ag, guidance: g)
            }
        }
    }

    private func agentExpandedDetail(_ ag: LaunchAgentEntry, guidance g: LaunchAgentGuidance) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            detailLine(label: L("功能作用", "Role"), value: g.roleSummary)
            detailLine(label: L("停用影响", "Disable Impact"), value: g.impactSummary)
            detailLine(label: L("完整命令", "Full Command"), value: ag.facts.fullCommandDisplay, mono: true)
            detailLine(label: L("配置文件", "Plist File"), value: ag.plistURL.path, mono: true)

            HStack(spacing: 10) {
                if !ag.facts.payloadPath.isEmpty && FileManager.default.fileExists(atPath: ag.facts.payloadPath) {
                    Button(L("在访达定位执行脚本/程序", "Reveal Target Binary/Script")) {
                        NSWorkspace.shared.selectFile(ag.facts.payloadPath, inFileViewerRootedAtPath: "")
                    }
                    .controlSize(.mini)
                }
                Button(L("复制完整命令", "Copy Command")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ag.facts.fullCommandDisplay, forType: .string)
                }
                .controlSize(.mini)

                if !ag.isSystemScope && !ag.isSelfGuard {
                    Button(role: .destructive, action: { vm.confirmAction = .trashAgent(ag) }) {
                        Text(L("卸载并移至废纸篓…", "Unload & Move to Trash…"))
                    }
                    .controlSize(.mini)
                }
            }
            .padding(.top, 2)
        }
        .padding(.leading, 56)
        .padding(.trailing, 16)
        .padding(.bottom, 11)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.022))
    }

    private func detailLine(label: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 10.5, design: .monospaced) : .system(size: 11))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func maintCard(key: String, icon: String, title: String, desc: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accentColor)
                Spacer()
                Button(vm.runningTaskKey == key ? L("执行中…", "Running…") : L("运行", "Run"), action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(vm.runningTaskKey != nil)
            }
            Text(title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(desc).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
