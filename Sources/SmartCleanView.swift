import AppKit
import SwiftUI

struct ScannedJunkItem: Identifiable {
    let id: String
    let category: String
    let tier: String
    let title: String
    let sizeBytes: Int64
    let targetPath: String?
    let note: String
    let running: Bool
    let strictGuard: Bool
    let quickEligible: Bool
}

final class SmartCleanViewModel: ObservableObject {
    @Published var items: [ScannedJunkItem] = []
    @Published var selectedIds: Set<String> = []
    @Published var expandedCategories: Set<String> = []
    @Published var permissionSkippedCount: Int = 0
    @Published var isScanning: Bool = false
    @Published var isCleaning: Bool = false
    @Published var deepScanMode: Bool = true
    @Published var bannerNote: String? = nil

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

    func runScan() {
        guard !isScanning && !isCleaning else { return }
        isScanning = true
        bannerNote = nil
        let sp = scriptPath
        let isDeep = deepScanMode
        let cats = isDeep
            ? "caches,logs,browsers,im,dev,ai,system,orphans"
            : "caches,logs,browsers,im,dev,system"
        let minMB = isDeep ? "3" : "8"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outData = Self.execPython(args: [sp, "scan", "--categories", cats, "--min-mb", minMB, "--json"])
            var parsed: [ScannedJunkItem] = []
            var autoSel: Set<String> = []
            var permSkipped = 0
            if let data = outData,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let arr = obj["items"] as? [[String: Any]] {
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
                        title: AuditStore.cleanItemTitle(rawTitle),
                        sizeBytes: sb, targetPath: tp, note: note,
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
                self?.items = parsed
                self?.selectedIds = autoSel
                self?.expandedCategories = []
                self?.permissionSkippedCount = permSkipped
                self?.isScanning = false
            }
        }
    }

    func cleanSelected(onDone: @escaping () -> Void) {
        let ids = Array(selectedIds)
        guard !ids.isEmpty && !isCleaning else { return }
        isCleaning = true
        let sp = scriptPath
        let idArg = ids.joined(separator: ",")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outData = Self.execPython(args: [sp, "clean", "--ids", idArg, "--mode", "delete", "--include-running", "--confirm", "--json"])
            var delta: Int64 = 0
            if let data = outData,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                delta = (obj["delta_available_bytes"] as? NSNumber)?.int64Value ?? 0
            }
            DispatchQueue.main.async {
                self?.isCleaning = false
                self?.bannerNote = delta > 0 ? "清理完成，实际净释放 \(ByteFmt.string(delta))" : "选中项目清理完成"
                onDone()
                self?.runScan()
            }
        }
    }

    private static func execPython(args: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = args
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        proc.environment = env
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        try? proc.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return data
    }
}

struct SmartCleanView: View {
    @StateObject private var vm = SmartCleanViewModel()
    @ObservedObject var historyVM: HistoryViewModel

    private let categoryMeta: [(String, String, String)] = [
        ("im", "即时通讯与办公缓存（微信 / 企业微信 / 飞书）", "message.fill"),
        ("browsers", "浏览器与桌面应用内核缓存（含多 Profile 离线与更新包）", "globe"),
        ("dev", "开发者工具链、隔离包缓存与闲置依赖", "hammer.fill"),
        ("orphans", "已卸载软件残留孤儿目录（需手动确认）", "puzzlepiece.extension.fill"),
        ("ai", "AI 模型权重与历史快照备份（需手动确认）", "cpu.fill"),
        ("system", "废纸篓与下载目录安装包镜像", "trash.fill"),
        ("caches", "系统与沙盒通用缓存", "internaldrive"),
        ("logs", "应用运行诊断日志与崩溃转储", "doc.text.fill")
    ]

    private var sortedCategoryGroups: [(String, String, String, [ScannedJunkItem], Int64)] {
        var result: [(String, String, String, [ScannedJunkItem], Int64)] = []
        for (catKey, catTitle, icon) in categoryMeta {
            let group = vm.items.filter { $0.category == catKey }
            if !group.isEmpty {
                let sum = group.reduce(0) { $0 + $1.sizeBytes }
                result.append((catKey, catTitle, icon, group, sum))
            }
        }
        result.sort { $0.4 > $1.4 }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            Divider()
            if vm.isScanning {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    Text("正在全盘深挖多层应用缓存、WebKit/IM 缓存、隔离包与卸载残留…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.green)
                    Text("你的 Mac 目前非常干净")
                        .font(.system(size: 15, weight: .semibold))
                    Text("未发现达到阈值的可清理缓存或残留项")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let note = vm.bannerNote {
                            Text("✓ \(note)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                        }
                        if vm.permissionSkippedCount > 0 {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.orange)
                                Text("有 \(vm.permissionSkippedCount) 个受系统保护沙盒目录（如微信/企业微信容器深层缓存）未授权读取")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("开启完全磁盘访问…") {
                                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(u)
                                    }
                                }
                                .controlSize(.mini)
                                .fixedSize()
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
        .onAppear { if vm.items.isEmpty { vm.runScan() } }
    }

    private var topActionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("智能深度清理")
                        .font(.system(size: 15, weight: .semibold))
                    if !vm.items.isEmpty {
                        Text("共发现 \(ByteFmt.string(vm.discoveredTotalBytes))")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    }
                }
                Text(summarySubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            HStack(spacing: 2) {
                modePill(title: "标准安全", isDeep: false)
                modePill(title: "全盘深挖", isDeep: true)
            }
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .fixedSize()
            .disabled(vm.isScanning || vm.isCleaning)

            let allKeys = sortedCategoryGroups.map { $0.0 }
            let allExpanded = !allKeys.isEmpty && vm.expandedCategories.count == allKeys.count
            Button(allExpanded ? "全部收起" : "全部展开") {
                withAnimation(.easeInOut(duration: 0.16)) {
                    vm.toggleExpandAll(allCategoryKeys: allKeys)
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(vm.items.isEmpty || vm.isScanning || vm.isCleaning)

            Button("仅选安全项") { vm.selectOnlySafeItems() }
                .controlSize(.small)
                .fixedSize()
                .disabled(vm.items.isEmpty || vm.isScanning || vm.isCleaning)

            Button("重新扫描") { vm.runScan() }
                .controlSize(.small)
                .fixedSize()
                .disabled(vm.isScanning || vm.isCleaning)

            Button(action: {
                vm.cleanSelected { historyVM.reload() }
            }) {
                HStack(spacing: 5) {
                    if vm.isCleaning { ProgressView().controlSize(.small) }
                    Text(vm.isCleaning ? "清理中…" : "清理 (\(ByteFmt.compact(vm.selectedTotalBytes)))")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize()
            .disabled(vm.selectedIds.isEmpty || vm.isScanning || vm.isCleaning)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(.bar)
    }

    private var summarySubtitle: String {
        let selStr = "已选 \(vm.selectedIds.count) 项（预计释放 \(ByteFmt.string(vm.selectedTotalBytes))）"
        if vm.unselectedReviewBytes > 10_485_760 {
            return "\(selStr) · 待确认 \(ByteFmt.string(vm.unselectedReviewBytes))"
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
        let sample = seen.joined(separator: "、")
        let selPart = selectedCount > 0 ? "已选 \(selectedCount) 项 (\(ByteFmt.compact(selectedBytes)))" : "默认未勾选（点击展开核对）"
        return sample.isEmpty ? selPart : "\(selPart) · 含 \(sample)"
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
                Toggle("", isOn: Binding(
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
                            Text("\(group.count) 项")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                            if hasReviewItems {
                                Text("含需确认项")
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

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 1.5) {
                        Text(ByteFmt.string(sum))
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(sum >= 1_073_741_824 ? Color.orange : .primary)
                        Text(isExpanded ? "点击收起" : "点击展开明细")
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
                            Toggle("", isOn: Binding(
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
                                        Text("运行保护中")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.orange.opacity(0.12)))
                                    } else if needsReview {
                                        Text("需确认")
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
                                        .lineLimit(1)
                                }
                                if let tp = it.targetPath {
                                    Text(tp)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }

                            Spacer(minLength: 8)

                            Text(it.id == "dev_pnpm" ? "按引用裁剪" : ByteFmt.string(it.sizeBytes))
                                .font(.system(size: 12, weight: it.sizeBytes >= 209_715_200 ? .semibold : .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(it.sizeBytes >= 524_288_000 ? Color.orange : .secondary)

                            if let tp = it.targetPath {
                                Button(action: { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: tp) }) {
                                    Image(systemName: "folder").font(.system(size: 11.5))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("在访达中定位预览")
                            }
                        }
                        .padding(.leading, 40)
                        .padding(.trailing, 14)
                        .padding(.vertical, 8)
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
