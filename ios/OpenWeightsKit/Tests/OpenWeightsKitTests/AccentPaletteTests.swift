import Foundation
import Testing

/// Both accents (cyan, and pink from You › Pink app color) must stay readable and must not be mistaken for a color that already means
/// something. `Accent` lives in ios/OpenWeights/Shared and is linked into this target
/// (Shared/AccentPalette.swift) so the rule runs with `swift test`.
struct AccentPaletteTests {
    // The app's grounds and cards (Theme.swift Palette).
    static let floor: [Bool: UInt32] = [false: 0xE9EAE7, true: 0x1A1B1D]
    static let card: [Bool: UInt32] = [false: 0xFFFFFF, true: 0x2A2D31]
    // Colors with a fixed meaning: Best, errors, and the competition plates. (Done is the accent.)
    static let roles: [Bool: [String: UInt32]] = [
        false: ["best": 0xF2C230, "danger": 0xC4321F, "plate red": 0xC8323A,
                "plate blue": 0x142B70, "plate green": 0x4CB97A, "plate yellow": 0xE3B21C],
        true: ["best": 0xF2C230, "danger": 0xFF8A7A, "plate red": 0xE5525A,
               "plate blue": 0x2B4FB0, "plate green": 0x7FD9A3, "plate yellow": 0xEBC03A],
    ]

    @Test(arguments: Accent.allCases) func readable(accent: Accent) {
        for dark in [false, true] {
            for high in [false, true] {
                let t = accent.tones(dark: dark, increasedContrast: high)
                let mode = "\(accent) \(dark ? "dark" : "light")\(high ? ", Increase Contrast" : "")"
                // Light mode's white on bright cyan was the owner's pick (Dec 16): 3:1, so labels on
                // the fill are big and bold. Everywhere else, and under Increase Contrast, 4.5:1.
                let onFill = accent == .cyan && !dark && !high ? 3.0 : 4.5
                #expect(ColorMath.contrast(t.fill, t.onFill) >= onFill, "\(mode): text on the fill")
                #expect(ColorMath.contrast(t.fill, Self.floor[dark]!) >= 3, "\(mode): fill on the floor")
                #expect(ColorMath.contrast(t.fill, Self.card[dark]!) >= 3, "\(mode): fill on a card")
                #expect(ColorMath.contrast(t.text, Self.floor[dark]!) >= 4.5, "\(mode): text on the floor")
                #expect(ColorMath.contrast(t.text, Self.card[dark]!) >= 4.5, "\(mode): text on a card")
                #expect(ColorMath.contrast(t.text, t.onFill) >= 4.5, "\(mode): small text on a tag")
            }
        }
    }

    /// Far from Best, errors and the plates: clearly apart in normal vision, and still apart for
    /// deuteranopes and protanopes.
    @Test(arguments: Accent.allCases) func apartFromRoles(accent: Accent) {
        for dark in [false, true] {
            for high in [false, true] {
                let fill = accent.tones(dark: dark, increasedContrast: high).fill
                for (role, color) in Self.roles[dark]! {
                    let mode = "\(accent) vs \(role), \(dark ? "dark" : "light")\(high ? ", Increase Contrast" : "")"
                    #expect(ColorMath.deltaE(fill, color) >= 35, "\(mode)")
                    #expect(ColorMath.deltaE(fill, color, vision: .deuteranopia) >= 20, "\(mode), deuteranopia")
                    #expect(ColorMath.deltaE(fill, color, vision: .protanopia) >= 20, "\(mode), protanopia")
                }
            }
        }
    }

    /// The checks catch what the canvas review rejected: dark teal next to done, orange in light mode.
    /// Cyan is the default; a phone that never flipped the switch stays cyan.
    @Test func cyanIsTheDefault() {
        #expect(Accent.allCases == [.cyan, .pink])
        #expect(Accent.cyan.iconName == nil)
        #expect(Accent.pink.iconName == "AppIconPink")
    }

    @Test func rejectsTheColorsWeLeftOut() {
        #expect(ColorMath.deltaE(0x3FD0C2, 0x4CC082) < 35) // teal vs the old done green, dark
        #expect(ColorMath.contrast(0xF2661B, 0xE9EAE7) < 3) // orange on the light floor
        #expect(ColorMath.deltaE(0x2B4FB0, 0x2B4FB0) < 35) // rank blue is the 45 lb plate
    }
}

/// WCAG contrast and CIELAB distance (ΔE 1976), with Machado (2009) full-severity color-blind views.
enum ColorMath {
    enum Vision { case normal, deuteranopia, protanopia }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func deltaE(_ a: UInt32, _ b: UInt32, vision: Vision = .normal) -> Double {
        let x = lab(seen(a, vision)), y = lab(seen(b, vision))
        return ((x.0 - y.0) * (x.0 - y.0) + (x.1 - y.1) * (x.1 - y.1) + (x.2 - y.2) * (x.2 - y.2)).squareRoot()
    }

    static func channels(_ c: UInt32) -> [Double] { [Double(c >> 16 & 255) / 255, Double(c >> 8 & 255) / 255, Double(c & 255) / 255] }
    static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func gamma(_ v: Double) -> Double { let v = min(1, max(0, v)); return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    static func luminance(_ c: UInt32) -> Double {
        let l = channels(c).map(linear)
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }

    /// sRGB (0–1) as someone with the given vision sees it.
    static func seen(_ c: UInt32, _ vision: Vision) -> [Double] {
        let rgb = channels(c)
        let m: [[Double]]
        switch vision {
        case .normal: return rgb
        case .deuteranopia: m = [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]]
        case .protanopia: m = [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]]
        }
        let l = rgb.map(linear)
        return (0..<3).map { i in gamma(m[i][0] * l[0] + m[i][1] * l[1] + m[i][2] * l[2]) }
    }

    static func lab(_ rgb: [Double]) -> (Double, Double, Double) {
        let l = rgb.map(linear)
        let x = (0.4124 * l[0] + 0.3576 * l[1] + 0.1805 * l[2]) / 0.95047
        let y = 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        let z = (0.0193 * l[0] + 0.1192 * l[1] + 0.9505 * l[2]) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116.0 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }
}
