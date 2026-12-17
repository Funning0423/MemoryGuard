import AppKit
import SwiftUI

struct MemoryTelemetrySparklineView: View {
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 5) {
                    Circle().fill(scoreColor).frame(width: 7, height: 7)
                    Text("健康指数 \(healthScore)")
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

            if swapUsedBytes >= 6_442_450_944 {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("Swap 交换较高（正借用 SSD 充当内存），关闭无窗或闲置应用才能真实回落 Swap")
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
            return "Swap ↑+\(swapVelocityMBPerMin) MB/分"
        } else if swapVelocityMBPerMin <= -40 {
            return "Swap ↓\(abs(swapVelocityMBPerMin)) MB/分"
        }
        return "Swap 趋势平稳"
    }
}

struct SentinelPrescriptionDeckView: View {
    @ObservedObject var sentinel = MemorySentinelEngine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.accentColor.opacity(0.13))
                            .frame(width: 26, height: 26)
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text("前瞻内存哨兵 · Autonomous Sentinel")
                                .font(.system(size: 13, weight: .semibold))
                            if !sentinel.anomalies.isEmpty {
                                let sum = sentinel.anomalies.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                                Text("捕获 \(sentinel.anomalies.count) 项异常 · 可无损回收 \(ByteFmt.compact(sum))")
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.orange.opacity(0.13)))
                            } else {
                                Text("实时监控无窗死循环、孤儿残骸与渲染器膨胀")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("专注清场：")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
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
                    }

                    if !sentinel.anomalies.isEmpty {
                        Button("一键自愈全部异常") {
                            sentinel.healAllAnomalies()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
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

                            VStack(alignment: .leading, spacing: 1.5) {
                                HStack(spacing: 6) {
                                    Text(item.app.name)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(item.kind.badgeText)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(item.kind.badgeColor)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(item.kind.badgeColor.opacity(0.14)))
                                }
                                Text(item.reason)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Text(ByteFmt.compact(item.reclaimableBytes))
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(item.kind.badgeColor)

                            Button(item.isRendererOnlyRecycle ? "仅回收渲染器" : "定点处置") {
                                sentinel.healAnomaly(item)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.025)))
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(sentinel.anomalies.isEmpty ? Color.primary.opacity(0.08) : Color.orange.opacity(0.35), lineWidth: 0.7)
        )
    }
}

struct FocusShieldSheetView: View {
    @ObservedObject var sentinel = MemorySentinelEngine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("专注护航清场 · Focus Shield")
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
                    Text("当前运行环境已非常精简，无需额外关闭后台应用")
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
                                Toggle("", isOn: Binding(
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
                Text("核心开发环境、活跃终端及网络代理已自动锁定免关闭")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("取消") { sentinel.showFocusSheet = false }
                    .keyboardShortcut(.cancelAction)

                let est = sentinel.selectedFocusReclaimBytes
                Button(est > 0 ? "一键清场并释放 (\(ByteFmt.compact(est)))" : "执行内存回收") {
                    sentinel.executeFocusShield()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 580)
    }
}
