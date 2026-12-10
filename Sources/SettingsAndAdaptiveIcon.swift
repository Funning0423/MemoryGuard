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

        let persistedKey = UserDefaults.standard.string(forKey: "mg_last_bundle_icon_theme") ?? ""
        guard forceBundleWrite || lastAppliedKey != targetKey || persistedKey != targetKey else { return }
        lastAppliedKey = targetKey
        UserDefaults.standard.set(targetKey, forKey: "mg_last_bundle_icon_theme")

        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app"),
              let finderCopy = iconImage.copy() as? NSImage else { return }
        iconWriteQueue.async {
            NSWorkspace.shared.setIcon(finderCopy, forFile: bundlePath, options: [])
        }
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
    @Published var statusMessage: String = "开源仓库已连接 · 可随时检查新版本"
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
        if !silent { statusMessage = "正在连接 GitHub Releases 检查更新…" }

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
                    if !silent { self.statusMessage = "检查失败：\(err.localizedDescription)" }
                    return
                }
                if let http = resp as? HTTPURLResponse, http.statusCode == 404 {
                    self.latestReleaseURL = nil
                    self.statusMessage = "当前 v\(self.currentVersion) 已是最新开源构建"
                    return
                }
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = obj["tag_name"] as? String else {
                    if !silent { self.statusMessage = "当前 v\(self.currentVersion) 已是最新版本" }
                    return
                }
                let remoteVer = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                if Self.isNewer(remote: remoteVer, current: self.currentVersion) {
                    if let html = obj["html_url"] as? String, let rURL = URL(string: html) {
                        self.latestReleaseURL = rURL
                    }
                    self.statusMessage = "发现新版本 v\(remoteVer)！点击右侧按钮前往下载"
                } else {
                    self.latestReleaseURL = nil
                    self.statusMessage = "当前 v\(self.currentVersion) 已是最新稳定版本"
                }
            }
        }.resume()
    }

    private static func isNewer(remote: String, current: String) -> Bool {
        let rParts = remote.split(separator: ".").compactMap { Int($0) }
        let cParts = current.split(separator: ".").compactMap { Int($0) }
        let count = max(rParts.count, cParts.count)
        for i in 0..<count {
            let r = i < rParts.count ? rParts[i] : 0
            let c = i < cParts.count ? cParts[i] : 0
            if r != c { return r > c }
        }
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
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let nb = obj["notify_on_clean"] as? Bool {
            notifyBanner = nb
        }

        let wlURL = configDir.appendingPathComponent("whitelist.json")
        if let data = try? Data(contentsOf: wlURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let arr = obj["protected_paths"] as? [String] {
            whitelistPaths = arr
        } else {
            whitelistPaths = []
        }
    }

    func applyGuardSettings(historyVM: HistoryViewModel) {
        guard !isApplying else { return }
        isApplying = true
        saveBannerText = nil

        let fm = FileManager.default
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let cfgURL = configDir.appendingPathComponent("guard_config.json")
        var existing: [String: Any] = [:]
        if let data = try? Data(contentsOf: cfgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            existing = obj
        }
        existing["notify_on_clean"] = notifyBanner
        if let out = try? JSONSerialization.data(withJSONObject: existing, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: cfgURL, options: .atomic)
        }

        let script = CleanerScriptLocator.scriptPath
        let en = guardEnabled
        let th = thresholdGB
        let iv = intervalSec

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            if en {
                proc.arguments = [
                    script, "guard", "install",
                    "--threshold-gb", String(format: "%.1f", th),
                    "--recover-gb", String(format: "%.1f", th + 0.5),
                    "--interval-sec", "\(iv)"
                ]
            } else {
                proc.arguments = [script, "guard", "pause"]
            }
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.async {
                self?.isApplying = false
                self?.saveBannerText = en
                    ? String(format: "已生效：可用空间低于 %.1f GB 时由 33 KB C 微哨兵自动触发无感清理", th)
                    : "已暂停低空间自动守护"
                historyVM.reload()
            }
        }
    }

    func addWhitelistFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择受保护免清理目录"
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
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let wlURL = configDir.appendingPathComponent("whitelist.json")
        let obj: [String: Any] = ["protected_paths": whitelistPaths]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
            try? data.write(to: wlURL, options: .atomic)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var historyVM: HistoryViewModel
    @ObservedObject var iconTheme = AppIconThemeManager.shared
    @ObservedObject var netEngine = NetworkSpeedEngine.shared
    @ObservedObject var loginMgr = LaunchAtLoginManager.shared
    @ObservedObject var updater = GitHubAutoUpdater.shared
    @ObservedObject var aiAdvisor = AIProcessAdvisor.shared
    @StateObject private var prefsVM = GuardPreferencesViewModel()
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra: Bool = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("偏好设置 · Preferences")
                        .font(.system(size: 19, weight: .semibold))
                    Text("坚守「极轻量化、零后台负担、系统级稳定」核心定位 — 统一管理亮暗自适应图标、Nspm26 实时网速、自动清理水位与 AI 诊断接口")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                adaptiveIconCard
                menuBarAndNetworkCard
                autoGuardThresholdCard
                startupUpdateAndWhitelistCard
                aiConfigCard
            }
            .padding(22)
        }
        .onAppear { prefsVM.reload() }
    }

    private var adaptiveIconCard: some View {
        settingsCard(icon: "paintbrush.pointed.fill", title: "应用图标亮色 / 暗色自适应 · Adaptive App Icon", subtitle: "与 Orca 同源机制：监听 macOS 外观主题通知，自动切换访达与程序坞图标") {
            HStack(spacing: 18) {
                HStack(spacing: 12) {
                    iconPreviewTile(img: iconTheme.lightPreviewImage, label: "亮色 · 白瓷冰晶", active: !iconTheme.resolvedIsDark)
                    iconPreviewTile(img: iconTheme.darkPreviewImage, label: "暗色 · 黑钛琉璃", active: iconTheme.resolvedIsDark)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Picker("图标外观模式", selection: $iconTheme.themeMode) {
                        Text("跟随 macOS 系统亮暗自动切换（推荐）").tag("auto")
                        Text("始终使用亮色模式图标（极简白瓷）").tag("light")
                        Text("始终使用暗色模式图标（深空黑钛）").tag("dark")
                    }
                    .pickerStyle(.radioGroup)
                    .font(.system(size: 12))

                    Text("当前生效图标：\(iconTheme.resolvedIsDark ? "暗色黑钛版" : "亮色白瓷版")")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func iconPreviewTile(img: NSImage?, label: String, active: Bool) -> some View {
        VStack(spacing: 5) {
            if let nsImg = img {
                Image(nsImage: nsImg)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 54, height: 54)
            } else {
                Image(nsImage: StatusBarIconRenderer.makeBrandBadgeIcon(size: 54))
                    .resizable()
                    .frame(width: 54, height: 54)
            }
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.accentColor : .secondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(active ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1))
    }

    private var menuBarAndNetworkCard: some View {
        settingsCard(icon: "speedometer", title: "菜单栏与 Nspm26 实时网速融合 · Menu Bar & Network Speed", subtitle: "原生 AF_LINK 内核网卡计数器驱动（0 子进程、0% CPU 常驻开销），展开面板按需采样应用网速") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 24) {
                    Toggle("启用顶部菜单栏守护图标", isOn: Binding(
                        get: { showMenuBarExtra },
                        set: { val in
                            showMenuBarExtra = val
                            NotificationCenter.default.post(name: .toggleMenuBarExtraChanged, object: nil)
                        }
                    ))
                    Toggle("在菜单栏实时显示网速 (Nspm26)", isOn: $netEngine.showMenuBarSpeed)
                        .disabled(!showMenuBarExtra)
                }
                .font(.system(size: 12.5))

                HStack(spacing: 20) {
                    Toggle("显示下载速度 ↓", isOn: $netEngine.showDownloadInMenu)
                    Toggle("显示上传速度 ↑", isOn: $netEngine.showUploadInMenu)
                    Toggle("上下双行紧凑排版", isOn: $netEngine.dualLineMenuSpeed)
                        .disabled(!(netEngine.showDownloadInMenu && netEngine.showUploadInMenu))
                    Spacer()
                    Button("重置本次流量统计") { netEngine.resetTrafficCounters() }
                        .controlSize(.small)
                }
                .font(.system(size: 12))
                .disabled(!showMenuBarExtra || !netEngine.showMenuBarSpeed)
            }
        }
    }

    private var autoGuardThresholdCard: some View {
        settingsCard(icon: "shield.checkered", title: "低空间自动清理守护 · Auto-Clean Threshold", subtitle: "平时 0 MB 驻留内存；仅当磁盘可用空间跌破设定水位时由 33 KB C 微哨兵唤醒安全清理") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("开启低空间自动清理守护", isOn: $prefsVM.guardEnabled)
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Toggle("自动清理完成后右上角毛玻璃横幅提醒", isOn: $prefsVM.notifyBanner)
                        .font(.system(size: 12))
                }

                HStack(spacing: 14) {
                    Text(String(format: "触发水位：< %.1f GB", prefsVM.thresholdGB))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .frame(width: 132, alignment: .leading)
                    Slider(value: $prefsVM.thresholdGB, in: 2.0...32.0, step: 0.5)
                        .disabled(!prefsVM.guardEnabled)
                    Picker("巡检周期", selection: $prefsVM.intervalSec) {
                        Text("每 1 分钟").tag(60)
                        Text("每 3 分钟").tag(180)
                        Text("每 5 分钟").tag(300)
                        Text("每 10 分钟").tag(600)
                    }
                    .frame(width: 155)
                    .disabled(!prefsVM.guardEnabled)

                    Button(prefsVM.isApplying ? "正在更新…" : "保存并生效") {
                        prefsVM.applyGuardSettings(historyVM: historyVM)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(prefsVM.isApplying)
                }

                if let note = prefsVM.saveBannerText {
                    Text(note).font(.system(size: 11.5)).foregroundStyle(Color.green)
                }
            }
        }
    }
}

extension SettingsView {
    var startupUpdateAndWhitelistCard: some View {
        settingsCard(icon: "arrow.triangle.2.circlepath.circle.fill", title: "自启动、自动更新与白名单保护 · Startup, Updates & Whitelist", subtitle: "支持登录时静默驻留顶部菜单栏、GitHub 开源版本检查及自定义免清理白名单目录") {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 24) {
                    Toggle("开机登录时自动静默启动到菜单栏", isOn: Binding(
                        get: { loginMgr.isEnabled },
                        set: { loginMgr.setEnabled($0) }
                    ))
                    .font(.system(size: 12.5))

                    Toggle("每 24 小时静默检查 GitHub 新版本", isOn: $updater.autoCheckEnabled)
                        .font(.system(size: 12.5))
                }

                HStack(spacing: 10) {
                    Text("当前版本 v\(updater.currentVersion) · \(updater.statusMessage)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let relURL = updater.latestReleaseURL {
                        Button("下载新版本…") { NSWorkspace.shared.open(relURL) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    Button(updater.isChecking ? "正在检查…" : "立即检查更新") {
                        updater.checkForUpdates(silent: false)
                    }
                    .controlSize(.small)
                    .disabled(updater.isChecking)

                    Button("GitHub 开源主页") {
                        if let u = URL(string: "https://github.com/\(updater.repoSlug)") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)
                }

                Divider()

                HStack {
                    Text("清理保护白名单（自动守护与一键清理均严格跳过以下路径）")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button("添加保护目录…") { prefsVM.addWhitelistFolder() }
                        .controlSize(.small)
                }

                if prefsVM.whitelistPaths.isEmpty {
                    Text("当前使用系统默认安全白名单（运行态数据库、锁文件与在用开发容器均自动受保护）。")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    VStack(spacing: 4) {
                        ForEach(prefsVM.whitelistPaths, id: \.self) { path in
                            HStack {
                                Image(systemName: "lock.shield").font(.system(size: 11)).foregroundStyle(Color.green)
                                Text(path).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("移除") { prefsVM.removeWhitelistPath(path) }
                                    .buttonStyle(.borderless)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.red)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                        }
                    }
                }
            }
        }
    }

    var aiConfigCard: some View {
        settingsCard(icon: "sparkles", title: "「问问 AI」进程诊断引擎 · Ask AI Process Inspector", subtitle: "内置零延迟离线专家知识库（开箱即用，自动脱敏密钥参数）；可选接入任意 OpenAI 兼容接口（OpenAI / DeepSeek / 本地 Ollama）") {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("API Base URL").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        TextField("https://api.openai.com/v1 或 http://127.0.0.1:11434/v1", text: $aiAdvisor.apiBaseURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("模型名称 (Model)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        TextField("gpt-4o-mini / deepseek-chat / qwen2.5", text: $aiAdvisor.apiModel)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .frame(width: 210)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("API Key（仅保存在本机 UserDefaults，所有进程命令行凭证在发送前均自动脱敏为 <REDACTED>）")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    SecureField("sk-...（未填写时仍可使用内置离线进程专家诊断）", text: $aiAdvisor.apiKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                }
            }
        }
    }

    func settingsCard<Content: View>(icon: String, title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Divider()
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
