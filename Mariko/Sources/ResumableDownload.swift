import Foundation

/// A file that is being downloaded: the bytes received so far and what is known about the server's file.
/// Both live next to each other on disk, so a download goes on after a lost connection, a cancel or an
/// app restart. The names never match a finished file, so a partial one is never taken for it.
struct PartialDownload {
    /// Identifies one version of a file on the server.
    struct Source: Codable, Equatable {
        var url: String
        /// Strong ETag, or the Last-Modified date when there is none. Without either, pieces cannot be
        /// trusted to belong together and the download starts over.
        var validator: String
        var total: Int64?
    }

    let file: URL
    private var info: URL { file.appendingPathExtension("json") }

    /// The partial download of the file that will be installed at `destination`.
    init(for destination: URL) {
        file = destination.appendingPathExtension("download")
    }

    var size: Int64 { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0 }

    var source: Source? {
        (try? Data(contentsOf: info)).flatMap { try? JSONDecoder().decode(Source.self, from: $0) }
    }

    /// Starts an empty file for `source` (nil: a server that gives nothing to recognize the file by).
    func begin(_ source: Source?) throws {
        try Data().write(to: file)
        try? FileManager.default.removeItem(at: info)
        if let source { try JSONEncoder().encode(source).write(to: info, options: .atomic) }
    }

    func remove() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: info)
    }
}

/// What to do with a server's answer to a request for the rest of a file. Pure, so every case is tested.
enum ResumeDecision: Equatable {
    /// Append the body at the end of what is already there.
    case append(total: Int64?)
    /// The body is the whole file: start from the first byte.
    case startOver(total: Int64?)
    /// The pieces do not belong together, but this answer holds no usable body: ask again from the start.
    case askAgain
    /// Not an answer with the file.
    case fail

    /// - Parameters:
    ///   - have: bytes already on disk (0: the whole file was asked for).
    ///   - source: what was remembered about them.
    static func make(status: Int, contentRange: String?, contentLength: Int64, validator: String?, have: Int64,
                     source: PartialDownload.Source?) -> ResumeDecision {
        switch status {
        case 206:
            guard have > 0, let source, let range = parse(contentRange), range.start == have else { return .askAgain }
            // The server must be sending the same version of the file.
            if let validator, validator != source.validator { return .askAgain }
            if let a = range.total, let b = source.total, a != b { return .askAgain }
            return .append(total: range.total ?? source.total)
        case 200: return .startOver(total: contentLength > 0 ? contentLength : nil)
        case 416: return have > 0 ? .askAgain : .fail
        default: return .fail
        }
    }

    /// "bytes 100-999/1000" → 100 and 1000; the total may be unknown ("*").
    static func parse(_ header: String?) -> (start: Int64, total: Int64?)? {
        guard let header, header.lowercased().hasPrefix("bytes ") else { return nil }
        let parts = header.dropFirst(6).split(separator: "/")
        guard parts.count == 2, let first = parts[0].split(separator: "-").first, let start = Int64(first) else { return nil }
        return (start, Int64(parts[1]))
    }

    /// A strong ETag, otherwise the modification date. Weak ETags do not promise identical bytes.
    static func validator(of response: HTTPURLResponse) -> String? {
        if let tag = response.value(forHTTPHeaderField: "ETag"), !tag.hasPrefix("W/") { return tag }
        return response.value(forHTTPHeaderField: "Last-Modified")
    }
}

/// Downloads a file into a `PartialDownload`, going on from the bytes it already holds.
/// `@unchecked Sendable`: the continuation is behind `lock`; everything else is only used on the session's
/// serial delegate queue.
final class Downloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let partial: PartialDownload
    private let url: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Outcome, Error>?
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var total: Int64?
    private var lastReport = Date.distantPast
    private var early: Swift.Result<Outcome, Error>?

    private enum Outcome { case complete(total: Int64?), askAgain }

    private init(url: URL, partial: PartialDownload, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.url = url
        self.partial = partial
        onProgress = progress
    }

    static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = true
        // A cached piece must never stand in for the server's answer.
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return c
    }

    /// Returns the size the server gave for the file, or -1. On an error or a cancel the received bytes stay
    /// in `partial` and the next call goes on from them.
    static func download(_ url: URL, into partial: PartialDownload, configuration: URLSessionConfiguration = configuration(),
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> Int64 {
        // The second round is only for a server that would not continue the first one's pieces.
        for _ in 0..<2 {
            try Task.checkCancellation()
            if partial.source?.url != url.absoluteString { partial.remove() }
            let have = partial.size
            if have > 0, let total = partial.source?.total {
                if have == total { return total }
                if have > total { partial.remove() }
            }
            let d = Downloader(url: url, partial: partial, progress: progress)
            switch try await d.run(configuration) {
            case .complete(let total):
                let got = partial.size
                if let total, got != total { throw URLError(.networkConnectionLost) }
                return total ?? -1
            case .askAgain:
                partial.remove()
            }
        }
        throw URLError(.badServerResponse)
    }

    private func run(_ configuration: URLSessionConfiguration) async throws -> Outcome {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        written = partial.size
        var request = URLRequest(url: url)
        request.setValue("Mariko-iOS", forHTTPHeaderField: "User-Agent")
        // Byte positions only make sense for the file as it is stored.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if written > 0, let source = partial.source {
            request.setValue("bytes=\(written)-", forHTTPHeaderField: "Range")
            // The server itself sends the whole file when it is no longer the same one.
            request.setValue(source.validator, forHTTPHeaderField: "If-Range")
        }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                continuation = cont
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ r: Swift.Result<Outcome, Error>) {
        try? handle?.close()
        handle = nil
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: r)
    }

    /// Redirects (the model lives on a CDN) must keep asking for the same bytes.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        for h in ["Range", "If-Range", "Accept-Encoding", "User-Agent"] {
            if let v = task.originalRequest?.value(forHTTPHeaderField: h) { next.setValue(v, forHTTPHeaderField: h) }
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            early = .failure(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        let validator = ResumeDecision.validator(of: http)
        let decision = ResumeDecision.make(status: http.statusCode, contentRange: http.value(forHTTPHeaderField: "Content-Range"),
                                           contentLength: http.expectedContentLength, validator: validator, have: written,
                                           source: partial.source)
        do {
            switch decision {
            case .append(let t):
                total = t
                let h = try FileHandle(forWritingTo: partial.file)
                try h.seekToEnd()
                handle = h
            case .startOver(let t):
                total = t
                written = 0
                try partial.begin(validator.map { PartialDownload.Source(url: url.absoluteString, validator: $0, total: t) })
                handle = try FileHandle(forWritingTo: partial.file)
            case .askAgain:
                early = .success(.askAgain)
                completionHandler(.cancel)
                return
            case .fail:
                early = .failure(URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        } catch {
            early = .failure(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard early == nil, let handle else { return }
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
        } catch {
            // The phone ran out of space.
            early = .failure(error)
            dataTask.cancel()
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastReport) > 0.25 {
            lastReport = now
            onProgress(written, total ?? -1)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let early {
            finish(early)
        } else if let error {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        } else {
            finish(.success(.complete(total: total)))
        }
    }
}
