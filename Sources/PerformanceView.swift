import AppKit
import Darwin
import SwiftUI

enum LaunchAgentScope: String, CaseIterable, Identifiable {
    case userAgents
    case systemAgents
    case systemDaemons

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userAgents: return L("用户自启动 (~/Library/LaunchAgents)", "User LaunchAgents (~/Library/LaunchAgents)")
        case .systemAgents: return L("系统全局代理 (/Library/LaunchAgents)", "Global LaunchAgents (/Library/LaunchAgents)")
        case .systemDaemons: return L("系统后台守护 (/Library/LaunchDaemons)", "System LaunchDaemons (/Library/LaunchDaemons)")
        }
    }

    var isSystemScope: Bool {
        self != .userAgents
    }
}

struct LaunchAgentEntry: Identifiable {
    let id: String
    let scope: LaunchAgentScope
    var isSystemScope: Bool { scope.isSystemScope }
    let label: String
    let plistURL: URL
    let programSummary: String
    let isLoaded: Bool
    let runningPid: pid_t?
    let footprintBytes: Int64
    let isSelfGuard: Bool
}

final class PerformanceViewModel: ObservableObject {
    @Published var agents: [LaunchAgentEntry] = []
    @Published var toastMessage: String? = nil
    @Published var runningTaskKey: String? = nil

    func loadLaunchAgents() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let fm = FileManager.default
            let roots: [(LaunchAgentScope, URL)] = [
                (.userAgents, home.appendingPathComponent("Library/LaunchAgents")),
                (.systemAgents, URL(fileURLWithPath: "/Library/LaunchAgents")),
                (.systemDaemons, URL(fileURLWithPath: "/Library/LaunchDaemons"))
            ]

            let loadedOut = Self.runCmd("/bin/launchctl", ["list"])
            var loadedPidMap: [String: pid_t?] = [:]
            for line in loadedOut.split(whereSeparator: \.isNewline) {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard cols.count >= 3 else { continue }
                let label = String(cols[2])
                if label == "Label" { continue }
                let pidVal = pid_t(cols[0])
                loadedPidMap[label] = pidVal
            }

            var list: [LaunchAgentEntry] = []
            for (scope, dir) in roots {
                guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
                for url in files where url.pathExtension == "plist" {
                    guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
                    let label = (dict["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
                    if label.hasPrefix("com.apple.") { continue }
                    var prog = (dict["Program"] as? String) ?? ""
                    if prog.isEmpty, let args = dict["ProgramArguments"] as? [String], let first = args.first {
                        prog = args.count > 1 ? "\(first) \(args[1])" : first
                    }
                    let isLoaded = loadedPidMap.keys.contains(label)
                    let pidOpt = loadedPidMap[label] ?? nil
                    let memBytes: Int64 = (pidOpt != nil && pidOpt! > 0) ? Self.pidFootprint(pidOpt!) : 0

                    list.append(LaunchAgentEntry(
                        id: url.path, scope: scope,
                        label: label, plistURL: url, programSummary: prog,
                        isLoaded: isLoaded, runningPid: pidOpt, footprintBytes: memBytes,
                        isSelfGuard: label.hasSuffix(".disk-guard") || label.hasSuffix(".macos-disk-guard") || label == "com.funning0423.memory-guard.login"
                    ))
                }
            }
            list.sort {
                if $0.isLoaded != $1.isLoaded { return $0.isLoaded && !$1.isLoaded }
                if $0.footprintBytes != $1.footprintBytes { return $0.footprintBytes > $1.footprintBytes }
                return $0.label < $1.label
            }
            DispatchQueue.main.async { self?.agents = list }
        }
    }

    private static func pidFootprint(_ pid: pid_t) -> Int64 {
        var rusage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &rusage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? Int64(rusage.ri_phys_footprint) : 0
    }

    func toggleAgent(_ item: LaunchAgentEntry) {
        guard !item.isSystemScope else {
            NSWorkspace.shared.selectFile(item.plistURL.path, inFileViewerRootedAtPath: "")
            return
        }
        let uid = getuid()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if item.isLoaded {
                _ = Self.runCmd("/bin/launchctl", ["bootout", "gui/\(uid)", item.plistURL.path])
            } else {
                _ = Self.runCmd("/bin/launchctl", ["bootstrap", "gui/\(uid)", item.plistURL.path])
            }
            DispatchQueue.main.async {
                self?.toastMessage = item.isLoaded
                    ? L("已停用后台项：\(item.label)", "Disabled background agent: \(item.label)")
                    : L("已启用后台项：\(item.label)", "Enabled background agent: \(item.label)")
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
                self?.toastMessage = L("已完成：\(title)", "Completed: \(title)")
            }
        }
    }

    private static func runCmd(_ bin: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

struct PerformanceView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @StateObject private var vm = PerformanceViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let msg = vm.toastMessage {
                    Text("✓ \(msg)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.green)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                }

                Text(L("macOS 系统维护例程", "macOS System Maintenance Routines"))
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 12) {
                    maintCard(key: "dns", icon: "network", title: L("刷新 DNS 缓存", "Flush DNS Cache"), desc: L("解决域名解析异常或网页连接缓慢", "Fix stale domain resolution or slow connections")) {
                        vm.runMaintenance(key: "dns", title: L("刷新 DNS 解析缓存", "Flush DNS Cache"), bin: "/usr/bin/dscacheutil", args: ["-flushcache"])
                    }
                    maintCard(key: "ql", icon: "eye", title: L("重建快速预览缓存", "Rebuild QuickLook Cache"), desc: L("修复访达空格预览与文件缩略图错乱", "Repair broken Finder thumbnails & QuickLook previews")) {
                        vm.runMaintenance(key: "ql", title: L("重建 QuickLook 缩略图缓存", "Rebuild QuickLook Cache"), bin: "/usr/bin/qlmanage", args: ["-r", "cache"])
                    }
                    maintCard(key: "font", icon: "textformat", title: L("清理用户字体缓存", "Clear User Font Cache"), desc: L("修复软件字体渲染发虚或乱码问题", "Fix garbled or blurry user font rendering")) {
                        vm.runMaintenance(key: "font", title: L("清理用户级字体缓存数据库", "Clear User Font Database"), bin: "/usr/bin/atsutil", args: ["databases", "-removeUser"])
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("全域自启动代理与后台守护服务（共 \(vm.agents.count) 项）",
                               "LaunchAgents & Background Daemons (\(vm.agents.count))"))
                            .font(.system(size: 14, weight: .semibold))
                        Text(L("完整覆盖用户级 LaunchAgents、系统全局代理与第三方后台守护进程，并实时检测物理内存占用",
                               "Inspects user LaunchAgents, global agents & third-party daemons with live physical RAM footprint"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: { vm.loadLaunchAgents() }) {
                        Label(L("刷新", "Refresh"), systemImage: "arrow.clockwise").font(.system(size: 11.5))
                    }.buttonStyle(.bordered).controlSize(.small).fixedSize()
                }

                ForEach(LaunchAgentScope.allCases) { sc in
                    let group = vm.agents.filter { $0.scope == sc }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("\(sc.title) · \(group.count) 项", "\(sc.title) · \(group.count)"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            VStack(spacing: 0) {
                                ForEach(Array(group.enumerated()), id: \.element.id) { idx, ag in
                                    agentRow(ag)
                                    if idx < group.count - 1 { Divider().padding(.leading, 34) }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.025)))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear { if vm.agents.isEmpty { vm.loadLaunchAgents() } }
    }

    private func agentRow(_ ag: LaunchAgentEntry) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(ag.isLoaded ? Color.green : Color.secondary.opacity(0.35))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ag.label).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if ag.isSelfGuard {
                        Text(L("0 MB 微哨兵", "0 MB Micro-Gate"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    } else if let pid = ag.runningPid, pid > 0 {
                        Text("PID \(pid)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                }
                Text(ag.programSummary).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if ag.footprintBytes > 0 {
                Text(ByteFmt.compact(ag.footprintBytes))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else if ag.isLoaded {
                Text(L("按需休眠 (0 B)", "On-Demand (0 B)"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Button(action: { NSWorkspace.shared.selectFile(ag.plistURL.path, inFileViewerRootedAtPath: "") }) {
                Image(systemName: "folder").font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L("在访达中定位 plist", "Reveal plist in Finder"))
            .accessibilityLabel(L("在访达中定位 plist", "Reveal plist in Finder"))

            if !ag.isSystemScope {
                Button(ag.isLoaded ? L("停用", "Disable") : L("启用", "Enable")) { vm.toggleAgent(ag) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            } else {
                Button(L("定位管理", "Reveal")) { vm.toggleAgent(ag) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func maintCard(key: String, icon: String, title: String, desc: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accentColor)
                Spacer()
                Button(vm.runningTaskKey == key ? L("执行中…", "Running…") : L("运行", "Run"), action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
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
