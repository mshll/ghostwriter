import AppKit
import GWCore

struct GhostFont {
    let font: NSFont
    let baselineOffset: CGFloat
    let lineHeight: CGFloat
    var lineLayout: FieldStyle.LineLayout = .centered
}

@MainActor
final class FontCache {
    private struct Key: Hashable {
        let name: String?
        let size: CGFloat
        let isBold: Bool
        let isItalic: Bool
        let lineLayout: FieldStyle.LineLayout
    }

    private static let maxEntries = 64
    private var fonts: [Key: GhostFont] = [:]
    private let layoutManager = NSLayoutManager()

    func font(for style: FieldStyle, caretHeight: CGFloat, cellWidth: CGFloat? = nil, scale: Double = 1) -> GhostFont {
        let key = Key(
            name: style.fontName,
            size: Self.size(for: style, caretHeight: caretHeight, cellWidth: cellWidth, scale: scale),
            isBold: style.isBold,
            isItalic: style.isItalic,
            lineLayout: style.lineLayout
        )
        if let cached = fonts[key] { return cached }
        let font = Self.withTraits(Self.resolve(name: key.name, size: key.size), bold: key.isBold, italic: key.isItalic)
        let ghost = GhostFont(
            font: font,
            baselineOffset: layoutManager.defaultBaselineOffset(for: font),
            lineHeight: layoutManager.defaultLineHeight(for: font),
            lineLayout: key.lineLayout
        )
        if fonts.count >= Self.maxEntries { fonts.removeAll() }
        fonts[key] = ghost
        return ghost
    }

    private static let monospacedAdvance = NSFont.monospacedSystemFont(ofSize: 100, weight: .regular).maximumAdvancement.width / 100

    /// A terminal reports no font size, but its cell is as wide as one character.
    static func size(for style: FieldStyle, caretHeight: CGFloat, cellWidth: CGFloat? = nil, scale: Double = 1) -> CGFloat {
        let raw = style.fontSize.map { CGFloat($0) }
            ?? cellWidth.map { $0 / monospacedAdvance }
            ?? (caretHeight > 0 ? caretHeight * 0.78 : NSFont.systemFontSize)
        return (min(max(raw * scale, 6), 200) * 2).rounded() / 2
    }

    static func withTraits(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        return traits.isEmpty ? font : NSFontManager.shared.convert(font, toHaveTrait: traits)
    }

    /// AX reports the system UI font by private names such as ".SFNS-Regular", which `NSFont(name:)` maps to Times.
    static func resolve(name: String?, size: CGFloat) -> NSFont {
        guard let name else { return .systemFont(ofSize: size) }
        if name.hasPrefix(".") {
            return name.contains("Mono") ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
        }
        return NSFont(name: name, size: size)
            ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size)
            ?? .systemFont(ofSize: size)
    }
}

struct GhostPlacement: Equatable {
    var frame: CGRect
    var textRect: CGRect
    var textClip: CGRect
    var backdrops: [GhostBackdrop] = []
    var hint: GhostHint?
}

struct GhostHint: Equatable {
    var key: String
    var origin: CGPoint
    var color: NSColor
}

struct GhostBackdrop: Equatable {
    var rect: CGRect
    var color: NSColor
}

enum GhostLayout {
    static let unbounded: CGFloat = 100_000

    static func baseline(caret: CGRect, font: GhostFont) -> CGFloat {
        guard caret.height > 0 else { return caret.minY + font.baselineOffset }
        switch font.lineLayout {
        case .centered:
            return caret.midY - font.lineHeight / 2 + font.baselineOffset
        case .textKit(let spacingBelow):
            // TextKit puts extra line height above the baseline and interline spacing below it.
            // The last line can omit that spacing.
            let extra = max(0, caret.height - font.lineHeight)
            return caret.minY + font.baselineOffset + extra - min(max(0, spacingBelow), extra)
        case .web:
            // WebKit and Blink add 15% to the ascent of these three legacy Mac families.
            let face = font.font
            var ascent = face.ascender
            let descent = -face.descender
            if let family = face.familyName, ["Helvetica", "Times", "Courier"].contains(family) {
                ascent += ((ascent + descent) * 0.15).rounded()
            }
            let baseline = caret.midY + (ascent - descent) / 2
            // Chromium rounds system-font text markers to whole CSS pixels, including the baseline.
            if face.fontName.hasPrefix("."), caret.minY.rounded() == caret.minY, caret.height.rounded() == caret.height {
                return baseline.rounded()
            }
            return baseline
        }
    }

    static func horizontalRange(
        caret: CGRect,
        field: CGRect,
        screen: CGRect,
        direction: WritingDirection
    ) -> ClosedRange<CGFloat>? {
        let fieldKnown = field.width >= 1 && field.height >= 1
        let caretX = caret.minX
        var lower: CGFloat
        var upper: CGFloat
        if fieldKnown {
            guard field.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caretX, y: caret.midY)) else { return nil }
            (lower, upper) = (field.minX, field.maxX)
        } else if direction == .leftToRight {
            (lower, upper) = (caretX, screen.maxX)
        } else {
            (lower, upper) = (screen.minX, caretX)
        }
        lower = max(lower.rounded(.down), screen.minX)
        upper = min(upper.rounded(.up), screen.maxX)
        return upper - lower >= 1 ? lower...upper : nil
    }

    /// The window spans the field's width so that typing along a line only moves the text, not the window.
    static func singleLine(
        caret: CGRect,
        field: CGRect,
        screen: CGRect,
        direction: WritingDirection,
        font: GhostFont,
        hostFont: GhostFont? = nil
    ) -> GhostPlacement? {
        guard let range = horizontalRange(caret: caret, field: field, screen: screen, direction: direction)
        else { return nil }
        let lineTop = baseline(caret: caret, font: font) - font.baselineOffset
        let padding = (font.lineHeight / 2).rounded(.up)
        let top = (lineTop - padding).rounded(.down)
        let bottom = (lineTop + font.lineHeight + padding).rounded(.up)
        let frame = CGRect(x: range.lowerBound, y: top, width: range.upperBound - range.lowerBound, height: bottom - top)
        let caretX = caret.minX - frame.minX
        let textX = direction == .leftToRight ? caretX : caretX - unbounded
        let clipWidth = max(frame.width - fieldEdgeInset, 0)
        let clipX = direction == .leftToRight ? 0 : frame.width - clipWidth
        let fieldKnown = field.height >= 1
        // Text enlarged past the host's own may stick out of a tight field.
        let hostHeight = max(hostFont?.lineHeight ?? font.lineHeight, field.height)
        let overhang = max((font.lineHeight - hostHeight) / 2, 0).rounded(.up)
        let clipTop = fieldKnown ? min(max(field.minY - overhang - frame.minY, 0), frame.height) : 0
        let clipBottom = fieldKnown ? max(min(field.maxY + overhang - frame.minY, frame.height), clipTop) : frame.height
        return GhostPlacement(
            frame: frame,
            textRect: CGRect(x: textX, y: lineTop - top, width: unbounded, height: unbounded),
            textClip: CGRect(x: clipX, y: clipTop, width: clipWidth, height: clipBottom - clipTop)
        )
    }

    /// In a field that wraps lines the paragraph can run past the line's end, at the text inset from the field's far
    /// edge: the host shows that part on its next line, so it is left out, and the host's text is taken to fill the
    /// line up to its end. Pushed words that no longer fit on the line are left out whole, as the host would wrap them.
    static func restOfLine(
        _ snapshot: FieldSnapshot,
        range: ClosedRange<CGFloat>,
        font: NSFont,
        suggestionWidth: CGFloat
    ) -> (pushed: String, hiddenWidth: CGFloat)? {
        guard snapshot.isMidLine else { return nil }
        let rest = String(snapshot.textAfter.prefix { !$0.isNewline })
        guard rest.contains(where: { !$0.isWhitespace }) else { return nil }
        let width = textWidth(rest, font: font)
        guard wrapsLines(snapshot) else { return (rest, width) }
        let room = roomOnLine(snapshot, range: range, font: font)
        let end = width > room ? lineEnd(of: rest, font: font, room: room) : rest.endIndex
        let onLine = String(rest[..<end])
        guard onLine.contains(where: { !$0.isWhitespace }) else { return nil }
        let pushed = String(onLine[..<lineEnd(of: onLine, font: font, room: room - suggestionWidth)])
        return (pushed, end < rest.endIndex ? room : width)
    }

    static func roomOnLine(_ snapshot: FieldSnapshot, range: ClosedRange<CGFloat>, font: NSFont) -> CGFloat {
        let margin = max(fieldEdgeInset, lineStartInset(snapshot, range: range, font: font))
        let caretX = snapshot.caretRect.minX
        return snapshot.direction == .leftToRight ? range.upperBound - margin - caretX : caretX - range.lowerBound - margin
    }

    static func runsPastLineEnd(
        _ text: String, snapshot: FieldSnapshot, screen: CGRect, font: NSFont, hostFont: NSFont? = nil
    ) -> Bool {
        guard wrapsLines(snapshot), let range = horizontalRange(
                  caret: snapshot.caretRect, field: snapshot.fieldFrame, screen: screen, direction: snapshot.direction
              )
        else { return false }
        return textWidth(text, font: font) > roomOnLine(snapshot, range: range, font: hostFont ?? font)
    }

    /// The words of `text` that fit between the caret and the end of a single-line placement's clip.
    static func fitting(
        _ text: String, caret: CGRect, placement: GhostPlacement, direction: WritingDirection, font: NSFont
    ) -> String {
        let caretX = caret.minX - placement.frame.minX
        let room = direction == .leftToRight ? placement.textClip.maxX - caretX : caretX - placement.textClip.minX
        return String(text[..<lineEnd(of: text, font: font, room: room)])
    }

    /// Trailing spaces hang past the end, as in the host.
    static func lineEnd(of text: String, font: NSFont, room: CGFloat) -> String.Index {
        var end = text.startIndex
        for next in lineBreaks(in: text).filter({ $0 > text.startIndex }) + [text.endIndex] {
            guard textWidth(visible(text[..<next]), font: font) <= room else { break }
            end = next
        }
        return end
    }

    /// Keeps single-line drawing off the field's border and focus ring.
    static let fieldEdgeInset: CGFloat = 4

    /// Reaches the font's ascender and descender too, which can stick out of the caret rect.
    static func backdropRect(
        caret: CGRect,
        frame: CGRect,
        restWidth: CGFloat,
        clip: CGRect,
        direction: WritingDirection,
        font: GhostFont
    ) -> CGRect {
        let width = (restWidth + max(4, restWidth / 10)).rounded(.up)
        let baseline = baseline(caret: caret, font: font) - frame.minY
        // One point off the clip's top and bottom, where hosts draw a field's border or separator.
        let top = max(clip.minY + 1, min(caret.minY - frame.minY, (baseline - font.font.ascender).rounded(.down)))
        let bottom = min(clip.maxY - 1, max(caret.maxY - frame.minY, (baseline - font.font.descender).rounded(.up)))
        guard direction == .leftToRight else {
            let end = (caret.minX - 1 - frame.minX).rounded(.down)
            let x = max(end - width, clip.minX)
            return CGRect(x: x, y: top, width: max(0, end - x), height: bottom - top)
        }
        let x = (caret.maxX - frame.minX).rounded(.up)
        return CGRect(x: x, y: top, width: max(0, min(width, clip.maxX - x)), height: bottom - top)
    }

    static func singleLineParagraph(_ direction: WritingDirection) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        style.baseWritingDirection = direction == .leftToRight ? .leftToRight : .rightToLeft
        style.alignment = direction == .leftToRight ? .left : .right
        return style
    }

    static func multilineParagraph(
        caret: CGRect,
        range: ClosedRange<CGFloat>,
        inset: CGFloat,
        direction: WritingDirection,
        font: GhostFont
    ) -> NSParagraphStyle {
        let width = range.upperBound - range.lowerBound
        let firstIndent = direction == .leftToRight ? caret.minX - range.lowerBound : range.upperBound - caret.minX
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.baseWritingDirection = direction == .leftToRight ? .leftToRight : .rightToLeft
        // `.natural` follows the app's English localization, not the paragraph's direction, so it would left-align
        // right-to-left text.
        style.alignment = direction == .leftToRight ? .left : .right
        style.firstLineHeadIndent = min(max(firstIndent, 0), width)
        style.headIndent = inset
        style.tailIndent = -inset
        style.lineSpacing = max(caret.height - font.lineHeight, 0)
        return style
    }

    /// `text` in `paragraph`, whose first line starts at the caret. Every paragraph's first line would start there, so
    /// the paragraphs after the first start at the text margin, like the other lines.
    static func multilineString(
        _ text: String,
        attributes: [NSAttributedString.Key: Any],
        paragraph: NSParagraphStyle
    ) -> NSAttributedString {
        let string = NSMutableAttributedString(string: text, attributes: attributes.merging([.paragraphStyle: paragraph]) { $1 })
        let laterStart = NSMaxRange((text as NSString).paragraphRange(for: NSRange(location: 0, length: 0)))
        guard laterStart < string.length, let later = paragraph.mutableCopy() as? NSMutableParagraphStyle else { return string }
        later.firstLineHeadIndent = paragraph.headIndent
        string.addAttribute(.paragraphStyle, value: later, range: NSRange(location: laterStart, length: string.length - laterStart))
        return string
    }

    /// `text` moved to the next line when its first word does not fit in the `room` left on the caret's line, as the
    /// host would wrap it; laid out as is, the word would be broken across the two lines.
    static func wrappingFirstWord(_ text: String, font: NSFont, room: CGFloat) -> String {
        guard !text[..<lineEnd(of: text, font: font, room: room)].contains(where: { !$0.isWhitespace }) else { return text }
        return "\u{2028}" + text.drop(while: \.isWhitespace)
    }

    /// The field's text inset, estimated from where the caret's line starts: the caret's distance from the field's
    /// starting edge less the width of the text before it on that line. In a field that wraps lines, that text is the
    /// longest tail of the paragraph that starts at a line break opportunity and fits, which is where the host
    /// soft-wrapped it. Zero when no estimate is plausible. When the app reports where the text ends before trailing
    /// spaces, that end stands in for the caret and the spaces are left out.
    static func lineStartInset(_ snapshot: FieldSnapshot, range: ClosedRange<CGFloat>, font: NSFont) -> CGFloat {
        let before = snapshot.textBefore
        var line = String(before.lastIndex(where: \.isNewline).map { before[before.index(after: $0)...] } ?? before[...])
        var caretX = snapshot.caretRect.minX
        if let visibleTextEnd = snapshot.visibleTextEnd {
            line = String(visible(line[...]))
            caretX = visibleTextEnd
        }
        let room = snapshot.direction == .leftToRight ? caretX - range.lowerBound : range.upperBound - caretX
        let wraps = !line.isEmpty && wrapsLines(snapshot)
        let tolerance = max(2, room / 50)
        let starts = wraps ? lineBreaks(in: line) : [line.startIndex]
        var lineStart: (index: Int, width: CGFloat)?
        for index in starts.indices.reversed() {
            let width = textWidth(line[starts[index]...], font: font)
            guard width <= room + tolerance else { break }
            lineStart = (index, width)
        }
        guard let lineStart, isPlausibleWrap(line, at: lineStart.index, of: starts, font: font, tolerance: tolerance)
        else { return 0 }
        let inset = max(room - lineStart.width, 0)
        return inset <= (range.upperBound - range.lowerBound) / 3 ? inset : 0
    }

    /// The host starts a line inside a paragraph only once the line before it is full: the text before the line and
    /// its first word, which did not fit there, are wider than the line itself. Text the field draws narrower than it
    /// reads, such as an inline chip, can make a shorter tail look like a wrapped line.
    static func isPlausibleWrap(
        _ line: String, at index: Int, of starts: [String.Index], font: NSFont, tolerance: CGFloat
    ) -> Bool {
        let start = starts[index]
        guard start > line.startIndex else { return true }
        let firstWordEnd = starts.indices.contains(index + 1) ? starts[index + 1] : line.endIndex
        return textWidth(visible(line[..<firstWordEnd]), font: font) > textWidth(visible(line[start...]), font: font) - tolerance
    }

    static func visible(_ text: Substring) -> Substring {
        text[..<(text.lastIndex { !$0.isWhitespace }.map(text.index(after:)) ?? text.startIndex)]
    }

    static func wrapsLines(_ snapshot: FieldSnapshot) -> Bool {
        snapshot.wrapsLines || holdsSeveralLines(field: snapshot.fieldFrame, caret: snapshot.caretRect)
    }

    static func holdsSeveralLines(field: CGRect, caret: CGRect) -> Bool {
        field.height > caret.height * 2
    }

    static func lineBreaks(in text: String) -> [String.Index] {
        let string = text as CFString
        let range = CFRange(location: 0, length: CFStringGetLength(string))
        let tokenizer = CFStringTokenizerCreate(nil, string, range, kCFStringTokenizerUnitLineBreak, nil)
        var starts: [String.Index] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            starts.append(String.Index(utf16Offset: CFStringTokenizerGetCurrentTokenRange(tokenizer).location, in: text))
        }
        return starts
    }

    static func textWidth(_ text: some StringProtocol, font: NSFont) -> CGFloat {
        NSAttributedString(string: String(text), attributes: [.font: font]).size().width
    }

    static func multiline(
        caret: CGRect,
        range: ClosedRange<CGFloat>,
        screen: CGRect,
        font: GhostFont,
        textHeight: CGFloat
    ) -> GhostPlacement? {
        let lineTop = baseline(caret: caret, font: font) - font.baselineOffset
        let padding = (font.lineHeight / 2).rounded(.up)
        let top = (lineTop - padding).rounded(.down)
        let bottom = min((lineTop + textHeight + padding).rounded(.up), screen.maxY)
        guard bottom - top >= 1 else { return nil }
        let width = range.upperBound - range.lowerBound
        return GhostPlacement(
            frame: CGRect(x: range.lowerBound, y: top, width: width, height: bottom - top),
            textRect: CGRect(x: 0, y: lineTop - top, width: width, height: unbounded),
            textClip: CGRect(x: 0, y: 0, width: width, height: bottom - top)
        )
    }

    /// The lines of a wrapped ghost that run below the field, where a growing field has not grown yet and the host
    /// draws other controls. Nil when every line is inside the field.
    @MainActor
    static func belowFieldRect(_ string: NSAttributedString, placement: GhostPlacement, field: CGRect) -> CGRect? {
        let fieldBottom = (field.maxY - placement.frame.minY).rounded(.down)
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: placement.textRect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var lines = CGRect.null
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, used, _, _, _ in
            let line = CGRect(x: used.minX, y: rect.minY, width: used.width, height: rect.height)
                .offsetBy(dx: placement.textRect.minX, dy: placement.textRect.minY)
            if line.maxY > fieldBottom { lines = lines.union(line) }
        }
        guard !lines.isNull else { return nil }
        let minX = max((lines.minX - fieldEdgeInset).rounded(.down), 0)
        let maxX = min((lines.maxX + fieldEdgeInset).rounded(.up), placement.frame.width)
        let maxY = min(lines.maxY.rounded(.up), placement.frame.height)
        return CGRect(x: minX, y: fieldBottom, width: maxX - minX, height: max(maxY - fieldBottom, 0))
    }

    /// The paragraph's text after the caret, as far as the field can show it below the caret's line.
    static func paragraphTail(_ snapshot: FieldSnapshot, width: CGFloat, font: NSFont) -> String {
        let lines = max(Int((snapshot.fieldFrame.maxY - snapshot.caretRect.minY) / max(snapshot.caretRect.height, 1)), 0) + 1
        let perLine = Int(width / max(font.pointSize / 4, 1)) + 1
        return String(snapshot.textAfter.prefix { !$0.isNewline }.prefix(lines * perLine))
    }

    /// A ghost inside a wrapping paragraph moves the host's text after it onto the lines below, where it is redrawn:
    /// those lines are covered from margin to margin. The lines after the ghost's end that run below the field are
    /// clipped, as the host would scroll them; `clipBottom` is where drawing stops.
    @MainActor
    static func reflowCover(
        _ string: NSAttributedString, ghostLength: Int, placement: GhostPlacement, field: CGRect, inset: CGFloat
    ) -> (rect: CGRect, clipBottom: CGFloat)? {
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: placement.textRect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var lines: [CGRect] = []
        var ghostEnd: CGFloat = 0
        let lastGhostGlyph = layout.glyphIndexForCharacter(at: max(ghostLength - 1, 0))
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            let line = rect.offsetBy(dx: placement.textRect.minX, dy: placement.textRect.minY)
            lines.append(line)
            if NSLocationInRange(lastGhostGlyph, glyphs) { ghostEnd = line.maxY }
        }
        guard lines.count > 1 else { return nil }
        let fieldBottom = field.height >= 1 ? field.maxY - placement.frame.minY : .greatestFiniteMagnitude
        let clipBottom = min(max(fieldBottom, ghostEnd), placement.textClip.maxY).rounded(.down)
        let top = lines[1].minY.rounded(.down)
        let bottom = min(lines[lines.count - 1].maxY.rounded(.up), clipBottom)
        guard bottom > top else { return nil }
        let margin = max(inset - fieldEdgeInset / 2, 0).rounded(.down)
        let rect = CGRect(x: margin, y: top, width: max(placement.frame.width - 2 * margin, 0), height: bottom - top)
        return (rect, clipBottom)
    }

    static let besideFieldGap: CGFloat = 4
    static let besideFieldPadding = CGSize(width: 6, height: 3)

    /// An estimated caret sits at the field's first line: there it would cover text unless the field is empty.
    static func drawsAtCaret(_ snapshot: FieldSnapshot) -> Bool {
        !snapshot.caretIsEstimated
            || (snapshot.textBefore.isEmpty && snapshot.textAfter.isEmpty && snapshot.selectedText.isEmpty)
    }

    /// Below the field at its starting edge, or above it when the screen ends first; clipped to the side with more
    /// room when neither holds the whole text.
    static func besideField(
        textSize: CGSize, lineHeight: CGFloat, field: CGRect, screen: CGRect, direction: WritingDirection,
        background: NSColor
    ) -> GhostPlacement? {
        let padding = besideFieldPadding
        let width = min((textSize.width + 2 * padding.width).rounded(.up), field.width, screen.width)
        let roomBelow = screen.maxY - field.maxY - besideFieldGap
        let roomAbove = field.minY - besideFieldGap - screen.minY
        let height = min((textSize.height + 2 * padding.height).rounded(.up), max(roomBelow, roomAbove))
        guard width > 2 * padding.width, height >= lineHeight + 2 * padding.height else { return nil }
        let fitsBelow = height <= roomBelow
        let y = fitsBelow ? field.maxY + besideFieldGap : field.minY - besideFieldGap - height
        let start = direction == .leftToRight ? field.minX : field.maxX - width
        let x = min(max(start, screen.minX), screen.maxX - width)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let inner = bounds.insetBy(dx: padding.width, dy: padding.height)
        return GhostPlacement(
            frame: CGRect(x: x, y: y, width: width, height: height),
            textRect: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: unbounded),
            textClip: inner,
            backdrops: [GhostBackdrop(rect: bounds, color: background)]
        )
    }
}

/// Popups open below this rect, or above it at the bottom of the screen.
public enum PopupAnchor {
    public static func rect(for snapshot: FieldSnapshot) -> CGRect {
        GhostLayout.drawsAtCaret(snapshot) ? snapshot.caretRect : snapshot.fieldFrame
    }
}

extension GhostLayout {
    static let hintGap: CGFloat = 6

    /// After the ghost's end on the caret's line, or nil when the clip would cut the key.
    @MainActor
    static func hintOrigin(
        key: String, textWidth: CGFloat, caret: CGRect, placement: GhostPlacement, lineHeight: CGFloat, direction: WritingDirection
    ) -> CGPoint? {
        let keyWidth = Keycap.width(key)
        let caretX = caret.minX - placement.frame.minX
        let x = switch direction {
        case .leftToRight: caretX + textWidth + hintGap
        case .rightToLeft: caretX - textWidth - hintGap - keyWidth
        }
        guard x >= placement.textClip.minX, x + keyWidth <= placement.textClip.maxX else { return nil }
        return CGPoint(x: x.rounded(), y: (placement.textRect.minY + (lineHeight - Keycap.height) / 2).rounded())
    }
}
