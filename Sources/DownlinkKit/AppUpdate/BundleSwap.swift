import Foundation

/// The helper that replaces the app after it quits. It is a string constant because the bundle
/// carries only the `Downlink` binary (no SwiftPM resources). It waits, never kills, and puts
/// the old copy back if the new one can't go in.
public enum BundleSwap {
    /// `$1` pid, `$2` engine pid file, `$3` target, `$4` stage dir, `$5` result file, `$6` version,
    /// `$7` open command. `DOWNLINK_SWAP_WAIT` / `DOWNLINK_SWAP_ENGINE_WAIT` shorten the waits in tests.
    public static let script = #"""
    #!/bin/sh
    # Downlink's bundle swap, written by the app just before it quits.
    pid="$1"; engine_pidfile="$2"; target="$3"; stage="$4"; result="$5"; version="$6"; opener="$7"
    app_wait="${DOWNLINK_SWAP_WAIT:-30}"; engine_wait="${DOWNLINK_SWAP_ENGINE_WAIT:-10}"
    new="$stage/$(basename "$target")"
    previous="$stage/previous.app"

    # The first line is the outcome; anything after it is the tool's own message.
    report() {
      printf '%s\n' "$@" > "$result.tmp" && mv -f "$result.tmp" "$result"
      echo "swap: $*"
    }
    reopen() { "$opener" "$target"; }

    # Polls every 0.1 s; false if the process is still there after $2 seconds.
    wait_gone() {
      n=0
      while kill -0 "$1" 2>/dev/null; do
        [ "$n" -ge $(($2 * 10)) ] && return 1
        sleep 0.1
        n=$((n + 1))
      done
      return 0
    }

    echo "swap: $(date) Downlink $version into $target"
    if ! wait_gone "$pid" "$app_wait"; then
      report "failed step=wait"
      rm -rf "$stage"
      exit 1
    fi
    engine=""
    [ -f "$engine_pidfile" ] && engine="$(tr -cd '0-9' < "$engine_pidfile")"
    # A copy of the engine left running would keep the old bundle in use and meet the new one's.
    if [ -n "$engine" ] && ! wait_gone "$engine" "$engine_wait"; then
      report "failed step=wait"
      rm -rf "$stage"
      exit 1
    fi

    if ! out="$(mv "$target" "$previous" 2>&1)"; then
      report "failed step=aside" "$out"
      rm -rf "$stage"
      reopen
      exit 1
    fi
    if ! out="$(mv "$new" "$target" 2>&1)" || [ ! -x "$target/Contents/MacOS/Downlink" ]; then
      [ -e "$target" ] && mv "$target" "$stage/rejected.app"
      if ! back="$(mv "$previous" "$target" 2>&1)"; then
        report "failed step=restore" "$back" "The previous copy is in $previous"
        exit 1
      fi
      report "failed step=in" "${out:-the new copy is not runnable}"
      rm -rf "$stage"
      reopen
      exit 1
    fi
    rm -rf "$stage" || echo "swap: could not remove $stage"
    report "installed version=$version"
    reopen
    """#

    public static let openCommand = URL(fileURLWithPath: "/usr/bin/open")

    public static func arguments(pid: pid_t, enginePidFile: URL, target: URL, stageDir: URL, resultFile: URL,
                                 version: String, opener: URL = openCommand) -> [String] {
        [String(pid), enginePidFile.path, target.path, stageDir.path, resultFile.path, version, opener.path]
    }
}

/// Starts a process that outlives the app: stdin from /dev/null, stdout and stderr appended to
/// `log`, not awaited. Foundation's `Process` closes every other descriptor in the child, so it
/// never holds the engine's lifeline pipe open (BundleSwapLauncherTests proves it).
public enum DetachedLauncher {
    public static func spawn(_ executable: URL, _ arguments: [String], log: URL) throws {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
    }
}

/// `app-updates/install-result`, written by `swap.sh` and read once at the next launch.
public enum InstallResult: Equatable, Sendable {
    case installed(version: String)
    case failed(step: String, message: String)

    /// Reads and deletes the file.
    public static func take(_ file: URL) -> InstallResult? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: file)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let first = lines.isEmpty ? "" : lines.removeFirst()
        if let match = first.wholeMatch(of: /installed version=(\S+)/) { return .installed(version: String(match.1)) }
        if let match = first.wholeMatch(of: /failed step=(\S+)/) {
            return .failed(step: String(match.1), message: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
