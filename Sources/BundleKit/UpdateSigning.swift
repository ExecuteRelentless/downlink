import CryptoKit
import Foundation
import DownlinkKit

public enum UpdateSigningError: Error, Equatable, CustomStringConvertible {
    case badKey
    case dmgName(expected: String, found: String)
    /// The envelope does not verify under any key the app trusts.
    case untrusted

    public var description: String {
        switch self {
        case .badKey: "the private key must be 64 hex characters (32 bytes)"
        case .dmgName(let expected, let found): "the disk image must be named \(expected), not \(found)"
        case .untrusted: "the app would not trust this update: the key is not in UpdateTrust.publicKeys"
        }
    }
}

/// The release side of `SignedUpdate`: makes the key and signs `update.json`.
public enum UpdateSigning {
    public static func keygen() -> (privateHex: String, publicBase64: String) {
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation.map { String(format: "%02x", $0) }.joined(),
                key.publicKey.rawRepresentation.base64EncodedString())
    }

    public static func privateKey(hex: String) throws -> Curve25519.Signing.PrivateKey {
        let hex = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { throw UpdateSigningError.badKey }
        var bytes = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: bytes) else { throw UpdateSigningError.badKey }
        return key
    }

    /// The envelope for `dmg`, checked with the app's own verifier against `trustedKeys` before
    /// it is returned.
    public static func sign(dmg: URL, version: String, build: String, minOS: String, notes: String?,
                            privateKeyHex: String, trustedKeys: [String]) throws -> Data {
        let key = try privateKey(hex: privateKeyHex)
        let expected = "Downlink-\(version).dmg"
        guard dmg.lastPathComponent == expected else {
            throw UpdateSigningError.dmgName(expected: expected, found: dmg.lastPathComponent)
        }
        let (size, sha256) = try digest(dmg)
        let manifest = UpdateManifest(version: version, build: build, minOS: minOS,
                                      dmg: .init(name: expected, size: size, sha256: sha256), notes: notes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(manifest)
        let envelope = try encoder.encode([
            "payload": payload.base64EncodedString(),
            "signature": try key.signature(for: payload).base64EncodedString(),
        ])
        do {
            _ = try SignedUpdate.verify(envelope, trustedKeys: trustedKeys)
        } catch {
            throw UpdateSigningError.untrusted
        }
        return envelope
    }

    static func digest(_ file: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
