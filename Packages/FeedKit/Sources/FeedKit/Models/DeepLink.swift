import Foundation

/// `feedbar://` URLs used by widgets to hand actions to the app.
public enum DeepLink: Equatable, Sendable {
    /// `feedbar://open?item=<percent-encoded item id>`: mark read and open in the browser.
    case openItem(FeedItem.ID)
    /// `feedbar://app`: bring up FeedBar's UI.
    case app

    public static let scheme = "feedbar"

    public var url: URL {
        switch self {
        case .openItem(let id):
            let encoded = id.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? ""
            return URL(string: "\(Self.scheme)://open?item=\(encoded)")!
        case .app:
            return URL(string: "\(Self.scheme)://app")!
        }
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch components.host?.lowercased() {
        case "open":
            guard let encoded = components.percentEncodedQueryItems?.first(where: { $0.name == "item" })?.value,
                  let id = encoded.removingPercentEncoding,
                  !id.isEmpty else {
                return nil
            }
            self = .openItem(id)
        case "app":
            self = .app
        default:
            return nil
        }
    }

    /// RFC 3986 unreserved characters; everything else in an item id is percent-encoded.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
}
