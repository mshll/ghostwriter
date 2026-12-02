import AppKit
import GWCore

final class FixPreviewView: ChromeView {
    static let radius: CGFloat = 10
    static let maxWidth: CGFloat = 420
    static let maxLines = 3
    static let fontSize: CGFloat = 13
    private static let padding = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 8)
    private static let keyGap: CGFloat = 10
    private static let keySpacing: CGFloat = 4

    private var text = NSAttributedString()
    private var textSize = CGSize.zero
    private var keys: [String] = []
    private var direction = WritingDirection.leftToRight

    var preferredSize: CGSize {
        CGSize(
            width: ceil(Self.padding.left + textSize.width + Self.keyGap + keysWidth + Self.padding.right),
            height: ceil(Self.padding.top + max(textSize.height, Keycap.height) + Self.padding.bottom)
        )
    }

    private var keysWidth: CGFloat {
        keys.reduce(0) { $0 + Keycap.width($1) } + CGFloat(max(keys.count - 1, 0)) * Self.keySpacing
    }

    func configure(_ preview: FixPreview, keys: [String], font: NSFont, direction: WritingDirection) {
        self.keys = keys
        self.direction = direction
        let room = Self.maxWidth - Self.padding.left - Self.padding.right - Self.keyGap - keysWidth
        text = Self.fitted(preview, font: font, direction: direction, width: room)
        let bounds = text.boundingRect(with: CGSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
        textSize = CGSize(width: min(ceil(bounds.width), room), height: ceil(bounds.height))
        needsDisplay = true
    }

    /// Drops whole words, and fixes, from the start until the text fits in `maxLines`, so the end, where the caret is, stays.
    /// The last fix always stays: past it, words go from the end instead.
    static func fitted(_ preview: FixPreview, font: NSFont, direction: WritingDirection, width: CGFloat) -> NSAttributedString {
        let previewFont = NSFont(descriptor: font.fontDescriptor, size: fontSize) ?? .systemFont(ofSize: fontSize)
        let fixFont = NSFontManager.shared.convert(previewFont, toHaveTrait: .boldFontMask)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.baseWritingDirection = direction == .leftToRight ? .leftToRight : .rightToLeft
        paragraph.alignment = direction == .leftToRight ? .left : .right
        var segments = preview.segments
        if let first = segments.first { segments[0].text = String(first.text.drop(while: \.isWhitespace)) }
        if let last = segments.indices.last { segments[last].text = String(segments[last].text.reversed().drop(while: \.isWhitespace).reversed()) }
        let lineHeight = ceil(previewFont.ascender - previewFont.descender + previewFont.leading)
        var dropped = false
        var cutEnd = false
        while true {
            let string = NSMutableAttributedString()
            if dropped {
                string.append(NSAttributedString(string: "… ", attributes: [.font: previewFont, .foregroundColor: Chrome.tertiaryInk]))
            }
            for segment in segments {
                string.append(NSAttributedString(string: segment.text, attributes: segment.isFix
                    ? [.font: fixFont, .foregroundColor: Chrome.changedInk]
                    : [.font: previewFont, .foregroundColor: Chrome.ink]))
            }
            if cutEnd {
                string.append(NSAttributedString(string: " …", attributes: [.font: previewFont, .foregroundColor: Chrome.tertiaryInk]))
            }
            string.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: string.length))
            let height = string.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]
            ).height
            guard height > lineHeight * CGFloat(maxLines) + 1, segments.count > 1 else { return string }
            if segments[0].isFix, segments.filter(\.isFix).count == 1 {
                guard let last = segments.indices.last, last > 0, !segments[last].isFix else { return string }
                cutEnd = true
                if let cut = segments[last].text.lastIndex(where: \.isWhitespace) {
                    segments[last].text = String(segments[last].text[..<cut])
                } else {
                    segments.removeLast()
                }
                continue
            }
            if !segments[0].isFix {
                segments[0].text = String(
                    segments[0].text.drop(while: \.isWhitespace).drop(while: { !$0.isWhitespace }).drop(while: \.isWhitespace)
                )
            }
            if segments[0].isFix || segments[0].text.isEmpty { segments.removeFirst() }
            dropped = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.drawSurface(in: bounds, radius: Self.radius)
        let leftToRight = direction == .leftToRight
        let textX = leftToRight ? Self.padding.left : bounds.width - Self.padding.left - textSize.width
        text.draw(with: CGRect(x: textX, y: Self.padding.top, width: textSize.width, height: textSize.height),
                  options: [.usesLineFragmentOrigin])
        var keyX = leftToRight ? bounds.width - Self.padding.right - keysWidth : Self.padding.right
        let keyY = bounds.height - Self.padding.bottom - Keycap.height - max(0, (min(textSize.height, 18) - Keycap.height) / 2)
        for key in keys {
            Keycap.draw(key, at: CGPoint(x: keyX, y: keyY))
            keyX += Keycap.width(key) + Self.keySpacing
        }
    }
}
