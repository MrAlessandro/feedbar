import Foundation

/// A `<link>` element from the head of an HTML page.
public struct HTMLLink: Sendable, Hashable {
    /// Lowercased tokens of the `rel` attribute, e.g. `["alternate"]` or `["shortcut", "icon"]`.
    public var rel: Set<String>
    /// Lowercased MIME type, if given.
    public var type: String?
    /// Absolute http(s) URL.
    public var url: URL
    public var title: String?
    /// Lowercased `sizes` attribute, e.g. `"32x32"` or `"any"`.
    public var sizes: String?
}

/// Reads `<link>` elements from HTML without a full HTML parser (pages are rarely valid XML).
enum HTMLLinks {
    /// Only the head is scanned, and only this much of it.
    static let scanLimit = 512 * 1024

    /// The page's `<link>` elements in document order, resolved against `<base href>` or `baseURL`.
    /// Scanning stops at `</head>` or `<body>`; comments, scripts and styles are skipped.
    static func links(in data: Data, baseURL: URL) -> [HTMLLink] {
        let bytes = [UInt8](data.prefix(scanLimit))
        var base = baseURL
        var links: [HTMLLink] = []
        var index = 0

        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "<") else {
                index += 1
                continue
            }
            if hasPrefix(bytes, at: index, "<!--") {
                index = indexAfter(bytes, from: index + 4, marker: "-->")
            } else if let name = tagName(bytes, at: index) {
                switch name {
                case "script", "style":
                    index = indexAfter(bytes, from: index, marker: "</\(name)")
                case "body", "/head":
                    return links
                case "base":
                    let (attributes, end) = attributesOfTag(bytes, from: index + 1 + name.utf8.count)
                    if let href = attributes["href"], let url = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                        base = url
                    }
                    index = end
                case "link":
                    let (attributes, end) = attributesOfTag(bytes, from: index + 1 + name.utf8.count)
                    if let href = attributes["href"], let url = resolveWebURL(href, base: base) {
                        links.append(HTMLLink(
                            rel: Set((attributes["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)),
                            type: attributes["type"].map { $0.lowercased().trimmingCharacters(in: .whitespaces) },
                            url: url,
                            title: attributes["title"].flatMap { nonEmpty(HTMLText.collapseWhitespace($0)) },
                            sizes: attributes["sizes"]?.lowercased()
                        ))
                    }
                    index = end
                default:
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return links
    }

    /// The lowercased name of the tag starting at `index` (`/head` for a closing tag), if it is one.
    private static func tagName(_ bytes: [UInt8], at index: Int) -> String? {
        var end = index + 1
        if end < bytes.count, bytes[end] == UInt8(ascii: "/") { end += 1 }
        while end < bytes.count, isLetter(bytes[end]) { end += 1 }
        guard end > index + 1, end - index <= 8 else { return nil }
        // The name must end the tag name: "<link " or "<link>", not "<linkage".
        if end < bytes.count, !(isSpace(bytes[end]) || bytes[end] == UInt8(ascii: ">") || bytes[end] == UInt8(ascii: "/")) {
            return nil
        }
        return String(decoding: bytes[(index + 1)..<end], as: UTF8.self).lowercased()
    }

    /// Parses `name="value"`, `name='value'`, `name=value` and bare `name` up to the closing `>`.
    private static func attributesOfTag(_ bytes: [UInt8], from start: Int) -> ([String: String], end: Int) {
        var attributes: [String: String] = [:]
        var index = start
        while index < bytes.count {
            while index < bytes.count, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { index += 1 }
            guard index < bytes.count, bytes[index] != UInt8(ascii: ">") else { break }

            let nameStart = index
            while index < bytes.count, !isSpace(bytes[index]), ![UInt8(ascii: "="), UInt8(ascii: ">"), UInt8(ascii: "/")].contains(bytes[index]) {
                index += 1
            }
            let name = String(decoding: bytes[nameStart..<index], as: UTF8.self).lowercased()
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }

            var value = ""
            if index < bytes.count, bytes[index] == UInt8(ascii: "=") {
                index += 1
                while index < bytes.count, isSpace(bytes[index]) { index += 1 }
                if index < bytes.count, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") {
                    let quote = bytes[index]
                    let valueStart = index + 1
                    index = valueStart
                    while index < bytes.count, bytes[index] != quote { index += 1 }
                    value = String(decoding: bytes[valueStart..<min(index, bytes.count)], as: UTF8.self)
                    index += 1
                } else {
                    let valueStart = index
                    while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { index += 1 }
                    value = String(decoding: bytes[valueStart..<index], as: UTF8.self)
                }
            }
            if !name.isEmpty, attributes[name] == nil {
                attributes[name] = HTMLText.decodeEntities(value)
            }
        }
        return (attributes, min(index + 1, bytes.count))
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13 || byte == 12
    }

    private static func hasPrefix(_ bytes: [UInt8], at index: Int, _ prefix: String) -> Bool {
        let prefix = Array(prefix.utf8)
        guard index + prefix.count <= bytes.count else { return false }
        return zip(bytes[index..<(index + prefix.count)], prefix).allSatisfy { ($0 | 0x20) == ($1 | 0x20) }
    }

    /// Index after the next case-insensitive `marker` (after its closing `>` for a tag), or the end.
    private static func indexAfter(_ bytes: [UInt8], from start: Int, marker: String) -> Int {
        var index = start
        while index < bytes.count {
            if hasPrefix(bytes, at: index, marker) {
                var end = index + marker.utf8.count
                if marker.hasPrefix("</") {
                    while end < bytes.count, bytes[end] != UInt8(ascii: ">") { end += 1 }
                    end += 1
                }
                return min(end, bytes.count)
            }
            index += 1
        }
        return bytes.count
    }
}
