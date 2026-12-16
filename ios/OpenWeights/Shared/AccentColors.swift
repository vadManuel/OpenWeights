import SwiftUI
import UIKit

extension Accent {
    enum Part: Sendable { case fill, onFill, text }

    /// One part of the accent as a SwiftUI color that follows light and dark mode and Increase Contrast.
    static func color(_ part: Part) -> Color {
        Color(UIColor { traits in
            let t = tones(dark: traits.userInterfaceStyle == .dark, increasedContrast: traits.accessibilityContrast == .high)
            return UIColor(rgb: t.value(part))
        })
    }

    /// For places that are always dark (the Lock Screen card, the Dynamic Island).
    static func darkColor(_ part: Part) -> Color {
        Color(uiColor: UIColor(rgb: tones(dark: true).value(part)))
    }
}

extension Accent.Tones {
    func value(_ part: Accent.Part) -> UInt32 {
        switch part {
        case .fill: fill
        case .onFill: onFill
        case .text: text
        }
    }
}
