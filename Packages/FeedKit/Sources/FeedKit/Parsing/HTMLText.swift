import Foundation

/// Lightweight HTML → plain text conversion for titles and summaries.
///
/// Deliberately avoids `NSAttributedString(html:)`, which spins up WebKit and must run on the main thread.
public enum HTMLText {
    /// Strips tags (dropping `<script>`/`<style>` contents and comments), decodes entities and
    /// collapses whitespace.
    ///
    /// - Parameter stripsEscapedMarkup: Some feeds escape their HTML twice, so `&lt;p&gt;` only becomes
    ///   a tag after decoding; when the decoded text looks like markup, it is stripped once more.
    ///   Pass `false` for titles, where an escaped tag is far more likely meant literally
    ///   ("Use &lt;div&gt; sparingly").
    public static func plainText(_ html: String, stripsEscapedMarkup: Bool = true) -> String {
        var text = collapseWhitespace(decodeEntities(stripTags(html)))
        if stripsEscapedMarkup, looksLikeMarkup(text) {
            text = collapseWhitespace(decodeEntities(stripTags(text)))
        }
        return text
    }

    /// `plainText` truncated to `maxLength` characters; `nil` when nothing is left.
    public static func summary(_ html: String, maxLength: Int = FeedItem.summaryLimit) -> String? {
        let text = truncate(plainText(html), maxLength: maxLength)
        return text.isEmpty ? nil : text
    }

    /// Decodes named (HTML 4 set) and numeric character references; unknown references are kept.
    public static func decodeEntities(_ string: String) -> String {
        guard string.contains("&") else { return string }
        let scalars = Array(string.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "&", let (scalar, next) = entity(in: scalars, at: index) {
                output.append(scalar)
                index = next
            } else {
                output.append(scalars[index])
                index += 1
            }
        }
        return String(output)
    }

    /// Replaces runs of whitespace (including newlines and no-break spaces) with a single space and trims.
    ///
    /// Stray C1 control characters, which come from Windows-1252 text mislabeled as Latin-1, are
    /// mapped to the characters they were meant to be (or dropped).
    public static func collapseWhitespace(_ string: String) -> String {
        var output = ""
        output.reserveCapacity(string.utf8.count)
        var pendingSpace = false
        for character in string {
            if character.isWhitespace {
                pendingSpace = !output.isEmpty
                continue
            }
            if let scalar = character.unicodeScalars.first, (0x80...0x9F).contains(scalar.value) {
                let mapped = HTMLEntities.scalar(forCodePoint: scalar.value)
                if (0x80...0x9F).contains(mapped.value) { continue }
                if pendingSpace { output.append(" ") }
                pendingSpace = false
                output.unicodeScalars.append(mapped)
                continue
            }
            if pendingSpace {
                output.append(" ")
                pendingSpace = false
            }
            output.append(character)
        }
        return output
    }

    /// Shortens `string` to at most `maxLength` characters, cutting at a word boundary when one is
    /// reasonably close and appending "…".
    public static func truncate(_ string: String, maxLength: Int) -> String {
        guard maxLength > 1, string.count > maxLength else { return string }
        let limit = maxLength - 1
        var cut = string.index(string.startIndex, offsetBy: limit)
        if !string[cut].isWhitespace,
           let space = string[..<cut].lastIndex(where: \.isWhitespace),
           string.distance(from: string.startIndex, to: space) >= limit * 2 / 3 {
            cut = space
        }
        var head = string[..<cut]
        while let last = head.last, last.isWhitespace || ",;:-–—".contains(last) {
            head.removeLast()
        }
        return String(head) + "…"
    }

    // MARK: - Tags

    static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt", "figcaption", "figure",
        "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "ol", "p", "pre", "section",
        "table", "td", "th", "tr", "ul",
    ]

    static func stripTags(_ html: String) -> String {
        guard html.contains("<") else { return html }
        let scalars = Array(html.unicodeScalars)
        var output = String.UnicodeScalarView()
        output.reserveCapacity(scalars.count)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "<", index + 1 < scalars.count, isTagStart(scalars[index + 1]) else {
                output.append(scalar)
                index += 1
                continue
            }
            if hasPrefix(scalars, at: index, "<!--") {
                index = indexAfter(scalars, from: index + 4, marker: "-->")
                continue
            }
            let tag = scanTag(scalars, at: index)
            if !tag.isClosing, tag.name == "script" || tag.name == "style" {
                index = indexAfterClosingTag(tag.name, in: scalars, from: tag.end)
                output.append(" ")
            } else {
                if blockTags.contains(tag.name) { output.append(" ") }
                index = tag.end
            }
        }
        return String(output)
    }

    private static func isTagStart(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == "!" || scalar == "?" || (scalar.isASCII && scalar.properties.isAlphabetic)
    }

    /// Scans a tag starting at `start` (the `<`); returns its lowercase name and the index after `>`.
    private static func scanTag(_ scalars: [Unicode.Scalar], at start: Int) -> (name: String, isClosing: Bool, end: Int) {
        var index = start + 1
        let isClosing = scalars[index] == "/"
        if isClosing { index += 1 }
        var name = String.UnicodeScalarView()
        while index < scalars.count,
              scalars[index].isASCII,
              scalars[index].properties.isAlphabetic || ("0"..."9").contains(scalars[index]) {
            name.append(scalars[index])
            index += 1
        }
        var quote: Unicode.Scalar?
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if let open = quote {
                if scalar == open { quote = nil }
            } else if scalar == "\"" || scalar == "'" {
                quote = scalar
            } else if scalar == ">" {
                break
            }
        }
        return (String(name).lowercased(), isClosing, index)
    }

    private static func indexAfterClosingTag(_ name: String, in scalars: [Unicode.Scalar], from start: Int) -> Int {
        let marker = Array(("</" + name).unicodeScalars)
        var index = start
        while index + marker.count <= scalars.count {
            if zip(marker, scalars[index...]).allSatisfy({ $0.properties.lowercaseMapping == $1.properties.lowercaseMapping }) {
                return indexAfter(scalars, from: index + marker.count, marker: ">")
            }
            index += 1
        }
        return scalars.count
    }

    private static func hasPrefix(_ scalars: [Unicode.Scalar], at index: Int, _ prefix: String) -> Bool {
        let prefix = Array(prefix.unicodeScalars)
        guard index + prefix.count <= scalars.count else { return false }
        return Array(scalars[index..<(index + prefix.count)]) == prefix
    }

    private static func indexAfter(_ scalars: [Unicode.Scalar], from start: Int, marker: String) -> Int {
        var index = start
        while index < scalars.count {
            if hasPrefix(scalars, at: index, marker) { return index + marker.unicodeScalars.count }
            index += 1
        }
        return scalars.count
    }

    private static let markupHints = ["</", "<p>", "<p ", "<br", "<a ", "<img", "<div", "<span", "<strong", "<em>", "<li"]

    private static func looksLikeMarkup(_ text: String) -> Bool {
        guard text.contains("<") else { return false }
        let lowercased = text.lowercased()
        return markupHints.contains { lowercased.contains($0) }
    }

    // MARK: - Entities

    /// Decodes the reference starting at `start` (an `&`); returns the scalar and the index after `;`.
    private static func entity(in scalars: [Unicode.Scalar], at start: Int) -> (Unicode.Scalar, Int)? {
        let maxLength = 32
        var end = start + 1
        while end < scalars.count, end - start <= maxLength, scalars[end] != ";" {
            let scalar = scalars[end]
            guard scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "#" else {
                return nil
            }
            end += 1
        }
        guard end < scalars.count, scalars[end] == ";", end > start + 1 else { return nil }
        let body = String(String.UnicodeScalarView(scalars[(start + 1)..<end]))
        if body.hasPrefix("#") {
            let digits = body.dropFirst()
            let value: UInt32?
            if digits.first == "x" || digits.first == "X" {
                value = UInt32(digits.dropFirst(), radix: 16)
            } else {
                value = UInt32(digits, radix: 10)
            }
            guard let value else { return nil }
            return (HTMLEntities.scalar(forCodePoint: value), end + 1)
        }
        guard let scalar = HTMLEntities.scalar(named: body) else { return nil }
        return (scalar, end + 1)
    }
}
