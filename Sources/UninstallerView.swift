import AppKit
import Darwin
import SwiftUI

enum FastDiskSizer {
    private static let ufDataless: UInt32 = 0x40000000

    static func physicalSize(of url: URL, maxDepth: Int = 32, permissionDenied: UnsafeMutablePointer<Bool>? = nil) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == EPERM || errno == EACCES { permissionDenied?.pointee = true }
            return 0
        }
        if (st.st_flags & ufDataless) != 0 { return 0 }
        if (st.st_mode & S_IFMT) == S_IFLNK { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR {
            return Int64(st.st_blocks) * 512
        }

        struct DevIno: Hashable {
            let dev: dev_t
            let ino: ino_t
        }
        var seenInodes = Set<DevIno>()
        seenInodes.reserveCapacity(1024)
        var total: Int64 = 0
        var stack: [(String, Int)] = [(url.path, 0)]

        while let (cur, depth) = stack.popLast() {
            if depth > maxDepth { continue }
            guard let dir = opendir(cur) else {
                if errno == EPERM || errno == EACCES { permissionDenied?.pointee = true }
                continue
            }
            defer { closedir(dir) }
            while let ent = readdir(dir) {
                let name = withUnsafePointer(to: ent.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                let child = cur + "/" + name
                var cst = stat()
                if lstat(child, &cst) != 0 {
                    if errno == EPERM || errno == EACCES { permissionDenied?.pointee = true }
                    continue
                }
                if (cst.st_flags & ufDataless) != 0 { continue }
                let ftype = cst.st_mode & S_IFMT
                if ftype == S_IFLNK { continue }
                if ftype == S_IFDIR {
                    stack.append((child, depth + 1))
                } else {
                    if cst.st_nlink > 1 {
                        if !seenInodes.insert(DevIno(dev: cst.st_dev, ino: cst.st_ino)).inserted { continue }
                    }
                    total += Int64(cst.st_blocks) * 512
                }
            }
        }
        return total
    }
}

struct AppAssociatedPath: Identifiable {
    let id: String
    let zhKind: String
    let enKind: String
    let url: URL
    let sizeBytes: Int64
    let defaultChecked: Bool
    let isSafeSlimTopDir: Bool
    let isLaunchAgent: Bool

    var kind: String { L(zhKind, enKind) }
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

struct LibraryDirIndex {
    static let exclusiveAppExts: Set<String> = [
        "pvm", "pvmz", "macvm", "vmwarevm", "vmdk", "utm",
        "vbox", "vdi", "qcow2", "ova", "fcpbundle", "imovielibrary",
        "logicx", "band"
    ]

    private static let appleSystemLibraryDirs: Set<String> = [
        "Accessibility", "Accounts", "AppleMediaServices", "Application Scripts",
        "Application Support", "Assistant", "Assistants", "Audio", "Autosave Information",
        "Biome", "Caches", "CallServices", "CloudStorage", "ColorPickers", "Colors",
        "Compositions", "Contacts", "ContainerManager", "Containers", "Cookies",
        "CoreFollowUp", "Daemon Containers", "DataDeliveryServices", "Developer",
        "Dictionaries", "DoNotDisturb", "DuetExpertCenter", "Favorites", "Finance",
        "FinanceBackup", "FontCollections", "Fonts", "FrontBoard", "GameKit",
        "Group Containers", "GroupContainersAlias", "HTTPStorages", "HomeKit",
        "IdentityServices", "Input Methods", "IntelligencePlatform", "Intents",
        "Internet Plug-Ins", "Keyboard Layouts", "KeyboardServices", "Keychains",
        "LanguageModeling", "LaunchAgents", "LaunchDaemons", "LockdownMode", "Logs",
        "Mail", "MediaAnalysis", "Messages", "Metadata", "Mobile Documents", "News",
        "PDF Services", "Passes", "PersonalizationPortrait", "Photos", "PreferencePanes",
        "Preferences", "Printers", "Private Documents", "PrivateCloudCompute", "QuickLook",
        "Receipts", "Reminders", "Safari", "SafariSafeBrowsing", "Screen Savers", "Scripts",
        "Security", "Services", "Sharing", "Shortcuts", "Sounds", "Speech", "Spelling",
        "Spotlight", "StatusKit", "Suggestions", "SystemExtensions", "Translation", "Trial",
        "UnifiedAssetFramework", "Updates", "Weather", "WebKit", "Workflows"
    ]

    let home: URL
    let lib: URL
    let darwinCacheRoot: URL?
    let entriesByDir: [String: [URL]]
    let vendorSubdirs: [URL]
    let exclusivePackagesByExt: [String: [URL]]

    static func build(home: URL) -> LibraryDirIndex {
        let fm = FileManager.default
        let lib = home.appendingPathComponent("Library")
        let relDirs = [
            "Application Support", "Caches", "Containers", "Group Containers",
            "Daemon Containers", "Logs", "Preferences", "Saved Application State",
            "HTTPStorages", "WebKit", "Cookies", "Application Scripts", "LaunchAgents"
        ]
        var map: [String: [URL]] = [:]
        for rel in relDirs {
            let dir = lib.appendingPathComponent(rel)
            map[rel] = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        }
        map["/Library/LaunchAgents"] = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Library/LaunchAgents"), includingPropertiesForKeys: nil)) ?? []
        map["/Library/LaunchDaemons"] = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Library/LaunchDaemons"), includingPropertiesForKeys: nil)) ?? []
        map["/Library/Application Support"] = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Library/Application Support"), includingPropertiesForKeys: nil)) ?? []

        // Top-level non-Apple vendor dirs in ~/Library & /Library (e.g. ~/Library/Parallels, /Library/Parallels, ~/Library/com.tencent.meeting)
        let topUserLib = ((try? fm.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil)) ?? []).filter { u in
            let n = u.lastPathComponent
            return !n.hasPrefix(".") && !n.hasPrefix("com.apple.") && !appleSystemLibraryDirs.contains(n)
        }
        map["TOP_USER_LIBRARY"] = topUserLib

        let sysLib = URL(fileURLWithPath: "/Library")
        let topSysLib = ((try? fm.contentsOfDirectory(at: sysLib, includingPropertiesForKeys: nil)) ?? []).filter { u in
            let n = u.lastPathComponent
            return !n.hasPrefix(".") && !n.hasPrefix("Apple") && !appleSystemLibraryDirs.contains(n)
        }
        map["TOP_SYS_LIBRARY"] = topSysLib

        var dcURL: URL? = nil
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 {
            let dcPath = String(cString: buf)
            dcURL = URL(fileURLWithPath: dcPath)
            map["DARWIN_CACHE"] = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dcPath), includingPropertiesForKeys: nil)) ?? []
        }

        var vSubs: [URL] = []
        for parentRel in ["Application Support", "Caches"] {
            for d1 in map[parentRel] ?? [] {
                let n = d1.lastPathComponent
                if ["Google", "Citro Labs", "Microsoft", "BraveSoftware", "Mozilla", "JetBrains", "Adobe", "Netease"].contains(n) {
                    if let subList = try? fm.contentsOfDirectory(at: d1, includingPropertiesForKeys: nil) {
                        vSubs.append(contentsOf: subList)
                    }
                }
            }
        }

        // Shallow 2-level index for VM disk images (.pvm, .vmwarevm, .utm, .vdi, .vbox) & media vaults
        var pkgByExt: [String: [URL]] = [:]
        var seenPkg: Set<String> = []
        let scanRoots: [(URL, Int)] = [
            (home.appendingPathComponent("Parallels"), 2),
            (URL(fileURLWithPath: "/Users/Shared/Parallels"), 2),
            (home.appendingPathComponent("Virtual Machines.localized"), 2),
            (home.appendingPathComponent("VirtualBox VMs"), 2),
            (home.appendingPathComponent("Documents"), 2),
            (home.appendingPathComponent("Downloads"), 2),
            (home.appendingPathComponent("Desktop"), 2),
            (home.appendingPathComponent("Movies"), 1)
        ]
        for (root, maxD) in scanRoots where fm.fileExists(atPath: root.path) {
            guard let lvl1 = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for u1 in lvl1 where !u1.lastPathComponent.hasPrefix(".") {
                let ext1 = u1.pathExtension.lowercased()
                if exclusiveAppExts.contains(ext1) {
                    if seenPkg.insert(u1.path).inserted { pkgByExt[ext1, default: []].append(u1) }
                    continue
                }
                if maxD >= 2, ((try? u1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false),
                   let lvl2 = try? fm.contentsOfDirectory(at: u1, includingPropertiesForKeys: nil) {
                    for u2 in lvl2 where !u2.lastPathComponent.hasPrefix(".") {
                        let ext2 = u2.pathExtension.lowercased()
                        if exclusiveAppExts.contains(ext2), seenPkg.insert(u2.path).inserted {
                            pkgByExt[ext2, default: []].append(u2)
                        }
                    }
                }
            }
        }

        return LibraryDirIndex(
            home: home, lib: lib, darwinCacheRoot: dcURL,
            entriesByDir: map, vendorSubdirs: vSubs, exclusivePackagesByExt: pkgByExt
        )
    }
}

enum UninstallerConfirmAction: Identifiable {
    case uninstall(InstalledAppBundle)
    case slim(InstalledAppBundle)

    var id: String {
        switch self {
        case .uninstall(let app): return "uninstall:\(app.id)"
        case .slim(let app): return "slim:\(app.id)"
        }
    }
}

final class UninstallerViewModel: ObservableObject {
    @Published var apps: [InstalledAppBundle] = []
    @Published var searchText: String = ""
    @Published var selectedAppId: String? = nil
    @Published var checkedRemnantPaths: Set<String> = []
    @Published var expandedDirPaths: Set<String> = []
    @Published var childrenCache: [String: [DrillSubNode]] = [:]
    @Published var loadingDirPaths: Set<String> = []
    @Published var checkedSubPaths: Set<String> = []
    @Published var checkedSubSizes: [String: Int64] = [:]
    @Published var isAutoSlimScanning: Bool = false
    @Published var isScanning: Bool = false
    @Published var isRemoving: Bool = false
    @Published var needsFullDiskAccess: Bool = false
    @Published var statusBanner: String? = nil
    @Published var statusBannerIsError: Bool = false
    @Published var statusBannerShowAppMgmtButton: Bool = false
    @Published var statusBannerRevealURL: URL? = nil
    @Published var confirmAction: UninstallerConfirmAction? = nil

    var totalAllRemnantsBytes: Int64 {
        var seen: Set<String> = []
        var sum: Int64 = 0
        for app in apps {
            for p in app.associatedPaths where seen.insert(p.id).inserted {
                sum += p.sizeBytes
            }
        }
        return sum
    }

    var totalAllAppsBytes: Int64 {
        let bundlesSum = apps.reduce(Int64(0)) { $0 + $1.appSizeBytes }
        return bundlesSum + totalAllRemnantsBytes
    }

    var filteredApps: [InstalledAppBundle] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) || $0.bundleId.lowercased().contains(q) }
    }

    var selectedApp: InstalledAppBundle? {
        if let sid = selectedAppId, let found = apps.first(where: { $0.id == sid }) { return found }
        return filteredApps.first
    }

    func selectApp(_ app: InstalledAppBundle, preserveBanner: Bool = false) {
        selectedAppId = app.id
        checkedRemnantPaths = Set(app.associatedPaths.filter { $0.defaultChecked }.map { $0.id })
        checkedSubPaths = []
        checkedSubSizes = [:]
        expandedDirPaths = []
        if !preserveBanner {
            statusBanner = nil
            statusBannerIsError = false
            statusBannerShowAppMgmtButton = false
            statusBannerRevealURL = nil
        }
    }

    func selectedCleanTotalBytes(for app: InstalledAppBundle) -> Int64 {
        let topChecked = app.associatedPaths.filter { checkedRemnantPaths.contains($0.id) }
        var sum = topChecked.reduce(Int64(0)) { $0 + $1.sizeBytes }
        for sp in checkedSubPaths {
            let coveredByTop = topChecked.contains { sp.hasPrefix($0.id + "/") || sp == $0.id }
            let coveredByAncestorSub = checkedSubPaths.contains { $0 != sp && sp.hasPrefix($0 + "/") }
            if !coveredByTop && !coveredByAncestorSub {
                sum += (checkedSubSizes[sp] ?? 0)
            }
        }
        return sum
    }

    func isDirectoryURL(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    func toggleExpandDirectory(_ url: URL) {
        let path = url.path
        if expandedDirPaths.contains(path) {
            expandedDirPaths.remove(path)
            return
        }
        expandedDirPaths.insert(path)
        guard childrenCache[path] == nil && !loadingDirPaths.contains(path) else { return }
        loadingDirPaths.insert(path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let nodes = AppDirSlimScanner.scanChildren(of: url)
            DispatchQueue.main.async {
                self?.childrenCache[path] = nodes
                self?.loadingDirPaths.remove(path)
            }
        }
    }

    func setSubNodeChecked(_ node: DrillSubNode, checked: Bool) {
        if checked {
            checkedSubPaths.insert(node.id)
            checkedSubSizes[node.id] = node.sizeBytes
            // Uncheck any ancestor full directory so only the chosen sub-item is cleaned
            for rem in Array(checkedRemnantPaths) where node.id.hasPrefix(rem + "/") {
                checkedRemnantPaths.remove(rem)
            }
            for anc in Array(checkedSubPaths) where anc != node.id && node.id.hasPrefix(anc + "/") {
                checkedSubPaths.remove(anc)
            }
        } else {
            checkedSubPaths.remove(node.id)
        }
    }

    func autoDiscoverSafeSlimItems(for app: InstalledAppBundle) {
        guard !isAutoSlimScanning else { return }
        isAutoSlimScanning = true
        statusBanner = nil
        statusBannerIsError = false
        statusBannerShowAppMgmtButton = false
        statusBannerRevealURL = nil
        let targets = app.associatedPaths.filter { $0.sizeBytes >= 5_242_880 && isDirectoryURL($0.url) }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var newCache: [String: [DrillSubNode]] = [:]
            var toExpand: Set<String> = []
            var autoSubChecked: Set<String> = []
            var autoSubSizes: [String: Int64] = [:]

            func drill(_ dirURL: URL, depth: Int, ancestors: [String]) {
                let p = dirURL.path
                let children = AppDirSlimScanner.scanChildren(of: dirURL, minBytes: 524_288)
                newCache[p] = children
                for child in children {
                    if child.safety.autoSlimEligible {
                        autoSubChecked.insert(child.id)
                        autoSubSizes[child.id] = child.sizeBytes
                        for a in ancestors + [p] { toExpand.insert(a) }
                    } else if child.isDirectory && depth < 3 && child.sizeBytes >= 10_485_760 && child.name != ".git" && child.name != "node_modules" {
                        drill(child.url, depth: depth + 1, ancestors: ancestors + [p])
                    }
                }
            }

            for rem in targets {
                drill(rem.url, depth: 1, ancestors: [])
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                for (k, v) in newCache { self.childrenCache[k] = v }
                self.expandedDirPaths.formUnion(toExpand)
                // Switch from whole-folder selection to granular safe sub-item selection!
                self.checkedRemnantPaths = Set(
                    app.associatedPaths
                        .filter { $0.isSafeSlimTopDir }
                        .filter { rem in !autoSubChecked.contains(where: { $0.hasPrefix(rem.id + "/") }) }
                        .map { $0.id }
                )
                self.checkedSubPaths = autoSubChecked
                self.checkedSubSizes.merge(autoSubSizes) { _, new in new }
                self.isAutoSlimScanning = false

                let totalSlim = self.selectedCleanTotalBytes(for: app)
                let totalCount = self.checkedRemnantPaths.count + self.checkedSubPaths.count
                if totalCount > 0 {
                    self.statusBanner = L("已自动展开并勾选 \(totalCount) 处可安全瘦身缓存/构建产物（预计释放 \(ByteFmt.string(totalSlim))，源码与核心数据均受保护）",
                                          "Auto-selected \(totalCount) safe caches & build outputs (est. \(ByteFmt.string(totalSlim)) — core data & source code protected)")
                } else {
                    self.statusBanner = L("未发现明显冗余缓存或构建产物，可点击各目录左侧箭头手动逐级展开检查",
                                          "No obvious redundant caches found — click folder arrows to inspect manually")
                }
            }
        }
    }

    func scanInstalledApps(preserveBanner: Bool = false) {
        guard !isScanning else { return }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let fm = FileManager.default
            let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
            var appURLs: [URL] = []
            var seenAppPaths: Set<String> = []

            for root in roots where fm.fileExists(atPath: root.path) {
                guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
                for url in items {
                    if url.pathExtension == "app" {
                        if ["内存守护.app", "Memory Guard.app", "储存空间.app"].contains(url.lastPathComponent) { continue }
                        if seenAppPaths.insert(url.path).inserted { appURLs.append(url) }
                    } else if url.lastPathComponent != "Utilities",
                              ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false),
                              let nested = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                        for nurl in nested where nurl.pathExtension == "app" {
                            if seenAppPaths.insert(nurl.path).inserted { appURLs.append(nurl) }
                        }
                    }
                }
            }

            struct PendingAppMeta {
                let url: URL
                let disp: String
                let bid: String
                let ver: String
                let appSize: Int64
                let assoc: [AppAssociatedPath]
            }

            let index = LibraryDirIndex.build(home: home)
            let lock = NSLock()
            var metas: [PendingAppMeta] = []
            var anyDenied = false

            DispatchQueue.concurrentPerform(iterations: appURLs.count) { idx in
                let url = appURLs[idx]
                let plistURL = url.appendingPathComponent("Contents/Info.plist")
                let dict = NSDictionary(contentsOf: plistURL) as? [String: Any]
                let bid = (dict?["CFBundleIdentifier"] as? String) ?? ""
                let fileBase = url.deletingPathExtension().lastPathComponent
                let localizedDisp = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                let disp = (dict?["CFBundleDisplayName"] as? String)
                    ?? (localizedDisp.isEmpty ? nil : localizedDisp)
                    ?? (dict?["CFBundleName"] as? String)
                    ?? fileBase
                let ver = (dict?["CFBundleShortVersionString"] as? String) ?? "1.0"

                var localDenied = false
                let appSize = FastDiskSizer.physicalSize(of: url, maxDepth: 24, permissionDenied: &localDenied)
                let declaredExts = Self.extractDeclaredPackageExtensions(from: dict)
                let assoc = Self.resolveDeepAssociations(
                    fileBase: fileBase, displayName: disp, localizedName: localizedDisp,
                    bundleId: bid, declaredExts: declaredExts, index: index, denied: &localDenied
                )

                let meta = PendingAppMeta(url: url, disp: disp, bid: bid, ver: ver, appSize: appSize, assoc: assoc)
                lock.lock()
                metas.append(meta)
                if localDenied { anyDenied = true }
                lock.unlock()
            }

            DispatchQueue.main.async {
                var found: [InstalledAppBundle] = metas.map { m in
                    let ic = NSWorkspace.shared.icon(forFile: m.url.path)
                    ic.size = NSSize(width: 36, height: 36)
                    return InstalledAppBundle(
                        id: m.url.path, name: m.disp, bundleId: m.bid, version: m.ver,
                        appURL: m.url, icon: ic, appSizeBytes: m.appSize, associatedPaths: m.assoc
                    )
                }
                found.sort { $0.totalFootprintBytes > $1.totalFootprintBytes }
                self?.apps = found
                self?.needsFullDiskAccess = anyDenied
                if let cur = self?.selectedAppId, let match = found.first(where: { $0.id == cur }) {
                    self?.selectApp(match, preserveBanner: preserveBanner)
                } else if let first = found.first {
                    self?.selectApp(first, preserveBanner: preserveBanner)
                }
                self?.isScanning = false
            }
        }
    }
}

extension UninstallerViewModel {
    private static func norm(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
    }

    static func extractDeclaredPackageExtensions(from plist: [String: Any]?) -> Set<String> {
        guard let plist = plist else { return [] }
        var exts: Set<String> = []
        if let docTypes = plist["CFBundleDocumentTypes"] as? [[String: Any]] {
            for dt in docTypes {
                if let arr = dt["CFBundleTypeExtensions"] as? [String] {
                    for e in arr {
                        let low = e.lowercased()
                        if LibraryDirIndex.exclusiveAppExts.contains(low) { exts.insert(low) }
                    }
                }
            }
        }
        for utKey in ["UTExportedTypeDeclarations", "UTImportedTypeDeclarations"] {
            if let decls = plist[utKey] as? [[String: Any]] {
                for d in decls {
                    if let spec = d["UTTypeTagSpecification"] as? [String: Any] {
                        if let arr = spec["public.filename-extension"] as? [String] {
                            for e in arr {
                                let low = e.lowercased()
                                if LibraryDirIndex.exclusiveAppExts.contains(low) { exts.insert(low) }
                            }
                        } else if let single = spec["public.filename-extension"] as? String {
                            let low = single.lowercased()
                            if LibraryDirIndex.exclusiveAppExts.contains(low) { exts.insert(low) }
                        }
                    }
                }
            }
        }
        return exts
    }

    static func resolveDeepAssociations(
        fileBase: String, displayName: String, localizedName: String,
        bundleId: String, declaredExts: Set<String>, index: LibraryDirIndex, denied: inout Bool
    ) -> [AppAssociatedPath] {
        let fm = FileManager.default
        var results: [AppAssociatedPath] = []
        var seen: Set<String> = []

        func add(_ url: URL, zh: String, en: String, defaultChecked: Bool = true, isSafeSlim: Bool = false, isAgent: Bool = false) {
            let p = url.path
            guard !seen.contains(p), fm.fileExists(atPath: p) else { return }
            seen.insert(p)
            let sz = FastDiskSizer.physicalSize(of: url, maxDepth: 28, permissionDenied: &denied)
            results.append(AppAssociatedPath(
                id: p, zhKind: zh, enKind: en, url: url, sizeBytes: sz,
                defaultChecked: defaultChecked, isSafeSlimTopDir: isSafeSlim, isLaunchAgent: isAgent
            ))
        }

        let bidLow = bundleId.lowercased()
        let genericBids: Set<String> = ["", "com.github.electron", "org.chromium.chromium", "com.electron.app"]
        let validBid = !genericBids.contains(bidLow)

        var rawNames = Set([fileBase, displayName, localizedName].filter { !$0.isEmpty })
        let baseNorm = norm(fileBase)
        if baseNorm == "wechatwebdevtools" { rawNames.insert("微信开发者工具") }
        if baseNorm.contains("t3code") { rawNames.insert("t3code-v2") }
        if baseNorm == "alimail" { rawNames.insert("alimail-standard") }
        if baseNorm.contains("cocos") { rawNames.insert("CocosCreator") }
        if baseNorm == "googlechrome" { rawNames.insert("Chrome") }

        let normNames = Set(rawNames.map { norm($0) }.filter { $0.count >= 3 })
        let bidParts = validBid ? bidLow.split(separator: ".").map(String.init) : []
        let vendorToken = bidParts.count >= 2 ? norm(bidParts[1]) : ""
        let productToken = bidParts.count >= 3 ? norm(bidParts[2]) : ""
        let bidPrefix3 = bidParts.count >= 3 ? bidParts.prefix(3).joined(separator: ".") : bidLow

        let dirSpecs: [(String, String, String, Bool, Bool)] = [
            ("Application Support", "应用支持数据", "Application Support", false, false),
            ("Containers", "沙盒容器数据", "Sandbox Container", false, false),
            ("Group Containers", "共享组容器", "Group Container", false, false),
            ("Daemon Containers", "后台守护容器", "Daemon Container", false, false),
            ("Caches", "应用缓存", "App Caches", true, false),
            ("DARWIN_CACHE", "系统底层编译/运行缓存", "Darwin Runtime Cache", true, false),
            ("WebKit", "WebKit 网页存储", "WebKit Storage", true, false),
            ("HTTPStorages", "网络会话存储", "HTTP Session Storage", false, false),
            ("Logs", "运行诊断日志", "Diagnostic Logs", true, false),
            ("Saved Application State", "窗口恢复状态", "Saved Window State", true, false),
            ("Preferences", "偏好配置文件", "Preferences (.plist)", false, false),
            ("Cookies", "Cookies 存储", "Cookies Storage", false, false),
            ("Application Scripts", "应用脚本", "Application Scripts", false, false),
            ("LaunchAgents", "用户级自启动项", "User LaunchAgent", false, true),
            ("TOP_USER_LIBRARY", "独立厂商资源目录", "Vendor Library Folder", false, false),
            ("/Library/Application Support", "系统级应用数据", "System App Support", false, false),
            ("TOP_SYS_LIBRARY", "系统级厂商支持目录", "System Vendor Folder", false, false),
            ("/Library/LaunchAgents", "系统级自启动代理", "System LaunchAgent", false, true),
            ("/Library/LaunchDaemons", "系统级后台服务", "System LaunchDaemon", false, true)
        ]

        let isProtectedWorkspaceApp = (baseNorm == "orca")
        let nonGenericVendor = !vendorToken.isEmpty && vendorToken.count >= 5
            && !["apple", "github", "electron", "chromium", "google", "microsoft", "tencent"].contains(vendorToken)

        for (dirKey, zhLabel, enLabel, safeSlim, isAgent) in dirSpecs {
            for entry in index.entriesByDir[dirKey] ?? [] {
                let ename = entry.lastPathComponent
                let elow = ename.lowercased()
                let enorm = norm(ename.replacingOccurrences(of: ".plist", with: "").replacingOccurrences(of: ".savedState", with: "").replacingOccurrences(of: ".binarycookies", with: ""))

                var matched = false
                if validBid {
                    if elow == bidLow || elow.hasPrefix(bidLow + ".") || elow.hasPrefix(bidLow + "+") || elow.contains("." + bidLow) {
                        matched = true
                    } else if bidPrefix3.count >= 8 && (elow == bidPrefix3 || elow.hasPrefix(bidPrefix3 + ".")) {
                        matched = true
                    }
                }
                if !matched && normNames.contains(enorm) {
                    matched = true
                }
                if !matched && (dirKey == "TOP_USER_LIBRARY" || dirKey == "TOP_SYS_LIBRARY" || dirKey == "Application Support" || dirKey == "/Library/Application Support") {
                    if nonGenericVendor && enorm == vendorToken {
                        matched = true
                    }
                }
                if !matched && dirKey == "Group Containers" {
                    if bidLow == "com.tencent.weworkmac" && (elow.contains("weworkmac") || elow.contains("wecomagent")) { matched = true }
                    if productToken.count >= 5 && enorm.contains(productToken) && (vendorToken.isEmpty || vendorToken == "apple" ? false : true) { matched = true }
                }
                if !matched && bidLow == "com.bot.pc.doubao" && elow.contains("doubao") {
                    matched = true
                }
                if matched {
                    let defCheck = !isProtectedWorkspaceApp && !dirKey.hasPrefix("/Library/Launch")
                    add(entry, zh: zhLabel, en: enLabel, defaultChecked: defCheck, isSafeSlim: safeSlim, isAgent: isAgent)
                }
            }
        }

        for vsub in index.vendorSubdirs {
            let parentNorm = norm(vsub.deletingLastPathComponent().lastPathComponent)
            let childNorm = norm(vsub.lastPathComponent)
            if normNames.contains(childNorm) || (!vendorToken.isEmpty && vendorToken != "apple" && parentNorm == vendorToken && (!productToken.isEmpty && childNorm.contains(productToken))) {
                let isCache = vsub.path.contains("/Library/Caches/")
                add(vsub, zh: isCache ? "厂商级应用缓存" : "厂商级应用数据", en: isCache ? "Vendor App Cache" : "Vendor App Data", defaultChecked: !isProtectedWorkspaceApp, isSafeSlim: isCache)
            }
        }

        let home = index.home
        let workspaceMap: [(String, [URL], String, String)] = [
            ("hermes", [home.appendingPathComponent(".hermes")], "Hermes 本地运行时与技能工作区（默认保护）", "Hermes Runtime & Skills Workspace (Protected)"),
            ("antigravity", [home.appendingPathComponent(".gemini/antigravity"), home.appendingPathComponent(".gemini/antigravity-cli")], "Antigravity 本地会话与 CLI 数据（默认保护）", "Antigravity Sessions & CLI Data (Protected)"),
            ("codex", [home.appendingPathComponent(".codex"), home.appendingPathComponent(".cache/codex-runtimes"), home.appendingPathComponent(".cache/codex-official-cli")], "Codex 会话数据库与运行时（默认保护）", "Codex Session DB & Runtime (Protected)"),
            ("chatgpt", [home.appendingPathComponent(".codex")], "关联本地 Codex 工作区（默认保护）", "Linked Local Codex Workspace (Protected)"),
            ("qwenworkcn", [home.appendingPathComponent(".qwenworkcn")], "千问工作台本地空间（默认保护）", "QwenWork Local Workspace (Protected)"),
            ("qoderworkcn", [home.appendingPathComponent(".qoderworkcn")], "QoderWork CN 本地空间（默认保护）", "QoderWork CN Workspace (Protected)"),
            ("qoderwork", [home.appendingPathComponent(".qoderwork")], "QoderWork 本地空间（默认保护）", "QoderWork Workspace (Protected)"),
            ("claude", [home.appendingPathComponent(".claude")], "Claude 本地配置与历史（默认保护）", "Claude Local Config & History (Protected)"),
            ("orca", [home.appendingPathComponent("orca"), home.appendingPathComponent(".cache/orca-node-runtime")], "Orca 核心源码与运行时（受保护，默认不勾选）", "Orca Core Source & Runtime (Protected)"),
            ("parallelsdesktop", [home.appendingPathComponent("Applications (Parallels)")], "Parallels 虚拟机快捷应用包", "Parallels VM App Shortcuts"),
            ("cocosdashboard", [home.appendingPathComponent(".Cocos"), home.appendingPathComponent("Cocos")], "Cocos 引擎与本地组件仓库（默认保护）", "Cocos Engine & Components (Protected)"),
            ("cocoscreator", [home.appendingPathComponent(".Cocos"), home.appendingPathComponent("Cocos")], "Cocos 引擎与本地组件仓库（默认保护）", "Cocos Engine & Components (Protected)"),
            ("ollama", [home.appendingPathComponent(".ollama"), home.appendingPathComponent("ollama")], "Ollama 本地大模型权重仓库（默认保护）", "Ollama Local LLM Weights (Protected)"),
            ("lmstudio", [home.appendingPathComponent(".lmstudio"), home.appendingPathComponent(".cache/lm-studio")], "LM Studio 本地大模型权重仓库（默认保护）", "LM Studio Local LLM Weights (Protected)"),
            ("orbstack", [home.appendingPathComponent("OrbStack"), home.appendingPathComponent(".orbstack")], "OrbStack 容器与虚拟机镜像（默认保护）", "OrbStack Containers & VM Images (Protected)"),
            ("docker", [home.appendingPathComponent(".docker")], "Docker 本地配置与镜像缓存（默认保护）", "Docker Config & Image Cache (Protected)"),
            ("androidstudio", [home.appendingPathComponent("Library/Android"), home.appendingPathComponent(".android"), home.appendingPathComponent(".gradle"), home.appendingPathComponent("AndroidStudioProjects")], "Android SDK、模拟器镜像与构建缓存（默认保护）", "Android SDK, Emulators & Gradle (Protected)"),
            ("xcode", [home.appendingPathComponent("Library/Developer/Xcode"), home.appendingPathComponent("Library/Developer/CoreSimulator")], "Xcode 编译产物与 iOS 模拟器镜像（默认保护）", "Xcode DerivedData & Simulators (Protected)"),
            ("wechatwebdevtools", [home.appendingPathComponent("WeChatProjects")], "微信开发者工具本地项目区（默认保护）", "WeChat DevTools Projects (Protected)"),
            ("doubao", [home.appendingPathComponent("Doubao")], "豆包本地下载与工作目录（默认保护）", "Doubao Downloads & Workspace (Protected)")
        ]
        for (key, urls, zhL, enL) in workspaceMap where baseNorm == key || (key == "codex" && baseNorm.hasPrefix("codex")) || (key == "parallelsdesktop" && bidLow.hasPrefix("com.parallels.")) {
            let defChk = (key == "parallelsdesktop")
            for u in urls { add(u, zh: zhL, en: enL, defaultChecked: defChk) }
        }

        // Associate exclusive Virtual Machine disk images (.pvm, .vmwarevm, .utm, .vdi, .vbox) & dedicated media vaults!
        var ownedExts = declaredExts
        if bidLow.hasPrefix("com.parallels.") || baseNorm.contains("parallels") {
            ownedExts.formUnion(["pvm", "pvmz", "macvm"])
        } else if bidLow.hasPrefix("com.vmware.") || baseNorm.contains("vmware") {
            ownedExts.formUnion(["vmwarevm", "vmdk", "ova"])
        } else if bidLow.contains("utmapp") || baseNorm == "utm" {
            ownedExts.formUnion(["utm", "qcow2"])
        } else if bidLow.contains("virtualbox") || baseNorm.contains("virtualbox") {
            ownedExts.formUnion(["vbox", "vdi", "ova"])
        } else if bidLow == "com.apple.finalcut" {
            ownedExts.insert("fcpbundle")
        } else if bidLow == "com.apple.imovieapp" {
            ownedExts.insert("imovielibrary")
        } else if bidLow.hasPrefix("com.apple.logic") {
            ownedExts.insert("logicx")
        } else if bidLow.hasPrefix("com.apple.garageband") {
            ownedExts.insert("band")
        }

        let vmExts: Set<String> = ["pvm", "pvmz", "macvm", "hdd", "vmwarevm", "vmdk", "utm", "vbox", "vdi", "qcow2", "ova"]
        for ext in ownedExts {
            for pkgURL in index.exclusivePackagesByExt[ext] ?? [] {
                let isVM = vmExts.contains(ext)
                let zhT = isVM ? "虚拟机镜像文件 · \(pkgURL.lastPathComponent)" : "专属工程资源库 · \(pkgURL.lastPathComponent)"
                let enT = isVM ? "VM Disk Image · \(pkgURL.lastPathComponent)" : "Project Vault · \(pkgURL.lastPathComponent)"
                add(pkgURL, zh: zhT, en: enT, defaultChecked: false)
            }
        }

        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func moveItemToTrashWithFallback(_ url: URL) -> (Bool, String?) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return (true, nil)
        }
        do {
            try fm.trashItem(at: url, resultingItemURL: nil)
            if !fm.fileExists(atPath: url.path) {
                return (true, nil)
            }
        } catch let fmError {
            var recycleError: Error?
            let sema = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                NSWorkspace.shared.recycle([url]) { _, err in
                    recycleError = err
                    sema.signal()
                }
            }
            let waitResult = sema.wait(timeout: .now() + 45)
            if !fm.fileExists(atPath: url.path) {
                return (true, nil)
            }
            if waitResult == .timedOut {
                return (false, L("系统移入废纸篓确认超时", "Timed out waiting for system Trash confirmation"))
            }
            return (false, recycleError?.localizedDescription ?? fmError.localizedDescription)
        }
        return (false, L("系统阻止移除该文件", "System prevented removing this item"))
    }

    func performRemoval(app: InstalledAppBundle, includeAppBundle: Bool, onComplete: @escaping () -> Void) {
        guard !isRemoving else { return }
        isRemoving = true
        statusBanner = nil
        statusBannerIsError = false
        statusBannerShowAppMgmtButton = false
        statusBannerRevealURL = nil

        let selectedAssoc = app.associatedPaths.filter { checkedRemnantPaths.contains($0.id) }
        let sortedSubs = Array(checkedSubPaths).sorted()
        let subSizesSnapshot = checkedSubSizes
        let shouldTerminateRunning = includeAppBundle && !app.bundleId.isEmpty && app.bundleId.lowercased() != "com.github.electron"
        let runningApps = shouldTerminateRunning
            ? NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId)
            : []
        for r in runningApps {
            _ = r.terminate()
        }
        let uid = getuid()
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if shouldTerminateRunning && !runningApps.isEmpty {
                for _ in 0..<12 {
                    let stillRunning = runningApps.contains { !$0.isTerminated }
                    if !stillRunning { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }

            for item in selectedAssoc where item.isLaunchAgent && !item.url.path.hasPrefix("/Library/") {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                proc.arguments = ["bootout", "gui/\(uid)", item.url.path]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
                proc.waitUntilExit()
            }

            var movedCount = 0
            var movedBytes: Int64 = 0
            var assocFailedCount = 0
            var firstAssocError: String? = nil

            for item in selectedAssoc {
                let p = item.url.path
                if p == "\(home)/orca" || p.hasPrefix("\(home)/orca/") { continue }
                let (ok, errMsg) = Self.moveItemToTrashWithFallback(item.url)
                if ok {
                    movedCount += 1
                    movedBytes += item.sizeBytes
                } else {
                    assocFailedCount += 1
                    if firstAssocError == nil { firstAssocError = errMsg }
                }
            }

            var trashedSubRoots: [String] = selectedAssoc.map { $0.id }
            for sp in sortedSubs {
                if sp == "\(home)/orca" || sp.hasPrefix("\(home)/orca/") { continue }
                if trashedSubRoots.contains(where: { sp == $0 || sp.hasPrefix($0 + "/") }) { continue }
                let u = URL(fileURLWithPath: sp)
                let (ok, errMsg) = Self.moveItemToTrashWithFallback(u)
                if ok {
                    movedCount += 1
                    movedBytes += (subSizesSnapshot[sp] ?? 0)
                    trashedSubRoots.append(sp)
                } else {
                    assocFailedCount += 1
                    if firstAssocError == nil { firstAssocError = errMsg }
                }
            }

            var appBundleRemoved = !includeAppBundle
            var appBundleError: String? = nil
            if includeAppBundle {
                let (ok, errMsg) = Self.moveItemToTrashWithFallback(app.appURL)
                appBundleRemoved = ok
                appBundleError = errMsg
                if ok {
                    movedCount += 1
                    movedBytes += app.appSizeBytes
                }
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRemoving = false
                self.childrenCache.removeAll()
                self.checkedSubPaths.removeAll()

                if includeAppBundle && !appBundleRemoved {
                    let reason = appBundleError ?? L("权限不足或文件正被系统保护", "Insufficient permissions or protected by macOS")
                    self.statusBannerIsError = true
                    self.statusBannerShowAppMgmtButton = true
                    self.statusBannerRevealURL = app.appURL
                    self.statusBanner = L(
                        "未能卸载主程序包「\(app.name)」（\(reason)）。macOS 13+ 除「完全磁盘访问」外，还需在「系统设置 → 隐私与安全性 → 应用管理」中勾选「内存守护」，或直接点击右侧定位到访达后拖入废纸篓。",
                        "Could not move \"\(app.name)\" to Trash (\(reason)). On macOS 13+, besides Full Disk Access, enable Memory Guard in System Settings → Privacy & Security → App Management, or reveal in Finder to drag it to Trash."
                    )
                } else if !includeAppBundle && movedCount == 0 && assocFailedCount > 0 {
                    let reason = firstAssocError ?? L("权限不足或文件正被占用", "Insufficient permissions or item in use")
                    self.statusBannerIsError = true
                    self.statusBannerShowAppMgmtButton = true
                    self.statusBannerRevealURL = app.appURL
                    self.statusBanner = L(
                        "未能清理所选关联项（\(assocFailedCount) 项失败：\(reason)）。请确认「应用管理」与「完全磁盘访问」权限均已开启。",
                        "Failed to move \(assocFailedCount) selected item(s) to Trash (\(reason)). Check App Management and Full Disk Access permissions."
                    )
                } else {
                    self.statusBannerIsError = false
                    self.statusBannerShowAppMgmtButton = false
                    self.statusBannerRevealURL = nil
                    let skipSuffix = assocFailedCount > 0
                        ? L("，另有 \(assocFailedCount) 项因权限限制已跳过", "; \(assocFailedCount) item(s) skipped due to permissions")
                        : ""
                    self.statusBanner = includeAppBundle
                        ? L("已将「\(app.name)」及 \(max(0, movedCount - 1)) 项关联数据移至废纸篓（共 \(ByteFmt.string(movedBytes))\(skipSuffix)）",
                            "Moved \"\(app.name)\" and \(max(0, movedCount - 1)) associated items to Trash (\(ByteFmt.string(movedBytes))\(skipSuffix))")
                        : L("已安全清理「\(app.name)」勾选的 \(movedCount) 项冗余/关联子项至废纸篓（释放 \(ByteFmt.string(movedBytes))\(skipSuffix)）",
                            "Moved \(movedCount) selected items for \"\(app.name)\" to Trash (\(ByteFmt.string(movedBytes)) freed\(skipSuffix))")
                }

                onComplete()
                self.scanInstalledApps(preserveBanner: true)
            }
        }
    }
}

struct AppUninstallerView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @StateObject private var vm = UninstallerViewModel()
    @ObservedObject var historyVM: HistoryViewModel
    @AppStorage("mg_hide_fda_inline_tip") private var hideFDATip: Bool = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L("搜索已安装应用…", "Search installed apps…"), text: $vm.searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !vm.searchText.isEmpty {
                            Button(action: { vm.searchText = "" }) {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("清空搜索", "Clear search"))
                        }
                        Button(action: { vm.scanInstalledApps() }) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isScanning)
                        .help(L("重新深度扫描所有应用与关联目录", "Rescan all installed apps & associated folders"))
                        .accessibilityLabel(L("重新扫描", "Rescan"))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))

                    if !vm.apps.isEmpty {
                        HStack {
                            Text(L("共 \(vm.apps.count) 款 · 关联 \(ByteFmt.compact(vm.totalAllRemnantsBytes))",
                                   "\(vm.apps.count) apps · Assoc \(ByteFmt.compact(vm.totalAllRemnantsBytes))"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(L("总计 \(ByteFmt.compact(vm.totalAllAppsBytes))", "Total \(ByteFmt.compact(vm.totalAllAppsBytes))"))
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 2)
                    }
                }
                .padding(12)

                Divider()

                if vm.isScanning {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(L("正在全链路检索关联目录与工作区…", "Scanning app bundles, containers & workspaces…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(vm.filteredApps) { app in
                                let sel = (vm.selectedApp?.id == app.id)
                                let heavy = app.totalFootprintBytes >= 1_073_741_824
                                HStack(spacing: 10) {
                                    Image(nsImage: app.icon).resizable().frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name)
                                            .font(.system(size: 12.5, weight: sel ? .semibold : .medium))
                                            .lineLimit(1)
                                        Text(L("本体 \(ByteFmt.compact(app.appSizeBytes)) · 关联 \(ByteFmt.compact(app.associatedTotalBytes))",
                                               "App \(ByteFmt.compact(app.appSizeBytes)) · Data \(ByteFmt.compact(app.associatedTotalBytes))"))
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(ByteFmt.compact(app.totalFootprintBytes))
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(heavy ? Color.orange : .secondary)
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
            .frame(width: 274)
            .background(Color.primary.opacity(0.02))

            Divider()

            if let app = vm.selectedApp {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        if let note = vm.statusBanner {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: vm.statusBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(vm.statusBannerIsError ? Color.orange : Color.green)
                                    .padding(.top, 1.5)
                                Text(note)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(vm.statusBannerIsError ? Color.primary : Color.green)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if vm.statusBannerShowAppMgmtButton {
                                    HStack(spacing: 6) {
                                        Button(L("打开应用管理授权…", "App Management…")) {
                                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
                                                NSWorkspace.shared.open(u)
                                            }
                                        }
                                        .controlSize(.mini)
                                        .fixedSize()
                                        if let revURL = vm.statusBannerRevealURL {
                                            Button(L("在访达中定位", "Reveal")) {
                                                NSWorkspace.shared.selectFile(revURL.path, inFileViewerRootedAtPath: "")
                                            }
                                            .controlSize(.mini)
                                            .fixedSize()
                                        }
                                    }
                                }
                                Button(action: {
                                    vm.statusBanner = nil
                                    vm.statusBannerIsError = false
                                    vm.statusBannerShowAppMgmtButton = false
                                    vm.statusBannerRevealURL = nil
                                }) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("关闭提示", "Dismiss"))
                            }
                            .padding(11)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(vm.statusBannerIsError ? Color.orange.opacity(0.11) : Color.green.opacity(0.1))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(vm.statusBannerIsError ? Color.orange.opacity(0.32) : Color.green.opacity(0.22), lineWidth: 0.6)
                            )
                        }
                        if vm.needsFullDiskAccess && !hideFDATip {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.shield").font(.system(size: 12)).foregroundStyle(.orange)
                                Text(L("部分沙盒容器（如微信 / 企业微信聊天数据）受 macOS 隐私保护，授权完全磁盘访问后可显示完整真实体积",
                                       "Some sandbox containers require Full Disk Access to display complete physical footprint"))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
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
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.08)))
                        }

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) {
                                appHeaderIdentity(app, preventNameCompression: true)
                                Spacer(minLength: 8)
                                appHeaderActionButtons(app)
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                appHeaderIdentity(app, preventNameCompression: false)
                                HStack {
                                    Spacer()
                                    appHeaderActionButtons(app)
                                }
                            }
                        }

                        HStack(spacing: 12) {
                            statPill(label: L("应用本体大小", "App Bundle Size"), val: ByteFmt.string(app.appSizeBytes))
                            statPill(label: L("关联数据与工作区 (\(app.associatedPaths.count) 处)", "Associated Data (\(app.associatedPaths.count))"), val: ByteFmt.string(app.associatedTotalBytes))
                            statPill(label: L("合计真实总占用", "Total Physical Footprint"), val: ByteFmt.string(app.totalFootprintBytes))
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("全链路关联目录明细（点击任意目录可逐级细分查看可清理缓存、构建产物与依赖）",
                                       "Associated Folders & Vaults (click any folder to drill down into caches, builds & dependencies)"))
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(action: { vm.autoDiscoverSafeSlimItems(for: app) }) {
                                HStack(spacing: 4) {
                                    if vm.isAutoSlimScanning { ProgressView().controlSize(.mini) }
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(vm.isAutoSlimScanning ? L("正在深挖子目录…", "Scanning…") : L("智能勾选可瘦身子项", "Smart Select Caches"))
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(vm.isAutoSlimScanning || app.associatedPaths.isEmpty)
                        }

                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                Image(systemName: "app.badge.checkmark").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L("应用主程序包 (.app)", "Application Bundle (.app)")).font(.system(size: 12.5, weight: .medium))
                                    Text(app.appURL.path).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                }
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                Text(ByteFmt.string(app.appSizeBytes))
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                Button(action: { NSWorkspace.shared.selectFile(app.appURL.path, inFileViewerRootedAtPath: "") }) {
                                    Image(systemName: "folder").font(.system(size: 11))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(L("在访达中定位", "Reveal in Finder"))
                            }
                            .padding(.horizontal, 14).padding(.vertical, 9.5)

                            ForEach(app.associatedPaths) { rem in
                                let isDir = vm.isDirectoryURL(rem.url)
                                let isExp = isDir && vm.expandedDirPaths.contains(rem.id)
                                let subCheckedCount = vm.checkedSubPaths.filter { $0.hasPrefix(rem.id + "/") }.count

                                Divider().padding(.leading, 36)
                                HStack(spacing: 9) {
                                    Toggle(rem.kind, isOn: Binding(
                                        get: { vm.checkedRemnantPaths.contains(rem.id) },
                                        set: { on in
                                            if on {
                                                vm.checkedRemnantPaths.insert(rem.id)
                                            } else {
                                                vm.checkedRemnantPaths.remove(rem.id)
                                            }
                                        }
                                    )).labelsHidden()

                                    if isDir {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.secondary)
                                            .rotationEffect(.degrees(isExp ? 90 : 0))
                                            .frame(width: 11)
                                    } else {
                                        Spacer().frame(width: 11)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(rem.kind).font(.system(size: 12, weight: .medium))
                                            if !rem.defaultChecked {
                                                Text(L("默认保护", "Protected"))
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(.orange)
                                                    .padding(.horizontal, 5.5)
                                                    .padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.orange.opacity(0.13)))
                                            }
                                            if subCheckedCount > 0 {
                                                Text(L("已选 \(subCheckedCount) 个子项", "\(subCheckedCount) sub-items"))
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(Color.accentColor)
                                                    .padding(.horizontal, 5.5)
                                                    .padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                            }
                                        }
                                        Text(rem.url.path).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                    }
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(ByteFmt.string(rem.sizeBytes))
                                            .font(.system(size: 12, weight: rem.sizeBytes >= 209_715_200 ? .semibold : .regular, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(rem.sizeBytes >= 524_288_000 ? Color.orange : .secondary)
                                        if isDir {
                                            Text(isExp ? L("收起细分", "Collapse") : L("点击细分", "Drill Down"))
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .fixedSize()
                                    Button(action: { NSWorkspace.shared.selectFile(rem.url.path, inFileViewerRootedAtPath: "") }) {
                                        Image(systemName: "folder").font(.system(size: 11))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(L("在访达中定位", "Reveal in Finder"))
                                }
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if isDir { vm.toggleExpandDirectory(rem.url) }
                                }

                                if isExp {
                                    DrillSubTreeView(vm: vm, parentPath: rem.id, depth: 1)
                                }
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.025)))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    }
                    .padding(20)
                }
            } else {
                Text(L("选择左侧应用以检视其完整本体与关联占用", "Select an app on the left to inspect its bundle and associated data"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if vm.apps.isEmpty { vm.scanInstalledApps() } }
        .alert(item: $vm.confirmAction) { action in
            switch action {
            case .uninstall(let target):
                return Alert(
                    title: Text(L("彻底卸载「\(target.name)」？", "Uninstall \"\(target.name)\"?")),
                    message: Text(L("将自动退出该应用，并把主程序包及勾选的关联数据安全移入废纸篓（需要时可在废纸篓随时放回）。",
                                    "Quits the app and moves its .app bundle plus checked associated items to Trash (restorable anytime).")),
                    primaryButton: .destructive(Text(L("移至废纸篓", "Move to Trash"))) {
                        vm.performRemoval(app: target, includeAppBundle: true) { historyVM.reload() }
                    },
                    secondaryButton: .cancel(Text(L("取消", "Cancel")))
                )
            case .slim(let target):
                let bytes = vm.selectedCleanTotalBytes(for: target)
                let cnt = vm.checkedRemnantPaths.count + vm.checkedSubPaths.count
                return Alert(
                    title: Text(L("清理「\(target.name)」已勾选的关联项？", "Clean Selected Items for \"\(target.name)\"?")),
                    message: Text(L("保留应用本体，仅将已勾选的 \(cnt) 项关联目录/子项（约 \(ByteFmt.string(bytes))）安全移至废纸篓。",
                                    "Keeps the app installed and moves \(cnt) selected associated items (~\(ByteFmt.string(bytes))) to Trash.")),
                    primaryButton: .destructive(Text(L("移至废纸篓", "Move to Trash"))) {
                        vm.performRemoval(app: target, includeAppBundle: false) { historyVM.reload() }
                    },
                    secondaryButton: .cancel(Text(L("取消", "Cancel")))
                )
            }
        }
    }

    private func appHeaderIdentity(_ app: InstalledAppBundle, preventNameCompression: Bool) -> some View {
        HStack(spacing: 14) {
            Image(nsImage: app.icon).resizable().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(app.name)
                        .font(.system(size: 18, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: preventNameCompression, vertical: false)
                        .layoutPriority(2)
                    let shortVer = app.version.count > 16 ? String(app.version.prefix(14)) + "…" : app.version
                    Text("v\(shortVer)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .fixedSize()
                }
                Text(app.bundleId.isEmpty ? app.appURL.path : "\(app.bundleId) · \(app.appURL.path)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func appHeaderActionButtons(_ app: InstalledAppBundle) -> some View {
        let cleanBytes = vm.selectedCleanTotalBytes(for: app)
        let hasAnyChecked = !vm.checkedRemnantPaths.isEmpty || !vm.checkedSubPaths.isEmpty
        return HStack(spacing: 8) {
            Button(vm.isRemoving
                   ? L("正在清理…", "Cleaning…")
                   : (cleanBytes > 0 ? L("清理已勾选项 (\(ByteFmt.compact(cleanBytes)))", "Clean Selected (\(ByteFmt.compact(cleanBytes)))") : L("仅清理勾选项", "Clean Selected"))) {
                vm.confirmAction = .slim(app)
            }
            .fixedSize()
            .disabled(!hasAnyChecked || vm.isRemoving)

            Button(role: .destructive, action: { vm.confirmAction = .uninstall(app) }) {
                Text(vm.isRemoving ? L("正在卸载…", "Uninstalling…") : L("彻底卸载（移至废纸篓）", "Uninstall (Trash)"))
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .fixedSize()
            .disabled(vm.isRemoving)
        }
    }

    private func statPill(label: String, val: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(val).font(.system(size: 15.5, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    }
}
