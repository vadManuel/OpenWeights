import OpenWeightsKit
import SwiftUI

/// "Support OpenWeights": the app is free, a tip is a plate. Nothing is ever locked.
struct SupportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var store = SupportStore.shared
    @State private var thanked: TipJar.Tier?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let thanked { ThanksView(tier: thanked) { dismiss() } } else { offer }
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } } }
            .screenBackground()
        }
        .task { await store.loadProducts() }
        .alert("The tip didn't go through", isPresented: .init(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    var offer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Support OpenWeights").font(.stamped(30, weight: .black)).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text("Free, no ads, no subscription. Tips keep the server running.")
                    .font(.body).foregroundStyle(Palette.secondary).padding(.top, 12)
                HStack(spacing: 10) {
                    ForEach(TipJar.tiers) { tier in tile(tier) }
                }
                .padding(.top, 24)
                if TipJar.enabled {
                    Text("A one-time tip, paid through Apple. It unlocks nothing: everything stays free for everyone.")
                        .font(.subheadline).foregroundStyle(Palette.secondary).padding(.top, 18)
                } else {
                    Text("Tips aren't open yet. Everything in OpenWeights stays free either way.")
                        .font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1.5) }
                        .padding(.top, 18)
                }
            }
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 24)
        }
    }

    func tile(_ tier: TipJar.Tier) -> some View {
        let kg = model.units.load == .kg
        let plate = kg ? tier.kg : tier.lb
        let unit = kg ? "kg" : "lb"
        let price = store.price(tier)
        return Button {
            Task {
                switch await store.buy(tier) {
                case .thanked: withAnimation(.snappy) { thanked = tier }
                case let .failed(why): problem = why
                case .cancelled, .pending: break
                }
            }
        } label: {
            VStack(spacing: 6) {
                PlateTile(plate: plate, unit: unit).frame(height: 120)
                Text(price).font(.stamped(20, weight: .heavy)).monospacedDigit().foregroundStyle(Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(tier.name).font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 14).padding(.horizontal, 4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1.5) }
            .compositingGroup().opacity(store.canBuy(tier) ? 1 : 0.6)
            .overlay { if store.buying == tier.id { ProgressView() } }
        }
        .buttonStyle(.plain)
        .disabled(!store.canBuy(tier))
        .accessibilityLabel(TipJar.enabled ? "\(tier.name), \(price)" : tier.name)
        .accessibilityHint(TipJar.enabled ? "Unlocks nothing; supports the app" : "Tips aren't open yet")
    }
}

/// A plate seen edge-on on a short bar: the bigger the tip, the bigger the plate.
struct PlateTile: View {
    let plate: Int
    let unit: String

    var body: some View {
        let (color, ink, height, width): (Color, Color, CGFloat, CGFloat) = switch plate {
        case 20, 45: (Palette.plateBlue, .white, 112, 40)
        case 10 where unit == "kg", 25: (Palette.plateGreen, Color(hex: 0x17191C), 88, 30)
        default: (Palette.plateWhite, Color(hex: 0x17191C), 62, 22)
        }
        ZStack {
            Capsule().fill(Palette.steel).frame(width: 64, height: 7)
            RoundedRectangle(cornerRadius: 5).fill(color).frame(width: width, height: height)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.edge, lineWidth: 1.5) }
            Text("\(plate)").font(.system(size: 13, weight: .heavy).width(.expanded)).foregroundStyle(ink)
                .rotationEffect(.degrees(-90))
        }
        .accessibilityHidden(true)
    }
}

/// After a tip: the plate they tipped goes on the bar.
struct ThanksView: View {
    @Environment(AppModel.self) private var model
    let tier: TipJar.Tier
    var done: () -> Void

    var body: some View {
        let kg = model.units.load == .kg
        VStack(spacing: 14) {
            Spacer()
            HStack(spacing: 0) {
                Capsule().fill(Palette.steel).frame(width: 70, height: 8)
                PlateTile(plate: kg ? tier.kg : tier.lb, unit: kg ? "kg" : "lb").frame(width: 64)
                Capsule().fill(Palette.steel).frame(width: 90, height: 8)
                PlateTile(plate: kg ? tier.kg : tier.lb, unit: kg ? "kg" : "lb").frame(width: 64)
                Capsule().fill(Palette.steel).frame(width: 70, height: 8)
            }
            .frame(height: 120)
            .accessibilityHidden(true)
            Text("Thank you").font(.stamped(34, weight: .black)).foregroundStyle(Palette.text).padding(.top, 20)
            Text("Your plate is on the bar. Thanks for helping.").font(.body).foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button("Done", action: done).buttonStyle(PrimaryButtonStyle())
        }
        .padding(24)
        .sensoryFeedback(.success, trigger: true)
    }
}

/// The You tab's row (and its footer).
struct SupportRow<Leading: View>: View {
    @State private var open = false
    @State private var store = SupportStore.shared
    /// Rows above Support in the same group (App color, on You).
    @ViewBuilder var leading: Leading

    var body: some View {
        Section {
            leading
            Button { store.tappedSupport = true; open = true } label: {
                LabeledContent { Text(store.tippedAt == nil ? "" : "Thank you") } label: {
                    Label("Support OpenWeights", systemImage: "circle.circle")
                }
            }
            .foregroundStyle(Palette.text)
        } header: { Text("OpenWeights") } footer: {
            Text(store.tippedAt == nil ? "Free, with no ads and no subscription." : "Thanks for supporting OpenWeights.")
        }
        .sheet(isPresented: $open) { SupportSheet() }
    }
}

/// The rare reminder under the celebration after Save (only once tips work).
extension SupportRow where Leading == EmptyView {
    init() { self.leading = EmptyView() }
}

struct SupportReminderCard: View {
    @State private var open = false
    @State private var hidden = false
    @State private var store = SupportStore.shared

    var body: some View {
        if !hidden {
            VStack(alignment: .leading, spacing: 6) {
                Text("Free, no ads, no subscription").font(.headline).foregroundStyle(Palette.text)
                Text("Built by one person. If it's helping you train, you can leave a tip.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                HStack(spacing: 10) {
                    Button("Leave a tip") { store.tappedSupport = true; open = true }
                        .buttonStyle(SecondaryButtonStyle(height: 48))
                    Button("Not now") { withAnimation { hidden = true } }
                        .font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                        .frame(minWidth: 88, minHeight: 48)
                }
                .padding(.top, 8)
            }
            .padding(18)
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1.5) }
            .sheet(isPresented: $open) { SupportSheet() }
            .onAppear { store.remindedAt = .now }
        }
    }
}
