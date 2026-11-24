import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Finds the icon of a feed's site and turns it into a small PNG for `FaviconStore`.
public struct FaviconFetcher: Sendable {
    /// Stored icons are at most this many pixels wide (shown at up to 32 points on Retina displays).
    public static let iconPixelSize = 64
    static let maxConcurrentFetches = 2
    /// Icon URLs tried per site, including the `/favicon.ico` fallback.
    static let maxAttempts = 3
    static let htmlAccept = "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8"
    static let imageAccept = "image/png,image/x-icon,image/*;q=0.9,*/*;q=0.5"

    let fetcher: FeedFetcher

    /// - Parameter fetcher: Ideally with a small response limit: pages are only read for their
    ///   `<link>` tags and icons are tiny.
    public init(fetcher: FeedFetcher) {
        self.fetcher = fetcher
    }

    /// The icon of the feed's site as a PNG, or `nil` if it has no usable one. Looks at the site
    /// page's `<link rel="icon">` and `apple-touch-icon` declarations, then `/favicon.ico`.
    public func icon(for feed: Feed) async -> Data? {
        guard let site = feed.siteURL ?? Self.root(of: feed.url) else { return nil }
        var candidates: [URL] = []
        if let page = try? await fetcher.fetch(FetchRequest(url: site, accept: Self.htmlAccept)),
           case .content(let html, _) = page.body {
            candidates = Self.iconCandidates(in: html, baseURL: page.finalURL)
        }
        if let fallback = Self.root(of: site).flatMap({ URL(string: "favicon.ico", relativeTo: $0)?.absoluteURL }) {
            candidates.append(fallback)
        }

        var tried = Set<URL>()
        for url in candidates where tried.count < Self.maxAttempts && tried.insert(url).inserted {
            guard !Task.isCancelled else { return nil }
            guard let response = try? await fetcher.fetch(FetchRequest(url: url, accept: Self.imageAccept)),
                  case .content(let data, _) = response.body,
                  let png = Self.png(from: data, maxPixelSize: Self.iconPixelSize) else {
                continue
            }
            return png
        }
        return nil
    }

    /// Fetches icons for the feeds that have none yet or whose icon is due for a check, two at a
    /// time. Returns how many icons changed.
    public func updateIcons(for feeds: [Feed], in store: FaviconStore, now: Date = Date()) async -> Int {
        var pending = feeds.filter { store.needsUpdate($0.id, now: now) }[...]
        guard !pending.isEmpty else { return 0 }
        return await withTaskGroup(of: (Feed.ID, Data?).self) { group in
            for _ in 0..<Self.maxConcurrentFetches {
                guard let feed = pending.popFirst() else { break }
                group.addTask { (feed.id, await icon(for: feed)) }
            }
            var changed = 0
            while let (feedID, png) = await group.next() {
                if let png {
                    if (try? store.save(png, for: feedID, now: now)) == true { changed += 1 }
                } else {
                    store.markChecked(feedID, now: now)
                }
                if !Task.isCancelled, let feed = pending.popFirst() {
                    group.addTask { (feed.id, await icon(for: feed)) }
                }
            }
            Log.fetch.info("Checked site icons: \(changed) changed")
            return changed
        }
    }

    /// Icon links of a page, best first: Apple touch icons (usually 180 px), then icons declared
    /// at 32 px or more (larger first), then any other icon. SVG icons are skipped: ImageIO
    /// can't decode them.
    static func iconCandidates(in html: Data, baseURL: URL) -> [URL] {
        let ranked = HTMLLinks.links(in: html, baseURL: baseURL).enumerated().compactMap { position, link -> (url: URL, tier: Int, size: Int, position: Int)? in
            let isTouchIcon = !link.rel.isDisjoint(with: ["apple-touch-icon", "apple-touch-icon-precomposed"])
            guard isTouchIcon || link.rel.contains("icon"),
                  link.type != "image/svg+xml",
                  !link.url.path().lowercased().hasSuffix(".svg") else {
                return nil
            }
            let size = largestSize(link.sizes)
            let tier = isTouchIcon ? 3 : (size >= 32 ? 2 : 1)
            return (link.url, tier, min(size, 256), position)
        }
        return ranked
            .sorted { ($0.tier, $0.size, -$0.position) > ($1.tier, $1.size, -$1.position) }
            .map(\.url)
    }

    /// The largest dimension in a `sizes` attribute ("16x16 32x32" → 32), or 0.
    private static func largestSize(_ sizes: String?) -> Int {
        (sizes ?? "").split(separator: " ").compactMap { Int($0.split(separator: "x").first ?? "") }.max() ?? 0
    }

    private static func root(of url: URL) -> URL? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = "/"
        components?.query = nil
        components?.fragment = nil
        return components?.url
    }

    /// Decodes any format ImageIO reads (PNG, ICO, JPEG, GIF…) and re-encodes it as a PNG no larger
    /// than `maxPixelSize`. Of a multi-size ICO, the smallest frame at least that large is used.
    static func png(from data: Data, maxPixelSize: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        var bestIndex = 0, bestWidth = 0
        for index in 0..<count {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int else { continue }
            let isBetter = bestWidth == 0
                || (width >= maxPixelSize && (bestWidth < maxPixelSize || width < bestWidth))
                || (bestWidth < maxPixelSize && width > bestWidth)
            if isBetter {
                bestIndex = index
                bestWidth = width
            }
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        // Tiny images are tracking pixels or placeholders, not icons.
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary),
              image.width >= 8, image.height >= 8 else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
