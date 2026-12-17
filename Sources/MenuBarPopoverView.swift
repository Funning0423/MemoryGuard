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
    let title: String
    let icon: String
    let color: Color
    let url: URL?
    let sizeBytes: Int64
    let isTrash: Bool
    let jumpTab: MainNavTab?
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
            let targets: [(String, String, String, Color, URL, Int, Bool, MainNavTab?)] = [
                ("downloads", "下载目录 (~/Downloads)", "arrow.down.circle.fill", .cyan, home.appendingPathComponent("Downloads"), 5, false, .spaceLens),
                ("caches", "用户缓存 (~/Library/Caches)", "sparkles", .orange, home.appendingPathComponent("Library/Caches"), 4, false, .smartClean),
                ("lib_sup", "应用数据 (Application Support)", "folder.fill.badge.gearshape", .blue, home.appendingPathComponent("Library/Application Support"), 4, false, .uninstaller),
                ("docs", "文稿目录 (~/Documents)", "doc.fill", .teal, home.appendingPathComponent("Documents"), 4, false, .spaceLens),
                ("trash", "废纸篓 (~/.Trash)", "trash.fill", .secondary, home.appendingPathComponent(".Trash"), 4, true, .smartClean)
            ]
            var built: [QuickStorageBucket] = []
            for (bid, title, icon, tint, url, depth, isTrash, tab) in targets {
                let sz = FastDiskSizer.physicalSize(of: url, maxDepth: depth)
                if sz > 0 || isTrash {
                    built.append(QuickStorageBucket(id: bid, title: title, icon: icon, color: tint, url: url, sizeBytes: sz, isTrash: isTrash, jumpTab: tab))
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

    func emptyTrashNow(onDone: @escaping () -> Void) {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        workQueue.async { [weak self] in
            if let items = try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
                for u in items { try? FileManager.default.removeItem(at: u) }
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
            HStack(spacing: 5) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("内存守护")
                    .font(.system(size: 12.5, weight: .semibold))
                    .fixedSize()
                Text("Memory Guard")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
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
                    Text("打开内存守护 · Open Memory Guard…")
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
        .frame(width: 326)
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
    }

    private func handleMemoryPodTap() {
        guard !ui.memActionHovered else { return }
        ui.activeInspector = (ui.activeInspector == "memory") ? nil : "memory"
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
                    Text("储存空间")
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(titleCol)
                    Spacer(minLength: 2)
                    pillAction(
                        label: cleanVM.isInFlightSession
                            ? (cleanVM.stage == .paused ? "已暂停" : "\(Int(round(cleanVM.cleanProgress * 100)))%")
                            : (historyVM.isRunningClean ? "清理中" : "清理"),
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
            return cleanVM.stage == .paused ? "深度清理已暂停 · 点击查看" : "深度清理进行中 · 点击查看"
        }
        if historyVM.isRunningClean { return "正在自动清理释放空间…" }
        if historyVM.disk.availableBytes < historyVM.guardCfg.thresholdBytes {
            if !historyVM.guardCfg.enabled { return "可用空间（守护已暂停）" }
            if historyVM.guardCfg.isCircuitOpen { return "无可清缓存 · 休眠 \(historyVM.guardCfg.circuitRemainingMin)m" }
            if historyVM.guardCfg.cooldownRemainingMin > 0 { return "已清理 · 冷却 \(historyVM.guardCfg.cooldownRemainingMin)m" }
        }
        return "可用空间"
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
                    Text("内存")
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(titleCol)
                    Spacer(minLength: 2)
                    pillAction(
                        label: monitor.isReclaimingMemory ? "释放中" : "释放",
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
                    Text("压力 \(monitor.memory.pressurePercent)%")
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
    var defaultProcessAndNetworkSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                tabChip(title: "高占用进程", active: !ui.showNetworkTab) {
                    ui.showNetworkTab = false
                }
                tabChip(title: "实时网速", active: ui.showNetworkTab) {
                    ui.showNetworkTab = true
                    netEngine.beginDetailSampling()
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

            ScrollView(.vertical, showsIndicators: false) {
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
                }
            }
            .frame(height: 224)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.62)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        }
    }

    var memoryDetailSection: some View {
        let mem = monitor.memory
        let total = Double(max(1, mem.totalBytes))
        let barW: CGFloat = 268.0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("内存深度透视 · 共 \(ByteFmt.compact(mem.totalBytes))")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("返回列表") { ui.activeInspector = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(height: 22)
            .padding(.horizontal, 3)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 1.5) {
                        Rectangle().fill(Color.blue).frame(width: max(4, barW * Double(mem.activeBytes) / total))
                        Rectangle().fill(Color.cyan).frame(width: max(4, barW * Double(mem.wiredBytes) / total))
                        Rectangle().fill(Color.indigo).frame(width: max(4, barW * Double(mem.compressedBytes) / total))
                        Rectangle().fill(Color.secondary.opacity(0.38)).frame(width: max(4, barW * Double(mem.cachedFilesBytes) / total))
                        Spacer(minLength: 0)
                    }
                    .frame(width: barW, height: 6.5)
                    .clipShape(Capsule())
                    .background(Capsule().fill(Color.primary.opacity(0.07)))

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            memLegendDot(color: .blue, label: "活跃内存", val: ByteFmt.compact(mem.activeBytes))
                            memLegendDot(color: .indigo, label: "被压缩", val: ByteFmt.compact(mem.compressedBytes))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 4) {
                            memLegendDot(color: .cyan, label: "联动内存", val: ByteFmt.compact(mem.wiredBytes))
                            memLegendDot(color: .secondary.opacity(0.5), label: "可回收缓存", val: ByteFmt.compact(mem.cachedFilesBytes))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 7) {
                        miniDiagTile(
                            title: "内存压力 \(mem.pressurePercent)%",
                            sub: mem.pressurePercent >= 65 ? "负载偏高，建议释放" : "Mac 可流畅处理任务",
                            warn: mem.pressurePercent >= 65
                        )
                        miniDiagTile(
                            title: "交换区 \(ByteFmt.compact(mem.swapUsedBytes))",
                            sub: "磁盘虚拟内存占用",
                            warn: mem.swapUsedBytes > 6_442_450_944
                        )
                    }

                    Divider()

                    HStack(spacing: 8) {
                        Button(action: { onOpenMainApp(.dashboard) }) {
                            Label("全部进程", systemImage: "arrow.up.right.square")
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
                            Label("专注清场", systemImage: "wand.and.stars")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.11)))
                        }
                        .buttonStyle(.plain)

                        Spacer()
                        Button(action: { onOpenMainApp(.performance) }) {
                            Text("启动项")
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
                Text("首次启用 · 本地遥测授权")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text("纯本机 · 0上传")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            ProminentConsentCheckbox(
                isChecked: sentinel.draftConsentChecked,
                title: "勾选同意开启本地内存与进程行为遥测",
                subtitle: "识别死循环与无窗驻留，可随时在偏好设置关闭",
                compact: true,
                onToggle: { sentinel.draftConsentChecked.toggle() }
            )

            HStack(spacing: 6) {
                Button(action: { sentinel.confirmTelemetryOnboarding(granted: false) }) {
                    Text("暂不开启")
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
                    Text("说明…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: { sentinel.confirmTelemetryOnboarding(granted: true) }) {
                    Text("同意启用")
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
                        Text(force ? "强退" : "关闭")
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
                    Label("✦ 问问 AI：进程作用与关闭影响", systemImage: "sparkles")
                }
                if app.canTerminate {
                    Divider()
                    Button(role: .destructive) {
                        monitor.quitApp(app, force: force)
                    } label: {
                        Label(force ? "强制退出 \(app.name)" : "关闭 \(app.name)", systemImage: "xmark.circle")
                    }
                }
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
                                    Text(subForce ? "强杀" : "结束")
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
                                Label("✦ 问问 AI：子进程作用与关闭影响", systemImage: "sparkles")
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
                Text("本次累计 ↓ \(ByteFmt.compact(Int64(netEngine.sessionDownloadTotal))) · ↑ \(ByteFmt.compact(Int64(netEngine.sessionUploadTotal)))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("清零") { netEngine.resetTrafficCounters() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)

            if items.isEmpty {
                VStack(spacing: 6) {
                    Text("正在按需采样进程实时网络流量…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text("无后台常驻 nettop，仅展开此页时轻量采样")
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
                            Text(item.speedBytesPerSec >= 64 ? netEngine.formattedMenuBarShort(item.speedBytesPerSec) : "空闲")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(item.speedBytesPerSec >= 64 ? .primary : .tertiary)
                            Text("累计 \(ByteFmt.compact(Int64(item.totalBytes)))")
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
        let barW: CGFloat = 216.0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Macintosh HD · 已用 \(ByteFmt.compact(d.usedBytes)) / \(ByteFmt.compact(d.totalBytes))")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("返回列表") { ui.activeInspector = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(height: 22)
            .padding(.horizontal, 3)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(historyVM.guardCfg.enabled ? Color.green : Color.secondary)
                        .frame(width: 6.5, height: 6.5)
                    Text(historyVM.guardCfg.enabled
                         ? String(format: "自动守护 < %.1f GB · 0 MB 常驻", historyVM.guardCfg.thresholdGB)
                         : "低空间自动守护已暂停")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    if let latest = historyVM.records.first, latest.deltaBytes > 0 {
                        Text("上次 \(ByteFmt.string(latest.deltaBytes, signed: true))")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.green)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))

                ScrollView(.vertical, showsIndicators: false) {
                    if list.isEmpty {
                        Text("正在读取空间快照…")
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
                                        Text(b.title)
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
                                    Button("清空") {
                                        bucketCache.emptyTrashNow { historyVM.reload() }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Color.red)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red.opacity(0.12)))
                                } else if let u = b.url {
                                    Button(action: { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: u.path) }) {
                                        Image(systemName: "folder")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(.plain)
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
                    quickJumpPill(icon: "sparkles", title: "深度清理") { onOpenMainApp(.smartClean) }
                    quickJumpPill(icon: "waveform.path.ecg", title: "暴增追踪") { onOpenMainApp(.storageSurge) }
                    quickJumpPill(icon: "chart.pie.fill", title: "空间透镜") { onOpenMainApp(.spaceLens) }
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
        let trackW: CGFloat = 123.0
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
    override var canBecomeKey: Bool { true }
}

final class MenuBarPanelController: NSObject, NSWindowDelegate {
    private var panel: ControlCenterPanel?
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
        let size = NSSize(width: max(326, fitting.width), height: max(410, fitting.height))

        let btnScreenRect = screenRect(of: button)
        self.lastAnchorButtonRect = btnScreenRect
        self.lastAnchorButton = button
        let screen = button.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = btnScreenRect.midX - size.width / 2
        x = min(max(vis.minX + 6, x), vis.maxX - size.width - 6)
        let y = btnScreenRect.minY - size.height - 6

        let p = ControlCenterPanel(
            contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.delegate = self
        p.contentView = host
        p.alphaValue = 0.0
        p.makeKeyAndOrderFront(nil)
        self.panel = p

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

    func close() {
        if let gm = globalClickMonitor { NSEvent.removeMonitor(gm); globalClickMonitor = nil }
        if let lm = localKeyMonitor { NSEvent.removeMonitor(lm); localKeyMonitor = nil }
        panel?.orderOut(nil)
        panel = nil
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
}
