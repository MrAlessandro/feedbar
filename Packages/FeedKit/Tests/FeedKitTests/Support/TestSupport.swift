import Foundation
import os
import Testing
@testable import FeedKit

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func parse(_ name: String, baseURL: URL = URL(string: "https://feeds.example.com/feed")!) throws -> ParsedFeed {
        try FeedParser().parse(data(name), baseURL: baseURL)
    }
}

/// A unique temporary directory, removed by `remove()`.
struct TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "FeedKitTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// In-memory `WidgetState` storage, so tests never write preference files.
final class MemoryStorage: KeyValueStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    func value(forKey key: String) -> Any? {
        lock.withLock { values[key] }
    }

    func setValue(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value }
    }
}

extension WidgetState {
    static func inMemory() -> WidgetState {
        WidgetState(storage: MemoryStorage())
    }
}

func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, millisecond: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    return calendar.date(from: components)!.addingTimeInterval(Double(millisecond) / 1000)
}

func makeItem(
    _ id: String,
    feedID: UUID,
    published: Date? = nil,
    firstSeen: Date = Date(timeIntervalSince1970: 0),
    isRead: Bool = false
) -> FeedItem {
    FeedItem(id: feedID.uuidString + ":" + id, feedID: feedID, title: id, publishedAt: published, firstSeenAt: firstSeen, isRead: isRead)
}

// MARK: - HTTP stub

struct StubResponse: Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body = Data()
    var error: URLError.Code?
    /// Answers with a redirect (`status` should be 301/302/307/308).
    var redirectTo: URL?
    var delay: TimeInterval = 0
    /// Never answers; only cancellation or a timeout ends the request.
    var hang = false

    static func ok(_ body: Data, headers: [String: String] = [:]) -> StubResponse {
        StubResponse(status: 200, headers: headers, body: body)
    }
}

/// Serves canned responses per host. Each test registers a unique host, so tests can run in parallel.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> StubResponse

    private struct Registry {
        var handlers: [String: Handler] = [:]
        var requests: [String: [URLRequest]] = [:]
        var inFlight: [String: Int] = [:]
        var maxInFlight: [String: Int] = [:]
    }

    private static let registry = OSAllocatedUnfairLock(initialState: Registry())
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    /// Registers `handler` for a fresh host and returns that host.
    static func register(_ handler: @escaping Handler) -> String {
        let host = "\(UUID().uuidString.lowercased()).test"
        registry.withLock { $0.handlers[host] = handler }
        return host
    }

    static func requests(for host: String) -> [URLRequest] {
        registry.withLock { $0.requests[host] ?? [] }
    }

    static func maxConcurrentRequests(for host: String) -> Int {
        registry.withLock { $0.maxInFlight[host] ?? 0 }
    }

    static func makeFetcher(maxResponseBytes: Int = 5 * 1024 * 1024, requestTimeout: TimeInterval = 20) -> FeedFetcher {
        var configuration = FeedFetcher.Configuration()
        configuration.maxResponseBytes = maxResponseBytes
        configuration.requestTimeout = requestTimeout
        configuration.resourceTimeout = max(requestTimeout, 30)
        configuration.userAgent = "FeedBar/9.9 (macOS)"
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [StubURLProtocol.self]
        return FeedFetcher(configuration: configuration, sessionConfiguration: session)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(),
              let handler = Self.registry.withLock({ $0.handlers[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let request = self.request
        Self.registry.withLock { registry in
            registry.requests[host, default: []].append(request)
            let current = registry.inFlight[host, default: 0] + 1
            registry.inFlight[host] = current
            registry.maxInFlight[host] = max(registry.maxInFlight[host, default: 0], current)
        }
        let stub = handler(request)
        if stub.hang { return }
        if stub.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + stub.delay) { [self] in
                respond(stub, url: url, host: host)
            }
        } else {
            respond(stub, url: url, host: host)
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
        if let host = request.url?.host() {
            Self.finish(host)
        }
    }

    private static func finish(_ host: String) {
        registry.withLock { $0.inFlight[host] = max(($0.inFlight[host] ?? 1) - 1, 0) }
    }

    private func respond(_ stub: StubResponse, url: URL, host: String) {
        guard !stopped.withLock({ $0 }) else { return }
        if let code = stub.error {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        if let target = stub.redirectTo {
            var headers = stub.headers
            headers["Location"] = target.absoluteString
            let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            var redirected = request
            redirected.url = target
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !stub.body.isEmpty { client?.urlProtocol(self, didLoad: stub.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
