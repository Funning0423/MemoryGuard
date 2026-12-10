import AppKit
import Darwin
import SwiftUI

struct SpaceEntry: Identifiable {
    let id: String
    let name: String
    let url: URL
    let isDirectory: Bool
    let sizeBytes: Int64
    let modifiedDate: Date?
    let canTrash: Bool
}

final class SpaceLensViewModel: ObservableObject {
    @Published var mode: Int = 0 // 0 = Space Lens, 1 = Large Files (>100 MB)
    @Published var currentRoot: URL = FileManager.default.homeDirectoryForCurrentUser
    @Published var lensEntries: [SpaceEntry] = []
    @Published var largeFiles: [SpaceEntry] = []
    @Published var isLoading: Bool = false

    private static let protectedExact: Set<String> = {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/", "/System", "/Applications", "/Library", "/Users", h,
            "\(h)/Desktop", "\(h)/Documents", "\(h)/Downloads", "\(h)/Library",
            "\(h)/Library/Application Support", "\(h)/Library/Caches", "\(h)/Library/Containers",
            "\(h)/Library/Keychains", "\(h)/Library/Mobile Documents", "\(h)/orca", "\(h)/Documents/orca-ui"
        ]
    }()

    func openDirectory(_ url: URL) {
        currentRoot = url
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            guard let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) else {
                DispatchQueue.main.async { self?.lensEntries = []; self?.isLoading = false }
                return
            }
            var items: [SpaceEntry] = []
            for child in children {
                let p = child.path
                if p.contains("/Mobile Documents") || p.contains("/CloudStorage") { continue }
                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let mdate = try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let sz = FastDiskSizer.physicalSize(of: child, maxDepth: 6)
                if sz < 1_048_576 { continue }
                let allowed = !Self.protectedExact.contains(p) && !p.hasPrefix("/System")
                items.append(SpaceEntry(id: p, name: child.lastPathComponent, url: child, isDirectory: isDir, sizeBytes: sz, modifiedDate: mdate, canTrash: allowed))
            }
            items.sort { $0.sizeBytes > $1.sizeBytes }
            DispatchQueue.main.async {
                self?.lensEntries = items
                self?.isLoading = false
            }
        }
    }

    func scanLargeFiles() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let h = FileManager.default.homeDirectoryForCurrentUser
            let roots = [h.appendingPathComponent("Downloads"), h.appendingPathComponent("Documents"), h.appendingPathComponent("Movies"), h.appendingPathComponent("Desktop")]
            let fm = FileManager.default
            var big: [SpaceEntry] = []
            for root in roots where fm.fileExists(atPath: root.path) {
                guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let fileURL as URL in enumerator {
                    let p = fileURL.path
                    if p.contains("/orca-ui/") || p.contains("/node_modules/") {
                        enumerator.skipDescendants()
                        continue
                    }
                    var st = stat()
                    guard lstat(p, &st) == 0, (st.st_flags & 0x40000000) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                    let bytes = Int64(st.st_blocks) * 512
                    if bytes >= 100 * 1024 * 1024 {
                        let mdate = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                        big.append(SpaceEntry(id: p, name: fileURL.lastPathComponent, url: fileURL, isDirectory: false, sizeBytes: bytes, modifiedDate: mdate, canTrash: true))
                    }
                }
            }
            big.sort { $0.sizeBytes > $1.sizeBytes }
            DispatchQueue.main.async {
                self?.largeFiles = Array(big.prefix(60))
                self?.isLoading = false
            }
        }
    }

    func moveToTrash(_ item: SpaceEntry) {
        guard item.canTrash else { return }
        if (try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)) != nil {
            if mode == 0 { openDirectory(currentRoot) } else { scanLargeFiles() }
        }
    }
}

struct SpaceLensView: View {
    @StateObject private var vm = SpaceLensViewModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $vm.mode) {
                    Text("目录空间透镜").tag(0)
                    Text("大旧文件雷达 (>100 MB)").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
                .onChange(of: vm.mode) { _, newMode in
                    if newMode == 0 && vm.lensEntries.isEmpty { vm.openDirectory(vm.currentRoot) }
                    if newMode == 1 && vm.largeFiles.isEmpty { vm.scanLargeFiles() }
                }

                if vm.mode == 0 {
                    Button(action: {
                        let parent = vm.currentRoot.deletingLastPathComponent()
                        if parent.path != vm.currentRoot.path { vm.openDirectory(parent) }
                    }) {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(vm.currentRoot.path == "/")
                    Text(vm.currentRoot.path)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer()
                Button(action: {
                    if vm.mode == 0 { vm.openDirectory(vm.currentRoot) } else { vm.scanLargeFiles() }
                }) {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            if vm.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在计算实际 APFS 物理块占用…").font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let list = vm.mode == 0 ? vm.lensEntries : vm.largeFiles
                let maxBytes = max(1, list.first?.sizeBytes ?? 1)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(list) { entry in
                            entryRow(entry, maxBytes: maxBytes)
                        }
                    }.padding(18)
                }
            }
        }
        .onAppear {
            if vm.lensEntries.isEmpty { vm.openDirectory(vm.currentRoot) }
        }
    }

    private func entryRow(_ entry: SpaceEntry, maxBytes: Int64) -> some View {
        let ratio = min(1.0, max(0.02, Double(entry.sizeBytes) / Double(maxBytes)))
        return HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                .resizable()
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(entry.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text(ByteFmt.string(entry.sizeBytes))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.06))
                        Capsule().fill(entry.isDirectory ? Color.accentColor.opacity(0.65) : Color.orange.opacity(0.75))
                            .frame(width: geo.size.width * ratio)
                    }
                }.frame(height: 5)
            }
            Button(action: { NSWorkspace.shared.selectFile(entry.url.path, inFileViewerRootedAtPath: "") }) {
                Image(systemName: "magnifyingglass.circle").font(.system(size: 14))
            }.buttonStyle(.plain).foregroundStyle(.secondary).help("在访达中定位")

            if entry.canTrash {
                Button(action: { vm.moveToTrash(entry) }) {
                    Image(systemName: "trash").font(.system(size: 13))
                }.buttonStyle(.plain).foregroundStyle(.red.opacity(0.8)).help("移至废纸篓")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.025)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {
            if vm.mode == 0 && entry.isDirectory { vm.openDirectory(entry.url) }
        }
    }
}
