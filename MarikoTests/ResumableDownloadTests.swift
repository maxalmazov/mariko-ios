import Foundation
import Testing
import os
@testable import Mariko

/// A small HTTP server inside URLSession: one file, optional range support, and a connection that can break.
final class FileServer: URLProtocol {
    struct State {
        var body = Data()
        var etag: String? = "\"v1\""
        var supportsRanges = true
        /// Break the connection after this many bytes of a response.
        var breaksAfter: Int?
        /// Stop sending after this many bytes without closing (for cancelling).
        var hangsAfter: Int?
        var requests: [[String: String]] = []
        var sent = 0
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    static func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }

    static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FileServer.self]
        return c
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let headers = request.allHTTPHeaderFields ?? [:]
        let s = Self.state.withLock { s -> State in
            s.requests.append(headers)
            return s
        }
        var start = 0
        var status = 200
        var fields = ["Content-Type": "application/octet-stream"]
        if let etag = s.etag { fields["ETag"] = etag }
        if s.supportsRanges, let r = headers["Range"], let from = Int(r.dropFirst(6).dropLast()),
           headers["If-Range"] == nil || headers["If-Range"] == s.etag {
            if from >= s.body.count {
                status = 416
            } else {
                start = from
                status = 206
                fields["Content-Range"] = "bytes \(from)-\(s.body.count - 1)/\(s.body.count)"
            }
        }
        let body = status == 416 ? Data() : s.body.subdata(in: start..<s.body.count)
        fields["Content-Length"] = "\(body.count)"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let limit = s.breaksAfter ?? s.hangsAfter ?? body.count
        let piece = body.prefix(limit)
        if !piece.isEmpty { client?.urlProtocol(self, didLoad: Data(piece)) }
        Self.state.withLock { $0.sent += piece.count }
        if s.breaksAfter != nil, limit < body.count {
            // Give the session time to hand over the bytes before the line drops.
            Thread.sleep(forTimeInterval: 0.05)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else if s.hangsAfter == nil {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@Suite("Resumable download", .serialized)
struct ResumableDownloadTests {
    private let url = URL(string: "https://models.example/model.onnx")!
    private let body = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 256) })

    private func makePartial() throws -> (PartialDownload, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (PartialDownload(for: dir.appendingPathComponent("model.onnx")), dir)
    }

    private func reset(_ change: @escaping @Sendable (inout FileServer.State) -> Void = { _ in }) {
        let body = self.body
        FileServer.set { s in
            s = FileServer.State()
            s.body = body
            change(&s)
        }
    }

    private func download(_ p: PartialDownload) async throws -> Int64 {
        try await Downloader.download(url, into: p, configuration: FileServer.configuration()) { _, _ in }
    }

    /// Loses the connection after `bytes`.
    private func breakOff(_ p: PartialDownload, after bytes: Int) async {
        FileServer.set { $0.breaksAfter = bytes }
        await #expect(throws: URLError.self) { _ = try await download(p) }
        FileServer.set { $0.breaksAfter = nil; $0.sent = 0 }
    }

    @Test func aPlainDownloadIsComplete() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset()
        #expect(try await download(p) == Int64(body.count))
        #expect(try Data(contentsOf: p.file) == body)
    }

    @Test func aLostConnectionContinuesFromTheReceivedBytes() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset()
        await breakOff(p, after: 20_000)
        #expect(p.size == 20_000)
        // Nothing but the files on disk is carried over, as after an app restart.
        let restarted = PartialDownload(for: dir.appendingPathComponent("model.onnx"))
        #expect(try await download(restarted) == Int64(body.count))
        #expect(try Data(contentsOf: p.file) == body)
        let state = FileServer.state.withLock { $0 }
        #expect(state.requests.last?["Range"] == "bytes=20000-")
        #expect(state.requests.last?["If-Range"] == "\"v1\"")
        #expect(state.sent == body.count - 20_000)
    }

    @Test func aCancelledDownloadContinuesToo() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset { $0.hangsAfter = 12_000 }
        let task = Task { try await download(p) }
        for _ in 0..<200 where p.size < 12_000 { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(p.size == 12_000)
        FileServer.set { $0.hangsAfter = nil }
        _ = try await download(p)
        #expect(try Data(contentsOf: p.file) == body)
        #expect(FileServer.state.withLock { $0.requests.last?["Range"] } == "bytes=12000-")
    }

    @Test func aChangedFileStartsOver() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset()
        await breakOff(p, after: 20_000)
        let changed = Data(repeating: 9, count: 30_000)
        FileServer.set { $0.body = changed; $0.etag = "\"v2\"" }
        #expect(try await download(p) == 30_000)
        #expect(try Data(contentsOf: p.file) == changed)
    }

    @Test func aServerWithoutRangesStartsOver() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset { $0.supportsRanges = false }
        await breakOff(p, after: 20_000)
        _ = try await download(p)
        #expect(try Data(contentsOf: p.file) == body)
    }

    @Test func withoutAnythingToRecognizeTheFileByItStartsOver() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset { $0.etag = nil }
        await breakOff(p, after: 20_000)
        _ = try await download(p)
        #expect(try Data(contentsOf: p.file) == body)
        #expect(FileServer.state.withLock { $0.requests.last?["Range"] } == nil)
    }

    @Test func piecesLongerThanTheFileAreDropped() async throws {
        let (p, dir) = try makePartial()
        defer { try? FileManager.default.removeItem(at: dir) }
        reset()
        await breakOff(p, after: 20_000)
        let h = try FileHandle(forWritingTo: p.file)
        try h.seekToEnd()
        try h.write(contentsOf: Data(repeating: 0, count: 60_000))
        try h.close()
        _ = try await download(p)
        #expect(try Data(contentsOf: p.file) == body)
    }

    @Test func aPartialFileNeverLooksInstalled() throws {
        let dest = URL(fileURLWithPath: "/tmp/model.int8.onnx")
        #expect(!ModelStore.files.contains(PartialDownload(for: dest).file.lastPathComponent))
    }

    // MARK: Decisions

    @Test func answersAreJudgedStrictly() {
        let source = PartialDownload.Source(url: "u", validator: "\"v1\"", total: 1000)
        func decide(_ status: Int, _ range: String?, _ validator: String? = "\"v1\"", have: Int64 = 100) -> ResumeDecision {
            .make(status: status, contentRange: range, contentLength: 900, validator: validator, have: have, source: source)
        }
        #expect(decide(206, "bytes 100-999/1000") == .append(total: 1000))
        #expect(decide(206, "bytes 100-999/*") == .append(total: 1000))
        // A piece from another place, of another file, or without a place.
        #expect(decide(206, "bytes 0-999/1000") == .askAgain)
        #expect(decide(206, "bytes 100-1999/2000") == .askAgain)
        #expect(decide(206, "bytes 100-999/1000", "\"v2\"") == .askAgain)
        #expect(decide(206, nil) == .askAgain)
        #expect(decide(416, "bytes */1000") == .askAgain)
        #expect(decide(200, nil) == .startOver(total: 900))
        #expect(decide(404, nil) == .fail)
        #expect(decide(503, nil) == .fail)
    }
}
