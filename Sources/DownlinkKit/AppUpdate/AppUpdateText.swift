import Foundation

/// Every app-update sentence the person reads. App-update copy says "Downlink"; the engine
/// keeps "torlink".
public enum AppUpdateText {
    public static let noBundle = "Updates work only in the Downlink app itself, not in a development build."
    public static let wrongBundleID = "Updates are off in this build of Downlink."
    public static let noKeys = "Updates are off because this build has no update signing key."
    public static let incomplete = "The download was incomplete or changed, so nothing was installed. Try again."
    public static let unverified = "This update couldn't be verified, so Downlink didn't install it."
    public static let couldNotCheck = "Check your internet connection and try again."
    public static let couldNotDownload = "Downlink couldn't download the update. Check your internet connection and try again."
    public static let couldNotPrepare = "Downlink couldn't prepare the update, so nothing changed. Try again."
    public static let swapFailed = "Downlink couldn't replace itself, so nothing changed. Try again, or open the disk image and drag Downlink to Applications."
    public static let privacyNote = "After updating, macOS may ask again for access to your Downloads folder and local network."
    public static let appManagement = "macOS stopped Downlink from replacing itself. Turn on Downlink in System Settings > Privacy & Security > App Management, then try again, or open the disk image and drag Downlink to Applications."

    public static func needsMacOS(_ manifest: UpdateManifest) -> String {
        "Downlink \(manifest.version) needs macOS \(manifest.minOS.hasSuffix(".0") ? String(manifest.minOS.dropLast(2)) : manifest.minOS) or later."
    }

    /// Both copies are out of place: the old one is in the hidden stage folder.
    public static func restoreFailed(_ path: String) -> String {
        "Downlink couldn't finish updating or put the old copy back. The old copy is at \(path). Drag it to Applications, or open the disk image and drag Downlink to Applications."
    }

    public static func stageFailure(_ failure: AppUpdateStager.Failure) -> String {
        switch failure {
        case .notTheApp, .wrongVersion, .brokenSignature: unverified
        case .attach, .copy: couldNotPrepare
        }
    }

    public static func refusal(_ refusal: InstallPlan.Refusal) -> String {
        switch refusal {
        case .developmentBuild(let reason): reason
        case .translocated: InstallLocation.translocated.advice! + " Then update."
        case .diskImage: InstallLocation.diskImage.advice! + " Then update."
        case .notWritable:
            "Downlink can't replace itself in the folder it's in. Download the newest Downlink and drag it to Applications, or ask an administrator to update it."
        case .lowSpace:
            "There isn't enough free space to update Downlink (it needs about 700 MB)."
        }
    }
}

extension AppUpdateText {
    /// "Downloading Downlink 1.2.1… 23 of 68 MB" (decimal megabytes, as Finder counts).
    public static func downloading(_ manifest: UpdateManifest, received: Int64) -> String {
        "Downloading Downlink \(manifest.version)… \(received / 1_000_000) of \(max(manifest.dmg.size / 1_000_000, 1)) MB"
    }
}

/// The release notes as the What's New sheet shows them: "- " lines become bullets, heading
/// marks go, inline markdown (bold, links, code) renders. Notes are fixed when the release is
/// built and came in signed.
public enum ReleaseNotes {
    public static func display(_ notes: String) -> AttributedString {
        var result = AttributedString()
        let lines = notes.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in lines.enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            var prefix = ""
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                prefix = "•  "
                line.removeFirst(2)
            } else if let match = line.wholeMatch(of: /#{1,6}\s+(.*)/) {
                line = String(match.1)
            }
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            result += AttributedString(prefix)
            result += (try? AttributedString(markdown: line, options: options)) ?? AttributedString(line)
            if index < lines.count - 1 { result += AttributedString("\n") }
        }
        return result
    }
}
