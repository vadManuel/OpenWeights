import Foundation

/// The app's one accent: cyan by default, or pink with You › Pink app color (canvas page "Cyan, the
/// one accent"). It marks what to press (Start, Set done, Finish, links), what's done (ticks, done
/// days and sets) and today, the way the archived lime design did. The app icon, the widgets and
/// the Lock Screen follow it. `AccentPaletteTests` keeps both colors readable and apart from Best,
/// errors and every plate color, for color-blind lifters too. Plain Foundation so the app, the
/// widgets and the tests share it.
enum Accent: String, CaseIterable, Sendable {
    case cyan, pink

    struct Tones: Sendable, Equatable {
        /// Buttons, done marks, today's ring, selected chips and switches.
        let fill: UInt32
        /// Text and icons on `fill`.
        let onFill: UInt32
        /// The accent as text or an icon on a card or the floor; also the fill under small
        /// text (tags), where `onFill` must read at 4.5:1.
        let text: UInt32
    }

    /// Light-mode cyan is a brighter cyan with white text (the owner's pick, Dec 16): 3.6:1, so
    /// labels on the fill are big and bold. Increase Contrast moves to deeper tones.
    func tones(dark: Bool, increasedContrast: Bool = false) -> Tones {
        switch (self, dark, increasedContrast) {
        case (.cyan, false, false): Tones(fill: 0x0890C0, onFill: 0xFFFFFF, text: 0x0C6A85)
        case (.cyan, true, false): Tones(fill: 0x2EC7FF, onFill: 0x17191C, text: 0x5CD3FF)
        case (.cyan, false, true): Tones(fill: 0x0A5A70, onFill: 0xFFFFFF, text: 0x0A5A70)
        case (.cyan, true, true): Tones(fill: 0x8FE0FF, onFill: 0x17191C, text: 0x8FE0FF)
        // Hot pink (owner, Dec 16).
        case (.pink, false, false): Tones(fill: 0xD80A80, onFill: 0xFFFFFF, text: 0xB00C6C)
        case (.pink, true, false): Tones(fill: 0xFF2E9A, onFill: 0x17191C, text: 0xFF7AC0)
        case (.pink, false, true): Tones(fill: 0xA30A60, onFill: 0xFFFFFF, text: 0xA30A60)
        case (.pink, true, true): Tones(fill: 0xFF8CC8, onFill: 0x17191C, text: 0xFF8CC8)
        }
    }

    /// The alternate app icon in this color (asset catalog name); nil = the main (cyan) icon.
    var iconName: String? {
        switch self {
        case .cyan: nil
        case .pink: "AppIconPink"
        }
    }

    /// Kept in the App Group, so the widgets and the Live Activity draw in the same color. A new
    /// key: the old App color setting ("accentColor") is ignored, so every phone starts on cyan.
    static let appGroup = "group.app.openweights.ios"
    static let storageKey = "accent"

    static var saved: Accent {
        UserDefaults(suiteName: appGroup)?.string(forKey: storageKey).flatMap(Accent.init(rawValue:)) ?? .cyan
    }

    func save() {
        UserDefaults(suiteName: Self.appGroup)?.set(rawValue, forKey: Self.storageKey)
    }
}
