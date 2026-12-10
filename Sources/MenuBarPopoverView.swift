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

final class MenuPanelHoverState: ObservableObject {
    @Published var hoveredAppId: String? = nil
    @Published var expandedAppId: String? = nil
    @Published var hoveredSubPid: pid_t? = nil
    @Published var showNetworkTab: Bool = false
    @Published var footerHovered: Bool = false
    @Published var diskActionHovered: Bool = false
    @Published var memActionHovered: Bool = false
}

struct MenuBarPopoverView: View {
    @ObservedObject var monitor = SystemMonitorEngine.shared
    @ObservedObject var netEngine = NetworkSpeedEngine.shared
    @ObservedObject var historyVM: HistoryViewModel
    @StateObject private var ui = MenuPanelHoverState()
    var initialNetworkTab: Bool = false
    let onOpenMainApp: () -> Void

    private var memUsedRatio: Double {
        guard monitor.memory.totalBytes > 0 else { return 0.5 }
        return min(1.0, max(0.05, 1.0 - Double(monitor.memory.availableBytes) / Double(monitor.memory.totalBytes)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("内存守护")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Memory Guard")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("↓ \(netEngine.formattedMenuBarShort(netEngine.downloadBytesPerSec)) · ↑ \(netEngine.formattedMenuBarShort(netEngine.uploadBytesPerSec))")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 3)

            HStack(spacing: 10) {
                memoryPod
                storagePod
            }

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
                .padding(.horizontal, 3)

                ScrollView(.vertical, showsIndicators: false) {
                    if ui.showNetworkTab {
                        networkSpeedListView
                    } else {
                        VStack(spacing: 2) {
                            ForEach(Array(monitor.topApps.prefix(6))) { app in
                                appRow(app)
                            }
                        }
                    }
                }
                .frame(height: 224)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.62))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                )
            }

            Button(action: onOpenMainApp) {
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
                VisualEffectBackdrop(material: .popover, blendingMode: .behindWindow)
                Color(nsColor: .windowBackgroundColor).opacity(0.60)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.13), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.20), radius: 18, x: 0, y: 8)
        .shadow(color: Color.black.opacity(0.06), radius: 2, x: 0, y: 1)
        .padding(18)
        .onAppear {
            historyVM.reload()
            historyVM.triggerAutoGuardCheckIfNeeded()
            monitor.startMonitoring()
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

    private var storagePod: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("储存空间")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                pillAction(
                    label: historyVM.isRunningClean ? "清理中" : "清理",
                    hovered: ui.diskActionHovered,
                    disabled: historyVM.isRunningClean,
                    action: { historyVM.runQuickCleanNow() }
                )
                .onHover { ui.diskActionHovered = $0 }
            }

            Text(ByteFmt.compact(historyVM.disk.availableBytes))
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)

            Text(storageStatusSubtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(historyVM.disk.availableBytes < historyVM.guardCfg.thresholdBytes ? Color.orange : Color.secondary.opacity(0.65))
                .lineLimit(1)

            progressBar(ratio: historyVM.disk.usedRatio, warn: historyVM.disk.availableBytes < historyVM.guardCfg.thresholdBytes)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.65)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }

    private var storageStatusSubtitle: String {
        if historyVM.isRunningClean { return "正在自动清理释放空间…" }
        if historyVM.disk.availableBytes < historyVM.guardCfg.thresholdBytes {
            if !historyVM.guardCfg.enabled { return "可用空间（自动守护已暂停）" }
            if historyVM.guardCfg.isCircuitOpen { return "无可清缓存 · 休眠 \(historyVM.guardCfg.circuitRemainingMin) 分钟" }
            if historyVM.guardCfg.cooldownRemainingMin > 0 { return "已清理 · 冷却 \(historyVM.guardCfg.cooldownRemainingMin) 分钟" }
        }
        return "可用空间"
    }

    private var memoryPod: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "memorychip")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("内存")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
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

            Text("压力 \(monitor.memory.pressurePercent)%")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            progressBar(ratio: memUsedRatio, warn: monitor.memory.pressurePercent >= 70)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.65)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }
}

extension MenuBarPopoverView {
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
                    withAnimation(.easeInOut(duration: 0.15)) {
                        ui.expandedAppId = (ui.expandedAppId == app.id) ? nil : app.id
                    }
                }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    if hovering {
                        ui.hoveredAppId = app.id
                    } else if ui.hoveredAppId == app.id {
                        ui.hoveredAppId = nil
                    }
                }
            }
            .contextMenu {
                Button {
                    onOpenMainApp()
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
                                onOpenMainApp()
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

    func progressBar(ratio: Double, warn: Bool) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(warn ? Color.orange.opacity(0.85) : Color.accentColor.opacity(0.82))
                    .frame(width: max(6, geo.size.width * min(1.0, max(0.04, ratio))))
            }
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

    func toggle(relativeTo button: NSStatusBarButton, initialNetworkTab: Bool = false, historyVM: HistoryViewModel, onOpenMain: @escaping () -> Void) {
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

    func show(relativeTo button: NSStatusBarButton, initialNetworkTab: Bool = false, historyVM: HistoryViewModel, onOpenMain: @escaping () -> Void) {
        close()
        let rootView = MenuBarPopoverView(historyVM: historyVM, initialNetworkTab: initialNetworkTab) { [weak self] in
            self?.close()
            onOpenMain()
        }
        let host = NSHostingView(rootView: rootView)
        let fitting = host.fittingSize
        let size = NSSize(width: max(362, fitting.width), height: max(416, fitting.height))

        let btnScreenRect = screenRect(of: button)
        self.lastAnchorButtonRect = btnScreenRect
        self.lastAnchorButton = button
        let screen = button.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = btnScreenRect.midX - size.width / 2
        x = min(max(vis.minX + 6, x), vis.maxX - size.width - 4)
        let y = btnScreenRect.minY - size.height + 12

        let p = ControlCenterPanel(
            contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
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
}
