import SwiftUI

/// The picked theme and its colours. Views that read a `Theme` token redraw when it changes.
@Observable
final class ThemeStore {
    static let shared = ThemeStore()
    static let paletteChanged = Notification.Name("themePaletteChanged")
    private static let blueHourStep: TimeInterval = 120

    var theme: AppTheme {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.key)
            refresh()
        }
    }
    private(set) var palette: Palette

    static var minuteOfDay: Int {
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return (now.hour ?? 0) * 60 + (now.minute ?? 0)
    }

    private init() {
        let theme = AppTheme.saved(in: .standard)
        self.theme = theme
        palette = theme.palette(minute: Self.minuteOfDay)
        Timer.scheduledTimer(withTimeInterval: Self.blueHourStep, repeats: true) { [weak self] _ in
            if self?.theme == .blueHour { self?.refresh() }
        }
    }

    func refresh() {
        let new = theme.palette(minute: Self.minuteOfDay)
        applyAppearance(new)
        guard new != palette else { return }
        palette = new
        NotificationCenter.default.post(name: Self.paletteChanged, object: nil)
    }

    private func applyAppearance(_ palette: Palette) {
        // NSApp is missing in Xcode previews.
        NSApp?.appearance = NSAppearance(named: palette.isLight ? .aqua : .darkAqua)
    }
}

enum Theme {
    private static var palette: Palette { ThemeStore.shared.palette }

    static var primary: Color { Color(rgba: palette.accent) }
    static var onPrimary: Color { palette.isLight ? .white : Color(rgba: palette.solid) }
    static var primaryContainer: Color { primary.opacity(0.22) }
    static var onPrimaryContainer: Color { primary }
    static var success: Color { Color(rgba: palette.success) }
    static var warning: Color { Color(rgba: palette.warning) }
    static var error: Color { Color(rgba: palette.error) }

    static var primaryText: Color { Color(rgba: palette.text) }
    static var secondaryText: Color { Color(rgba: palette.muted) }
    static var border: Color { Color(rgba: palette.border) }
    static var borderStrong: Color { Color(rgba: palette.faint) }

    /// Cards let the window's light through. `solid` is a card nothing shows through; `surface` floats over other content.
    static var card: Color { Color(rgba: palette.card) }
    static var solid: Color { Color(rgba: palette.solid) }
    static var surface: Color { Color(rgba: palette.surface) }

    static var track: Color { Color(rgba: palette.track) }
    static var hover: Color { Color(rgba: palette.hover) }
    static var selectionBackground: Color { Color(rgba: palette.selected) }

    static let radiusSmall: CGFloat = 4
    static let radiusMedium: CGFloat = 6
    static let radiusLarge: CGFloat = 8
    static let radiusXL: CGFloat = 14

    // Split pane: unfocused pane dimming
    static let unfocusedOverlayOpacity: Double = 0.1
    static let unfocusedHeaderOpacity: Double = 0.7
}

extension Color {
    /// 0xRRGGBBAA
    init(rgba: UInt32) {
        let channel = { (shift: UInt32) in Double((rgba >> shift) & 0xFF) / 255 }
        self.init(.sRGB, red: channel(24), green: channel(16), blue: channel(8), opacity: channel(0))
    }
}

enum TerminalTheme {
    /// Ghostty paints no background of its own, so the card under it shows; `background` still drives its contrast.
    static func ghosttyThemeFile(_ palette: Palette) -> String {
        let hex = { (rgba: UInt32) in String(format: "#%06X", rgba >> 8) }
        var lines = [
            "background = \(hex(palette.solid))",
            "background-opacity = 0",
            "foreground = \(hex(palette.text))",
            "cursor-color = \(hex(palette.accent))",
            "selection-background = \(hex(Palette.mix(palette.solid, palette.accent, 0.3)))",
            "selection-foreground = \(hex(palette.text))",
        ]
        lines += palette.ansi.enumerated().map { "palette = \($0.offset)=\(hex($0.element))" }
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

/// The window colour with the theme's picture on it, or its light: from the left to half way, and faintly from the bottom.
struct ThemeLight: View {
    let theme: AppTheme
    let palette: Palette
    let solid: Bool

    var body: some View {
        let light = Color(rgba: palette.light)
        GeometryReader { geo in
            Color(rgba: solid ? palette.background | 0xFF : palette.background)
            if let scene = theme.scene {
                Image(scene).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            } else {
                LinearGradient(colors: [light, light.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.5)
                LinearGradient(colors: [light.opacity(0.3), light.opacity(0)], startPoint: .bottom, endPoint: .top)
                    .frame(height: geo.size.height * 0.6)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Window backdrop. In full screen nothing is behind the window, so it turns solid there.
struct ThemeBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var fullScreen = false

    var body: some View {
        let solid = reduceTransparency || fullScreen
        ZStack {
            if !solid { BehindWindowBlur() }
            ThemeLight(theme: ThemeStore.shared.theme, palette: ThemeStore.shared.palette, solid: solid)
        }
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in fullScreen = false }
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
    /// The rounded, hairline-bordered card that rests on the window's backdrop.
    func floatingCard(fill: Color? = nil) -> some View {
        self
            .background(fill ?? Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }

    func themedSheet() -> some View {
        tint(Theme.primary).scrollContentBackground(.hidden).presentationBackground(Theme.surface)
    }
}

/// Bordered prominent, with text that stays readable on the pale accents of the dark themes.
/// macOS ignores a text colour set on the button, so it goes on the label.
struct ProminentButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.foregroundStyle(isEnabled ? Theme.onPrimary : Theme.secondaryText)
        }
        .buttonStyle(.borderedProminent)
    }
}

extension PrimitiveButtonStyle where Self == ProminentButtonStyle {
    static var themedProminent: ProminentButtonStyle { ProminentButtonStyle() }
}
