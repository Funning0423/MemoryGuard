import AppKit
import Foundation

enum CleanerScriptLocator {
    static var scriptPath: String {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("scripts/mac_cleaner.py").path,
           FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return "/Applications/内存守护.app/Contents/Resources/scripts/mac_cleaner.py"
    }

    static var gateBinaryPath: String {
        if let bundled = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("disk_guard_gate").path,
           FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return "/Applications/内存守护.app/Contents/MacOS/disk_guard_gate"
    }
}

struct DiskOverview {
    let totalBytes: Int64
    let availableBytes: Int64
    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    static func current() -> DiskOverview {
        var st = statvfs()
        if statvfs("/", &st) == 0 {
            let total = Int64(st.f_blocks) * Int64(st.f_frsize)
            let avail = Int64(st.f_bavail) * Int64(st.f_frsize)
            return DiskOverview(totalBytes: total, availableBytes: avail)
        }
        return DiskOverview(totalBytes: 0, availableBytes: 0)
    }
}

struct GuardSummaryConfig {
    let enabled: Bool
    let thresholdGB: Double
    let intervalSec: Int
    let isCircuitOpen: Bool
    let circuitRemainingMin: Int
    let cooldownRemainingMin: Int
    let retriggerBelowBytes: Int64

    var thresholdBytes: Int64 { Int64(thresholdGB * 1_073_741_824.0) }

    func shouldTriggerImmediately(availableBytes: Int64) -> Bool {
        guard enabled, availableBytes < thresholdBytes else { return false }
        if isCircuitOpen { return false }
        if retriggerBelowBytes > 0 && availableBytes <= retriggerBelowBytes {
            return true
        }
        return cooldownRemainingMin == 0
    }

    static func load() -> GuardSummaryConfig {
        let baseDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/macos-cleaner-skill")
        let cfgURL = baseDir.appendingPathComponent("guard_config.json")
        var en = false
        var th = 6.0
        var iv = 180
        if let data = try? Data(contentsOf: cfgURL) {
            // JSONSerialization can bridge numeric 1 to Bool. Require a JSON boolean.
            struct Policy: Decodable {
                let enabled: Bool?
                let threshold_gb: Double?
                let interval_sec: Int?
            }
            if let policy = try? JSONDecoder().decode(Policy.self, from: data) {
                let threshold = policy.threshold_gb ?? 6.0
                let interval = policy.interval_sec ?? 180
                if threshold > 0, threshold < Double(Int64.max) / 1_073_741_824, interval > 0 {
                    en = policy.enabled == true
                    th = threshold
                    iv = interval
                }
            }
        }

        let muteURL = baseDir.appendingPathComponent("guard_mute_until")
        let stateURL = baseDir.appendingPathComponent("guard_state.json")
        let nowEp = Int(Date().timeIntervalSince1970)
        var cbOpen = false
        var cbMin = 0
        var cdMin = 0
        var retrigger: Int64 = 0

        if let muteRaw = try? String(contentsOf: muteURL, encoding: .utf8) {
            let parts = muteRaw.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            if parts.count >= 2, let rt = Int64(parts[1]) {
                retrigger = rt
            }
        }
        if let stateData = try? Data(contentsOf: stateURL),
           let st = try? JSONSerialization.jsonObject(with: stateData) as? [String: Any] {
            if (st["circuit_open"] as? Bool) == true,
               let cbUntil = (st["circuit_until_epoch"] as? NSNumber)?.intValue,
               cbUntil > nowEp {
                cbOpen = true
                cbMin = max(1, (cbUntil - nowEp + 59) / 60)
            }
            if let cdUntil = (st["cooldown_until_epoch"] as? NSNumber)?.intValue,
               cdUntil > nowEp {
                cdMin = max(1, (cdUntil - nowEp + 59) / 60)
            }
        }

        return GuardSummaryConfig(
            enabled: en, thresholdGB: th, intervalSec: iv,
            isCircuitOpen: cbOpen, circuitRemainingMin: cbMin,
            cooldownRemainingMin: cdMin, retriggerBelowBytes: retrigger
        )
    }
}

struct CleanedEntry: Identifiable {
    let id = UUID()
    let rawId: String
    let title: String
    let status: String // ok | skipped | error
    let sizeText: String
    let detailText: String
}

struct AuditRecord: Identifiable, Hashable {
    let id: String
    let rawAction: String
    let actionTitle: String
    let symbolName: String
    let isAutoGuard: Bool
    let date: Date?
    let timeDisplay: String
    let fullTimeDisplay: String
    let beforeBytes: Int64
    let afterBytes: Int64
    let deltaBytes: Int64
    let cleanedEntries: [CleanedEntry]
    let skippedEntries: [CleanedEntry]

    static func == (lhs: AuditRecord, rhs: AuditRecord) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum ByteFmt {
    static func string(_ bytes: Int64, signed: Bool = false) -> String {
        let sign = bytes < 0 ? "-" : (signed && bytes > 0 ? "+" : "")
        let absVal = Double(abs(bytes))
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = absVal
        var idx = 0
        while v >= 1024.0 && idx < units.count - 1 {
            v /= 1024.0
            idx += 1
        }
        if idx <= 1 {
            return String(format: "%@%.0f %@", sign, v, units[idx])
        }
        if idx == 2 && v >= 100.0 {
            return String(format: "%@%.0f %@", sign, v, units[idx])
        }
        return String(format: "%@%.2f %@", sign, v, units[idx])
    }

    static func compact(_ bytes: Int64) -> String {
        let absVal = Double(abs(bytes))
        let gb = absVal / 1_073_741_824.0
        if gb >= 10.0 {
            return String(format: "%.1f GB", gb)
        }
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = absVal / 1_048_576.0
        if mb >= 10.0 {
            return String(format: "%.0f MB", mb)
        }
        return String(format: "%.1f MB", max(0.1, mb))
    }
}

enum AuditStore {
    static var auditFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/macos-cleaner-skill/audit.jsonl")
    }

    static func loadAll() -> [AuditRecord] {
        guard let fh = try? FileHandle(forReadingFrom: auditFileURL) else { return [] }
        defer { try? fh.close() }
        let maxTailBytes: UInt64 = 393_216
        let totalLen = (try? fh.seekToEnd()) ?? 0
        var startOffset: UInt64 = 0
        if totalLen > maxTailBytes {
            startOffset = totalLen - maxTailBytes
        }
        try? fh.seek(toOffset: startOffset)
        let rawData = fh.readDataToEndOfFile()
        guard var content = String(data: rawData, encoding: .utf8) else { return [] }
        if startOffset > 0, let firstNL = content.firstIndex(of: "\n") {
            content = String(content[content.index(after: firstNL)...])
        }
        let lines = content.split(whereSeparator: \.isNewline)
        var records: [AuditRecord] = []
        for (idx, line) in lines.enumerated() {
            guard let data = String(line).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if (obj["dry_run"] as? Bool) == true { continue }
            records.append(parseRecord(obj, index: idx))
        }
        return records.reversed()
    }

    private static func numBytes(_ obj: [String: Any], byteKey: String, gbKey: String) -> Int64 {
        if let n = obj[byteKey] as? NSNumber { return n.int64Value }
        if let g = obj[gbKey] as? NSNumber { return Int64(g.doubleValue * 1073741824.0) }
        return 0
    }

    private static func mapAction(_ raw: String) -> (String, String, Bool) {
        switch raw {
        case "auto_guard_clean": return (L("低空间自动清理", "Low-Disk Auto Clean"), "bolt.shield.fill", true)
        case "quick_clean": return (L("一键习惯清理", "One-Click Quick Clean"), "sparkles", false)
        case "clean": return (L("定向扫描清理", "Targeted Scan Clean"), "slider.horizontal.3", false)
        case "delete_installers": return (L("安装包镜像清理", "Installer Image Cleanup"), "opticaldiscdrive.fill", false)
        case "gemini_video_intermediates_clean", "clean_codex_old_video_versions": return (L("视频中间素材清理", "Video Intermediates Cleanup"), "film.stack", false)
        case "manual_cache_clean", "safe_non_ai_cleanup", "clean_antigravity_self_junk": return (L("应用专项缓存清理", "App Cache Cleanup"), "internaldrive", false)
        case "backup_and_remove_open_menu_bar", "remove_clean_yiqifengle_repo", "deep_archive_cleanup": return (L("项目归档与空间腾挪", "Project Archive Cleanup"), "archivebox.fill", false)
        case "emergency_tmp_qc_cleanup": return (L("临时渲染目录回收", "Temp Render Cleanup"), "clock.arrow.circlepath", false)
        default: return (L("系统垃圾与缓存清理", "System Junk & Cache Clean"), "trash", false)
        }
    }

    private static func parseDate(_ raw: String) -> (Date?, String, String) {
        let trimmed = String(raw.prefix(19))
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let d = df.date(from: trimmed) else { return (nil, trimmed, trimmed) }
        let cal = Calendar.current
        let isEn = AppLanguageManager.shared.isEnglish
        let fullFmt = DateFormatter()
        fullFmt.locale = Locale(identifier: isEn ? "en_US_POSIX" : "zh_CN")
        fullFmt.dateFormat = isEn ? "MMM d, yyyy HH:mm:ss" : "yyyy年M月d日 HH:mm:ss"
        let shortFmt = DateFormatter()
        shortFmt.locale = Locale(identifier: isEn ? "en_US_POSIX" : "zh_CN")
        if cal.isDateInToday(d) {
            shortFmt.dateFormat = isEn ? "'Today' HH:mm" : "'今天' HH:mm"
        } else if cal.isDateInYesterday(d) {
            shortFmt.dateFormat = isEn ? "'Yesterday' HH:mm" : "'昨天' HH:mm"
        } else {
            shortFmt.dateFormat = isEn ? "MMM d, HH:mm" : "M月d日 HH:mm"
        }
        return (d, shortFmt.string(from: d), fullFmt.string(from: d))
    }

    private static func parseRecord(_ obj: [String: Any], index: Int) -> AuditRecord {
        let rawAction = (obj["action"] as? String) ?? "clean"
        let (title, symbol, isAuto) = mapAction(rawAction)
        let tsStr = (obj["timestamp"] as? String) ?? (obj["ts"] as? String) ?? ""
        let (date, shortTime, fullTime) = parseDate(tsStr)
        let before = numBytes(obj, byteKey: "before_available_bytes", gbKey: "before_gb")
        let after = numBytes(obj, byteKey: "after_available_bytes", gbKey: "after_gb")
        var delta = numBytes(obj, byteKey: "delta_available_bytes", gbKey: "delta_gb")
        if delta == 0, let sb = (obj["size_bytes"] as? NSNumber)?.int64Value { delta = sb }

        var cleaned: [CleanedEntry] = []
        var skipped: [CleanedEntry] = []

        if let resList = obj["results"] as? [[String: Any]] {
            for r in resList {
                let rid = (r["id"] as? String) ?? "-"
                let rtitle = cleanItemTitle((r["title"] as? String) ?? rid)
                let status = (r["status"] as? String) ?? "ok"
                let detail = (r["detail"] as? String) ?? ""
                let est = (r["estimated_bytes"] as? NSNumber)?.int64Value ?? 0
                let sizeText = formatItemSize(id: rid, bytes: est, detail: detail)
                let cleanDetail = summarizeDetail(detail)
                let entry = CleanedEntry(rawId: rid, title: rtitle, status: status, sizeText: sizeText, detailText: cleanDetail)
                if status == "ok" { cleaned.append(entry) } else { skipped.append(entry) }
            }
        } else if let delList = obj["deleted"] as? [[String: Any]] {
            for d in delList {
                let name = (d["name"] as? String) ?? L("项目", "Item")
                let sb = (d["size_bytes"] as? NSNumber)?.int64Value ?? 0
                cleaned.append(CleanedEntry(rawId: name, title: name, status: "ok", sizeText: sb > 0 ? ByteFmt.string(sb) : L("已清理", "Cleaned"), detailText: L("历史构建/中间版本已移除", "Removed old build artifacts")))
            }
        } else if let items = obj["items"] as? [Any] {
            for it in items {
                if let s = it as? String {
                    cleaned.append(CleanedEntry(rawId: s, title: s, status: "ok", sizeText: L("已清理", "Cleaned"), detailText: ""))
                } else if let arr = it as? [Any], arr.count >= 2 {
                    cleaned.append(CleanedEntry(rawId: "\(arr[0])", title: "\(arr[0])", status: "ok", sizeText: "\(arr[1])", detailText: ""))
                }
            }
        }
        return AuditRecord(
            id: "\(index)-\(tsStr)-\(rawAction)", rawAction: rawAction, actionTitle: title, symbolName: symbol,
            isAutoGuard: isAuto, date: date, timeDisplay: shortTime, fullTimeDisplay: fullTime,
            beforeBytes: before, afterBytes: after, deltaBytes: delta,
            cleanedEntries: cleaned, skippedEntries: skipped
        )
    }
}

extension AuditStore {
    static func cleanItemTitle(_ raw: String) -> String {
        CleanerTextLocalizer.localizeTitle(raw)
    }

    static func formatItemSize(id: String, bytes: Int64, detail: String) -> String {
        if id == "dev_pnpm" {
            if detail.contains("No unused packages") || detail.contains("Removed 0 packages") {
                return L("已校验", "Verified")
            }
            for line in detail.split(whereSeparator: \.isNewline) where line.contains("Removed ") && line.contains(" packages") {
                if AppLanguageManager.shared.isEnglish {
                    return String(line).replacingOccurrences(of: " from global virtual store", with: "")
                }
                return String(line).replacingOccurrences(of: "Removed ", with: "裁剪 ").replacingOccurrences(of: " packages from global virtual store", with: " 个包")
            }
        }
        return bytes > 0 ? ByteFmt.string(bytes) : L("已执行", "Executed")
    }

    static func summarizeDetail(_ raw: String) -> String {
        let first = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let localized = CleanerTextLocalizer.localizeAuditDetail(first)
        if localized != first { return localized }
        if first.hasPrefix("Warning: Skipping") {
            return L("已清理可回收安装包缓存（在用链接版本已保留）", "Cleaned stale downloads (active linked versions preserved)")
        }
        if raw.contains("No unused packages found") {
            return L("已扫描全局虚拟存储，当前无孤立依赖包", "Global store verified — no unreferenced packages")
        }
        if first.count > 72 {
            return String(first.prefix(72)) + "…"
        }
        return first
    }
}
