import AppKit
import Foundation

enum CleanerScriptLocator {
    static var scriptPath: String {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("scripts/mac_cleaner.py").path,
           FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/skills/macos-junk-cleaner/scripts/mac_cleaner.py").path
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
        var en = true
        var th = 6.0
        var iv = 180
        if let data = try? Data(contentsOf: cfgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            en = (obj["enabled"] as? Bool) ?? true
            th = (obj["threshold_gb"] as? NSNumber)?.doubleValue ?? 6.0
            iv = (obj["interval_sec"] as? NSNumber)?.intValue ?? 180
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
        guard let content = try? String(contentsOf: auditFileURL, encoding: .utf8) else { return [] }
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
        case "auto_guard_clean": return ("低空间自动清理", "bolt.shield.fill", true)
        case "quick_clean": return ("一键习惯清理", "sparkles", false)
        case "clean": return ("定向扫描清理", "slider.horizontal.3", false)
        case "delete_installers": return ("安装包镜像清理", "opticaldiscdrive.fill", false)
        case "gemini_video_intermediates_clean", "clean_codex_old_video_versions": return ("视频中间素材清理", "film.stack", false)
        case "manual_cache_clean", "safe_non_ai_cleanup", "clean_antigravity_self_junk": return ("应用专项缓存清理", "internaldrive", false)
        case "backup_and_remove_open_menu_bar", "remove_clean_yiqifengle_repo", "deep_archive_cleanup": return ("项目归档与空间腾挪", "archivebox.fill", false)
        case "emergency_tmp_qc_cleanup": return ("临时渲染目录回收", "clock.arrow.circlepath", false)
        default: return ("系统垃圾与缓存清理", "trash", false)
        }
    }

    private static func parseDate(_ raw: String) -> (Date?, String, String) {
        let trimmed = String(raw.prefix(19))
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let d = df.date(from: trimmed) else { return (nil, trimmed, trimmed) }
        let cal = Calendar.current
        let fullFmt = DateFormatter()
        fullFmt.locale = Locale(identifier: "zh_CN")
        fullFmt.dateFormat = "yyyy年M月d日 HH:mm:ss"
        let shortFmt = DateFormatter()
        shortFmt.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(d) {
            shortFmt.dateFormat = "'今天' HH:mm"
        } else if cal.isDateInYesterday(d) {
            shortFmt.dateFormat = "'昨天' HH:mm"
        } else {
            shortFmt.dateFormat = "M月d日 HH:mm"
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
                let name = (d["name"] as? String) ?? "项目"
                let sb = (d["size_bytes"] as? NSNumber)?.int64Value ?? 0
                cleaned.append(CleanedEntry(rawId: name, title: name, status: "ok", sizeText: sb > 0 ? ByteFmt.string(sb) : "已清理", detailText: "历史构建/中间版本已移除"))
            }
        } else if let items = obj["items"] as? [Any] {
            for it in items {
                if let s = it as? String {
                    cleaned.append(CleanedEntry(rawId: s, title: s, status: "ok", sizeText: "已清理", detailText: ""))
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
        return raw
            .replacingOccurrences(of: "User Cache: ", with: "应用缓存 · ")
            .replacingOccurrences(of: "Electron Cache: ", with: "应用内核缓存 · ")
            .replacingOccurrences(of: "Sandbox Cache: ", with: "沙盒缓存 · ")
            .replacingOccurrences(of: "App Logs: ", with: "应用日志 · ")
            .replacingOccurrences(of: "pnpm Content-Addressable Store (Prune Unreferenced)", with: "pnpm 全局存储无引用包裁剪")
            .replacingOccurrences(of: "Homebrew Download Cache", with: "Homebrew 安装包下载缓存")
            .replacingOccurrences(of: "WeChat Library Cache", with: "微信系统缓存 (Library Cache)")
            .replacingOccurrences(of: "Codex Temp Files (~/.codex/.tmp)", with: "Codex 临时运行文件")
            .replacingOccurrences(of: "Codex Cache (~/.codex/cache)", with: "Codex 缓存")
    }

    static func formatItemSize(id: String, bytes: Int64, detail: String) -> String {
        if id == "dev_pnpm" {
            if detail.contains("No unused packages") || detail.contains("Removed 0 packages") {
                return "已校验"
            }
            for line in detail.split(whereSeparator: \.isNewline) where line.contains("Removed ") && line.contains(" packages") {
                return String(line).replacingOccurrences(of: "Removed ", with: "裁剪 ").replacingOccurrences(of: " packages from global virtual store", with: " 个包")
            }
        }
        return bytes > 0 ? ByteFmt.string(bytes) : "已执行"
    }

    static func summarizeDetail(_ raw: String) -> String {
        let first = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if first.hasPrefix("deleted ") && first.hasSuffix(" entries") {
            let n = first.replacingOccurrences(of: "deleted ", with: "").replacingOccurrences(of: " entries", with: "")
            return "已清理 \(n) 个缓存项"
        }
        if raw.contains("strict running guard") {
            return "应用正在运行，已自动保护跳过"
        }
        if first.hasPrefix("Warning: Skipping") {
            return "已清理可回收安装包缓存（在用链接版本已保留）"
        }
        if raw.contains("No unused packages found") {
            return "已扫描全局虚拟存储，当前无孤立依赖包"
        }
        if first.count > 72 {
            return String(first.prefix(72)) + "…"
        }
        return first
    }
}
