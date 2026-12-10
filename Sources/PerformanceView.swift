import AppKit
import SwiftUI

struct LaunchAgentEntry: Identifiable {
    let id: String
    let label: String
    let plistURL: URL
    let programSummary: String
    let isLoaded: Bool
    let isSelfGuard: Bool
}

final class PerformanceViewModel: ObservableObject {
    @Published var agents: [LaunchAgentEntry] = []
    @Published var toastMessage: String? = nil
    @Published var runningTaskKey: String? = nil

    func loadLaunchAgents() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }

            let loadedOut = Self.runCmd("/bin/launchctl", ["list"])
            var loadedSet: Set<String> = []
            for line in loadedOut.split(whereSeparator: \.isNewline) {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if let last = cols.last { loadedSet.insert(String(last)) }
            }

            var list: [LaunchAgentEntry] = []
            for url in files where url.pathExtension == "plist" {
                guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
                let label = (dict["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
                var prog = (dict["Program"] as? String) ?? ""
                if prog.isEmpty, let args = dict["ProgramArguments"] as? [String], let first = args.first {
                    prog = args.count > 1 ? "\(first) \(args[1])" : first
                }
                list.append(LaunchAgentEntry(
                    id: url.path, label: label, plistURL: url,
                    programSummary: prog, isLoaded: loadedSet.contains(label),
                    isSelfGuard: label.hasSuffix(".disk-guard") || label.hasSuffix(".macos-disk-guard") || label == "com.funning0423.memory-guard.login"
                ))
            }
            list.sort { ($0.isLoaded ? 0 : 1, $0.label) < ($1.isLoaded ? 0 : 1, $1.label) }
            DispatchQueue.main.async { self?.agents = list }
        }
    }

    func toggleAgent(_ item: LaunchAgentEntry) {
        let uid = getuid()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if item.isLoaded {
                _ = Self.runCmd("/bin/launchctl", ["bootout", "gui/\(uid)", item.plistURL.path])
            } else {
                _ = Self.runCmd("/bin/launchctl", ["bootstrap", "gui/\(uid)", item.plistURL.path])
            }
            DispatchQueue.main.async {
                self?.toastMessage = item.isLoaded ? "已停用后台项：\(item.label)" : "已启用后台项：\(item.label)"
                self?.loadLaunchAgents()
            }
        }
    }

    func runMaintenance(key: String, title: String, bin: String, args: [String]) {
        guard runningTaskKey == nil else { return }
        runningTaskKey = key
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.runCmd(bin, args)
            DispatchQueue.main.async {
                self?.runningTaskKey = nil
                self?.toastMessage = "已完成：\(title)"
            }
        }
    }

    private static func runCmd(_ bin: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

struct PerformanceView: View {
    @StateObject private var vm = PerformanceViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let msg = vm.toastMessage {
                    Text("✓ \(msg)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.green)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                }

                Text("macOS 系统维护例程")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 12) {
                    maintCard(key: "dns", icon: "network", title: "刷新 DNS 缓存", desc: "解决域名解析异常或网页连接缓慢") {
                        vm.runMaintenance(key: "dns", title: "刷新 DNS 解析缓存", bin: "/usr/bin/dscacheutil", args: ["-flushcache"])
                    }
                    maintCard(key: "ql", icon: "eye", title: "重建快速预览缓存", desc: "修复访达空格预览与文件缩略图错乱") {
                        vm.runMaintenance(key: "ql", title: "重建 QuickLook 缩略图缓存", bin: "/usr/bin/qlmanage", args: ["-r", "cache"])
                    }
                    maintCard(key: "font", icon: "textformat", title: "清理用户字体缓存", desc: "修复软件字体渲染发虚或乱码问题") {
                        vm.runMaintenance(key: "font", title: "清理用户级字体缓存数据库", bin: "/usr/bin/atsutil", args: ["databases", "-removeUser"])
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录与后台自启动代理 (~/Library/LaunchAgents)")
                            .font(.system(size: 14, weight: .semibold))
                        Text("管理开机或后台自动拉起的服务进程，停用闲置后台项可显著降低内存压力")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: { vm.loadLaunchAgents() }) {
                        Label("刷新", systemImage: "arrow.clockwise").font(.system(size: 11.5))
                    }.buttonStyle(.bordered).controlSize(.small)
                }

                VStack(spacing: 0) {
                    ForEach(Array(vm.agents.enumerated()), id: \.element.id) { idx, ag in
                        HStack(spacing: 12) {
                            Circle()
                                .fill(ag.isLoaded ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(ag.label).font(.system(size: 12.5, weight: .medium))
                                    if ag.isSelfGuard {
                                        Text("低空间微哨兵").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                    }
                                }
                                Text(ag.programSummary).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button(action: { NSWorkspace.shared.selectFile(ag.plistURL.path, inFileViewerRootedAtPath: "") }) {
                                Image(systemName: "folder").font(.system(size: 11.5))
                            }.buttonStyle(.plain).foregroundStyle(.secondary).help("在访达中查看 plist")

                            Button(ag.isLoaded ? "停用" : "启用") { vm.toggleAgent(ag) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        if idx < vm.agents.count - 1 { Divider().padding(.leading, 34) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.025)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
            .padding(20)
        }
        .onAppear { if vm.agents.isEmpty { vm.loadLaunchAgents() } }
    }

    private func maintCard(key: String, icon: String, title: String, desc: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accentColor)
                Spacer()
                Button(vm.runningTaskKey == key ? "执行中…" : "运行", action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(vm.runningTaskKey != nil)
            }
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(desc).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
