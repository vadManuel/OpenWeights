import Foundation

/// Sortable ids: 48-bit millisecond time + 80 random bits, Crockford base32 (same as the server).
public enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    public static func make(_ date: Date = .now) -> String {
        var t = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        var time = [Character](repeating: "0", count: 10)
        for i in stride(from: 9, through: 0, by: -1) { time[i] = alphabet[Int(t % 32)]; t /= 32 }
        var rng = SystemRandomNumberGenerator()
        let random = (0..<16).map { _ in alphabet[Int(rng.next(upperBound: UInt8(32)))] }
        return String(time + random)
    }
}
