import Foundation

/// Arbitrary JSON, for payloads the phone stores or forwards without modeling every field.
public enum JSONValue: Codable, Sendable, Equatable, Hashable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}

import GRDB

/// Stored as JSON text. Without this, GRDB would hand the decoder the raw column string,
/// which `JSONValue` would happily (and wrongly) decode as `.string`.
extension JSONValue: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue {
        String(decoding: (try? JSONEncoder.stable.encode(self)) ?? Data("null".utf8), as: UTF8.self).databaseValue
    }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> JSONValue? {
        guard let s = String.fromDatabaseValue(dbValue) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8))
    }
}
