import Foundation

/// The app color the person picks in You › App color (canvas page "App color: pick your accent").
/// Only colors that pass `AccentPaletteTests` belong here: readable text on the fill, a fill that
/// shows on the floor and on cards, and far enough from done, Best, errors and every plate color,
/// for color-blind lifters too. Plain Foundation so the app, the widgets and the tests share it.
enum AccentChoice: String, CaseIterable, Identifiable, Sendable {
    case blackAndWhite, pink, cyan

    struct Tones: Sendable, Equatable {
        /// Buttons, today's dot, selected chips and switches.
        let fill: UInt32
        /// Text and icons on `fill`.
        let onFill: UInt32
        /// The color as text or an icon on a card or the floor.
        let text: UInt32
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .blackAndWhite: "Black and white"
        case .pink: "Pink"
        case .cyan: "Cyan"
        }
    }

    func tones(dark: Bool, increasedContrast: Bool = false) -> Tones {
        switch (self, dark, increasedContrast) {
        case (.blackAndWhite, false, _): Tones(fill: 0x17191C, onFill: 0xFFFFFF, text: 0x17191C)
        case (.blackAndWhite, true, _): Tones(fill: 0xECEEEA, onFill: 0x17191C, text: 0xECEEEA)
        case (.pink, false, false): Tones(fill: 0xC42A82, onFill: 0xFFFFFF, text: 0xB0246F)
        case (.pink, true, false): Tones(fill: 0xEC5AA8, onFill: 0x17191C, text: 0xF7A0CF)
        case (.pink, false, true): Tones(fill: 0x9E1D67, onFill: 0xFFFFFF, text: 0x9E1D67)
        case (.pink, true, true): Tones(fill: 0xF7A0CF, onFill: 0x17191C, text: 0xF7A0CF)
        case (.cyan, false, false): Tones(fill: 0x0E7793, onFill: 0xFFFFFF, text: 0x0C6A85)
        case (.cyan, true, false): Tones(fill: 0x2EC7FF, onFill: 0x17191C, text: 0x5CD3FF)
        case (.cyan, false, true): Tones(fill: 0x0A5A70, onFill: 0xFFFFFF, text: 0x0A5A70)
        case (.cyan, true, true): Tones(fill: 0x8FE0FF, onFill: 0x17191C, text: 0x8FE0FF)
        }
    }

    /// The alternate app icon in this color (asset catalog names); nil = the black-and-white icon.
    var iconName: String? {
        switch self {
        case .blackAndWhite: nil
        case .pink: "AppIconPink"
        case .cyan: "AppIconCyan"
        }
    }

    /// Kept in the App Group, so the widgets and the Live Activity draw in the same color.
    static let appGroup = "group.app.openweights.ios"
    static let storageKey = "accentColor"
    /// Whether the app icon follows the color (off by default).
    static let iconKey = "accentIcon"

    static var saved: AccentChoice {
        UserDefaults(suiteName: appGroup)?.string(forKey: storageKey).flatMap(AccentChoice.init(rawValue:)) ?? .blackAndWhite
    }

    func save() {
        UserDefaults(suiteName: Self.appGroup)?.set(rawValue, forKey: Self.storageKey)
    }
}
