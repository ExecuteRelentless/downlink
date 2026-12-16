import Foundation

public enum MusicRunnerError: Error, Equatable, LocalizedError, Sendable {
    case toolsMissing(String)
    case ytDlpFailed(String)
    case downloadedFileMissing
    case ffmpegFailed(String)

    public var errorDescription: String? {
        switch self {
        case .toolsMissing(let detail): detail
        case .ytDlpFailed(let tail): tail.isEmpty ? "yt-dlp failed" : tail
        case .downloadedFileMissing: "yt-dlp finished without writing an audio file"
        case .ffmpegFailed(let tail): tail.isEmpty ? "ffmpeg failed while tagging audio" : tail
        }
    }
}

/// Runs `yt-dlp` and `ffmpeg` subprocesses for searching, downloading, and tagging a track.
public enum MusicRunner {
    public static func searchArguments(track: SpotifyTrack, tools: MusicTools, limit: Int = 8) -> [String] {
        var args = ["--ignore-config", "--dump-json", "--flat-playlist", "--no-playlist", "--no-warnings"]
        if let node = tools.node, FileManager.default.isExecutableFile(atPath: node.path) {
            args += ["--no-js-runtimes", "--js-runtimes", "node:\(node.path)"]
        }
        args.append("ytsearch\(limit):\(track.searchQuery)")
        return args
    }

    public static func downloadArguments(url: URL, stagingDir: URL, tools: MusicTools) -> [String] {
        let template = stagingDir.appendingPathComponent("audio.%(ext)s").path
        var args = [
            "--ignore-config",
            "--no-playlist",
            "--newline",
            "--no-warnings",
            "--ffmpeg-location", tools.ffmpeg.deletingLastPathComponent().path,
            "-f", "bestaudio[ext=m4a]/bestaudio",
            "-o", template,
        ]
        if let node = tools.node, FileManager.default.isExecutableFile(atPath: node.path) {
            args += ["--no-js-runtimes", "--js-runtimes", "node:\(node.path)"]
        }
        args.append(url.absoluteString)
        return args
    }

    public static func searchYouTube(
        track: SpotifyTrack,
        tools: MusicTools,
        limit: Int = 8
    ) async throws -> [YouTubeCandidate] {
        let args = searchArguments(track: track, tools: tools, limit: limit)

        let result = try await ProcessRunner.run(
            tools.ytDlp,
            args,
            environment: childEnvironment(tools: tools),
            timeout: .seconds(45)
        )
        if result.timedOut {
            throw MusicRunnerError.ytDlpFailed("YouTube search timed out")
        }
        if result.exitCode != 0 && result.stdout.isEmpty {
            throw MusicRunnerError.ytDlpFailed(result.outputTail)
        }
        return YouTubeMatcher.parseSearchJSONLines(result.stdoutText)
    }

    public static func downloadAudio(
        url: URL,
        stagingDir: URL,
        tools: MusicTools,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let args = downloadArguments(url: url, stagingDir: stagingDir, tools: tools)

        let result = try await runStreamingLines(
            tools.ytDlp,
            args,
            environment: childEnvironment(tools: tools),
            timeout: .seconds(300)
        ) { line in
            if let pct = YouTubeMatcher.parseDownloadProgress(line) {
                onProgress(pct)
            }
        }
        if result.timedOut {
            throw MusicRunnerError.ytDlpFailed("Download timed out")
        }
        guard result.exitCode == 0 else {
            throw MusicRunnerError.ytDlpFailed(result.outputTail)
        }

        let files = (try? FileManager.default.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil)) ?? []
        guard let downloaded = files.first(where: {
            $0.lastPathComponent.hasPrefix("audio.") && !$0.lastPathComponent.hasSuffix(".part") && !$0.lastPathComponent.hasSuffix(".ytdl")
        }) else {
            throw MusicRunnerError.downloadedFileMissing
        }
        return downloaded
    }

    public static func downloadCoverArt(url: URL, stagingDir: URL) async -> URL? {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Downlink-mac", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              !data.isEmpty else {
            return nil
        }
        let ext: String = if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            "png"
        } else if data.starts(with: [0x52, 0x49, 0x46, 0x46]) {
            "webp"
        } else {
            "jpg"
        }
        let target = stagingDir.appendingPathComponent("cover.\(ext)")
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        guard (try? data.write(to: target, options: .atomic)) != nil else { return nil }
        return target
    }

    public static func tagAndWrite(
        inputAudio: URL,
        coverArt: URL?,
        output: URL,
        track: SpotifyTrack,
        format: MusicFormat,
        tools: MusicTools
    ) async throws {
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let args = FFmpegCommand.arguments(inputAudio: inputAudio, coverArt: coverArt, output: output, track: track, format: format)
        let result = try await ProcessRunner.run(
            tools.ffmpeg,
            args,
            environment: childEnvironment(tools: tools),
            timeout: .seconds(120)
        )
        if result.timedOut {
            throw MusicRunnerError.ffmpegFailed("ffmpeg timed out")
        }
        guard result.exitCode == 0 else {
            throw MusicRunnerError.ffmpegFailed(result.outputTail)
        }
    }

    private static func childEnvironment(tools: MusicTools) -> [String: String] {
        var dirs = [
            tools.ytDlp.deletingLastPathComponent().path,
            tools.ffmpeg.deletingLastPathComponent().path,
        ]
        if let nodeDir = tools.node?.deletingLastPathComponent().path {
            dirs.append(nodeDir)
        }
        dirs.append(contentsOf: ["/usr/bin", "/bin"])
        var seen = Set<String>()
        let path = dirs.filter { seen.insert($0).inserted }.joined(separator: ":")
        return [
            "PATH": path,
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "TMPDIR": ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(),
        ]
    }

    private static func runStreamingLines(
        _ executable: URL,
        _ arguments: [String],
        environment: [String: String],
        timeout: Duration,
        onLine: @Sendable @escaping (String) -> Void
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err

        let exit = ExitSignal()
        process.terminationHandler = { exit.fire($0.terminationStatus) }
        try process.run()
        let child = ChildHandle(pid: process.processIdentifier)

        let timer = Task {
            try await Task.sleep(for: timeout)
            child.markTimedOut()
            child.stop()
        }

        return try await withTaskCancellationHandler {
            async let stdout = readLinesAndCollect(out.fileHandleForReading, onLine: onLine)
            async let stderr = readToEndData(err.fileHandleForReading)
            let code = await exit.wait()
            timer.cancel()
            let result = ProcessResult(
                exitCode: code,
                stdout: await stdout,
                stderr: await stderr,
                timedOut: child.timedOut
            )
            try Task.checkCancellation()
            return result
        } onCancel: {
            child.stop()
        }
    }

    private static func readLinesAndCollect(
        _ handle: FileHandle,
        onLine: @Sendable @escaping (String) -> Void
    ) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var all = Data()
                var buffer = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    all.append(chunk)
                    buffer.append(chunk)
                    while let range = buffer.firstRange(of: Data("\n".utf8)) ?? buffer.firstRange(of: Data("\r".utf8)) {
                        let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                        buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                        if !lineData.isEmpty {
                            onLine(String(decoding: lineData, as: UTF8.self))
                        }
                    }
                }
                if !buffer.isEmpty {
                    onLine(String(decoding: buffer, as: UTF8.self))
                }
                continuation.resume(returning: all)
            }
        }
    }

    private static func readToEndData(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
            }
        }
    }
}
