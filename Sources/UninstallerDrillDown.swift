import AppKit
import Darwin
import SwiftUI

enum SubItemCleanSafety: String {
    case safeCache
    case rebuildable
    case archivalOrDeps
    case coreProtected

    var badgeTitle: String {
        switch self {
        case .safeCache: return L("可安全清理", "Safe Cache")
        case .rebuildable: return L("构建产物 · 可重编", "Build Output")
        case .archivalOrDeps: return L("依赖/归档 · 按需瘦身", "Deps / Archive")
        case .coreProtected: return L("核心源码/数据 · 保护", "Core Data · Locked")
        }
    }

    var badgeColor: Color {
        switch self {
        case .safeCache: return .green
        case .rebuildable: return .cyan
        case .archivalOrDeps: return .orange
        case .coreProtected: return .secondary
        }
    }

    var autoSlimEligible: Bool {
        self == .safeCache || self == .rebuildable
    }
}

struct DrillSubNode: Identifiable {
    let id: String
    let name: String
    let url: URL
    let isDirectory: Bool
    let sizeBytes: Int64
    let modifiedAt: Date?
    let safety: SubItemCleanSafety

    var reasonNote: String {
        AppDirSlimClassifier.classify(url: url, isDir: isDirectory).1
    }
}

enum AppDirSlimClassifier {
    private static let safeExactDirs: Set<String> = [
        "cache", "caches", "code cache", "gpucache", "graphitedawncache",
        "dawnwebgpucache", "dawncache", "shadercache", "grshadercache",
        "cachestorage", "logs", "log", "crashpad", "crashes", "diagnosticreports",
        "tmp", ".tmp", "temp", ".cache", ".turbo", ".vite", ".parcel-cache",
        ".eslintcache", ".ruff_cache", ".pytest_cache", "__pycache__",
        "playwright-report", "test-results", "coverage", "cefcache",
        "emotions", "multitab", "webview", "hot_fix", "updates", "shipit",
        "saved application state", "httpstorages", "modulecache.noindex", "clang"
    ]

    private static let rebuildableDirs: Set<String> = [
        "dist", "out", "release", "releases", "build", ".build",
        "target", ".next", ".nuxt", ".output", "deriveddata", "cmake-build-debug",
        "cmake-build-release"
    ]

    private static let archivalOrDepsDirs: Set<String> = [
        "node_modules", ".pnpm-store", ".venv", "venv", "pods", "vendor",
        "archived_sessions", "sessions", "rollouts", "recordings",
        "images", "videos", "files", "file", "video", "image", "voice",
        "tempvideo", "snapshots", "backups", "backup"
    ]

    private static let coreProtectedDirs: Set<String> = [
        "src", "sources", "packages", "apps", "lib", "scripts", "docs",
        ".git", ".github", "local storage", "indexeddb", "cookies",
        "preferences", "keychains", "message", "msg", "chatsync", "db", "databases"
    ]

    static func classify(url: URL, isDir: Bool) -> (SubItemCleanSafety, String) {
        let name = url.lastPathComponent
        let low = name.lowercased()
        let fullLow = url.path.lowercased()
        let ext = url.pathExtension.lowercased()

        if low == ".git" || fullLow.contains("/.git/") {
            return (.coreProtected, L("Git 版本历史仓库，切勿直接删除", "Git history repository — protected"))
        }

        if ["pvm", "pvmz", "macvm", "vmwarevm", "utm"].contains(ext) {
            return (.archivalOrDeps, L("虚拟机完整镜像包，可点击左侧箭头继续展开查看内部磁盘与挂起内存文件", "VM bundle — expand to inspect virtual disks & suspended RAM"))
        }
        if ["hdd", "vdi", "vmdk", "qcow2", "hds"].contains(ext) {
            return (.coreProtected, L("虚拟机核心系统硬盘数据（含虚拟机内全部文件），除非弃用该虚拟机否则请保留", "Primary VM virtual disk — keep unless retiring this VM"))
        }
        if ["mem", "sav", "vmem", "vmss"].contains(ext) {
            return (.coreProtected, L("虚拟机休眠/挂起内存快照（启动虚拟机后正常关机即可自动释放）", "VM suspended RAM state (shut down VM cleanly inside guest OS to reclaim)"))
        }
        if ["pvs", "pvi", "vmx", "vbox", "nvram"].contains(ext) || low.hasPrefix("nvram.") {
            return (.coreProtected, L("虚拟机硬件引导与配置文件，建议保留", "VM hardware & boot configuration — keep"))
        }

        if isDir {
            if safeExactDirs.contains(low) || low.hasSuffix("cache") || low.hasSuffix("caches") || low.hasSuffix("_logs") {
                return (.safeCache, L("运行缓存或诊断日志，清理后应用会自动按需重建", "Runtime cache or logs — regenerates automatically"))
            }
            if low == "service worker" && (fullLow.contains("application support") || fullLow.contains("containers")) {
                return (.safeCache, L("内置浏览器离线缓存，可安全释放", "Embedded WebView Service Worker cache — safe to clean"))
            }
            if rebuildableDirs.contains(low) {
                return (.rebuildable, L("本地编译/打包产物目录，删除后可随时重新编译生成", "Local build output directory — rebuildable anytime"))
            }
            if archivalOrDepsDirs.contains(low) {
                if low == "node_modules" || low == ".venv" || low == "venv" || low == "pods" {
                    return (.archivalOrDeps, L("项目第三方依赖包，清理后需执行 install 重新安装", "Third-party dependencies — requires reinstall after cleaning"))
                }
                if ["images", "videos", "files", "image", "video", "file", "voice"].contains(low) && fullLow.contains("containers/com.tencent") {
                    return (.archivalOrDeps, L("聊天已下载媒体/办公文件本地副本（文字记录不受影响）", "Locally downloaded chat media/files (chat text remains intact)"))
                }
                return (.archivalOrDeps, L("历史会话归档或本地备份副本，确认无需回溯后可清理", "Session archives or local backups — review before cleaning"))
            }
            if coreProtectedDirs.contains(low) {
                return (.coreProtected, L("核心源码、登录态或主数据库目录，建议保留", "Core source code, session state, or primary database — keep"))
            }
            if ["data", "library", "documents", "application support", "containers"].contains(low) {
                return (.coreProtected, L("复合容器目录，请点击左侧箭头继续向下展开细分", "Composite container — click arrow to drill down further"))
            }
            return (.coreProtected, L("业务或工作区子目录，建议点击展开查看下级缓存与产物", "Workspace subfolder — expand to inspect nested caches"))
        } else {
            if ["log", "old", "bak", "tmp", "dmp", "ips", "crash", "diag"].contains(ext) || low.hasSuffix(".log.gz") || low == ".ds_store" {
                return (.safeCache, L("日志或临时转储文件，可安全清理", "Log or temporary dump file — safe to clean"))
            }
            if ["dmg", "pkg", "ipa"].contains(ext) || low.hasSuffix(".app.zip") || low.hasSuffix(".blockmap") {
                return (.rebuildable, L("本地打包镜像/安装包产物，安装或分发后可清理", "Packaged installer artifact — safe to remove once installed"))
            }
            if ["mp4", "mov", "mkv", "webm", "wav", "zip", "tar", "gz", "tgz"].contains(ext) {
                return (.archivalOrDeps, L("大体积媒体或归档包，确认已备份后可按需清理", "Large media or archive file — verify backup before cleaning"))
            }
            if ["sqlite", "sqlite3", "db", "wal", "shm", "plist", "json", "toml", "env", "swift", "ts", "tsx", "py", "rs", "go", "c", "h", "md"].contains(ext) {
                return (.coreProtected, L("源码、配置或数据库文件，建议保留", "Source code, config, or database file — keep"))
            }
            return (.coreProtected, L("常规数据文件，建议核对后再处理", "Regular data file — review before removing"))
        }
    }
}

enum AppDirSlimScanner {
    static func scanChildren(of dirURL: URL, minBytes: Int64 = 262_144) -> [DrillSubNode] {
        let fm = FileManager.default
        var targetRoot = dirURL
        // Automatically unwrap single-child macOS Sandbox Container "Data" wrapper so user sees Library/Documents immediately
        let dataSub = dirURL.appendingPathComponent("Data")
        if dirURL.path.contains("/Library/Containers/"), fm.fileExists(atPath: dataSub.path) {
            if let topItems = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil),
               topItems.count <= 3 {
                targetRoot = dataSub
            }
        }

        guard let rawEntries = try? fm.contentsOfDirectory(
            at: targetRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: []
        ) else {
            return []
        }

        let filteredEntries = rawEntries.filter { $0.lastPathComponent != ".DS_Store" }
        let lock = NSLock()
        var nodes: [DrillSubNode] = []

        DispatchQueue.concurrentPerform(iterations: filteredEntries.count) { idx in
            let childURL = filteredEntries[idx]
            var st = stat()
            guard lstat(childURL.path, &st) == 0 else { return }
            let ftype = st.st_mode & S_IFMT
            if ftype == S_IFLNK { return }
            let isDir = (ftype == S_IFDIR)

            let sz = FastDiskSizer.physicalSize(of: childURL, maxDepth: 22)
            guard sz >= minBytes else { return }

            let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            let (safety, _) = AppDirSlimClassifier.classify(url: childURL, isDir: isDir)
            let dispName = (targetRoot.path != dirURL.path)
                ? "Data/" + childURL.lastPathComponent
                : childURL.lastPathComponent

            let node = DrillSubNode(
                id: childURL.path,
                name: dispName,
                url: childURL,
                isDirectory: isDir,
                sizeBytes: sz,
                modifiedAt: modDate,
                safety: safety
            )
            lock.lock()
            nodes.append(node)
            lock.unlock()
        }
        nodes.sort { $0.sizeBytes > $1.sizeBytes }
        return Array(nodes.prefix(40))
    }
}

struct DrillSubTreeView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var vm: UninstallerViewModel
    let parentPath: String
    let depth: Int

    var body: some View {
        let isLoading = vm.loadingDirPaths.contains(parentPath)
        let children = vm.childrenCache[parentPath] ?? []

        VStack(alignment: .leading, spacing: 0) {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(L("正在深度剖析子目录真实物理体积与可清理项…", "Analyzing nested folder sizes & cleanable items…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, CGFloat(28 + depth * 18))
                .padding(.vertical, 7)
            } else if children.isEmpty {
                Text(L("此目录下无大于 256 KB 的独立子项（或受系统沙盒隐私限制）", "No sub-items ≥ 256 KB (or restricted by macOS sandbox privacy)"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, CGFloat(28 + depth * 18))
                    .padding(.vertical, 6)
            } else {
                ForEach(children) { node in
                    Divider().padding(.leading, CGFloat(26 + depth * 18))
                    drillNodeRow(node)
                    if node.isDirectory && depth < 5 && vm.expandedDirPaths.contains(node.id) {
                        DrillSubTreeView(vm: vm, parentPath: node.id, depth: depth + 1)
                    }
                }
            }
        }
        .background(Color.primary.opacity(depth % 2 == 1 ? 0.018 : 0.030))
    }

    private func drillNodeRow(_ node: DrillSubNode) -> some View {
        let isExp = vm.expandedDirPaths.contains(node.id)
        let isProtected = (node.safety == .coreProtected)
        let isChecked = vm.checkedSubPaths.contains(node.id)

        return HStack(spacing: 8) {
            if isProtected {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 16)
                    .help(L("核心源码、配置或主数据库，默认锁定防止误删；若为复合目录可点击继续向下展开",
                            "Core source, config, or database locked for safety; click folder rows to drill down"))
            } else {
                Toggle(node.name, isOn: Binding(
                    get: { isChecked },
                    set: { on in vm.setSubNodeChecked(node, checked: on) }
                ))
                .labelsHidden()
                .frame(width: 16)
            }

            if node.isDirectory && depth < 5 {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExp ? 90 : 0))
                    .frame(width: 11)
            } else {
                Spacer().frame(width: 11)
            }

            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(node.safety == .coreProtected ? Color.secondary : node.safety.badgeColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(node.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Text(node.safety.badgeTitle)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(node.safety.badgeColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(node.safety.badgeColor.opacity(0.13)))
                }
                Text(node.reasonNote)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Text(ByteFmt.string(node.sizeBytes))
                .font(.system(size: 11.5, weight: node.sizeBytes >= 104_857_600 ? .semibold : .regular, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(node.sizeBytes >= 524_288_000 ? Color.orange : .secondary)
                .fixedSize()

            Button(action: { NSWorkspace.shared.selectFile(node.url.path, inFileViewerRootedAtPath: "") }) {
                Image(systemName: "folder").font(.system(size: 10.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help(L("在访达中定位", "Reveal in Finder"))
            .accessibilityLabel(L("在访达中定位", "Reveal in Finder"))
        }
        .padding(.leading, CGFloat(16 + depth * 18))
        .padding(.trailing, 14)
        .padding(.vertical, 6.5)
        .contentShape(Rectangle())
        .onTapGesture {
            if node.isDirectory && depth < 5 {
                vm.toggleExpandDirectory(node.url)
            }
        }
    }
}
