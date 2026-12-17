import AppKit
import Darwin
import Foundation
import Security
import SwiftUI

enum AppLanguageMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case zhHans = "zh-Hans"
    case en = "en"
    var id: String { rawValue }
}

extension Notification.Name {
    static let appLanguageDidChange = Notification.Name("mg_appLanguageDidChange")
}

final class AppLanguageManager: ObservableObject {
    static let shared = AppLanguageManager()
    private let defaultsKey = "mg_app_language"

    @Published var mode: AppLanguageMode {
        didSet {
            guard oldValue != mode else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
            recomputeEffectiveLanguage(notify: true)
        }
    }

    @Published private(set) var isEnglish: Bool = false

    private init() {
        let saved = UserDefaults.standard.string(forKey: defaultsKey) ?? "auto"
        let resolvedMode = AppLanguageMode(rawValue: saved) ?? .auto
        self.mode = resolvedMode
        self.isEnglish = Self.resolveIsEnglish(for: resolvedMode)
        syncGuardConfigLanguage()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLocaleChange),
            name: NSLocale.currentLocaleDidChangeNotification,
            object: nil
        )
    }

    @objc private func handleLocaleChange() {
        if mode == .auto {
            recomputeEffectiveLanguage(notify: true)
        }
    }

    static func resolveIsEnglish(for mode: AppLanguageMode) -> Bool {
        switch mode {
        case .zhHans: return false
        case .en: return true
        case .auto:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return !preferred.hasPrefix("zh")
        }
    }

    var effectiveLangCode: String {
        isEnglish ? "en" : "zh"
    }

    private func recomputeEffectiveLanguage(notify: Bool) {
        let next = Self.resolveIsEnglish(for: mode)
        isEnglish = next
        syncGuardConfigLanguage()
        if notify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .appLanguageDidChange, object: nil)
            }
        }
    }

    private func syncGuardConfigLanguage() {
        let dirURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/macos-cleaner-skill")
        let cfgURL = dirURL.appendingPathComponent("guard_config.json")
        var obj: [String: Any] = [:]
        if let data = try? Data(contentsOf: cfgURL),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj = parsed
        }
        obj["language"] = mode.rawValue
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: cfgURL, options: .atomic)
        }
    }
}

@inline(__always)
func L(_ zh: String, _ en: String) -> String {
    AppLanguageManager.shared.isEnglish ? en : zh
}

/// Secure Keychain storage for sensitive credentials (migrates & wipes legacy plaintext UserDefaults).
enum KeychainStore {
    private static let service = "com.funning0423.memory-guard"

    static func readSecret(account: String, legacyDefaultsKey: String? = nil) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let str = String(data: data, encoding: .utf8) {
            if let legacy = legacyDefaultsKey, UserDefaults.standard.object(forKey: legacy) != nil {
                UserDefaults.standard.removeObject(forKey: legacy)
            }
            return str
        }
        if let legacy = legacyDefaultsKey,
           let oldVal = UserDefaults.standard.string(forKey: legacy),
           !oldVal.isEmpty {
            saveSecret(oldVal, account: account)
            UserDefaults.standard.removeObject(forKey: legacy)
            return oldVal
        }
        return ""
    }

    static func saveSecret(_ value: String, account: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        SecItemAdd(addQuery as CFDictionary, nil)
    }
}

/// Authenticates local cross-process banner notifications so untrusted sandboxed processes cannot spoof banners.
enum IPCAuthToken {
    private static var tokenURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/macos-cleaner-skill/.banner_token")
    }

    static func currentOrCreate() -> String {
        let url = tokenURL
        if let existing = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 24 {
            return existing
        }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        if let data = token.data(using: .utf8) {
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
        return token
    }

    static func verify(_ candidate: String?) -> Bool {
        guard let cand = candidate, !cand.isEmpty else { return false }
        let expected = currentOrCreate()
        guard cand.utf8.count == expected.utf8.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(cand.utf8, expected.utf8) { diff |= (a ^ b) }
        return diff == 0
    }
}

/// Prevents PID-reuse TOCTOU kills, negative/zero group kills (`kill(0)` / `kill(-1)`), and cross-UID signaling.
enum SafeProcessKiller {
    static func procStartSec(_ pid: pid_t) -> UInt64? {
        guard pid > 1 else { return nil }
        var bsd = proc_bsdinfo()
        let sz = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sz) == sz else { return nil }
        return bsd.pbi_start_tvsec
    }

    @discardableResult
    static func sendSignal(_ sig: Int32, to pid: pid_t, expectedStartSec: UInt64? = nil) -> Bool {
        guard pid > 1, pid != getpid() else { return false }
        var bsd = proc_bsdinfo()
        let sz = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sz) == sz else { return false }
        guard bsd.pbi_uid == getuid() else { return false }
        if let exp = expectedStartSec, exp > 0, bsd.pbi_start_tvsec != exp {
            return false
        }
        return Darwin.kill(pid, sig) == 0
    }
}

/// Bidirectional zero-rescan localizer for `mac_cleaner.py` scan items & `audit.jsonl` historical logs.
enum CleanerTextLocalizer {
    private static let exactTitlePairs: [(zh: String, en: String)] = [
        ("崩溃与诊断报告", "Crash & Diagnostic Reports"),
        ("Google Chrome 网页缓存", "Google Chrome Cache"),
        ("Xcode 编译派生缓存 (DerivedData)", "Xcode DerivedData"),
        ("Apple Swift / Clang 编译模块缓存", "Apple Swift / Clang Module Cache"),
        ("Homebrew 安装包下载缓存", "Homebrew Download Cache"),
        ("Python uv / pip 缓存", "Python uv/pip Cache"),
        ("macOS Python 字节码缓存", "macOS Python Bytecode Cache"),
        ("Node npm 包缓存", "Node npm Cache"),
        ("pnpm 全局虚拟存储无引用包裁剪", "pnpm Store Unreferenced Package Prune"),
        ("Go 编译缓存", "Go Build Cache"),
        ("Cargo (Rust) 下载压缩包与解压缓存", "Cargo (Rust) Registry Cache"),
        ("Gradle (Java/Android) 历史构建与守护日志", "Gradle Build Cache & Daemon Logs"),
        ("Bun 全局安装下载缓存", "Bun Global Install Cache"),
        ("npm 临时暂存与全局日志 (_cacache/tmp & _logs)", "npm Staging & Global Logs"),
        ("Node.js Corepack 包管理器下载缓存", "Node.js Corepack Cache"),
        ("Hermes 打包临时目录与会话浏览器缓存", "Hermes Packager Temp & Browser Cache"),
        ("Codex 孤儿插件暂存与临时目录", "Codex Orphaned Plugin Staging & Temp"),
        ("Grok CLI 会话缓存", "Grok CLI Session Cache"),
        ("Antigravity 浏览器录制与临时草稿缓存", "Antigravity Browser Recording & Scratch Cache"),
        ("Docker 构建缓存裁剪", "Docker Build Cache Prune"),
        ("废纸篓 (~/.Trash)", "User Trash (~/.Trash)"),
        ("微信运行诊断日志", "WeChat Diagnostic Logs"),
        ("企业微信运行诊断日志 (WXWork/Log)", "WeCom Diagnostic Logs (WXWork/Log)"),
        ("企业微信内置浏览器组件缓存", "WeCom Built-in Browser Cache"),
        ("企业微信系统容器缓存", "WeCom Container Cache"),
        ("企业微信崩溃转储报告", "WeCom Crash Reports"),
        ("微信内置浏览器核心缓存 (XWeb)", "WeChat XWeb Browser Core Cache"),
        ("Ollama 本地大模型权重", "Ollama Local LLM Weights"),
        ("HuggingFace 模型与数据集缓存", "HuggingFace Model & Dataset Cache"),
        ("LM Studio 本地大模型文件", "LM Studio Local LLM Weights"),
        ("ModelScope 魔搭社区模型缓存", "ModelScope Model Cache"),
        ("Real-ESRGAN 超分模型缓存", "Real-ESRGAN Upscaler Model Cache"),
        ("Codex 本地内嵌模型缓存", "Codex Embedded Model Cache"),
        ("Hermes 本地语音模型缓存 (Sherpa/SenseVoice)", "Hermes Local Speech Model Cache")
    ]

    private static let bidirectionalPrefixPairs: [(zh: String, en: String)] = [
        ("应用缓存 · ", "App Cache · "),
        ("系统缓存 · ", "App Cache · "),
        ("应用内核缓存 · ", "App Engine Cache · "),
        ("沙盒缓存 · ", "Sandbox Cache · "),
        ("应用日志 · ", "App Logs · "),
        ("运行日志 · ", "App Logs · "),
        ("沙盒应用日志 · ", "Sandbox App Logs · "),
        ("飞书缓存 · ", "Feishu/Lark Cache · "),
        ("WebKit 离线网页缓存 · ", "WebKit Offline Web Cache · "),
        ("未引用 Playwright 浏览器内核 · ", "Unreferenced Playwright Browser · "),
        ("企业微信表情包与动态贴图缓存 ", "WeCom Stickers & Animated Cache "),
        ("企业微信表情缩略图缓存 ", "WeCom Sticker Thumbnails "),
        ("企业微信视频封面缩略图缓存 ", "WeCom Video Cover Thumbnails "),
        ("企业微信链接卡片缩略图缓存 ", "WeCom Link Card Thumbnails "),
        ("企业微信头像缩略图缓存 ", "WeCom Avatar Cache "),
        ("企业微信历史聊天图片本地缓存 ", "WeCom Chat Image Local Cache "),
        ("企业微信历史聊天视频本地缓存 ", "WeCom Chat Video Local Cache "),
        ("企业微信历史接收办公文件缓存 ", "WeCom Received Office Files Cache "),
        ("企业微信历史语音消息缓存 ", "WeCom Voice Messages Cache "),
        ("企业微信内置网盘本地同步缓存 ", "WeCom Drive Sync Cache "),
        ("企业微信网页引擎缓存 ", "WeCom Web Engine Cache "),
        ("企业微信运行诊断日志 ", "WeCom Diagnostic Logs "),
        ("企业微信临时中转目录 ", "WeCom Temp Staging "),
        ("企业微信沙盒临时文件 ", "WeCom Sandbox Temp Files "),
        ("微信内置网页与小程序缓存 ", "WeChat Web & Mini-Program Cache "),
        ("已卸载软件残留 ", "Uninstalled App Leftover "),
        ("下载目录安装包 ", "Downloaded Installer "),
        ("闲置项目依赖/构建 ", "Stale Project Build/Deps ")
    ]

    static func localizeTitle(_ raw: String) -> String {
        let isEn = AppLanguageManager.shared.isEnglish
        for pair in exactTitlePairs {
            if raw == pair.zh || raw == pair.en { return isEn ? pair.en : pair.zh }
        }
        return isEn ? translateTitleToEnglish(raw) : translateTitleToChinese(raw)
    }

    private static func translateTitleToChinese(_ raw: String) -> String {
        var s = raw
        for (zhPre, enPre) in bidirectionalPrefixPairs where s.hasPrefix(enPre) {
            s = zhPre + String(s.dropFirst(enPre.count))
            break
        }
        let legacyEnMap: [(String, String)] = [
            ("User Cache: ", "应用缓存 · "),
            ("Electron Cache: ", "应用内核缓存 · "),
            ("Sandbox Cache: ", "沙盒缓存 · "),
            ("App Logs: ", "应用日志 · "),
            ("Feishu/Lark Cache: ", "飞书缓存 · "),
            ("Unreferenced Playwright Browser: ", "未引用 Playwright 浏览器内核 · "),
            ("WeWork Web Engine Cache ", "企业微信网页引擎缓存 "),
            ("WeWork Logs (WXWork/Log)", "企业微信运行诊断日志 (WXWork/Log)"),
            ("User Trash (~/.Trash)", "废纸篓 (~/.Trash)")
        ]
        for (pre, rep) in legacyEnMap where s.hasPrefix(pre) {
            s = rep + String(s.dropFirst(pre.count))
            break
        }
        if s.hasPrefix("Old Installer (") {
            let rest = String(s.dropFirst("Old Installer (".count))
            if let r = rest.range(of: "d): ") {
                let days = String(rest[..<r.lowerBound])
                let file = String(rest[r.upperBound...])
                return "下载目录安装包 (\(days)天前) · \(file)"
            }
        }
        if s.hasPrefix("Unavailable CoreSimulators (") {
            return s.replacingOccurrences(of: "Unavailable CoreSimulators (", with: "旧版不可用模拟器 (")
                .replacingOccurrences(of: " devices)", with: " 台)")
        }
        if s.hasPrefix("APFS Local Snapshots (") {
            return s.replacingOccurrences(of: "APFS Local Snapshots (", with: "APFS 本地时间机器快照 (")
                .replacingOccurrences(of: " found)", with: " 个)")
        }
        return s.replacingOccurrences(of: "/Auto-Update Package Cache", with: "/自动更新安装包缓存")
            .replacingOccurrences(of: "d ago)", with: "天前)")
            .replacingOccurrences(of: "(Recent)", with: "(近期)")
            .replacingOccurrences(of: "d inactive):", with: "天未动):")
            .replacingOccurrences(of: "(App Support)", with: "(应用支持数据)")
            .replacingOccurrences(of: "(Sandbox Container)", with: "(沙盒容器)")
            .replacingOccurrences(of: "(App Cache)", with: "(应用缓存)")
            .replacingOccurrences(of: "(Saved Window State)", with: "(窗口恢复状态)")
    }

    private static func translateTitleToEnglish(_ raw: String) -> String {
        var s = raw
        for (zhPre, enPre) in bidirectionalPrefixPairs where s.hasPrefix(zhPre) {
            s = enPre + String(s.dropFirst(zhPre.count))
            break
        }
        s = s.replacingOccurrences(of: "/自动更新安装包缓存", with: "/Auto-Update Package Cache")
            .replacingOccurrences(of: "天前)", with: "d ago)")
            .replacingOccurrences(of: "(近期)", with: "(Recent)")
            .replacingOccurrences(of: "天未动):", with: "d inactive):")
            .replacingOccurrences(of: "(应用支持数据)", with: "(App Support)")
            .replacingOccurrences(of: "(沙盒容器)", with: "(Sandbox Container)")
            .replacingOccurrences(of: "(应用缓存)", with: "(App Cache)")
            .replacingOccurrences(of: "(窗口恢复状态)", with: "(Saved Window State)")
        return s
    }

    static func localizeNote(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if !AppLanguageManager.shared.isEnglish { return raw }
        if raw.contains("需确认：聊天文字保留，仅释放已下载原图") {
            return "Confirm: Keeps chat text, removes downloaded full-size images (expired cloud images cannot be re-downloaded)"
        }
        if raw.contains("需确认：聊天文字保留，仅释放已播放视频") {
            return "Confirm: Keeps chat text, removes locally cached chat videos"
        }
        if raw.contains("需确认：请确认重要办公文档已另存") {
            return "Confirm: Ensure important received office files are saved elsewhere before cleaning"
        }
        if raw.contains("需确认：历史语音消息") {
            return "Confirm: Removes cached voice clips"
        }
        if raw.contains("需确认：企业微信微盘") {
            return "Confirm: Removes local WeWork Drive cache (verify local edits are synced)"
        }
        if raw.contains("安全清理：") {
            return "Safe to clean: Regenerates automatically on next use without affecting user data or login state"
        }
        if raw.contains("不会删除任何当前项目依赖") {
            return "Prunes only unreferenced global store packages; active project dependencies remain untouched"
        }
        if raw.contains("已卸载应用") || raw.contains("未检测到对应已安装应用") {
            return "Orphaned data from an uninstalled app (review before permanent removal)"
        }
        if raw.contains("本地大模型") || raw.contains("模型权重") {
            return "Large local AI model weights (re-downloading requires network traffic)"
        }
        return raw
    }

    static func localizeAuditDetail(_ raw: String) -> String {
        let isEn = AppLanguageManager.shared.isEnglish
        if raw.hasPrefix("deleted ") && raw.hasSuffix(" entries") {
            let n = raw.replacingOccurrences(of: "deleted ", with: "").replacingOccurrences(of: " entries", with: "")
            return isEn ? "Cleaned \(n) cache entries" : "已清理 \(n) 个缓存项"
        }
        if raw == "already removed" {
            return isEn ? "Already clean" : "已是干净状态"
        }
        if raw == "permanently deleted" {
            return isEn ? "Permanently cleaned" : "已彻底清理释放"
        }
        if raw.contains("moved to Trash") {
            return isEn ? "Moved safely to Trash" : "已安全移至废纸篓"
        }
        if raw.contains("active JS/Bun/Electron/Orca") || raw.contains("active ") {
            return isEn ? "Active dev/build toolchain running — auto-protected" : "检测到活跃构建/开发环境运行中，已自动保护跳过"
        }
        if raw.contains("running") || raw.contains("guard") {
            return isEn ? "App currently running — auto-protected" : "应用正在运行，已自动保护跳过"
        }
        if raw.contains("excluded from quick-clean") || raw.contains("confirm") {
            return isEn ? "Protected user file — requires manual review" : "含用户文件保护项，需在深度清理中手动确认"
        }
        if raw.contains("BLOCKED by L4 guardrail") {
            return isEn ? "Blocked by L4 system safety guardrail" : "系统安全护栏拦截保护"
        }
        return raw
    }
}
