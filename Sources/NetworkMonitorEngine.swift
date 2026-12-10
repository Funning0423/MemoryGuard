import AppKit
import Darwin
import Foundation
import SystemConfiguration

struct AppNetTrafficItem: Identifiable {
    var id: String { name }
    let name: String
    let icon: NSImage
    let speedBytesPerSec: Double
    let totalBytes: UInt64
}

/// Ported & optimized from Nspm26: zero-subprocess primary-interface speed reader + on-demand non-blocking NettopSampler.
final class NetworkSpeedEngine: ObservableObject {
    static let shared = NetworkSpeedEngine()

    @Published var downloadBytesPerSec: Double = 0
    @Published var uploadBytesPerSec: Double = 0
    @Published var sessionDownloadTotal: UInt64 = 0
    @Published var sessionUploadTotal: UInt64 = 0
    @Published var activeAppsBySpeed: [AppNetTrafficItem] = []
    @Published var topAppsByTotal: [AppNetTrafficItem] = []
    @Published var primaryInterfaceName: String = "en0"
    @Published var localIPv4: String = "-"

    @Published var showMenuBarSpeed: Bool = UserDefaults.standard.object(forKey: "mg_showMenuSpeed") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showMenuBarSpeed, forKey: "mg_showMenuSpeed")
            NotificationCenter.default.post(name: .toggleMenuBarExtraChanged, object: nil)
            onMenuBarTitleNeedsUpdate?()
        }
    }
    @Published var showDownloadInMenu: Bool = UserDefaults.standard.object(forKey: "mg_showMenuDown") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showDownloadInMenu, forKey: "mg_showMenuDown"); onMenuBarTitleNeedsUpdate?() }
    }
    @Published var showUploadInMenu: Bool = UserDefaults.standard.object(forKey: "mg_showMenuUp") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showUploadInMenu, forKey: "mg_showMenuUp"); onMenuBarTitleNeedsUpdate?() }
    }
    @Published var dualLineMenuSpeed: Bool = UserDefaults.standard.object(forKey: "mg_dualLineSpeed") as? Bool ?? false {
        didSet { UserDefaults.standard.set(dualLineMenuSpeed, forKey: "mg_dualLineSpeed"); onMenuBarTitleNeedsUpdate?() }
    }
    @Published var menuSpeedFontSize: Double = UserDefaults.standard.object(forKey: "mg_speedFontSize") as? Double ?? 13.0 {
        didSet { UserDefaults.standard.set(menuSpeedFontSize, forKey: "mg_speedFontSize"); onMenuBarTitleNeedsUpdate?() }
    }

    var onMenuBarTitleNeedsUpdate: (() -> Void)?

    private var speedTimer: Timer?
    private var prevIfBytes: (ts: TimeInterval, iface: String, rx: UInt64, tx: UInt64)?
    private var detailSubscribers: Int = 0
    private var nettopInFlight: Bool = false
    private var prevProcBytes: [String: UInt64] = [:]
    private var prevProcSampleAt: TimeInterval?
    private var cumulativeByApp: [String: UInt64] = [:]
    private let nettopQueue = DispatchQueue(label: "com.funning0423.memory-guard.nettop", qos: .utility)

    func startMenuBarTickerIfNeeded() {
        guard speedTimer == nil else { return }
        tickInterfaceSpeed()
        let t = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.tickInterfaceSpeed()
        }
        RunLoop.current.add(t, forMode: .common)
        speedTimer = t
    }

    func beginDetailSampling() {
        detailSubscribers += 1
        refreshInterfaceMetadata()
        sampleNettopOnce()
    }

    func endDetailSampling() {
        detailSubscribers = max(0, detailSubscribers - 1)
    }

    func resetTrafficCounters() {
        sessionDownloadTotal = 0
        sessionUploadTotal = 0
        cumulativeByApp.removeAll()
        topAppsByTotal.removeAll()
    }

    func formattedMenuBarShort(_ bytesPerSec: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var v = max(0, bytesPerSec)
        var idx = 0
        while v >= 1024.0 && idx < units.count - 1 {
            v /= 1024.0
            idx += 1
        }
        if idx >= 2 && v < 10.0 {
            return String(format: "%.1f %@", v, units[idx])
        }
        return "\(Int(round(v))) \(units[idx])"
    }

    private func tickInterfaceSpeed() {
        let iface = Self.resolvePrimaryInterface()
        let (rx, tx) = Self.readLinkBytes(interfaceName: iface)
        let now = ProcessInfo.processInfo.systemUptime

        if let prev = prevIfBytes, prev.iface == iface, now > prev.ts + 0.2 {
            let dt = now - prev.ts
            let dRx = rx >= prev.rx ? (rx - prev.rx) : 0
            let dTx = tx >= prev.tx ? (tx - prev.tx) : 0
            downloadBytesPerSec = Double(dRx) / dt
            uploadBytesPerSec = Double(dTx) / dt
            sessionDownloadTotal &+= dRx
            sessionUploadTotal &+= dTx
        }
        prevIfBytes = (now, iface, rx, tx)
        onMenuBarTitleNeedsUpdate?()

        if detailSubscribers > 0 {
            sampleNettopOnce()
        }
    }

    private func refreshInterfaceMetadata() {
        let iface = Self.resolvePrimaryInterface()
        primaryInterfaceName = iface.isEmpty ? "en0" : iface
        localIPv4 = Self.readIPv4(interfaceName: primaryInterfaceName) ?? "-"
    }

    static func resolvePrimaryInterface() -> String {
        if let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let name = global["PrimaryInterface"] as? String, !name.isEmpty {
            return name
        }
        return "en0"
    }

    static func readLinkBytes(interfaceName: String) -> (rx: UInt64, tx: UInt64) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
        defer { freeifaddrs(first) }
        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let name = String(cString: cur.pointee.ifa_name)
            if (interfaceName.isEmpty && !name.hasPrefix("lo")) || name == interfaceName {
                if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                   let data = cur.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                    rx &+= UInt64(data.pointee.ifi_ibytes)
                    tx &+= UInt64(data.pointee.ifi_obytes)
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return (rx, tx)
    }

    static func readIPv4(interfaceName: String) -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            if String(cString: cur.pointee.ifa_name) == interfaceName,
               let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                var sa = addr.pointee
                if getnameinfo(&sa, socklen_t(sa.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let s = String(cString: host)
                    if !s.isEmpty { return s }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return nil
    }
}

extension NetworkSpeedEngine {
    func sampleNettopOnce() {
        guard !nettopInFlight else { return }
        nettopInFlight = true
        nettopQueue.async { [weak self] in
            defer { DispatchQueue.main.async { self?.nettopInFlight = false } }
            let startedAt = ProcessInfo.processInfo.systemUptime
            guard let rows = Self.runBoundedNettop(deadline: startedAt + 1.8) else { return }

            DispatchQueue.main.async {
                guard let self = self else { return }
                let dt = self.prevProcSampleAt.map { max(0.2, startedAt - $0) } ?? 0
                var appSpeedAcc: [String: (speed: Double, pid: pid_t)] = [:]
                var nextProcBytes: [String: UInt64] = [:]

                for r in rows {
                    let key = "\(r.name).\(r.pid)"
                    let tot = r.bytesIn &+ r.bytesOut
                    nextProcBytes[key] = tot
                    if dt > 0, let prev = self.prevProcBytes[key], tot > prev {
                        let diff = tot - prev
                        let appName = Self.resolveAppName(procName: r.name, pid: r.pid)
                        let sp = Double(diff) / dt
                        if var ex = appSpeedAcc[appName] {
                            ex.speed += sp
                            appSpeedAcc[appName] = ex
                        } else {
                            appSpeedAcc[appName] = (sp, r.pid)
                        }
                        self.cumulativeByApp[appName, default: 0] &+= diff
                    }
                }
                self.prevProcBytes = nextProcBytes
                self.prevProcSampleAt = startedAt

                let genericIcon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/CoreTypes.bundle")
                self.activeAppsBySpeed = appSpeedAcc.map { (name, info) in
                    let ic = NSRunningApplication(processIdentifier: info.pid)?.icon ?? genericIcon
                    return AppNetTrafficItem(name: name, icon: ic, speedBytesPerSec: info.speed, totalBytes: self.cumulativeByApp[name] ?? 0)
                }
                .sorted { $0.speedBytesPerSec > $1.speedBytesPerSec }
                .prefix(6)
                .map { $0 }

                self.topAppsByTotal = self.cumulativeByApp.map { (name, bytes) in
                    let matchedIcon = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.icon ?? genericIcon
                    return AppNetTrafficItem(name: name, icon: matchedIcon, speedBytesPerSec: 0, totalBytes: bytes)
                }
                .sorted { $0.totalBytes > $1.totalBytes }
                .prefix(6)
                .map { $0 }
            }
        }
    }

    private static func resolveAppName(procName: String, pid: pid_t) -> String {
        if let app = NSRunningApplication(processIdentifier: pid), let loc = app.localizedName, !loc.isEmpty {
            return loc
        }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
            let p = String(cString: pathBuf)
            if let r = p.range(of: ".app/") {
                let bundle = String(p[..<r.upperBound].dropLast())
                return URL(fileURLWithPath: bundle).deletingPathExtension().lastPathComponent
            }
        }
        return procName.replacingOccurrences(of: " Helper", with: "").trimmingCharacters(in: .whitespaces)
    }

    private struct RawNetRow { let name: String; let pid: pid_t; let bytesIn: UInt64; let bytesOut: UInt64 }

    private static let nettopRegex = try! NSRegularExpression(pattern: #"^\d{2}:\d{2}:\d{2}\.\d+\s+(.+?)\.(\d+)\s+(\d+)\s+(\d+)"#)

    private static func runBoundedNettop(deadline: TimeInterval) -> [RawNetRow]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        proc.arguments = ["-P", "-n", "-l", "1", "-x"]
        let pipe = Pipe()
        let outHandle = pipe.fileHandleForReading
        let fd = outHandle.fileDescriptor
        defer { outHandle.closeFile() }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { return nil }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        defer {
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            proc.waitUntilExit()
        }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while ProcessInfo.processInfo.systemUptime < deadline {
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                if data.count + n > 2_097_152 { return nil }
                data.append(contentsOf: buf.prefix(n))
            } else if n == 0 {
                if !proc.isRunning { break }
                _ = Darwin.poll(nil, 0, 20)
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = Darwin.poll(&pfd, 1, 20)
            } else if errno != EINTR {
                return nil
            }
        }
        guard let str = String(data: data, encoding: .utf8) else { return nil }
        let rows: [RawNetRow] = str.split(whereSeparator: \.isNewline).compactMap { lineSub in
            let line = String(lineSub)
            let range = NSRange(line.startIndex..., in: line)
            guard let m = nettopRegex.firstMatch(in: line, range: range),
                  let r1 = Range(m.range(at: 1), in: line),
                  let r2 = Range(m.range(at: 2), in: line),
                  let r3 = Range(m.range(at: 3), in: line),
                  let r4 = Range(m.range(at: 4), in: line),
                  let pid = pid_t(line[r2]),
                  let bin = UInt64(line[r3]),
                  let bout = UInt64(line[r4]) else { return nil }
            return RawNetRow(name: String(line[r1]), pid: pid, bytesIn: bin, bytesOut: bout)
        }
        return rows.isEmpty ? nil : rows
    }
}
