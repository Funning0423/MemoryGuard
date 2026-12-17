import AppKit
import Foundation
import SwiftUI

extension Notification.Name {
    static let appIconDidChange = Notification.Name("mg_appIconDidChange")
}

/// Follows Orca's adaptive icon architecture: switches both Dock (`NSApp.applicationIconImage`) and Finder bundle icon (`NSWorkspace.setIcon`) between Light & Dark themes automatically.
final class AppIconThemeManager: ObservableObject {
    static let shared = AppIconThemeManager()

    @Published var themeMode: String = UserDefaults.standard.string(forKey: "mg_icon_theme_mode") ?? "auto" {
        didSet {
            UserDefaults.standard.set(themeMode, forKey: "mg_icon_theme_mode")
            applyCurrentTheme(forceBundleWrite: true)
        }
    }
    @Published private(set) var resolvedIsDark: Bool = false

    private let iconWriteQueue = DispatchQueue(label: "com.funning0423.memory-guard.icon-writer", qos: .utility)
    private var lastAppliedKey: String = ""
    private var appearanceObs: NSKeyValueObservation?
    private(set) var lightPreviewImage: NSImage?
    private(set) var darkPreviewImage: NSImage?

    func start() {
        lightPreviewImage = loadBundledIcon(named: "AppIconLight")
        darkPreviewImage = loadBundledIcon(named: "AppIconDark")
        applyCurrentTheme(forceBundleWrite: false)

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleSystemThemeNotification),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )
        appearanceObs = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self?.applyCurrentTheme(forceBundleWrite: false)
            }
        }
    }

    @objc private func handleSystemThemeNotification() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.applyCurrentTheme(forceBundleWrite: false)
        }
    }

    static func systemIsDarkMode() -> Bool {
        if let style = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String {
            return style.lowercased().contains("dark")
        }
        let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua
    }

    func applyCurrentTheme(forceBundleWrite: Bool) {
        let isDark: Bool
        switch themeMode {
        case "light": isDark = false
        case "dark": isDark = true
        default: isDark = Self.systemIsDarkMode()
        }
        resolvedIsDark = isDark

        let targetKey = isDark ? "dark" : "light"
        let iconName = isDark ? "AppIconDark" : "AppIconLight"
        guard let iconImage = (isDark ? darkPreviewImage : lightPreviewImage) ?? loadBundledIcon(named: iconName) else {
            return
        }

        if let dockCopy = iconImage.copy() as? NSImage {
            NSApp.applicationIconImage = dockCopy
        }
        NotificationCenter.default.post(name: .appIconDidChange, object: nil)

        lastAppliedKey = targetKey
        UserDefaults.standard.set(targetKey, forKey: "mg_last_bundle_icon_theme")
    }

    private func loadBundledIcon(named base: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: base, withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return nil
    }
}

final class LaunchAtLoginManager: ObservableObject {
    static let shared = LaunchAtLoginManager()
    private let label = "com.funning0423.memory-guard.login"

    private var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.funning0423.memory-guard.login.plist")
    }

    @Published var isEnabled: Bool = false

    init() {
        isEnabled = FileManager.default.fileExists(atPath: plistURL.path)
    }

    func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            let dir = plistURL.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let execPath = Bundle.main.executablePath ?? "/Applications/内存守护.app/Contents/MacOS/MemoryGuard"
            let dict: [String: Any] = [
                "Label": label,
                "ProgramArguments": [execPath, "--launched-at-login"],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive"
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
                try? data.write(to: plistURL, options: .atomic)
            }
            isEnabled = true
        } else {
            try? fm.removeItem(at: plistURL)
            isEnabled = false
        }
    }
}

final class GitHubAutoUpdater: ObservableObject {
    static let shared = GitHubAutoUpdater()
    let repoSlug = "Funning0423/MemoryGuard"

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.5.0"
    }

    @Published var autoCheckEnabled: Bool = UserDefaults.standard.object(forKey: "mg_auto_check_updates") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCheckEnabled, forKey: "mg_auto_check_updates") }
    }
    @Published var isChecking: Bool = false
    @Published var statusMessage: String = ""
    @Published var latestReleaseURL: URL? = nil

    func checkIfDue() {
        guard autoCheckEnabled else { return }
        let last = UserDefaults.standard.double(forKey: "mg_last_update_check_ts")
        if Date().timeIntervalSince1970 - last >= 86_400 {
            checkForUpdates(silent: true)
        }
    }

    func checkForUpdates(silent: Bool = false) {
        guard !isChecking else { return }
        isChecking = true
        if !silent { statusMessage = L("正在连接 GitHub Releases 检查更新…", "Checking GitHub Releases…") }

        guard let url = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest") else {
            isChecking = false
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isChecking = false
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "mg_last_update_check_ts")

                if let err = err {
                    if !silent { self.statusMessage = L("检查失败：\(err.localizedDescription)", "Update check failed: \(err.localizedDescription)") }
                    return
                }
                if let http = resp as? HTTPURLResponse, http.statusCode == 404 {
                    self.latestReleaseURL = nil
                    self.statusMessage = L("当前 v\(self.currentVersion) 已是最新开源构建", "v\(self.currentVersion) is up to date")
                    return
                }
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = obj["tag_name"] as? String else {
                    if !silent { self.statusMessage = L("当前 v\(self.currentVersion) 已是最新版本", "v\(self.currentVersion) is up to date") }
                    return
                }
                let remoteVer = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                if Self.isNewer(remote: remoteVer, current: self.currentVersion) {
                    if let html = obj["html_url"] as? String,
                       let rURL = URL(string: html),
                       rURL.scheme?.lowercased() == "https",
                       rURL.host?.lowercased() == "github.com" {
                        self.latestReleaseURL = rURL
                    }
                    self.statusMessage = L("发现新版本 v\(remoteVer)！点击右侧下载", "New version v\(remoteVer) available!")
                } else {
                    self.latestReleaseURL = nil
                    self.statusMessage = L("当前 v\(self.currentVersion) 已是最新稳定版本", "v\(self.currentVersion) is the latest release")
                }
            }
        }.resume()
    }

    static func isNewer(remote: String, current: String) -> Bool {
        func normalize(_ raw: String) -> (parts: [Int], isPreRelease: Bool) {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while s.first == "v" || s.first == "V" { s.removeFirst() }
            if let plusIdx = s.firstIndex(of: "+") { s = String(s[..<plusIdx]) }
            let dashSplit = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let core = String(dashSplit.first ?? Substring(s))
            let hasPre = dashSplit.count > 1 && !dashSplit[1].isEmpty
            let rawSegments = core.split(separator: ".", omittingEmptySubsequences: false)
            var nums: [Int] = []
            for seg in rawSegments {
                guard let val = Int(seg), val >= 0 else { return ([], hasPre) }
                nums.append(val)
            }
            return (nums, hasPre)
        }

        let r = normalize(remote)
        let c = normalize(current)
        guard !r.parts.isEmpty, !c.parts.isEmpty else { return false }
        // Never offer pre-release tags to users running stable releases
        if r.isPreRelease && !c.isPreRelease { return false }

        let count = max(r.parts.count, c.parts.count)
        for i in 0..<count {
            let rv = i < r.parts.count ? r.parts[i] : 0
            let cv = i < c.parts.count ? c.parts[i] : 0
            if rv != cv { return rv > cv }
        }
        // Same numeric core: stable release is newer than pre-release of same version
        if !r.isPreRelease && c.isPreRelease { return true }
        return false
    }
}

final class GuardPreferencesViewModel: ObservableObject {
    @Published var guardEnabled: Bool = true
    @Published var thresholdGB: Double = 6.0
    @Published var intervalSec: Int = 180
    @Published var notifyBanner: Bool = true
    @Published var whitelistPaths: [String] = []
    @Published var saveBannerText: String? = nil
    @Published var isApplying: Bool = false

    private var configDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/macos-cleaner-skill")
    }

    init() { reload() }

    func reload() {
        let cfg = GuardSummaryConfig.load()
        guardEnabled = cfg.enabled
        thresholdGB = min(32.0, max(2.0, cfg.thresholdGB))
        intervalSec = [60, 180, 300, 600].contains(cfg.intervalSec) ? cfg.intervalSec : 180

        let cfgURL = configDir.appendingPathComponent("guard_config.json")
        if let data = try? Data(contentsOf: cfgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let nb = obj["notify"] as? Bool {
                notifyBanner = nb
            } else if let nbLegacy = obj["notify_on_clean"] as? Bool {
                notifyBanner = nbLegacy
            }
        }

        var merged: [String] = []
        let wlJSON = configDir.appendingPathComponent("whitelist.json")
        if let data = try? Data(contentsOf: wlJSON),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let arr = obj["protected_paths"] as? [String] {
            for p in arr where !p.isEmpty && !merged.contains(p) { merged.append(p) }
        }
        let wlTxt = configDir.appendingPathComponent("whitelist")
        if let txt = try? String(contentsOf: wlTxt, encoding: .utf8) {
            for line in txt.split(whereSeparator: \.isNewline) {
                let s = line.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty && !s.hasPrefix("#") && !merged.contains(s) { merged.append(s) }
            }
        }
        whitelistPaths = merged
    }

    func applyGuardSettings(historyVM: HistoryViewModel) {
        guard !isApplying else { return }
        isApplying = true
        saveBannerText = nil

        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let cfgURL = configDir.appendingPathComponent("guard_config.json")
        var existing: [String: Any] = [:]
        if let data = try? Data(contentsOf: cfgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            existing = obj
        }
        existing["notify"] = notifyBanner
        existing["language"] = AppLanguageManager.shared.mode.rawValue
        existing.removeValue(forKey: "notify_on_clean")
        if let out = try? JSONSerialization.data(withJSONObject: existing, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: cfgURL, options: .atomic)
        }

        let script = CleanerScriptLocator.scriptPath
        let langArg = AppLanguageManager.shared.effectiveLangCode
        let en = guardEnabled
        let th = thresholdGB
        let iv = intervalSec
        let nbFlag = notifyBanner ? "--notify" : "--no-notify"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            if en {
                proc.arguments = [
                    script, "--lang", langArg, "guard", "install",
                    "--threshold-gb", String(format: "%.1f", th),
                    "--recover-gb", String(format: "%.1f", th + 0.5),
                    "--interval-sec", "\(iv)",
                    nbFlag
                ]
            } else {
                proc.arguments = [script, "--lang", langArg, "guard", "pause"]
            }
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.async {
                self?.isApplying = false
                self?.saveBannerText = en
                    ? String(format: L("✓ 已保存（< %.1f GB）", "✓ Saved (< %.1f GB)"), th)
                    : L("✓ 已暂停", "✓ Paused")
                historyVM.reload()
            }
        }
    }

    func addWhitelistFolder() {
        let panel = NSOpenPanel()
        panel.title = L("选择受保护免清理目录", "Select Protected Whitelist Folder")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path
            if !whitelistPaths.contains(path) {
                whitelistPaths.append(path)
                persistWhitelist()
            }
        }
    }

    func removeWhitelistPath(_ path: String) {
        whitelistPaths.removeAll { $0 == path }
        persistWhitelist()
    }

    private func persistWhitelist() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let wlJSON = configDir.appendingPathComponent("whitelist.json")
        let obj: [String: Any] = ["protected_paths": whitelistPaths]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
            try? data.write(to: wlJSON, options: .atomic)
        }
        let wlTxt = configDir.appendingPathComponent("whitelist")
        let body = whitelistPaths.isEmpty ? "" : (whitelistPaths.joined(separator: "\n") + "\n")
        if let txtData = body.data(using: .utf8) {
            try? txtData.write(to: wlTxt, options: .atomic)
        }
    }
}

struct SettingsView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var historyVM: HistoryViewModel
    @ObservedObject var iconTheme = AppIconThemeManager.shared
    @ObservedObject var netEngine = NetworkSpeedEngine.shared
    @ObservedObject var loginMgr = LaunchAtLoginManager.shared
    @ObservedObject var updater = GitHubAutoUpdater.shared
    @ObservedObject var aiAdvisor = AIProcessAdvisor.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared
    @StateObject private var prefsVM = GuardPreferencesViewModel()
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra: Bool = true
    @AppStorage("showDockIcon") private var showDockIcon: Bool = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("偏好设置", "Settings"))
                    .font(.system(size: 18, weight: .semibold))

                appearanceSection
                menuBarSection
                autoGuardSection
                sentinelSection
                generalSection
                aiSection
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { prefsVM.reload() }
    }

    private var appearanceSection: some View {
        settingGroup(L("外观与语言", "Appearance & Language")) {
            settingRow(L("界面语言", "Interface Language"), note: L("默认自动检测并匹配 macOS 系统语言", "Automatically matches macOS system language by default")) {
                segmentedPills(
                    options: [(L("跟随系统", "System"), AppLanguageMode.auto), ("简体中文", .zhHans), ("English", .en)],
                    selection: $lang.mode
                )
            }
            Divider()
            settingRow(L("应用图标", "App Icon")) {
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        miniIcon(iconTheme.lightPreviewImage, active: !iconTheme.resolvedIsDark)
                        miniIcon(iconTheme.darkPreviewImage, active: iconTheme.resolvedIsDark)
                    }
                    segmentedPills(
                        options: [(L("跟随系统", "Auto"), "auto"), (L("亮色", "Light"), "light"), (L("暗色", "Dark"), "dark")],
                        selection: $iconTheme.themeMode
                    )
                }
            }
        }
    }

    private var menuBarSection: some View {
        settingGroup(L("菜单栏、Dock 与网速", "Menu Bar, Dock & Network Speed")) {
            settingRow(L("菜单栏图标", "Menu Bar Icon")) {
                Toggle(L("菜单栏图标", "Menu Bar Icon"), isOn: Binding(
                    get: { showMenuBarExtra },
                    set: { val in
                        showMenuBarExtra = val
                        NotificationCenter.default.post(name: .toggleMenuBarExtraChanged, object: nil)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            Divider()
            settingRow(L("Dock 栏图标", "Dock Icon")) {
                Toggle(L("Dock 栏图标", "Dock Icon"), isOn: Binding(
                    get: { showDockIcon },
                    set: { val in
                        showDockIcon = val
                        NotificationCenter.default.post(name: .toggleDockIconChanged, object: nil)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            Divider()
            settingRow(L("独立网速显示", "Menu Bar Live Speed")) {
                Toggle(L("独立网速显示", "Menu Bar Live Speed"), isOn: $netEngine.showMenuBarSpeed)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Divider()
            settingRow(L("网速显示项", "Speed Fields")) {
                HStack(spacing: 14) {
                    Toggle(L("下载 ↓", "Down ↓"), isOn: $netEngine.showDownloadInMenu).fixedSize()
                    Toggle(L("上传 ↑", "Up ↑"), isOn: $netEngine.showUploadInMenu).fixedSize()
                    Toggle(L("双行", "Stacked"), isOn: $netEngine.dualLineMenuSpeed)
                        .fixedSize()
                        .disabled(!(netEngine.showDownloadInMenu && netEngine.showUploadInMenu))
                    Button(L("清零流量", "Reset Traffic")) { netEngine.resetTrafficCounters() }
                        .controlSize(.small)
                        .fixedSize()
                }
                .font(.system(size: 12))
                .disabled(!netEngine.showMenuBarSpeed)
            }
            Divider()
            settingRow(L("网速字号", "Speed Font Size")) {
                HStack(spacing: 10) {
                    Slider(value: $netEngine.menuSpeedFontSize, in: 10.0...16.0, step: 0.5)
                        .frame(width: 160)
                    Text(String(format: "%.1f pt", netEngine.menuSpeedFontSize))
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 52, alignment: .trailing)
                }
                .disabled(!netEngine.showMenuBarSpeed)
            }
        }
    }

    private var autoGuardSection: some View {
        settingGroup(L("自动清理", "Low-Disk Auto-Guard")) {
            settingRow(L("低空间自动清理", "Low-Space Auto Clean"), note: L("被动触发机制：平时完全休眠，不占任何运行内存（0 MB 常驻）", "Passive gatekeeper: sleeps completely with 0 MB resident RAM until free disk drops below threshold")) {
                Toggle(L("低空间自动清理", "Low-Space Auto Clean"), isOn: $prefsVM.guardEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Divider()
            settingRow(L("清理完成弹窗提醒", "Completion Notification Banner")) {
                Toggle(L("清理完成弹窗提醒", "Completion Notification Banner"), isOn: $prefsVM.notifyBanner)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!prefsVM.guardEnabled)
            }
            Divider()
            settingRow(L("触发阈值", "Trigger Threshold")) {
                HStack(spacing: 12) {
                    Slider(value: $prefsVM.thresholdGB, in: 2.0...32.0, step: 0.5)
                        .frame(width: 170)
                        .disabled(!prefsVM.guardEnabled)
                    Text(String(format: "< %.1f GB", prefsVM.thresholdGB))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .frame(minWidth: 72, alignment: .trailing)
                }
            }
            Divider()
            settingRow(L("低水位检测间隔", "Check Interval"), note: prefsVM.saveBannerText) {
                HStack(spacing: 10) {
                    segmentedPills(
                        options: [(L("1 分钟", "1m"), 60), (L("3 分钟", "3m"), 180), (L("5 分钟", "5m"), 300), (L("10 分钟", "10m"), 600)],
                        selection: $prefsVM.intervalSec
                    )
                    .disabled(!prefsVM.guardEnabled)

                    Button(prefsVM.isApplying ? L("保存中…", "Saving…") : L("保存设置", "Save")) {
                        prefsVM.applyGuardSettings(historyVM: historyVM)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(prefsVM.isApplying)
                }
            }
        }
    }

    private var sentinelSection: some View {
        settingGroup(L("前瞻内存哨兵与遥测授权", "Memory Sentinel & Local Telemetry")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L("本地内存与进程行为遥测", "Local Memory & Process Telemetry"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(sentinel.telemetryConsentGranted ? L("已勾选同意", "Consented") : L("未授权关闭", "Disabled"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(sentinel.telemetryConsentGranted ? Color.green : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(
                                sentinel.telemetryConsentGranted
                                    ? Color.green.opacity(0.13)
                                    : Color.primary.opacity(0.06)
                            )
                        )
                    Spacer()
                    Toggle(L("本地内存与进程行为遥测", "Local Memory & Process Telemetry"), isOn: Binding(
                        get: { sentinel.telemetryConsentGranted },
                        set: { sentinel.setTelemetryConsentFromSettings($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                ProminentConsentCheckbox(
                    isChecked: sentinel.telemetryConsentGranted,
                    title: L("我同意开启本地内存、进程行为与 Swap 遥测采样", "I consent to local memory, process behavior & swap telemetry"),
                    subtitle: L("100% 纯本机内核计算，0 字节联网上传；取消勾选后立即停止采样并清空内存波形数据", "100% on-device kernel calculation with 0 bytes uploaded; unchecking immediately stops sampling and wipes waveform buffers"),
                    compact: true,
                    onToggle: { sentinel.setTelemetryConsentFromSettings(!sentinel.telemetryConsentGranted) }
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()
            settingRow(L("自动拦截无窗死循环进程", "Auto-Stop Stuck Headless Loops"), note: L("如「快捷指令」后台索引卡死高占 CPU 与内存时自动安全终止", "Automatically terminates stuck headless system indexers (e.g. Shortcuts spin-leaks)")) {
                Toggle(L("自动拦截无窗死循环进程", "Auto-Stop Stuck Headless Loops"), isOn: $sentinel.autoHealStuckSystemIndexers)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!sentinel.telemetryConsentGranted)
            }
            .opacity(sentinel.telemetryConsentGranted ? 1.0 : 0.55)
            Divider()
            settingRow(L("Swap 交换区过载预警", "Swap Overload Alert"), note: L("物理内存耗尽高频借用 SSD 时提醒清场，减少闪存磨损", "Warns when heavy SSD swap paging occurs so you can free RAM and reduce SSD wear")) {
                Toggle(L("Swap 交换区过载预警", "Swap Overload Alert"), isOn: $sentinel.swapAlertEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!sentinel.telemetryConsentGranted)
            }
            .opacity(sentinel.telemetryConsentGranted ? 1.0 : 0.55)
            Divider()
            settingRow(L("Swap 预警阈值", "Swap Alert Threshold")) {
                HStack(spacing: 12) {
                    Slider(value: $sentinel.swapAlertThresholdGB, in: 4.0...16.0, step: 0.5)
                        .frame(width: 170)
                        .disabled(!sentinel.telemetryConsentGranted || !sentinel.swapAlertEnabled)
                    Text(String(format: "≥ %.1f GB", sentinel.swapAlertThresholdGB))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .frame(minWidth: 72, alignment: .trailing)
                }
            }
            .opacity(sentinel.telemetryConsentGranted ? 1.0 : 0.55)
        }
    }
}

extension SettingsView {
    var generalSection: some View {
        settingGroup(L("通用与白名单", "General & Whitelist")) {
            settingRow(L("开机自动启动", "Launch at Login")) {
                Toggle(L("开机自动启动", "Launch at Login"), isOn: Binding(
                    get: { loginMgr.isEnabled },
                    set: { loginMgr.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            Divider()
            settingRow(L("自动检查更新", "Automatic Updates")) {
                HStack(spacing: 10) {
                    if !updater.statusMessage.isEmpty {
                        Text(updater.statusMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("v\(updater.currentVersion)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                    if let relURL = updater.latestReleaseURL {
                        Button(L("下载", "Download")) { NSWorkspace.shared.open(relURL) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                    }
                    Button(updater.isChecking ? L("检查中…", "Checking…") : L("检查更新", "Check Now")) {
                        updater.checkForUpdates(silent: false)
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(updater.isChecking)
                    Button("GitHub") {
                        if let u = URL(string: "https://github.com/\(updater.repoSlug)") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    Toggle(L("自动检查更新", "Automatic Updates"), isOn: $updater.autoCheckEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            Divider()
            settingRow(L("免清理白名单", "Protected Whitelist")) {
                Button(L("添加目录…", "Add Folder…")) { prefsVM.addWhitelistFolder() }
                    .controlSize(.small)
                    .fixedSize()
            }
            if !prefsVM.whitelistPaths.isEmpty {
                VStack(spacing: 4) {
                    ForEach(prefsVM.whitelistPaths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(path).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(L("移除", "Remove")) { prefsVM.removeWhitelistPath(path) }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.red)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }

    var aiSection: some View {
        settingGroup(L("AI 进程诊断", "AI Process Inspector")) {
            settingRow(L("接口地址", "API Base URL")) {
                TextField("https://api.openai.com/v1", text: $aiAdvisor.apiBaseURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: 280)
            }
            Divider()
            settingRow(L("模型名称", "Model Name")) {
                TextField("gpt-4o-mini", text: $aiAdvisor.apiModel)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: 280)
            }
            Divider()
            settingRow(L("API Key（钥匙串加密）", "API Key (Keychain)"), note: L("留空时 100% 使用内置离线专家库；配置后点击「问 AI」仅发送脱敏进程路径与内存指标", "Leave blank for 100% offline diagnostics; when set, Ask AI sends only redacted process metadata over HTTPS")) {
                SecureField(L("选填（加密保存于 macOS 钥匙串）", "Optional (stored in macOS Keychain)"), text: $aiAdvisor.apiKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: 280)
            }
        }
    }

    func miniIcon(_ img: NSImage?, active: Bool) -> some View {
        Group {
            if let nsImg = img {
                Image(nsImage: nsImg).resizable().interpolation(.high)
            } else {
                Image(nsImage: StatusBarIconRenderer.makeBrandBadgeIcon(size: 30)).resizable()
            }
        }
        .frame(width: 30, height: 30)
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? Color.accentColor.opacity(0.14) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(active ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1))
    }

    func settingGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }

    func segmentedPills<T: Equatable>(options: [(String, T)], selection: Binding<T>) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, pair in
                let isSel = (selection.wrappedValue == pair.1)
                Button(action: { selection.wrappedValue = pair.1 }) {
                    Text(pair.0)
                        .font(.system(size: 11.5, weight: isSel ? .semibold : .regular))
                        .foregroundStyle(isSel ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSel ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                                .shadow(color: isSel ? Color.black.opacity(0.08) : .clear, radius: 1.5, x: 0, y: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .fixedSize()
    }

    func settingRow<Content: View>(_ label: String, note: String? = nil, @ViewBuilder trailing: () -> Content) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                if let note = note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
    }
}
