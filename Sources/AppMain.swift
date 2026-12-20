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
                                Text(rec.isAutoGuard ? L("系统低水位自动触发", "Low-Disk Auto-Trigger") : L("主动执行", "Manual Run"))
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
                        metricCard(label: L("清理前可用", "Before Clean"), value: ByteFmt.string(rec.beforeBytes), highlight: false)
                        metricCard(label: L("清理后可用", "After Clean"), value: ByteFmt.string(rec.afterBytes), highlight: false)
                        metricCard(label: L("净释放空间", "Net Space Freed"), value: rec.deltaBytes > 0 ? ByteFmt.string(rec.deltaBytes, signed: true) : L("已校验优化", "Verified Clean"), highlight: rec.deltaBytes > 0)
                    }

                    if !rec.cleanedEntries.isEmpty {
                        entriesGroup(title: L("已清理项目（\(rec.cleanedEntries.count) 项）", "Cleaned Items (\(rec.cleanedEntries.count))"), entries: rec.cleanedEntries, isSkipped: false)
                    }

                    if !rec.skippedEntries.isEmpty {
                        entriesGroup(title: L("运行态保护跳过（\(rec.skippedEntries.count) 项）", "Protected & Skipped (\(rec.skippedEntries.count))"), entries: rec.skippedEntries, isSkipped: true)
                    }
                }
                .padding(22)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.tertiary)
                Text(L("暂无清理记录", "No cleanup records yet"))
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
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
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
    private var lastRemoteBannerAt: TimeInterval = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        // Language settings can create guard_config.json before the first launch.
        let isFirstEverLaunch = !defaults.bool(forKey: "mg_has_completed_initial_launch")
        defaults.set(true, forKey: "mg_has_completed_initial_launch")

        if defaults.object(forKey: "showMenuBarExtra") == nil {
            defaults.set(true, forKey: "showMenuBarExtra")
        }
        if defaults.object(forKey: "showDockIcon") == nil {
            defaults.set(true, forKey: "showDockIcon")
        }
        _ = IPCAuthToken.currentOrCreate()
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
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleLanguageChanged),
            name: .appLanguageDidChange, object: nil
        )
        NetworkSpeedEngine.shared.onMenuBarTitleNeedsUpdate = { [weak self] in
            self?.refreshStatusBarAppearance(sampleMemory: false)
        }

        let args = CommandLine.arguments
        if args.contains("--banner") {
            let title = String((argValue("--title", in: args) ?? L("储存空间已自动优化", "Storage Automatically Optimized")).prefix(120))
            let subtitle = String((argValue("--subtitle", in: args) ?? L("系统缓存已自动释放，点击查看清理记录", "System caches reclaimed — click to view cleanup log")).prefix(180))
            let isAlert = args.contains("--alert")
            let myPid = ProcessInfo.processInfo.processIdentifier
            let otherRunning = NSRunningApplication.runningApplications(withBundleIdentifier: "com.funning0423.memory-guard")
                .contains { $0.processIdentifier != myPid && !$0.isTerminated }
            if otherRunning {
                let token = IPCAuthToken.currentOrCreate()
                DistributedNotificationCenter.default().postNotificationName(
                    NSNotification.Name("com.funning0423.memory-guard.remoteBanner"),
                    object: nil,
                    userInfo: ["title": title, "subtitle": subtitle, "alert": isAlert ? "1" : "0", "token": token],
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
        alert.messageText = L("正在执行空间清理，确定要退出吗？", "Space cleanup is in progress. Quit anyway?")
        let curIdx = min(cleanVM.totalCleanItems, max(1, cleanVM.currentItemIndex))
        alert.informativeText = L(
            "当前处理至第 \(curIdx) / \(cleanVM.totalCleanItems) 项。选择「后台继续清理」仅隐藏窗口而不中断任务；若需立即退出，请选择「安全结束并退出」，系统将在当前单文件边界收尾并保存清理日志。",
            "Currently processing item \(curIdx) of \(cleanVM.totalCleanItems). Choose \"Continue in Background\" to hide the window without interrupting, or \"Stop Safely & Quit\" to finish at the current file boundary and save the audit log."
        )
        alert.addButton(withTitle: L("后台继续清理", "Continue in Background"))
        alert.addButton(withTitle: L("安全结束并退出", "Stop Safely & Quit"))
        alert.addButton(withTitle: L("取消", "Cancel"))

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
        let appTitle = L("内存守护", "Memory Guard")
        let mainMenu = NSMenu()

        // 1. App Menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: appTitle)
        appMenu.addItem(withTitle: L("关于\(appTitle)", "About \(appTitle)"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("设置…", "Settings…"), action: #selector(openPreferencesFromMenu), keyEquivalent: ",")
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: L("服务", "Services"), action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: L("服务", "Services"))
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("隐藏\(appTitle)", "Hide \(appTitle)"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: L("隐藏其他", "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: L("全部显示", "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("退出\(appTitle)", "Quit \(appTitle)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // 2. Edit Menu (HIG standard order: App -> Edit -> Window -> Help)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: L("编辑", "Edit"))
        editMenu.addItem(withTitle: L("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("删除", "Delete"), action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: L("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        // 3. Window Menu
        let winMenuItem = NSMenuItem()
        mainMenu.addItem(winMenuItem)
        let winMenu = NSMenu(title: L("窗口", "Window"))
        winMenu.addItem(withTitle: L("打开主窗口", "Open Main Window"), action: #selector(openDashboardFromMenu), keyEquivalent: "0")
        winMenu.addItem(.separator())
        winMenu.addItem(withTitle: L("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: L("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: L("缩放", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winMenu.addItem(.separator())
        winMenu.addItem(withTitle: L("前置全部窗口", "Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        winMenuItem.submenu = winMenu
        NSApp.windowsMenu = winMenu

        // 4. Help Menu
        let helpMenuItem = NSMenuItem()
        mainMenu.addItem(helpMenuItem)
        let helpMenu = NSMenu(title: L("帮助", "Help"))
        helpMenu.addItem(withTitle: L("内存守护开源主页 (GitHub)", "Memory Guard on GitHub"), action: #selector(openGitHubDocs), keyEquivalent: "")
        helpMenu.addItem(withTitle: L("反馈问题与建议…", "Report an Issue…"), action: #selector(openGitHubIssues), keyEquivalent: "")
        helpMenuItem.submenu = helpMenu
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func openDashboardFromMenu() {
        showMainWindow(initialTab: nil)
    }

    @objc private func openGitHubDocs() {
        if let u = URL(string: "https://github.com/Funning0423/MemoryGuard") {
            NSWorkspace.shared.open(u)
        }
    }

    @objc private func openGitHubIssues() {
        if let u = URL(string: "https://github.com/Funning0423/MemoryGuard/issues") {
            NSWorkspace.shared.open(u)
        }
    }

    @objc private func handleLanguageChanged() {
        installMainMenu()
        mainWindow?.title = L("内存守护", "Memory Guard")
        SystemMonitorEngine.shared.lastMemoryActionNote = nil
        MemorySentinelEngine.shared.sentinelActionNote = nil
        sharedHistoryVM.reload()
        SystemMonitorEngine.shared.refreshAll()
        refreshStatusBarAppearance(sampleMemory: false)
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
                    btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    btn.action = #selector(togglePopover(_:))
                    btn.target = self
                    btn.setAccessibilityLabel(L("内存守护", "Memory Guard"))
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
                    btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    btn.action = #selector(toggleSpeedPopover(_:))
                    btn.target = self
                    btn.setAccessibilityLabel(L("实时网速", "Live Network Speed"))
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
        guard IPCAuthToken.verify(info?["token"] as? String) else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastRemoteBannerAt >= 2.0 else { return }
        lastRemoteBannerAt = now
        let rawTitle = (info?["title"] as? String) ?? L("内存守护 · 存储已自动优化", "Memory Guard · Storage Optimized")
        let rawSubtitle = (info?["subtitle"] as? String) ?? L("系统缓存已自动释放，点击查看清理记录", "System caches reclaimed — click to view cleanup log")
        let title = String(rawTitle.prefix(120))
        let subtitle = String(rawSubtitle.prefix(180))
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
            let ringImg = StatusBarIconRenderer.makeRingIcon(usageRatio: cachedRingRatio)
            ringImg.accessibilityDescription = L("内存守护", "Memory Guard")
            btn.image = ringImg
            btn.setAccessibilityLabel(L("内存守护", "Memory Guard"))
            btn.setAccessibilityValue(L("内存已用 \(Int(round(cachedRingRatio * 100)))%", "Memory used \(Int(round(cachedRingRatio * 100)))%"))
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
        sBtn.setAccessibilityLabel(L("实时网速", "Live Network Speed"))
        sBtn.setAccessibilityValue(L("下载 \(downStr)，上传 \(upStr)", "Download \(downStr), Upload \(upStr)"))
    }

    private func isContextClick(_ event: NSEvent?) -> Bool {
        guard let ev = event else { return false }
        return ev.type == .rightMouseUp || ev.type == .rightMouseDown || ev.modifierFlags.contains(.control)
    }

    private func showStatusContextMenu(for item: NSStatusItem?, button: NSStatusBarButton) {
        menuPanelController.close()
        let menu = NSMenu()
        menu.addItem(withTitle: L("打开内存守护…", "Open Memory Guard…"), action: #selector(openDashboardFromMenu), keyEquivalent: "")
        menu.addItem(withTitle: L("立即释放可清除内存", "Reclaim Purgeable Memory"), action: #selector(reclaimMemoryFromStatusMenu), keyEquivalent: "")
        menu.addItem(withTitle: L("一键快速清理缓存", "Quick Clean Caches"), action: #selector(quickCleanFromStatusMenu), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L("设置…", "Settings…"), action: #selector(openPreferencesFromMenu), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: L("退出内存守护", "Quit Memory Guard"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for mi in menu.items where mi.action != #selector(NSApplication.terminate(_:)) {
            mi.target = self
        }
        if let item = item {
            item.menu = menu
            button.performClick(nil)
            item.menu = nil
        }
    }

    @objc private func reclaimMemoryFromStatusMenu() {
        SystemMonitorEngine.shared.reclaimInactiveMemory()
    }

    @objc private func quickCleanFromStatusMenu() {
        sharedHistoryVM.runQuickCleanNow()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let btn = statusItem?.button else { return }
        if isContextClick(NSApp.currentEvent) {
            showStatusContextMenu(for: statusItem, button: btn)
            return
        }
        refreshStatusBarAppearance(sampleMemory: true)
        menuPanelController.toggle(relativeTo: btn, initialNetworkTab: false, historyVM: sharedHistoryVM) { [weak self] tab in
            self?.showMainWindow(initialTab: tab)
        }
    }

    @objc private func toggleSpeedPopover(_ sender: AnyObject?) {
        guard let btn = speedStatusItem?.button else { return }
        if isContextClick(NSApp.currentEvent) {
            showStatusContextMenu(for: speedStatusItem, button: btn)
            return
        }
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
            win.title = L("内存守护", "Memory Guard")
            win.orderFrontRegardless()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let minW = min(1000, vis.width - 24)
        let minH = min(640, vis.height - 24)
        let initW = max(minW, min(1120, vis.width - 24))
        let initH = max(minH, min(720, vis.height - 24))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: initW, height: initH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: minW, height: minH)
        win.title = L("内存守护", "Memory Guard")
        win.toolbarStyle = .unified
        win.setFrameAutosaveName("MemoryGuardMainWindow")
        if win.setFrameUsingName("MemoryGuardMainWindow") {
            var f = win.frame
            if f.width < initW {
                f.origin.x -= (initW - f.width) / 2.0
                f.size.width = initW
            }
            if f.height < minH {
                f.size.height = initH
            }
            f.origin.x = min(max(vis.minX + 8, f.origin.x), max(vis.minX + 8, vis.maxX - f.width - 8))
            f.origin.y = min(max(vis.minY + 8, f.origin.y), max(vis.minY + 8, vis.maxY - f.height - 8))
            win.setFrame(f, display: false)
        } else {
            win.center()
        }
        win.isReleasedWhenClosed = false
        win.delegate = self
        let host = NSHostingView(rootView: MainStorageSuiteView(historyVM: sharedHistoryVM))
        host.sizingOptions = []
        win.contentView = host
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
        if CommandLine.arguments.contains("--verify-installation") {
            // Diagnostic launch without starting the watchdog, reading keychain items,
            // changing preferences, or running the cleaner.
            app.setActivationPolicy(.prohibited)
            let bundle = Bundle.main
            guard bundle.bundleIdentifier == "com.funning0423.memory-guard",
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  ["AppIcon", "AppIconLight", "AppIconDark"].allSatisfy({ name in
                      guard let url = bundle.url(forResource: name, withExtension: "icns") else { return false }
                      return NSImage(contentsOf: url)?.isValid == true
                  }),
                  let cleaner = bundle.url(forResource: "mac_cleaner", withExtension: "py", subdirectory: "scripts"),
                  FileManager.default.isReadableFile(atPath: cleaner.path),
                  FileManager.default.isExecutableFile(atPath: CleanerScriptLocator.gateBinaryPath) else {
                fputs("Memory Guard: incomplete installation.\n", stderr)
                exit(1)
            }
            app.finishLaunching()
            print("Memory Guard \(version) · AppKit and bundle resources OK")
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
