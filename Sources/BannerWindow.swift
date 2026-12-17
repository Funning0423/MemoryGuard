import AppKit
import SwiftUI

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        v.isEmphasized = true
        if cornerRadius > 0 {
            v.wantsLayer = true
            v.layer?.cornerRadius = cornerRadius
            v.layer?.cornerCurve = .continuous
            v.layer?.masksToBounds = true
        }
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        if cornerRadius > 0 {
            nsView.wantsLayer = true
            nsView.layer?.cornerRadius = cornerRadius
            nsView.layer?.cornerCurve = .continuous
            nsView.layer?.masksToBounds = true
        }
    }
}

final class BannerViewModel: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var isHovered: Bool = false
    let title: String
    let subtitle: String
    let isAlert: Bool
    let onOpenHistory: () -> Void
    let onDismissOnly: () -> Void

    private var timer: Timer?
    private var remainingSeconds: Double = 6.0

    init(title: String, subtitle: String, isAlert: Bool, onOpenHistory: @escaping () -> Void, onDismissOnly: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.isAlert = isAlert
        self.onOpenHistory = onOpenHistory
        self.onDismissOnly = onDismissOnly
    }

    func startCountdown() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.isHovered { return }
            self.remainingSeconds -= 0.25
            if self.remainingSeconds <= 0 {
                self.timer?.invalidate()
                self.animateOutAnd(self.onDismissOnly)
            }
        }
    }

    func animateOutAnd(_ completion: @escaping () -> Void) {
        timer?.invalidate()
        withAnimation(.easeIn(duration: 0.24)) {
            self.isVisible = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            completion()
        }
    }
}

struct MacNotificationBannerView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var vm: BannerViewModel
    private let brandIcon: NSImage = StatusBarIconRenderer.makeBrandBadgeIcon(size: 40)
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: brandIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 38, height: 38)
                    Image(systemName: vm.isAlert ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(vm.isAlert ? Color.orange : Color.green)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1.5))
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(vm.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(vm.isHovered ? L("查看记录 ›", "View Log ›") : L("现在", "Now"))
                            .font(.system(size: 11, weight: vm.isHovered ? .medium : .regular))
                            .foregroundStyle(vm.isHovered ? .secondary : .tertiary)
                            .animation(.easeOut(duration: 0.15), value: vm.isHovered)
                    }
                    Text(vm.subtitle)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: 344, alignment: .leading)
            .background(
                VisualEffectBackdrop(material: .popover, blendingMode: .behindWindow)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)
            .shadow(color: Color.black.opacity(0.06), radius: 2, x: 0, y: 1)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture {
                vm.animateOutAnd(vm.onOpenHistory)
            }

            if vm.isHovered {
                Button(action: { vm.animateOutAnd(vm.onDismissOnly) }) {
                    ZStack {
                        Circle()
                            .fill(.regularMaterial)
                            .frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.15), radius: 3, x: 0, y: 1)
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭通知", "Dismiss notification"))
                .offset(x: -6, y: -6)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .padding(.top, 10)
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .padding(.bottom, 22)
        .offset(x: (vm.isVisible || reduceMotion) ? 0 : 390)
        .opacity(vm.isVisible ? 1.0 : 0.0)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                vm.isHovered = hovering
            }
        }
    }
}

final class BannerPanelController {
    private var panel: NSPanel?
    private var vm: BannerViewModel?

    func show(title: String, subtitle: String, isAlert: Bool, onOpenHistory: @escaping () -> Void, onDismissOnly: @escaping () -> Void) {
        closePanel()
        let model = BannerViewModel(
            title: title,
            subtitle: subtitle,
            isAlert: isAlert,
            onOpenHistory: { [weak self] in
                self?.closePanel()
                onOpenHistory()
            },
            onDismissOnly: { [weak self] in
                self?.closePanel()
                onDismissOnly()
            }
        )
        self.vm = model

        let canvasSize = NSSize(width: 370, height: 112)
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let clampedX = min(max(vis.minX + 8, vis.maxX - canvasSize.width), max(vis.minX + 8, vis.maxX - canvasSize.width))
        let clampedY = min(max(vis.minY + 8, vis.maxY - canvasSize.height - 2), max(vis.minY + 8, vis.maxY - canvasSize.height))
        let origin = NSPoint(x: clampedX, y: clampedY)

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: canvasSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.contentView = NSHostingView(rootView: MacNotificationBannerView(vm: model))
        p.orderFrontRegardless()
        self.panel = p

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                model.isVisible = true
            }
            model.startCountdown()
        }
    }

    private func closePanel() {
        vm?.animateOutAnd {}
        panel?.orderOut(nil)
        panel = nil
        vm = nil
    }
}
