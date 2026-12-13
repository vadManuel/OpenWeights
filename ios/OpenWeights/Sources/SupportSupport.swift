import Foundation
import Observation
import StoreKit

/// Support OpenWeights: the app is free and nothing is ever locked. People can leave a tip
/// through Apple (consumable in-app purchases, in every country). A tip is a plate.
///
/// Off until the Paid Apps agreement, the Small Business Program and the three products exist
/// in App Store Connect: the row and sheet show, but the tip buttons don't work yet and the
/// reminder after a workout never appears.
enum TipJar {
    static let enabled = false

    struct Tier: Identifiable, Equatable {
        let id: String
        /// "Small tip".
        let name: String
        /// The plate drawn on the tile, in each unit system.
        let lb: Int, kg: Int
    }

    static let tiers: [Tier] = [
        // $2.99, $4.99, $9.99 in App Store Connect; prices on screen only ever come from StoreKit.
        .init(id: "app.openweights.ios.tip.small", name: "Small tip", lb: 10, kg: 5),
        .init(id: "app.openweights.ios.tip.medium", name: "Medium tip", lb: 25, kg: 10),
        .init(id: "app.openweights.ios.tip.large", name: "Large tip", lb: 45, kg: 20),
    ]

    enum Outcome { case thanked, cancelled, pending, failed(String) }
}

/// Prices from the App Store, the purchase, and what's been given (on this phone).
@MainActor @Observable
final class SupportStore {
    static let shared = SupportStore()

    private(set) var products: [String: Product] = [:]
    private(set) var buying: String?
    private var updates: Task<Void, Never>?

    private let defaults = UserDefaults.standard
    private enum Key {
        static let tippedAt = "support.tippedAt"
        static let tapped = "support.tapped"
        static let remindedAt = "support.remindedAt"
    }

    /// The last tip on this phone, if any.
    var tippedAt: Date? {
        get { defaults.object(forKey: Key.tippedAt) as? Date }
        set { defaults.set(newValue, forKey: Key.tippedAt) }
    }

    /// Tapped Support from the reminder or the row: the reminder doesn't come back (the app can't
    /// know about support given any other way).
    var tappedSupport: Bool {
        get { defaults.bool(forKey: Key.tapped) }
        set { defaults.set(newValue, forKey: Key.tapped) }
    }

    var remindedAt: Date? {
        get { defaults.object(forKey: Key.remindedAt) as? Date }
        set { defaults.set(newValue, forKey: Key.remindedAt) }
    }

    /// Finishes transactions that complete outside the sheet (Ask to Buy, an interrupted purchase).
    func start() {
        guard TipJar.enabled, updates == nil else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard case let .verified(t) = result else { continue }
                await t.finish()
                await MainActor.run { self?.tippedAt = .now }
            }
        }
    }

    func loadProducts() async {
        guard TipJar.enabled, products.isEmpty else { return }
        let list = (try? await Product.products(for: TipJar.tiers.map(\.id))) ?? []
        products = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    /// The App Store's price in the user's currency; a dash until it has loaded.
    func price(_ tier: TipJar.Tier) -> String { products[tier.id]?.displayPrice ?? "–" }

    func canBuy(_ tier: TipJar.Tier) -> Bool { TipJar.enabled && products[tier.id] != nil && buying == nil }

    func buy(_ tier: TipJar.Tier) async -> TipJar.Outcome {
        guard TipJar.enabled, let product = products[tier.id] else { return .failed("Tips aren't open yet.") }
        tappedSupport = true
        buying = tier.id
        defer { buying = nil }
        do {
            switch try await product.purchase() {
            case let .success(.verified(t)):
                await t.finish()
                tippedAt = .now
                return .thanked
            case .success(.unverified):
                return .failed("The App Store couldn't confirm the tip. You haven't been charged twice; try again later.")
            case .pending:
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .cancelled
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// The WinRAR-style reminder under the celebration after Save: only once tips work, after
    /// 10 or more workouts, at most every 45 days, and never after a tip or a tap on Support.
    func shouldRemind(workoutCount: Int, now: Date = .now) -> Bool {
        Self.shouldRemind(enabled: TipJar.enabled, workoutCount: workoutCount, tipped: tippedAt != nil,
                          tapped: tappedSupport, remindedAt: remindedAt, now: now)
    }

    nonisolated static func shouldRemind(enabled: Bool, workoutCount: Int, tipped: Bool, tapped: Bool, remindedAt: Date?, now: Date) -> Bool {
        guard enabled, workoutCount >= 10, !tipped, !tapped else { return false }
        guard let last = remindedAt else { return true }
        return now.timeIntervalSince(last) >= 45 * 86_400
    }
}
