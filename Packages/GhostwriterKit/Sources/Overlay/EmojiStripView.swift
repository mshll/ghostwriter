import AppKit
import GWCore

final class EmojiStripView: ChromeView {
    static let maxChoices = 8
    static let cellSize: CGFloat = 30
    static let cellGap: CGFloat = 2
    static let inset: CGFloat = 4
    static let radius: CGFloat = 10
    private static let cellRadius: CGFloat = 7
    private static let nameHeight: CGFloat = 20
    private static let namePadding: CGFloat = 5
    private static let emojiFont = NSFont.systemFont(ofSize: 19)
    private static let nameFont = NSFont.systemFont(ofSize: 11.5)
    private static let matchFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)

    private var choices: [EmojiChoice] = []
    private(set) var selected = 0
    private var query = ""
    private var key = ""
    private var direction = WritingDirection.leftToRight
    private var onSelect: (@MainActor (Int) -> Void)?

    func configure(
        _ choices: [EmojiChoice], selected: Int, query: String, key: String, direction: WritingDirection,
        onSelect: @escaping @MainActor (Int) -> Void
    ) {
        self.choices = Array(choices.prefix(Self.maxChoices))
        self.selected = min(max(selected, 0), max(self.choices.count - 1, 0))
        self.query = query
        self.key = key
        self.direction = direction
        self.onSelect = onSelect
        needsDisplay = true
    }

    /// As wide as the longest name, so the strip keeps its size while the selection moves.
    static func size(names: [String], key: String) -> CGSize {
        let count = names.count
        let cells = CGFloat(count) * cellSize + CGFloat(max(count - 1, 0)) * cellGap
        let longest = names.map { NSAttributedString(string: ":\($0):", attributes: [.font: matchFont]).size().width }.max() ?? 0
        let nameRow = ceil(longest) + 10
            + Keycap.width(key) + 2 * namePadding
        return CGSize(width: ceil(max(cells, nameRow) + 2 * inset), height: inset + cellSize + nameHeight + inset)
    }

    var preferredSize: CGSize {
        Self.size(names: choices.map(\.name), key: key)
    }

    /// The first choice sits under the colon: at the leading edge, which is the right one in right-to-left text.
    private func cellRect(_ index: Int) -> CGRect {
        let offset = Self.inset + CGFloat(index) * (Self.cellSize + Self.cellGap)
        let x = direction == .leftToRight ? offset : bounds.width - offset - Self.cellSize
        return CGRect(x: x, y: Self.inset, width: Self.cellSize, height: Self.cellSize)
    }

    /// The name with the typed part in bold, as in ":**fi**re:".
    static func name(_ name: String, matching query: String) -> NSAttributedString {
        let plain: [NSAttributedString.Key: Any] = [.font: nameFont, .foregroundColor: Chrome.tertiaryInk]
        let string = NSMutableAttributedString(string: ":\(name):", attributes: plain)
        if !query.isEmpty, let range = name.range(of: query, options: [.caseInsensitive, .anchored])
            ?? name.range(of: "_" + query, options: .caseInsensitive).map({ name.index(after: $0.lowerBound)..<$0.upperBound }) {
            let match = NSRange(range, in: name)
            string.addAttributes(
                [.font: matchFont, .foregroundColor: Chrome.ink], range: NSRange(location: match.location + 1, length: match.length)
            )
        }
        return string
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.drawSurface(in: bounds, radius: Self.radius)
        for (index, choice) in choices.enumerated() {
            let cell = cellRect(index)
            if index == selected {
                let path = NSBezierPath(roundedRect: cell.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.cellRadius, yRadius: Self.cellRadius)
                Chrome.selectedFill.setFill()
                path.fill()
                Chrome.selectedRing.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            let glyph = NSAttributedString(string: choice.emoji, attributes: [.font: Self.emojiFont])
            let size = glyph.size()
            glyph.draw(at: CGPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2))
        }
        guard choices.indices.contains(selected) else { return }
        let rowY = Self.inset + Self.cellSize
        let name = Self.name(choices[selected].name, matching: query)
        let nameSize = name.size()
        let keyWidth = Keycap.width(key)
        let leftToRight = direction == .leftToRight
        let nameX = leftToRight ? Self.inset + Self.namePadding : bounds.width - Self.inset - Self.namePadding - nameSize.width
        name.draw(at: CGPoint(x: nameX, y: rowY + (Self.nameHeight - nameSize.height) / 2))
        let keyX = leftToRight ? bounds.width - Self.inset - Self.namePadding - keyWidth : Self.inset + Self.namePadding
        Keycap.draw(key, at: CGPoint(x: keyX, y: rowY + (Self.nameHeight - Keycap.height) / 2))
    }

    override func mouseDown(with event: NSEvent) {
        guard let index = index(at: convert(event.locationInWindow, from: nil)) else { return }
        onSelect?(index)
    }

    private func index(at point: CGPoint) -> Int? {
        choices.indices.first { cellRect($0).contains(point) }
    }
}
