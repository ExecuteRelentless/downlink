import Foundation

/// The updater's only network access: https (or a rehearsal's file URL), an ephemeral session
/// with no cookies or cache, redirects followed only to https, and a byte cap.
public enum AppUpdateFetch {
    public static let userAgent = "Downlink-mac"

    /// At most `limit` bytes; more throws.
    @Sendable public static func data(from url: URL, limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in chunks(from: url) {
            data.append(chunk)
            guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }

    /// The body in pieces of up to 256 KB, for streaming into a file.
    public static func chunks(from url: URL) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if url.isFileURL {
                        try readFile(url, into: continuation)
                    } else {
                        try await readHTTPS(url, into: continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static let chunkSize = 256 * 1024

    private static func readFile(_ url: URL, into continuation: AsyncThrowingStream<Data, Error>.Continuation) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            continuation.yield(chunk)
        }
    }

    private static func readHTTPS(_ url: URL, into continuation: AsyncThrowingStream<Data, Error>.Continuation) async throws {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard http.url?.scheme?.lowercased() == "https" else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        var buffer = Data()
        buffer.reserveCapacity(chunkSize)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count == chunkSize {
                continuation.yield(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty { continuation.yield(buffer) }
    }
}

/// Follows a redirect only when it stays on https; otherwise the 3xx itself is the answer,
/// which the caller treats as a failure.
final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme?.lowercased() == "https" ? request : nil
    }
}
