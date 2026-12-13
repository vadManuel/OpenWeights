import SwiftUI

/// While the app loads (the history, the score and awards, a sync): the icon's barbell end,
/// its plates going on one by one as the loading gets through its steps.
struct LaunchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 28) {
            LogoMark(plates: reduceMotion ? 3 : model.launchStep)
                .frame(width: 168, height: 168)
            Text("OpenWeights").font(.stamped(30, weight: .black)).foregroundStyle(Palette.text)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { RubberFloor().ignoresSafeArea() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("OpenWeights, loading")
    }
}

/// The app icon's mark, drawn: the bar from the edge, a collar, three plates, the end collar.
/// `plates` of the three are on (the rest still to load).
struct LogoMark: View {
    var plates = 3
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 1024
            func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> Path {
                Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: r * s)
            }
            let steel = Color(hex: 0xD3D6D9), steelEdge = Color(hex: 0x3F4246)
            let plate = scheme == .dark ? Color(hex: 0xECEEEA) : Color(hex: 0x17191C)
            let plateEdge = scheme == .dark ? Color(hex: 0x0E0F10) : Color.black
            for p in [rect(-40, 478, 320, 68, 34), rect(280, 402, 48, 220, 14), rect(674, 422, 44, 180, 12), rect(730, 460, 150, 104, 22)] {
                ctx.fill(p, with: .color(steel)); ctx.stroke(p, with: .color(steelEdge), lineWidth: 10 * s)
            }
            let all = [rect(340, 192, 104, 640, 28), rect(458, 192, 104, 640, 28), rect(576, 277, 84, 470, 26)]
            for (i, p) in all.enumerated() {
                if i < plates {
                    ctx.fill(p, with: .color(plate)); ctx.stroke(p, with: .color(plateEdge), lineWidth: 10 * s)
                } else {
                    ctx.stroke(p, with: .color(Palette.stroke.opacity(0.6)), style: StrokeStyle(lineWidth: 8 * s, dash: [26 * s, 18 * s]))
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: plates)
        .accessibilityHidden(true)
    }
}
