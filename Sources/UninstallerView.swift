import AppKit
import Darwin
import SwiftUI

enum FastDiskSizer {
    private static let ufDataless: UInt32 = 0x40000000

    static func physicalSize(of url: URL, maxDepth: Int = 12) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return 0 }
        if (st.st_flags & ufDataless) != 0 { return 0 }
        if (st.st_mode & S_IFMT) == S_IFLNK { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR {
            return Int64(st.st_blocks) * 512
        }

        var total: Int64 = 0
        var stack: [(String, Int)] = [(url.path, 0)]
        while let (cur, depth) = stack.popLast() {
            if depth > maxDepth { continue }
            guard let dir = opendir(cur) else { continue }
            defer { closedir(dir) }
            while let ent = readdir(dir) {
                let name = withUnsafePointer(to: ent.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                let child = cur + "/" + name
                var cst = stat()
                if lstat(child, &cst) != 0 { continue }
                if (cst.st_flags & ufDataless) != 0 { continue }
                let ftype = cst.st_mode & S_IFMT
                if ftype == S_IFLNK { continue }
                if ftype == S_IFDIR {
                    stack.append((child, depth + 1))
                } else {
                    total += Int64(cst.st_blocks) * 512
                }
            }
        }
        return total
    }
}

struct AppAssociatedPath: Identifiable {
    let id: String
    let kind: String
    let url: URL
    let sizeBytes: Int64
}

struct InstalledAppBundle: Identifiable {
    let id: String
    let name: String
    let bundleId: String
    let version: String
    let appURL: URL
    let icon: NSImage
    let appSizeBytes: Int64
    let associatedPaths: [AppAssociatedPath]
    var associatedTotalBytes: Int64 { associatedPaths.reduce(0) { $0 + $1.sizeBytes } }
    var totalFootprintBytes: Int64 { appSizeBytes + associatedTotalBytes }
}

final class UninstallerViewModel: ObservableObject {
    @Published var apps: [InstalledAppBundle] = []
    @Published var searchText: String = ""
    @Published var selectedAppId: String? = nil
    @Published var checkedRemnantPaths: Set<String> = []
    @Published var isScanning: Bool = false
    @Published var statusBanner: String? = nil
    @Published var confirmUninstallApp: InstalledAppBundle? = nil

    var filteredApps: [InstalledAppBundle] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) || $0.bundleId.lowercased().contains(q) }
    }

    var selectedApp: InstalledAppBundle? {
        if let sid = selectedAppId, let found = apps.first(where: { $0.id == sid }) { return found }
        return filteredApps.first
    }

    func selectApp(_ app: InstalledAppBundle) {
        selectedAppId = app.id
        checkedRemnantPaths = Set(app.associatedPaths.map { $0.id })
    }

    func scanInstalledApps() {
        guard !isScanning else { return }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
            var found: [InstalledAppBundle] = []
            let fm = FileManager.default

            for root in roots where fm.fileExists(atPath: root.path) {
                guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
                for url in items where url.pathExtension == "app" {
                    if ["内存守护.app", "Memory Guard.app", "储存空间.app"].contains(url.lastPathComponent) { continue }
                    let plistURL = url.appendingPathComponent("Contents/Info.plist")
                    let dict = NSDictionary(contentsOf: plistURL) as? [String: Any]
                    let bid = (dict?["CFBundleIdentifier"] as? String) ?? ""
                    let disp = (dict?["CFBundleDisplayName"] as? String)
                        ?? (dict?["CFBundleName"] as? String)
                        ?? url.deletingPathExtension().lastPathComponent
                    let ver = (dict?["CFBundleShortVersionString"] as? String) ?? "1.0"
                    let appSize = FastDiskSizer.physicalSize(of: url, maxDepth: 10)
                    let assoc = Self.findAssociatedLibraryPaths(appName: url.deletingPathExtension().lastPathComponent, displayName: disp, bundleId: bid, home: home)
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    icon.size = NSSize(width: 36, height: 36)
                    found.append(InstalledAppBundle(
                        id: url.path, name: disp, bundleId: bid, version: ver,
                        appURL: url, icon: icon, appSizeBytes: appSize, associatedPaths: assoc
                    ))
                }
            }
            found.sort { $0.totalFootprintBytes > $1.totalFootprintBytes }
            DispatchQueue.main.async {
                self?.apps = found
                if let first = found.first { self?.selectApp(first) }
                self?.isScanning = false
            }
        }
    }

    private static func findAssociatedLibraryPaths(appName: String, displayName: String, bundleId: String, home: URL) -> [AppAssociatedPath] {
        let lib = home.appendingPathComponent("Library")
        let fm = FileManager.default
        var results: [AppAssociatedPath] = []
        var seen: Set<String> = []

        func addIfExists(_ url: URL, kind: String) {
            let p = url.path
            guard !seen.contains(p), fm.fileExists(atPath: p) else { return }
            seen.insert(p)
            let sz = FastDiskSizer.physicalSize(of: url, maxDepth: 8)
            results.append(AppAssociatedPath(id: p, kind: kind, url: url, sizeBytes: sz))
        }

        let nameCandidates = Set([appName, displayName, appName.replacingOccurrences(of: "_", with: " ")].filter { !$0.isEmpty })
        for name in nameCandidates {
            addIfExists(lib.appendingPathComponent("Application Support/\(name)"), kind: "应用数据")
            addIfExists(lib.appendingPathComponent("Caches/\(name)"), kind: "缓存")
            addIfExists(lib.appendingPathComponent("Logs/\(name)"), kind: "日志")
        }
        if !bundleId.isEmpty {
            addIfExists(lib.appendingPathComponent("Application Support/\(bundleId)"), kind: "应用数据")
            addIfExists(lib.appendingPathComponent("Caches/\(bundleId)"), kind: "缓存")
            addIfExists(lib.appendingPathComponent("Containers/\(bundleId)"), kind: "沙盒容器")
            addIfExists(lib.appendingPathComponent("Preferences/\(bundleId).plist"), kind: "偏好设置")
            addIfExists(lib.appendingPathComponent("Saved Application State/\(bundleId).savedState"), kind: "窗口状态")
            addIfExists(lib.appendingPathComponent("HTTPStorages/\(bundleId)"), kind: "网络存储")
            addIfExists(lib.appendingPathComponent("WebKit/\(bundleId)"), kind: "WebKit 数据")
            let prefix = bundleId.split(separator: ".").prefix(3).joined(separator: ".")
            if prefix.split(separator: ".").count >= 3 {
                let laDir = lib.appendingPathComponent("LaunchAgents")
                if let plists = try? fm.contentsOfDirectory(at: laDir, includingPropertiesForKeys: nil) {
                    for pl in plists where pl.lastPathComponent.lowercased().hasPrefix(prefix.lowercased()) {
                        addIfExists(pl, kind: "后台自启动项")
                    }
                }
            }
        }
        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }
}

extension UninstallerViewModel {
    func performRemoval(app: InstalledAppBundle, includeAppBundle: Bool, onComplete: @escaping () -> Void) {
        let selectedAssoc = app.associatedPaths.filter { checkedRemnantPaths.contains($0.id) }
        if !app.bundleId.isEmpty {
            for r in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId) {
                _ = r.terminate()
            }
        }
        let uid = getuid()
        for item in selectedAssoc where item.kind == "后台自启动项" {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            proc.arguments = ["bootout", "gui/\(uid)", item.url.path]
            try? proc.run()
            proc.waitUntilExit()
        }

        let fm = FileManager.default
        var movedCount = 0
        var movedBytes: Int64 = 0

        for item in selectedAssoc {
            if (try? fm.trashItem(at: item.url, resultingItemURL: nil)) != nil {
                movedCount += 1
                movedBytes += item.sizeBytes
            }
        }
        if includeAppBundle {
            if (try? fm.trashItem(at: app.appURL, resultingItemURL: nil)) != nil {
                movedCount += 1
                movedBytes += app.appSizeBytes
            }
        }

        statusBanner = includeAppBundle
            ? "已将「\(app.name)」及 \(max(0, movedCount - 1)) 项关联残留移至废纸篓（共 \(ByteFmt.string(movedBytes))，可在废纸篓随时还原）"
            : "已将「\(app.name)」选中的 \(movedCount) 项缓存/关联数据移至废纸篓（\(ByteFmt.string(movedBytes))）"
        onComplete()
        scanInstalledApps()
    }
}

struct AppUninstallerView: View {
    @StateObject private var vm = UninstallerViewModel()
    @ObservedObject var historyVM: HistoryViewModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索已安装应用…", text: $vm.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !vm.searchText.isEmpty {
                        Button(action: { vm.searchText = "" }) {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .padding(12)

                Divider()

                if vm.isScanning {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在检索应用与 Library 关联残留…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(vm.filteredApps) { app in
                                let sel = (vm.selectedApp?.id == app.id)
                                HStack(spacing: 10) {
                                    Image(nsImage: app.icon).resizable().frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name).font(.system(size: 12.5, weight: sel ? .semibold : .medium)).lineLimit(1)
                                        Text("残留 \(ByteFmt.string(app.associatedTotalBytes))")
                                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(ByteFmt.string(app.totalFootprintBytes))
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(sel ? Color.accentColor.opacity(0.14) : Color.clear))
                                .contentShape(RoundedRectangle(cornerRadius: 8))
                                .onTapGesture { vm.selectApp(app) }
                            }
                        }.padding(8)
                    }
                }
            }
            .frame(width: 285)
            .background(Color.primary.opacity(0.02))

            Divider()

            if let app = vm.selectedApp {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let note = vm.statusBanner {
                            Text("✓ \(note)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.green)
                                .padding(10).background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                        }
                        HStack(spacing: 14) {
                            Image(nsImage: app.icon).resizable().frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(app.name).font(.system(size: 18, weight: .semibold))
                                    Text("v\(app.version)").font(.system(size: 11)).foregroundStyle(.secondary)
                                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                                }
                                Text(app.bundleId.isEmpty ? app.appURL.path : "\(app.bundleId) · \(app.appURL.path)")
                                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("重置关联数据") {
                                vm.performRemoval(app: app, includeAppBundle: false) { historyVM.reload() }
                            }
                            .disabled(vm.checkedRemnantPaths.isEmpty)

                            Button(role: .destructive, action: { vm.confirmUninstallApp = app }) {
                                Text("彻底卸载（移至废纸篓）")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }

                        HStack(spacing: 12) {
                            statPill(label: "应用本体大小", val: ByteFmt.string(app.appSizeBytes))
                            statPill(label: "Library 关联数据 (\(app.associatedPaths.count) 处)", val: ByteFmt.string(app.associatedTotalBytes))
                            statPill(label: "合计总占用", val: ByteFmt.string(app.totalFootprintBytes))
                        }

                        Text("关联文件与沙盒残留明细（可取消不需要清理的数据项）")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)

                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                Image(systemName: "app.badge.checkmark").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("应用主程序包").font(.system(size: 12.5, weight: .medium))
                                    Text(app.appURL.path).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Text(ByteFmt.string(app.appSizeBytes)).font(.system(size: 12, design: .rounded)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)

                            ForEach(app.associatedPaths) { rem in
                                Divider().padding(.leading, 36)
                                HStack(spacing: 10) {
                                    Toggle("", isOn: Binding(
                                        get: { vm.checkedRemnantPaths.contains(rem.id) },
                                        set: { on in
                                            if on { vm.checkedRemnantPaths.insert(rem.id) } else { vm.checkedRemnantPaths.remove(rem.id) }
                                        }
                                    )).labelsHidden()
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rem.kind).font(.system(size: 12, weight: .medium))
                                        Text(rem.url.path).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(ByteFmt.string(rem.sizeBytes)).font(.system(size: 12, design: .rounded)).foregroundStyle(.secondary)
                                    Button(action: { NSWorkspace.shared.selectFile(rem.url.path, inFileViewerRootedAtPath: "") }) {
                                        Image(systemName: "folder").font(.system(size: 11))
                                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.025)))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    }
                    .padding(22)
                }
            } else {
                Text("选择左侧应用以检视其本体与残留文件").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if vm.apps.isEmpty { vm.scanInstalledApps() } }
        .alert(item: $vm.confirmUninstallApp) { target in
            Alert(
                title: Text("彻底卸载「\(target.name)」？"),
                message: Text("将自动退出该应用，并把主程序包及勾选的 \(vm.checkedRemnantPaths.count) 处关联数据安全移入废纸篓（需要时可在废纸篓一键放回）。"),
                primaryButton: .destructive(Text("移至废纸篓")) {
                    vm.performRemoval(app: target, includeAppBundle: true) { historyVM.reload() }
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private func statPill(label: String, val: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(val).font(.system(size: 15.5, weight: .semibold, design: .rounded))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    }
}
