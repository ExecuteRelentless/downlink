import CryptoKit
import Foundation
import Testing
import DownlinkKit

/// A keypair made for the test, and envelopes signed with it the way the release pipeline does:
/// Ed25519 over the exact payload bytes.
struct TestSigner {
    let key = Curve25519.Signing.PrivateKey()
    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func envelope(_ payload: Data) throws -> Data {
        let signature = try key.signature(for: payload)
        return envelope(payload: payload.base64EncodedString(), signature: signature.base64EncodedString())
    }

    func envelope(payload: String, signature: String) -> Data {
        Data(#"{"payload":"\#(payload)","signature":"\#(signature)"}"#.utf8)
    }

    static func manifest(version: String = "1.2.1", name: String? = nil, size: Int64 = 68_557_096,
                         sha256: String = String(repeating: "ab", count: 32), minOS: String = "15.0",
                         notes: String? = "- Faster", extra: String = "") -> Data {
        let notesField = notes.map { #","notes":"\#($0)""# } ?? ""
        return Data(#"""
        {"schema":1,"version":"\#(version)","build":"1","minOS":"\#(minOS)",\#
        "dmg":{"name":"\#(name ?? "Downlink-\(version).dmg")","size":\#(size),"sha256":"\#(sha256)"}\#(notesField)\#(extra)}
        """#.utf8)
    }
}

@Suite struct AppUpdateManifestTests {
    let signer = TestSigner()

    @Test func aValidSignatureYieldsTheManifest() throws {
        let manifest = try SignedUpdate.verify(try signer.envelope(TestSigner.manifest()), trustedKeys: [signer.publicKey])
        #expect(manifest.version == "1.2.1")
        #expect(manifest.build == "1")
        #expect(manifest.minOS == "15.0")
        #expect(manifest.dmg == UpdateManifest.DMG(name: "Downlink-1.2.1.dmg", size: 68_557_096, sha256: String(repeating: "ab", count: 32)))
        #expect(manifest.notes == "- Faster")
    }

    @Test func oneFlippedPayloadByteIsRefused() throws {
        var payload = TestSigner.manifest()
        let signature = try signer.key.signature(for: payload)
        payload[payload.count / 2] ^= 0x01
        let envelope = signer.envelope(payload: payload.base64EncodedString(), signature: signature.base64EncodedString())
        #expect(throws: SignedUpdate.Failure.untrusted) { try SignedUpdate.verify(envelope, trustedKeys: [signer.publicKey]) }
    }

    @Test func aSignatureFromAnotherKeyIsRefused() throws {
        let envelope = try TestSigner().envelope(TestSigner.manifest())
        #expect(throws: SignedUpdate.Failure.untrusted) { try SignedUpdate.verify(envelope, trustedKeys: [signer.publicKey]) }
        #expect(throws: SignedUpdate.Failure.untrusted) { try SignedUpdate.verify(envelope, trustedKeys: []) }
    }

    @Test func aSecondTrustedKeyIsAccepted() throws {
        let other = TestSigner()
        let envelope = try signer.envelope(TestSigner.manifest())
        #expect(try SignedUpdate.verify(envelope, trustedKeys: [other.publicKey, signer.publicKey]).version == "1.2.1")
        #expect(try SignedUpdate.verify(envelope, trustedKeys: ["not base64!", signer.publicKey]).version == "1.2.1",
                "a broken key in the list doesn't stop the others")
    }

    @Test func badBase64AndBrokenJSONAreMalformed() throws {
        let good = try signer.envelope(TestSigner.manifest())
        let object = try JSONSerialization.jsonObject(with: good) as! [String: String]
        #expect(throws: SignedUpdate.Failure.malformed) {
            try SignedUpdate.verify(signer.envelope(payload: "%%%", signature: object["signature"]!), trustedKeys: [signer.publicKey])
        }
        #expect(throws: SignedUpdate.Failure.malformed) {
            try SignedUpdate.verify(signer.envelope(payload: object["payload"]!, signature: "%%%"), trustedKeys: [signer.publicKey])
        }
        #expect(throws: SignedUpdate.Failure.malformed) { try SignedUpdate.verify(Data("{".utf8), trustedKeys: [signer.publicKey]) }
    }

    @Test func anOversizeEnvelopeIsRefusedBeforeAnythingElse() throws {
        let notes = String(repeating: "x", count: SignedUpdate.maxEnvelopeBytes)
        let envelope = try signer.envelope(TestSigner.manifest(notes: notes))
        #expect(throws: SignedUpdate.Failure.oversize) { try SignedUpdate.verify(envelope, trustedKeys: [signer.publicKey]) }
    }

    @Test func anUnknownSchemaIsRefusedAndASignedNonManifestIsMalformed() throws {
        let schema2 = Data(String(decoding: TestSigner.manifest(), as: UTF8.self).replacingOccurrences(of: #""schema":1"#, with: #""schema":2"#).utf8)
        #expect(throws: SignedUpdate.Failure.unsupportedSchema) {
            try SignedUpdate.verify(try signer.envelope(schema2), trustedKeys: [signer.publicKey])
        }
        #expect(throws: SignedUpdate.Failure.malformed) {
            try SignedUpdate.verify(try signer.envelope(Data(#"{"schema":1}"#.utf8)), trustedKeys: [signer.publicKey])
        }
    }

    @Test func unknownFieldsAreIgnored() throws {
        let payload = TestSigner.manifest(extra: #","channel":"beta","future":{"a":1}"#)
        #expect(try SignedUpdate.verify(try signer.envelope(payload), trustedKeys: [signer.publicKey]).version == "1.2.1")
    }
}
