import SwiftUI

/// Korus design tokens (korus client/vue/src/styles/variables.css), resolved per light/dark appearance.
enum Theme {
    private static func dynamic(light: String, dark: String, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            return NSColor(Color(hex: isDark ? dark : light) ?? .gray).withAlphaComponent(isDark ? darkAlpha : lightAlpha)
        }))
    }

    static let primary = dynamic(light: "#0B57D0", dark: "#8AB4F8")
    static let onPrimary = dynamic(light: "#FFFFFF", dark: "#062E6F")
    static let primaryContainer = dynamic(light: "#D3E3FD", dark: "#0842A0")
    static let onPrimaryContainer = dynamic(light: "#041E49", dark: "#D3E3FD")
    static let success = dynamic(light: "#079669", dark: "#5ED9A6")
    static let warning = dynamic(light: "#D97708", dark: "#F2B35B")
    static let error = dynamic(light: "#D5351F", dark: "#FF8A78")

    static let surface = dynamic(light: "#F8FAFD", dark: "#0E0F10")
    static let surfaceLowest = dynamic(light: "#FFFFFF", dark: "#131314")
    static let surfaceLow = dynamic(light: "#F0F4F9", dark: "#1E1F20")
    static let surfaceBase = dynamic(light: "#E9EEF6", dark: "#282A2C")
    static let surfaceHigh = dynamic(light: "#DDE3EA", dark: "#333537")

    static let primaryText = dynamic(light: "#1F1F1F", dark: "#E3E3E3")
    static let secondaryText = dynamic(light: "#5E6166", dark: "#A8ABAF")
    static let border = dynamic(light: "#E0E4EA", dark: "#2E3033")
    static let borderStrong = dynamic(light: "#B8BFC8", dark: "#4A4D51")

    static let shellSidebar = Color.clear
    static let shellMain = surfaceLowest

    /// Window backdrop: near-black (near-white in light mode) with a deep blue glow below center.
    static let backdropBase = dynamic(light: "#F8FAFD", dark: "#060708", lightAlpha: 0.65, darkAlpha: 0.97)
    static let backdropGlow = dynamic(light: "#8AB4F8", dark: "#1D2E80", lightAlpha: 0.85, darkAlpha: 0.95)
    static let starColor = dynamic(light: "#4285F4", dark: "#FFFFFF", lightAlpha: 0.35, darkAlpha: 0.9)

    static let selectionBackground = dynamic(light: "#1F1F1F", dark: "#282A2C", lightAlpha: 0.08)
    static let selectionBorder = Color.clear

    static let radiusSmall: CGFloat = 4
    static let radiusMedium: CGFloat = 6
    static let radiusLarge: CGFloat = 8
    static let radiusXL: CGFloat = 14

    // Split pane: unfocused pane dimming
    static let unfocusedOverlayOpacity: Double = 0.1
    static let unfocusedHeaderOpacity: Double = 0.7
}

/// Terminal palettes matched to the Korus surfaces; Skwad hands Ghostty the one for the current appearance.
enum TerminalTheme {
    struct Palette {
        let background: String
        let foreground: String
        let cursor: String
        let selection: String
        let ansi: [String]
    }

    static let light = Palette(
        background: "#FFFFFF", foreground: "#1F1F1F", cursor: "#0B57D0", selection: "#D3E3FD",
        ansi: ["#24292F", "#CF222E", "#116329", "#9A6700", "#0969DA", "#8250DF", "#1B7C83", "#6E7781",
               "#57606A", "#A40E26", "#1A7F37", "#7D4E00", "#218BFF", "#A475F9", "#3192AA", "#8C959F"]
    )

    static let dark = Palette(
        background: "#131314", foreground: "#E3E3E3", cursor: "#8AB4F8", selection: "#24396B",
        ansi: ["#484F58", "#FF7B72", "#3FB950", "#D29922", "#58A6FF", "#BC8CFF", "#39C5CF", "#B1BAC4",
               "#6E7681", "#FFA198", "#56D364", "#E3B341", "#79C0FF", "#D2A8FF", "#56D4DD", "#F0F6FC"]
    )

    static func ghosttyThemeFile(_ palette: Palette) -> String {
        var lines = [
            "background = \(palette.background)",
            "foreground = \(palette.foreground)",
            "cursor-color = \(palette.cursor)",
            "selection-background = \(palette.selection)",
            "selection-foreground = \(palette.foreground)",
        ]
        lines += palette.ansi.enumerated().map { "palette = \($0.offset)=\($0.element)" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A user Ghostty config that picks its own colors wins over Skwad's palettes.
    static func userConfigSetsColors(_ config: String) -> Bool {
        config.components(separatedBy: .newlines).contains { line in
            let key = line.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
            return ["theme", "background", "foreground", "palette"].contains(key)
        }
    }
}

/// Window backdrop: near-black with a deep blue glow, over the behind-window blur, with a twinkling star field.
struct GlassBackdrop: View {
    /// Horizontal glow center in points from the leading edge; nil centers it on the window.
    var glowCenterX: CGFloat?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                BehindWindowBlur()
                Theme.backdropBase
                EllipticalGradient(colors: [Theme.backdropGlow, Theme.backdropGlow.opacity(0.35), .clear],
                                   center: UnitPoint(x: glowCenterX.map { $0 / max(geo.size.width, 1) } ?? 0.55, y: 0.55),
                                   startRadiusFraction: 0, endRadiusFraction: 0.7)
                StarField()
            }
        }
        .ignoresSafeArea()
    }
}

/// Seeded stars (stable across launches) that twinkle; static when Reduce Motion is on.
struct StarField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Star {
        let x, y, size, phase, speed: Double
    }

    static let stars: [Star] = {
        var seed: UInt64 = 0x5EED_5CAD
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        // The first 7 draws were the big sparkles; skipping them keeps every dot where it was.
        return (0..<170).compactMap { index in
            let star = Star(x: next(), y: next(), size: index < 7 ? 5 + next() * 6 : 0.5 + next() * 1.4,
                            phase: next() * .pi * 2, speed: 0.4 + next() * 1.2)
            return index < 7 ? nil : star
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { context in
            let time = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for star in Self.stars {
                    let twinkle = 0.55 + 0.45 * sin(time * star.speed + star.phase)
                    let center = CGPoint(x: star.x * size.width, y: star.y * size.height)
                    canvas.opacity = 0.25 + 0.6 * twinkle
                    canvas.fill(Path(ellipseIn: CGRect(x: center.x - star.size / 2, y: center.y - star.size / 2, width: star.size, height: star.size)), with: .color(Theme.starColor))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .underWindowBackground
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension View {
    /// The rounded, hairline-bordered surface panes float on over the glass backdrop.
    func floatingCard() -> some View {
        self
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
    }
}
