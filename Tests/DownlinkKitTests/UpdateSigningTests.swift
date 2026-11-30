import BundleKit
import CryptoKit
import Foundation
import Testing
import DownlinkKit

/// `bundletool update-keygen` / `update-sign`, through BundleKit, round-tripped through the
/// app's own verifier.
@Suite struct UpdateSigningTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    @Test func keygenGivesAMatchingHexPrivateAndBase64PublicKey() throws {
        let pair = UpdateSigning.keygen()
        #expect(pair.privateHex.count == 64)
        #expect(pair.privateHex.allSatisfy { $0.isHexDigit })
        let key = try UpdateSigning.privateKey(hex: pair.privateHex)
        #expect(key.publicKey.rawRepresentation.base64EncodedString() == pair.publicBase64)
        #expect(UpdateSigning.keygen().privateHex != pair.privateHex)
    }

    @Test func aSignedDMGRoundTripsThroughTheAppsVerifier() throws {
        let dmg = try dir.file("Downlink-1.2.1.dmg", "pretend disk image\n")
        let pair = UpdateSigning.keygen()
        let envelope = try UpdateSigning.sign(dmg: dmg, version: "1.2.1", build: "7", minOS: "15.0", notes: "- One\n- Two",
                                              privateKeyHex: pair.privateHex, trustedKeys: [pair.publicBase64])
        let manifest = try SignedUpdate.verify(envelope, trustedKeys: [pair.publicBase64])
        #expect(manifest == UpdateManifest(version: "1.2.1", build: "7", minOS: "15.0",
                                           dmg: .init(name: "Downlink-1.2.1.dmg", size: 19,
                                                      sha256: "0cb3d1fb71efc0aedb36177f531fb597694c56f18942e1d8a1a14d4aa5bbb573"),
                                           notes: "- One\n- Two"))
    }

    @Test func aKeyTheAppWouldNotTrustIsRefused() throws {
        let dmg = try dir.file("Downlink-1.2.1.dmg", "x")
        let pair = UpdateSigning.keygen()
        #expect(throws: UpdateSigningError.untrusted) {
            try UpdateSigning.sign(dmg: dmg, version: "1.2.1", build: "1", minOS: "15.0", notes: nil,
                                   privateKeyHex: pair.privateHex, trustedKeys: [UpdateSigning.keygen().publicBase64])
        }
        #expect(throws: UpdateSigningError.badKey) {
            try UpdateSigning.sign(dmg: dmg, version: "1.2.1", build: "1", minOS: "15.0", notes: nil,
                                   privateKeyHex: "zz", trustedKeys: [pair.publicBase64])
        }
    }

    @Test func aDMGNamedForAnotherVersionIsRefused() throws {
        let dmg = try dir.file("Downlink-1.2.0.dmg", "x")
        let pair = UpdateSigning.keygen()
        #expect(throws: UpdateSigningError.dmgName(expected: "Downlink-1.2.1.dmg", found: "Downlink-1.2.0.dmg")) {
            try UpdateSigning.sign(dmg: dmg, version: "1.2.1", build: "1", minOS: "15.0", notes: nil,
                                   privateKeyHex: pair.privateHex, trustedKeys: [pair.publicBase64])
        }
    }
}
