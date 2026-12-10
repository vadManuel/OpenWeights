import CryptoKit
import Foundation

/// The account credential the phone creates on first launch, and the encryption
/// for everything it sends the server. Must match `server/src/crypto.ts` exactly:
///
/// - Token: 48 random bytes, base64url (64 chars). Bytes 0..<16 are the account id;
///   bytes 16..<48 are the secret.
/// - Key: HKDF-SHA256(ikm: secret, salt: account id, info: "clout/v1/data"), 32 bytes.
/// - Envelope: AES-256-GCM, 12-byte random nonce, ciphertext with the 16-byte tag
///   appended, AAD "<accountIdHex>:<kind>:<recordId>".
public struct AccountToken: Sendable, Equatable {
    public static let byteCount = 48
    static let accountIdCount = 16
    /// "clout" is the project's original name. Part of the encryption contract: never change it.
    static let info = Data("clout/v1/data".utf8)

    /// The base64url string: goes in the connector URL and the Authorization header.
    public let string: String
    public let accountIdHex: String
    let key: SymmetricKey

    public init?(_ string: String) {
        guard let bytes = Base64URL.decode(string), bytes.count == Self.byteCount else { return nil }
        let accountId = bytes.prefix(Self.accountIdCount)
        let secret = bytes.suffix(from: Self.accountIdCount)
        self.string = string
        self.accountIdHex = accountId.map { String(format: "%02x", $0) }.joined()
        self.key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: accountId,
            info: Self.info,
            outputByteCount: 32
        )
    }

    public static func generate() -> AccountToken {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        var rng = SystemRandomNumberGenerator()
        for i in bytes.indices { bytes[i] = rng.next() }
        return AccountToken(Base64URL.encode(Data(bytes)))!
    }

    public static func == (a: AccountToken, b: AccountToken) -> Bool { a.string == b.string }

    /// The URL the user adds as a custom connector in their assistant.
    public func connectorURL(server: URL) -> URL {
        server.appending(path: "mcp").appending(path: string)
    }

    private func aad(_ kind: String, _ recordId: String) -> Data {
        Data("\(accountIdHex):\(kind):\(recordId)".utf8)
    }

    public func seal<T: Encodable>(_ value: T, kind: String, recordId: String) throws -> Envelope {
        let plaintext = try JSONEncoder.stable.encode(value)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad(kind, recordId))
        return Envelope(
            v: 1,
            nonce: Base64URL.encode(Data(box.nonce)),
            ciphertext: Base64URL.encode(box.ciphertext + box.tag)
        )
    }

    public func open(_ envelope: Envelope, kind: String, recordId: String) throws -> Data {
        guard envelope.v == 1,
              let nonceData = Base64URL.decode(envelope.nonce),
              let combined = Base64URL.decode(envelope.ciphertext),
              combined.count >= 16
        else { throw OpenWeightsError.malformedEnvelope }
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: nonceData),
            ciphertext: combined.dropLast(16),
            tag: combined.suffix(16)
        )
        return try AES.GCM.open(box, using: key, authenticating: aad(kind, recordId))
    }

    public func open<T: Decodable>(_ type: T.Type, _ envelope: Envelope, kind: String, recordId: String) throws -> T {
        try JSONDecoder.stable.decode(T.self, from: open(envelope, kind: kind, recordId: recordId))
    }
}

public struct Envelope: Codable, Sendable, Equatable {
    public var v: Int
    public var nonce: String
    public var ciphertext: String
}

public enum OpenWeightsError: Error, Equatable {
    case malformedEnvelope
    case server(status: Int, body: String)
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        guard string.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }), string.allSatisfy(\.isASCII)
        else { return nil }
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if s.count % 4 != 0 { s += String(repeating: "=", count: 4 - s.count % 4) }
        return Data(base64Encoded: s)
    }
}

extension JSONEncoder {
    /// Stable, compact JSON for everything the phone sends.
    static var stable: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }
}

extension JSONDecoder {
    static var stable: JSONDecoder { JSONDecoder() }
}

extension AccountToken {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
