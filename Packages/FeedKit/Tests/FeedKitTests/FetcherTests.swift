import Foundation
import Testing
@testable import FeedKit

@Suite struct FetcherTests {
    let body = Data("<rss version=\"2.0\"><channel><title>T</title></channel></rss>".utf8)

    @Test func fetchesWithPoliteAndConditionalHeaders() async throws {
        let body = self.body
        let host = StubURLProtocol.register { _ in
            .ok(body, headers: [
                "Content-Type": "application/rss+xml; charset=utf-8",
                "ETag": "\"v2\"",
                "Last-Modified": "Tue, 05 Nov 2024 09:05:00 GMT",
                "Cache-Control": "public, max-age=900",
            ])
        }
        let url = URL(string: "https://\(host)/feed")!
        let response = try await StubURLProtocol.makeFetcher().fetch(
            FetchRequest(url: url, etag: "\"v1\"", lastModified: "Mon, 04 Nov 2024 09:05:00 GMT")
        )

        guard case .content(let data, let contentType) = response.body else {
            Issue.record("expected content")
            return
        }
        #expect(data == body)
        #expect(contentType == "application/rss+xml; charset=utf-8")
        #expect(response.statusCode == 200)
        #expect(response.etag == "\"v2\"")
        #expect(response.lastModified == "Tue, 05 Nov 2024 09:05:00 GMT")
        #expect(response.maxAge == 900)
        #expect(response.permanentRedirectURL == nil)

        let request = try #require(StubURLProtocol.requests(for: host).first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "FeedBar/9.9 (macOS)")
        #expect(request.value(forHTTPHeaderField: "Accept") == FeedFetcher.acceptHeader)
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
        #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == "Mon, 04 Nov 2024 09:05:00 GMT")
    }

    @Test func omitsConditionalHeadersWithoutValidators() async throws {
        let body = self.body
        let host = StubURLProtocol.register { _ in .ok(body) }
        _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        let request = try #require(StubURLProtocol.requests(for: host).first)
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == nil)
    }

    @Test func notModified() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(status: 304, headers: ["ETag": "\"v1\""]) }
        let response = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!, etag: "\"v1\""))
        guard case .notModified = response.body else {
            Issue.record("expected 304")
            return
        }
        #expect(response.etag == "\"v1\"")
    }

    @Test func permanentRedirectIsReported() async throws {
        let body = self.body
        let host = StubURLProtocol.register { request in
            request.url?.path() == "/old" ? StubResponse(status: 301, redirectTo: URL(string: "https://\(request.url!.host()!)/new")!) : .ok(body)
        }
        let response = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/old")!))
        #expect(response.permanentRedirectURL == URL(string: "https://\(host)/new"))
        #expect(response.finalURL == URL(string: "https://\(host)/new"))
    }

    @Test func temporaryRedirectIsNotReported() async throws {
        let body = self.body
        let host = StubURLProtocol.register { request in
            request.url?.path() == "/old" ? StubResponse(status: 302, redirectTo: URL(string: "https://\(request.url!.host()!)/new")!) : .ok(body)
        }
        let response = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/old")!))
        #expect(response.permanentRedirectURL == nil)
        #expect(response.finalURL.path() == "/new")
    }

    @Test func permanentThenTemporaryKeepsOnlyThePermanentHop() async throws {
        let body = self.body
        let host = StubURLProtocol.register { request in
            let base = "https://\(request.url!.host()!)"
            switch request.url?.path() {
            case "/a": return StubResponse(status: 308, redirectTo: URL(string: base + "/b")!)
            case "/b": return StubResponse(status: 307, redirectTo: URL(string: base + "/c")!)
            default: return .ok(body)
            }
        }
        let response = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/a")!))
        #expect(response.permanentRedirectURL?.path() == "/b")
        #expect(response.finalURL.path() == "/c")
    }

    @Test func rateLimitedWithRetryAfter() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(status: 429, headers: ["Retry-After": "120"]) }
        let before = Date()
        do {
            _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
            Issue.record("expected an error")
        } catch let error as FetchError {
            #expect(error.kind == .http(429))
            let retryAfter = try #require(error.retryAfter)
            #expect(retryAfter >= before.addingTimeInterval(119) && retryAfter <= Date().addingTimeInterval(121))
        }
    }

    @Test func unavailableWithHTTPDateRetryAfter() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(status: 503, headers: ["Retry-After": "Wed, 21 Oct 2037 07:28:00 GMT"]) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        } throws: { error in
            guard let error = error as? FetchError else { return false }
            return error.kind == .http(503) && error.retryAfter == utc(2037, 10, 21, 7, 28)
        }
    }

    @Test func notFoundHasNoRetryAfter() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(status: 404, headers: ["Retry-After": "60"]) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        } throws: { error in
            (error as? FetchError)?.kind == .http(404) && (error as? FetchError)?.retryAfter == nil
        }
    }

    @Test func oversizeBodyIsRejectedFromContentLength() async throws {
        let host = StubURLProtocol.register { _ in .ok(Data(count: 2048), headers: ["Content-Length": "2048"]) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher(maxResponseBytes: 1024).fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        } throws: { error in
            (error as? FetchError)?.kind == .tooLarge(limit: 1024)
        }
    }

    @Test func oversizeBodyIsRejectedWhileStreaming() async throws {
        let host = StubURLProtocol.register { _ in .ok(Data(count: 4096)) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher(maxResponseBytes: 1024).fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        } throws: { error in
            (error as? FetchError)?.kind == .tooLarge(limit: 1024)
        }
    }

    @Test func defaultLimitIsFiveMegabytes() {
        #expect(FeedFetcher.Configuration().maxResponseBytes == 5 * 1024 * 1024)
        #expect(FeedFetcher.Configuration().requestTimeout == 20)
        #expect(FeedFetcher.Configuration().resourceTimeout == 30)
    }

    @Test func networkTimeoutIsReported() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(error: .timedOut) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        } throws: { error in
            (error as? FetchError)?.kind == .network(.timedOut)
        }
    }

    @Test func requestTimeoutAppliesToSilentServers() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(hang: true) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher(requestTimeout: 0.5).fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        } throws: { error in
            (error as? FetchError)?.kind == .network(.timedOut)
        }
    }

    @Test func malformedCacheControlIsIgnored() async throws {
        let body = self.body
        let host = StubURLProtocol.register { _ in .ok(body, headers: ["Cache-Control": "max-age=60,="]) }
        let response = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        #expect(response.maxAge == 60)
    }

    @Test func offlineIsRecognized() async throws {
        let offline = StubURLProtocol.register { _ in StubResponse(error: .notConnectedToInternet) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(offline)/feed")!))
        } throws: { error in
            (error as? FetchError)?.isOffline == true
        }
        let refused = StubURLProtocol.register { _ in StubResponse(error: .cannotConnectToHost) }
        await #expect {
            _ = try await StubURLProtocol.makeFetcher().fetch(FetchRequest(url: URL(string: "https://\(refused)/feed")!))
        } throws: { error in
            (error as? FetchError)?.isOffline == false
        }
    }

    @Test func cancellationIsNotAFailure() async throws {
        let host = StubURLProtocol.register { _ in StubResponse(hang: true) }
        let fetcher = StubURLProtocol.makeFetcher()
        let task = Task {
            try await fetcher.fetch(FetchRequest(url: URL(string: "https://\(host)/feed")!))
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
