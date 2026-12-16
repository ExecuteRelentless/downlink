import Foundation
import Testing

/// scripts/upstream-watch.sh, run for real under bash in a temp HOME. git, gh, npm, swift,
/// sysctl and osascript are stubs (UPSTREAM_WATCH_BIN), and so are the clone's own scripts,
/// so each case sets what torlink released and which step fails, then reads the notifications.
@Suite struct UpstreamWatchTests {
    let home: TempDir
    var clone: URL { home.path("Library/Caches/Downlink/upstream-watch/repo") }
    var notices: [String] {
        ((try? String(contentsOf: home.path("notices"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }
    var calls: String { (try? String(contentsOf: home.path("calls"), encoding: .utf8)) ?? "" }

    init() throws {
        home = try TempDir()
        let calls = home.path("calls").path
        // Every stub logs its name and arguments; the scenario comes from WATCH_* variables.
        let stubs: [String: String] = [
            "git": """
                case "$*" in
                  *ls-remote*) printf 'abc123\\trefs/tags/v%s\\n' "$WATCH_VER" ;;
                  *" log "*) echo "deadbee test head" ;;
                  *rev-parse*) echo "${WATCH_HEAD:-deadbee}" ;;
                  *"apply --check"*) exit "${WATCH_APPLY:-0}" ;;
                esac
                """,
            "gh": "",
            "npm": """
                prefix=""; while [ $# -gt 0 ]; do [ "$1" = --prefix ] && prefix="$2"; shift; done
                mkdir -p "$prefix/node_modules/.bin"
                printf '#!/bin/sh\\necho "torlink v%s"\\n' "$WATCH_VER" >"$prefix/node_modules/.bin/torlnk"
                chmod +x "$prefix/node_modules/.bin/torlnk"
                """,
            // The unpatched npm run sets DOWNLINK_TEST_TORLNK; the candidate run doesn't.
            "swift": """
                [ -n "${DOWNLINK_TEST_TORLNK:-}" ] && exit 0
                n=$(cat "$HOME/swift-fails" 2>/dev/null || echo 0)
                if [ "$n" -lt "${WATCH_SWIFT_FAILS:-0}" ]; then echo $((n + 1)) >"$HOME/swift-fails"; exit 1; fi
                echo "✔ Test run with 1 tests in 1 suites passed"
                """,
            "sysctl": #"case "$*" in *loadavg*) echo "{ 0.10 0.10 0.10 }" ;; *) echo 8 ;; esac"#,
            "osascript": #"echo "$*" >>"$HOME/notices""#,
        ]
        for (name, body) in stubs {
            try executable("bin/\(name)", "echo \"\(name) $*\" >>\(calls)\n\(body)")
        }
        try FileManager.default.createDirectory(at: clone.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try home.file("Library/Caches/Downlink/upstream-watch/repo/engine/package.json", #"{ "dependencies": { "torlnk": "1.12.0" } }"#)
        try home.file("Library/Caches/Downlink/upstream-watch/repo/engine/versions.env", "TORLINK_REPO=https://example.invalid/torlink\n")
        try home.file("Library/Caches/Downlink/upstream-watch/repo/engine/patches/0001-file-picking.patch", "")
        for script in ["bump-engine.sh", "torlink-src.sh", "make-engine.sh"] {
            let variable = "WATCH_" + script.prefix { $0 != "." }.replacingOccurrences(of: "-", with: "_").uppercased()
            try executable("Library/Caches/Downlink/upstream-watch/repo/scripts/\(script)",
                           "echo \"\(script) $* cache=$DOWNLINK_BUILD_CACHE\" >>\(calls)\n[ -n \"${\(variable)_SAYS:-}\" ] && echo \"$\(variable)_SAYS\" >&2\nexit \"${\(variable):-0}\"")
        }
    }

    private func executable(_ relative: String, _ body: String) throws {
        let url = try home.file(relative, "#!/bin/bash\n" + body + "\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @discardableResult
    func run(_ scenario: [String: String]) throws -> Int32 {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/upstream-watch.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, "owner/repo"]
        process.environment = ["HOME": home.url.path, "UPSTREAM_WATCH_BIN": home.path("bin").path]
            .merging(scenario) { $1 }
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func staysQuietWhileThePinIsCurrent() throws {
        #expect(try run(["WATCH_VER": "1.12.0"]) == 0)
        #expect(notices.isEmpty)
        #expect(!calls.contains("bump-engine.sh"))
    }

    @Test func neverPreparesAnOlderTorlinkThanThePin() throws {
        #expect(try run(["WATCH_VER": "1.11.1"]) == 0)
        #expect(notices.isEmpty)
        #expect(!calls.contains("bump-engine.sh"))
    }

    @Test func saysOnceWhenANewTorlinkIsReadyForARelease() throws {
        #expect(try run(["WATCH_VER": "1.13.0"]) == 0)
        #expect(try run(["WATCH_VER": "1.13.0"]) == 0)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("torlink 1.13.0 is ready for a Downlink release. The patch applies and all tests pass.") == true)
        #expect(calls.contains("bump-engine.sh 1.13.0 cache=\(home.url.path)/Library/Caches/Downlink/upstream-watch/build"))
        #expect(calls.contains("torlink-src.sh test"))
        #expect(calls.contains("make-engine.sh"))
    }

    @Test func saysWhenThePatchNeedsARebase() throws {
        #expect(try run(["WATCH_VER": "1.13.0", "WATCH_APPLY": "1"]) == 1)
        #expect(try run(["WATCH_VER": "1.13.0", "WATCH_APPLY": "1"]) == 1)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("torlink 1.13.0 needs a manual rebase of the file picking patch.") == true)
    }

    @Test func saysWhenThePinBumpFindsThePatchNoLongerApplies() throws {
        let scenario = ["WATCH_VER": "1.13.0", "WATCH_BUMP_ENGINE": "1",
                        "WATCH_BUMP_ENGINE_SAYS": "bump-engine.sh: engine/patches no longer apply to torlink 1.13.0"]
        #expect(try run(scenario) == 1)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("torlink 1.13.0 needs a manual rebase of the file picking patch.") == true)
    }

    @Test func saysWhenTorlinksOwnTestsFailWithThePatch() throws {
        #expect(try run(["WATCH_VER": "1.13.0", "WATCH_TORLINK_SRC": "1"]) == 1)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("torlink 1.13.0 takes the patch but torlink's own tests fail.") == true)
    }

    @Test func saysWhenDownlinksTestsFailTwiceWithTheNewEngine() throws {
        #expect(try run(["WATCH_VER": "1.13.0", "WATCH_SWIFT_FAILS": "2"]) == 1)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("torlink 1.13.0 takes the patch but Downlink's tests fail.") == true)
    }

    @Test func aSecondTryPassesWhenTheFirstFailureWasLoad() throws {
        #expect(try run(["WATCH_VER": "1.13.0", "WATCH_SWIFT_FAILS": "1"]) == 0)
        #expect(notices.first?.contains("is ready for a Downlink release") == true)
    }

    @Test func checksNewerYtDlpWhenPinnedInVersionsEnv() throws {
        try home.file("Library/Caches/Downlink/upstream-watch/repo/engine/versions.env",
                      "TORLINK_REPO=https://example.invalid/torlink\nYTDLP_VERSION=2026.12.12\n")
        try executable("Library/Caches/Downlink/upstream-watch/repo/scripts/verify-sha256.sh", "exit 0")
        try executable("bin/curl", """
            out=""
            url=""
            while [ $# -gt 0 ]; do
              case "$1" in -o) out="$2"; shift ;; -*) ;; *) url="$1" ;; esac
              shift
            done
            case "$url" in
              *releases/latest*) printf '{"tag_name": "%s"}\\n' "${WATCH_YTDLP_VER:-2026.12.20}" ;;
              *SHA2-256SUMS*) printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  yt-dlp_macos\\n' >"$out" ;;
              *yt-dlp_macos*) printf '#!/bin/sh\\necho "%s"\\n' "${WATCH_YTDLP_VER:-2026.12.20}" >"$out" ;;
            esac
            """)
        try executable("bin/swift", """
            [ -n "${DOWNLINK_TEST_TORLNK:-}" ] && exit 0
            [ -n "${DOWNLINK_YTDLP:-}" ] && exit "${WATCH_YTDLP_TEST_EXIT:-0}"
            exit 0
            """)

        #expect(try run(["WATCH_VER": "1.12.0", "WATCH_YTDLP_VER": "2026.12.20"]) == 0)
        #expect(try run(["WATCH_VER": "1.12.0", "WATCH_YTDLP_VER": "2026.12.20"]) == 0)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("yt-dlp 2026.12.20 is compatible with Downlink") == true)

        #expect(try run(["WATCH_VER": "1.12.0", "WATCH_YTDLP_VER": "2026.12.25", "WATCH_YTDLP_TEST_EXIT": "1"]) == 1)
        #expect(notices.last?.contains("yt-dlp 2026.12.25 fails Downlink tests.") == true)
    }

    @Test func announcesNewTorlinkEvenWhenYtDlpCheckFails() throws {
        try home.file("Library/Caches/Downlink/upstream-watch/repo/engine/versions.env",
                      "TORLINK_REPO=https://example.invalid/torlink\nYTDLP_VERSION=2026.12.12\n")
        try executable("Library/Caches/Downlink/upstream-watch/repo/scripts/verify-sha256.sh", "exit 0")
        try executable("bin/curl", """
            out=""
            url=""
            while [ $# -gt 0 ]; do
              case "$1" in -o) out="$2"; shift ;; -*) ;; *) url="$1" ;; esac
              shift
            done
            case "$url" in
              *releases/latest*) printf '{"tag_name": "%s"}\\n' "${WATCH_YTDLP_VER:-2026.12.25}" ;;
              *SHA2-256SUMS*) printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  yt-dlp_macos\\n' >"$out" ;;
              *yt-dlp_macos*) printf '#!/bin/sh\\necho "%s"\\n' "${WATCH_YTDLP_VER:-2026.12.25}" >"$out" ;;
            esac
            """)
        try executable("bin/swift", """
            [ -n "${DOWNLINK_TEST_TORLNK:-}" ] && exit 0
            [ -n "${DOWNLINK_YTDLP:-}" ] && exit 1
            echo "✔ Test run with 1 tests in 1 suites passed"
            """)

        #expect(try run(["WATCH_VER": "1.13.0", "WATCH_YTDLP_VER": "2026.12.25"]) == 1)
        #expect(notices.contains { $0.contains("yt-dlp 2026.12.25 fails Downlink tests.") })
        #expect(notices.contains { $0.contains("torlink 1.13.0 is ready for a Downlink release. The patch applies and all tests pass.") })
        #expect(calls.contains("bump-engine.sh 1.13.0"))
    }
}
