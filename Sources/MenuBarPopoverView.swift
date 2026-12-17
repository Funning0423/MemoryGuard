import AppKit
import SwiftUI

enum StatusBarIconRenderer {
    static func shieldBezierPath(center: NSPoint, scale: CGFloat) -> NSBezierPath {
        let w = 5.8 * scale
        let topY = center.y + 6.8 * scale
        let shoulderY = center.y + 5.2 * scale
        let midY = center.y - 0.8 * scale
        let botY = center.y - 7.0 * scale

        let p = NSBezierPath()
        p.move(to: NSPoint(x: center.x, y: topY))
        p.curve(to: NSPoint(x: center.x + w, y: shoulderY),
                controlPoint1: NSPoint(x: center.x + w * 0.45, y: topY - 0.6 * scale),
                controlPoint2: NSPoint(x: center.x + w * 0.78, y: shoulderY + 0.2 * scale))
        p.curve(to: NSPoint(x: center.x, y: botY),
                controlPoint1: NSPoint(x: center.x + w, y: midY),
                controlPoint2: NSPoint(x: center.x + w * 0.48, y: botY + 1.8 * scale))
        p.curve(to: NSPoint(x: center.x - w, y: shoulderY),
                controlPoint1: NSPoint(x: center.x - w * 0.48, y: botY + 1.8 * scale),
                controlPoint2: NSPoint(x: center.x - w, y: midY))
        p.curve(to: NSPoint(x: center.x, y: topY),
                controlPoint1: NSPoint(x: center.x - w * 0.78, y: shoulderY + 0.2 * scale),
                controlPoint2: NSPoint(x: center.x - w * 0.45, y: topY - 0.6 * scale))
        p.close()
        return p
    }

    /// Renders an 18x18 monochrome template 264-degree dynamic memory ring with a half-shaded Apple security shield inside.
    static func makeRingIcon(usageRatio: Double) -> NSImage {
        let clamped = min(0.95, max(0.16, usageRatio))
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = 7.1

            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 222, endAngle: -42, clockwise: true)
            track.lineWidth = 1.4
            track.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.26).setStroke()
            track.stroke()

            let endAngle = CGFloat(222.0 - 264.0 * clamped)
            let active = NSBezierPath()
            active.appendArc(withCenter: center, radius: radius, startAngle: 222, endAngle: endAngle, clockwise: true)
            active.lineWidth = 1.4
            active.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.96).setStroke()
            active.stroke()

            let sh = shieldBezierPath(center: NSPoint(x: center.x, y: center.y + 0.15), scale: 0.53)
            sh.lineWidth = 1.2
            sh.lineJoinStyle = .round
            NSColor.black.withAlphaComponent(0.95).setStroke()
            sh.stroke()

            NSGraphicsContext.saveGraphicsState()
            sh.addClip()
            NSColor.black.withAlphaComponent(0.88).setFill()
            NSRect(x: 0, y: 0, width: center.x, height: rect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Full-color macOS squircle brand emblem for Banner / Sidebar (uses the bundled Retina AppIcon).
    static func makeBrandBadgeIcon(size: CGFloat = 38) -> NSImage {
        if let appIcon = NSApp.applicationIconImage?.copy() as? NSImage {
            appIcon.size = NSSize(width: size, height: size)
            return appIcon
        }
        return makeRingIcon(usageRatio: 0.65)
    }
}

struct QuickStorageBucket: Identifiable {
    let id: String
    let icon: String
    let color: Color
    let url: URL?
    let sizeBytes: Int64
    let isTrash: Bool
    let jumpTab: MainNavTab?

    var localizedTitle: String {
        switch id {
        case "downloads": return L("下载目录 (~/Downloads)", "Downloads (~/Downloads)")
        case "caches": return L("用户缓存 (~/Library/Caches)", "User Caches (~/Library/Caches)")
        case "lib_sup": return L("应用数据 (Application Support)", "App Support (Library)")
        case "docs": return L("文稿目录 (~/Documents)", "Documents (~/Documents)")
        case "trash": return L("废纸篓 (~/.Trash)", "Trash (~/.Trash)")
        default: return id
        }
    }
}

final class StorageQuickSnapshotCache: ObservableObject {
    static let shared = StorageQuickSnapshotCache()
    @Published private(set) var buckets: [QuickStorageBucket] = []
    private var lastScanAt: TimeInterval = 0
    private var inFlight: Bool = false
    private let workQueue = DispatchQueue(label: "com.funning0423.memory-guard.quick-buckets", qos: .utility)

    func warmIfNeeded(force: Bool = false) {
        let now = Date().timeIntervalSince1970
        if !force && !buckets.isEmpty && (now - lastScanAt < 180) { return }
        guard !inFlight else { return }
        inFlight = true

        workQueue.async { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let targets: [(String, String, Color, URL, Int, Bool, MainNavTab?)] = [
                ("downloads", "arrow.down.circle.fill", .cyan, home.appendingPathComponent("Downloads"), 5, false, .spaceLens),
                ("caches", "sparkles", .orange, home.appendingPathComponent("Library/Caches"), 4, false, .smartClean),
                ("lib_sup", "folder.fill.badge.gearshape", .blue, home.appendingPathComponent("Library/Application Support"), 4, false, .uninstaller),
                ("docs", "doc.fill", .teal, home.appendingPathComponent("Documents"), 4, false, .spaceLens),
                ("trash", "trash.fill", .secondary, home.appendingPathComponent(".Trash"), 4, true, .smartClean)
            ]
            var built: [QuickStorageBucket] = []
            for (bid, icon, tint, url, depth, isTrash, tab) in targets {
                let sz = FastDiskSizer.physicalSize(of: url, maxDepth: depth)
                if sz > 0 || isTrash {
                    built.append(QuickStorageBucket(id: bid, icon: icon, color: tint, url: url, sizeBytes: sz, isTrash: isTrash, jumpTab: tab))
                }
            }
            built.sort { $0.sizeBytes > $1.sizeBytes }
            DispatchQueue.main.async {
                self?.buckets = built
                self?.lastScanAt = Date().timeIntervalSince1970
                self?.inFlight = false
            }
        }
    }

    func confirmAndEmptyTrash(sizeBytes: Int64, onDone: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("确定要永久清空废纸篓吗？", "Permanently Empty Trash?")
        alert.informativeText = L("将永久删除废纸篓中的项目（约 \(ByteFmt.compact(sizeBytes))），此操作不可撤销。",
                                  "Items in Trash (~\(ByteFmt.compact(sizeBytes))) will be permanently deleted. This action cannot be undone.")
        alert.addButton(withTitle: L("清空废纸篓", "Empty Trash"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        workQueue.async { [weak self] in
            var st = stat()
            guard lstat(trash.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
                DispatchQueue.main.async { onDone() }
                return
            }
            if let items = try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
                for u in items {
                    var cst = stat()
                    guard lstat(u.path, &cst) == 0, cst.st_uid == getuid() else { continue }
                    if (cst.st_mode & S_IFMT) == S_IFLNK {
                        Darwin.unlink(u.path)
                    } else {
                        try? FileManager.default.removeItem(at: u)
                    }
                }
            }
            DispatchQueue.main.async {
                onDone()
                self?.warmIfNeeded(force: true)
            }
        }
    }
}

final class MenuPanelHoverState: ObservableObject {
    @Published var hoveredAppId: String? = nil
    @Published var expandedAppId: String? = nil
    @Published var hoveredSubPid: pid_t? = nil
    @Published var showNetworkTab: Bool = false
    @Published var activeInspector: String? = nil // nil | "memory" | "storage"
    @Published var memPodHovered: Bool = false
    @Published var diskPodHovered: Bool = false
    @Published var footerHovered: Bool = false
    @Published var diskActionHovered: Bool = false
    @Published var memActionHovered: Bool = false
}

struct MenuBarPopoverView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var monitor = SystemMonitorEngine.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared
    @ObservedObject var netEngine = NetworkSpeedEngine.shared
    @ObservedObject var bucketCache = StorageQuickSnapshotCache.shared
    @ObservedObject var cleanVM = SmartCleanViewModel.shared
    @ObservedObject var historyVM: HistoryViewModel
    @StateObject private var ui = MenuPanelHoverState()
    var initialNetworkTab: Bool = false
    let onOpenMainApp: (MainNavTab) -> Void

    private var memUsedRatio: Double {
        guard monitor.memory.totalBytes > 0 else { return 0.5 }
        return min(1.0, max(0.05, 1.0 - Double(monitor.memory.availableBytes) / Double(monitor.memory.totalBytes)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(L("内存守护", "Memory Guard"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                Text("↓ \(netEngine.formattedMenuBarShort(netEngine.downloadBytesPerSec)) · ↑ \(netEngine.formattedMenuBarShort(netEngine.uploadBytesPerSec))")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
            }
            .padding(.horizontal, 3)

            HStack(spacing: 10) {
                memoryPod
                storagePod
            }

            if ui.activeInspector == "memory" {
                memoryDetailSection
            } else if ui.activeInspector == "storage" {
                storageDetailSection
            } else {
                defaultProcessAndNetworkSection
            }

            Button(action: { onOpenMainApp(.dashboard) }) {
                HStack {
                    Text(L("打开内存守护…", "Open Memory Guard…"))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ui.footerHovered ? Color.primary.opacity(0.07) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { ui.footerHovered = $0 }
        }
        .padding(13)
        .frame(width: 352)
        .background(
            ZStack {
                VisualEffectBackdrop(material: .popover, blendingMode: .behindWindow, cornerRadius: 18)
                Color(nsColor: .windowBackgroundColor).opacity(0.60)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
        )
        .onAppear {
            historyVM.reload()
            historyVM.triggerAutoGuardCheckIfNeeded()
            monitor.startMonitoring()
            bucketCache.warmIfNeeded()
            if initialNetworkTab && !ui.showNetworkTab {
                ui.showNetworkTab = true
                netEngine.beginDetailSampling()
            }
        }
        .onDisappear {
            ui.hoveredAppId = nil
            if ui.showNetworkTab { netEngine.endDetailSampling() }
            monitor.stopMonitoring()
        }
    }

    private func podCardContainer<Content: View>(
        isActive: Bool,
        isHovered: Bool,
        onHoverChange: @escaping (Bool) -> Void,
        onTap: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let fillCol: Color = isActive
            ? Color.accentColor.opacity(0.10)
            : Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.85 : 0.65)
        let borderCol: Color = isActive
            ? Color.accentColor.opacity(0.85)
            : Color.primary.opacity(isHovered ? 0.16 : 0.07)
        let bw: CGFloat = isActive ? 1.5 : 0.5

        return content()
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(fillCol))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(borderCol, lineWidth: bw))
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .onHover(perform: onHoverChange)
            .onTapGesture(perform: onTap)
    }

    private func handleStoragePodTap() {
        guard !ui.diskActionHovered else { return }
        if ui.activeInspector == "storage" {
            ui.activeInspector = nil
        } else {
            ui.activeInspector = "storage"
            bucketCache.warmIfNeeded()
        }
        NotificationCenter.default.post(name: .menuPopoverLayoutDidChange, object: nil)
    }

    private func handleMemoryPodTap() {
        guard !ui.memActionHovered else { return }
        ui.activeInspector = (ui.activeInspector == "memory") ? nil : "memory"
        NotificationCenter.default.post(name: .menuPopoverLayoutDidChange, object: nil)
    }

    private var storagePod: some View {
        let isActive = (ui.activeInspector == "storage")
        let titleCol: Color = isActive ? Color.accentColor : .secondary
        let warnDisk = historyVM.disk.availableBytes < historyVM.guardCfg.thresholdBytes
        let subCol: Color = warnDisk ? Color.orange : Color.secondary.opacity(0.75)

        return podCardContainer(
            isActive: isActive,
            isHovered: ui.diskPodHovered,
            onHoverChange: { ui.diskPodHovered = $0 },
            onTap: handleStoragePodTap
        ) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(titleCol)
                    Text(L("储存空间", "Storage"))
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(titleCol)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    pillAction(
                        label: cleanVM.isInFlightSession
                            ? (cleanVM.stage == .paused ? L("已暂停", "Paused") : "\(Int(round(cleanVM.cleanProgress * 100)))%")
                            : (historyVM.isRunningClean ? L("清理中", "Wait…") : L("清理", "Clean")),
                        hovered: ui.diskActionHovered,
                        disabled: historyVM.isRunningClean && !cleanVM.isInFlightSession,
                        action: {
                            if cleanVM.isInFlightSession {
                                onOpenMainApp(.smartClean)
                            } else {
                                historyVM.runQuickCleanNow()
                            }
                        }
                    )
                    .onHover { ui.diskActionHovered = $0 }
                }

                Text(ByteFmt.compact(historyVM.disk.availableBytes))
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                HStack(spacing: 4) {
                    Text(storageStatusSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(subCol)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: isActive ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(titleCol)
                }

                progressBar(ratio: historyVM.disk.usedRatio, warn: warnDisk)
            }
        }
    }

    private var storageStatusSubtitle: String {
        if cleanVM.isInFlightSession {
            return cleanVM.stage == .paused ? L("深度清理已暂停 · 点击查看", "Clean paused · View") : L("深度清理进行中 · 点击查看", "Cleaning · View")
        }
        if historyVM.isRunningClean { return L("正在自动清理释放空间…", "Auto-cleaning caches…") }
        if historyVM.disk.availableBytes < historyVM.guardCfg.thresholdBytes {
            if !historyVM.guardCfg.enabled { return L("可用空间（守护已暂停）", "Available (Guard Paused)") }
            if historyVM.guardCfg.isCircuitOpen { return L("无可清缓存 · 休眠 \(historyVM.guardCfg.circuitRemainingMin)m", "Snoozed \(historyVM.guardCfg.circuitRemainingMin)m") }
            if historyVM.guardCfg.cooldownRemainingMin > 0 { return L("已清理 · 冷却 \(historyVM.guardCfg.cooldownRemainingMin)m", "Cooldown \(historyVM.guardCfg.cooldownRemainingMin)m") }
        }
        return L("可用空间", "Available")
    }

    private var memoryPod: some View {
        let isActive = (ui.activeInspector == "memory")
        let titleCol: Color = isActive ? Color.accentColor : .secondary

        return podCardContainer(
            isActive: isActive,
            isHovered: ui.memPodHovered,
            onHoverChange: { ui.memPodHovered = $0 },
            onTap: handleMemoryPodTap
        ) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(titleCol)
                    Text(L("内存", "Memory"))
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(titleCol)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    pillAction(
                        label: monitor.isReclaimingMemory ? L("释放中", "Wait…") : L("释放", "Free"),
                        hovered: ui.memActionHovered,
                        disabled: monitor.isReclaimingMemory,
                        action: { monitor.reclaimInactiveMemory() }
                    )
                    .onHover { ui.memActionHovered = $0 }
                }

                Text(ByteFmt.compact(monitor.memory.availableBytes))
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                HStack(spacing: 4) {
                    Text(L("压力 \(monitor.memory.pressurePercent)%", "Pressure \(monitor.memory.pressurePercent)%"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                    Spacer(minLength: 2)
                    Image(systemName: isActive ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(titleCol)
                }

                progressBar(ratio: memUsedRatio, warn: monitor.memory.pressurePercent >= 70)
            }
        }
    }
}

extension MenuBarPopoverView {
    var processListHeight: CGFloat {
        var h: CGFloat = 228
        if !ui.showNetworkTab {
            if !sentinel.hasCompletedTelemetryOnboarding { h += 108 }
            if let expId = ui.expandedAppId,
               let app = monitor.topApps.prefix(6).first(where: { $0.id == expId }) {
                let count = min(5, app.subProcesses.count)
                h += CGFloat(count * 24 + 10)
            }
        }
        return min(344, h)
    }

    var defaultProcessAndNetworkSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                tabChip(title: L("高占用进程", "Top Processes"), active: !ui.showNetworkTab) {
                    ui.showNetworkTab = false
                    NotificationCenter.default.post(name: .menuPopoverLayoutDidChange, object: nil)
                }
                tabChip(title: L("实时网速", "Live Network"), active: ui.showNetworkTab) {
                    ui.showNetworkTab = true
                    netEngine.beginDetailSampling()
                    NotificationCenter.default.post(name: .menuPopoverLayoutDidChange, object: nil)
                }
                Spacer()
                if ui.showNetworkTab {
                    Text("\(netEngine.primaryInterfaceName) · \(netEngine.localIPv4)")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                } else {
                    Text("Swap \(ByteFmt.compact(monitor.memory.swapUsedBytes)) · CPU \(monitor.hardware.cpuLoadPercent)%")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            .frame(height: 22)
            .padding(.horizontal, 3)

            ScrollView(.vertical, showsIndicators: true) {
                if ui.showNetworkTab {
                    networkSpeedListView
                } else {
                    VStack(spacing: 2) {
                        if !sentinel.hasCompletedTelemetryOnboarding {
                            menuFirstUseTelemetryCard
                                .padding(.bottom, 4)
                        }
                        ForEach(Array(monitor.topApps.prefix(6))) { app in
                            appRow(app)
                        }
                    }
                    .padding(.bottom, 3)
                }
            }
            .frame(height: processListHeight)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.62)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        }
    }

    var memoryDetailSection: some View {
        let mem = monitor.memory
        let total = Double(max(1, mem.totalBytes))
        let barW: CGFloat = 290.0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("内存深度透视 · 共 \(ByteFmt.compact(mem.totalBytes))", "Memory Inspector · \(ByteFmt.compact(mem.totalBytes)) Total"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("返回列表", "Back")) { ui.activeInspector = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(minHeight: 22)
            .padding(.horizontal, 3)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 1.5) {
                        Rectangle().fill(Color.blue).frame(width: max(4, (barW - 6) * Double(mem.activeBytes) / total))
                        Rectangle().fill(Color.cyan).frame(width: max(4, (barW - 6) * Double(mem.wiredBytes) / total))
                        Rectangle().fill(Color.indigo).frame(width: max(4, (barW - 6) * Double(mem.compressedBytes) / total))
                        Rectangle().fill(Color.secondary.opacity(0.38)).frame(width: max(4, (barW - 6) * Double(mem.cachedFilesBytes) / total))
                        Spacer(minLength: 0)
                    }
                    .frame(width: barW, height: 6.5)
                    .clipShape(Capsule())
                    .background(Capsule().fill(Color.primary.opacity(0.07)))

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            memLegendDot(color: .blue, label: L("活跃内存", "Active"), val: ByteFmt.compact(mem.activeBytes))
                            memLegendDot(color: .indigo, label: L("被压缩", "Compressed"), val: ByteFmt.compact(mem.compressedBytes))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 4) {
                            memLegendDot(color: .cyan, label: L("联动内存", "Wired"), val: ByteFmt.compact(mem.wiredBytes))
                            memLegendDot(color: .secondary.opacity(0.5), label: L("可回收缓存", "Purgeable"), val: ByteFmt.compact(mem.cachedFilesBytes))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 7) {
                        miniDiagTile(
                            title: L("内存压力 \(mem.pressurePercent)%", "Pressure \(mem.pressurePercent)%"),
                            sub: mem.pressurePercent >= 65 ? L("负载偏高，建议释放", "High load — reclaim advised") : L("Mac 可流畅处理任务", "Healthy memory headroom"),
                            warn: mem.pressurePercent >= 65
                        )
                        miniDiagTile(
                            title: L("交换区 \(ByteFmt.compact(mem.swapUsedBytes))", "Swap \(ByteFmt.compact(mem.swapUsedBytes))"),
                            sub: L("磁盘虚拟内存占用", "SSD virtual memory used"),
                            warn: mem.swapUsedBytes > 6_442_450_944
                        )
                    }

                    Divider()

                    HStack(spacing: 8) {
                        Button(action: { onOpenMainApp(.dashboard) }) {
                            Label(L("全部进程", "All Processes"), systemImage: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            onOpenMainApp(.dashboard)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                MemorySentinelEngine.shared.prepareFocusShield(profile: .aiCoding)
                            }
                        }) {
                            Label(L("专注清场", "Focus Shield"), systemImage: "wand.and.stars")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.11)))
                        }
                        .buttonStyle(.plain)

                        Spacer()
                        Button(action: { onOpenMainApp(.performance) }) {
                            Text(L("启动项", "Startup"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }
                .padding(5)
            }
            .frame(height: 224)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.62)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        }
    }

    private var menuFirstUseTelemetryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(L("首次启用 · 本地遥测授权", "First Use · Local Telemetry"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text(L("纯本机 · 0上传", "On-Device · 0 Upload"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            ProminentConsentCheckbox(
                isChecked: sentinel.draftConsentChecked,
                title: L("勾选同意开启本地内存与进程行为遥测", "Consent to local memory & process telemetry"),
                subtitle: L("识别死循环与无窗驻留，可随时在偏好设置关闭", "Detects spin-leaks & headless bloat; toggle anytime in Settings"),
                compact: true,
                onToggle: { sentinel.draftConsentChecked.toggle() }
            )

            HStack(spacing: 6) {
                Button(action: { sentinel.confirmTelemetryOnboarding(granted: false) }) {
                    Text(L("暂不开启", "Not Now"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)

                Button(action: {
                    onOpenMainApp(.dashboard)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        sentinel.showTelemetryConsentSheet = true
                    }
                }) {
                    Text(L("说明…", "Details…"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: { sentinel.confirmTelemetryOnboarding(granted: true) }) {
                    Text(L("同意启用", "Agree & Enable"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(sentinel.draftConsentChecked ? Color.white : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(
                                sentinel.draftConsentChecked
                                    ? Color.accentColor
                                    : Color.primary.opacity(0.08)
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!sentinel.draftConsentChecked)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.8)
        )
    }

    private func memLegendDot(color: Color, label: String, val: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6.5, height: 6.5)
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(val).font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }

    private func miniDiagTile(title: String, sub: String, warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(warn ? Color.orange : .primary)
            Text(sub)
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    func appRow(_ app: RunningAppMemoryItem) -> some View {
        let isHovered = (ui.hoveredAppId == app.id)
        let force = monitor.pendingForceQuitIds.contains(app.id)
        let expandable = app.subProcesses.count > 1
        let isExpanded = expandable && (ui.expandedAppId == app.id)

        return VStack(spacing: 1) {
            HStack(spacing: 8) {
                if expandable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 9)
                } else {
                    Spacer().frame(width: 9)
                }

                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)

                Text(app.name)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let badge = app.anomalyBadge, !isHovered {
                    Text(badge.badgeText)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(badge.badgeColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(badge.badgeColor.opacity(0.14)))
                        .fixedSize()
                }

                Spacer(minLength: 4)

                if isHovered && app.canTerminate {
                    Text(ByteFmt.compact(app.footprintBytes))
                        .font(.system(size: 11.5, weight: .regular, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)

                    Button(action: { monitor.quitApp(app, force: force) }) {
                        Text(force ? L("强退", "Force") : L("关闭", "Quit"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(force ? Color.white : .primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(force ? Color.red : Color.primary.opacity(0.11)))
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 5) {
                        if app.footprintBytes >= 1_610_612_736 {
                            Circle()
                                .fill(Color.orange.opacity(0.8))
                                .frame(width: 5, height: 5)
                        }
                        Text(ByteFmt.compact(app.footprintBytes))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(height: 35)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((isHovered || isExpanded) ? Color.primary.opacity(0.065) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onTapGesture {
                if expandable {
                    ui.expandedAppId = (ui.expandedAppId == app.id) ? nil : app.id
                    NotificationCenter.default.post(name: .menuPopoverLayoutDidChange, object: nil)
                }
            }
            .onHover { hovering in
                if hovering {
                    if ui.hoveredAppId != app.id { ui.hoveredAppId = app.id }
                } else if ui.hoveredAppId == app.id {
                    ui.hoveredAppId = nil
                }
            }
            .contextMenu {
                Button {
                    onOpenMainApp(.dashboard)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        AIProcessAdvisor.shared.inspectApp(app)
                    }
                } label: {
                    Label(L("✦ 问问 AI：进程作用与关闭影响", "✦ Ask AI: Role & Quit Impact"), systemImage: "sparkles")
                }
                if app.canTerminate {
                    Divider()
                    Button(role: .destructive) {
                        monitor.quitApp(app, force: force)
                    } label: {
                        Label(force ? L("强制退出 \(app.name)", "Force Quit \(app.name)") : L("关闭 \(app.name)", "Quit \(app.name)"), systemImage: "xmark.circle")
                    }
                }
            }
            .accessibilityAction(named: L("关闭 \(app.name)", "Quit \(app.name)")) {
                if app.canTerminate { monitor.quitApp(app, force: force) }
            }

            if isExpanded {
                VStack(spacing: 1) {
                    ForEach(Array(app.subProcesses.prefix(5))) { sub in
                        let subForce = monitor.pendingForceKillPids.contains(sub.pid)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(sub.isMainProcess ? Color.accentColor : Color.secondary.opacity(0.4))
                                .frame(width: 4.5, height: 4.5)
                            Text(sub.title)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(ByteFmt.compact(sub.footprintBytes))
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            if sub.canTerminate {
                                Button(action: { monitor.quitSingleProcess(sub, force: subForce) }) {
                                    Text(subForce ? L("强杀", "Kill") : L("结束", "Stop"))
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(subForce ? Color.white : .secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(subForce ? Color.red : Color.primary.opacity(0.09)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, 26)
                        .padding(.trailing, 8)
                        .padding(.vertical, 4)
                        .contextMenu {
                            Button {
                                onOpenMainApp(.dashboard)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    AIProcessAdvisor.shared.inspectSubProcess(sub, parentName: app.name)
                                }
                            } label: {
                                Label(L("✦ 问问 AI：子进程作用与关闭影响", "✦ Ask AI: Subprocess Role & Impact"), systemImage: "sparkles")
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
            }
        }
    }

    func tabChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(active ? Color.primary.opacity(0.11) : Color.clear))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    var networkSpeedListView: some View {
        let items = netEngine.activeAppsBySpeed.isEmpty ? netEngine.topAppsByTotal : netEngine.activeAppsBySpeed
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(L("本次累计 ↓ \(ByteFmt.compact(Int64(netEngine.sessionDownloadTotal))) · ↑ \(ByteFmt.compact(Int64(netEngine.sessionUploadTotal)))",
                       "Session ↓ \(ByteFmt.compact(Int64(netEngine.sessionDownloadTotal))) · ↑ \(ByteFmt.compact(Int64(netEngine.sessionUploadTotal)))"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(L("清零", "Reset")) { netEngine.resetTrafficCounters() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)

            if items.isEmpty {
                VStack(spacing: 6) {
                    Text(L("正在按需采样进程实时网络流量…", "Sampling live per-process network traffic…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text(L("无后台常驻 nettop，仅展开此页时轻量采样", "Zero background nettop overhead — sampled on demand"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 42)
            } else {
                ForEach(items.prefix(6)) { item in
                    HStack(spacing: 8) {
                        Image(nsImage: item.icon)
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(item.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(item.speedBytesPerSec >= 64 ? netEngine.formattedMenuBarShort(item.speedBytesPerSec) : L("空闲", "Idle"))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(item.speedBytesPerSec >= 64 ? .primary : .tertiary)
                            Text(L("累计 \(ByteFmt.compact(Int64(item.totalBytes)))", "Total \(ByteFmt.compact(Int64(item.totalBytes)))"))
                                .font(.system(size: 9.5))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4.5)
                }
            }
        }
    }

    func pillAction(label: String, hovered: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(hovered ? .primary : .secondary)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(hovered ? 0.13 : 0.07))
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    var storageDetailSection: some View {
        let d = historyVM.disk
        let list = bucketCache.buckets
        let maxB = max(1, list.first?.sizeBytes ?? 1)
        let barW: CGFloat = 224.0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Macintosh HD · 已用 \(ByteFmt.compact(d.usedBytes)) / \(ByteFmt.compact(d.totalBytes))",
                       "Macintosh HD · \(ByteFmt.compact(d.usedBytes)) / \(ByteFmt.compact(d.totalBytes)) Used"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("返回列表", "Back")) { ui.activeInspector = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(minHeight: 22)
            .padding(.horizontal, 3)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(historyVM.guardCfg.enabled ? Color.green : Color.secondary)
                        .frame(width: 6.5, height: 6.5)
                    Text(historyVM.guardCfg.enabled
                         ? String(format: L("自动守护 < %.1f GB · 0 MB 常驻", "Auto-Guard < %.1f GB · 0 MB RAM"), historyVM.guardCfg.thresholdGB)
                         : L("低空间自动守护已暂停", "Low-Space Auto-Guard Paused"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    if let latest = historyVM.records.first, latest.deltaBytes > 0 {
                        Text(L("上次 \(ByteFmt.string(latest.deltaBytes, signed: true))", "Last \(ByteFmt.string(latest.deltaBytes, signed: true))"))
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.green)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))

                ScrollView(.vertical, showsIndicators: false) {
                    if list.isEmpty {
                        Text(L("正在读取空间快照…", "Loading storage snapshot…"))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 36)
                    } else {
                        VStack(spacing: 4.5) {
                        ForEach(list.prefix(5)) { b in
                            let ratio = min(1.0, max(0.04, CGFloat(b.sizeBytes) / CGFloat(maxB)))
                            HStack(spacing: 8) {
                                Image(systemName: b.icon)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(b.color)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(b.localizedTitle)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(ByteFmt.compact(b.sizeBytes))
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.06)).frame(width: barW, height: 3.5)
                                        Capsule().fill(b.color.opacity(0.75)).frame(width: max(5, barW * ratio), height: 3.5)
                                    }
                                }

                                if b.isTrash && b.sizeBytes > 0 {
                                    Button(L("清空", "Empty")) {
                                        bucketCache.confirmAndEmptyTrash(sizeBytes: b.sizeBytes) { historyVM.reload() }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Color.red)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red.opacity(0.12)))
                                    .fixedSize()
                                } else if let u = b.url {
                                    Button(action: { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: u.path) }) {
                                        Image(systemName: "folder")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(L("在访达中显示", "Reveal in Finder"))
                                }
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                                .onTapGesture {
                                    if let tab = b.jumpTab { onOpenMainApp(tab) }
                                }
                            }
                        }
                    }
                }

                Divider()

                HStack(spacing: 6) {
                    quickJumpPill(icon: "sparkles", title: L("深度清理", "Smart Clean")) { onOpenMainApp(.smartClean) }
                    quickJumpPill(icon: "waveform.path.ecg", title: L("暴增追踪", "Surge")) { onOpenMainApp(.storageSurge) }
                    quickJumpPill(icon: "chart.pie.fill", title: L("空间透镜", "Space Lens")) { onOpenMainApp(.spaceLens) }
                }
            }
            .padding(9)
            .frame(height: 236)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.62)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        }
    }

    private func quickJumpPill(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }

    func progressBar(ratio: Double, warn: Bool) -> some View {
        let trackW: CGFloat = 136.0
        let fillW = max(6.0, trackW * CGFloat(min(1.0, max(0.04, ratio))))
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.08)).frame(width: trackW, height: 4)
            Capsule()
                .fill(warn ? Color.orange.opacity(0.85) : Color.accentColor.opacity(0.82))
                .frame(width: fillW, height: 4)
        }
        .frame(height: 4)
    }
}

final class ControlCenterPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

final class MenuBarPanelController: NSObject, NSWindowDelegate {
    private var panel: ControlCenterPanel?
    private weak var hostingView: NSView?
    private var layoutObserver: NSObjectProtocol?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var lastAnchorButtonRect: NSRect = .zero
    private weak var lastAnchorButton: NSStatusBarButton?
    private var suppressReopenUntil: TimeInterval = 0

    var isShown: Bool { panel?.isVisible == true }

    private func screenRect(of button: NSStatusBarButton) -> NSRect {
        return button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
    }

    func toggle(relativeTo button: NSStatusBarButton, initialNetworkTab: Bool = false, historyVM: HistoryViewModel, onOpenMain: @escaping (MainNavTab) -> Void) {
        if isShown {
            let sameButton = (lastAnchorButton === button)
            close()
            if sameButton { return }
            show(relativeTo: button, initialNetworkTab: initialNetworkTab, historyVM: historyVM, onOpenMain: onOpenMain)
            return
        }
        if Date().timeIntervalSince1970 < suppressReopenUntil && lastAnchorButton === button {
            suppressReopenUntil = 0
            return
        }
        show(relativeTo: button, initialNetworkTab: initialNetworkTab, historyVM: historyVM, onOpenMain: onOpenMain)
    }

    func show(relativeTo button: NSStatusBarButton, initialNetworkTab: Bool = false, historyVM: HistoryViewModel, onOpenMain: @escaping (MainNavTab) -> Void) {
        close()
        let rootView = MenuBarPopoverView(
            historyVM: historyVM,
            initialNetworkTab: initialNetworkTab,
            onOpenMainApp: { [weak self] tab in
                self?.close()
                onOpenMain(tab)
            }
        )
        let host = NSHostingView(rootView: rootView)
        let fitting = host.fittingSize
        let size = NSSize(width: max(352, fitting.width), height: max(410, fitting.height))

        let btnScreenRect = screenRect(of: button)
        self.lastAnchorButtonRect = btnScreenRect
        self.lastAnchorButton = button
        let mouseLoc = NSEvent.mouseLocation
        let fallbackScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        let screen = button.window?.screen ?? fallbackScreen
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x: CGFloat
        var y: CGFloat
        if btnScreenRect == .zero || (screen != nil && !screen!.frame.intersects(btnScreenRect)) {
            x = vis.maxX - size.width - 12
            y = vis.maxY - size.height - 8
        } else {
            x = btnScreenRect.midX - size.width / 2
            y = btnScreenRect.minY - size.height - 6
        }
        x = min(max(vis.minX + 8, x), max(vis.minX + 8, vis.maxX - size.width - 8))
        y = min(max(vis.minY + 8, y), max(vis.minY + 8, vis.maxY - size.height - 6))

        let p = ControlCenterPanel(
            contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.onEscape = { [weak self] in self?.close() }
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.delegate = self
        p.contentView = host
        self.hostingView = host
        p.alphaValue = 0.0
        p.makeKeyAndOrderFront(nil)
        self.panel = p

        layoutObserver = NotificationCenter.default.addObserver(
            forName: .menuPopoverLayoutDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                self?.syncPanelHeightKeepingTopAnchored()
            }
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            p.animator().alphaValue = 1.0
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self else { return }
            let mouse = NSEvent.mouseLocation
            if self.lastAnchorButtonRect.insetBy(dx: -8, dy: -8).contains(mouse) {
                return
            }
            if let pf = self.panel?.frame, pf.contains(mouse) {
                return
            }
            self.close()
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] ev in
            if ev.keyCode == 53 {
                self?.close()
                return nil
            }
            return ev
        }
    }

    private func syncPanelHeightKeepingTopAnchored() {
        guard let p = panel, let host = hostingView else { return }
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let screen = p.screen ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetH = min(max(410, fitting.height), max(410, vis.height - 16))
        var frame = p.frame
        let topY = frame.maxY
        frame.size.height = targetH
        frame.origin.y = max(vis.minY + 8, topY - targetH)
        if abs(p.frame.height - frame.height) > 1.0 {
            p.setFrame(frame, display: true, animate: false)
        }
    }

    func close() {
        if let obs = layoutObserver { NotificationCenter.default.removeObserver(obs); layoutObserver = nil }
        if let gm = globalClickMonitor { NSEvent.removeMonitor(gm); globalClickMonitor = nil }
        if let lm = localKeyMonitor { NSEvent.removeMonitor(lm); localKeyMonitor = nil }
        panel?.orderOut(nil)
        panel = nil
        hostingView = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        if lastAnchorButtonRect.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) {
            suppressReopenUntil = Date().timeIntervalSince1970 + 0.35
        }
        close()
    }
}

extension Notification.Name {
    static let toggleMenuBarExtraChanged = Notification.Name("toggleMenuBarExtraChanged")
    static let toggleDockIconChanged = Notification.Name("toggleDockIconChanged")
    static let menuPopoverLayoutDidChange = Notification.Name("mg_menuPopoverLayoutDidChange")
}
