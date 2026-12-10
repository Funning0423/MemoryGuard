import AppKit
import SwiftUI

enum MainNavTab: String, CaseIterable, Identifiable {
    case dashboard
    case smartClean
    case uninstaller
    case spaceLens
    case performance
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "内存总览 · Memory"
        case .smartClean: return "智能清理 · Clean"
        case .uninstaller: return "应用卸载 · Apps"
        case .spaceLens: return "空间透镜 · Lens"
        case .performance: return "性能启动 · Boost"
        case .history: return "守护日志 · Guard"
        case .settings: return "偏好设置 · Settings"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "shield.lefthalf.filled"
        case .smartClean: return "sparkles"
        case .uninstaller: return "square.stack.3d.up.slash"
        case .spaceLens: return "chart.pie.fill"
        case .performance: return "bolt.horizontal.fill"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape.fill"
        }
    }
}

final class NavigationState: ObservableObject {
    static let shared = NavigationState()
    @Published var selectedTab: MainNavTab = .dashboard
}

struct MainStorageSuiteView: View {
    @ObservedObject var nav = NavigationState.shared
    @ObservedObject var historyVM: HistoryViewModel
    @ObservedObject var iconTheme = AppIconThemeManager.shared
    @ObservedObject var advisor = AIProcessAdvisor.shared
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra: Bool = true

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 222)
            Divider()
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 960, idealWidth: 1060, minHeight: 620, idealHeight: 680)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $advisor.activeReport) { rep in
            ProcessDiagnosisSheetView(
                report: rep,
                onOpenAISettings: { nav.selectedTab = .settings },
                onClose: { advisor.activeReport = nil }
            )
        }
    }

    private var sidebarBrandImage: NSImage {
        if let active = iconTheme.resolvedIsDark ? iconTheme.darkPreviewImage : iconTheme.lightPreviewImage,
           let c = active.copy() as? NSImage {
            c.size = NSSize(width: 30, height: 30)
            return c
        }
        return StatusBarIconRenderer.makeBrandBadgeIcon(size: 30)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: sidebarBrandImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("内存守护")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Memory Guard")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(MainNavTab.allCases) { tab in
                    let isSel = (nav.selectedTab == tab)
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(isSel ? Color.white : Color.accentColor)
                            .frame(width: 20)
                        Text(tab.title)
                            .font(.system(size: 13, weight: isSel ? .semibold : .regular))
                            .foregroundStyle(isSel ? Color.white : .primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSel ? Color.accentColor : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onTapGesture { nav.selectedTab = tab }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)

            Spacer()

            Divider().padding(.horizontal, 12)

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { showMenuBarExtra },
                    set: { val in
                        showMenuBarExtra = val
                        NotificationCenter.default.post(name: .toggleMenuBarExtraChanged, object: nil)
                    }
                )) {
                    Text("顶部菜单栏入口")
                        .font(.system(size: 12, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Text(showMenuBarExtra ? "菜单栏提供一键查内存与关应用" : "零驻留模式：关窗即 0 B 内存")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            .padding(14)
        }
        .background(VisualEffectBackdrop(material: .sidebar, blendingMode: .behindWindow))
    }

    @ViewBuilder
    private var contentArea: some View {
        switch nav.selectedTab {
        case .dashboard:
            SystemDashboardView(historyVM: historyVM)
        case .smartClean:
            SmartCleanView(historyVM: historyVM)
        case .uninstaller:
            AppUninstallerView(historyVM: historyVM)
        case .spaceLens:
            SpaceLensView()
        case .performance:
            PerformanceView()
        case .history:
            StorageHistoryView(vm: historyVM)
        case .settings:
            SettingsView(historyVM: historyVM)
        }
    }
}
