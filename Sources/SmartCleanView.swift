import AppKit
import SwiftUI

struct ScannedJunkItem: Identifiable {
    let id: String
    let category: String
    let tier: String
    let rawTitle: String
    let sizeBytes: Int64
    let targetPath: String?
    let rawNote: String
    let running: Bool
    let strictGuard: Bool
    let quickEligible: Bool

    var title: String { CleanerTextLocalizer.localizeTitle(rawTitle) }
    var note: String { CleanerTextLocalizer.localizeNote(rawNote) }
}

final class SmartCleanViewModel: ObservableObject {
    static let shared = SmartCleanViewModel()

    static let categoryKeysAndIcons: [(String, String)] = [
        ("im", "message.fill"),
        ("browsers", "globe"),
        ("dev", "hammer.fill"),
        ("orphans", "puzzlepiece.extension.fill"),
        ("ai", "cpu.fill"),
        ("system", "trash.fill"),
        ("caches", "internaldrive"),
        ("logs", "doc.text.fill")
    ]

    static func categoryFullTitle(_ key: String) -> String {
        switch key {
        case "im": return L("即时通讯与办公缓存（微信 / 企业微信 / 飞书）", "Messaging & Office Caches (WeChat / WeCom / Feishu)")
        case "browsers": return L("浏览器与桌面应用内核缓存（含离线与更新包）", "Browser & Web Engine Caches (Profiles & Updaters)")
        case "dev": return L("开发者工具链、隔离包缓存与闲置依赖", "Developer Toolchains, Package Stores & Stale Deps")
        case "orphans": return L("已卸载软件残留孤儿目录（需手动确认）", "Uninstalled App Leftovers (Manual Review)")
        case "ai": return L("AI 模型权重与历史快照备份（需手动确认）", "Local AI Model Weights & Backups (Manual Review)")
        case "system": return L("废纸篓与下载目录安装包镜像", "Trash & Downloaded Installer Images")
        case "caches": return L("系统与沙盒通用缓存", "General User & Sandbox Caches")
        case "logs": return L("应用运行诊断日志与崩溃转储", "Diagnostic Logs & Crash Reports")
        default: return L("其他缓存", "Other Caches")
        }
    }

    @Published var items: [ScannedJunkItem] = []
    @Published var selectedIds: Set<String> = []
    @Published var expandedCategories: Set<String> = []
    @Published var permissionSkippedCount: Int = 0
    @Published var isScanning: Bool = false
    @Published var isBackgroundRefreshing: Bool = false
    @Published var deepScanMode: Bool = true
    @Published var bannerNote: String? = nil

    @Published var stage: CleanExecutionStage = .idle
    @Published var cleanProgress: Double = 0.0
    @Published var processedBytes: Int64 = 0
    @Published var targetCleanBytes: Int64 = 0
    @Published var currentItemTitle: String = ""
    @Published var currentItemCategory: String = "caches"
    @Published var currentItemBytes: Int64 = 0
    @Published var currentItemIndex: Int = 0
    @Published var totalCleanItems: Int = 0
    @Published var categorySteps: [CleanCategoryStep] = []
    @Published var completedCategories: Set<String> = []
    @Published var completionSummary: CleanCompletionSummary? = nil
    @Published var showConfirmCleanAlert: Bool = false

    private let procLock = NSLock()
    private var activeProcess: Process? = nil
    private var earlyStopRequested: Bool = false
    private var sleepAssertion: NSObjectProtocol? = nil
    private var pendingQuitCallback: (() -> Void)? = nil
    private var categoryRemainingCounts: [String: Int] = [:]

    private static var safeSystemFirstPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/.cargo/bin"
    }

    var isCleaning: Bool {
        stage == .cleaning || stage == .paused || stage == .stopping
    }

    var isInFlightSession: Bool {
        stage == .cleaning || stage == .paused || stage == .stopping
    }

    private var scriptPath: String {
        CleanerScriptLocator.scriptPath
    }

    var discoveredTotalBytes: Int64 {
        items.reduce(0) { $0 + $1.sizeBytes }
    }

    var selectedTotalBytes: Int64 {
        items.filter { selectedIds.contains($0.id) }.reduce(0) { $0 + $1.sizeBytes }
    }

    var unselectedReviewBytes: Int64 {
        max(0, discoveredTotalBytes - selectedTotalBytes)
    }

    func selectOnlySafeItems() {
        var safeSet: Set<String> = []
        for it in items where it.quickEligible && !(it.running && it.strictGuard) && it.id != "dev_pnpm" {
            safeSet.insert(it.id)
        }
        selectedIds = safeSet
    }

    func toggleCategoryExpanded(_ catKey: String) {
        if expandedCategories.contains(catKey) {
            expandedCategories.remove(catKey)
        } else {
            expandedCategories.insert(catKey)
        }
    }

    func toggleExpandAll(allCategoryKeys: [String]) {
        if expandedCategories.count == allCategoryKeys.count {
            expandedCategories.removeAll()
        } else {
            expandedCategories = Set(allCategoryKeys)
        }
    }

    func toggleCategoryGroup(_ group: [ScannedJunkItem]) {
        let unlocked = group.filter { !($0.running && $0.strictGuard) }
        let allSelected = !unlocked.isEmpty && unlocked.allSatisfy { selectedIds.contains($0.id) }
        if allSelected {
            for it in unlocked { selectedIds.remove(it.id) }
        } else {
            for it in unlocked { selectedIds.insert(it.id) }
        }
    }

    func runScan(silentBackground: Bool = false) {
        guard !isScanning && !isBackgroundRefreshing && !isInFlightSession else { return }
        if silentBackground {
            isBackgroundRefreshing = true
        } else {
            stage = .idle
            completionSummary = nil
            isScanning = true
            bannerNote = nil
        }
        let sp = scriptPath
        let isDeep = deepScanMode
        let cats = isDeep
            ? "caches,logs,browsers,im,dev,ai,system,orphans"
            : "caches,logs,browsers,im,dev,system"
        let minMB = isDeep ? "3" : "8"
        let langArg = AppLanguageManager.shared.effectiveLangCode
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outData = Self.execPython(args: [sp, "--lang", langArg, "scan", "--categories", cats, "--min-mb", minMB, "--json"])
            var validScan = false
            var parsed: [ScannedJunkItem] = []
            var autoSel: Set<String> = []
            var permSkipped = 0
            if let data = outData,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let arr = obj["items"] as? [[String: Any]] {
                validScan = true
                permSkipped = (obj["permission_skipped_count"] as? NSNumber)?.intValue ?? 0
                for it in arr {
                    let tier = (it["tier"] as? String) ?? "L2"
                    let act = (it["action_type"] as? String) ?? ""
                    let qe = (it["quick_eligible"] as? Bool) ?? true
                    if act == "advisory" { continue }
                    if !isDeep && !qe { continue }

                    let id = (it["id"] as? String) ?? UUID().uuidString
                    let cat = (it["category"] as? String) ?? "caches"
                    let rawTitle = (it["title"] as? String) ?? id
                    let sb = (it["size_bytes"] as? NSNumber)?.int64Value ?? 0
                    let tp = it["target_path"] as? String
                    let note = (it["note"] as? String) ?? ""
                    let run = (it["running"] as? Bool) ?? false
                    let strict = (it["strict_running_guard"] as? Bool) ?? false

                    let item = ScannedJunkItem(
                        id: id, category: cat, tier: tier,
                        rawTitle: rawTitle,
                        sizeBytes: sb, targetPath: tp, rawNote: note,
                        running: run, strictGuard: strict, quickEligible: qe
                    )
                    parsed.append(item)
                    if qe && tier != "L3" && cat != "orphans" && cat != "ai" && !(run && strict) && id != "dev_pnpm" {
                        autoSel.insert(id)
                    }
                }
            }
            parsed.sort {
                if $0.sizeBytes != $1.sizeBytes { return $0.sizeBytes > $1.sizeBytes }
                return $0.title < $1.title
            }
            DispatchQueue.main.async {
                self?.bannerNote = validScan ? nil : L("扫描未完成。请检查磁盘访问权限和系统 Python 3.9 或更高版本。", "Scan incomplete. Check disk permissions and system Python 3.9 or later.")
                self?.items = parsed
                self?.selectedIds = autoSel
                self?.expandedCategories = []
                self?.permissionSkippedCount = permSkipped
                self?.isScanning = false
                self?.isBackgroundRefreshing = false
                StorageQuickSnapshotCache.shared.warmIfNeeded(force: true)
            }
        }
    }

    static func iconForCategory(_ key: String) -> String {
        for (k, ic) in categoryKeysAndIcons where k == key { return ic }
        return "sparkles"
    }

    private func acquireSleepGuard() {
        guard sleepAssertion == nil else { return }
        sleepAssertion = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: L("Memory Guard 正在执行安全空间清理", "Memory Guard is performing safe storage cleanup")
        )
    }

    private func releaseSleepGuard() {
        if let tok = sleepAssertion {
            ProcessInfo.processInfo.endActivity(tok)
            sleepAssertion = nil
        }
    }

    func pauseCleaning() {
        guard stage == .cleaning else { return }
        procLock.lock()
        let pid = (activeProcess?.isRunning == true) ? activeProcess?.processIdentifier : nil
        procLock.unlock()
        guard let pid = pid, pid > 1 else { return }
        SafeProcessKiller.sendSignal(SIGUSR1, to: pid)
        stage = .paused
        releaseSleepGuard()
    }

    func resumeCleaning() {
        guard stage == .paused else { return }
        procLock.lock()
        let pid = (activeProcess?.isRunning == true) ? activeProcess?.processIdentifier : nil
        procLock.unlock()
        guard let pid = pid, pid > 1 else { return }
        acquireSleepGuard()
        SafeProcessKiller.sendSignal(SIGUSR2, to: pid)
        stage = .cleaning
    }

    func stopCleaningSafely(onStopped: (() -> Void)? = nil) {
        guard isInFlightSession else {
            onStopped?()
            return
        }
        if let cb = onStopped { pendingQuitCallback = cb }
        stage = .stopping
        procLock.lock()
        earlyStopRequested = true
        let pid = (activeProcess?.isRunning == true) ? activeProcess?.processIdentifier : nil
        procLock.unlock()
        if let pid = pid, pid > 1 {
            SafeProcessKiller.sendSignal(SIGTERM, to: pid)
        }
    }

    func dismissCompletion() {
        withAnimation(.easeInOut(duration: 0.20)) {
            stage = .idle
            completionSummary = nil
        }
    }

    private func cleanerFailed(_ onDone: @escaping () -> Void) {
        procLock.lock()
        activeProcess = nil
        procLock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.releaseSleepGuard()
            self.stage = .idle
            self.items = []
            self.selectedIds = []
            self.bannerNote = L("无法确认清理结果。请检查系统 Python 3 和访问权限，重新扫描后再试。", "Cleanup could not be verified. Check system Python 3 and permissions, then scan again.")
            let quit = self.pendingQuitCallback
            self.pendingQuitCallback = nil
            onDone()
            quit?()
        }
    }

    func cleanSelected(onDone: @escaping () -> Void) {
        let selectedItems = items.filter { selectedIds.contains($0.id) }
        guard !selectedItems.isEmpty && !isInFlightSession else { return }

        var groupedOrdered: [ScannedJunkItem] = []
        var steps: [CleanCategoryStep] = []
        var catCounts: [String: Int] = [:]
        var catSums: [(String, String, [ScannedJunkItem], Int64)] = []
        for (catKey, icon) in Self.categoryKeysAndIcons {
            let grp = selectedItems.filter { $0.category == catKey }
            if !grp.isEmpty {
                let s = grp.reduce(0) { $0 + $1.sizeBytes }
                catSums.append((catKey, icon, grp, s))
            }
        }
        catSums.sort { $0.3 > $1.3 }
        for (catKey, icon, grp, _) in catSums {
            groupedOrdered.append(contentsOf: grp)
            steps.append(CleanCategoryStep(id: catKey, icon: icon))
            catCounts[catKey] = grp.count
        }

        let orderedIds = groupedOrdered.map { $0.id }
        let totalEstBytes = groupedOrdered.reduce(Int64(0)) { $0 + $1.sizeBytes }
        totalCleanItems = orderedIds.count
        targetCleanBytes = totalEstBytes
        processedBytes = 0
        cleanProgress = 0.02
        currentItemIndex = 1
        currentItemTitle = groupedOrdered.first?.title ?? ""
        currentItemCategory = groupedOrdered.first?.category ?? "caches"
        currentItemBytes = groupedOrdered.first?.sizeBytes ?? 0
        categorySteps = steps
        completedCategories = []
        categoryRemainingCounts = catCounts
        completionSummary = nil
        bannerNote = nil
        withAnimation(.easeInOut(duration: 0.22)) {
            stage = .cleaning
        }
        acquireSleepGuard()

        let sp = scriptPath
        let langArg = AppLanguageManager.shared.effectiveLangCode
        let idArg = orderedIds.joined(separator: ",")
        let startedAt = Date().timeIntervalSince1970
        procLock.lock()
        earlyStopRequested = false
        procLock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [sp, "--lang", langArg, "clean", "--ids", idArg, "--mode", "delete", "--include-running", "--confirm", "--progress-stderr", "--json"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = Self.safeSystemFirstPath
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let bufLock = NSLock()
            var stderrBuffer = ""
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty, let str = String(data: chunk, encoding: .utf8) else { return }
                var linesToParse: [String] = []
                bufLock.lock()
                if stderrBuffer.utf8.count > 65_536 { stderrBuffer.removeAll(keepingCapacity: true) }
                stderrBuffer.append(str)
                while let nl = stderrBuffer.firstIndex(of: "\n") {
                    let line = String(stderrBuffer[..<nl])
                    stderrBuffer.removeSubrange(...nl)
                    if line.hasPrefix("__MG_PROG__") {
                        linesToParse.append(String(line.dropFirst("__MG_PROG__".count)))
                    }
                }
                bufLock.unlock()
                for jsonLine in linesToParse {
                    self?.consumeProgressJSON(jsonLine)
                }
            }

            self?.procLock.lock()
            self?.activeProcess = proc
            let shouldAbortImmediately = self?.earlyStopRequested ?? false
            self?.procLock.unlock()

            do { try proc.run() } catch {
                errPipe.fileHandleForReading.readabilityHandler = nil
                self?.cleanerFailed(onDone)
                return
            }
            if shouldAbortImmediately && proc.isRunning && proc.processIdentifier > 1 {
                SafeProcessKiller.sendSignal(SIGTERM, to: proc.processIdentifier)
            }
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            errPipe.fileHandleForReading.readabilityHandler = nil

            self?.procLock.lock()
            self?.activeProcess = nil
            self?.procLock.unlock()

            var delta: Int64 = 0
            var afterAvail: Int64 = DiskOverview.current().availableBytes
            var okCount = 0
            var wasCancelled = false
            guard proc.terminationStatus == 0,
                  let obj = try? JSONSerialization.jsonObject(with: outData) as? [String: Any],
                  obj["results"] is [[String: Any]] else {
                self?.cleanerFailed(onDone)
                return
            }
            do {
                delta = (obj["delta_available_bytes"] as? NSNumber)?.int64Value ?? 0
                if let aft = (obj["after_available_bytes"] as? NSNumber)?.int64Value { afterAvail = aft }
                wasCancelled = (obj["cancelled"] as? Bool) ?? false
                if let resArr = obj["results"] as? [[String: Any]] {
                    okCount = resArr.filter { ($0["status"] as? String) == "ok" }.count
                }
            }

            let elapsed = Date().timeIntervalSince1970 - startedAt
            if !wasCancelled && elapsed < 0.85 {
                DispatchQueue.main.async {
                    self?.cleanProgress = 1.0
                    self?.processedBytes = totalEstBytes
                }
                Thread.sleep(forTimeInterval: max(0.18, 0.85 - elapsed))
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.activeProcess = nil
                self.releaseSleepGuard()
                if let quitCB = self.pendingQuitCallback {
                    self.pendingQuitCallback = nil
                    onDone()
                    quitCB()
                    return
                }
                let finalProcBytes = wasCancelled ? self.processedBytes : max(self.processedBytes, totalEstBytes)
                self.cleanProgress = 1.0
                self.completionSummary = CleanCompletionSummary(
                    freedBytes: delta,
                    estimatedProcessedBytes: finalProcBytes,
                    afterAvailableBytes: afterAvail,
                    cleanedCount: okCount,
                    totalRequestedCount: orderedIds.count,
                    wasStoppedEarly: wasCancelled
                )
                withAnimation(.easeInOut(duration: 0.24)) {
                    self.stage = .completed
                }
                onDone()
                self.runScan(silentBackground: true)
                StorageSurgeViewModel.shared.runSurgeScan(silentOnlySaveBaseline: true)
            }
        }
    }

    private func consumeProgressJSON(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let phase = obj["phase"] as? String else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isInFlightSession else { return }
            switch phase {
            case "paused":
                if self.stage != .stopping { self.stage = .paused }
            case "resumed":
                if self.stage == .paused { self.stage = .cleaning }
            case "item_start":
                let idx = (obj["index"] as? NSNumber)?.intValue ?? self.currentItemIndex
                let rawTitle = (obj["title"] as? String) ?? ""
                let cat = (obj["category"] as? String) ?? "caches"
                let itBytes = (obj["item_bytes"] as? NSNumber)?.int64Value ?? 0
                let doneB = (obj["done_bytes"] as? NSNumber)?.int64Value ?? self.processedBytes
                let totB = max(1, (obj["total_bytes"] as? NSNumber)?.int64Value ?? max(1, self.targetCleanBytes))
                self.currentItemIndex = idx
                self.currentItemTitle = AuditStore.cleanItemTitle(rawTitle)
                self.currentItemCategory = cat
                self.currentItemBytes = itBytes
                self.processedBytes = doneB
                let byteFrac = Double(doneB) / Double(totB)
                let countFrac = Double(max(0, idx - 1)) / Double(max(1, self.totalCleanItems))
                self.cleanProgress = max(self.cleanProgress, min(0.98, byteFrac * 0.78 + countFrac * 0.22))
            case "subprogress":
                let doneB = (obj["done_bytes"] as? NSNumber)?.int64Value ?? self.processedBytes
                let totB = max(1, (obj["total_bytes"] as? NSNumber)?.int64Value ?? max(1, self.targetCleanBytes))
                self.processedBytes = max(self.processedBytes, doneB)
                let byteFrac = Double(self.processedBytes) / Double(totB)
                let countFrac = Double(max(0, self.currentItemIndex - 1)) / Double(max(1, self.totalCleanItems))
                self.cleanProgress = max(self.cleanProgress, min(0.98, byteFrac * 0.78 + countFrac * 0.22))
            case "item_done":
                let idx = (obj["index"] as? NSNumber)?.intValue ?? self.currentItemIndex
                let cat = (obj["category"] as? String) ?? "caches"
                let doneB = (obj["done_bytes"] as? NSNumber)?.int64Value ?? self.processedBytes
                let totB = max(1, (obj["total_bytes"] as? NSNumber)?.int64Value ?? max(1, self.targetCleanBytes))
                self.processedBytes = max(self.processedBytes, doneB)
                let rem = (self.categoryRemainingCounts[cat] ?? 1) - 1
                self.categoryRemainingCounts[cat] = rem
                if rem <= 0 { self.completedCategories.insert(cat) }
                let byteFrac = Double(self.processedBytes) / Double(totB)
                let countFrac = Double(idx) / Double(max(1, self.totalCleanItems))
                self.cleanProgress = max(self.cleanProgress, min(0.99, byteFrac * 0.78 + countFrac * 0.22))
            default:
                break
            }
        }
    }

    private static func execPython(args: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.safeSystemFirstPath
        proc.environment = env
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }
}

struct SmartCleanView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject private var vm = SmartCleanViewModel.shared
    @ObservedObject var historyVM: HistoryViewModel
    @AppStorage("mg_hide_fda_inline_tip") private var hideFDATip: Bool = false

    private var sortedCategoryGroups: [(String, String, String, [ScannedJunkItem], Int64)] {
        var result: [(String, String, String, [ScannedJunkItem], Int64)] = []
        for (catKey, icon) in SmartCleanViewModel.categoryKeysAndIcons {
            let group = vm.items.filter { $0.category == catKey }
            if !group.isEmpty {
                let sum = group.reduce(0) { $0 + $1.sizeBytes }
                result.append((catKey, SmartCleanViewModel.categoryFullTitle(catKey), icon, group, sum))
            }
        }
        result.sort { $0.4 > $1.4 }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            Divider()
            if vm.isInFlightSession {
                CleanActiveShowcaseView(
                    stage: vm.stage,
                    progress: vm.cleanProgress,
                    processedBytes: vm.processedBytes,
                    targetBytes: vm.targetCleanBytes,
                    currentTitle: vm.currentItemTitle,
                    currentCategoryIcon: SmartCleanViewModel.iconForCategory(vm.currentItemCategory),
                    currentItemBytes: vm.currentItemBytes,
                    currentIndex: vm.currentItemIndex,
                    totalCount: vm.totalCleanItems,
                    categorySteps: vm.categorySteps,
                    activeCategoryKey: vm.currentItemCategory,
                    completedCategories: vm.completedCategories,
                    onPause: { vm.pauseCleaning() },
                    onResume: { vm.resumeCleaning() },
                    onStopSafely: { vm.stopCleaningSafely() }
                )
            } else if vm.stage == .completed, let summary = vm.completionSummary {
                CleanCompletionStageView(
                    summary: summary,
                    isRefreshingInBackground: vm.isBackgroundRefreshing,
                    onFinish: { vm.dismissCompletion() },
                    onOpenHistory: {
                        vm.dismissCompletion()
                        NavigationState.shared.selectedTab = .history
                    }
                )
            } else if vm.isScanning {
                CleanRadarScanStageView()
            } else if let note = vm.bannerNote {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.largeTitle).foregroundStyle(Color.orange)
                    Text(note).multilineTextAlignment(.center)
                    Button(L("重新扫描", "Rescan")) { vm.runScan() }
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.green)
                    Text(L("你的 Mac 目前非常干净", "Your Mac Is Looking Clean"))
                        .font(.system(size: 15, weight: .semibold))
                    Text(L("未发现达到阈值的可清理缓存或残留项", "No cleanable caches or leftovers above threshold were found"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if vm.permissionSkippedCount > 0 && !hideFDATip {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.orange)
                                Text(L("有 \(vm.permissionSkippedCount) 个受系统保护沙盒目录（如微信/企业微信容器深层缓存）未授权读取",
                                       "\(vm.permissionSkippedCount) protected sandbox containers require Full Disk Access for deep scanning"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(L("开启完全磁盘访问…", "Full Disk Access…")) {
                                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(u)
                                    }
                                }
                                .controlSize(.mini)
                                .fixedSize()
                                Button(action: { hideFDATip = true }) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("关闭权限提示", "Dismiss permission tip"))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.08)))
                        }
                        ForEach(sortedCategoryGroups, id: \.0) { (catKey, catTitle, icon, group, sum) in
                            categorySection(catKey: catKey, title: catTitle, icon: icon, group: group, sum: sum)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .onAppear {
            if vm.items.isEmpty && !vm.isScanning && !vm.isInFlightSession && vm.stage != .completed {
                vm.runScan()
            }
        }
        .alert(isPresented: $vm.showConfirmCleanAlert) {
            let selItems = vm.items.filter { vm.selectedIds.contains($0.id) }
            let reviewItems = selItems.filter { !$0.quickEligible || $0.category == "orphans" || $0.category == "ai" || $0.id == "sys_trash" }
            let msg: String
            if reviewItems.isEmpty {
                msg = L("将永久清理已勾选的 \(selItems.count) 项可再生缓存与日志（预计释放 \(ByteFmt.string(vm.selectedTotalBytes))，直接释放物理空间，不经过废纸篓）。",
                        "Permanently clean \(selItems.count) selected regenerable cache & log items (~\(ByteFmt.string(vm.selectedTotalBytes)) freed directly without using Trash).")
            } else {
                msg = L("已勾选 \(selItems.count) 项（共 \(ByteFmt.string(vm.selectedTotalBytes))），其中包含 \(reviewItems.count) 项手动确认类文件（卸载残留/大模型/废纸篓或聊天媒体缓存），永久删除后不可从废纸篓恢复。",
                        "Cleaning \(selItems.count) items (~\(ByteFmt.string(vm.selectedTotalBytes))), including \(reviewItems.count) manual-review items (leftovers, AI weights, Trash, or media caches). Permanent deletion cannot be undone from Trash.")
            }
            return Alert(
                title: Text(L("确认执行空间净化？", "Confirm Permanent Space Cleanup?")),
                message: Text(msg),
                primaryButton: .destructive(Text(L("确认清理", "Clean Now"))) {
                    vm.cleanSelected { historyVM.reload() }
                },
                secondaryButton: .cancel(Text(L("取消", "Cancel")))
            )
        }
    }

    private var topActionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                topActionTitleGroup
                Spacer(minLength: 8)
                topActionControlsGroup
            }
            VStack(alignment: .leading, spacing: 9) {
                topActionTitleGroup
                HStack {
                    Spacer(minLength: 0)
                    topActionControlsGroup
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(.bar)
    }

    private var topActionTitleGroup: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(L("智能深度清理", "Smart Deep Clean"))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if !vm.items.isEmpty && !vm.isInFlightSession && vm.stage != .completed {
                    Text(L("共发现 \(ByteFmt.string(vm.discoveredTotalBytes))", "Found \(ByteFmt.string(vm.discoveredTotalBytes))"))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        .fixedSize()
                }
            }
            Text(headerSubtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var topActionControlsGroup: some View {
        HStack(spacing: 8) {
            if vm.isInFlightSession {
                let isPaused = (vm.stage == .paused)
                HStack(spacing: 6) {
                    Circle()
                        .fill(isPaused ? Color.orange : Color.accentColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(isPaused ? L("已挂起于安全边界", "Paused Safely") : L("后台安全清理中 · \(Int(round(vm.cleanProgress * 100)))%", "Cleaning · \(Int(round(vm.cleanProgress * 100)))%"))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isPaused ? Color.orange : Color.accentColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill((isPaused ? Color.orange : Color.accentColor).opacity(0.11)))
            } else if vm.stage == .completed {
                Button(L("重新扫描", "Rescan")) { vm.runScan() }
                    .controlSize(.small)
                    .fixedSize()
                Button(L("返回清单", "Back to List")) { vm.dismissCompletion() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
            } else {
                HStack(spacing: 2) {
                    modePill(title: L("标准安全", "Safe"), isDeep: false)
                    modePill(title: L("全盘深挖", "Deep"), isDeep: true)
                }
                .padding(2.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                .fixedSize()
                .disabled(vm.isScanning)

                let allKeys = sortedCategoryGroups.map { $0.0 }
                let allExpanded = !allKeys.isEmpty && vm.expandedCategories.count == allKeys.count
                Button(allExpanded ? L("全部收起", "Collapse") : L("全部展开", "Expand")) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.toggleExpandAll(allCategoryKeys: allKeys)
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(vm.items.isEmpty || vm.isScanning)

                Button(L("仅选安全项", "Safe Only")) { vm.selectOnlySafeItems() }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(vm.items.isEmpty || vm.isScanning)

                Button(L("重新扫描", "Rescan")) { vm.runScan() }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(vm.isScanning)

                Button(action: {
                    vm.showConfirmCleanAlert = true
                }) {
                    Text(L("清理 (\(ByteFmt.compact(vm.selectedTotalBytes)))", "Clean (\(ByteFmt.compact(vm.selectedTotalBytes)))"))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(vm.selectedIds.isEmpty || vm.isScanning)
            }
        }
    }

    private var headerSubtitle: String {
        switch vm.stage {
        case .cleaning:
            return L("正在执行安全清理 · 支持中途暂停或安全结束，切换页面与关闭窗口均不中断",
                     "Safe cleanup in progress · Pause or stop cleanly anytime; closing window won't interrupt")
        case .paused:
            return L("清理已暂停在文件边界，零磁盘读写 · 点击「继续清理」可无缝恢复",
                     "Paused cleanly at file boundary with zero disk I/O · Click Resume to continue")
        case .stopping:
            return L("正在等待当前单文件收尾并写入守护日志…", "Finishing current file and writing Guard Log…")
        case .completed:
            return L("清理结果已写入守护日志，点击「返回清单」或「完成」查看剩余项",
                     "Results saved to Guard Log — click Done or Back to List to inspect remaining items")
        case .idle:
            return summarySubtitle
        }
    }

    private var summarySubtitle: String {
        let selStr = L("已选 \(vm.selectedIds.count) 项（预计释放 \(ByteFmt.string(vm.selectedTotalBytes))）",
                       "\(vm.selectedIds.count) selected (est. \(ByteFmt.string(vm.selectedTotalBytes)))")
        if vm.unselectedReviewBytes > 10_485_760 {
            return L("\(selStr) · 待确认 \(ByteFmt.string(vm.unselectedReviewBytes))",
                     "\(selStr) · \(ByteFmt.string(vm.unselectedReviewBytes)) optional")
        }
        return selStr
    }

    private func modePill(title: String, isDeep: Bool) -> some View {
        let active = (vm.deepScanMode == isDeep)
        return Button(action: {
            guard vm.deepScanMode != isDeep else { return }
            vm.deepScanMode = isDeep
            vm.runScan()
        }) {
            Text(title)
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

extension SmartCleanView {
    private func shortPreviewSummary(for group: [ScannedJunkItem], selectedCount: Int, selectedBytes: Int64) -> String {
        let topNames = group.prefix(3).map { item -> String in
            let parts = item.title.components(separatedBy: " · ")
            let core = parts.count > 1 ? parts[1] : item.title
            return core.components(separatedBy: "/").first ?? core
        }
        var seen: [String] = []
        for n in topNames where !seen.contains(n) { seen.append(n) }
        let sample = seen.joined(separator: L("、", ", "))
        let selPart = selectedCount > 0
            ? L("已选 \(selectedCount) 项 (\(ByteFmt.compact(selectedBytes)))", "\(selectedCount) selected (\(ByteFmt.compact(selectedBytes)))")
            : L("默认未勾选（点击展开核对）", "Unchecked by default (click to review)")
        return sample.isEmpty ? selPart : L("\(selPart) · 含 \(sample)", "\(selPart) · incl. \(sample)")
    }

    func categorySection(catKey: String, title: String, icon: String, group: [ScannedJunkItem], sum: Int64) -> some View {
        let isExpanded = vm.expandedCategories.contains(catKey)
        let unlocked = group.filter { !($0.running && $0.strictGuard) }
        let selectedInGroup = group.filter { vm.selectedIds.contains($0.id) }
        let selectedBytesInGroup = selectedInGroup.reduce(0) { $0 + $1.sizeBytes }
        let anySelected = !selectedInGroup.isEmpty
        let hasReviewItems = group.contains { !$0.quickEligible }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Toggle(title, isOn: Binding(
                    get: { anySelected },
                    set: { _ in vm.toggleCategoryGroup(group) }
                ))
                .labelsHidden()
                .disabled(unlocked.isEmpty)

                HStack(spacing: 11) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)

                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                            .frame(width: 30, height: 30)
                        Image(systemName: icon)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(L("\(group.count) 项", "\(group.count) items"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                            if hasReviewItems {
                                Text(L("含需确认项", "Review"))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange.opacity(0.12)))
                            }
                        }
                        Text(shortPreviewSummary(for: group, selectedCount: selectedInGroup.count, selectedBytes: selectedBytesInGroup))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 1.5) {
                        Text(ByteFmt.string(sum))
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(sum >= 1_073_741_824 ? Color.orange : .primary)
                        Text(isExpanded ? L("点击收起", "Collapse") : L("点击展开明细", "Expand"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.toggleCategoryExpanded(catKey)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            if isExpanded {
                Divider().padding(.leading, 14)
                VStack(spacing: 0) {
                    ForEach(Array(group.enumerated()), id: \.element.id) { idx, it in
                        let locked = it.running && it.strictGuard
                        let needsReview = !it.quickEligible
                        HStack(spacing: 10) {
                            Toggle(it.title, isOn: Binding(
                                get: { vm.selectedIds.contains(it.id) },
                                set: { on in
                                    if on { vm.selectedIds.insert(it.id) } else { vm.selectedIds.remove(it.id) }
                                }
                            ))
                            .labelsHidden()
                            .disabled(locked)

                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 6) {
                                    Text(it.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    if locked {
                                        Text(L("运行保护中", "Active Guard"))
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.orange.opacity(0.12)))
                                    } else if needsReview {
                                        Text(L("需确认", "Confirm"))
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.orange.opacity(0.13)))
                                    }
                                }
                                if needsReview && !it.note.isEmpty {
                                    Text(it.note)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let tp = it.targetPath {
                                    Text(tp)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            Spacer(minLength: 8)

                            Text(it.id == "dev_pnpm" ? L("按引用裁剪", "Prune Store") : ByteFmt.string(it.sizeBytes))
                                .font(.system(size: 12, weight: it.sizeBytes >= 209_715_200 ? .semibold : .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(it.sizeBytes >= 524_288_000 ? Color.orange : .secondary)
                                .fixedSize()

                            if let tp = it.targetPath {
                                Button(action: { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: tp) }) {
                                    Image(systemName: "folder").font(.system(size: 11.5))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help(L("在访达中定位预览", "Reveal in Finder"))
                                .accessibilityLabel(L("在访达中定位预览", "Reveal in Finder"))
                            }
                        }
                        .padding(.leading, 40)
                        .padding(.trailing, 14)
                        .padding(.vertical, 9)
                        if idx < group.count - 1 { Divider().padding(.leading, 64) }
                    }
                }
                .background(Color.primary.opacity(0.018))
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
