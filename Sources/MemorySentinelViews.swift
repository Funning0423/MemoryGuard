import AppKit
import SwiftUI

struct ProminentConsentCheckbox: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    let isChecked: Bool
    let title: String
    var subtitle: String? = nil
    var compact: Bool = false
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: compact ? 7 : 10) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: compact ? 15 : 18, weight: .semibold))
                    .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                    .padding(.top, subtitle == nil ? 0 : 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let sub = subtitle {
                        Text(sub)
                            .font(.system(size: compact ? 10 : 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 7 : 10)
            .background(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .fill(isChecked ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .strokeBorder(isChecked ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.14), lineWidth: isChecked ? 1.2 : 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isChecked ? L("已勾选", "Checked") : L("未勾选", "Unchecked"))
        .accessibilityAddTraits(.isButton)
    }
}

struct MemoryTelemetrySparklineView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared
    let points: [MemoryWavePoint]
    let healthScore: Int
    let healthLabel: String
    let swapVelocityMBPerMin: Int
    let swapUsedBytes: Int64

    private var scoreColor: Color {
        if healthScore >= 78 { return .green }
        if healthScore >= 52 { return .cyan }
        if healthScore >= 35 { return .orange }
        return .red
    }

    var body: some View {
        if !sentinel.telemetryConsentGranted {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("本地内存遥测未开启", "Local Telemetry Disabled"))
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(L("勾选授权后显示健康波形与 Swap 增速", "Consent to display health waveform & swap velocity"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("去勾选", "Enable")) {
                    sentinel.draftConsentChecked = false
                    sentinel.showTelemetryConsentSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.03)))
        } else {
            activeSparklineBody
        }
    }

    private var activeSparklineBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 5) {
                    Circle().fill(scoreColor).frame(width: 7, height: 7)
                    Text(L("健康指数 \(healthScore)", "Health \(healthScore)"))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("· \(healthLabel)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(scoreColor)
                }
                Spacer()
                Text(swapTrendText)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(swapVelocityMBPerMin > 120 ? Color.orange : .secondary)
            }

            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                guard w > 4, h > 4 else { return }

                // Subtle horizontal reference gridlines
                for frac in [0.25, 0.5, 0.75] {
                    let y = h * CGFloat(frac)
                    var grid = Path()
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: w, y: y))
                    ctx.stroke(grid, with: .color(Color.primary.opacity(0.05)), lineWidth: 0.5)
                }

                let samples = points.count >= 2 ? points : [
                    MemoryWavePoint(timestamp: 0, pressurePercent: max(15, 100 - healthScore), swapBytes: swapUsedBytes, compressedBytes: 0, availableBytes: 0),
                    MemoryWavePoint(timestamp: 1, pressurePercent: max(15, 100 - healthScore), swapBytes: swapUsedBytes, compressedBytes: 0, availableBytes: 0)
                ]
                let n = samples.count

                var linePath = Path()
                var areaPath = Path()
                for (i, pt) in samples.enumerated() {
                    let x = w * CGFloat(i) / CGFloat(max(1, n - 1))
                    let norm = min(0.96, max(0.06, Double(pt.pressurePercent) / 100.0))
                    let y = h * CGFloat(1.0 - norm)
                    if i == 0 {
                        linePath.move(to: CGPoint(x: x, y: y))
                        areaPath.move(to: CGPoint(x: x, y: h))
                        areaPath.addLine(to: CGPoint(x: x, y: y))
                    } else {
                        linePath.addLine(to: CGPoint(x: x, y: y))
                        areaPath.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                areaPath.addLine(to: CGPoint(x: w, y: h))
                areaPath.closeSubpath()

                ctx.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [scoreColor.opacity(0.22), scoreColor.opacity(0.01)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: h)
                    )
                )
                ctx.stroke(linePath, with: .color(scoreColor.opacity(0.88)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("内存健康与压力趋势波形图", "Memory Health & Pressure Waveform"))
            .accessibilityValue("\(healthScore), \(healthLabel), \(swapTrendText)")

            if swapUsedBytes >= 6_442_450_944 {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text(L("Swap 交换较高（正借用 SSD 充当内存），关闭无窗或闲置应用才能真实回落 Swap",
                           "High SSD swap usage — quit headless or idle apps to release swap pages"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.03)))
    }

    private var swapTrendText: String {
        if swapVelocityMBPerMin >= 40 {
            return L("Swap ↑+\(swapVelocityMBPerMin) MB/分", "Swap ↑+\(swapVelocityMBPerMin) MB/m")
        } else if swapVelocityMBPerMin <= -40 {
            return L("Swap ↓\(abs(swapVelocityMBPerMin)) MB/分", "Swap ↓\(abs(swapVelocityMBPerMin)) MB/m")
        }
        return L("Swap 趋势平稳", "Swap Stable")
    }
}

struct SentinelPrescriptionDeckView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared

    var body: some View {
        if !sentinel.telemetryConsentGranted {
            unconsentedDeckBody
        } else {
            consentedDeckBody
        }
    }

    private var unconsentedDeckBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 28, height: 28)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(L("前瞻内存哨兵 · 需勾选同意本地遥测授权", "Autonomous Sentinel · Local Telemetry Consent Required"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(L("仅在本机采样进程 CPU 空转率、无窗驻留与 Swap 趋势（100% 纯本地运算，0 字节联网上传），随时可在偏好设置关闭",
                           "Samples local process CPU spin, window presence & swap velocity on-device (0 bytes uploaded). Can be disabled anytime in Settings."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("详细说明…", "Details…")) {
                    sentinel.showTelemetryConsentSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                ProminentConsentCheckbox(
                    isChecked: sentinel.draftConsentChecked,
                    title: L("我已了解并勾选同意开启本地内存与进程行为遥测（与偏好设置实时同步）",
                             "I consent to enable local memory & process behavior telemetry (synced with Settings)"),
                    compact: true,
                    onToggle: { sentinel.draftConsentChecked.toggle() }
                )

                Button(L("同意并启用哨兵", "Agree & Enable")) {
                    sentinel.confirmTelemetryOnboarding(granted: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!sentinel.draftConsentChecked)
                .fixedSize()
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1.0)
        )
    }

    private var consentedDeckBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    deckHeaderTitleGroup
                    Spacer(minLength: 16)
                    deckFocusAndHealActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    deckHeaderTitleGroup
                    deckFocusAndHealActions
                }
            }

            if let note = sentinel.sentinelActionNote {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.green)
                    Text(note)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                    Spacer()
                    Button(action: { sentinel.sentinelActionNote = nil }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("关闭提示", "Dismiss notice"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.green.opacity(0.09)))
            }

            if !sentinel.anomalies.isEmpty {
                VStack(spacing: 6) {
                    ForEach(sentinel.anomalies.prefix(4)) { item in
                        HStack(spacing: 10) {
                            Image(nsImage: item.app.icon)
                                .resizable()
                                .frame(width: 24, height: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.app.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text(item.kind.badgeText)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(item.kind.badgeColor)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(item.kind.badgeColor.opacity(0.14)))
                                        .fixedSize()
                                }
                                Text(item.reason)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            Text(ByteFmt.compact(item.reclaimableBytes))
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(item.kind.badgeColor)
                                .frame(minWidth: 64, alignment: .trailing)
                                .fixedSize()

                            Button(action: { sentinel.healAnomaly(item) }) {
                                Text(item.isRendererOnlyRecycle ? L("仅回收渲染器", "Recycle Renderers") : L("定点处置", "Resolve"))
                                    .frame(minWidth: 78)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.025)))
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(sentinel.anomalies.isEmpty ? Color.primary.opacity(0.08) : Color.orange.opacity(0.35), lineWidth: 0.7)
        )
        .alert(isPresented: $sentinel.showConfirmHealAllAlert) {
            let names = sentinel.anomalies.filter { !$0.isRendererOnlyRecycle }.map { $0.app.name }.joined(separator: ", ")
            return Alert(
                title: Text(L("确认一键自愈全部异常进程？", "Resolve All Detected Memory Anomalies?")),
                message: Text(L("将关闭以下后台无窗口/异常驻留进程：\(names)，并无损回收膨胀渲染子进程。",
                                "This will close headless/anomalous background processes (\(names)) and recycle bloated web renderers.")),
                primaryButton: .destructive(Text(L("确认自愈", "Resolve All"))) { sentinel.healAllAnomalies() },
                secondaryButton: .cancel(Text(L("取消", "Cancel")))
            )
        }
    }

    private var deckHeaderTitleGroup: some View {
        HStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor.opacity(0.13))
                    .frame(width: 26, height: 26)
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            HStack(spacing: 6) {
                Text(L("前瞻内存哨兵", "Autonomous Memory Sentinel"))
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize()
                if !sentinel.anomalies.isEmpty {
                    let sum = sentinel.anomalies.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                    Text(L("捕获 \(sentinel.anomalies.count) 项异常 · 可无损回收 \(ByteFmt.compact(sum))",
                           "\(sentinel.anomalies.count) anomalies · ~\(ByteFmt.compact(sum)) reclaimable"))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.orange.opacity(0.13)))
                        .fixedSize()
                } else {
                    Text(L("实时监控无窗死循环、孤儿残骸与渲染器膨胀",
                           "Monitoring headless spin-leaks, orphan workers & renderer bloat"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private var deckFocusAndHealActions: some View {
        HStack(spacing: 6) {
            Text(L("专注清场：", "Focus Shield:"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            ForEach(FocusShieldProfile.allCases) { prof in
                Button(action: { sentinel.prepareFocusShield(profile: prof) }) {
                    Text(prof.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            if !sentinel.anomalies.isEmpty {
                Button(L("一键自愈", "Resolve All")) {
                    sentinel.requestHealAllAnomalies()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
            }
        }
    }
}

struct FocusShieldSheetView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("专注护航清场", "Focus Shield"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(sentinel.selectedFocusProfile.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach(FocusShieldProfile.allCases) { prof in
                        let sel = (sentinel.selectedFocusProfile == prof)
                        Button(action: { sentinel.prepareFocusShield(profile: prof) }) {
                            Text(prof.title)
                                .font(.system(size: 11, weight: sel ? .semibold : .regular))
                                .foregroundStyle(sel ? Color.white : .primary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(sel ? Color.accentColor : Color.primary.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            if sentinel.focusCandidates.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.green)
                    Text(L("当前运行环境已非常精简，无需额外关闭后台应用", "Workspace is already lean — no background bloat detected"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(sentinel.focusCandidates) { cand in
                            let isChecked = sentinel.checkedFocusIds.contains(cand.id)
                            HStack(spacing: 10) {
                                Toggle(cand.app.name, isOn: Binding(
                                    get: { isChecked },
                                    set: { on in
                                        if on { sentinel.checkedFocusIds.insert(cand.id) } else { sentinel.checkedFocusIds.remove(cand.id) }
                                    }
                                ))
                                .labelsHidden()

                                Image(nsImage: cand.app.icon)
                                    .resizable()
                                    .frame(width: 24, height: 24)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(cand.app.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(cand.reason)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(ByteFmt.string(cand.app.footprintBytes))
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(isChecked ? Color.accentColor.opacity(0.07) : Color.clear))
                        }
                    }
                }
                .frame(minHeight: 200, maxHeight: 280)
            }

            Divider()

            HStack {
                Text(L("核心开发环境、活跃终端及网络代理已自动锁定免关闭", "Core dev tools, active terminals & network proxy are auto-protected"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L("取消", "Cancel")) { sentinel.showFocusSheet = false }
                    .keyboardShortcut(.cancelAction)

                let est = sentinel.selectedFocusReclaimBytes
                Button(est > 0 ? L("一键清场并释放 (\(ByteFmt.compact(est)))", "Activate & Free (\(ByteFmt.compact(est)))") : L("执行内存回收", "Reclaim Cache")) {
                    sentinel.executeFocusShield()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 590)
    }
}


struct TelemetryConsentOnboardingSheet: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var sentinel = MemorySentinelEngine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("本地遥测与隐私授权", "Local Telemetry & Privacy Consent"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L("首次启用「前瞻内存哨兵」前，请确认并勾选本地行为遥测授权",
                           "Review and opt in to on-device process telemetry before enabling Memory Sentinel"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 11) {
                disclosureItem(
                    icon: "waveform.path.ecg",
                    color: .blue,
                    title: L("本地采样内容", "What Is Sampled Locally"),
                    detail: L("采样本机进程 CPU 空转时间片、窗口可视状态与 Swap 交换速率，用于自动识别死循环泄漏（如「快捷指令」后台索引卡死）、无窗驻留与渲染器膨胀。",
                              "Samples local process CPU spin time, window visibility, and swap velocity to detect infinite spin-leaks (e.g. Shortcuts indexer), headless bloat, and runaway renderers.")
                )
                disclosureItem(
                    icon: "checkmark.shield.fill",
                    color: .green,
                    title: L("100% 纯本机计算 · 0 字节联网上传", "100% On-Device · Zero Cloud Upload"),
                    detail: L("内存守护不含任何远端统计或埋点服务器，所有遥测数据仅在当前 Mac 内存中即时计算，绝不外发。",
                              "Memory Guard has no remote analytics servers. All telemetry runs strictly in RAM on your Mac and never leaves your device.")
                )
                disclosureItem(
                    icon: "gearshape.fill",
                    color: .orange,
                    title: L("与「偏好设置」开关实时同步", "Synced with Settings Anytime"),
                    detail: L("您可随时在「偏好设置 → 前瞻内存哨兵与遥测授权」中取消勾选；关闭后立即停止采样并清空内存波形缓存。",
                              "Toggle this anytime in Settings → Memory Sentinel & Local Telemetry. Unchecking immediately stops sampling and clears waveform buffers.")
                )
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.03)))

            ProminentConsentCheckbox(
                isChecked: sentinel.draftConsentChecked,
                title: L("我已阅读并同意开启本地内存与进程行为遥测采样",
                         "I have read and consent to enable local memory & process behavior telemetry"),
                subtitle: L("勾选后方可点击下方「同意并开启遥测守护」按钮；未勾选时仅运行基础清理模式",
                            "Check this box to enable Memory Sentinel, or choose Basic Mode below"),
                onToggle: { sentinel.draftConsentChecked.toggle() }
            )

            HStack {
                Button(L("暂不开启（仅基础模式）", "Not Now (Basic Mode)")) {
                    sentinel.confirmTelemetryOnboarding(granted: false)
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(L("同意并开启遥测守护", "Agree & Enable Sentinel")) {
                    sentinel.confirmTelemetryOnboarding(granted: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!sentinel.draftConsentChecked)
            }
        }
        .padding(22)
        .frame(width: 536)
    }

    private func disclosureItem(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 20)
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
