import Foundation

/// The accurate GigaAM recognition model: downloaded once from the internet, kept in the app's storage.
enum ModelStore {
    static let files = ["model.int8.onnx", "tokens.txt", "silero_vad.onnx"]
    static let titles = ["GigaAM model", "Dictionary", "Speech detector"]
    private static let minSize: [Int64] = [100_000_000, 100, 100_000]
    static let estimatedSize: [Int64] = [225_000_000, 2_000, 650_000]
    static let base = "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-ctc-giga-am-v3-russian-2025-12-16/resolve/main/"
    static let vadURL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx"

    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("models/gigaam", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = d
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? v.setResourceValues(rv)
        return d
    }()

    static func file(_ i: Int) -> URL { dir.appendingPathComponent(files[i]) }

    private static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private static func valid(_ i: Int) -> Bool { size(file(i)) >= minSize[i] }

    static var installed: Bool { files.indices.allSatisfy(valid) }

    static var installedBytes: Int64 { files.indices.reduce(0) { $0 + size(file($1)) } }

    static func delete() {
        GigaEngine.release()
        for i in files.indices { try? FileManager.default.removeItem(at: file(i)) }
    }

    private static func url(_ i: Int) -> URL {
        URL(string: i == 2 ? vadURL : base + files[i])!
    }

    /// Downloads the missing files. Internet is needed only for this. Two calls at once share one
    /// download instead of writing the same files twice.
    static func download(progress: @escaping @Sendable (String, Double) -> Void) async throws {
        try await gate.run { try await downloadMissing(progress: progress) }
    }

    private static let gate = SingleFlight()

    /// Checks a downloaded file: a complete response of a plausible size.
    static func validate(downloaded url: URL, expected: Int64, minimum: Int64) throws {
        let got = size(url)
        if expected > 0 && got != expected { throw ModelError.incomplete(url.lastPathComponent) }
        if got < minimum { throw ModelError.incomplete(url.lastPathComponent) }
    }

    /// Puts a checked file in place atomically: a half-written model is never seen as installed.
    static func install(_ downloaded: URL, as dest: URL) throws {
        let staging = dest.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.moveItem(at: downloaded, to: staging)
        if FileManager.default.fileExists(atPath: dest.path) {
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: dest)
        }
    }

    private static func downloadMissing(progress: @escaping @Sendable (String, Double) -> Void) async throws {
        let total = estimatedSize.reduce(0, +)
        var done: Int64 = 0
        for i in files.indices {
            try Task.checkCancellation()
            if valid(i) {
                done += size(file(i))
                continue
            }
            let before = done
            let title = localized(titles[i])
            var lastError: Error?
            for attempt in 0..<4 {
                var downloaded: URL?
                do {
                    let result = try await Downloader.download(url(i)) { got, expected in
                        let fileTotal = expected > 0 ? expected : estimatedSize[i]
                        let scaled = total - estimatedSize[i] + fileTotal
                        let f = Double(before + got) / Double(max(1, scaled))
                        progress(localized("Downloading \"%@\": %d of %d MB", title, Int((before + got) / 1_000_000), Int(scaled / 1_000_000)), min(1, f))
                    }
                    downloaded = result.file
                    try Task.checkCancellation()
                    try validate(downloaded: result.file, expected: result.expectedBytes, minimum: minSize[i])
                    try install(result.file, as: file(i))
                    lastError = nil
                    break
                } catch is CancellationError {
                    if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
                    throw CancellationError()
                } catch {
                    // A partial or wrong file is never kept.
                    if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
                    lastError = error
                    progress(localized("Connection lost, trying to continue…"), Double(before) / Double(total))
                    try await Task.sleep(for: .seconds(1.5 * Double(attempt + 1)))
                }
            }
            if let lastError { throw lastError }
            guard valid(i) else {
                try? FileManager.default.removeItem(at: file(i))
                throw ModelError.incomplete(title)
            }
            done += size(file(i))
        }
        progress(localized("Done"), 1)
    }

    enum ModelError: LocalizedError {
        case incomplete(String)
        var errorDescription: String? {
            switch self {
            case .incomplete(let t): return localized("%@: the file is incomplete or wrong.", t)
            }
        }
    }
}

/// URLSession download with progress and cancellation.
/// `@unchecked Sendable`: the continuation is behind `lock`; `lastReport` is only used on the
/// session's serial delegate queue.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Result, Error>?
    private let onProgress: (Int64, Int64) -> Void
    private var lastReport = Date.distantPast
    private let lock = NSLock()

    private init(onProgress: @escaping (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    struct Result {
        let file: URL
        /// Content-Length of the response, or -1 when the server did not say.
        let expectedBytes: Int64
    }

    static func download(_ url: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> Result {
        let d = Downloader(onProgress: progress)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Mariko-iOS", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                d.lock.lock()
                d.continuation = cont
                d.lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ r: Swift.Result<Result, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: r)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        // The temporary file disappears after this call returns, so move it now.
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString).download")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            finish(.success(Result(file: dest, expectedBytes: downloadTask.response?.expectedContentLength ?? -1)))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        if now.timeIntervalSince(lastReport) > 0.25 {
            lastReport = now
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        }
    }
}

/// Runs one operation at a time; callers that arrive while it runs wait for the same result.
actor SingleFlight {
    private var current: Task<Void, Error>?

    func run(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        if let current {
            try await current.value
            return
        }
        let task = Task { try await operation() }
        current = task
        defer { current = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
