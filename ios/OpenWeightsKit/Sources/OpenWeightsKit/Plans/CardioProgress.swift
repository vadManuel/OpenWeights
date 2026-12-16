import Foundation

/// How a cardio block felt, asked after blocks that progress on their own (one tap).
/// Stored as the block's RPE.
public enum CardioFeel: Int, Codable, Sendable, CaseIterable {
    case easy, right, hard

    public var rpe: Double {
        switch self { case .easy: 3; case .right: 5; case .hard: 8 }
    }

    public init?(rpe: Double?) {
        guard let rpe else { return nil }
        self = rpe >= 7 ? .hard : rpe >= 4.5 ? .right : .easy
    }
}

/// Where an automatically progressing cardio block stands in a program: a factor on its
/// planned time (or distance, or rounds), and how many hard sessions in a row came last.
public struct CardioProgress: Codable, Sendable, Equatable {
    public var factor: Double
    public var hard: Int?

    public init(factor: Double = 1, hard: Int? = nil) { self.factor = factor; self.hard = hard }

    /// After one session (owner, Dec 16): finished and easy or about right, about 10% more next
    /// time; hard, the same, and after a second hard one in a row a little less; stopped early,
    /// the same. Never more than 10% at a step; the plan's limit caps the total.
    public func next(completed: Bool, feel: CardioFeel?) -> CardioProgress {
        if feel == .hard {
            let streak = (hard ?? 0) + 1
            return streak >= 2 ? CardioProgress(factor: max(0.5, factor * 0.95), hard: nil) : CardioProgress(factor: factor, hard: streak)
        }
        guard completed else { return CardioProgress(factor: factor, hard: nil) }
        return CardioProgress(factor: min(3, factor * 1.1), hard: nil)
    }

    /// Program key of a cardio block: its template and position ("R1:2").
    public static func key(template: String, block: Int) -> String { "\(template):\(block)" }
}

extension Block {
    /// Grows (or shrinks) a cardio block by `factor`: steady and work pieces get longer, an
    /// interval set gets more rounds; warm-up and cool-down pieces stay as planned. The plan's
    /// `max_minutes` and `max_distance` cap the result.
    public func scalingCardio(by factor: Double) -> Block {
        guard type == "cardio", let segments, abs(factor - 1) > 1e-9 else { return self }
        let fixed: Set<String> = ["warmup", "cooldown"]
        func scaled(_ f: Double) -> [Segment] {
            segments.map { s in
                var s = s
                if s.kind == "repeat" {
                    s.times = max(1, Int((Double(s.times ?? 1) * f).rounded()))
                } else if !fixed.contains(s.kind) {
                    s.duration_s = s.duration_s.map { max(30, Int((Double($0) * f / 30).rounded()) * 30) }
                    s.distance = s.distance.map { ($0 * f * 10).rounded() / 10 }
                }
                return s
            }
        }
        var b = self
        var f = factor
        var out = scaled(f)
        // Over the plan's limit: step the factor down until it fits (never below the plan).
        while f > 1, exceedsLimit(out) {
            f = max(1, f - 0.02)
            out = scaled(f)
        }
        b.segments = out
        return b
    }

    func exceedsLimit(_ segments: [Segment]) -> Bool {
        if let max = max_minutes, let s = CardioPlanText.seconds(segments), Double(s) > max * 60 + 1 { return true }
        if let max = max_distance, let d = Self.distance(segments), d > max + 1e-6 { return true }
        return false
    }

    static func distance(_ segments: [Segment]) -> Double? {
        var total = 0.0
        var any = false
        for s in segments {
            if s.kind == "repeat" {
                if let inner = distance(s.segments ?? []) { total += inner * Double(s.times ?? 1); any = true }
            } else if let d = s.distance {
                total += d; any = true
            }
        }
        return any ? total : nil
    }
}
