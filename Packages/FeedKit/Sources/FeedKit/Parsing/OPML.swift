import Foundation

/// OPML subscription lists, the format feed readers import and export.
public enum OPML {
    /// A feed listed in an OPML file.
    public struct Outline: Sendable, Hashable {
        public var title: String?
        public var feedURL: URL
        public var siteURL: URL?

        public init(title: String?, feedURL: URL, siteURL: URL?) {
            self.title = title
            self.feedURL = feedURL
            self.siteURL = siteURL
        }
    }

    public enum ParseError: Error, Equatable, LocalizedError {
        case notOPML
        case malformed(String)

        public var errorDescription: String? {
            switch self {
            case .notOPML: "The file isn't an OPML subscription list."
            case .malformed(let reason): "The OPML file couldn't be read: \(reason)"
            }
        }
    }

    /// Every outline with a feed URL (`xmlUrl`), in document order. Feeds inside folders are
    /// included; folders themselves and outlines without an http(s) feed URL are skipped.
    public static func outlines(from data: Data) throws -> [Outline] {
        let collector = OutlineCollector()
        let parser = XMLParser(data: XMLRepair.repairingEntities(in: data) ?? data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = collector
        let succeeded = parser.parse()
        if collector.declaresEntities {
            throw ParseError.malformed("documents that declare XML entities aren't supported")
        }
        guard let rootName = collector.rootName else {
            throw ParseError.malformed("XML error at line \(parser.lineNumber)")
        }
        guard rootName.lowercased() == "opml" else { throw ParseError.notOPML }
        if !succeeded, collector.outlines.isEmpty {
            throw ParseError.malformed("XML error at line \(parser.lineNumber)")
        }
        return collector.outlines
    }

    /// An OPML 2.0 document listing `feeds` under their display names.
    public static func document(for feeds: [Feed], title: String = "FeedBar Subscriptions", date: Date = Date()) -> Data {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>\(escaped(title))</title>
            <dateCreated>\(dateFormatter.string(from: date))</dateCreated>
          </head>
          <body>

        """
        for feed in feeds {
            let name = escaped(feed.displayTitle)
            var outline = "    <outline type=\"rss\" text=\"\(name)\" title=\"\(name)\" xmlUrl=\"\(escaped(feed.url.absoluteString))\""
            if let siteURL = feed.siteURL {
                outline += " htmlUrl=\"\(escaped(siteURL.absoluteString))\""
            }
            xml += outline + "/>\n"
        }
        xml += """
          </body>
        </opml>

        """
        return Data(xml.utf8)
    }

    /// Escapes text for an XML attribute or element; newlines and tabs become spaces.
    static func escaped(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            case "\n", "\r", "\r\n", "\t": result += " "
            default: result.append(character)
            }
        }
        return result
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter
    }()
}

extension StoreSnapshot {
    /// Adds the outlines' feeds that aren't subscribed yet and returns them.
    ///
    /// They have no items and no `nextFetchAt`, so the next refresh fetches them. The name from the
    /// file becomes the custom title (it may be one the user chose in another reader); the first
    /// fetch drops it again if it equals the feed's own title.
    public mutating func importFeeds(_ outlines: [OPML.Outline]) -> [Feed] {
        var known = Set(feeds.map(\.url.absoluteString))
        var added: [Feed] = []
        for outline in outlines where known.insert(outline.feedURL.absoluteString).inserted {
            let feed = Feed(url: outline.feedURL, title: "", customTitle: outline.title, siteURL: outline.siteURL)
            feeds.append(feed)
            added.append(feed)
        }
        return added
    }
}

private final class OutlineCollector: NSObject, XMLParserDelegate {
    private(set) var rootName: String?
    private(set) var outlines: [OPML.Outline] = []
    private(set) var declaresEntities = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes: [String: String] = [:]
    ) {
        if rootName == nil {
            rootName = elementName
            if elementName.lowercased() != "opml" { parser.abortParsing() }
            return
        }
        guard elementName.lowercased() == "outline" else { return }
        // Attribute names vary in case between exporters (xmlUrl, xmlURL, xmlurl).
        let lowercased = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        guard let feedURL = lowercased["xmlurl"].flatMap(FeedAddress.url(from:)) else { return }
        let title = (lowercased["title"].flatMap(nonEmpty) ?? lowercased["text"].flatMap(nonEmpty)).map(HTMLText.collapseWhitespace)
        outlines.append(OPML.Outline(
            title: title,
            feedURL: feedURL,
            siteURL: lowercased["htmlurl"].flatMap { resolveWebURL($0, base: nil) }
        ))
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        declaresEntities = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        declaresEntities = true
        parser.abortParsing()
    }
}
