import AppKit
import SwiftUI

/// The chrome drawn at the caret, as SwiftUI views for a window of the app's own, such as a feature tour. Each one draws
/// with the same view the overlay uses, so it looks exactly like the real thing.
@MainActor
public enum ChromeSample {
    public static func badge(_ badge: Badge) -> some View {
        Sample(make: BadgeView.init) { view in
            view.configure(badge)
            return view.preferredSize
        }
        .chromeShadow()
    }

    public static func fixPreview(_ preview: FixPreview, keys: [String], fontSize: CGFloat) -> some View {
        Sample(make: FixPreviewView.init) { view in
            view.configure(preview, keys: keys, font: .systemFont(ofSize: fontSize), direction: .leftToRight)
            return view.preferredSize
        }
        .chromeShadow()
    }

    public static func emojiStrip(_ choices: [EmojiChoice], selected: Int, query: String, key: String) -> some View {
        Sample(make: EmojiStripView.init) { view in
            view.configure(choices, selected: selected, query: query, key: key, direction: .leftToRight) { _ in }
            return view.preferredSize
        }
        .chromeShadow()
    }

    /// Fills the space it is given, as a word's bounds.
    public static func mark(_ style: MarkStyle) -> some View {
        Sample(make: MarkView.init) { view in
            view.style = style
            return nil
        }
    }
}

private struct Sample<View: ChromeView>: NSViewRepresentable {
    let make: (NSRect) -> View
    /// Configures the view and returns its size, or nil to fill the proposed size.
    let configure: (View) -> CGSize?

    func makeNSView(context: Context) -> View {
        make(.zero)
    }

    func updateNSView(_ view: View, context: Context) {
        _ = configure(view)
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: View, context: Context) -> CGSize? {
        configure(view) ?? proposal.replacingUnspecifiedDimensions(by: .zero)
    }
}

private final class MarkView: ChromeView {
    var style = MarkStyle.offered

    override func draw(_ dirtyRect: NSRect) {
        MarksView.draw(style, in: bounds)
    }
}

private extension View {
    func chromeShadow() -> some View {
        shadow(color: .black.opacity(0.16), radius: 6, y: 3)
    }
}
