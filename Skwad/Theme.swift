import SwiftUI

/// Korus design tokens (korus client/vue/src/styles/variables.css), resolved per light/dark appearance.
enum Theme {
    private static func dynamic(light: String, dark: String) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            return NSColor(Color(hex: isDark ? dark : light) ?? .gray)
        }))
    }

    static let primary = dynamic(light: "#1B4FB2", dark: "#7DA6FF")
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

    static let shellSidebar = surfaceLow
    static let shellMain = surfaceLowest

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
