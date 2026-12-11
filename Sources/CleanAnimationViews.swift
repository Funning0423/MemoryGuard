import AppKit
import SwiftUI

enum CleanExecutionStage: Equatable {
    case idle
    case cleaning
    case paused
    case stopping
    case completed
}

struct CleanCategoryStep: Identifiable, Equatable {
    let id: String
    let shortTitle: String
    let icon: String
}

struct CleanCompletionSummary: Equatable {
    let freedBytes: Int64
    let estimatedProcessedBytes: Int64
    let afterAvailableBytes: Int64
    let cleanedCount: Int
    let totalRequestedCount: Int
    let wasStoppedEarly: Bool

    var heroFreedBytes: Int64 {
        freedBytes > 0 ? freedBytes : estimatedProcessedBytes
    }
}

struct CleanRadarScanStageView: View {
    var body: some View {
        VStack(spacing: 18) {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let deg = (t * 170.0).truncatingRemainder(dividingBy: 360.0)
                let pulse = 1.0 + 0.055 * sin(t * 2.4)

                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.accentColor.opacity(0.14), Color.clear],
                                center: .center, startRadius: 6, endRadius: 56
                            )
                        )
                        .frame(width: 112, height: 112)
                        .scaleEffect(pulse)

                    Circle()
                        .stroke(Color.primary.opacity(0.07), lineWidth: 2)
                        .frame(width: 84, height: 84)

                    Circle()
                        .trim(from: 0, to: 0.30)
                        .stroke(
                            AngularGradient(
                                colors: [Color.accentColor.opacity(0.0), Color.accentColor.opacity(0.9)],
                                center: .center,
                                startAngle: .degrees(0),
                                endAngle: .degrees(108)
                            ),
                            style: StrokeStyle(lineWidth: 2.4, lineCap: .round)
                        )
                        .frame(width: 84, height: 84)
                        .rotationEffect(.degrees(deg))

                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            VStack(spacing: 5) {
                Text("正在深度扫描可安全释放的空间")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("多层应用缓存 · 即时通讯临时文件 · 开发工具链与卸载残留")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CleanActiveShowcaseView: View {
    let stage: CleanExecutionStage
    let progress: Double
    let processedBytes: Int64
    let targetBytes: Int64
    let currentTitle: String
    let currentCategoryIcon: String
    let currentItemBytes: Int64
    let currentIndex: Int
    let totalCount: Int
    let categorySteps: [CleanCategoryStep]
    let activeCategoryKey: String
    let completedCategories: Set<String>
    let onPause: () -> Void
    let onResume: () -> Void
    let onStopSafely: () -> Void

    private var isPaused: Bool { stage == .paused }
    private var isStopping: Bool { stage == .stopping }

    private var ringGradient: LinearGradient {
        if isPaused {
            return LinearGradient(colors: [Color.orange, Color.yellow], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: [Color.accentColor, Color.cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 10)

            concentricProgressRing

            VStack(spacing: 9) {
                Text(stageHeadline)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.primary)

                liveSweepingItemCapsule
            }

            if !categorySteps.isEmpty {
                categoryStepStrip
            }

            controlButtonsRow

            Spacer(minLength: 8)

            guardrailAssuranceStrip
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var stageHeadline: String {
        switch stage {
        case .paused: return "清理已安全暂停"
        case .stopping: return "正在完成当前文件并保存清理记录…"
        default: return "正在安全净化存储空间"
        }
    }

    private var concentricProgressRing: some View {
        let clamped = min(1.0, max(0.02, progress))
        let pct = min(100, max(0, Int(round(progress * 100.0))))
        let glowColor: Color = isPaused ? .orange : .accentColor

        return ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [glowColor.opacity(0.14), Color.clear],
                        center: .center, startRadius: 12, endRadius: 84
                    )
                )
                .frame(width: 168, height: 168)

            Circle()
                .stroke(Color.primary.opacity(0.065), lineWidth: 6.5)
                .frame(width: 138, height: 138)

            Circle()
                .trim(from: 0, to: clamped)
                .stroke(
                    ringGradient,
                    style: StrokeStyle(lineWidth: 6.5, lineCap: .round)
                )
                .frame(width: 138, height: 138)
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.22), value: clamped)

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isPaused)) { ctx in
                let deg = (ctx.date.timeIntervalSinceReferenceDate * 210.0).truncatingRemainder(dividingBy: 360.0)
                Circle()
                    .trim(from: 0, to: 0.22)
                    .stroke(
                        AngularGradient(
                            colors: [Color.clear, glowColor.opacity(isPaused ? 0.30 : 0.68)],
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(80)
                        ),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                    )
                    .frame(width: 112, height: 112)
                    .rotationEffect(.degrees(deg))
            }

            VStack(spacing: 3) {
                Text(ByteFmt.compact(max(0, processedBytes)))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.18), value: processedBytes)

                Text(isPaused ? "已暂停 · \(pct)%" : (isStopping ? "安全收尾中" : "\(pct)% · 共 \(ByteFmt.compact(targetBytes))"))
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isPaused ? Color.orange : .secondary)
            }
        }
    }

    private var liveSweepingItemCapsule: some View {
        HStack(spacing: 8) {
            Image(systemName: isPaused ? "pause.circle.fill" : currentCategoryIcon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isPaused ? Color.orange : Color.accentColor)

            Text(currentTitle.isEmpty ? "正在准备清理清单…" : currentTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            if currentItemBytes > 0 {
                Text(ByteFmt.compact(currentItemBytes))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if totalCount > 0 {
                Text("· \(min(totalCount, max(1, currentIndex)))/\(totalCount)")
                    .font(.system(size: 11, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: 480)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }

    private var categoryStepStrip: some View {
        HStack(spacing: 7) {
            ForEach(categorySteps.prefix(6)) { step in
                let isDone = completedCategories.contains(step.id)
                let isCurrent = (!isDone && step.id == activeCategoryKey)
                let tint: Color = isDone ? .green : (isCurrent ? (isPaused ? .orange : .accentColor) : .secondary)
                let bg: Color = isDone
                    ? Color.green.opacity(0.11)
                    : (isCurrent ? (isPaused ? Color.orange.opacity(0.12) : Color.accentColor.opacity(0.12)) : Color.primary.opacity(0.04))

                HStack(spacing: 4.5) {
                    Image(systemName: isDone ? "checkmark.circle.fill" : step.icon)
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(step.shortTitle)
                        .font(.system(size: 11, weight: (isDone || isCurrent) ? .semibold : .regular))
                }
                .foregroundStyle(tint)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(bg))
            }
        }
    }

    private var controlButtonsRow: some View {
        HStack(spacing: 12) {
            if isPaused {
                Button(action: onResume) {
                    Label("继续清理", systemImage: "play.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button(action: onStopSafely) {
                    Label("结束并保留已释放空间", systemImage: "checkmark.circle")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            } else {
                Button(action: onPause) {
                    Label("暂停清理", systemImage: "pause.fill")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isStopping)

                Button(action: onStopSafely) {
                    Label("安全结束", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isStopping)
            }
        }
        .padding(.top, 2)
    }

    private var guardrailAssuranceStrip: some View {
        HStack(spacing: 16) {
            guardBadge(icon: "checkmark.shield", text: isPaused ? "已挂起于单文件边界（0 磁盘读写）" : "文件级原子暂停，不产生残缺缓存")
            guardBadge(icon: "rectangle.on.rectangle", text: "切换页面或关闭窗口不会中断")
            guardBadge(icon: "bolt.shield", text: "防休眠锁与退出拦截保护已启用")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.primary.opacity(0.03)))
    }

    private func guardBadge(icon: String, text: String) -> some View {
        HStack(spacing: 4.5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }
}

final class CompletionBurstAnimator: ObservableObject {
    @Published var ringTrim: CGFloat = 0.0
    @Published var badgeScale: CGFloat = 0.68
    @Published var rippleScale: CGFloat = 0.86
    @Published var rippleOpacity: Double = 0.44

    func trigger() {
        ringTrim = 0.0
        badgeScale = 0.68
        rippleScale = 0.86
        rippleOpacity = 0.44

        withAnimation(.easeOut(duration: 0.42)) {
            ringTrim = 1.0
        }
        withAnimation(.spring(response: 0.44, dampingFraction: 0.66)) {
            badgeScale = 1.0
        }
        withAnimation(.easeOut(duration: 0.78)) {
            rippleScale = 1.38
            rippleOpacity = 0.0
        }
    }
}

struct CleanCompletionStageView: View {
    let summary: CleanCompletionSummary
    let isRefreshingInBackground: Bool
    let onFinish: () -> Void
    let onOpenHistory: () -> Void
    @StateObject private var anim = CompletionBurstAnimator()

    var body: some View {
        let heroBytes = summary.heroFreedBytes
        let tint: Color = summary.wasStoppedEarly ? .teal : .green
        let grad = summary.wasStoppedEarly
            ? LinearGradient(colors: [Color.teal, Color.cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [Color.green, Color.mint], startPoint: .topLeading, endPoint: .bottomTrailing)

        VStack(spacing: 20) {
            Spacer(minLength: 16)

            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(0.15), Color.clear],
                            center: .center, startRadius: 10, endRadius: 84
                        )
                    )
                    .frame(width: 168, height: 168)

                Circle()
                    .stroke(tint.opacity(anim.rippleOpacity), lineWidth: 2)
                    .frame(width: 126, height: 126)
                    .scaleEffect(anim.rippleScale)

                Circle()
                    .stroke(Color.primary.opacity(0.06), lineWidth: 6)
                    .frame(width: 126, height: 126)

                Circle()
                    .trim(from: 0, to: anim.ringTrim)
                    .stroke(grad, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .frame(width: 126, height: 126)
                    .rotationEffect(.degrees(-90))

                ZStack {
                    Circle()
                        .fill(tint.opacity(0.13))
                        .frame(width: 66, height: 66)
                    Image(systemName: "checkmark")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(tint)
                }
                .scaleEffect(anim.badgeScale)
            }

            VStack(spacing: 7) {
                if heroBytes > 0 {
                    Text("+\(ByteFmt.string(heroBytes))")
                        .font(.system(size: 29, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                } else {
                    Text(summary.wasStoppedEarly ? "清理已安全结束" : "存储空间已完成净化")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.primary)
                }

                Text(summary.wasStoppedEarly
                     ? "已安全停止于文件边界 · 当前可用空间 \(ByteFmt.string(summary.afterAvailableBytes))"
                     : "空间净化完成 · 当前可用空间已提升至 \(ByteFmt.string(summary.afterAvailableBytes))")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)

                Text("本次成功处理 \(summary.cleanedCount) / \(summary.totalRequestedCount) 项缓存与冗余文件 · 已自动记入守护日志")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button(action: onFinish) {
                    Text("完成")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 18)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button(action: onOpenHistory) {
                    Label("查看守护日志", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.top, 4)

            Spacer(minLength: 16)

            if isRefreshingInBackground {
                Text("后台正在静默刷新剩余可清理清单…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { anim.trigger() }
    }
}
