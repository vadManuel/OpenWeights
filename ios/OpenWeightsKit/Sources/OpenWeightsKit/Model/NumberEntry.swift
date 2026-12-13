import Foundation

/// What a number field shows and stores while the user types. The field keeps its own text
/// (so "1." stays "1." on the way to "1.23") and the value follows it.
public struct NumberEntry: Sendable {
    public var decimals: Bool
    public var separator: String

    public init(decimals: Bool = true, locale: Locale = .current) {
        self.decimals = decimals
        separator = locale.decimalSeparator ?? "."
    }

    /// Digits and at most one decimal separator ("." or "," typed both work), nothing else.
    public func sanitize(_ text: String) -> String {
        var out = ""
        var seenSeparator = false
        for ch in text {
            if ch.isASCII && ch.isNumber { out.append(ch) }
            else if decimals && (ch == "." || ch == ",") && !seenSeparator {
                seenSeparator = true
                // No "0" put in front while typing: rewriting the text moves the cursor.
                out += separator
            }
        }
        return out
    }

    /// The value the text stands for; nil when it's empty.
    public func parse(_ text: String) -> Double? {
        let plain = sanitize(text).replacingOccurrences(of: separator, with: ".")
        guard !plain.isEmpty, plain != "." else { return nil }
        let whole = plain.hasPrefix(".") ? "0" + plain : plain
        return Double(whole.hasSuffix(".") ? String(whole.dropLast()) : whole)
    }

    /// How a stored value reads when the field isn't being edited: no trailing zeros, up to 2 places.
    public func format(_ value: Double?) -> String {
        guard let value else { return "" }
        var text = TrainingMath.number(value, places: decimals ? 2 : 0)
        if text.contains(".") { while text.hasSuffix("0") { text.removeLast() } }
        if text.hasSuffix(".") { text.removeLast() }
        return separator == "." ? text : text.replacingOccurrences(of: ".", with: separator)
    }
}
