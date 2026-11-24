import Foundation

/// Parses the date formats found in feeds and HTTP headers.
///
/// Inputs are first normalized into one canonical layout per family (RFC 822/1123 or ISO 8601),
/// then parsed by a cached `en_US_POSIX` formatter. Normalizing up front lets a single strict
/// pattern accept the many variants seen in the wild (missing weekday or seconds, two-digit
/// years, named zones, offsets with or without a colon, any number of fractional digits).
public enum DateParsing {
    /// Returns `nil` for anything unparseable.
    public static func date(from string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if looksLikeISO8601(trimmed) {
            return iso8601(trimmed) ?? rfc822(trimmed)
        }
        return rfc822(trimmed) ?? iso8601(trimmed)
    }

    // MARK: - RFC 822 / 1123

    /// e.g. `Tue, 05 Nov 2024 09:05:00 GMT`, `5 Nov 24 09:05 -0800`, `Tuesday, 05 November 2024 09:05:00 PST`.
    static func rfc822(_ string: String) -> Date? {
        var tokens = string
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map(String.init)
        if let first = tokens.first, first.allSatisfy(\.isLetter) {
            tokens.removeFirst() // weekday; often wrong in feeds, so it's ignored rather than validated
        }
        guard tokens.count >= 4,
              let day = Int(tokens[0]), (1...31).contains(day),
              let month = monthAbbreviation(tokens[1]),
              let year = fullYear(tokens[2]),
              let time = time(tokens[3]) else {
            return nil
        }
        let offset = tokens.dropFirst(4).lazy.compactMap(zoneOffset).first ?? 0
        let canonical = "\(pad(day, 2)) \(month) \(pad(year, 4)) \(pad(time.hour, 2)):\(pad(time.minute, 2)):\(pad(time.second, 2)) \(offsetString(offset, colon: false))"
        return rfc822Formatter.date(from: canonical)
    }

    private static let rfc822Formatter = makeFormatter("dd MMM yyyy HH:mm:ss Z")

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func monthAbbreviation(_ token: String) -> String? {
        let prefix = token.prefix(3).lowercased()
        guard token.count >= 3, token.allSatisfy(\.isLetter), months.contains(prefix) else { return nil }
        return prefix.prefix(1).uppercased() + prefix.dropFirst()
    }

    private static func fullYear(_ token: String) -> Int? {
        guard token.allSatisfy(\.isASCII), let value = Int(token) else { return nil }
        switch token.count {
        case 4: return value
        case 2: return value < 50 ? 2000 + value : 1900 + value // RFC 2822 §4.3
        case 3: return 1900 + value
        default: return nil
        }
    }

    private static func time(_ token: String) -> (hour: Int, minute: Int, second: Int)? {
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let hour = Int(parts[0]), (0...23).contains(hour),
              let minute = Int(parts[1]), (0...59).contains(minute) else {
            return nil
        }
        var second = 0
        if parts.count == 3 {
            // Drop fractional seconds ("09:05:00.000").
            guard let value = Int(parts[2].prefix { $0.isNumber }), (0...60).contains(value) else { return nil }
            second = min(value, 59)
        }
        return (hour, minute, second)
    }

    /// Minutes east of GMT. Each abbreviation names one fixed offset (CEST is always +2), unlike
    /// `TimeZone(abbreviation:)`, which maps to a region and applies today's daylight saving.
    /// Ambiguous abbreviations (IST) are left out; unknown names are read as GMT.
    private static let namedZones: [String: Int] = [
        "GMT": 0, "UT": 0, "UTC": 0, "Z": 0, "WET": 0,
        "EST": -300, "EDT": -240, "CST": -360, "CDT": -300, "MST": -420, "MDT": -360, "PST": -480, "PDT": -420,
        "AKST": -540, "AKDT": -480, "HST": -600, "AST": -240, "ADT": -180, "NST": -210, "NDT": -150,
        "WEST": 60, "BST": 60, "CET": 60, "CEST": 120, "MET": 60, "MEST": 120, "EET": 120, "EEST": 180, "MSK": 180,
        "SGT": 480, "HKT": 480, "AWST": 480, "JST": 540, "KST": 540,
        "ACST": 570, "ACDT": 630, "AEST": 600, "AEDT": 660, "NZST": 720, "NZDT": 780,
    ]

    /// Seconds east of GMT for `+hhmm`, `+hh:mm`, `+hh`, `GMT+hhmm` or a zone name.
    private static func zoneOffset(_ token: String) -> Int? {
        var zone = token.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        if let minutes = namedZones[zone] { return minutes * 60 }
        for prefix in ["GMT", "UTC", "UT"] where zone.hasPrefix(prefix + "+") || zone.hasPrefix(prefix + "-") {
            zone.removeFirst(prefix.count)
            break
        }
        if let sign = zone.first, sign == "+" || sign == "-" {
            let digits = zone.dropFirst().filter { $0 != ":" }
            guard digits.allSatisfy(\.isNumber), [2, 4].contains(digits.count),
                  let hours = Int(digits.prefix(2)), hours <= 14 else {
                return nil
            }
            let minutes = Int(digits.dropFirst(2)) ?? 0
            guard minutes < 60 else { return nil }
            return (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
        }
        return nil
    }

    // MARK: - ISO 8601 / RFC 3339

    private static func looksLikeISO8601(_ string: String) -> Bool {
        let utf8 = Array(string.utf8.prefix(5))
        return utf8.count == 5 && utf8[0..<4].allSatisfy { (48...57).contains($0) } && utf8[4] == UInt8(ascii: "-")
    }

    /// `yyyy-MM-dd[(T| )HH:mm[:ss[.fff…]]][ ][Z | ±hh[:mm] | ±hhmm]`; no zone means UTC.
    static func iso8601(_ string: String) -> Date? {
        var scanner = ByteScanner(string)
        guard let year = scanner.number(digits: 4), scanner.consume("-"),
              let month = scanner.number(digits: 2), scanner.consume("-"),
              let day = scanner.number(digits: 2) else {
            return nil
        }
        var hour = 0, minute = 0, second = 0, millis = 0, offset = 0
        if scanner.consume("T") || scanner.consume("t") || scanner.consume(" ") {
            guard let h = scanner.number(digits: 2), scanner.consume(":"),
                  let m = scanner.number(digits: 2) else {
                return nil
            }
            hour = h
            minute = m
            if scanner.consume(":") {
                guard let s = scanner.number(digits: 2) else { return nil }
                second = min(s, 59)
                if scanner.consume(".") || scanner.consume(",") {
                    let fraction = scanner.digitRun()
                    guard !fraction.isEmpty else { return nil }
                    millis = Int(String(fraction.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
                }
            }
            scanner.skipSpaces() // "2024-11-05 09:05:00 +0200", common in PHP-generated feeds
            if scanner.consume("Z") || scanner.consume("z") {
                offset = 0
            } else if let sign = scanner.sign() {
                guard let hours = scanner.number(digits: 2) else { return nil }
                _ = scanner.consume(":")
                let minutes = scanner.number(digits: 2) ?? 0
                offset = sign * (hours * 3600 + minutes * 60)
            }
        }
        guard scanner.isAtEndIgnoringWhitespace else { return nil }
        let canonical = "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2)).\(pad(millis, 3))\(offsetString(offset, colon: true))"
        return iso8601Formatter.date(from: canonical)
    }

    private static let iso8601Formatter = makeFormatter("yyyy-MM-dd'T'HH:mm:ss.SSSxxx")

    // MARK: - Helpers

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        formatter.dateFormat = format
        return formatter
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
    }

    private static func offsetString(_ seconds: Int, colon: Bool) -> String {
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        return sign + pad(minutes / 60, 2) + (colon ? ":" : "") + pad(minutes % 60, 2)
    }
}

/// Minimal forward-only scanner over ASCII bytes.
private struct ByteScanner {
    private let bytes: [UInt8]
    private var index = 0

    init(_ string: String) {
        bytes = Array(string.utf8)
    }

    mutating func consume(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue, index < bytes.count, bytes[index] == ascii else { return false }
        index += 1
        return true
    }

    mutating func number(digits count: Int) -> Int? {
        guard index + count <= bytes.count else { return nil }
        var value = 0
        for byte in bytes[index..<(index + count)] {
            guard (48...57).contains(byte) else { return nil }
            value = value * 10 + Int(byte - 48)
        }
        index += count
        return value
    }

    mutating func digitRun() -> String {
        let start = index
        while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    mutating func skipSpaces() {
        while index < bytes.count, bytes[index] == 32 { index += 1 }
    }

    mutating func sign() -> Int? {
        if consume("+") { return 1 }
        if consume("-") { return -1 }
        return nil
    }

    var isAtEndIgnoringWhitespace: Bool {
        bytes[index...].allSatisfy { $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }
    }
}
