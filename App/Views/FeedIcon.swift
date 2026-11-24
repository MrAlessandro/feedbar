import AppKit
import SwiftUI

/// A feed's site icon, or a generic feed symbol while it has none.
struct FeedIcon: View {
    let image: NSImage?
    var size: CGFloat = 14

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
            } else {
                Image(systemName: "dot.radiowaves.up.forward")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(size * 0.1)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
