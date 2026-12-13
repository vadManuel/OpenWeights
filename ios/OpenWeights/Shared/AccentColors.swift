import SwiftUI
import UIKit

extension AccentChoice {
    enum Part: Sendable { case fill, onFill, text }

    /// One part of the color as a SwiftUI color that follows light and dark mode and Increase Contrast.
    func color(_ part: Part) -> Color {
        let choice = self
        return Color(UIColor { traits in
            let t = choice.tones(dark: traits.userInterfaceStyle == .dark, increasedContrast: traits.accessibilityContrast == .high)
            return UIColor(rgb: t.value(part))
        })
    }

    /// For places that are always dark (the Lock Screen card, the Dynamic Island).
    func darkColor(_ part: Part) -> Color {
        Color(uiColor: UIColor(rgb: tones(dark: true).value(part)))
    }
}

extension AccentChoice.Tones {
    func value(_ part: AccentChoice.Part) -> UInt32 {
        switch part {
        case .fill: fill
        case .onFill: onFill
        case .text: text
        }
    }
}
