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
        let dmg = dir.path("Downlink-1.2.1.dmg")
        try Data(count: 1_000_000).write(to: dmg)
        let pair = UpdateSigning.keygen()
        let envelope = try UpdateSigning.sign(dmg: dmg, version: "1.2.1", build: "7", minOS: "15.0", notes: "- One\n- Two",
                                              privateKeyHex: pair.privateHex, trustedKeys: [pair.publicBase64])
        let manifest = try SignedUpdate.verify(envelope, trustedKeys: [pair.publicBase64])
        #expect(manifest == UpdateManifest(version: "1.2.1", build: "7", minOS: "15.0",
                                           dmg: .init(name: "Downlink-1.2.1.dmg", size: 1_000_000,
                                                      sha256: "d29751f2649b32ff572b5e0a9f541ea660a50f94ff0beedfb0b692b924cc8025"),
                                           notes: "- One\n- Two"))
    }

    @Test func aKeyTheAppWouldNotTrustIsRefused() throws {
        let dmg = dir.path("Downlink-1.2.1.dmg")
        try Data(count: 1_000_000).write(to: dmg)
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

    @Test func aManifestTheAppWouldCallInvalidIsRefused() throws {
        let pair = UpdateSigning.keygen()
        let small = try dir.file("Downlink-1.2.1.dmg", "too small to be a release")
        #expect(throws: UpdateSigningError.invalid) {
            try UpdateSigning.sign(dmg: small, version: "1.2.1", build: "1", minOS: "15.0", notes: nil,
                                   privateKeyHex: pair.privateHex, trustedKeys: [pair.publicBase64])
        }
        let short = dir.path("Downlink-1.2.dmg")
        try Data(count: 1_000_000).write(to: short)
        #expect(throws: UpdateSigningError.invalid) {
            try UpdateSigning.sign(dmg: short, version: "1.2", build: "1", minOS: "15.0", notes: nil,
                                   privateKeyHex: pair.privateHex, trustedKeys: [pair.publicBase64])
        }
        let ok = dir.path("Downlink-1.2.2.dmg")
        try Data(count: 1_000_000).write(to: ok)
        #expect(throws: UpdateSigningError.invalid) {
            try UpdateSigning.sign(dmg: ok, version: "1.2.2", build: "1", minOS: "fifteen", notes: nil,
                                   privateKeyHex: pair.privateHex, trustedKeys: [pair.publicBase64])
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
