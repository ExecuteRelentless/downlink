import BundleKit
import Foundation
import DownlinkKit

// bundletool notices <out-file> <root>...    THIRD_PARTY_NOTICES.txt for every package under the roots
// bundletool prune <engine-dir>              drop what the bundled engine never loads
// bundletool manifest <engine-dir> <node-version> <npm-dir> <arch>[,<arch>] [<feature>[,<feature>]]
// bundletool update-keygen                   print a new update signing key: private hex, then public base64
// bundletool update-sign --dmg <path> --version <v> --build <b> --min-os <v> [--notes <file>] --out <update.json>
//                                            private key hex on stdin; checked against UpdateTrust.publicKeys
//                                            (plus DOWNLINK_UPDATE_EXTRA_TRUST, for a rehearsal with a temp key)
let args = Array(CommandLine.arguments.dropFirst())

/// `--name value` pairs after the subcommand.
func options(_ list: ArraySlice<String>) -> [String: String] {
    var result: [String: String] = [:]
    var rest = list[...]
    while let name = rest.popFirst() {
        guard name.hasPrefix("--"), let value = rest.popFirst() else { fail("bad option \(name)") }
        result[String(name.dropFirst(2))] = value
    }
    return result
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("bundletool: \(message)\n".utf8))
    exit(1)
}

do {
    switch (args.first, args.count) {
    case ("notices", 3...):
        let result = try Notices.make(roots: args.dropFirst(2).map { URL(fileURLWithPath: $0) })
        try result.text.write(toFile: args[1], atomically: true, encoding: .utf8)
        result.warnings.forEach { print("warning: \($0)") }
        print("notices: \(result.packages.count) packages")
    case ("prune", 2):
        let report = try Prune.run(URL(fileURLWithPath: args[1]))
        print("prune: removed \(report.removed) items, \(report.bytes / 1_000_000) MB")
    case ("manifest", 5...6):
        let features = args.count == 6 ? args[5].split(separator: ",").map(String.init) : nil
        let manifest = try Manifest.write(engine: URL(fileURLWithPath: args[1]), node: args[2],
                                          npm: URL(fileURLWithPath: args[3]), archs: args[4].split(separator: ",").map(String.init),
                                          features: features)
        print("manifest: torlnk \(manifest.torlnk), node \(manifest.node), npm \(manifest.npm), \(manifest.archs.joined(separator: "+")), features \((manifest.features ?? []).joined(separator: "+"))")
    case ("update-keygen", 1):
        let pair = UpdateSigning.keygen()
        print(pair.privateHex)
        print(pair.publicBase64)
    case ("update-sign", _):
        let opts = options(args.dropFirst())
        guard let dmg = opts["dmg"], let version = opts["version"], let build = opts["build"],
              let minOS = opts["min-os"], let out = opts["out"] else {
            fail("usage: bundletool update-sign --dmg <path> --version <v> --build <b> --min-os <v> [--notes <file>] --out <file>")
        }
        let notes = try opts["notes"].map { try String(contentsOfFile: $0, encoding: .utf8) }
        let key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        var trusted = UpdateTrust.publicKeys
        let extra = ProcessInfo.processInfo.environment["DOWNLINK_UPDATE_EXTRA_TRUST"].flatMap { $0.isEmpty ? nil : $0 }
        if let extra { trusted.append(extra) }
        let envelope = try UpdateSigning.sign(dmg: URL(fileURLWithPath: dmg), version: version, build: build, minOS: minOS,
                                              notes: notes, privateKeyHex: key, trustedKeys: trusted)
        if let extra, (try? SignedUpdate.verify(envelope, trustedKeys: UpdateTrust.publicKeys)) == nil {
            FileHandle.standardError.write(Data("bundletool: WARNING: only DOWNLINK_UPDATE_EXTRA_TRUST (\(extra)) trusts this update; shipped apps will refuse it. Rehearsal only.\n".utf8))
        }
        try envelope.write(to: URL(fileURLWithPath: out), options: .atomic)
        print("update-sign: \(out) for Downlink \(version)")
    default:
        fail("usage: bundletool notices <out> <root>... | prune <dir> | manifest <engine> <node> <npm-dir> <archs> [features] | update-keygen | update-sign ...")
    }
} catch {
    fail("\(error)")
}
