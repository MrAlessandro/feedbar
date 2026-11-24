import Foundation

/// Normalizes what a user types into the "Add feed" field.
public enum FeedAddress {
    /// Trims, maps `feed:` URLs to http(s), adds `https://` when no scheme is given and accepts
    /// only http(s) URLs with a host.
    public static func url(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = text.lowercased()
        if lowercased.hasPrefix("feed://") {
            text = "https://" + text.dropFirst("feed://".count)
        } else if lowercased.hasPrefix("feed:") {
            text = String(text.dropFirst("feed:".count))
        }
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else {
            return nil
        }
        return url
    }
}
