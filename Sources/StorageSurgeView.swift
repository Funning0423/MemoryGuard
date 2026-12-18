import AppKit
import Darwin
import Foundation
import SwiftUI

enum SurgeTimeWindow: String, CaseIterable, Identifiable {
    case hours24 = "24h"
    case days3 = "3d"
    case days7 = "7d"
    case sinceBaseline = "delta"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hours24: return L("近 24 小时", "24 Hours")
        case .days3: return L("近 3 天", "3 Days")
        case .days7: return L("近 7 天", "7 Days")
        case .sinceBaseline: return L("距基线 Δ", "Baseline Δ")
        }
    }

    var seconds: Int64 {
        switch self {
        case .hours24: return 86_400
        case .days3: return 259_200
        case .days7: return 604_800
        case .sinceBaseline: return 604_800
        }
    }
}

enum SurgeSubTab: String, CaseIterable, Identifiable {
    case hotDirs = "dirs"
    case recentBigFiles = "files"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .hotDirs: return L("暴增目录定位", "Surging Folders")
        case .recentBigFiles: return L("近期新增大文件", "Recent Large Files")
        }
    }
}

struct SurgeRecentFile: Identifiable {
    var id: String { path }
    let path: String
    let name: String
    let sizeBytes: Int64
    let eventEpoch: Int64
    let safety: SubItemCleanSafety
    var tagLabel: String { safety.badgeTitle }
}

struct SurgeBucketRecord: Identifiable {
    var id: String { path }
    let path: String
    let safety: SubItemCleanSafety
    var bytes24h: Int64
    var bytes3d: Int64
    var bytes7d: Int64
    var totalCurrentBytes: Int64
    var baselineDeltaBytes: Int64
    var recentFiles: [SurgeRecentFile]

    var displayTitle: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return SurgePathClassifier.friendlyBucketMeta(for: path, home: home).0
    }

    var categoryTag: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return SurgePathClassifier.friendlyBucketMeta(for: path, home: home).1
    }

    func growthBytes(for win: SurgeTimeWindow) -> Int64 {
        switch win {
        case .hours24: return bytes24h
        case .days3: return bytes3d
        case .days7: return bytes7d
        case .sinceBaseline: return baselineDeltaBytes
        }
    }
}

enum SurgePathClassifier {
    static func relativeTimeText(epoch: Int64, now: Int64) -> String {
        let diff = max(0, now - epoch)
        if diff < 60 { return L("刚刚", "Just now") }
        if diff < 3600 { return L("\(diff / 60) 分钟前", "\(diff / 60)m ago") }
        if diff < 86_400 { return L("\(diff / 3600) 小时前", "\(diff / 3600)h ago") }
        let days = diff / 86_400
        return L("\(days) 天前", "\(days)d ago")
    }

    static func bucketRoot(for filePath: String, home: String, darwinCache: String?, darwinTemp: String?) -> String {
        if filePath.hasPrefix(home + "/") {
            let rel = String(filePath.dropFirst(home.count + 1))
            let parts = rel.split(separator: "/", maxSplits: 5, omittingEmptySubsequences: true).map(String.init)
            guard let p0 = parts.first else { return home }

            if p0 == "Library", parts.count >= 3 {
                let p1 = parts[1]
                let p2 = parts[2]
                if (p1 == "Application Support" || p1 == "Caches"),
                   ["Google", "Citro Labs", "Microsoft", "JetBrains", "Adobe", "BraveSoftware"].contains(p2),
                   parts.count >= 4 {
                    return "\(home)/Library/\(p1)/\(p2)/\(parts[3])"
                }
                return "\(home)/Library/\(p1)/\(p2)"
            }
            if p0 == ".gemini", parts.count >= 3 {
                if parts[1] == "antigravity", parts.count >= 4 {
                    return "\(home)/.gemini/antigravity/\(parts[2])"
                }
                return "\(home)/.gemini/\(parts[1])"
            }
            if [".codex", ".hermes", ".cache", ".local", ".qwenworkcn", ".claude"].contains(p0), parts.count >= 2 {
                return "\(home)/\(p0)/\(parts[1])"
            }
            if ["Downloads", "Desktop", "Movies"].contains(p0) {
                if parts.count >= 3 { return "\(home)/\(p0)/\(parts[1])" }
                return "\(home)/\(p0)"
            }
            if parts.count >= 3 {
                return "\(home)/\(p0)/\(parts[1])"
            }
            return "\(home)/\(p0)"
        }

        for rootOpt in [darwinCache, darwinTemp, "/private/tmp"] {
            if let r = rootOpt, !r.isEmpty {
                let cleanR = r.hasSuffix("/") ? String(r.dropLast()) : r
                if filePath.hasPrefix(cleanR + "/") {
                    let rel = String(filePath.dropFirst(cleanR.count + 1))
                    if let first = rel.split(separator: "/").first {
                        return "\(cleanR)/\(first)"
                    }
                    return cleanR
                }
            }
        }
        return (filePath as NSString).deletingLastPathComponent
    }

    static func friendlyBucketMeta(for bucketPath: String, home: String) -> (String, String, SubItemCleanSafety) {
        let url = URL(fileURLWithPath: bucketPath)
        let last = url.lastPathComponent
        let low = bucketPath.lowercased()

        if low.contains("com.tencent.weworkmac") {
            return (L("企业微信沙盒数据 · \(last)", "WeCom Sandbox · \(last)"), L("即时通讯数据/缓存", "Messaging Data/Cache"), .archivalOrDeps)
        }
        if low.contains("com.tencent.xinwechat") {
            return (L("微信沙盒数据 · \(last)", "WeChat Sandbox · \(last)"), L("即时通讯数据/缓存", "Messaging Data/Cache"), .archivalOrDeps)
        }
        if low.contains("/.gemini/antigravity/brain") {
            return (L("Antigravity 会话产物 (brain)", "Antigravity Session Artifacts (brain)"), L("AI 截图/录制/临时产物", "AI Artifacts & Recordings"), .archivalOrDeps)
        }
        if low.contains("/.codex/") {
            return (L("Codex 本地数据 · \(last)", "Codex Local Data · \(last)"), L("AI 会话与工作区", "AI Sessions & Workspaces"), last == "tmp" ? .safeCache : .archivalOrDeps)
        }
        if low.contains("/.hermes/") {
            return (L("Hermes 运行空间 · \(last)", "Hermes Workspace · \(last)"), L("自动化与日志", "Automation & Logs"), last == "logs" ? .safeCache : .archivalOrDeps)
        }
        if low.contains("/library/caches/") || low.contains("/private/var/folders/") {
            return (L("系统/应用缓存 · \(last)", "App/System Cache · \(last)"), L("临时与编译缓存", "Temp & Build Cache"), .safeCache)
        }
        if low.contains("/library/logs/") {
            return (L("诊断日志 · \(last)", "Diagnostic Logs · \(last)"), L("应用运行日志", "Application Logs"), .safeCache)
        }

        let (safety, _) = AppDirSlimClassifier.classify(url: url, isDir: true)
        let shortRel = bucketPath.hasPrefix(home + "/")
            ? "~/" + String(bucketPath.dropFirst(home.count + 1))
            : bucketPath
        let tag: String
        switch safety {
        case .safeCache: tag = L("缓存与日志", "Cache & Logs")
        case .rebuildable: tag = L("编译/打包产物", "Build Output")
        case .archivalOrDeps: tag = L("依赖与媒体归档", "Deps & Archives")
        case .coreProtected: tag = L("项目或应用数据", "Project / App Data")
        }
        return (shortRel, tag, safety)
    }
}

final class StorageSurgeViewModel: ObservableObject {
    static let shared = StorageSurgeViewModel()

    @Published var selectedWindow: SurgeTimeWindow = .hours24
    @Published var subTab: SurgeSubTab = .hotDirs
    @Published var buckets: [SurgeBucketRecord] = []
    @Published var recentBigFiles: [SurgeRecentFile] = []
    @Published var expandedBuckets: Set<String> = []
    @Published var isScanning: Bool = false
    @Published var baselineTimestamp: Int64? = nil
    @Published var baselineFreeBytes: Int64? = nil
    @Published var statusNote: String? = nil
    @Published var pendingConfirmTrashPath: (path: String, title: String, bytes: Int64)? = nil

    private static let ufDataless: UInt32 = 0x40000000
    private let scanQueue = DispatchQueue(label: "com.funning0423.memory-guard.surge-scanner", qos: .userInitiated)
    private let stateLock = NSLock()
    private var isWorkerBusy: Bool = false

    private var snapshotFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/macos-cleaner-skill/disk_snapshots.json")
    }

    var displayedBuckets: [SurgeBucketRecord] {
        let win = selectedWindow
        let minThreshold: Int64 = (win == .sinceBaseline) ? 10_485_760 : 15_728_640
        return buckets
            .filter { $0.growthBytes(for: win) >= minThreshold }
            .sorted { $0.growthBytes(for: win) > $1.growthBytes(for: win) }
    }

    var displayedBigFiles: [SurgeRecentFile] {
        let now = Int64(Date().timeIntervalSince1970)
        let cutoff = now - selectedWindow.seconds
        return recentBigFiles
            .filter { $0.eventEpoch >= cutoff }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    var totalWindowGrowthBytes: Int64 {
        displayedBuckets.reduce(0) { $0 + max(0, $1.growthBytes(for: selectedWindow)) }
    }

    func toggleExpandBucket(_ path: String) {
        if expandedBuckets.contains(path) {
            expandedBuckets.remove(path)
        } else {
            expandedBuckets.insert(path)
        }
    }

    func runSurgeScan(resetBaselineToCurrent: Bool = false, silentOnlySaveBaseline: Bool = false) {
        stateLock.lock()
        if isWorkerBusy {
            stateLock.unlock()
            return
        }
        isWorkerBusy = true
        stateLock.unlock()

        if !silentOnlySaveBaseline {
            isScanning = true
            statusNote = nil
        }

        let snapURL = snapshotFileURL
        let myUid = getuid()
        scanQueue.async { [weak self] in
            defer {
                self?.stateLock.lock()
                self?.isWorkerBusy = false
                self?.stateLock.unlock()
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            var cBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
            let darwinCache = confstr(_CS_DARWIN_USER_CACHE_DIR, &cBuf, cBuf.count) > 0 ? String(cString: cBuf) : nil
            var tBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
            let darwinTemp = confstr(_CS_DARWIN_USER_TEMP_DIR, &tBuf, tBuf.count) > 0 ? String(cString: tBuf) : nil

            let now = Int64(Date().timeIntervalSince1970)
            let cut24h = now - 86_400
            let cut3d = now - 259_200
            let cut7d = now - 604_800

            struct RawAgg {
                var b24: Int64 = 0
                var b3d: Int64 = 0
                var b7d: Int64 = 0
                var total: Int64 = 0
                var topFiles: [SurgeRecentFile] = []
            }
            struct DevIno: Hashable {
                let dev: dev_t
                let ino: ino_t
            }

            var aggMap: [String: RawAgg] = [:]
            var bigFiles: [SurgeRecentFile] = []
            var seenInodes = Set<DevIno>()
            seenInodes.reserveCapacity(8192)

            // Never scan world-writable /private/tmp; stick strictly to user-owned home & per-user Darwin cache/temp!
            var roots: [String] = [home]
            if let dc = darwinCache { roots.append(dc.hasSuffix("/") ? String(dc.dropLast()) : dc) }
            if let dt = darwinTemp { roots.append(dt.hasSuffix("/") ? String(dt.dropLast()) : dt) }

            var stack: [(String, Int)] = roots.map { ($0, 0) }
            while let (cur, depth) = stack.popLast() {
                if depth > 18 { continue }
                guard let dir = opendir(cur) else { continue }
                defer { closedir(dir) }

                while let ent = readdir(dir) {
                    let name = withUnsafePointer(to: ent.pointee.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(cString: $0) }
                    }
                    if name == "." || name == ".." || name == ".git" || name == ".pnpm-store" { continue }
                    if depth == 0 && name == ".Trash" { continue }
                    let child = cur + "/" + name
                    if child == "\(home)/Library/CloudStorage" || child == "\(home)/Library/Mobile Documents" { continue }

                    var st = stat()
                    if lstat(child, &st) != 0 { continue }
                    if st.st_uid != myUid { continue }
                    if (st.st_flags & Self.ufDataless) != 0 { continue }
                    let ftype = st.st_mode & S_IFMT
                    if ftype == S_IFLNK { continue }

                    if ftype == S_IFDIR {
                        if name == "node_modules" && depth >= 4 { continue }
                        stack.append((child, depth + 1))
                    } else if ftype == S_IFREG {
                        if st.st_nlink > 1 && !seenInodes.insert(DevIno(dev: st.st_dev, ino: st.st_ino)).inserted { continue }
                        let phys = Int64(st.st_blocks) * 512
                        if phys <= 0 { continue }

                        let evTS = max(Int64(st.st_mtimespec.tv_sec), Int64(st.st_birthtimespec.tv_sec))
                        let bKey = SurgePathClassifier.bucketRoot(for: child, home: home, darwinCache: darwinCache, darwinTemp: darwinTemp)
                        var entry = aggMap[bKey] ?? RawAgg()
                        entry.total += phys

                        if evTS >= cut7d {
                            entry.b7d += phys
                            if evTS >= cut3d { entry.b3d += phys }
                            if evTS >= cut24h { entry.b24 += phys }

                            if phys >= 2_097_152 {
                                let u = URL(fileURLWithPath: child)
                                let (safety, _) = AppDirSlimClassifier.classify(url: u, isDir: false)
                                let rf = SurgeRecentFile(path: child, name: name, sizeBytes: phys, eventEpoch: evTS, safety: safety)
                                if entry.topFiles.count < 10 {
                                    entry.topFiles.append(rf)
                                    entry.topFiles.sort { $0.sizeBytes > $1.sizeBytes }
                                } else if let last = entry.topFiles.last, phys > last.sizeBytes {
                                    entry.topFiles[entry.topFiles.count - 1] = rf
                                    entry.topFiles.sort { $0.sizeBytes > $1.sizeBytes }
                                }

                                if phys >= 20_971_520 {
                                    if bigFiles.count < 80 {
                                        bigFiles.append(rf)
                                        bigFiles.sort { $0.sizeBytes > $1.sizeBytes }
                                    } else if let lastB = bigFiles.last, phys > lastB.sizeBytes {
                                        bigFiles[bigFiles.count - 1] = rf
                                        bigFiles.sort { $0.sizeBytes > $1.sizeBytes }
                                    }
                                }
                            }
                        }
                        aggMap[bKey] = entry
                    }
                }
            }

            let curFree = DiskOverview.current().availableBytes
            var savedBaseTS: Int64? = nil
            var savedBaseFree: Int64? = nil
            var savedBuckets: [String: Int64] = [:]

            if !resetBaselineToCurrent && !silentOnlySaveBaseline,
               let raw = try? Data(contentsOf: snapURL),
               let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
               let bDict = obj["anchor_buckets"] as? [String: NSNumber] {
                savedBaseTS = (obj["anchor_ts"] as? NSNumber)?.int64Value
                savedBaseFree = (obj["anchor_free_bytes"] as? NSNumber)?.int64Value
                for (k, v) in bDict { savedBuckets[k] = v.int64Value }
            }

            if savedBuckets.isEmpty || resetBaselineToCurrent || silentOnlySaveBaseline {
                var toSave: [String: Int64] = [:]
                for (k, v) in aggMap where v.total >= 5_242_880 { toSave[k] = v.total }
                let payload: [String: Any] = [
                    "anchor_ts": now,
                    "anchor_free_bytes": curFree,
                    "anchor_buckets": toSave
                ]
                try? FileManager.default.createDirectory(at: snapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let out = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
                    try? out.write(to: snapURL, options: .atomic)
                }
                savedBaseTS = now
                savedBaseFree = curFree
                savedBuckets = toSave
            }

            if silentOnlySaveBaseline { return }

            var finalRecords: [SurgeBucketRecord] = []
            for (bPath, agg) in aggMap {
                let prev = savedBuckets[bPath] ?? 0
                let delta = max(0, agg.total - prev)
                if agg.b7d < 5_242_880 && delta < 5_242_880 { continue }
                let (_, _, safety) = SurgePathClassifier.friendlyBucketMeta(for: bPath, home: home)
                finalRecords.append(SurgeBucketRecord(
                    path: bPath, safety: safety,
                    bytes24h: agg.b24, bytes3d: agg.b3d, bytes7d: agg.b7d,
                    totalCurrentBytes: agg.total, baselineDeltaBytes: delta,
                    recentFiles: agg.topFiles
                ))
            }

            DispatchQueue.main.async {
                self?.buckets = finalRecords
                self?.recentBigFiles = bigFiles
                self?.baselineTimestamp = savedBaseTS
                self?.baselineFreeBytes = savedBaseFree
                self?.isScanning = false
                if resetBaselineToCurrent {
                    self?.statusNote = L("已将当前全盘目录体积记录为新对比基线，后续空间异常上涨将在此精准捕获",
                                         "Recorded current disk snapshot as new baseline for future delta tracking")
                }
            }
        }
    }

    func canSafelyTrashPath(_ path: String) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let protectedExact: Set<String> = [
            home, "\(home)/Documents", "\(home)/Downloads", "\(home)/Desktop",
            "\(home)/Movies", "\(home)/Pictures", "\(home)/Music", "\(home)/Library",
            "\(home)/orca", "\(home)/Documents/orca-ui", "/private/tmp"
        ]
        if protectedExact.contains(path) { return false }
        let blockedPrefixes = [
            "/System", "/Applications", "/Library", "/usr", "/bin", "/sbin", "/etc", "/private/tmp",
            "\(home)/.ssh", "\(home)/.gnupg", "\(home)/.config",
            "\(home)/Library/Keychains", "\(home)/Library/Mail", "\(home)/Library/Messages",
            "\(home)/orca/", "\(home)/Documents/orca-ui"
        ]
        for pre in blockedPrefixes where path == pre || path.hasPrefix(pre) { return false }
        if path.hasSuffix("/.git") || path.contains("/.git/") { return false }
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        if (st.st_mode & S_IFMT) == S_IFLNK { return false }
        return st.st_uid == getuid()
    }

    func requestTrash(path: String, title: String, bytes: Int64, immediateIfSafeCache: Bool) {
        guard canSafelyTrashPath(path) else { return }
        if immediateIfSafeCache {
            executeTrash(path: path, title: title, bytes: bytes)
        } else {
            pendingConfirmTrashPath = (path, title, bytes)
        }
    }

    func executeTrash(path: String, title: String, bytes: Int64) {
        guard canSafelyTrashPath(path) else { return }
        pendingConfirmTrashPath = nil
        let u = URL(fileURLWithPath: path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = (try? FileManager.default.trashItem(at: u, resultingItemURL: nil)) != nil
            if ok {
                DispatchQueue.main.async {
                    self?.statusNote = L("已将「\(title)」移至废纸篓（\(ByteFmt.string(bytes))，可在废纸篓随时放回）",
                                         "Moved \"\(title)\" to Trash (\(ByteFmt.string(bytes)) — restorable anytime)")
                    self?.runSurgeScan(resetBaselineToCurrent: false)
                }
            }
        }
    }
}

struct StorageSurgeView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject private var vm = StorageSurgeViewModel.shared
    @ObservedObject private var monitor = SystemMonitorEngine.shared
    @ObservedObject var historyVM: HistoryViewModel

    private var surgingRamApps: [RunningAppMemoryItem] {
        let sorted = monitor.topApps.sorted { a, b in
            let da = monitor.ramDeltaBytes(for: a)
            let db = monitor.ramDeltaBytes(for: b)
            if (da >= 157_286_400 || db >= 157_286_400) && da != db { return da > db }
            return a.footprintBytes > b.footprintBytes
        }
        return Array(sorted.prefix(4))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if vm.isScanning {
                CleanRadarScanStageView()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let note = vm.statusNote {
                            Text("✓ \(note)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.10)))
                        }

                        ramSpikeStrip

                        diskSurgeContentSection
                    }
                    .padding(20)
                }
            }
        }
        .onAppear {
            monitor.startMonitoring()
            if vm.buckets.isEmpty && !vm.isScanning {
                vm.runSurgeScan()
            }
        }
        .onDisappear {
            monitor.stopMonitoring()
        }
        .alert(isPresented: Binding(
            get: { vm.pendingConfirmTrashPath != nil },
            set: { if !$0 { vm.pendingConfirmTrashPath = nil } }
        )) {
            let item = vm.pendingConfirmTrashPath ?? ("", "", 0)
            return Alert(
                title: Text(L("将「\(item.title)」移至废纸篓？", "Move \"\(item.title)\" to Trash?")),
                message: Text(L("路径：\(item.path)\n预计释放 \(ByteFmt.string(item.bytes))（移入废纸篓后仍可随时还原）。",
                                "Path: \(item.path)\nEstimated \(ByteFmt.string(item.bytes)) freed (restorable from Trash).")),
                primaryButton: .destructive(Text(L("移至废纸篓", "Move to Trash"))) {
                    vm.executeTrash(path: item.path, title: item.title, bytes: item.bytes)
                    historyVM.reload()
                },
                secondaryButton: .cancel(Text(L("取消", "Cancel")))
            )
        }
    }

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                surgeHeaderTitleBlock
                Spacer(minLength: 8)
                surgeHeaderControlsBlock
            }
            VStack(alignment: .leading, spacing: 9) {
                surgeHeaderTitleBlock
                HStack {
                    Spacer(minLength: 0)
                    surgeHeaderControlsBlock
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(.bar)
    }

    private var surgeHeaderTitleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(L("空间与内存暴增追踪", "Storage & Memory Surge Tracker"))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if !vm.isScanning && vm.totalWindowGrowthBytes > 0 {
                    Text(L("\(vm.selectedWindow.title)暴增 \(ByteFmt.string(vm.totalWindowGrowthBytes))",
                           "+\(ByteFmt.string(vm.totalWindowGrowthBytes)) (\(vm.selectedWindow.title))"))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.13)))
                        .fixedSize()
                }
            }
            Text(baselineSubtitleText)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var surgeHeaderControlsBlock: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(SurgeTimeWindow.allCases) { win in
                    let active = (vm.selectedWindow == win)
                    Button(action: { vm.selectedWindow = win }) {
                        Text(win.title)
                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? .primary : .secondary)
                            .padding(.horizontal, 9)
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

            Button(L("设为新基线", "New Baseline")) {
                vm.runSurgeScan(resetBaselineToCurrent: true)
                monitor.resetRamBaseline()
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(vm.isScanning)
            .help(L("清理完垃圾后点此记录新基线，下次空间再被吃满时可一键对比出净增长元凶",
                    "Record a fresh baseline snapshot after cleaning to track future net growth"))

            Button(L("重新扫描", "Rescan")) { vm.runSurgeScan() }
                .controlSize(.small)
                .fixedSize()
                .disabled(vm.isScanning)
        }
    }

    private var baselineSubtitleText: String {
        let now = Int64(Date().timeIntervalSince1970)
        if let bts = vm.baselineTimestamp {
            let rel = SurgePathClassifier.relativeTimeText(epoch: bts, now: now)
            return L("穿透扫描常规清理盲区（新生成视频、编译产物、AI 会话与工作区）· 上次基线记录于 \(rel)",
                     "Scans non-cache blind spots (renders, builds, AI workspaces) · Baseline recorded \(rel)")
        }
        return L("穿透扫描常规清理盲区（新生成视频、编译产物、AI 会话与工作区），精准揪出突然吃满空间的元凶",
                 "Pinpoints sudden disk growth across builds, media renders, and AI workspaces")
    }

    private var ramSpikeStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L("运行内存（RAM）实时高占与异动进程", "Live RAM Footprint & Growth Spikes"), systemImage: "memorychip")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("当前压力 \(monitor.memory.pressurePercent)% · Swap \(ByteFmt.compact(monitor.memory.swapUsedBytes))",
                       "Pressure \(monitor.memory.pressurePercent)% · Swap \(ByteFmt.compact(monitor.memory.swapUsedBytes))"))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(monitor.memory.pressurePercent >= 68 ? Color.orange : .secondary)
                Button(monitor.isReclaimingMemory ? L("释放中…", "Reclaiming…") : L("一键释放空闲内存", "Reclaim Cache")) {
                    monitor.reclaimInactiveMemory()
                }
                .controlSize(.mini)
                .disabled(monitor.isReclaimingMemory)
            }

            HStack(spacing: 8) {
                ForEach(surgingRamApps) { app in
                    let delta = monitor.ramDeltaBytes(for: app)
                    HStack(spacing: 8) {
                        Image(nsImage: app.icon).resizable().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(app.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Text(ByteFmt.compact(app.footprintBytes))
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(app.footprintBytes >= 1_610_612_736 ? Color.orange : .secondary)
                                if delta >= 52_428_800 {
                                    Text("↑+\(ByteFmt.compact(delta))")
                                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Color.red)
                                }
                            }
                        }
                        Spacer(minLength: 2)
                        Button(action: { AIProcessAdvisor.shared.inspectApp(app) }) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .help(L("问问 AI：为什么占用这么高、能不能关", "Ask AI: Role & quit impact"))
                        .accessibilityLabel(L("问 AI", "Ask AI"))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
                }
            }
        }
    }

    private var diskSurgeContentSection: some View {
        let now = Int64(Date().timeIntervalSince1970)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(SurgeSubTab.allCases) { tab in
                    let active = (vm.subTab == tab)
                    Button(action: { vm.subTab = tab }) {
                        Text(tab.title)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.accentColor : .secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text(L("点击任意暴增目录可展开查看近期新增的具体文件", "Click any folder to inspect newly added files"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            if vm.subTab == .hotDirs {
                let list = vm.displayedBuckets
                if list.isEmpty {
                    emptySurgeNotice
                } else {
                    VStack(spacing: 8) {
                        ForEach(list.prefix(40)) { bucket in
                            bucketCard(bucket, now: now)
                        }
                    }
                }
            } else {
                let files = vm.displayedBigFiles
                if files.isEmpty {
                    emptySurgeNotice
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(files.enumerated()), id: \.element.id) { idx, rf in
                            if idx > 0 { Divider().padding(.leading, 36) }
                            recentFileRow(rf, now: now, indented: false)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                }
            }
        }
    }

    private var emptySurgeNotice: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 32))
                .foregroundStyle(Color.green)
            Text(vm.selectedWindow == .sinceBaseline
                 ? L("自上次基线快照以来，尚无新增超过 10 MB 的异常膨胀目录", "No directories have grown by ≥ 10 MB since last baseline")
                 : L("在所选时间范围内未发现明显暴增的大目录或大文件", "No significant folder or file surges in this time window"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func bucketCard(_ bucket: SurgeBucketRecord, now: Int64) -> some View {
        let isExp = vm.expandedBuckets.contains(bucket.path)
        let growth = bucket.growthBytes(for: vm.selectedWindow)
        let cutoff = now - vm.selectedWindow.seconds
        let matchingFiles = bucket.recentFiles.filter { $0.eventEpoch >= cutoff }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExp ? 90 : 0))
                    .frame(width: 12)

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(bucket.safety.badgeColor.opacity(0.13))
                        .frame(width: 30, height: 30)
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(bucket.safety.badgeColor)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(bucket.displayTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(bucket.categoryTag)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(bucket.safety.badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(bucket.safety.badgeColor.opacity(0.13)))
                    }
                    Text(L("\(bucket.path) · 当前目录总计 \(ByteFmt.compact(bucket.totalCurrentBytes))",
                           "\(bucket.path) · Current Total \(ByteFmt.compact(bucket.totalCurrentBytes))"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 1.5) {
                    Text("+\(ByteFmt.string(growth))")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(growth >= 524_288_000 ? Color.orange : .primary)
                    Text(L("\(vm.selectedWindow.title)新增", "Added (\(vm.selectedWindow.title))"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .fixedSize()

                if vm.canSafelyTrashPath(bucket.path) && bucket.safety.autoSlimEligible {
                    Button(L("清理", "Trash")) {
                        vm.requestTrash(path: bucket.path, title: bucket.displayTitle, bytes: bucket.totalCurrentBytes, immediateIfSafeCache: false)
                    }
                    .controlSize(.mini)
                }

                Button(action: { NSWorkspace.shared.selectFile(bucket.path, inFileViewerRootedAtPath: "") }) {
                    Image(systemName: "folder").font(.system(size: 11.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L("在访达中定位该目录", "Reveal folder in Finder"))
                .accessibilityLabel(L("在访达中定位该目录", "Reveal folder in Finder"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    vm.toggleExpandBucket(bucket.path)
                }
            }

            if isExp {
                Divider().padding(.leading, 14)
                if matchingFiles.isEmpty {
                    Text(L("该目录增长主要由大量碎小文件（如依赖包、编译缓存块或数据库增量）累积产生，可点击右侧文件夹图标或在「应用卸载」中逐级细分",
                           "Growth is driven by many small files (dependencies, cache blocks, or DB WALs) — click the folder icon or drill down in Uninstaller"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 9)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(matchingFiles.enumerated()), id: \.element.id) { idx, rf in
                            if idx > 0 { Divider().padding(.leading, 42) }
                            recentFileRow(rf, now: now, indented: true)
                        }
                    }
                    .background(Color.primary.opacity(0.018))
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func recentFileRow(_ rf: SurgeRecentFile, now: Int64, indented: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.badge.clock")
                .font(.system(size: 12.5))
                .foregroundStyle(rf.safety.badgeColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rf.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(SurgePathClassifier.relativeTimeText(epoch: rf.eventEpoch, now: now))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.11)))
                    Text(rf.tagLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(rf.safety.badgeColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(rf.safety.badgeColor.opacity(0.12)))
                }
                Text(rf.path)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            Text(ByteFmt.string(rf.sizeBytes))
                .font(.system(size: 12, weight: rf.sizeBytes >= 209_715_200 ? .semibold : .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(rf.sizeBytes >= 524_288_000 ? Color.orange : .secondary)
                .fixedSize()

            if vm.canSafelyTrashPath(rf.path) && rf.safety != .coreProtected {
                Button(L("移至废纸篓", "Move to Trash")) {
                    vm.requestTrash(path: rf.path, title: rf.name, bytes: rf.sizeBytes, immediateIfSafeCache: false)
                }
                .controlSize(.mini)
                .fixedSize()
            }

            Button(action: { NSWorkspace.shared.selectFile(rf.path, inFileViewerRootedAtPath: "") }) {
                Image(systemName: "folder").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L("在访达中定位该文件", "Reveal file in Finder"))
            .accessibilityLabel(L("在访达中定位该文件", "Reveal file in Finder"))
        }
        .padding(.leading, indented ? 40 : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 9)
    }
}
