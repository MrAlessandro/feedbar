import Foundation
import os

/// What to fetch, with the validators from the previous response.
public struct FetchRequest: Sendable, Hashable {
    public var url: URL
    public var etag: String?
    public var lastModified: String?
    /// The `Accept` header; feeds by default.
    public var accept: String

    public init(url: URL, etag: String? = nil, lastModified: String? = nil, accept: String = FeedFetcher.acceptHeader) {
        self.url = url
        self.etag = etag
        self.lastModified = lastModified
        self.accept = accept
    }

    public init(feed: Feed) {
        self.init(url: feed.url, etag: feed.etag, lastModified: feed.lastModified)
    }
}

public struct FetchResponse: Sendable {
    public enum Body: Sendable {
        /// 304: the copy we have is current.
        case notModified
        case content(Data, contentType: String?)
    }

    public var body: Body
    public var statusCode: Int
    /// The URL that finally answered (after any redirects).
    public var finalURL: URL
    /// Where the feed has moved, when the request was answered with permanent redirects (301/308).
    public var permanentRedirectURL: URL?
    public var etag: String?
    public var lastModified: String?
    /// `Cache-Control: max-age`, in seconds.
    public var maxAge: TimeInterval?
}

public struct FetchError: Error, Sendable, LocalizedError {
    public enum Kind: Sendable, Equatable {
        case http(Int)
        case tooLarge(limit: Int)
        case network(URLError.Code)
        case invalidResponse
    }

    public var kind: Kind
    /// From `Retry-After` on 429/503.
    public var retryAfter: Date?
    /// The system's description of a network error, e.g. "The request timed out."
    public var message: String?

    public init(kind: Kind, retryAfter: Date? = nil, message: String? = nil) {
        self.kind = kind
        self.retryAfter = retryAfter
        self.message = message
    }

    /// This Mac has no connection at all, so the request never reached a server. Says nothing
    /// about the feed: callers must not count it as a feed failure.
    public var isOffline: Bool {
        if case .network(let code) = kind { return Self.offlineCodes.contains(code) }
        return false
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]

    public var errorDescription: String? {
        switch kind {
        case .http(let status):
            "HTTP \(status) (\(HTTPURLResponse.localizedString(forStatusCode: status)))"
        case .tooLarge(let limit):
            "The feed is larger than \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))."
        case .network(let code):
            message ?? URLError(code).localizedDescription
        case .invalidResponse:
            "The server sent an invalid response."
        }
    }
}

/// HTTP client for feeds: conditional GET, redirect tracking, size limit, polite headers.
public final class FeedFetcher: Sendable {
    public struct Configuration: Sendable {
        public var requestTimeout: TimeInterval = 20
        public var resourceTimeout: TimeInterval = 30
        public var maxResponseBytes = 5 * 1024 * 1024
        public var userAgent = FeedFetcher.defaultUserAgent

        public init() {}
    }

    public static let acceptHeader =
        "application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, */*;q=0.8"

    public static var defaultUserAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "FeedBar/\(version) (macOS)"
    }

    public let configuration: Configuration
    private let session: URLSession

    /// - Parameter sessionConfiguration: Base configuration (tests inject `protocolClasses` here).
    ///   Timeouts and caching are always overridden. With the default ephemeral configuration,
    ///   cookies live in memory for the fetcher's lifetime only.
    public init(configuration: Configuration = Configuration(), sessionConfiguration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
        let sessionConfiguration = sessionConfiguration.copy() as! URLSessionConfiguration
        sessionConfiguration.timeoutIntervalForRequest = configuration.requestTimeout
        sessionConfiguration.timeoutIntervalForResource = configuration.resourceTimeout
        // Validators are managed by us; a URL cache would turn 304s into cached 200s.
        sessionConfiguration.urlCache = nil
        sessionConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfiguration.waitsForConnectivity = false
        self.session = URLSession(configuration: sessionConfiguration)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Throws `FetchError` for HTTP/network failures and `CancellationError` when the task is cancelled.
    public func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.setValue(request.accept, forHTTPHeaderField: "Accept")
        if let etag = request.etag { urlRequest.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified = request.lastModified { urlRequest.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }

        let redirects = RedirectTracker()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: urlRequest, delegate: redirects)
        } catch {
            throw Self.mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw FetchError(kind: .invalidResponse)
        }

        var result = FetchResponse(
            body: .notModified,
            statusCode: http.statusCode,
            finalURL: http.url ?? request.url,
            permanentRedirectURL: redirects.permanentRedirectURL,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
            maxAge: Self.maxAge(http.value(forHTTPHeaderField: "Cache-Control"))
        )

        switch http.statusCode {
        case 304:
            bytes.task.cancel()
            Log.fetch.debug("304 Not Modified \(request.url.absoluteString, privacy: .public)")
            return result
        case 200..<300:
            break
        default:
            bytes.task.cancel()
            let retryAfter = [429, 503].contains(http.statusCode)
                ? Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                : nil
            Log.fetch.error("HTTP \(http.statusCode) \(request.url.absoluteString, privacy: .public)")
            throw FetchError(kind: .http(http.statusCode), retryAfter: retryAfter)
        }

        let limit = configuration.maxResponseBytes
        if http.expectedContentLength > limit {
            bytes.task.cancel()
            throw FetchError(kind: .tooLarge(limit: limit))
        }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit {
                    bytes.task.cancel()
                    throw FetchError(kind: .tooLarge(limit: limit))
                }
            }
        } catch let error as FetchError {
            throw error
        } catch {
            throw Self.mapTransportError(error)
        }
        result.body = .content(data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        Log.fetch.debug("\(http.statusCode) \(request.url.absoluteString, privacy: .public): \(data.count) bytes")
        return result
    }

    private static func mapTransportError(_ error: any Error) -> any Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled, Task.isCancelled { return CancellationError() }
            return FetchError(kind: .network(urlError.code), message: urlError.localizedDescription)
        }
        return FetchError(kind: .network(.unknown))
    }

    /// `max-age=N` from a `Cache-Control` header; `no-cache`/`no-store` disable it.
    static func maxAge(_ header: String?) -> TimeInterval? {
        guard let header else { return nil }
        var maxAge: TimeInterval?
        for directive in header.lowercased().split(separator: ",") {
            let parts = directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first else { continue } // e.g. a stray "=" directive
            switch name {
            case "no-cache", "no-store":
                return nil
            case "max-age" where parts.count == 2:
                maxAge = TimeInterval(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
            default:
                break
            }
        }
        return maxAge.flatMap { $0 > 0 ? $0 : nil }
    }

    /// `Retry-After` as delta-seconds or an HTTP date.
    static func retryAfter(_ header: String?, now: Date = Date()) -> Date? {
        guard let value = header?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) { return now.addingTimeInterval(max(seconds, 0)) }
        return DateParsing.date(from: value)
    }
}

/// Records where a request was moved permanently.
///
/// The new feed URL is the last URL reached through consecutive 301/308 responses from the
/// original URL. The first temporary redirect ends that run: later hops, permanent or not, are
/// relative to a temporary location. So A -301-> B -307-> C moves the feed to B.
private final class RedirectTracker: NSObject, URLSessionTaskDelegate, Sendable {
    private struct State {
        var permanentURL: URL?
        var chainIsPermanent = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var permanentRedirectURL: URL? {
        state.withLock { $0.permanentURL }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        state.withLock { state in
            if state.chainIsPermanent, [301, 308].contains(response.statusCode), let url = request.url {
                state.permanentURL = url
            } else {
                state.chainIsPermanent = false
            }
        }
        return request
    }
}
