import AppKit
import SwiftUI

extension StorageHistoryView {
    @ViewBuilder
    var detailPane: some View {
        if let rec = vm.selectedRecord {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(rec.actionTitle)
                                    .font(.system(size: 18, weight: .semibold))
                                Text(rec.isAutoGuard ? "系统低水位自动触发" : "主动执行")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(rec.isAutoGuard ? Color.accentColor : .secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(rec.isAutoGuard ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06)))
                            }
                            Text(rec.fullTimeDisplay)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        metricCard(label: "清理前可用", value: ByteFmt.string(rec.beforeBytes), highlight: false)
                        metricCard(label: "清理后可用", value: ByteFmt.string(rec.afterBytes), highlight: false)
                        metricCard(label: "净释放空间", value: rec.deltaBytes > 0 ? ByteFmt.string(rec.deltaBytes, signed: true) : "已校验优化", highlight: rec.deltaBytes > 0)
                    }

                    if !rec.cleanedEntries.isEmpty {
                        entriesGroup(title: "已清理项目（\(rec.cleanedEntries.count) 项）", entries: rec.cleanedEntries, isSkipped: false)
                    }

                    if !rec.skippedEntries.isEmpty {
                        entriesGroup(title: "运行态保护跳过（\(rec.skippedEntries.count) 项）", entries: rec.skippedEntries, isSkipped: true)
                    }
                }
                .padding(22)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("暂无清理记录")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func metricCard(label: String, value: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(highlight ? Color.green : .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func entriesGroup(title: String, entries: [CleanedEntry], isSkipped: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, item in
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: isSkipped ? "lock.shield" : "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(isSkipped ? Color.orange.opacity(0.85) : Color.green.opacity(0.85))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            if !item.detailText.isEmpty {
                                Text(item.detailText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(item.sizeText)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)

                    if idx < entries.count - 1 {
                        Divider().padding(.leading, 40)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(0.025))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let bannerController = BannerPanelController()
    private let sharedHistoryVM = HistoryViewModel()
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var speedStatusItem: NSStatusItem?
    private let menuPanelController = MenuBarPanelController()
    private var isBannerOnlyProcess = false
    private var isConfirmedSafeQuit = false
    private var ringTickCounter: Int = 0
    private var cachedRingRatio: Double = 0.55

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        let guardCfgPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/macos-cleaner-skill/guard_config.json").path
        let isFirstEverLaunch = !defaults.bool(forKey: "mg_has_completed_initial_launch")
            && defaults.object(forKey: "mg_last_bundle_icon_theme") == nil
            && defaults.object(forKey: "mg_last_update_check_ts") == nil
            && !FileManager.default.fileExists(atPath: guardCfgPath)
        defaults.set(true, forKey: "mg_has_completed_initial_launch")

        if defaults.object(forKey: "showMenuBarExtra") == nil {
            defaults.set(true, forKey: "showMenuBarExtra")
        }
        if defaults.object(forKey: "showDockIcon") == nil {
            defaults.set(true, forKey: "showDockIcon")
        }
        installMainMenu()
        AppIconThemeManager.shared.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            StorageQuickSnapshotCache.shared.warmIfNeeded()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncMenuBarItem),
            name: .toggleMenuBarExtraChanged, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncDockActivationPolicy),
            name: .toggleDockIconChanged, object: nil
        )
        NetworkSpeedEngine.shared.onMenuBarTitleNeedsUpdate = { [weak self] in
            self?.refreshStatusBarAppearance(sampleMemory: false)
        }

        let args = CommandLine.arguments
        if args.contains("--banner") {
            let title = argValue("--title", in: args) ?? "储存空间已自动优化"
            let subtitle = argValue("--subtitle", in: args) ?? "系统缓存已自动释放，点击查看清理记录"
            let isAlert = args.contains("--alert")
            let myPid = ProcessInfo.processInfo.processIdentifier
            let otherRunning = NSRunningApplication.runningApplications(withBundleIdentifier: "com.funning0423.memory-guard")
                .contains { $0.processIdentifier != myPid && !$0.isTerminated }
            if otherRunning {
                DistributedNotificationCenter.default().postNotificationName(
                    NSNotification.Name("com.funning0423.memory-guard.remoteBanner"),
                    object: nil,
                    userInfo: ["title": title, "subtitle": subtitle, "alert": isAlert ? "1" : "0"],
                    deliverImmediately: true
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    NSApp.terminate(nil)
                }
                return
            }

            isBannerOnlyProcess = true
            NSApp.setActivationPolicy(.accessory)
            bannerController.show(
                title: title,
                subtitle: subtitle,
                isAlert: isAlert,
                onOpenHistory: { [weak self] in
                    self?.isBannerOnlyProcess = false
                    self?.syncMenuBarItem()
                    self?.showMainWindow(initialTab: .history)
                },
                onDismissOnly: {
                    NSApp.terminate(nil)
                }
            )
        } else {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(handleRemoteBannerNotification(_:)),
                name: NSNotification.Name("com.funning0423.memory-guard.remoteBanner"),
                object: nil
            )
            syncMenuBarItem()
            syncDockActivationPolicy()
            GitHubAutoUpdater.shared.checkIfDue()
            if args.contains("--launched-at-login") || args.contains("--background") {
                // Silent background resident mode (login / update / reinstall)
            } else if args.contains("--menu-only") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.togglePopover(nil)
                }
            } else if args.contains("--history") {
                showMainWindow(initialTab: .history)
            } else if args.contains("--open-main") || isFirstEverLaunch {
                showMainWindow(initialTab: .dashboard)
                if args.contains("--open-menu") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.togglePopover(nil)
                    }
                }
            } else {
                // Already installed before: stay quietly in background on update/reinstall/restart
                if args.contains("--open-menu") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.togglePopover(nil)
                    }
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if mainWindow?.isVisible != true {
            showMainWindow(initialTab: nil)
        } else if let win = mainWindow {
            win.orderFrontRegardless()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    private var hasAnyMenuBarItemEnabled: Bool {
        let net = NetworkSpeedEngine.shared
        let wantSpeed = net.showMenuBarSpeed && (net.showDownloadInMenu || net.showUploadInMenu)
        return UserDefaults.standard.bool(forKey: "showMenuBarExtra") || wantSpeed
    }

    private var showDockIconEnabled: Bool {
        if UserDefaults.standard.object(forKey: "showDockIcon") == nil { return true }
        return UserDefaults.standard.bool(forKey: "showDockIcon")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        if isBannerOnlyProcess { return false }
        if SmartCleanViewModel.shared.isInFlightSession { return false }
        return !hasAnyMenuBarItemEnabled && !showDockIconEnabled
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let cleanVM = SmartCleanViewModel.shared
        guard !isBannerOnlyProcess && !isConfirmedSafeQuit && cleanVM.isInFlightSession else {
            return .terminateNow
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "正在执行空间清理，确定要退出吗？"
        alert.informativeText = "当前处理至第 \(min(cleanVM.totalCleanItems, max(1, cleanVM.currentItemIndex))) / \(cleanVM.totalCleanItems) 项。选择「后台继续清理」仅隐藏窗口而不中断任务；若需立即退出，请选择「安全结束并退出」，系统将在当前单文件边界收尾并保存清理日志。"
        alert.addButton(withTitle: "后台继续清理")
        alert.addButton(withTitle: "安全结束并退出")
        alert.addButton(withTitle: "取消")

        NSApp.activate(ignoringOtherApps: true)
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            mainWindow?.orderOut(nil)
            return .terminateCancel
        } else if resp == .alertSecondButtonReturn {
            cleanVM.stopCleaningSafely { [weak self] in
                self?.isConfirmedSafeQuit = true
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateCancel
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isBannerOnlyProcess { return true }
        if !hasAnyMenuBarItemEnabled && !showDockIconEnabled && !SmartCleanViewModel.shared.isInFlightSession {
            NSApp.terminate(nil)
            return true
        }
        sender.orderOut(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if isBannerOnlyProcess { return }
        if !hasAnyMenuBarItemEnabled && !showDockIconEnabled {
            NSApp.terminate(nil)
        }
    }

    @objc private func syncDockActivationPolicy() {
        guard !isBannerOnlyProcess else { return }
        let wantDock = showDockIconEnabled
        if !wantDock && !hasAnyMenuBarItemEnabled {
            UserDefaults.standard.set(true, forKey: "showMenuBarExtra")
            syncMenuBarItem()
        }

        let wasMainVisible = (mainWindow?.isVisible == true)
        let targetPolicy: NSApplication.ActivationPolicy = wantDock ? .regular : .accessory
        let policyChanged = (NSApp.activationPolicy() != targetPolicy)
        if policyChanged {
            NSApp.setActivationPolicy(targetPolicy)
            if wantDock {
                AppIconThemeManager.shared.applyCurrentTheme(forceBundleWrite: false)
            }
            if wasMainVisible, let win = mainWindow {
                DispatchQueue.main.async {
                    guard win.isVisible else { return }
                    win.orderFrontRegardless()
                    win.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "偏好设置…", action: #selector(openPreferencesFromMenu), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏内存守护", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出内存守护", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "窗口")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func openPreferencesFromMenu() {
        showMainWindow(initialTab: .settings)
    }

    @objc private func syncMenuBarItem() {
        let wantShield = UserDefaults.standard.bool(forKey: "showMenuBarExtra") && !isBannerOnlyProcess
        let net = NetworkSpeedEngine.shared
        let wantSpeed = net.showMenuBarSpeed && (net.showDownloadInMenu || net.showUploadInMenu) && !isBannerOnlyProcess

        if wantShield {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.autosaveName = "MemoryGuardShieldItem"
                if let btn = item.button {
                    btn.imagePosition = .imageOnly
                    btn.sendAction(on: [.leftMouseDown])
                    btn.action = #selector(togglePopover(_:))
                    btn.target = self
                }
                self.statusItem = item
            }
        } else {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
            }
            statusItem = nil
        }

        if wantSpeed {
            if speedStatusItem == nil {
                let sItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                sItem.autosaveName = "MemoryGuardSpeedItem"
                if let btn = sItem.button {
                    btn.imagePosition = .noImage
                    btn.sendAction(on: [.leftMouseDown])
                    btn.action = #selector(toggleSpeedPopover(_:))
                    btn.target = self
                }
                self.speedStatusItem = sItem
            }
            net.startMenuBarTickerIfNeeded()
        } else {
            if let sItem = speedStatusItem {
                NSStatusBar.system.removeStatusItem(sItem)
            }
            speedStatusItem = nil
        }

        if !wantShield && !wantSpeed {
            menuPanelController.close()
            if !isBannerOnlyProcess && !showDockIconEnabled {
                UserDefaults.standard.set(true, forKey: "showDockIcon")
                syncDockActivationPolicy()
            }
        } else {
            refreshStatusBarAppearance(sampleMemory: true)
        }
    }

    @objc private func handleRemoteBannerNotification(_ note: Notification) {
        let info = note.userInfo
        let title = (info?["title"] as? String) ?? "内存守护 · 存储已自动优化"
        let subtitle = (info?["subtitle"] as? String) ?? "系统缓存已自动释放，点击查看清理记录"
        let isAlert = ((info?["alert"] as? String) == "1")
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.sharedHistoryVM.reload()
            self.bannerController.show(
                title: title,
                subtitle: subtitle,
                isAlert: isAlert,
                onOpenHistory: { [weak self] in
                    self?.showMainWindow(initialTab: .history)
                },
                onDismissOnly: {}
            )
        }
    }

    private func refreshStatusBarAppearance(sampleMemory: Bool) {
        ringTickCounter += 1
        if sampleMemory || ringTickCounter % 6 == 1 {
            sharedHistoryVM.triggerAutoGuardCheckIfNeeded()
        }
        if !isBannerOnlyProcess && ringTickCounter % 12 == 2 {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                MemorySentinelEngine.shared.evaluatePassiveBackgroundWatchdog { title, subtitle, isAlert in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.bannerController.show(
                            title: title,
                            subtitle: subtitle,
                            isAlert: isAlert,
                            onOpenHistory: { [weak self] in
                                self?.showMainWindow(initialTab: .dashboard)
                            },
                            onDismissOnly: {}
                        )
                    }
                }
            }
        }
        if let btn = statusItem?.button, (sampleMemory || ringTickCounter % 6 == 1) {
            let mem = SystemMonitorEngine.readMemory()
            cachedRingRatio = mem.totalBytes > 0 ? (1.0 - Double(mem.availableBytes) / Double(mem.totalBytes)) : 0.55
            btn.image = StatusBarIconRenderer.makeRingIcon(usageRatio: cachedRingRatio)
        }

        let net = NetworkSpeedEngine.shared
        let showDown = net.showMenuBarSpeed && net.showDownloadInMenu
        let showUp = net.showMenuBarSpeed && net.showUploadInMenu

        if !showDown && !showUp {
            if speedStatusItem != nil { syncMenuBarItem() }
            return
        } else if speedStatusItem == nil && !isBannerOnlyProcess {
            syncMenuBarItem()
            return
        }

        guard let sBtn = speedStatusItem?.button else { return }
        let baseSize = CGFloat(min(16.0, max(10.0, net.menuSpeedFontSize)))
        let downStr = "↓" + net.formattedMenuBarShort(net.downloadBytesPerSec)
        let upStr = "↑" + net.formattedMenuBarShort(net.uploadBytesPerSec)

        if showDown && showUp && net.dualLineMenuSpeed {
            let dualFont = max(8.0, round(baseSize * 0.68 * 2.0) / 2.0)
            let lh = dualFont + 1.2
            let para = NSMutableParagraphStyle()
            para.alignment = .right
            para.maximumLineHeight = lh
            para.minimumLineHeight = lh
            para.lineSpacing = 0
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: dualFont, weight: .semibold),
                .paragraphStyle: para,
                .baselineOffset: -3.5
            ]
            sBtn.attributedTitle = NSAttributedString(string: "\(upStr)\n\(downStr)", attributes: attrs)
        } else {
            let text: String
            if showDown && showUp {
                text = "\(upStr) \(downStr)"
            } else if showDown {
                text = downStr
            } else {
                text = upStr
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .semibold)
            ]
            sBtn.attributedTitle = NSAttributedString(string: text, attributes: attrs)
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let btn = statusItem?.button else { return }
        refreshStatusBarAppearance(sampleMemory: true)
        menuPanelController.toggle(relativeTo: btn, initialNetworkTab: false, historyVM: sharedHistoryVM) { [weak self] tab in
            self?.showMainWindow(initialTab: tab)
        }
    }

    @objc private func toggleSpeedPopover(_ sender: AnyObject?) {
        guard let btn = speedStatusItem?.button else { return }
        refreshStatusBarAppearance(sampleMemory: false)
        menuPanelController.toggle(relativeTo: btn, initialNetworkTab: true, historyVM: sharedHistoryVM) { [weak self] tab in
            self?.showMainWindow(initialTab: tab)
        }
    }

    private func showMainWindow(initialTab: MainNavTab?) {
        sharedHistoryVM.reload()
        if let tab = initialTab {
            NavigationState.shared.selectedTab = tab
        }
        syncDockActivationPolicy()
        if let win = mainWindow {
            win.orderFrontRegardless()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1060, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "内存守护 · Memory Guard"
        win.subtitle = "Mac 内存监控、Nspm26 实时网速与智能空间守护"
        win.toolbarStyle = .unified
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = NSHostingView(rootView: MainStorageSuiteView(historyVM: sharedHistoryVM))
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.mainWindow = win
    }

    private func argValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }
}

@main
enum StorageGuardAppMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
