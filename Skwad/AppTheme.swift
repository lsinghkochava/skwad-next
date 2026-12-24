import Foundation

/// Grue's colours as 0xRRGGBBAA. The values live in Palettes.generated.swift.
struct Palette: Equatable {
    var background, light, card, solid, surface, border, text, muted, faint, accent, error, success, warning, track, hover, selected: UInt32
    var ansi: [UInt32]
    var isLight: Bool

    private static let channels: [WritableKeyPath<Palette, UInt32>] = [
        \.background, \.light, \.card, \.solid, \.surface, \.border, \.text, \.muted, \.faint, \.accent,
        \.error, \.success, \.warning, \.track, \.hover, \.selected,
    ]

    func mixed(with other: Palette, progress: Double) -> Palette {
        var result = self
        for key in Self.channels { result[keyPath: key] = Self.mix(self[keyPath: key], other[keyPath: key], progress) }
        result.ansi = zip(ansi, other.ansi).map { Self.mix($0, $1, progress) }
        return result
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ progress: Double) -> UInt32 {
        [24, 16, 8, 0].reduce(0) { result, shift in
            let from = Double((a >> shift) & 0xFF), to = Double((b >> shift) & 0xFF)
            return result | UInt32((from + (to - from) * progress).rounded()) << shift
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case midnight, glacier, cobalt, dark, ember, tide, dusk, steel, light, sky, blueHour
    case moonlight, surf, bonfire, sunset, blueprint, iceberg, foundry, clouds, lantern, phosphor, arcade, bleen, bubblegum, matcha

    static let key = "theme"

    var id: String { rawValue }
    var title: String { self == .blueHour ? "Blue Hour" : rawValue.capitalized }

    /// Themes with a picture behind the cards instead of the light from the left.
    var scene: String? { fixedPalette.light == 0 ? "Scenes/\(rawValue)" : nil }

    /// `minute` is minutes after midnight; only Blue Hour depends on it.
    func palette(minute: Int) -> Palette {
        guard self == .blueHour else { return fixedPalette }
        let (from, to, progress) = Self.blueHour(at: minute)
        return from.fixedPalette.mixed(with: to.fixedPalette, progress: progress)
    }

    /// The saved theme, or the one that replaces the old Appearance setting.
    static func saved(in defaults: UserDefaults) -> AppTheme {
        defaults.string(forKey: key).flatMap(AppTheme.init) ?? (defaults.string(forKey: "appearanceMode") == "light" ? .light : .midnight)
    }

    /// All dark: text can't be read half way to a light theme.
    private static let hours: [(start: Int, theme: AppTheme)] = [
        (5 * 60, .midnight), (7 * 60 + 30, .glacier), (13 * 60, .cobalt), (18 * 60 + 30, .dark), (21 * 60 + 30, .midnight),
    ]

    static func blueHour(at minute: Int) -> (from: AppTheme, to: AppTheme, progress: Double) {
        let day = 24 * 60
        let next = hours.firstIndex { $0.start > minute } ?? 0
        let previous = (next + hours.count - 1) % hours.count
        let since = (minute + day - hours[previous].start) % day
        let length = (hours[next].start + day - hours[previous].start) % day
        return (hours[previous].theme, hours[next].theme, Double(since) / Double(length))
    }
}
