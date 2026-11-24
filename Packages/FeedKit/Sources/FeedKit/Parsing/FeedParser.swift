import Foundation

/// Parses RSS 2.0, RSS 1.0 (RDF), Atom 1.0 and JSON Feed 1.x documents.
public struct FeedParser: Sendable {
    public init() {}

    /// - Parameters:
    ///   - contentType: The HTTP `Content-Type`, used to recognize JSON Feeds.
    ///   - baseURL: The URL the document was fetched from; relative links fall back to it.
    public func parse(_ data: Data, contentType: String? = nil, baseURL: URL) throws -> ParsedFeed {
        let body = Self.trimmingLeadingBOMAndWhitespace(data)
        guard let first = body.first else { throw FeedParserError.empty }

        let feed: ParsedFeed
        if first == UInt8(ascii: "{") || (first != UInt8(ascii: "<") && contentType?.lowercased().contains("json") == true) {
            feed = try JSONFeedParser.parse(body, baseURL: baseURL)
        } else {
            feed = try XMLFeedParser.parse(body, baseURL: baseURL)
        }
        Log.parse.debug("Parsed \(feed.format.rawValue, privacy: .public) feed with \(feed.items.count) items from \(baseURL.absoluteString, privacy: .public)")
        return feed
    }

    /// Feeds sometimes start with a blank line before `<?xml`, which XML forbids. UTF-16 input is left alone.
    static func trimmingLeadingBOMAndWhitespace(_ data: Data) -> Data {
        var start = data.startIndex
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { start += 3 }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return data }
        while start < data.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(data[start]) { start += 1 }
        return data[start...]
    }
}

// MARK: - Shared item assembly

/// Raw item fields collected while parsing, turned into a `ParsedItem` once the feed's site URL is known.
struct ItemDraft {
    var guid: String?
    var guidIsPermaLink = true
    var atomID: String?
    var title: String?
    var titleType = TextType.html
    var link: String?
    var linkBase: URL?
    var linkScore = -1
    var summary: String?
    var summaryType = TextType.html
    var content: String?
    var contentType = TextType.html
    var published: String?
    var updated: String?
    var author: String?

    func makeItem(siteURL: URL?, feedURL: URL, fallbackAuthor: String?) -> ParsedItem {
        let summaryText = summary.map { $0.convert(summaryType) }.flatMap(nonEmpty)
            ?? content.map { $0.convert(contentType) }.flatMap(nonEmpty)

        var title = title.map { $0.convert(titleType, isTitle: true) }.flatMap(nonEmpty)
        var summary = summaryText.map { HTMLText.truncate($0, maxLength: FeedItem.summaryLimit) }
        if title == nil, let summaryText {
            // Untitled posts (micro-blogs, toots): lead with the text itself.
            title = HTMLText.truncate(summaryText, maxLength: 140)
            if summaryText.count <= 140 { summary = nil }
        }

        var linkString = link?.trimmingCharacters(in: .whitespacesAndNewlines)
        if linkString?.isEmpty ?? true, guidIsPermaLink, let guid, guid.lowercased().hasPrefix("http") {
            linkString = guid
        }
        let url = linkString.flatMap { resolveWebURL($0, base: linkBase ?? siteURL ?? feedURL, fallback: feedURL) }

        let publishedAt = [published, updated].lazy.compactMap { $0.flatMap(DateParsing.date(from:)) }.first

        return ParsedItem(
            guid: guid.flatMap(nonEmpty),
            atomID: atomID.flatMap(nonEmpty),
            title: title ?? "Untitled",
            url: url,
            summary: summary,
            author: (author.map(cleanAuthor).flatMap(nonEmpty)) ?? fallbackAuthor,
            publishedAt: publishedAt
        )
    }

    /// RSS `<author>` is `email (Name)`; keep the name when present.
    private func cleanAuthor(_ raw: String) -> String {
        let text = HTMLText.collapseWhitespace(HTMLText.decodeEntities(raw))
        if let open = text.firstIndex(of: "("), text.hasSuffix(")"), text[..<open].contains("@") {
            let name = text[text.index(after: open)..<text.index(before: text.endIndex)]
            return name.trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}

enum TextType {
    case text, html, xhtml

    /// Interprets an Atom `type` attribute (or MIME type) the way feed readers do.
    init(atomType: String?) {
        switch atomType?.lowercased() {
        case "html", "text/html": self = .html
        case "xhtml", "application/xhtml+xml": self = .xhtml
        default: self = .text
        }
    }
}

extension String {
    func convert(_ type: TextType, isTitle: Bool = false) -> String {
        switch type {
        case .html: HTMLText.plainText(self, stripsEscapedMarkup: !isTitle)
        case .text, .xhtml: HTMLText.collapseWhitespace(self)
        }
    }
}

func nonEmpty(_ string: String) -> String? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// Resolves `string` against `base` and accepts only http(s) results, so feeds can't plant
/// `file:` or `javascript:` links that the app would later open.
func resolveWebURL(_ string: String, base: URL?, fallback: URL? = nil) -> URL? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    for candidateBase in [base, fallback] {
        guard let url = URL(string: trimmed, relativeTo: candidateBase)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host() != nil else {
            continue
        }
        return url
    }
    return nil
}

// MARK: - JSON Feed

enum JSONFeedParser {
    static func parse(_ data: Data, baseURL: URL) throws -> ParsedFeed {
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            throw FeedParserError.malformed("invalid JSON")
        }
        guard document.version?.lowercased().contains("jsonfeed.org/version/") == true || document.items != nil else {
            throw FeedParserError.notAFeed
        }

        let siteURL = document.homePageURL.flatMap { resolveWebURL($0, base: baseURL) }
        let feedAuthor = (document.authors?.elements.first ?? document.author)?.name.flatMap(nonEmpty)
        let items = (document.items?.elements ?? []).map { item in
            var draft = ItemDraft()
            draft.guid = item.id?.value
            draft.guidIsPermaLink = false
            // JSON Feed text fields are plain text; entities are still decoded because many generators emit them.
            draft.title = item.title.map(HTMLText.decodeEntities)
            draft.titleType = .text
            draft.link = item.url ?? item.externalURL
            draft.summary = (item.summary ?? item.contentText).map(HTMLText.decodeEntities)
            draft.summaryType = .text
            draft.content = item.contentHTML
            draft.contentType = .html
            draft.published = item.datePublished
            draft.updated = item.dateModified
            draft.author = (item.authors?.elements.first ?? item.author)?.name
            return draft.makeItem(siteURL: siteURL, feedURL: baseURL, fallbackAuthor: feedAuthor)
        }
        return ParsedFeed(
            format: .jsonFeed,
            title: document.title.map { HTMLText.collapseWhitespace(HTMLText.decodeEntities($0)) }.flatMap(nonEmpty),
            siteURL: siteURL,
            selfURL: document.feedURL.flatMap { resolveWebURL($0, base: baseURL) },
            ttlMinutes: nil,
            items: items
        )
    }

    // Every field is decoded leniently: a field of the wrong type is treated as missing instead of
    // rejecting the whole feed (or, for items, the whole item).

    struct Document: Decodable {
        var version: String?
        var title: String?
        var homePageURL: String?
        var feedURL: String?
        var items: LossyArray<Item>?
        var author: Author?
        var authors: LossyArray<Author>?

        enum CodingKeys: String, CodingKey {
            case version, title, items, author, authors
            case homePageURL = "home_page_url"
            case feedURL = "feed_url"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = container.lenient(String.self, forKey: .version)
            title = container.lenient(String.self, forKey: .title)
            homePageURL = container.lenient(String.self, forKey: .homePageURL)
            feedURL = container.lenient(String.self, forKey: .feedURL)
            items = container.lenient(LossyArray<Item>.self, forKey: .items)
            author = container.lenient(Author.self, forKey: .author)
            authors = container.lenient(LossyArray<Author>.self, forKey: .authors)
        }
    }

    struct Item: Decodable {
        var id: FlexibleString?
        var url: String?
        var externalURL: String?
        var title: String?
        var contentHTML: String?
        var contentText: String?
        var summary: String?
        var datePublished: String?
        var dateModified: String?
        var author: Author?
        var authors: LossyArray<Author>?

        enum CodingKeys: String, CodingKey {
            case id, url, title, summary, author, authors
            case externalURL = "external_url"
            case contentHTML = "content_html"
            case contentText = "content_text"
            case datePublished = "date_published"
            case dateModified = "date_modified"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = container.lenient(FlexibleString.self, forKey: .id)
            url = container.lenient(String.self, forKey: .url)
            externalURL = container.lenient(String.self, forKey: .externalURL)
            title = container.lenient(String.self, forKey: .title)
            contentHTML = container.lenient(String.self, forKey: .contentHTML)
            contentText = container.lenient(String.self, forKey: .contentText)
            summary = container.lenient(String.self, forKey: .summary)
            datePublished = container.lenient(String.self, forKey: .datePublished)
            dateModified = container.lenient(String.self, forKey: .dateModified)
            author = container.lenient(Author.self, forKey: .author)
            authors = container.lenient(LossyArray<Author>.self, forKey: .authors)
        }
    }

    /// `{"name": …}`, or a bare string, which some generators emit.
    struct Author: Decodable {
        var name: String?

        enum CodingKeys: String, CodingKey {
            case name
        }

        init(from decoder: any Decoder) throws {
            if let name = try? decoder.singleValueContainer().decode(String.self) {
                self.name = name
                return
            }
            name = try decoder.container(keyedBy: CodingKeys.self).lenient(String.self, forKey: .name)
        }
    }

    /// Item ids must be strings, but numbers show up in the wild.
    struct FlexibleString: Decodable {
        var value: String

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                value = string
            } else if let int = try? container.decode(Int.self) {
                value = String(int)
            } else {
                value = String(try container.decode(Double.self))
            }
        }
    }

    /// Decodes the elements that can be decoded and skips the rest.
    struct LossyArray<Element: Decodable>: Decodable {
        var elements: [Element]

        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var elements: [Element] = []
            while !container.isAtEnd {
                if let element = try? container.decode(Element.self) {
                    elements.append(element)
                } else {
                    _ = try? container.decode(Skip.self)
                }
            }
            self.elements = elements
        }

        private struct Skip: Decodable {
            init(from decoder: any Decoder) throws {}
        }
    }
}

private extension KeyedDecodingContainer {
    /// The value for `key`, or `nil` when it's missing, null or of another type.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}
