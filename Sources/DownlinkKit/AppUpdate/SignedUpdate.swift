import CryptoKit
import Foundation

/// The signed payload of `update.json`: what the release is, before anything is downloaded.
public struct UpdateManifest: Codable, Equatable, Sendable {
    /// The release's disk image: its file name, exact size and lowercase hex SHA-256.
    public struct DMG: Codable, Equatable, Sendable {
        public var name: String
        public var size: Int64
        public var sha256: String

        public init(name: String, size: Int64, sha256: String) {
            self.name = name
            self.size = size
            self.sha256 = sha256
        }
    }

    public var schema: Int
    public var version: String
    public var build: String
    public var minOS: String
    public var dmg: DMG
    public var notes: String?

    public init(schema: Int = 1, version: String, build: String, minOS: String, dmg: DMG, notes: String?) {
        self.schema = schema
        self.version = version
        self.build = build
        self.minOS = minOS
        self.dmg = dmg
        self.notes = notes
    }
}

/// `update.json`: `{"payload": base64 manifest bytes, "signature": base64 Ed25519 over them}`.
/// Signing the exact bytes means no JSON canonicalisation.
public enum SignedUpdate {
    public static let maxEnvelopeBytes = 256 * 1024
    public static let schema = 1

    public enum Failure: Error, Equatable, Sendable {
        case oversize
        case malformed
        /// No trusted key signed these bytes.
        case untrusted
        case unsupportedSchema
    }

    struct Envelope: Codable {
        var payload: String
        var signature: String
    }

    /// The manifest, only when one of `trustedKeys` (base64 raw Ed25519 public keys) signed it.
    /// The payload is not decoded until the signature checks out.
    public static func verify(_ envelope: Data, trustedKeys: [String]) throws(Failure) -> UpdateManifest {
        guard envelope.count <= maxEnvelopeBytes else { throw .oversize }
        guard let outer = try? JSONDecoder().decode(Envelope.self, from: envelope),
              let payload = Data(base64Encoded: outer.payload),
              let signature = Data(base64Encoded: outer.signature) else { throw .malformed }
        let signed = trustedKeys.contains { key in
            guard let raw = Data(base64Encoded: key),
                  let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
            return publicKey.isValidSignature(signature, for: payload)
        }
        guard signed else { throw .untrusted }
        struct Schema: Decodable { var schema: Int }
        guard let schema = try? JSONDecoder().decode(Schema.self, from: payload) else { throw .malformed }
        guard schema.schema == Self.schema else { throw .unsupportedSchema }
        guard let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: payload) else { throw .malformed }
        return manifest
    }
}
