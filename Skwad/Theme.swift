import SwiftUI

/// Korus design tokens (korus client/vue/src/styles/variables.css), resolved per light/dark appearance.
enum Theme {
    private static func dynamic(light: String, dark: String, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            return NSColor(Color(hex: isDark ? dark : light) ?? .gray).withAlphaComponent(isDark ? darkAlpha : lightAlpha)
        }))
    }

    static let primary = dynamic(light: "#1B4FB2", dark: "#7DA6FF")
    static let onPrimary = dynamic(light: "#FFFFFF", dark: "#081B3F")
    static let primaryContainer = dynamic(light: "#EFF4FF", dark: "#17356E")
    static let onPrimaryContainer = dynamic(light: "#1E4B97", dark: "#C9DBFF")
    static let success = dynamic(light: "#079669", dark: "#5ED9A6")
    static let warning = dynamic(light: "#D97708", dark: "#F2B35B")
    static let error = dynamic(light: "#D5351F", dark: "#FF8A78")

    static let surface = dynamic(light: "#F9F9F9", dark: "#0D0F12")
    static let surfaceLowest = dynamic(light: "#FFFFFF", dark: "#15181D")
    static let surfaceLow = dynamic(light: "#F4F4F4", dark: "#1B1F25")
    static let surfaceBase = dynamic(light: "#EFEFEF", dark: "#232832")
    static let surfaceHigh = dynamic(light: "#E8E8E8", dark: "#2B313C")

    static let primaryText = dynamic(light: "#0D0D0D", dark: "#F1F4F8")
    static let secondaryText = dynamic(light: "#666666", dark: "#AAB3C0")
    static let border = dynamic(light: "#DEDEDE", dark: "#323946")
    static let borderStrong = dynamic(light: "#B0B0B0", dark: "#566171")

    static let shellSidebar = dynamic(light: "#FFFFFF", dark: "#15181D", lightAlpha: 0.12, darkAlpha: 0.20)
    static let shellMain = surfaceLowest

    // Gemini's signature blue-to-violet glow, washed over the translucent window.
    static let glowBlue = dynamic(light: "#4285F4", dark: "#4285F4", lightAlpha: 0.45, darkAlpha: 0.45)
    static let glowViolet = dynamic(light: "#9B72CB", dark: "#9B72CB", lightAlpha: 0.32, darkAlpha: 0.35)
    static let glowRose = dynamic(light: "#D96570", dark: "#D96570", lightAlpha: 0.16, darkAlpha: 0.18)

    static let selectionBackground = surfaceBase
    static let selectionBorder = Color.clear

    static let radiusSmall: CGFloat = 4
    static let radiusMedium: CGFloat = 6
    static let radiusLarge: CGFloat = 8
    static let radiusXL: CGFloat = 12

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
        background: "#FFFFFF", foreground: "#0D0D0D", cursor: "#1B4FB2", selection: "#D6E2FA",
        ansi: ["#24292F", "#CF222E", "#116329", "#9A6700", "#0969DA", "#8250DF", "#1B7C83", "#6E7781",
               "#57606A", "#A40E26", "#1A7F37", "#7D4E00", "#218BFF", "#A475F9", "#3192AA", "#8C959F"]
    )

    static let dark = Palette(
        background: "#15181D", foreground: "#F1F4F8", cursor: "#7DA6FF", selection: "#17356E",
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

/// Translucent window backdrop: behind-window blur with Gemini-style radial glows.
struct GlassBackdrop: View {
    var body: some View {
        ZStack {
            BehindWindowBlur()
            RadialGradient(colors: [Theme.glowBlue, .clear], center: .topLeading, startRadius: 0, endRadius: 1100)
            RadialGradient(colors: [Theme.glowViolet, .clear], center: .bottomLeading, startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Theme.glowRose, .clear], center: .topTrailing, startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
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
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}
