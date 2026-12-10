import AppKit
import SwiftUI

struct RefinedAppleGlassShield: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let cx = rect.midX
        let top = rect.minY
        let bot = rect.maxY
        let left = rect.minX
        let right = rect.maxX
        let shoulderXOffset = w * 0.46
        let shoulderY = top + h * 0.115
        let sideStartY = top + h * 0.235

        var p = Path()
        p.move(to: CGPoint(x: cx, y: top))
        p.addCurve(
            to: CGPoint(x: cx + shoulderXOffset, y: shoulderY),
            control1: CGPoint(x: cx + w * 0.14, y: top + h * 0.055),
            control2: CGPoint(x: cx + w * 0.34, y: top + h * 0.082)
        )
        p.addQuadCurve(to: CGPoint(x: right, y: sideStartY), control: CGPoint(x: right, y: shoulderY + h * 0.012))
        p.addCurve(
            to: CGPoint(x: cx + w * 0.065, y: bot - h * 0.024),
            control1: CGPoint(x: right - w * 0.005, y: top + h * 0.61),
            control2: CGPoint(x: cx + w * 0.27, y: bot - h * 0.145)
        )
        p.addQuadCurve(to: CGPoint(x: cx - w * 0.065, y: bot - h * 0.024), control: CGPoint(x: cx, y: bot + h * 0.012))
        p.addCurve(
            to: CGPoint(x: left, y: sideStartY),
            control1: CGPoint(x: cx - w * 0.27, y: bot - h * 0.145),
            control2: CGPoint(x: left + w * 0.005, y: top + h * 0.61)
        )
        p.addQuadCurve(to: CGPoint(x: cx - shoulderXOffset, y: shoulderY), control: CGPoint(x: left, y: shoulderY + h * 0.012))
        p.addCurve(
            to: CGPoint(x: cx, y: top),
            control1: CGPoint(x: cx - w * 0.34, y: top + h * 0.082),
            control2: CGPoint(x: cx - w * 0.14, y: top + h * 0.055)
        )
        p.closeSubpath()
        return p
    }
}

struct MemoryGuardAdaptiveIcon: View {
    let isDark: Bool

    var body: some View {
        ZStack {
            ZStack {
                // Base Squircle: Space-Black Anodized Titanium (Dark) vs Porcelain Ceramic White (Light, matching Orca)
                RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.155, green: 0.175, blue: 0.228), Color(red: 0.082, green: 0.094, blue: 0.128), Color(red: 0.042, green: 0.048, blue: 0.068)]
                                : [Color.white, Color(red: 0.962, green: 0.974, blue: 0.992), Color(red: 0.902, green: 0.926, blue: 0.964)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                if isDark {
                    Ellipse()
                        .fill(RadialGradient(colors: [Color.white.opacity(0.08), Color.clear], center: .center, startRadius: 10, endRadius: 380))
                        .frame(width: 760, height: 340)
                        .offset(y: -260)
                }

                // Subsurface Sapphire Ambient Glow
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 0.14, green: 0.56, blue: 1.0).opacity(isDark ? 0.48 : 0.22),
                                Color(red: 0.22, green: 0.28, blue: 0.94).opacity(isDark ? 0.18 : 0.07),
                                Color.clear
                            ],
                            center: .center, startRadius: 20, endRadius: 340
                        )
                    )
                    .frame(width: 660, height: 660)

                // CNC Machined Concentric Groove
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: isDark
                                ? [Color.white.opacity(0.11), Color.white.opacity(0.02), Color.white.opacity(0.07)]
                                : [Color.black.opacity(0.06), Color.black.opacity(0.015), Color.black.opacity(0.04)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 2.2
                    )
                    .frame(width: 620, height: 620)

                // Back Layer: Luminous Glacial-Sapphire Crystal Core
                RefinedAppleGlassShield()
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.44, green: 0.92, blue: 1.0), Color(red: 0.16, green: 0.54, blue: 1.0), Color(red: 0.24, green: 0.20, blue: 0.88)]
                                : [Color(red: 0.22, green: 0.78, blue: 1.0), Color(red: 0.09, green: 0.44, blue: 0.98), Color(red: 0.14, green: 0.18, blue: 0.76)],
                            startPoint: .topTrailing, endPoint: .bottomLeading
                        )
                    )
                    .overlay(RefinedAppleGlassShield().stroke(Color.white.opacity(isDark ? 0.55 : 0.70), lineWidth: 2.2))
                    .frame(width: 374, height: 428)
                    .offset(x: 24, y: -18)
                    .shadow(color: Color(red: 0.10, green: 0.48, blue: 0.98).opacity(isDark ? 0.45 : 0.28), radius: 26, x: 4, y: 14)

                // Front Layer: Translucent Frosted Liquid-Glass Shield Pane
                ZStack {
                    RefinedAppleGlassShield()
                        .fill(
                            LinearGradient(
                                colors: isDark
                                    ? [Color.white.opacity(0.36), Color(red: 0.70, green: 0.88, blue: 1.0).opacity(0.18), Color(red: 0.12, green: 0.26, blue: 0.58).opacity(0.28)]
                                    : [Color(red: 0.10, green: 0.16, blue: 0.30).opacity(0.84), Color(red: 0.12, green: 0.28, blue: 0.62).opacity(0.74), Color(red: 0.07, green: 0.14, blue: 0.34).opacity(0.88)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                    RefinedAppleGlassShield()
                        .fill(
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(isDark ? 0.34 : 0.28), location: 0.0),
                                    .init(color: Color.white.opacity(0.06), location: 0.36),
                                    .init(color: Color.clear, location: 0.65)
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                    RefinedAppleGlassShield()
                        .stroke(
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(0.95), location: 0.0),
                                    .init(color: Color(red: 0.68, green: 0.90, blue: 1.0).opacity(0.55), location: 0.38),
                                    .init(color: Color.white.opacity(0.16), location: 0.70),
                                    .init(color: Color(red: 0.40, green: 0.80, blue: 1.0).opacity(0.60), location: 1.0)
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: 4.2
                        )
                }
                .frame(width: 400, height: 458)
                .offset(x: -12, y: 8)
                .shadow(color: (isDark ? Color.black.opacity(0.54) : Color(red: 0.05, green: 0.14, blue: 0.36).opacity(0.28)), radius: 24, x: -8, y: 18)

                RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: isDark
                                ? [Color.white.opacity(0.30), Color.white.opacity(0.07), Color.white.opacity(0.13)]
                                : [Color.white.opacity(0.95), Color.black.opacity(0.06), Color.black.opacity(0.10)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 3.0
                    )
            }
            .frame(width: 824, height: 824)
            .shadow(color: Color.black.opacity(isDark ? 0.32 : 0.16), radius: 22, x: 0, y: 12)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
func writeIconset(isDark: Bool, dir: URL) -> NSImage {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let renderer = ImageRenderer(content: MemoryGuardAdaptiveIcon(isDark: isDark))
    renderer.scale = 1.0
    let master = renderer.nsImage ?? NSImage()
    let specs: [(Int, String)] = [
        (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")
    ]
    for (px, name) in specs {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { continue }
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)
        ctx?.imageInterpolation = .high
        NSGraphicsContext.current = ctx
        master.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent(name))
        }
    }
    return master
}

let args = CommandLine.arguments
Task { @MainActor in
    if args.count >= 3 {
        let lightImg = writeIconset(isDark: false, dir: URL(fileURLWithPath: args[1]))
        let darkImg = writeIconset(isDark: true, dir: URL(fileURLWithPath: args[2]))
        if args.count >= 4 {
            let W = 720, H = 360
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: W / 2, height: H).fill()
            NSColor(calibratedWhite: 0.11, alpha: 1.0).setFill()
            NSRect(x: W / 2, y: 0, width: W / 2, height: H).fill()
            lightImg.draw(in: NSRect(x: 45, y: 45, width: 270, height: 270))
            darkImg.draw(in: NSRect(x: 405, y: 45, width: 270, height: 270))
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[3]))
        }
    }
    exit(0)
}
RunLoop.main.run()
