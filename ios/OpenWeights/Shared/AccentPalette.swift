import Foundation

/// The app's one accent: cyan (canvas page "Cyan, the one accent"). It marks what to press
/// (Start, Set done, Finish, links), what's done (ticks, done days and sets) and today, the way the
/// archived lime design did. `AccentPaletteTests` keeps it readable and apart from Best, errors
/// and every plate color, for color-blind lifters too. Plain Foundation so the app, the widgets
/// and the tests share it.
enum Accent {
    struct Tones: Sendable, Equatable {
        /// Buttons, done marks, today's ring, selected chips and switches.
        let fill: UInt32
        /// Text and icons on `fill`.
        let onFill: UInt32
        /// The accent as text or an icon on a card or the floor; also the fill under small
        /// text (tags), where `onFill` must read at 4.5:1.
        let text: UInt32
    }

    /// Light mode uses a brighter cyan with white text (the owner's pick, Dec 16): 3.6:1, so labels
    /// on the fill are big and bold. Increase Contrast moves to a deeper cyan where white is 7.7:1.
    static func tones(dark: Bool, increasedContrast: Bool = false) -> Tones {
        switch (dark, increasedContrast) {
        case (false, false): Tones(fill: 0x0890C0, onFill: 0xFFFFFF, text: 0x0C6A85)
        case (true, false): Tones(fill: 0x2EC7FF, onFill: 0x17191C, text: 0x5CD3FF)
        case (false, true): Tones(fill: 0x0A5A70, onFill: 0xFFFFFF, text: 0x0A5A70)
        case (true, true): Tones(fill: 0x8FE0FF, onFill: 0x17191C, text: 0x8FE0FF)
        }
    }
}
