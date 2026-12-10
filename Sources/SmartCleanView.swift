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
    @Published var isScanning: Bool = false
    @Published var isCleaning: Bool = false
    @Published var deepScanMode: Bool = false
    @Published var bannerNote: String? = nil

    private var scriptPath: String {
        CleanerScriptLocator.scriptPath
    }

    var selectedTotalBytes: Int64 {
        items.filter { selectedIds.contains($0.id) }.reduce(0) { $0 + $1.sizeBytes }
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
        let minMB = isDeep ? "2" : "10"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outData = Self.execPython(args: [sp, "scan", "--categories", cats, "--min-mb", minMB, "--json"])
            var parsed: [ScannedJunkItem] = []
            var autoSel: Set<String> = []
            if let data = outData,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let arr = obj["items"] as? [[String: Any]] {
                for it in arr {
                    let tier = (it["tier"] as? String) ?? "L2"
                    let act = (it["action_type"] as? String) ?? ""
                    if act == "advisory" || (!isDeep && tier == "L3") { continue }
                    let id = (it["id"] as? String) ?? UUID().uuidString
                    let cat = (it["category"] as? String) ?? "caches"
                    let rawTitle = (it["title"] as? String) ?? id
                    let sb = (it["size_bytes"] as? NSNumber)?.int64Value ?? 0
                    let tp = it["target_path"] as? String
                    let note = (it["note"] as? String) ?? ""
                    let run = (it["running"] as? Bool) ?? false
                    let strict = (it["strict_running_guard"] as? Bool) ?? false
                    let qe = (it["quick_eligible"] as? Bool) ?? true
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
            DispatchQueue.main.async {
                self?.items = parsed
                self?.selectedIds = autoSel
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
                self?.bannerNote = delta > 0 ? "清理完成，实际净释放 \(ByteFmt.string(delta))" : "选中缓存清理完成"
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

    private let categoryOrder: [(String, String, String)] = [
        ("im", "即时通讯与办公缓存（微信 / 企业微信 / 飞书）", "message.fill"),
        ("browsers", "浏览器与桌面应用内核缓存", "globe"),
        ("caches", "系统与用户应用缓存", "internaldrive"),
        ("dev", "开发者工具链与闲置项目依赖", "hammer.fill"),
        ("ai", "AI 模型与推理工具缓存（需手动勾选）", "cpu.fill"),
        ("orphans", "已卸载应用残留孤儿目录（深度扫描 · 需手动核对）", "puzzlepiece.extension.fill"),
        ("logs", "应用日志与崩溃诊断报告", "doc.text.fill"),
        ("system", "废纸篓与超期安装包", "trash.fill")
    ]

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            Divider()
            if vm.isScanning {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    Text("正在按 APFS 物理块深度扫描可清理垃圾与闲置依赖…")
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
                    Text("未发现大于 10 MB 的可清理缓存或垃圾项")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let note = vm.bannerNote {
                            Text("✓ \(note)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                        }
                        ForEach(categoryOrder, id: \.0) { (catKey, catTitle, icon) in
                            let group = vm.items.filter { $0.category == catKey }
                            if !group.isEmpty {
                                categorySection(title: catTitle, icon: icon, group: group)
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .onAppear { if vm.items.isEmpty { vm.runScan() } }
    }

    private var topActionBar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("智能深度清理")
                    .font(.system(size: 15, weight: .semibold))
                Text("已勾选 \(vm.selectedIds.count) 项 · 预计可释放 \(ByteFmt.string(vm.selectedTotalBytes))（严格保护聊天记录、登录态与云端占位符）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: Binding(
                get: { vm.deepScanMode },
                set: { val in
                    vm.deepScanMode = val
                    vm.runScan()
                }
            )) {
                Text("标准扫描").tag(false)
                Text("深度扫描").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 148)
            .disabled(vm.isScanning || vm.isCleaning)

            Button("重新扫描") { vm.runScan() }
                .disabled(vm.isScanning || vm.isCleaning)
            Button(action: {
                vm.cleanSelected { historyVM.reload() }
            }) {
                HStack(spacing: 5) {
                    if vm.isCleaning { ProgressView().controlSize(.small) }
                    Text(vm.isCleaning ? "正在清理…" : "清理选中项")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.selectedIds.isEmpty || vm.isScanning || vm.isCleaning)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(.bar)
    }

    private func categorySection(title: String, icon: String, group: [ScannedJunkItem]) -> some View {
        let sum = group.reduce(0) { $0 + $1.sizeBytes }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Color.accentColor)
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(ByteFmt.string(sum)).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(group.enumerated()), id: \.element.id) { idx, it in
                    let locked = it.running && it.strictGuard
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { vm.selectedIds.contains(it.id) },
                            set: { on in
                                if on { vm.selectedIds.insert(it.id) } else { vm.selectedIds.remove(it.id) }
                            }
                        ))
                        .labelsHidden()
                        .disabled(locked)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(it.title).font(.system(size: 12.5, weight: .medium))
                                if locked {
                                    Text("运行保护中").font(.system(size: 10, weight: .medium)).foregroundStyle(.orange)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Capsule().fill(Color.orange.opacity(0.12)))
                                }
                            }
                            Text(it.targetPath ?? it.note)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Text(it.id == "dev_pnpm" ? "按引用裁剪" : ByteFmt.string(it.sizeBytes))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                        if let tp = it.targetPath {
                            Button(action: { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: tp) }) {
                                Image(systemName: "folder").font(.system(size: 11.5))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("在访达中显示")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    if idx < group.count - 1 { Divider().padding(.leading, 38) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}
