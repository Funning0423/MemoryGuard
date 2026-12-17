import AppKit
import Darwin
import Foundation
import IOKit.ps

struct MemorySnapshot {
    let totalBytes: Int64
    let availableBytes: Int64
    let activeBytes: Int64
    let wiredBytes: Int64
    let compressedBytes: Int64
    let cachedFilesBytes: Int64
    let swapUsedBytes: Int64
    let swapTotalBytes: Int64
    let pressurePercent: Int

    var pressureLevelText: String {
        if pressurePercent >= 70 { return "偏高 · 建议关闭重型应用" }
        if pressurePercent >= 50 { return "中等 · 正在使用压缩与交换内存" }
        return "正常 · Mac 可流畅处理更多任务"
    }
}

struct HardwareSnapshot {
    let cpuLoadPercent: Int
    let coreCount: Int
    let thermalText: String
    let batteryPercent: Int
    let batteryStateText: String
    let hasBattery: Bool
    let netUpBytesPerSec: Int64
    let netDownBytesPerSec: Int64
}

struct SubProcessItem: Identifiable {
    var id: pid_t { pid }
    let pid: pid_t
    let title: String
    let detail: String
    let footprintBytes: Int64
    let isMainProcess: Bool
    let canTerminate: Bool
}

struct RunningAppMemoryItem: Identifiable {
    let id: String
    let name: String
    let roleSubtitle: String
    let bundlePath: String?
    let icon: NSImage
    let footprintBytes: Int64
    let processCount: Int
    let pids: [pid_t]
    let subProcesses: [SubProcessItem]
    let primaryPid: pid_t
    let canTerminate: Bool
    let isProtectedDevApp: Bool
    let cpuPercent: Double
    let hasVisibleWindow: Bool
    let isFrontmost: Bool
    let isOrphanDaemon: Bool
    let anomalyBadge: ProcessAnomalyKind?
}

final class SystemMonitorEngine: ObservableObject {
    static let shared = SystemMonitorEngine()

    @Published var memory: MemorySnapshot = SystemMonitorEngine.readMemory()
    @Published var hardware: HardwareSnapshot = HardwareSnapshot(
        cpuLoadPercent: 8, coreCount: ProcessInfo.processInfo.activeProcessorCount,
        thermalText: "正常", batteryPercent: 100, batteryStateText: "电源供电",
        hasBattery: true, netUpBytesPerSec: 0, netDownBytesPerSec: 0
    )
    @Published var topApps: [RunningAppMemoryItem] = []
    @Published var expandedGroupIds: Set<String> = []
    @Published var showAllSubProcsIds: Set<String> = []
    @Published var appToConfirmDevQuit: RunningAppMemoryItem? = nil
    @Published var pendingForceQuitIds: Set<String> = []
    @Published var pendingForceKillPids: Set<pid_t> = []
    @Published var isReclaimingMemory: Bool = false
    @Published var lastMemoryActionNote: String? = nil

    private var timer: Timer?
    private var activeSubscribers: Int = 0
    private var prevCPUTicks: (used: UInt64, total: UInt64)? = nil
    private var prevNetSample: (ts: TimeInterval, rx: UInt64, tx: UInt64)? = nil
    @Published private(set) var baselineFootprintById: [String: Int64] = [:]
    @Published private(set) var baselineRecordedAt: Date = Date()

    func ramDeltaBytes(for app: RunningAppMemoryItem) -> Int64 {
        guard let base = baselineFootprintById[app.id] else { return 0 }
        return app.footprintBytes - base
    }

    func resetRamBaseline() {
        var map: [String: Int64] = [:]
        for app in topApps { map[app.id] = app.footprintBytes }
        baselineFootprintById = map
        baselineRecordedAt = Date()
    }

    func startMonitoring() {
        activeSubscribers += 1
        if timer == nil {
            refreshAll()
            timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                self?.refreshAll()
            }
        }
    }

    func stopMonitoring() {
        activeSubscribers = max(0, activeSubscribers - 1)
        if activeSubscribers == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    func refreshAll() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let mem = Self.readMemory()
            let hw = self.readHardware()
            let apps = Self.readTopMemoryApps(limit: 25)
            DispatchQueue.main.async {
                var baseMap = self.baselineFootprintById
                for a in apps where baseMap[a.id] == nil {
                    baseMap[a.id] = a.footprintBytes
                }
                self.baselineFootprintById = baseMap
                self.memory = mem
                self.hardware = hw
                self.topApps = apps
                MemorySentinelEngine.shared.ingestTelemetry(mem: mem, apps: apps)
            }
        }
    }

    static func readMemory() -> MemorySnapshot {
        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &vmStat) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = Int64(vm_kernel_page_size)
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        let active = Int64(vmStat.active_count) * page
        let wired = Int64(vmStat.wire_count) * page
        let compressed = Int64(vmStat.compressor_page_count) * page
        let cached = Int64(vmStat.external_page_count + vmStat.purgeable_count) * page
        let used = min(total, active + wired + compressed)
        let avail = max(0, total - used)
        let pressure = total > 0 ? min(99, max(1, Int(Double(wired + compressed) / Double(total) * 100.0))) : 0

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        return MemorySnapshot(
            totalBytes: total, availableBytes: avail,
            activeBytes: active, wiredBytes: wired,
            compressedBytes: compressed, cachedFilesBytes: cached,
            swapUsedBytes: Int64(swap.xsu_used), swapTotalBytes: Int64(swap.xsu_total),
            pressurePercent: pressure
        )
    }
}

extension SystemMonitorEngine {
    func readHardware() -> HardwareSnapshot {
        var cpuPct = hardware.cpuLoadPercent
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        if host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo) == KERN_SUCCESS,
           let info = cpuInfo {
            var used: UInt64 = 0
            var total: UInt64 = 0
            for i in 0..<Int(numCPUs) {
                let base = i * Int(CPU_STATE_MAX)
                let u = UInt64(max(0, info[base + Int(CPU_STATE_USER)]))
                let s = UInt64(max(0, info[base + Int(CPU_STATE_SYSTEM)]))
                let n = UInt64(max(0, info[base + Int(CPU_STATE_NICE)]))
                let id = UInt64(max(0, info[base + Int(CPU_STATE_IDLE)]))
                used += (u + s + n)
                total += (u + s + n + id)
            }
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.size))
            if let prev = prevCPUTicks, total > prev.total {
                let dUsed = used >= prev.used ? (used - prev.used) : 0
                let dTot = total - prev.total
                cpuPct = min(100, max(1, Int(Double(dUsed) / Double(dTot) * 100.0)))
            }
            prevCPUTicks = (used, total)
        }

        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "温控正常"
        case .fair: thermal = "轻度温热"
        case .serious: thermal = "温度偏高"
        case .critical: thermal = "高温降频"
        @unknown default: thermal = "温控正常"
        }

        var batPct = 100
        var batText = "交流电源"
        var hasBat = false
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
           let first = list.first,
           let desc = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any] {
            hasBat = true
            batPct = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
            let charged = desc[kIOPSIsChargedKey as String] as? Bool ?? false
            let charging = desc[kIOPSIsChargingKey as String] as? Bool ?? false
            let src = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            if charged { batText = "已充满" }
            else if charging { batText = "正在充电" }
            else if src.contains("Battery") { batText = "使用电池" }
            else { batText = "电源供电" }
        }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let name = String(cString: cur.pointee.ifa_name)
                if !name.hasPrefix("lo"), let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                   let data = cur.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                    rx += UInt64(data.pointee.ifi_ibytes)
                    tx += UInt64(data.pointee.ifi_obytes)
                }
                ptr = cur.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        let now = Date().timeIntervalSince1970
        var upRate: Int64 = 0
        var downRate: Int64 = 0
        if let prev = prevNetSample, now > prev.ts + 0.2 {
            let dt = now - prev.ts
            if rx >= prev.rx { downRate = Int64(Double(rx - prev.rx) / dt) }
            if tx >= prev.tx { upRate = Int64(Double(tx - prev.tx) / dt) }
        }
        prevNetSample = (now, rx, tx)

        return HardwareSnapshot(
            cpuLoadPercent: cpuPct, coreCount: ProcessInfo.processInfo.activeProcessorCount,
            thermalText: thermal, batteryPercent: batPct, batteryStateText: batText,
            hasBattery: hasBat, netUpBytesPerSec: upRate, netDownBytesPerSec: downRate
        )
    }

    static func readTopMemoryApps(limit: Int = 25) -> [RunningAppMemoryItem] {
        let myPid = getpid()
        let myUid = getuid()
        var runningByPid: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            runningByPid[app.processIdentifier] = app
        }

        struct GroupAcc {
            var name: String
            var bundlePath: String?
            var icon: NSImage?
            var bytes: Int64 = 0
            var pids: [pid_t] = []
            var primaryPid: pid_t = 0
            var hasRegularApp: Bool = false
            var isUserOwned: Bool = false
        }

        var groups: [String: GroupAcc] = [:]
        struct RawProc {
            let pid: pid_t
            let ppid: pid_t
            let path: String
            let footprint: Int64
            let isMine: Bool
        }

        var rawByPid: [pid_t: RawProc] = [:]
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))

        for i in 0..<max(0, count) {
            let pid = pids[i]
            if pid <= 0 || pid == myPid { continue }
            var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            guard proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 else { continue }
            let path = String(cString: pathBuf)

            var rusage = rusage_info_v4()
            let rc = withUnsafeMutablePointer(to: &rusage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            var footprint: Int64 = 0
            if rc == 0 {
                footprint = Int64(rusage.ri_phys_footprint)
            } else {
                var tinfo = proc_taskinfo()
                if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &tinfo, Int32(MemoryLayout<proc_taskinfo>.size)) == MemoryLayout<proc_taskinfo>.size {
                    footprint = Int64(tinfo.pti_resident_size)
                }
            }
            if footprint < 1_048_576 { continue }

            var bsdInfo = proc_bsdinfo()
            let hasBsd = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size
            let isMine = hasBsd && bsdInfo.pbi_uid == myUid
            let ppid = hasBsd ? pid_t(bsdInfo.pbi_ppid) : 0
            rawByPid[pid] = RawProc(pid: pid, ppid: ppid, path: path, footprint: footprint, isMine: isMine)
        }

        func resolveOutermostApp(_ p: String) -> String? {
            guard let r = p.range(of: ".app/") else { return nil }
            let bundle = String(p[..<r.upperBound].dropLast())
            if bundle.contains("/System/Library/Frameworks/WebKit.framework") { return nil }
            // macOS CommandLineTools / Framework Python wraps CLI python3 inside .../Python3.framework/.../Python.app;
            // never treat that interpreter stub as a GUI app, otherwise unrelated scripts, MCPs & proxies merge into one "Python" group!
            if bundle.contains("/Python.framework/") || bundle.contains("/Python3.framework/") || bundle.hasSuffix("/Resources/Python.app") {
                return nil
            }
            return bundle
        }

        // Pre-identify standalone script leaders (heavy >=200 MB scripts or launchd root scripts) and fixed-proxy trees
        var scriptLeaderByPid: [pid_t: (key: String, title: String)] = [:]
        for (pid, proc) in rawByPid where resolveOutermostApp(proc.path) == nil && !proc.path.contains("/.hermes/") {
            let binLow = URL(fileURLWithPath: proc.path).lastPathComponent.lowercased()
            if binLow == "mihomo" || proc.path.contains("fixed-proxy") {
                scriptLeaderByPid[pid] = ("daemon:fixed-proxy", "本地网络代理 (fixed-proxy)")
                continue
            }
            guard binLow.hasPrefix("python") || binLow == "node" || binLow == "bun" || binLow == "bun.exe" else { continue }
            let args = Self.readProcArgs(pid: pid)
            let joined = args.joined(separator: " ")
            if joined.contains("fixed-proxy") || joined.contains("mihomo") {
                scriptLeaderByPid[pid] = ("daemon:fixed-proxy", "本地网络代理 (fixed-proxy)")
                continue
            }
            if let scriptArg = args.dropFirst().first(where: { !$0.hasPrefix("-") && !$0.contains("\n") && ($0.hasSuffix(".py") || $0.hasSuffix(".js") || $0.hasSuffix(".mjs") || $0.hasSuffix(".ts") || $0.contains("/")) }) {
                let scriptBase = URL(fileURLWithPath: scriptArg).lastPathComponent
                if !scriptBase.isEmpty && (proc.footprint >= 200_000_000 || proc.ppid <= 1) {
                    let prefix = binLow.hasPrefix("python") ? "Python 任务" : "Node 任务"
                    scriptLeaderByPid[pid] = ("script:\(pid)", "\(prefix) · \(scriptBase)")
                }
            }
        }

        for (_, proc) in rawByPid {
            let pid = proc.pid
            let path = proc.path
            var resolvedBundle = resolveOutermostApp(path)
            var isHermesTree = path.contains("/.hermes/")
            var matchedScriptGroup: (key: String, title: String)? = scriptLeaderByPid[pid]

            // Walk parent PID chain (up to 6 hops) so child ffmpeg/workers fold into their script leader or host GUI app
            if resolvedBundle == nil && matchedScriptGroup == nil {
                var curPpid = proc.ppid
                var hops = 0
                while curPpid > 1 && hops < 6, let parentProc = rawByPid[curPpid] {
                    if let sg = scriptLeaderByPid[curPpid] {
                        matchedScriptGroup = sg
                        break
                    }
                    if parentProc.path.contains("/.hermes/") { isHermesTree = true }
                    if let parentBundle = resolveOutermostApp(parentProc.path) {
                        resolvedBundle = parentBundle
                        break
                    }
                    curPpid = parentProc.ppid
                    hops += 1
                }
            }

            let key: String
            var bPath: String? = nil
            var defaultName: String

            if let sg = matchedScriptGroup {
                key = sg.key
                defaultName = sg.title
            } else if let bundle = resolvedBundle {
                key = bundle
                bPath = bundle
                defaultName = URL(fileURLWithPath: bundle).deletingPathExtension().lastPathComponent
                if bundle.contains("/node_modules/electron/") && defaultName == "Electron" {
                    defaultName = "Electron (开发)"
                }
            } else if isHermesTree {
                key = "daemon:hermes"
                defaultName = "Hermes AI 服务"
            } else if let loc = runningByPid[pid]?.localizedName, !loc.isEmpty {
                let cleaned = Self.cleanProcessDisplayName(loc)
                key = "named:\(cleaned)"
                defaultName = cleaned
            } else {
                let base = URL(fileURLWithPath: path).lastPathComponent
                key = "cli:\(base)"
                defaultName = base
            }

            var acc = groups[key] ?? GroupAcc(name: defaultName, bundlePath: bPath, icon: nil, bytes: 0, pids: [], primaryPid: pid, hasRegularApp: false, isUserOwned: proc.isMine)
            acc.bytes += proc.footprint
            acc.pids.append(pid)
            if proc.isMine { acc.isUserOwned = true }
            if let nsApp = runningByPid[pid], bPath != nil {
                if !acc.hasRegularApp || nsApp.activationPolicy == .regular {
                    if let loc = nsApp.localizedName, !loc.isEmpty {
                        let cleaned = Self.cleanProcessDisplayName(loc)
                        acc.name = (bPath?.contains("/node_modules/electron/") == true && cleaned == "Electron") ? "Electron (开发)" : cleaned
                    }
                    if let ic = nsApp.icon, !Self.isGenericDocumentOrExecIcon(bPath: bPath, path: path) {
                        acc.icon = ic
                    }
                    acc.primaryPid = pid
                    if nsApp.activationPolicy == .regular { acc.hasRegularApp = true }
                }
            }
            groups[key] = acc
        }

        // Merge hosted WebKit content processes (e.g. “企业微信”网页内容 -> 企业微信) into parent app
        var mergedKeys: [String] = []
        for (key, acc) in groups {
            if let ownerName = Self.extractHostedWebContentOwner(acc.name),
               let targetKey = groups.first(where: { $0.key != key && $0.value.name.lowercased() == ownerName.lowercased() })?.key,
               var parent = groups[targetKey] {
                parent.bytes += acc.bytes
                parent.pids.append(contentsOf: acc.pids)
                groups[targetKey] = parent
                mergedKeys.append(key)
            }
        }
        for k in mergedKeys { groups.removeValue(forKey: k) }

        let protectedNames: Set<String> = ["Finder", "访达", "WindowServer", "Dock", "程序坞", "loginwindow", "SystemUIServer", "ControlCenter", "控制中心", "储存空间", "内存守护", "Memory Guard"]
        let cliBadgeIcon = Self.makeModernTerminalSquircleIcon()
        let telemetryEnabled = MemorySentinelEngine.shared.telemetryConsentGranted
        let visibleWindowPids: Set<pid_t> = telemetryEnabled ? MemorySentinelEngine.pidsWithVisibleLayer0Windows() : []
        let frontPid: pid_t = telemetryEnabled ? (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) : -1
        let cpuByPid: [pid_t: Double] = telemetryEnabled ? MemorySentinelEngine.shared.sampleCPUPercentByPid(pids: Array(rawByPid.keys)) : [:]

        let topGroups = groups.sorted { $0.value.bytes > $1.value.bytes }.prefix(limit)
        return topGroups.map { (key, acc) -> RunningAppMemoryItem in
            let icon: NSImage
            if let existing = acc.icon {
                icon = existing
            } else if let bp = acc.bundlePath, !bp.contains("/System/Library/Frameworks/WebKit.framework") {
                icon = NSWorkspace.shared.icon(forFile: bp)
            } else {
                icon = cliBadgeIcon
            }
            let isAppleSysXPC = acc.name.hasSuffix("XPCService") || (acc.bundlePath?.hasPrefix("/System/Library/") == true)
            let isSysCore = protectedNames.contains(acc.name) || isAppleSysXPC
            let canQuit = !isSysCore && (acc.hasRegularApp || acc.isUserOwned)
            let isDev = acc.name.lowercased().contains("orca") || acc.name.contains("Antigravity")
            let role = Self.describeProcessRole(name: acc.name, key: key, bundlePath: acc.bundlePath)
            let groupCPU = telemetryEnabled ? acc.pids.reduce(0.0) { $0 + (cpuByPid[$1] ?? 0.0) } : 0.0
            let hasWin = telemetryEnabled ? acc.pids.contains { visibleWindowPids.contains($0) } : true
            let isFront = telemetryEnabled ? acc.pids.contains(frontPid) : false
            let isOrphan = telemetryEnabled ? (!acc.hasRegularApp && ((rawByPid[acc.primaryPid]?.ppid ?? 0) <= 1)) : false
            let anomaly: ProcessAnomalyKind? = telemetryEnabled ? MemorySentinelEngine.shared.classifyQuickAnomaly(
                name: acc.name, key: key, bundlePath: acc.bundlePath,
                footprintBytes: acc.bytes, cpuPercent: groupCPU,
                hasWindow: hasWin, isFrontmost: isFront,
                isOrphan: isOrphan, canTerminate: canQuit
            ) : nil

            let subs: [SubProcessItem] = acc.pids.compactMap { subPid -> SubProcessItem? in
                guard let rp = rawByPid[subPid] else { return nil }
                let isMain = (subPid == acc.primaryPid && acc.hasRegularApp)
                let (stitle, sdetail) = Self.describeSubProcess(pid: subPid, path: rp.path, isMain: isMain)
                return SubProcessItem(
                    pid: subPid, title: stitle, detail: sdetail,
                    footprintBytes: rp.footprint, isMainProcess: isMain,
                    canTerminate: rp.isMine && !isSysCore
                )
            }.sorted { $0.footprintBytes > $1.footprintBytes }

            return RunningAppMemoryItem(
                id: key, name: acc.name, roleSubtitle: role, bundlePath: acc.bundlePath, icon: icon,
                footprintBytes: acc.bytes, processCount: acc.pids.count,
                pids: acc.pids, subProcesses: subs, primaryPid: acc.primaryPid,
                canTerminate: canQuit, isProtectedDevApp: isDev,
                cpuPercent: groupCPU, hasVisibleWindow: hasWin,
                isFrontmost: isFront, isOrphanDaemon: isOrphan,
                anomalyBadge: anomaly
            )
        }
    }

    private static func readProcArgs(pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size < 262_144 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        var argc: Int32 = 0
        memcpy(&argc, &buf, 4)
        if argc <= 0 || argc > 96 { return [] }
        var idx = 4
        while idx < size && buf[idx] != 0 { idx += 1 }
        while idx < size && buf[idx] == 0 { idx += 1 }
        var args: [String] = []
        for _ in 0..<argc {
            if idx >= size { break }
            let start = idx
            while idx < size && buf[idx] != 0 { idx += 1 }
            if idx > start, let s = String(bytes: buf[start..<idx], encoding: .utf8) {
                args.append(s)
            }
            idx += 1
        }
        return args
    }

    private static func describeSubProcess(pid: pid_t, path: String, isMain: Bool) -> (String, String) {
        let binName = URL(fileURLWithPath: path).lastPathComponent
        if isMain { return ("应用主进程 · Main", "PID \(pid) · 关闭此进程将退出整个应用") }
        if path.contains("WebKit.WebContent") { return ("网页内容进程 · WebContent", "PID \(pid) · 内置网页标签渲染") }
        if path.contains("WebKit.Networking") { return ("网页网络进程 · Networking", "PID \(pid) · 内置网络请求处理") }
        if path.contains("WebKit.GPU") { return ("网页图形进程 · WebKit GPU", "PID \(pid) · 网页媒体与硬件加速") }

        let args = readProcArgs(pid: pid)
        let joined = args.prefix(8).joined(separator: " ")
        if joined.contains("--type=renderer") { return ("页面渲染子进程 · Renderer", "PID \(pid) · 独立窗口/页面视图渲染") }
        if joined.contains("--type=gpu-process") { return ("图形渲染子进程 · GPU", "PID \(pid) · 硬件加速与纹理合成") }
        if joined.contains("network.mojom.NetworkService") { return ("网络通信子进程 · Network", "PID \(pid) · 应用网络传输服务") }
        if joined.contains("storage.mojom.StorageService") { return ("本地存储子进程 · Storage", "PID \(pid) · IndexedDB / 缓存存储服务") }
        if joined.contains("audio.mojom.AudioService") { return ("音频播放子进程 · Audio", "PID \(pid) · 媒体音频输出服务") }
        if binName.contains("crashpad") { return ("崩溃守护进程 · Crashpad", "PID \(pid) · 异常日志收集") }
        if binName.contains("language_server") { return ("代码分析引擎 · Language Server", "PID \(pid) · 智能补全与语法索引") }
        if joined.contains("feishu-mcp") { return ("feishu-mcp · 飞书 MCP 服务", "PID \(pid) · 飞书文档与消息接口进程") }
        if joined.contains("feishu-user-plugin") { return ("feishu-user-plugin · 飞书用户插件", "PID \(pid) · 飞书用户态扩展进程") }
        if joined.contains("wecom_gateway_healer") { return ("wecom_gateway_healer · 企微守护", "PID \(pid) · 企微网关连接巡检脚本") }
        if joined.contains("hermes_cli") {
            let tail = args.last(where: { !$0.starts(with: "-") && !$0.contains("\n") && !$0.contains("/") }) ?? "gateway"
            return ("Hermes 核心服务 (\(tail))", "PID \(pid) · Python 主运行时进程")
        }
        // Extract script filename if node/python/sh
        for arg in args.dropFirst() where !arg.hasPrefix("-") && !arg.contains("\n") {
            if arg.contains("/") || arg.hasSuffix(".py") || arg.hasSuffix(".js") || arg.hasSuffix(".mjs") || arg.hasSuffix(".sh") {
                let scriptBase = URL(fileURLWithPath: arg).lastPathComponent
                if !scriptBase.isEmpty && scriptBase != binName {
                    return ("\(scriptBase) (\(binName))", "PID \(pid) · \(arg)")
                }
            }
        }
        return (binName, "PID \(pid) · \(path)")
    }

    private static func describeProcessRole(name: String, key: String, bundlePath: String?) -> String {
        let low = name.lowercased()
        if low == "chatgpt" { return "OpenAI 桌面端（内置 Codex 常驻引擎与渲染器，闲置可关闭）" }
        if low.contains("antigravity") { return "Antigravity AI 编程 IDE 与语言服务" }
        if low == "orca" { return "Orca 桌面智能工作台" }
        if low.contains("electron (开发)") { return "本地 Electron 定制开发调试实例" }
        if low.contains("hermes") { return "Hermes 本地自动化网关与飞书 MCP 插件" }
        if low.contains("feishu-mcp") { return "飞书开放平台 MCP 工具服务" }
        if name.contains("企业微信") { return "企业微信客户端（已合并内置网页引擎）" }
        if name.contains("微信") || low == "wechat" { return "微信桌面客户端" }
        if name.contains("抖音") { return "抖音桌面客户端" }
        if low.contains("grok") { return "Grok 桌面客户端" }
        if low.contains("cleanmymac") { return "CleanMyMac 后台监控组件（可卸载替代）" }
        if low.contains("safari") { return "macOS 原生浏览器与网页进程" }
        if low.contains("chrome") { return "Google Chrome 浏览器与标签页渲染器" }
        if low.contains("ego") { return "Ego Lite 自动化浏览器" }
        if low.contains("doubao") || name.contains("豆包") { return "豆包桌面客户端" }
        if low.contains("openmenubar") { return "菜单栏浏览器应用" }
        if low.contains("postgres") { return "本地 PostgreSQL 数据库后台服务" }
        if low.contains("redis") { return "本地 Redis 缓存后台服务" }
        if low.contains("fixed-proxy") || low.contains("mihomo") { return "本地网络代理守护进程（关闭将影响代理联网）" }
        if key.hasPrefix("script:") { return "独立高占用脚本与子进程任务（点击关闭仅终止该脚本，不影响其他服务）" }
        if low.hasPrefix("python") { return "Python 独立命令行或自动化脚本进程" }
        if low == "node" { return "Node.js 本地开发或 MCP 工具服务" }
        if low.contains("vtdecoder") { return "macOS 硬件视频解码加速服务（播放视频时由系统按需调用）" }
        if low.contains("wps") { return "金山 WPS 办公文档套件" }
        if name.contains("快捷指令") || low == "shortcuts" {
            return "macOS 快捷指令（后台索引 AppIntents 时偶发死循环高占内存，闲置可安全关闭）"
        }
        if low.contains("opencode") { return "OpenCode AI 编程命令行客户端" }
        if low == "windowserver" { return "macOS 图形桌面合成核心（系统必需）" }
        return bundlePath ?? "后台命令行进程"
    }

    private static func cleanProcessDisplayName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["npm exec ", "npx ", "pnpm dlx ", "node "] {
            if s.lowercased().hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        if !s.contains(".app"), let firstToken = s.split(separator: " ").first {
            var tok = String(firstToken)
            if tok.contains("/") { tok = URL(fileURLWithPath: tok).lastPathComponent }
            if let atIdx = tok.lastIndex(of: "@"), atIdx != tok.startIndex {
                tok = String(tok[..<atIdx])
            }
            if !tok.isEmpty && (raw.hasPrefix("npm ") || raw.hasPrefix("npx ") || raw.hasPrefix("node ") || raw.count > 26) {
                return tok
            }
        }
        return s
    }

    private static func extractHostedWebContentOwner(_ name: String) -> String? {
        // Matches macOS localized WebKit names like: “企业微信”网页内容 or "Safari" Web Content
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        for suffix in ["网页内容", "Web Content", "Web内容"] where trimmed.hasSuffix(suffix) {
            var core = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            let quotes: Set<Character> = ["“", "”", "\"", "'", "「", "」"]
            while let f = core.first, quotes.contains(f) { core.removeFirst() }
            while let l = core.last, quotes.contains(l) { core.removeLast() }
            if !core.isEmpty { return core }
        }
        return nil
    }

    private static func isGenericDocumentOrExecIcon(bPath: String?, path: String) -> Bool {
        if bPath == nil { return true }
        if path.contains("WebKit.framework") || path.hasSuffix(".xpc") { return true }
        return false
    }

    private static func makeModernTerminalSquircleIcon() -> NSImage {
        let size = NSSize(width: 32, height: 32)
        return NSImage(size: size, flipped: false) { rect in
            let inset = rect.insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: inset, xRadius: 7, yRadius: 7)
            let grad = NSGradient(starting: NSColor(calibratedWhite: 0.24, alpha: 1.0), ending: NSColor(calibratedWhite: 0.14, alpha: 1.0))
            grad?.draw(in: path, angle: -90)
            NSColor.white.withAlphaComponent(0.14).setStroke()
            path.lineWidth = 0.8
            path.stroke()
            if let sym = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)) {
                let tinted = NSImage(size: sym.size, flipped: false) { sRect in
                    sym.draw(in: sRect)
                    NSColor.white.withAlphaComponent(0.92).setFill()
                    sRect.fill(using: .sourceAtop)
                    return true
                }
                let origin = NSPoint(x: rect.midX - sym.size.width / 2, y: rect.midY - sym.size.height / 2)
                tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
    }
}

extension SystemMonitorEngine {
    func quitApp(_ item: RunningAppMemoryItem, force: Bool = false) {
        guard item.canTerminate else { return }
        let targetId = item.id
        let primaryPid = item.primaryPid
        let allPids = item.pids

        if !force {
            var terminated = false
            if let nsApp = NSRunningApplication(processIdentifier: primaryPid) {
                terminated = nsApp.terminate()
            }
            if !terminated {
                for p in allPids { kill(p, SIGTERM) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                guard let self = self else { return }
                self.refreshAll()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if self.topApps.contains(where: { $0.id == targetId }) {
                        self.pendingForceQuitIds.insert(targetId)
                    } else {
                        self.pendingForceQuitIds.remove(targetId)
                        self.lastMemoryActionNote = "已关闭 \(item.name)"
                    }
                }
            }
        } else {
            if let nsApp = NSRunningApplication(processIdentifier: primaryPid) {
                _ = nsApp.forceTerminate()
            }
            for p in allPids { kill(p, SIGKILL) }
            pendingForceQuitIds.remove(targetId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.lastMemoryActionNote = "已强制退出 \(item.name)"
                self?.refreshAll()
            }
        }
    }

    func reclaimInactiveMemory() {
        guard !isReclaimingMemory else { return }
        isReclaimingMemory = true
        let beforeAvail = memory.availableBytes
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            URLCache.shared.removeAllCachedResponses()
            let cur = Self.readMemory()
            // Gentle bounded pressure pulse (<= 768 MB) to nudge XNU clean file-cache reclamation without swapping
            let targetBytes = Int(min(768 * 1024 * 1024, max(128 * 1024 * 1024, cur.availableBytes / 3)))
            let chunk = 32 * 1024 * 1024
            let count = max(1, targetBytes / chunk)
            var blocks: [UnsafeMutableRawPointer] = []
            for _ in 0..<count {
                if let ptr = malloc(chunk) {
                    memset(ptr, 1, chunk)
                    blocks.append(ptr)
                }
            }
            usleep(120_000)
            for ptr in blocks { free(ptr) }
            blocks.removeAll()

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
            proc.arguments = ["-r", "cache"]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()

            let after = Self.readMemory()
            let gained = max(0, after.availableBytes - beforeAvail)
            DispatchQueue.main.async {
                self?.isReclaimingMemory = false
                self?.memory = after
                self?.lastMemoryActionNote = gained > 10_485_760
                    ? "已回收 \(ByteFmt.string(gained)) 可清除缓存 · 可用 \(ByteFmt.string(after.availableBytes))"
                    : "可清除缓存已回收 · 当前可用 \(ByteFmt.string(after.availableBytes))"
                self?.refreshAll()
            }
        }
    }
}

extension SystemMonitorEngine {
    func toggleGroupExpanded(_ groupId: String) {
        if expandedGroupIds.contains(groupId) {
            expandedGroupIds.remove(groupId)
            showAllSubProcsIds.remove(groupId)
        } else {
            expandedGroupIds.insert(groupId)
        }
    }

    func quitSingleProcess(_ sub: SubProcessItem, force: Bool = false) {
        guard sub.canTerminate else { return }
        let targetPid = sub.pid
        if !force {
            kill(targetPid, SIGTERM)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
                guard let self = self else { return }
                if kill(targetPid, 0) == 0 {
                    self.pendingForceKillPids.insert(targetPid)
                } else {
                    self.pendingForceKillPids.remove(targetPid)
                    self.lastMemoryActionNote = "已结束子进程 \(sub.title) (PID \(targetPid))"
                }
                self.refreshAll()
            }
        } else {
            kill(targetPid, SIGKILL)
            pendingForceKillPids.remove(targetPid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.lastMemoryActionNote = "已强制结束 \(sub.title) (PID \(targetPid))"
                self?.refreshAll()
            }
        }
    }
}
