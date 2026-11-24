import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FeedKit

enum TestImage {
    static func cgImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func encoded(_ images: [CGImage], as type: UTType = .png) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, images.count, nil)!
        for image in images { CGImageDestinationAddImage(destination, image, nil) }
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func png(width: Int, height: Int) -> Data {
        encoded([cgImage(width: width, height: height)])
    }

    static func pixelWidth(of data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        return properties[kCGImagePropertyPixelWidth] as? Int
    }
}

@Suite struct FaviconImageTests {
    @Test func downscalesToTheIconSize() throws {
        let png = try #require(FaviconFetcher.png(from: TestImage.png(width: 180, height: 180), maxPixelSize: 64))
        #expect(TestImage.pixelWidth(of: png) == 64)
    }

    @Test func keepsSmallIconsAsTheyAre() throws {
        let png = try #require(FaviconFetcher.png(from: TestImage.png(width: 16, height: 16), maxPixelSize: 64))
        #expect(TestImage.pixelWidth(of: png) == 16)
    }

    @Test func picksTheBestFrameOfAMultiSizeImage() throws {
        let tiff = TestImage.encoded([TestImage.cgImage(width: 16, height: 16), TestImage.cgImage(width: 128, height: 128), TestImage.cgImage(width: 32, height: 32)], as: .tiff)
        let png = try #require(FaviconFetcher.png(from: tiff, maxPixelSize: 64))
        #expect(TestImage.pixelWidth(of: png) == 64, "scaled down from the 128 px frame, not up from 32")
    }

    @Test func rejectsGarbageAndTrackingPixels() {
        #expect(FaviconFetcher.png(from: Data("<svg/>".utf8), maxPixelSize: 64) == nil)
        #expect(FaviconFetcher.png(from: TestImage.png(width: 1, height: 1), maxPixelSize: 64) == nil)
    }
}

@Suite struct FaviconStoreTests {
    @Test func savesAndSchedulesChecks() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FaviconStore(directory: directory.url.appending(path: "Favicons"))
        let feedID = UUID()
        let now = Date()

        #expect(store.needsUpdate(feedID, now: now))
        #expect(store.iconData(for: feedID) == nil)

        let icon = TestImage.png(width: 32, height: 32)
        #expect(try store.save(icon, for: feedID, now: now))
        #expect(try !store.save(icon, for: feedID, now: now), "same bytes: not a change")
        #expect(store.iconData(for: feedID) == icon)
        #expect(!store.needsUpdate(feedID, now: now.addingTimeInterval(FaviconStore.refreshAge - 60)))
        #expect(store.needsUpdate(feedID, now: now.addingTimeInterval(FaviconStore.refreshAge + 60)))

        // A failed check keeps the icon and postpones the next one.
        let later = now.addingTimeInterval(FaviconStore.refreshAge + 60)
        store.markChecked(feedID, now: later)
        #expect(store.iconData(for: feedID) == icon)
        #expect(!store.needsUpdate(feedID, now: later.addingTimeInterval(60)))

        store.removeIcon(for: feedID)
        #expect(store.iconData(for: feedID) == nil)
    }

    @Test func sitesWithoutIconsAreRetriedDaily() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FaviconStore(directory: directory.url)
        let feedID = UUID()
        let now = Date()
        store.markChecked(feedID, now: now)
        #expect(!store.needsUpdate(feedID, now: now.addingTimeInterval(FaviconStore.retryAge - 60)))
        #expect(store.needsUpdate(feedID, now: now.addingTimeInterval(FaviconStore.retryAge + 60)))
    }

    @Test func livesNextToTheFeedStore() {
        let store = FeedStore(directory: URL(fileURLWithPath: "/tmp/group", isDirectory: true))
        #expect(FaviconStore(nextTo: store).directory.path() == "/tmp/group/Favicons/")
    }
}

@Suite struct FaviconFetcherTests {
    @Test func ranksIconLinks() {
        let html = Data("""
        <head>
        <link rel="shortcut icon" href="/favicon-16.png" sizes="16x16">
        <link rel="icon" type="image/svg+xml" href="/icon.svg">
        <link rel="mask-icon" href="/mask.svg">
        <link rel="icon" href="/icon-192.png" sizes="192x192">
        <link rel="icon" href="/icon-32.png" sizes="16x16 32x32">
        <link rel="apple-touch-icon" href="/touch.png">
        </head>
        """.utf8)
        let ranked = FaviconFetcher.iconCandidates(in: html, baseURL: URL(string: "https://site.example.com/")!)
        #expect(ranked.map { $0.path() } == ["/touch.png", "/icon-192.png", "/icon-32.png", "/favicon-16.png"])
    }

    @Test func fetchesTheDeclaredIcon() async throws {
        let icon = TestImage.png(width: 180, height: 180)
        let host = StubURLProtocol.register { request in
            switch request.url?.path() {
            case "/": .ok(Data("<html><head><link rel=\"apple-touch-icon\" href=\"/touch.png\"></head></html>".utf8), headers: ["Content-Type": "text/html"])
            case "/touch.png": .ok(icon, headers: ["Content-Type": "image/png"])
            default: StubResponse(status: 404)
            }
        }
        let feed = Feed(url: URL(string: "https://\(host)/feed.xml")!, title: "T", siteURL: URL(string: "https://\(host)/")!)
        let png = try #require(await FaviconFetcher(fetcher: StubURLProtocol.makeFetcher()).icon(for: feed))
        #expect(TestImage.pixelWidth(of: png) == FaviconFetcher.iconPixelSize)
        let requested = StubURLProtocol.requests(for: host)
        #expect(requested.map { $0.url?.path() } == ["/", "/touch.png"])
        #expect(requested.last?.value(forHTTPHeaderField: "Accept")?.hasPrefix("image/") == true)
    }

    @Test func fallsBackToFaviconICO() async throws {
        let icon = TestImage.png(width: 32, height: 32)
        let host = StubURLProtocol.register { request in
            switch request.url?.path() {
            case "/": .ok(Data("<html><head><link rel=\"icon\" href=\"/icon.svg\"></head></html>".utf8))
            case "/favicon.ico": .ok(icon)
            default: StubResponse(status: 404)
            }
        }
        let feed = Feed(url: URL(string: "https://\(host)/blog/feed.xml")!, title: "T")
        let png = await FaviconFetcher(fetcher: StubURLProtocol.makeFetcher()).icon(for: feed)
        #expect(png != nil)
        #expect(StubURLProtocol.requests(for: host).map { $0.url?.path() } == ["/", "/favicon.ico"])
    }

    @Test func updatesOnlyIconsThatAreDue() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FaviconStore(directory: directory.url)
        let icon = TestImage.png(width: 32, height: 32)
        let withIcon = StubURLProtocol.register { request in request.url?.path() == "/favicon.ico" ? .ok(icon) : StubResponse(status: 404) }
        let without = StubURLProtocol.register { _ in StubResponse(status: 404) }
        let feeds = [
            Feed(url: URL(string: "https://\(withIcon)/feed")!, title: "A"),
            Feed(url: URL(string: "https://\(without)/feed")!, title: "B"),
        ]
        let fetcher = FaviconFetcher(fetcher: StubURLProtocol.makeFetcher())

        #expect(await fetcher.updateIcons(for: feeds, in: store) == 1)
        let stored = try #require(store.iconData(for: feeds[0].id), "re-encoded, so not the same bytes")
        #expect(TestImage.pixelWidth(of: stored) == 32)
        #expect(store.iconData(for: feeds[1].id) == nil)

        let requestsBefore = StubURLProtocol.requests(for: withIcon).count + StubURLProtocol.requests(for: without).count
        #expect(await fetcher.updateIcons(for: feeds, in: store) == 0)
        #expect(StubURLProtocol.requests(for: withIcon).count + StubURLProtocol.requests(for: without).count == requestsBefore, "nothing due")
    }
}
