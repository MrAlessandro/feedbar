import Foundation

/// SAX parsing of RSS 2.0, RSS 1.0 (RDF) and Atom documents with `XMLParser`.
enum XMLFeedParser {
    static func parse(_ data: Data, baseURL: URL) throws -> ParsedFeed {
        // Hand-written feeds often contain HTML entities (`&nbsp;`) or bare `&`. Those are fatal in
        // XML, except after a DOCTYPE, where libxml2 silently drops unknown entities instead.
        // Rewriting them up front handles both cases.
        let attempt = run(XMLRepair.repairingEntities(in: data) ?? data, baseURL: baseURL)
        if attempt.error == nil, let feed = attempt.feed { return feed }

        if attempt.declaresEntities {
            // Entity expansion can cost minutes of CPU, and real feeds never declare entities.
            throw FeedParserError.malformed("documents that declare XML entities aren't supported")
        }
        guard attempt.rootName != nil else {
            throw FeedParserError.malformed(attempt.errorDescription)
        }
        guard var feed = attempt.feed else { throw FeedParserError.notAFeed }
        guard !feed.items.isEmpty else { throw FeedParserError.malformed(attempt.errorDescription) }
        // Keep the complete items read before the error rather than failing the whole feed.
        Log.parse.error("Partial parse of \(baseURL.absoluteString, privacy: .public) (\(feed.items.count) items): \(attempt.errorDescription, privacy: .public)")
        feed.isPartial = true
        return feed
    }

    private struct Attempt {
        var feed: ParsedFeed?
        var rootName: String?
        var declaresEntities: Bool
        var error: (any Error)?
        var line: Int

        var errorDescription: String {
            guard let error = error as NSError? else { return "unknown error" }
            return "XML error \(error.code) at line \(line)"
        }
    }

    private static func run(_ data: Data, baseURL: URL) -> Attempt {
        let builder = XMLFeedBuilder(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        let succeeded = parser.parse()
        return Attempt(
            feed: builder.parsedFeed(),
            rootName: builder.rootName,
            declaresEntities: builder.declaresEntities,
            error: succeeded ? nil : (parser.parserError ?? FeedParserError.malformed("unknown error")),
            line: parser.lineNumber
        )
    }
}

// MARK: - Builder

private final class XMLFeedBuilder: NSObject, XMLParserDelegate {
    enum Namespace {
        case none, atom, rss1, rdf, dc, content, other
    }

    private struct Element {
        let namespace: Namespace
        let name: String
        /// `xml:base` in effect for this element.
        let base: URL?
    }

    private enum Field {
        case feedTitle, feedLink, ttl, feedAuthorName
        case itemTitle, itemLink, itemGuid, itemAtomID, itemSummary, itemContent
        case itemPublished, itemUpdated, itemCreator, itemRSSAuthor, itemAuthorName
    }

    /// Text being collected for `field`, including the text of descendant elements.
    private struct Capture {
        let depth: Int
        let field: Field
        var text = ""
    }

    private let baseURL: URL
    private(set) var format: ParsedFeed.Format?
    private(set) var rootName: String?
    private(set) var declaresEntities = false
    private var atomWithoutNamespace = false
    private var rssDefaultNamespace: String?
    private var namespaceCache: [String: Namespace] = [:]

    private var feedTitle: String?
    private var feedTitleType = TextType.html
    private var siteLink: String?
    private var siteLinkBase: URL?
    private var selfLink: String?
    private var selfLinkBase: URL?
    private var ttl: Int?
    private var feedAuthor: String?

    private var drafts: [ItemDraft] = []
    private var current: ItemDraft?
    private var itemDepth: Int?
    private var stack: [Element] = []
    private var capture: Capture?

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    func parsedFeed() -> ParsedFeed? {
        guard let format else { return nil }
        let siteURL = siteLink.flatMap { resolveWebURL($0, base: siteLinkBase ?? baseURL) }
        let author = feedAuthor.flatMap(nonEmpty)
        return ParsedFeed(
            format: format,
            title: feedTitle.map { $0.convert(feedTitleType, isTitle: true) }.flatMap(nonEmpty),
            siteURL: siteURL,
            selfURL: selfLink.flatMap { resolveWebURL($0, base: selfLinkBase ?? baseURL) },
            ttlMinutes: ttl,
            items: drafts.map { $0.makeItem(siteURL: siteURL, feedURL: baseURL, fallbackAuthor: author) }
        )
    }

    // MARK: XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes: [String: String] = [:]
    ) {
        let namespace = classify(namespaceURI)
        let parent = stack.last
        let base = xmlBase(attributes, inherited: parent?.base)
        stack.append(Element(namespace: namespace, name: elementName, base: base))

        if capture != nil {
            // Inline XHTML (or unescaped HTML) inside a text field: keep words apart at block boundaries.
            if HTMLText.blockTags.contains(elementName.lowercased()) { capture?.text.append(" ") }
            return
        }
        guard let parent else {
            startRoot(elementName, namespaceURI: namespaceURI, namespace: namespace, parser: parser)
            return
        }
        switch format {
        case .rss2, .rss1:
            startRSSElement(elementName, namespace: namespace, attributes: attributes, parent: parent)
        case .atom:
            startAtomElement(elementName, namespace: namespace, attributes: attributes, parent: parent, base: base)
        case .jsonFeed, nil:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if let capture, capture.depth == stack.count {
            finish(capture, element: stack.last)
            self.capture = nil
        }
        if let itemDepth, itemDepth == stack.count, let current {
            drafts.append(current)
            self.current = nil
            self.itemDepth = nil
        }
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        capture?.text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard capture != nil else { return }
        capture?.text.append(String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        declaresEntities = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        declaresEntities = true
        parser.abortParsing()
    }

    // MARK: Structure

    private func startRoot(_ name: String, namespaceURI: String?, namespace: Namespace, parser: XMLParser) {
        rootName = name
        switch (name.lowercased(), namespace) {
        case ("rss", _):
            format = .rss2
            // A default namespace on <rss> (rare) applies to all core elements.
            if let namespaceURI, !namespaceURI.isEmpty {
                rssDefaultNamespace = Self.normalize(namespaceURI)
                namespaceCache.removeAll()
            }
        case ("rdf", .rdf):
            format = .rss1
        case ("feed", .atom):
            format = .atom
        case ("feed", .none):
            format = .atom
            atomWithoutNamespace = true
        default:
            parser.abortParsing()
        }
    }

    /// Whether `namespace` holds the format's own vocabulary (title, link, item, entry…).
    private func isCore(_ namespace: Namespace) -> Bool {
        switch format {
        case .rss2: namespace == .none
        case .rss1: namespace == .rss1 || namespace == .none
        case .atom: namespace == .atom || (atomWithoutNamespace && namespace == .none)
        case .jsonFeed, nil: false
        }
    }

    private func startRSSElement(_ name: String, namespace: Namespace, attributes: [String: String], parent: Element) {
        let core = isCore(namespace)
        let parentIsCore = isCore(parent.namespace)

        if current != nil {
            guard parentIsCore, parent.name == "item" else { return }
            switch (namespace, name) {
            case (_, "title") where core: begin(.itemTitle)
            case (_, "link") where core: begin(.itemLink)
            case (_, "guid") where core:
                current?.guidIsPermaLink = attributes["isPermaLink"]?.lowercased() != "false"
                begin(.itemGuid)
            case (_, "description") where core: begin(.itemSummary)
            case (.content, "encoded"): begin(.itemContent)
            case (_, "pubDate") where core: begin(.itemPublished)
            case (.dc, "date"), (.atom, "published"), (.atom, "updated"): begin(.itemUpdated)
            case (.dc, "creator"): begin(.itemCreator)
            case (_, "author") where core: begin(.itemRSSAuthor)
            case (.atom, "id"): begin(.itemAtomID)
            default: break
            }
            return
        }

        // <item> lives in <channel> (RSS 2.0) or next to it under <rdf:RDF> (RSS 1.0).
        if core, name == "item", parentIsCore || parent.namespace == .rdf, stack.count <= 3 {
            current = ItemDraft()
            itemDepth = stack.count
            if format == .rss1, let about = Self.rdfAbout(attributes) { current?.guid = about }
            return
        }

        guard parentIsCore, parent.name == "channel" else { return }
        switch (namespace, name) {
        case (_, "title") where core: begin(.feedTitle)
        case (_, "link") where core: begin(.feedLink)
        case (_, "ttl") where core: begin(.ttl)
        case (.atom, "link") where attributes["rel"]?.lowercased() == "self":
            selfLink = attributes["href"]
            selfLinkBase = stack.last?.base
        default: break
        }
    }

    private func startAtomElement(_ name: String, namespace: Namespace, attributes: [String: String], parent: Element, base: URL?) {
        guard isCore(parent.namespace) else { return }
        let core = isCore(namespace)

        switch parent.name {
        case "feed" where current == nil && core:
            switch name {
            case "title":
                feedTitleType = Self.atomTextType(attributes)
                begin(.feedTitle)
            case "link":
                guard let href = attributes["href"] else { return }
                switch attributes["rel"]?.lowercased() ?? "alternate" {
                case "alternate" where siteLink == nil:
                    siteLink = href
                    siteLinkBase = base
                case "self":
                    selfLink = href
                    selfLinkBase = base
                default:
                    break
                }
            case "entry":
                current = ItemDraft()
                itemDepth = stack.count
            default:
                break
            }

        case "entry" where current != nil:
            if namespace == .dc, name == "creator" {
                begin(.itemCreator)
                return
            }
            guard core else { return }
            switch name {
            case "id":
                begin(.itemAtomID)
            case "title":
                current?.titleType = Self.atomTextType(attributes)
                begin(.itemTitle)
            case "link":
                guard let href = attributes["href"],
                      (attributes["rel"]?.lowercased() ?? "alternate") == "alternate" else { return }
                // Prefer the HTML alternate when an entry lists several.
                let type = attributes["type"]?.lowercased()
                let score = type == nil || type == "text/html" ? 2 : (type?.contains("html") == true ? 1 : 0)
                if score > current?.linkScore ?? 0 {
                    current?.link = href
                    current?.linkBase = base
                    current?.linkScore = score
                }
            case "summary":
                current?.summaryType = Self.atomTextType(attributes)
                begin(.itemSummary)
            case "content" where attributes["src"] == nil:
                current?.contentType = Self.atomTextType(attributes)
                begin(.itemContent)
            case "published", "issued", "created":
                begin(.itemPublished)
            case "updated", "modified":
                begin(.itemUpdated)
            default:
                break
            }

        case "author" where core && name == "name" && stack.count >= 3:
            switch stack[stack.count - 3].name {
            case "entry" where current != nil: begin(.itemAuthorName)
            case "feed" where current == nil: begin(.feedAuthorName)
            default: break
            }

        default:
            break
        }
    }

    private func begin(_ field: Field) {
        capture = Capture(depth: stack.count, field: field)
    }

    private func finish(_ capture: Capture, element: Element?) {
        let text = capture.text
        switch capture.field {
        case .feedTitle:
            feedTitle = text
        case .feedLink:
            if siteLink == nil, let link = nonEmpty(text) {
                siteLink = link
                siteLinkBase = element?.base
            }
        case .ttl:
            ttl = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .feedAuthorName:
            feedAuthor = feedAuthor ?? text
        case .itemTitle:
            current?.title = text
        case .itemLink:
            if current?.link.flatMap(nonEmpty) == nil {
                current?.link = text
                current?.linkBase = element?.base
            }
        case .itemGuid:
            current?.guid = text
        case .itemAtomID:
            current?.atomID = text
        case .itemSummary:
            current?.summary = text
        case .itemContent:
            current?.content = text
        case .itemPublished:
            current?.published = text
        case .itemUpdated:
            if current?.updated == nil { current?.updated = text }
        case .itemCreator:
            current?.author = text
        case .itemRSSAuthor, .itemAuthorName:
            if current?.author == nil { current?.author = text }
        }
    }

    // MARK: Helpers

    private func classify(_ uri: String?) -> Namespace {
        guard let uri, !uri.isEmpty else { return .none }
        if let cached = namespaceCache[uri] { return cached }
        let normalized = Self.normalize(uri)
        let namespace: Namespace
        if normalized == rssDefaultNamespace {
            namespace = .none
        } else {
            switch normalized {
            case "www.w3.org/2005/atom", "purl.org/atom/ns": namespace = .atom
            case "purl.org/rss/1.0", "my.netscape.com/rdf/simple/0.9": namespace = .rss1
            case "www.w3.org/1999/02/22-rdf-syntax-ns": namespace = .rdf
            case "purl.org/dc/elements/1.1": namespace = .dc
            case "purl.org/rss/1.0/modules/content": namespace = .content
            default: namespace = .other
            }
        }
        namespaceCache[uri] = namespace
        return namespace
    }

    /// Namespace URIs are matched loosely: scheme, case and trailing `/` or `#` are ignored.
    private static func normalize(_ uri: String) -> String {
        var value = uri.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["http://", "https://"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
            break
        }
        while value.hasSuffix("/") || value.hasSuffix("#") { value.removeLast() }
        return value
    }

    private func xmlBase(_ attributes: [String: String], inherited: URL?) -> URL? {
        guard let value = attributes["xml:base"] else { return inherited }
        return URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: inherited ?? baseURL)?.absoluteURL
            ?? inherited
    }

    private static func atomTextType(_ attributes: [String: String]) -> TextType {
        if attributes["mode"]?.lowercased() == "escaped" { return .html } // Atom 0.3
        return TextType(atomType: attributes["type"])
    }

    private static func rdfAbout(_ attributes: [String: String]) -> String? {
        attributes.first { key, _ in key == "about" || key.hasSuffix(":about") }?.value
    }
}

// MARK: - Repair

/// Byte-level fix-ups for common XML mistakes in feeds. Only applied after a failed parse.
enum XMLRepair {
    /// Rewrites HTML named entities as numeric references and escapes stray `&`, leaving CDATA
    /// sections and comments untouched. Returns `nil` when nothing changed or the input is UTF-16.
    static func repairingEntities(in data: Data) -> Data? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return nil }
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + 256)
        var changed = false
        var index = 0

        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"), let end = protectedSectionEnd(bytes, at: index) {
                output.append(contentsOf: bytes[index..<end])
                index = end
                continue
            }
            if bytes[index] == UInt8(ascii: "&") {
                switch reference(in: bytes, at: index) {
                case .valid(let end):
                    output.append(contentsOf: bytes[index..<end])
                    index = end
                case .named(let name, let end):
                    if let value = HTMLEntities.table[name] {
                        output.append(contentsOf: Array("&#\(value);".utf8))
                    } else {
                        output.append(contentsOf: Array("&amp;".utf8))
                        output.append(contentsOf: bytes[(index + 1)..<end])
                    }
                    changed = true
                    index = end
                case .invalid:
                    output.append(contentsOf: Array("&amp;".utf8))
                    changed = true
                    index += 1
                }
                continue
            }
            output.append(bytes[index])
            index += 1
        }
        return changed ? Data(output) : nil
    }

    private enum Reference {
        /// A numeric reference or one of the five XML entities.
        case valid(end: Int)
        /// A named reference XML doesn't know.
        case named(String, end: Int)
        case invalid
    }

    private static let xmlEntities: Set<String> = ["amp", "lt", "gt", "quot", "apos"]

    private static func reference(in bytes: [UInt8], at start: Int) -> Reference {
        var index = start + 1
        let isNumeric = index < bytes.count && bytes[index] == UInt8(ascii: "#")
        if isNumeric { index += 1 }
        let isHex = isNumeric && index < bytes.count && (bytes[index] | 0x20) == UInt8(ascii: "x")
        if isHex { index += 1 }
        let bodyStart = index
        while index < bytes.count, index - start <= 32 {
            let byte = bytes[index]
            let isDigit = (48...57).contains(byte)
            let isLetter = (65...90).contains(byte) || (97...122).contains(byte)
            let isHexLetter = (65...70).contains(byte) || (97...102).contains(byte)
            let allowed = isNumeric ? (isDigit || (isHex && isHexLetter)) : (isDigit || isLetter)
            guard allowed else { break }
            index += 1
        }
        guard index > bodyStart, index < bytes.count, bytes[index] == UInt8(ascii: ";") else { return .invalid }
        let end = index + 1
        if isNumeric { return .valid(end: end) }
        let name = String(decoding: bytes[bodyStart..<index], as: UTF8.self)
        return xmlEntities.contains(name) ? .valid(end: end) : .named(name, end: end)
    }

    /// End of the CDATA section or comment starting at `index`, if one starts there.
    private static func protectedSectionEnd(_ bytes: [UInt8], at index: Int) -> Int? {
        for (open, close) in [("<![CDATA[", "]]>"), ("<!--", "-->")] where hasPrefix(bytes, at: index, open) {
            return indexAfter(bytes, from: index + open.utf8.count, marker: close)
        }
        return nil
    }

    private static func hasPrefix(_ bytes: [UInt8], at index: Int, _ prefix: String) -> Bool {
        let prefix = Array(prefix.utf8)
        guard index + prefix.count <= bytes.count else { return false }
        return bytes[index..<(index + prefix.count)].elementsEqual(prefix)
    }

    private static func indexAfter(_ bytes: [UInt8], from start: Int, marker: String) -> Int {
        var index = start
        while index < bytes.count {
            if hasPrefix(bytes, at: index, marker) { return index + marker.utf8.count }
            index += 1
        }
        return bytes.count
    }
}
