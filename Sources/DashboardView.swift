import AppKit
import SwiftUI

struct MemoryRingGauge: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    let mem: MemorySnapshot

    private var activeFrac: Double { mem.totalBytes > 0 ? Double(mem.activeBytes) / Double(mem.totalBytes) : 0 }
    private var wiredFrac: Double { mem.totalBytes > 0 ? Double(mem.wiredBytes) / Double(mem.totalBytes) : 0 }
    private var compFrac: Double { mem.totalBytes > 0 ? Double(mem.compressedBytes) / Double(mem.totalBytes) : 0 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 16)

            Circle()
                .trim(from: 0, to: min(0.98, activeFrac))
                .stroke(Color.blue, style: StrokeStyle(lineWidth: 16, lineCap: .butt))
                .rotationEffect(.degrees(-90))

            Circle()
                .trim(from: min(0.98, activeFrac), to: min(0.99, activeFrac + wiredFrac))
                .stroke(Color.cyan, style: StrokeStyle(lineWidth: 16, lineCap: .butt))
                .rotationEffect(.degrees(-90))

            Circle()
                .trim(from: min(0.99, activeFrac + wiredFrac), to: min(1.0, activeFrac + wiredFrac + compFrac))
                .stroke(Color.indigo, style: StrokeStyle(lineWidth: 16, lineCap: .butt))
                .rotationEffect(.degrees(-90))

            VStack(spacing: 3) {
                Text(ByteFmt.string(mem.availableBytes))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Text(L("可用内存", "Available RAM"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L("总共 \(ByteFmt.string(mem.totalBytes))", "of \(ByteFmt.string(mem.totalBytes))"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 152, height: 152)
        .animation(.easeInOut(duration: 0.35), value: mem.availableBytes)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("物理内存圆环图", "Physical Memory Ring Gauge"))
        .accessibilityValue(L("可用 \(ByteFmt.string(mem.availableBytes))，总计 \(ByteFmt.string(mem.totalBytes))，内存压力 \(mem.pressurePercent)%",
                              "\(ByteFmt.string(mem.availableBytes)) available of \(ByteFmt.string(mem.totalBytes)), pressure \(mem.pressurePercent)%"))
    }
}

struct SystemDashboardView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var monitor = SystemMonitorEngine.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared
    @ObservedObject var historyVM: HistoryViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                bentoHealthRow
                SentinelPrescriptionDeckView()
                HStack(alignment: .top, spacing: 14) {
                    memoryBreakdownCard
                        .frame(width: 276)
                    appMemoryLeaderboardCard
                        .frame(minWidth: 0, maxWidth: .infinity)
                }
            }
            .padding(20)
        }
        .onAppear { monitor.startMonitoring() }
        .onDisappear { monitor.stopMonitoring() }
        .sheet(isPresented: $sentinel.showFocusSheet) {
            FocusShieldSheetView()
        }
        .alert(item: $monitor.appToConfirmDevQuit) { devApp in
            Alert(
                title: Text(L("确认关闭「\(devApp.name)」？", "Quit \"\(devApp.name)\"?")),
                message: Text(L("该应用可能是当前正在运行的开发/工作环境（占用 \(ByteFmt.string(devApp.footprintBytes))）。",
                                "This app appears to be an active development workspace (using \(ByteFmt.string(devApp.footprintBytes))).")),
                primaryButton: .destructive(Text(L("关闭应用", "Quit App"))) { monitor.quitApp(devApp, force: false) },
                secondaryButton: .cancel(Text(L("取消", "Cancel")))
            )
        }
    }

    private var bentoHealthRow: some View {
        HStack(spacing: 12) {
            bentoCard(
                icon: "memorychip", iconColor: monitor.memory.pressurePercent >= 65 ? .orange : .cyan,
                title: L("内存", "Memory"),
                primary: L("压力 \(monitor.memory.pressurePercent)%", "Pressure \(monitor.memory.pressurePercent)%"),
                secondary: L("可用 \(ByteFmt.compact(monitor.memory.availableBytes)) · Swap \(ByteFmt.compact(monitor.memory.swapUsedBytes))",
                             "Free \(ByteFmt.compact(monitor.memory.availableBytes)) · Swap \(ByteFmt.compact(monitor.memory.swapUsedBytes))"),
                actionTitle: monitor.isReclaimingMemory ? L("回收中", "Wait…") : L("释放", "Free"),
                actionDisabled: monitor.isReclaimingMemory
            ) { monitor.reclaimInactiveMemory() }

            bentoCard(
                icon: "internaldrive.fill", iconColor: historyVM.disk.availableBytes < 8_589_934_592 ? .orange : .blue,
                title: L("存储", "Storage"),
                primary: ByteFmt.compact(historyVM.disk.availableBytes),
                secondary: L("可用 / 总计 \(ByteFmt.compact(historyVM.disk.totalBytes))",
                             "Free of \(ByteFmt.compact(historyVM.disk.totalBytes))"),
                actionTitle: historyVM.isRunningClean ? L("清理中", "Wait…") : L("清理", "Clean"),
                actionDisabled: historyVM.isRunningClean
            ) { historyVM.runQuickCleanNow() }

            bentoCard(
                icon: "cpu", iconColor: monitor.hardware.cpuLoadPercent >= 80 ? .orange : .indigo,
                title: L("处理器", "CPU"),
                primary: L("负载 \(monitor.hardware.cpuLoadPercent)%", "Load \(monitor.hardware.cpuLoadPercent)%"),
                secondary: L("\(monitor.hardware.coreCount) 核 · \(monitor.hardware.thermalText)",
                             "\(monitor.hardware.coreCount) Cores · \(monitor.hardware.thermalText)"),
                actionTitle: nil, actionDisabled: false, action: nil
            )

            if monitor.hardware.hasBattery {
                bentoCard(
                    icon: "battery.100percent",
                    iconColor: .green,
                    title: L("电池", "Battery"),
                    primary: "\(monitor.hardware.batteryPercent)% \(monitor.hardware.batteryStateText)",
                    secondary: L("电源与电池健康正常", "Power & battery healthy"),
                    actionTitle: nil, actionDisabled: false, action: nil
                )
            }

            bentoCard(
                icon: "arrow.up.arrow.down.circle.fill",
                iconColor: .teal,
                title: L("网络", "Network"),
                primary: "↓ \(ByteFmt.string(monitor.hardware.netDownBytesPerSec))/s",
                secondary: "↑ \(ByteFmt.string(monitor.hardware.netUpBytesPerSec))/s",
                actionTitle: nil, actionDisabled: false, action: nil
            )
        }
    }

    private func bentoCard(
        icon: String, iconColor: Color, title: String, primary: String, secondary: String,
        actionTitle: String?, actionDisabled: Bool, action: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 2)
                if let actTitle = actionTitle, let act = action {
                    Button(actTitle, action: act)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .fixedSize()
                        .disabled(actionDisabled)
                }
            }
            Spacer(minLength: 0)
            Text(primary)
                .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            Text(secondary)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

extension SystemDashboardView {
    var memoryBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L("内存状态", "Memory Breakdown"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(action: { monitor.reclaimInactiveMemory() }) {
                    Text(monitor.isReclaimingMemory ? L("正在优化…", "Optimizing…") : L("释放可清除内存", "Reclaim Cache"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(monitor.isReclaimingMemory)
            }

            HStack {
                Spacer()
                MemoryRingGauge(mem: monitor.memory)
                Spacer()
            }
            .padding(.vertical, 4)

            VStack(spacing: 9) {
                legendRow(color: .blue, label: L("活跃内存", "Active Memory"), value: ByteFmt.string(monitor.memory.activeBytes))
                legendRow(color: .cyan, label: L("联动内存", "Wired Memory"), value: ByteFmt.string(monitor.memory.wiredBytes))
                legendRow(color: .indigo, label: L("被压缩", "Compressed"), value: ByteFmt.string(monitor.memory.compressedBytes))
                legendRow(color: .secondary.opacity(0.45), label: L("缓存文件 (可随时回收)", "Cached Files (Purgeable)"), value: ByteFmt.string(monitor.memory.cachedFilesBytes))
            }

            MemoryTelemetrySparklineView(
                points: sentinel.waveHistory,
                healthScore: sentinel.healthScore,
                healthLabel: sentinel.healthLabel,
                swapVelocityMBPerMin: sentinel.swapVelocityMBPerMin,
                swapUsedBytes: monitor.memory.swapUsedBytes
            )

            Divider()

            HStack(spacing: 10) {
                miniStatBox(title: L("内存压力", "Pressure"), value: "\(monitor.memory.pressurePercent)%", tint: monitor.memory.pressurePercent >= 65 ? .orange : .primary)
                miniStatBox(title: L("交换分区 (Swap)", "Swap Used"), value: ByteFmt.string(monitor.memory.swapUsedBytes), tint: monitor.memory.swapUsedBytes > 6_442_450_944 ? .orange : .primary)
            }

            Text(monitor.lastMemoryActionNote ?? monitor.memory.pressureLevelText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    var appMemoryLeaderboardCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("应用内存占用排行", "App Memory Footprint"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L("点击应用行展开子进程 · 点击「问 AI」或右键可查看进程作用与关闭影响",
                           "Click any row to inspect subprocesses · Click Ask AI or right-click to check role & quit impact"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: { monitor.refreshAll() }) {
                    Label(L("刷新", "Refresh"), systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }

            VStack(spacing: 0) {
                ForEach(Array(monitor.topApps.prefix(16).enumerated()), id: \.element.id) { idx, app in
                    appMemoryRow(app)
                    if idx < min(15, monitor.topApps.count - 1) {
                        Divider().padding(.leading, 50)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.02)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func appMemoryRow(_ app: RunningAppMemoryItem) -> some View {
        let isHeavy = app.footprintBytes >= 1_073_741_824
        let needsForce = monitor.pendingForceQuitIds.contains(app.id)
        let expandable = app.subProcesses.count > 1
        let isExpanded = expandable && monitor.expandedGroupIds.contains(app.id)

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if expandable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                } else {
                    Spacer().frame(width: 12)
                }

                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3.5) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .layoutPriority(2)
                        if expandable {
                            HStack(spacing: 3) {
                                Text(L("\(app.processCount) 进程", "\(app.processCount) procs"))
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isExpanded ? Color.accentColor : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(isExpanded ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)))
                            .fixedSize()
                        }
                    }

                    let ramDelta = monitor.ramDeltaBytes(for: app)
                    if app.anomalyBadge != nil || app.cpuPercent >= 18.0 || ramDelta >= 104_857_600 {
                        HStack(spacing: 5) {
                            if let badge = app.anomalyBadge {
                                Text(badge.badgeText)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(badge.badgeColor)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(badge.badgeColor.opacity(0.14)))
                                    .fixedSize()
                            }
                            if app.cpuPercent >= 18.0 {
                                let hot = app.cpuPercent >= 65.0
                                Text("CPU \(Int(round(app.cpuPercent)))%")
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(hot ? Color.red : .orange)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill((hot ? Color.red : Color.orange).opacity(0.13)))
                                    .fixedSize()
                            }
                            if ramDelta >= 104_857_600 {
                                Text("↑+\(ByteFmt.compact(ramDelta))")
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.orange.opacity(0.12)))
                                    .fixedSize()
                            }
                        }
                    }

                    Text(app.roleSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Button(action: { AIProcessAdvisor.shared.inspectApp(app) }) {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L("问 AI", "Ask AI"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(L("问问 AI：这个进程起什么作用？关掉会有什么影响？", "Ask AI: What does this process do, and is it safe to quit?"))

                    Text(ByteFmt.compact(app.footprintBytes))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isHeavy ? Color.orange : .primary)
                        .frame(minWidth: 58, alignment: .trailing)
                        .fixedSize()

                    if app.canTerminate {
                        if needsForce {
                            Button(role: .destructive, action: { monitor.quitApp(app, force: true) }) {
                                Text(L("强制退出", "Force Quit"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.red)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        } else {
                            Button(action: {
                                if app.isProtectedDevApp {
                                    monitor.appToConfirmDevQuit = app
                                } else {
                                    monitor.quitApp(app, force: false)
                                }
                            }) {
                                Text(L("关闭", "Quit"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    } else {
                        Text(L("系统服务", "System"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .frame(minWidth: 52, alignment: .trailing)
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                if expandable {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        monitor.toggleGroupExpanded(app.id)
                    }
                }
            }
            .contextMenu {
                Button {
                    AIProcessAdvisor.shared.inspectApp(app)
                } label: {
                    Label(L("✦ 问问 AI：进程作用与关闭影响", "✦ Ask AI: Role & Quit Impact"), systemImage: "sparkles")
                }
                if expandable {
                    Button(isExpanded ? L("收起内部子进程", "Collapse Subprocesses") : L("展开内部子进程 (\(app.processCount))", "Expand Subprocesses (\(app.processCount))")) {
                        monitor.toggleGroupExpanded(app.id)
                    }
                }
                if app.canTerminate {
                    Divider()
                    Button(role: .destructive) {
                        if app.isProtectedDevApp {
                            monitor.appToConfirmDevQuit = app
                        } else {
                            monitor.quitApp(app, force: needsForce)
                        }
                    } label: {
                        Label(needsForce ? L("强制退出 \(app.name)", "Force Quit \(app.name)") : L("关闭 \(app.name)", "Quit \(app.name)"), systemImage: "xmark.circle")
                    }
                }
            }

            if isExpanded {
                subProcessTray(for: app)
            }
        }
    }

    private func subProcessTray(for app: RunningAppMemoryItem) -> some View {
        let showAll = monitor.showAllSubProcsIds.contains(app.id)
        let majorLimit = 6
        let visibleSubs = showAll ? app.subProcesses : Array(app.subProcesses.prefix(majorLimit))
        let hiddenCount = max(0, app.subProcesses.count - visibleSubs.count)

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(visibleSubs.enumerated()), id: \.element.id) { sIdx, sub in
                let forceSub = monitor.pendingForceKillPids.contains(sub.pid)
                HStack(spacing: 10) {
                    Circle()
                        .fill(sub.isMainProcess ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(width: 5.5, height: 5.5)

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 6) {
                            Text(sub.title)
                                .font(.system(size: 11.5, weight: sub.isMainProcess ? .semibold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if sub.isMainProcess {
                                Text(L("主进程", "Main"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 0.5)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                            }
                        }
                        Text(sub.detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Button(action: { AIProcessAdvisor.shared.inspectSubProcess(sub, parentName: app.name) }) {
                        HStack(spacing: 2.5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(L("问 AI", "Ask AI"))
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .help(L("问问 AI：该子进程起什么作用？结束它会有什么影响？", "Ask AI: Role & impact of terminating this subprocess"))

                    Text(ByteFmt.compact(sub.footprintBytes))
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    if sub.canTerminate {
                        Button(action: { monitor.quitSingleProcess(sub, force: forceSub) }) {
                            Text(forceSub ? L("强杀", "Kill") : L("结束", "Stop"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(forceSub ? Color.red : .primary)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.leading, 42)
                .padding(.trailing, 14)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                .contextMenu {
                    Button {
                        AIProcessAdvisor.shared.inspectSubProcess(sub, parentName: app.name)
                    } label: {
                        Label(L("✦ 问问 AI：子进程作用与关闭影响", "✦ Ask AI: Subprocess Role & Impact"), systemImage: "sparkles")
                    }
                    if sub.canTerminate {
                        Divider()
                        Button(role: .destructive) {
                            monitor.quitSingleProcess(sub, force: forceSub)
                        } label: {
                            Label(forceSub ? L("强杀子进程 (PID \(String(sub.pid)))", "Force Kill Subprocess (PID \(String(sub.pid)))") : L("结束子进程 (PID \(String(sub.pid)))", "Terminate Subprocess (PID \(String(sub.pid)))"), systemImage: "xmark.circle")
                        }
                    }
                }

                if sIdx < visibleSubs.count - 1 {
                    Divider().padding(.leading, 56)
                }
            }

            if hiddenCount > 0 || showAll {
                HStack {
                    Button(action: {
                        if showAll {
                            monitor.showAllSubProcsIds.remove(app.id)
                        } else {
                            monitor.showAllSubProcsIds.insert(app.id)
                        }
                    }) {
                        Text(showAll ? L("收起轻量辅助进程", "Collapse auxiliary subprocesses") : L("展开其余 \(hiddenCount) 个轻量辅助进程…", "Show \(hiddenCount) more auxiliary subprocesses…"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.leading, 56)
                .padding(.vertical, 6)
            }
        }
        .background(Color.primary.opacity(0.03))
    }

    private func legendRow(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 12, weight: .semibold, design: .rounded))
        }
    }

    private func miniStatBox(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14.5, weight: .semibold, design: .rounded)).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    }
}
