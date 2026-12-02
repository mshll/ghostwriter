import AppKit
import GWCore

/// Colours, type and shapes shared by everything drawn near the caret. Colours resolve against the system
/// appearance, so chrome follows light and dark mode rather than the host app.
@MainActor
enum Chrome {
    static let surface = dynamic(light: NSColor.white, dark: NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1))
    static let hairline = dynamic(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.14))
    static let ink = dynamic(light: NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1), dark: NSColor(white: 0.95, alpha: 1))
    static let secondaryInk = dynamic(
        light: NSColor(srgbRed: 0.333, green: 0.333, blue: 0.353, alpha: 1),
        dark: NSColor(srgbRed: 0.722, green: 0.722, blue: 0.741, alpha: 1)
    )
    static let tertiaryInk = NSColor(srgbRed: 0.541, green: 0.541, blue: 0.561, alpha: 1)
    static let keycapFill = dynamic(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.10))
    static let offered = NSColor.systemRed
    static let changed = NSColor.systemGreen
    static let changedInk = dynamic(light: NSColor(srgbRed: 0.102, green: 0.498, blue: 0.220, alpha: 1), dark: .systemGreen)
    static let changedFill = dynamic(
        light: NSColor.systemGreen.withAlphaComponent(0.14), dark: NSColor.systemGreen.withAlphaComponent(0.20)
    )
    static let selectedFill = NSColor.controlAccentColor.withAlphaComponent(0.16)
    static let selectedRing = NSColor.controlAccentColor.withAlphaComponent(0.45)

    static let font = NSFont.systemFont(ofSize: 12, weight: .medium)

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    /// Fills the rounded surface with its hairline; the panel's window shadow follows the drawn shape.
    static func drawSurface(in bounds: CGRect, radius: CGFloat) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        surface.setFill()
        path.fill()
        hairline.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }
}

/// A key name in a small rounded box, as in "tab" or "esc".
@MainActor
enum Keycap {
    static let height: CGFloat = 16
    static let padding: CGFloat = 5
    static let radius: CGFloat = 4
    private static let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)

    static func width(_ key: String) -> CGFloat {
        ceil(label(key, color: .black).size().width) + 2 * padding
    }

    /// Filled, for chrome surfaces.
    static func draw(_ key: String, at origin: CGPoint) {
        let box = CGRect(origin: origin, size: CGSize(width: width(key), height: height))
        Chrome.keycapFill.setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        Chrome.hairline.setFill()
        CGRect(x: box.minX + radius, y: box.maxY - 1, width: box.width - 2 * radius, height: 1).fill()
        drawLabel(key, in: box, color: Chrome.secondaryInk)
    }

    /// Outlined in the given colour, for keys drawn among the host's text.
    static func drawOutlined(_ key: String, at origin: CGPoint, color: NSColor) {
        let box = CGRect(origin: origin, size: CGSize(width: width(key), height: height))
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        color.setStroke()
        path.lineWidth = 1
        path.stroke()
        drawLabel(key, in: box, color: color)
    }

    private static func drawLabel(_ key: String, in box: CGRect, color: NSColor) {
        let string = label(key, color: color)
        let size = string.size()
        string.draw(at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2))
    }

    private static func label(_ key: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: key, attributes: [.font: font, .foregroundColor: color])
    }
}

/// Chrome panels open below a line, or above it when the screen ends first, starting at the line's leading edge.
enum ChromeLayout {
    static let caretGap: CGFloat = 4

    static func below(_ size: CGSize, anchor: CGRect, screen: CGRect, direction: WritingDirection, gap: CGFloat = caretGap)
        -> CGRect
    {
        var y = anchor.maxY + gap
        if y + size.height > screen.maxY { y = anchor.minY - gap - size.height }
        y = min(max(y, screen.minY), screen.maxY - size.height)
        let start = direction == .leftToRight ? anchor.minX : anchor.maxX - size.width
        let x = min(max(start, screen.minX), screen.maxX - size.width)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// A view that draws chrome on a clear, flipped canvas.
class ChromeView: NSView {
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
