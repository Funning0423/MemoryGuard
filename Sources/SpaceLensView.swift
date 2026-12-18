import AppKit
import Darwin
import SwiftUI

enum SpaceEntryKind {
    case hiddenDir
    case normalDir
    case vmPackage
    case regularFile
}

struct SpaceEntry: Identifiable {
    let id: String
    let name: String
    let kind: SpaceEntryKind
    let url: URL
    let isDirectory: Bool
    let sizeBytes: Int64
    let modifiedDate: Date?
    let canTrash: Bool

    var subtitle: String {
        switch kind {
        case .hiddenDir: return L("隐藏目录 · 点击进入下钻", "Hidden Folder · Click to drill down")
        case .normalDir: return L("文件夹 · 点击进入下钻", "Folder · Click to drill down")
        case .vmPackage: return L("虚拟机 / 专属镜像包 · \(url.path)", "VM / Disk Image Package · \(url.path)")
        case .regularFile: return url.path
        }
    }
}

final class SpaceLensViewModel: ObservableObject {
    @Published var mode: Int = 0
    @Published var minLargeMB: Int = 50
    @Published var currentRoot: URL = FileManager.default.homeDirectoryForCurrentUser
    @Published var lensEntries: [SpaceEntry] = []
    @Published var largeFiles: [SpaceEntry] = []
    @Published var isLoading: Bool = false
    @Published var needsFullDiskAccess: Bool = false
    @Published var pendingTrashEntry: SpaceEntry? = nil

    var currentTotalBytes: Int64 {
        let list = (mode == 0) ? lensEntries : filteredLargeFiles
        return list.reduce(0) { $0 + $1.sizeBytes }
    }

    var filteredLargeFiles: [SpaceEntry] {
        let minB = Int64(minLargeMB) * 1_048_576
        return largeFiles.filter { $0.sizeBytes >= minB }
    }

    private static let protectedExact: Set<String> = {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/", "/System", "/Applications", "/Library", "/Users", "/usr", "/bin", "/sbin", "/etc", "/private", "/var",
            h, "\(h)/Desktop", "\(h)/Documents", "\(h)/Downloads", "\(h)/Movies", "\(h)/Pictures", "\(h)/Music",
            "\(h)/Library", "\(h)/Library/Application Support", "\(h)/Library/Caches", "\(h)/Library/Containers",
            "\(h)/Library/Group Containers", "\(h)/Library/Keychains", "\(h)/Library/Mobile Documents",
            "\(h)/.ssh", "\(h)/.gnupg", "\(h)/.config", "\(h)/orca", "\(h)/Documents/orca-ui"
        ]
    }()

    private static func isSafeTrashTarget(_ p: String) -> Bool {
        if protectedExact.contains(p) { return false }
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        let blockedPrefixes = [
            "/System", "/usr", "/bin", "/sbin", "/etc", "/private", "/var", "/Library",
            "\(h)/.ssh/", "\(h)/.gnupg/", "\(h)/.config/",
            "\(h)/Library/Keychains", "\(h)/Library/Mail", "\(h)/Library/Messages",
            "\(h)/orca/", "\(h)/Documents/orca-ui"
        ]
        for pre in blockedPrefixes where p == pre || p.hasPrefix(pre) { return false }
        var st = stat()
        guard lstat(p, &st) == 0 else { return false }
        if (st.st_mode & S_IFMT) == S_IFLNK { return false }
        return st.st_uid == getuid()
    }

    func openDirectory(_ url: URL) {
        currentRoot = url
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            guard let rawChildren = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                options: []
            ) else {
                DispatchQueue.main.async { self?.lensEntries = []; self?.isLoading = false }
                return
            }

            let children = rawChildren.filter { child in
                let p = child.path
                return child.lastPathComponent != ".DS_Store" && !p.contains("/Mobile Documents") && !p.contains("/CloudStorage")
            }

            let lock = NSLock()
            var items: [SpaceEntry] = []
            var anyDenied = false

            DispatchQueue.concurrentPerform(iterations: children.count) { idx in
                let child = children[idx]
                let p = child.path
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
                if vals?.isSymbolicLink == true { return }
                let isDir = vals?.isDirectory ?? false
                var localDenied = false
                let sz = FastDiskSizer.physicalSize(of: child, maxDepth: 28, permissionDenied: &localDenied)
                if sz < 1_048_576 { return }

                let allowed = Self.isSafeTrashTarget(p)
                let kind: SpaceEntryKind = isDir
                    ? (child.lastPathComponent.hasPrefix(".") ? .hiddenDir : .normalDir)
                    : .regularFile
                let entry = SpaceEntry(
                    id: p, name: child.lastPathComponent, kind: kind, url: child,
                    isDirectory: isDir, sizeBytes: sz, modifiedDate: vals?.contentModificationDate, canTrash: allowed
                )
                lock.lock()
                items.append(entry)
                if localDenied { anyDenied = true }
                lock.unlock()
            }
            items.sort { $0.sizeBytes > $1.sizeBytes }
            DispatchQueue.main.async {
                self?.lensEntries = items
                self?.needsFullDiskAccess = anyDenied
                self?.isLoading = false
            }
        }
    }

    func scanLargeFiles() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let h = FileManager.default.homeDirectoryForCurrentUser
            var big: [SpaceEntry] = []
            let minBytes: Int64 = 50 * 1_048_576

            var stack: [(String, Int)] = [(h.path, 0)]
            while let (cur, depth) = stack.popLast() {
                if depth > 14 { continue }
                if cur.contains("/Mobile Documents") || cur.contains("/CloudStorage") || cur.hasSuffix("/orca") || cur.contains("/orca-ui") {
                    continue
                }
                guard let dir = opendir(cur) else { continue }
                defer { closedir(dir) }
                while let ent = readdir(dir) {
                    let name = withUnsafePointer(to: ent.pointee.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(cString: $0) }
                    }
                    if name == "." || name == ".." || name == ".git" || name == "node_modules" { continue }
                    let child = cur + "/" + name
                    var cst = stat()
                    if lstat(child, &cst) != 0 { continue }
                    if (cst.st_flags & 0x40000000) != 0 { continue }
                    let ftype = cst.st_mode & S_IFMT
                    if ftype == S_IFLNK { continue }
                    if ftype == S_IFDIR {
                        if name.hasSuffix(".app") || name.hasSuffix(".photoslibrary") { continue }
                        let extLow = (name as NSString).pathExtension.lowercased()
                        if LibraryDirIndex.exclusiveAppExts.contains(extLow) {
                            let u = URL(fileURLWithPath: child)
                            let pkgBytes = FastDiskSizer.physicalSize(of: u, maxDepth: 12)
                            if pkgBytes >= minBytes {
                                let mdate = Date(timeIntervalSince1970: TimeInterval(cst.st_mtimespec.tv_sec))
                                big.append(SpaceEntry(
                                    id: child, name: name, kind: .vmPackage, url: u,
                                    isDirectory: false, sizeBytes: pkgBytes, modifiedDate: mdate, canTrash: !child.contains("/Library/") && Self.isSafeTrashTarget(child)
                                ))
                            }
                            continue
                        }
                        stack.append((child, depth + 1))
                    } else if ftype == S_IFREG {
                        let bytes = Int64(cst.st_blocks) * 512
                        if bytes >= minBytes {
                            let inProtectedArea = child.contains("/Library/") || child.contains("/.")
                            let mdate = Date(timeIntervalSince1970: TimeInterval(cst.st_mtimespec.tv_sec))
                            big.append(SpaceEntry(
                                id: child, name: name, kind: .regularFile, url: URL(fileURLWithPath: child),
                                isDirectory: false, sizeBytes: bytes, modifiedDate: mdate, canTrash: !inProtectedArea && Self.isSafeTrashTarget(child)
                            ))
                        }
                    }
                }
            }
            big.sort { $0.sizeBytes > $1.sizeBytes }
            DispatchQueue.main.async {
                self?.largeFiles = Array(big.prefix(120))
                self?.isLoading = false
            }
        }
    }

    func moveToTrash(_ item: SpaceEntry) {
        guard item.canTrash && Self.isSafeTrashTarget(item.url.path) else { return }
        let curMode = mode
        let root = currentRoot
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = (try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)) != nil
            if ok {
                DispatchQueue.main.async {
                    if curMode == 0 { self?.openDirectory(root) } else { self?.scanLargeFiles() }
                }
            }
        }
    }
}

struct SpaceLensView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @StateObject private var vm = SpaceLensViewModel()
    @AppStorage("mg_hide_fda_inline_tip") private var hideFDATip: Bool = false

    private var quickScopes: [(String, URL)] {
        let h = FileManager.default.homeDirectoryForCurrentUser
        return [
            (L("主目录 ~", "Home ~"), h),
            (L("资源库", "Library"), h.appendingPathComponent("Library")),
            (L("应用程序", "Applications"), URL(fileURLWithPath: "/Applications")),
            (L("下载", "Downloads"), h.appendingPathComponent("Downloads")),
            (L("文稿", "Documents"), h.appendingPathComponent("Documents"))
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    tabBtn(title: L("目录空间透镜", "Directory Lens"), tag: 0)
                    tabBtn(title: L("全盘大文件雷达", "Large Files Radar"), tag: 1)
                }
                .padding(2.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                .fixedSize()

                if vm.mode == 0 {
                    Button(action: {
                        let parent = vm.currentRoot.deletingLastPathComponent()
                        if parent.path != vm.currentRoot.path { vm.openDirectory(parent) }
                    }) {
                        Image(systemName: "chevron.left")
                    }
                    .controlSize(.small)
                    .disabled(vm.currentRoot.path == "/")
                    .accessibilityLabel(L("返回上级目录", "Parent Folder"))

                    Text(vm.currentRoot.path)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else {
                    HStack(spacing: 4) {
                        ForEach([50, 200, 500], id: \.self) { mb in
                            Button("≥ \(mb) MB") { vm.minLargeMB = mb }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: vm.minLargeMB == mb ? .semibold : .regular))
                                .foregroundStyle(vm.minLargeMB == mb ? Color.accentColor : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(vm.minLargeMB == mb ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05)))
                        }
                    }
                    .fixedSize()
                }

                Spacer()

                if !vm.isLoading {
                    Text(L("合计 \(ByteFmt.string(vm.currentTotalBytes))", "Total \(ByteFmt.string(vm.currentTotalBytes))"))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }

                Button(action: {
                    if vm.mode == 0 { vm.openDirectory(vm.currentRoot) } else { vm.scanLargeFiles() }
                }) {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .accessibilityLabel(L("刷新", "Refresh"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)

            if vm.mode == 0 {
                HStack(spacing: 8) {
                    ForEach(quickScopes, id: \.0) { (label, targetURL) in
                        let active = (vm.currentRoot.path == targetURL.path)
                        Button(label) { vm.openDirectory(targetURL) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.accentColor : .secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045)))
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 9)
                .background(.bar)
            }

            Divider()

            if vm.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(L("正在并发深度计算 APFS 真实物理块占用（含深层子目录与隐藏目录）…",
                           "Calculating true APFS physical block usage (including hidden subdirectories)…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let list = vm.mode == 0 ? vm.lensEntries : vm.filteredLargeFiles
                let maxBytes = max(1, list.first?.sizeBytes ?? 1)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if vm.needsFullDiskAccess && vm.mode == 0 && !hideFDATip {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.shield").font(.system(size: 12)).foregroundStyle(.orange)
                                Text(L("部分受保护沙盒目录未授权读取，开启完全磁盘访问后可统计完整体积",
                                       "Some sandbox folders require Full Disk Access for complete size calculation"))
                                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                Spacer()
                                Button(L("授权…", "Authorize…")) {
                                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(u)
                                    }
                                }.controlSize(.mini).fixedSize()
                                Button(action: { hideFDATip = true }) {
                                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("关闭提示", "Dismiss"))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.08)))
                        }
                        ForEach(list) { entry in
                            entryRow(entry, maxBytes: maxBytes)
                        }
                    }.padding(20)
                }
            }
        }
        .onAppear {
            if vm.lensEntries.isEmpty { vm.openDirectory(vm.currentRoot) }
        }
        .alert(item: $vm.pendingTrashEntry) { target in
            Alert(
                title: Text(L("确认将「\(target.name)」移至废纸篓？", "Move \"\(target.name)\" to Trash?")),
                message: Text(L("该项目占用 \(ByteFmt.string(target.sizeBytes))（路径：\(target.url.path)），移入废纸篓后仍可在访达中还原。",
                                "Size: \(ByteFmt.string(target.sizeBytes)) (\(target.url.path)). You can restore it from Trash if needed.")),
                primaryButton: .destructive(Text(L("移至废纸篓", "Move to Trash"))) { vm.moveToTrash(target) },
                secondaryButton: .cancel(Text(L("取消", "Cancel")))
            )
        }
    }

    private func tabBtn(title: String, tag: Int) -> some View {
        let active = (vm.mode == tag)
        return Button(action: {
            guard vm.mode != tag else { return }
            vm.mode = tag
            if tag == 0 && vm.lensEntries.isEmpty { vm.openDirectory(vm.currentRoot) }
            if tag == 1 && vm.largeFiles.isEmpty { vm.scanLargeFiles() }
        }) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                        .shadow(color: active ? Color.black.opacity(0.08) : .clear, radius: 1.5, x: 0, y: 0.5)
                )
        }
        .buttonStyle(.plain)
    }

    private func entryRow(_ entry: SpaceEntry, maxBytes: Int64) -> some View {
        let ratio = min(1.0, max(0.02, Double(entry.sizeBytes) / Double(maxBytes)))
        return HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3.5) {
                HStack {
                    Text(entry.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if entry.isDirectory {
                        Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(ByteFmt.string(entry.sizeBytes))
                        .font(.system(size: 12.5, weight: entry.sizeBytes >= 1_073_741_824 ? .semibold : .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(entry.sizeBytes >= 1_073_741_824 ? Color.orange : .primary)
                }
                Text(entry.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.06))
                        Capsule().fill(entry.isDirectory ? Color.accentColor.opacity(0.65) : Color.orange.opacity(0.75))
                            .frame(width: geo.size.width * ratio)
                    }
                }.frame(height: 5)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Button(action: { NSWorkspace.shared.selectFile(entry.url.path, inFileViewerRootedAtPath: "") }) {
                Image(systemName: "folder").font(.system(size: 12.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L("在访达中定位", "Reveal in Finder"))
            .accessibilityLabel(L("在访达中定位", "Reveal in Finder"))

            if entry.canTrash {
                Button(action: { vm.pendingTrashEntry = entry }) {
                    Image(systemName: "trash").font(.system(size: 12.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red.opacity(0.8))
                .help(L("移至废纸篓", "Move to Trash"))
                .accessibilityLabel(L("移至废纸篓", "Move to Trash"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9.5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.025)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {
            if vm.mode == 0 && entry.isDirectory { vm.openDirectory(entry.url) }
        }
    }
}
