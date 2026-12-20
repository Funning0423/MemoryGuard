import AppKit
import SwiftUI

final class HistoryViewModel: ObservableObject {
    @Published var disk: DiskOverview = .current()
    @Published var guardCfg: GuardSummaryConfig = .load()
    @Published var records: [AuditRecord] = []
    @Published var selectedId: String? = nil
    @Published var isRunningClean: Bool = false
    private var lastAutoTriggerAttemptAt: TimeInterval = 0

    private static var safeSystemFirstPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/.cargo/bin"
    }

    var selectedRecord: AuditRecord? {
        if let sid = selectedId, let found = records.first(where: { $0.id == sid }) {
            return found
        }
        return records.first
    }

    var totalFreedBytes: Int64 {
        records.reduce(0) { $0 + max(0, $1.deltaBytes) }
    }

    init() { reload() }

    func reload() {
        disk = .current()
        guardCfg = .load()
        records = AuditStore.loadAll()
        if selectedId == nil || !records.contains(where: { $0.id == selectedId }) {
            selectedId = records.first?.id
        }
    }

    static func runCleaner(_ arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [CleanerScriptLocator.scriptPath] + arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = safeSystemFirstPath
        proc.environment = env
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationReason == .exit && proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    static var commandFailure: String {
        L("操作未完成。请检查系统 Python 3、磁盘空间和权限。",
          "Could not complete the operation. Check system Python 3, disk space and permissions.")
    }

    static func confirmCleanup(automatic: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = automatic
            ? L("开启低空间自动清理？", "Enable automatic cleanup?")
            : L("立即清理缓存和日志？", "Clean caches and logs now?")
        alert.informativeText = automatic
            ? L("将添加后台任务。低于阈值时会自动永久删除符合规则的缓存和日志，不再逐次询问。不会清空废纸篓。",
                "A background job will permanently delete eligible caches and logs below the threshold without asking again. Trash is excluded.")
            : L("符合规则的缓存和日志将永久删除，不会清空废纸篓。若要逐项检查，请先使用智能清理。",
                "Eligible caches and logs will be permanently deleted. Trash is excluded. Use Smart Clean to review individual items first.")
        alert.addButton(withTitle: L("取消", "Cancel"))
        alert.addButton(withTitle: automatic ? L("开启", "Enable") : L("清理", "Clean"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func showCommandFailure() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Self.commandFailure
        alert.runModal()
    }

    func updateAutoGuard(enabled: Bool, thresholdGB: Double) {
        guard !isRunningClean else { return }
        if enabled && !GuardSummaryConfig.load().enabled && !Self.confirmCleanup(automatic: true) { return }
        isRunningClean = true
        let langArg = AppLanguageManager.shared.effectiveLangCode
        let args = enabled
            ? ["install", "--threshold-gb", String(thresholdGB), "--recover-gb", String(thresholdGB + 0.5)]
            : ["pause"]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let success = Self.runCleaner(["--lang", langArg, "guard"] + args)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunningClean = false
                self.reload()
                if !success || self.guardCfg.enabled != enabled { self.showCommandFailure() }
            }
        }
    }

    func runQuickCleanNow() {
        if SmartCleanViewModel.shared.isInFlightSession {
            NavigationState.shared.selectedTab = .smartClean
            return
        }
        guard !isRunningClean, Self.confirmCleanup(automatic: false) else { return }
        isRunningClean = true
        let langArg = AppLanguageManager.shared.effectiveLangCode
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let success = Self.runCleaner(["--lang", langArg, "quick-clean", "--min-mb", "10"])
            DispatchQueue.main.async {
                self?.isRunningClean = false
                self?.reload()
                if !success { self?.showCommandFailure() }
            }
        }
    }

    func triggerAutoGuardCheckIfNeeded() {
        guard !isRunningClean && !SmartCleanViewModel.shared.isInFlightSession else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastAutoTriggerAttemptAt >= 120.0 else { return }
        let curDisk = DiskOverview.current()
        let curCfg = GuardSummaryConfig.load()
        disk = curDisk
        guardCfg = curCfg
        guard curCfg.shouldTriggerImmediately(availableBytes: curDisk.availableBytes) else { return }

        lastAutoTriggerAttemptAt = now
        isRunningClean = true
        let langArg = AppLanguageManager.shared.effectiveLangCode
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = Self.runCleaner(["--lang", langArg, "guard", "check"])
            DispatchQueue.main.async {
                self?.isRunningClean = false
                self?.reload()
            }
        }
    }

    func resetGuardCooldownAndCheckNow() {
        guard !isRunningClean else { return }
        isRunningClean = true
        lastAutoTriggerAttemptAt = Date().timeIntervalSince1970
        let langArg = AppLanguageManager.shared.effectiveLangCode
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let success = ["reset", "check"].allSatisfy { Self.runCleaner(["--lang", langArg, "guard", $0]) }
            DispatchQueue.main.async {
                self?.isRunningClean = false
                self?.reload()
                if !success { self?.showCommandFailure() }
            }
        }
    }
}

struct StorageHistoryView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var vm: HistoryViewModel
    private let driveIcon: NSImage = {
        let img = NSWorkspace.shared.icon(forFile: "/")
        img.size = NSSize(width: 44, height: 44)
        return img
    }()

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            HStack(spacing: 0) {
                sidebarList
                    .frame(width: 278)
                Divider()
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerSection: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Image(nsImage: driveIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("Macintosh HD")
                            .font(.system(size: 15, weight: .semibold))
                        Menu {
                            Button(vm.guardCfg.enabled ? L("暂停自动守护", "Pause Auto-Guard") : L("开启自动清理", "Enable Auto-Clean")) {
                                vm.updateAutoGuard(enabled: !vm.guardCfg.enabled, thresholdGB: vm.guardCfg.thresholdGB)
                            }
                            if vm.guardCfg.isCircuitOpen || vm.guardCfg.cooldownRemainingMin > 0 {
                                Button(L("解除冷却休眠并立即检测", "Reset Cooldown & Check Now")) {
                                    vm.resetGuardCooldownAndCheckNow()
                                }
                            }
                            Divider()
                            ForEach([5.0, 6.0, 8.0, 10.0, 12.0], id: \.self) { gb in
                                Button(String(format: L("触发水位：< %.0f GB%@", "Threshold: < %.0f GB%@"), gb, abs(vm.guardCfg.thresholdGB - gb) < 0.2 ? " ✓" : "")) {
                                    vm.updateAutoGuard(enabled: true, thresholdGB: gb)
                                }
                                .disabled(!vm.guardCfg.enabled)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(!vm.guardCfg.enabled ? Color.secondary : (vm.guardCfg.isCircuitOpen ? Color.orange : Color.green))
                                    .frame(width: 6.5, height: 6.5)
                                Text(!vm.guardCfg.enabled
                                     ? L("自动清理已关闭", "Auto-Clean Off")
                                     : (vm.guardCfg.isCircuitOpen
                                        ? L("无可清缓存 · 休眠 \(vm.guardCfg.circuitRemainingMin)m", "No cleanable cache · Snoozed \(vm.guardCfg.circuitRemainingMin)m")
                                        : String(format: L("自动守护 < %.1f GB", "Auto-Guard < %.1f GB"), vm.guardCfg.thresholdGB)))
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.primary.opacity(0.05)))
                        Spacer(minLength: 8)
                        Text(L("可用 \(ByteFmt.string(vm.disk.availableBytes)) / 共 \(ByteFmt.string(vm.disk.totalBytes))",
                               "\(ByteFmt.string(vm.disk.availableBytes)) free of \(ByteFmt.string(vm.disk.totalBytes))"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(vm.disk.availableBytes < 8_589_934_592 ? Color.orange : Color.accentColor)
                                .frame(width: max(8, geo.size.width * vm.disk.usedRatio))
                        }
                    }
                    .frame(height: 7)
                }

                HStack(spacing: 8) {
                    Button(action: { NavigationState.shared.selectedTab = .settings }) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .help(L("自定义自动清理触发阈值与巡检策略", "Configure Auto-Guard threshold & policy"))
                    .accessibilityLabel(L("守护设置", "Guard Settings"))

                    Button(action: { vm.reload() }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .help(L("刷新磁盘状态与清理记录", "Refresh disk status & cleanup log"))
                    .accessibilityLabel(L("刷新", "Refresh"))

                    Button(action: { vm.runQuickCleanNow() }) {
                        HStack(spacing: 5) {
                            if vm.isRunningClean {
                                ProgressView().controlSize(.small)
                                Text(L("正在清理…", "Cleaning…"))
                            } else {
                                Image(systemName: "sparkles")
                                Text(L("立即清理", "Quick Clean"))
                            }
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isRunningClean)
                }
                .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    private var sidebarList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("清理记录", "Cleanup Log"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("累计释放 \(ByteFmt.string(vm.totalFreedBytes))", "Total Freed \(ByteFmt.string(vm.totalFreedBytes))"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(vm.records) { rec in
                        sidebarRow(rec)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
        .background(Color.primary.opacity(0.02))
    }

    private func sidebarRow(_ rec: AuditRecord) -> some View {
        let isSelected = (vm.selectedRecord?.id == rec.id)
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(rec.isAutoGuard ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                    .frame(width: 28, height: 28)
                Image(systemName: rec.symbolName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(rec.isAutoGuard ? Color.accentColor : .secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(rec.actionTitle)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(rec.timeDisplay)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if rec.deltaBytes > 0 {
                Text(ByteFmt.string(rec.deltaBytes, signed: true))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.green)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture { vm.selectedId = rec.id }
    }
}
