import AppKit

final class BadgeView: ChromeView {
    static let height: CGFloat = 22
    static let radius: CGFloat = 6
    private static let padding: CGFloat = 8
    private static let gap: CGFloat = 6
    private static let iconSize: CGFloat = 13
    private static let separatorHeight: CGFloat = 12

    private var badge = Badge()
    private let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(spinner)
    }

    func configure(_ badge: Badge) {
        self.badge = badge
        if badge.icon == .busy {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        needsLayout = true
        needsDisplay = true
    }

    var preferredSize: CGSize {
        CGSize(width: ceil(items.reduce(0) { $0 + $1.width } + CGFloat(max(items.count - 1, 0)) * Self.gap + 2 * Self.padding),
               height: Self.height)
    }

    private enum Item {
        case icon(Badge.Icon)
        case text(NSAttributedString)
        case separator
        case key(String)

        @MainActor var width: CGFloat {
            switch self {
            case .icon: BadgeView.iconSize
            case .text(let string): ceil(string.size().width)
            case .separator: 1
            case .key(let key): Keycap.width(key)
            }
        }
    }

    private var items: [Item] {
        var items: [Item] = []
        if let icon = badge.icon { items.append(.icon(icon)) }
        if !badge.text.isEmpty { items.append(.text(Self.string(badge.text, color: Chrome.ink))) }
        if let hint = badge.hint {
            if !items.isEmpty { items.append(.separator) }
            if let action = hint.action { items.append(.text(Self.string(action, color: Chrome.tertiaryInk))) }
            items.append(.key(hint.key))
        }
        return items
    }

    private static func string(_ text: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: Chrome.font, .foregroundColor: color])
    }

    override func layout() {
        super.layout()
        var x = Self.padding
        for item in items {
            if case .icon(.busy) = item {
                spinner.frame = CGRect(x: x, y: (bounds.height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
            }
            x += item.width + Self.gap
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.drawSurface(in: bounds, radius: Self.radius)
        var x = Self.padding
        let midY = bounds.midY
        for item in items {
            switch item {
            case .icon(let icon):
                if let image = Self.symbol(icon) {
                    let size = image.size
                    image.draw(in: CGRect(
                        x: x + (Self.iconSize - size.width) / 2, y: midY - size.height / 2, width: size.width, height: size.height
                    ))
                }
            case .text(let string):
                let size = string.size()
                string.draw(at: CGPoint(x: x, y: midY - size.height / 2))
            case .separator:
                Chrome.hairline.setFill()
                CGRect(x: x, y: midY - Self.separatorHeight / 2, width: 1, height: Self.separatorHeight).fill()
            case .key(let key):
                Keycap.draw(key, at: CGPoint(x: x, y: midY - Keycap.height / 2))
            }
            x += item.width + Self.gap
        }
    }

    private static func symbol(_ icon: Badge.Icon) -> NSImage? {
        let (name, color): (String, NSColor) = switch icon {
        case .check: ("checkmark", Chrome.changed)
        case .alert: ("exclamationmark.circle", Chrome.secondaryInk)
        case .undo: ("arrow.uturn.backward", Chrome.secondaryInk)
        case .busy: ("", .clear)
        }
        guard !name.isEmpty else { return nil }
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }
}
