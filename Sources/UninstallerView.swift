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

        var seenInodes = Set<UInt64>()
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
                        if !seenInodes.insert(cst.st_ino).inserted { continue }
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
    let kind: String
    let url: URL
    let sizeBytes: Int64
    let defaultChecked: Bool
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
    @Published var needsFullDiskAccess: Bool = false
    @Published var statusBanner: String? = nil
    @Published var confirmUninstallApp: InstalledAppBundle? = nil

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

    func selectApp(_ app: InstalledAppBundle) {
        selectedAppId = app.id
        checkedRemnantPaths = Set(app.associatedPaths.filter { $0.defaultChecked }.map { $0.id })
        checkedSubPaths = []
        checkedSubSizes = [:]
        expandedDirPaths = []
        statusBanner = nil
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
                        .filter { $0.kind.contains("缓存") || $0.kind.contains("日志") || $0.kind.contains("窗口恢复") }
                        .filter { rem in !autoSubChecked.contains(where: { $0.hasPrefix(rem.id + "/") }) }
                        .map { $0.id }
                )
                self.checkedSubPaths = autoSubChecked
                self.checkedSubSizes.merge(autoSubSizes) { _, new in new }
                self.isAutoSlimScanning = false

                let totalSlim = self.selectedCleanTotalBytes(for: app)
                let totalCount = self.checkedRemnantPaths.count + self.checkedSubPaths.count
                if totalCount > 0 {
                    self.statusBanner = "已自动展开并勾选 \(totalCount) 处可安全瘦身缓存/构建产物（预计释放 \(ByteFmt.string(totalSlim))，源码与核心数据均受保护）"
                } else {
                    self.statusBanner = "未发现明显冗余缓存或构建产物，你可以点击各目录左侧箭头手动逐级展开检查"
                }
            }
        }
    }

    func scanInstalledApps() {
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

            let index = LibraryDirIndex.build(home: home)
            let lock = NSLock()
            var found: [InstalledAppBundle] = []
            var anyDenied = false

            let group = DispatchGroup()
            let sem = DispatchSemaphore(value: 4)
            for url in appURLs {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    sem.wait()
                    defer { sem.signal(); group.leave() }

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

                    var icon: NSImage = NSImage()
                    DispatchQueue.main.sync {
                        let ic = NSWorkspace.shared.icon(forFile: url.path)
                        ic.size = NSSize(width: 36, height: 36)
                        icon = ic
                    }

                    let bundle = InstalledAppBundle(
                        id: url.path, name: disp, bundleId: bid, version: ver,
                        appURL: url, icon: icon, appSizeBytes: appSize, associatedPaths: assoc
                    )
                    lock.lock()
                    found.append(bundle)
                    if localDenied { anyDenied = true }
                    lock.unlock()
                }
            }
            group.wait()

            found.sort { $0.totalFootprintBytes > $1.totalFootprintBytes }
            DispatchQueue.main.async {
                self?.apps = found
                self?.needsFullDiskAccess = anyDenied
                if let cur = self?.selectedAppId, let match = found.first(where: { $0.id == cur }) {
                    self?.selectApp(match)
                } else if let first = found.first {
                    self?.selectApp(first)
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

        func add(_ url: URL, kind: String, defaultChecked: Bool = true) {
            let p = url.path
            guard !seen.contains(p), fm.fileExists(atPath: p) else { return }
            seen.insert(p)
            let sz = FastDiskSizer.physicalSize(of: url, maxDepth: 28, permissionDenied: &denied)
            results.append(AppAssociatedPath(id: p, kind: kind, url: url, sizeBytes: sz, defaultChecked: defaultChecked))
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

        let dirSpecs: [(String, String)] = [
            ("Application Support", "应用支持数据"),
            ("Containers", "沙盒容器数据"),
            ("Group Containers", "共享组容器"),
            ("Daemon Containers", "后台守护容器"),
            ("Caches", "应用缓存"),
            ("DARWIN_CACHE", "系统底层编译/运行缓存"),
            ("WebKit", "WebKit 网页存储"),
            ("HTTPStorages", "网络会话存储"),
            ("Logs", "运行诊断日志"),
            ("Saved Application State", "窗口恢复状态"),
            ("Preferences", "偏好配置文件"),
            ("Cookies", "Cookies 存储"),
            ("Application Scripts", "应用脚本"),
            ("LaunchAgents", "用户级自启动项"),
            ("TOP_USER_LIBRARY", "独立厂商资源目录"),
            ("/Library/Application Support", "系统级应用数据"),
            ("TOP_SYS_LIBRARY", "系统级厂商支持目录"),
            ("/Library/LaunchAgents", "系统级自启动代理"),
            ("/Library/LaunchDaemons", "系统级后台服务")
        ]

        let isProtectedWorkspaceApp = (baseNorm == "orca")
        let nonGenericVendor = !vendorToken.isEmpty && vendorToken.count >= 5
            && !["apple", "github", "electron", "chromium", "google", "microsoft", "tencent"].contains(vendorToken)

        for (dirKey, kindLabel) in dirSpecs {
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
                    add(entry, kind: kindLabel, defaultChecked: defCheck)
                }
            }
        }

        // 2-level Vendor subfolders (e.g. Citro Labs/ego lite, Citro Labs/EgoUpdater, Google/Chrome)
        for vsub in index.vendorSubdirs {
            let parentNorm = norm(vsub.deletingLastPathComponent().lastPathComponent)
            let childNorm = norm(vsub.lastPathComponent)
            if normNames.contains(childNorm) || (!vendorToken.isEmpty && vendorToken != "apple" && parentNorm == vendorToken && (!productToken.isEmpty && childNorm.contains(productToken))) {
                let isCache = vsub.path.contains("/Library/Caches/")
                add(vsub, kind: isCache ? "厂商级应用缓存" : "厂商级应用数据", defaultChecked: !isProtectedWorkspaceApp)
            }
        }

        // Home workspace / runtime hidden folders (counted for accurate total footprint, unchecked by default for safety!)
        let home = index.home
        let workspaceMap: [(String, [URL], String)] = [
            ("hermes", [home.appendingPathComponent(".hermes")], "Hermes 本地运行时与技能工作区（默认保护不勾选）"),
            ("antigravity", [home.appendingPathComponent(".gemini/antigravity"), home.appendingPathComponent(".gemini/antigravity-cli")], "Antigravity 本地会话与 CLI 数据（默认保护不勾选）"),
            ("codex", [home.appendingPathComponent(".codex"), home.appendingPathComponent(".cache/codex-runtimes"), home.appendingPathComponent(".cache/codex-official-cli")], "Codex 会话数据库与运行时（默认保护不勾选）"),
            ("chatgpt", [home.appendingPathComponent(".codex")], "关联本地 Codex 工作区（默认保护不勾选）"),
            ("qwenworkcn", [home.appendingPathComponent(".qwenworkcn")], "千问工作台本地空间（默认保护不勾选）"),
            ("qoderworkcn", [home.appendingPathComponent(".qoderworkcn")], "QoderWork CN 本地空间（默认保护不勾选）"),
            ("qoderwork", [home.appendingPathComponent(".qoderwork")], "QoderWork 本地空间（默认保护不勾选）"),
            ("claude", [home.appendingPathComponent(".claude")], "Claude 本地配置与历史（默认保护不勾选）"),
            ("orca", [home.appendingPathComponent("orca"), home.appendingPathComponent(".cache/orca-node-runtime")], "Orca 核心源码与运行时（受保护，默认不勾选）"),
            ("parallelsdesktop", [home.appendingPathComponent("Applications (Parallels)")], "Parallels 虚拟机快捷应用包"),
            ("cocosdashboard", [home.appendingPathComponent(".Cocos"), home.appendingPathComponent("Cocos")], "Cocos 引擎与本地组件仓库（默认保护）"),
            ("cocoscreator", [home.appendingPathComponent(".Cocos"), home.appendingPathComponent("Cocos")], "Cocos 引擎与本地组件仓库（默认保护）"),
            ("ollama", [home.appendingPathComponent(".ollama"), home.appendingPathComponent("ollama")], "Ollama 本地大模型权重仓库（默认保护）"),
            ("lmstudio", [home.appendingPathComponent(".lmstudio"), home.appendingPathComponent(".cache/lm-studio")], "LM Studio 本地大模型权重仓库（默认保护）"),
            ("orbstack", [home.appendingPathComponent("OrbStack"), home.appendingPathComponent(".orbstack")], "OrbStack 容器与虚拟机镜像（默认保护）"),
            ("docker", [home.appendingPathComponent(".docker")], "Docker 本地配置与镜像缓存（默认保护）"),
            ("androidstudio", [home.appendingPathComponent("Library/Android"), home.appendingPathComponent(".android"), home.appendingPathComponent(".gradle"), home.appendingPathComponent("AndroidStudioProjects")], "Android SDK、模拟器镜像与构建缓存（默认保护）"),
            ("xcode", [home.appendingPathComponent("Library/Developer/Xcode"), home.appendingPathComponent("Library/Developer/CoreSimulator")], "Xcode 编译产物与 iOS 模拟器镜像（默认保护）"),
            ("wechatwebdevtools", [home.appendingPathComponent("WeChatProjects")], "微信开发者工具本地项目区（默认保护）"),
            ("doubao", [home.appendingPathComponent("Doubao")], "豆包本地下载与工作目录（默认保护）")
        ]
        for (key, urls, label) in workspaceMap where baseNorm == key || (key == "codex" && baseNorm.hasPrefix("codex")) || (key == "parallelsdesktop" && bidLow.hasPrefix("com.parallels.")) {
            let defChk = (key == "parallelsdesktop")
            for u in urls { add(u, kind: label, defaultChecked: defChk) }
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
                let kindTitle = vmExts.contains(ext)
                    ? "虚拟机镜像文件 · \(pkgURL.lastPathComponent)"
                    : "专属工程资源库 · \(pkgURL.lastPathComponent)"
                add(pkgURL, kind: kindTitle, defaultChecked: false)
            }
        }

        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    func performRemoval(app: InstalledAppBundle, includeAppBundle: Bool, onComplete: @escaping () -> Void) {
        let selectedAssoc = app.associatedPaths.filter { checkedRemnantPaths.contains($0.id) }
        if includeAppBundle && !app.bundleId.isEmpty && app.bundleId.lowercased() != "com.github.electron" {
            for r in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId) {
                _ = r.terminate()
            }
        }
        let uid = getuid()
        for item in selectedAssoc where item.kind.contains("自启动") {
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

        // Also move granularly checked sub-items (skipping any sub-item already inside a trashed ancestor)
        let sortedSubs = Array(checkedSubPaths).sorted()
        var trashedSubRoots: [String] = selectedAssoc.map { $0.id }
        for sp in sortedSubs {
            if trashedSubRoots.contains(where: { sp == $0 || sp.hasPrefix($0 + "/") }) { continue }
            let u = URL(fileURLWithPath: sp)
            if (try? fm.trashItem(at: u, resultingItemURL: nil)) != nil {
                movedCount += 1
                movedBytes += (checkedSubSizes[sp] ?? 0)
                trashedSubRoots.append(sp)
            }
        }

        if includeAppBundle {
            if (try? fm.trashItem(at: app.appURL, resultingItemURL: nil)) != nil {
                movedCount += 1
                movedBytes += app.appSizeBytes
            }
        }

        childrenCache.removeAll()
        checkedSubPaths.removeAll()
        statusBanner = includeAppBundle
            ? "已将「\(app.name)」及 \(max(0, movedCount - 1)) 项关联数据移至废纸篓（共 \(ByteFmt.string(movedBytes))）"
            : "已安全清理「\(app.name)」勾选的 \(movedCount) 项冗余/关联子项至废纸篓（释放 \(ByteFmt.string(movedBytes))）"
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
                VStack(spacing: 8) {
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
                        Button(action: { vm.scanInstalledApps() }) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isScanning)
                        .help("重新深度扫描所有应用与关联目录")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))

                    if !vm.apps.isEmpty {
                        HStack {
                            Text("共 \(vm.apps.count) 款 · 关联 \(ByteFmt.compact(vm.totalAllRemnantsBytes))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("总计 \(ByteFmt.compact(vm.totalAllAppsBytes))")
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
                        Text("正在全链路检索 17 类关联目录与工作区…")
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
                                        Text("本体 \(ByteFmt.compact(app.appSizeBytes)) · 关联 \(ByteFmt.compact(app.associatedTotalBytes))")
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
            .frame(width: 296)
            .background(Color.primary.opacity(0.02))

            Divider()

            if let app = vm.selectedApp {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        if let note = vm.statusBanner {
                            Text("✓ \(note)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.green)
                                .padding(10).background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.1)))
                        }
                        if vm.needsFullDiskAccess {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.shield").font(.system(size: 12)).foregroundStyle(.orange)
                                Text("部分沙盒容器（如微信 / 企业微信聊天数据）受 macOS 隐私保护，授权完全磁盘访问后可显示完整真实体积")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                Spacer()
                                Button("授权…") {
                                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                        NSWorkspace.shared.open(u)
                                    }
                                }.controlSize(.mini).fixedSize()
                            }
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.08)))
                        }

                        HStack(spacing: 14) {
                            Image(nsImage: app.icon).resizable().frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(app.name)
                                        .font(.system(size: 18, weight: .semibold))
                                        .lineLimit(1)
                                        .layoutPriority(1)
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
                                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            let cleanBytes = vm.selectedCleanTotalBytes(for: app)
                            let hasAnyChecked = !vm.checkedRemnantPaths.isEmpty || !vm.checkedSubPaths.isEmpty
                            Button(cleanBytes > 0 ? "清理已勾选项 (\(ByteFmt.compact(cleanBytes)))" : "仅清理勾选项") {
                                vm.performRemoval(app: app, includeAppBundle: false) { historyVM.reload() }
                            }
                            .fixedSize()
                            .disabled(!hasAnyChecked)

                            Button(role: .destructive, action: { vm.confirmUninstallApp = app }) {
                                Text("彻底卸载（移至废纸篓）")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .fixedSize()
                        }

                        HStack(spacing: 12) {
                            statPill(label: "应用本体大小", val: ByteFmt.string(app.appSizeBytes))
                            statPill(label: "关联数据与工作区 (\(app.associatedPaths.count) 处)", val: ByteFmt.string(app.associatedTotalBytes))
                            statPill(label: "合计真实总占用", val: ByteFmt.string(app.totalFootprintBytes))
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("全链路关联目录明细（点击任意大目录可逐级向下细分查看可清理缓存、构建产物与依赖）")
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(action: { vm.autoDiscoverSafeSlimItems(for: app) }) {
                                HStack(spacing: 4) {
                                    if vm.isAutoSlimScanning { ProgressView().controlSize(.mini) }
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(vm.isAutoSlimScanning ? "正在深挖子目录…" : "智能勾选可瘦身子项")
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
                                    Text("应用主程序包 (.app)").font(.system(size: 12.5, weight: .medium))
                                    Text(app.appURL.path).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Text(ByteFmt.string(app.appSizeBytes))
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Button(action: { NSWorkspace.shared.selectFile(app.appURL.path, inFileViewerRootedAtPath: "") }) {
                                    Image(systemName: "folder").font(.system(size: 11))
                                }.buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)

                            ForEach(app.associatedPaths) { rem in
                                let isDir = vm.isDirectoryURL(rem.url)
                                let isExp = isDir && vm.expandedDirPaths.contains(rem.id)
                                let subCheckedCount = vm.checkedSubPaths.filter { $0.hasPrefix(rem.id + "/") }.count

                                Divider().padding(.leading, 36)
                                HStack(spacing: 9) {
                                    Toggle("", isOn: Binding(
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
                                                Text("默认保护")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(.orange)
                                                    .padding(.horizontal, 5.5)
                                                    .padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.orange.opacity(0.13)))
                                            }
                                            if subCheckedCount > 0 {
                                                Text("已选 \(subCheckedCount) 个子项")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(Color.accentColor)
                                                    .padding(.horizontal, 5.5)
                                                    .padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                            }
                                        }
                                        Text(rem.url.path).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(ByteFmt.string(rem.sizeBytes))
                                            .font(.system(size: 12, weight: rem.sizeBytes >= 209_715_200 ? .semibold : .regular, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(rem.sizeBytes >= 524_288_000 ? Color.orange : .secondary)
                                        if isDir {
                                            Text(isExp ? "收起细分" : "点击细分")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Button(action: { NSWorkspace.shared.selectFile(rem.url.path, inFileViewerRootedAtPath: "") }) {
                                        Image(systemName: "folder").font(.system(size: 11))
                                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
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
                    .padding(22)
                }
            } else {
                Text("选择左侧应用以检视其完整本体与关联占用").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if vm.apps.isEmpty { vm.scanInstalledApps() } }
        .alert(item: $vm.confirmUninstallApp) { target in
            Alert(
                title: Text("彻底卸载「\(target.name)」？"),
                message: Text("将自动退出该应用，并把主程序包及勾选的 \(vm.checkedRemnantPaths.count) 处关联数据安全移入废纸篓（需要时可在废纸篓随时放回）。"),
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
            Text(val).font(.system(size: 15.5, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    }
}
