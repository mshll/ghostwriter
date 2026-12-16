import AppKit
import GWCore
import QuartzCore
import os

/// Geometry in and out is in global top-left screen coordinates, like AX.
@MainActor
public final class GhostOverlay {
    private static let log = Logger.gw("Overlay")
    public var appearance = OverlayAppearance()

    private var ghostPanel: OverlayPanel?
    let ghostView = GhostTextView()
    private var emojiPanel: OverlayPanel?
    private let emojiView = EmojiStripView()
    private var marksPanel: OverlayPanel?
    private let marksView = MarksView()
    private var marksFade: Task<Void, Never>?
    private var previewPanel: OverlayPanel?
    private let previewView = FixPreviewView()
    private var badgePanel: OverlayPanel?
    private let badgeView = BadgeView()
    private let fonts = FontCache()
    private let backgrounds = BackgroundSampler()
    private var lastShown: (text: String, snapshot: FieldSnapshot, multiline: Bool, hint: String?)?
    private static let fadeInDuration: CFTimeInterval = 0.06
    private static let chromeFadeInDuration: CFTimeInterval = 0.12
    private static let marksFadeOutDuration: CFTimeInterval = 1.2
    private static let fadeKey = "fadeIn"

    public init() {
        backgrounds.onSample = { [weak self] id in
            guard let self, let last = self.lastShown, last.snapshot.id == id, self.isVisible else { return }
            self.show(last.text, for: last.snapshot, multiline: last.multiline, hint: last.hint)
        }
    }

    public func prepareBackground(for snapshot: FieldSnapshot) {
        backgrounds.sample(snapshot, after: .milliseconds(400))
    }

    public func resetBackground() {
        backgrounds.reset()
    }

    public var isVisible: Bool { ghostPanel?.isVisible ?? false }

    public var isEmojiStripVisible: Bool { emojiPanel?.isVisible ?? false }

    /// `hint` names the key that accepts, drawn after a ghost that fits on the caret's line.
    @discardableResult
    public func show(_ text: String, for snapshot: FieldSnapshot, multiline: Bool = false, hint: String? = nil) -> Bool {
        let caret = snapshot.caretRect
        guard !text.isEmpty, Self.isPlaceable(caret),
              let primaryHeight = ScreenGeometry.primaryHeight,
              let screen = ScreenGeometry.screenFrame(containing: CGPoint(x: caret.minX, y: caret.midY), visible: false)
        else {
            hide()
            return false
        }
        let inline = GhostLayout.drawsAtCaret(snapshot)
        var snapshot = snapshot
        if inline, snapshot.style.backgroundColor == nil {
            backgrounds.sample(snapshot)
            snapshot.style.backgroundColor = backgrounds.color(for: snapshot)
        }
        let font = fonts.font(for: snapshot.style, caretHeight: caret.height)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font.font,
            .foregroundColor: Self.ghostColor(snapshot.style, appearance: appearance),
        ]
        let placed: (NSAttributedString, GhostPlacement)? =
            if !inline {
                besideFieldText(text, snapshot: snapshot, font: font)
            } else if multiline || GhostLayout.runsPastLineEnd(text, snapshot: snapshot, screen: screen, font: font.font) {
                multilineText(text, snapshot: snapshot, screen: screen, font: font, attributes: attributes, hint: hint)
            } else {
                singleLineText(text, snapshot: snapshot, screen: screen, font: font, attributes: attributes, hint: hint)
            }
        guard let (string, placement) = placed else {
            hide()
            return false
        }
        let panel = Self.usable(ghostPanel) ?? makeGhostPanel()
        let frame = placement.frame.flippedVertically(primaryScreenHeight: primaryHeight)
        if panel.frame != frame {
            panel.setFrame(frame, display: false)
        }
        ghostView.update(
            text: string, in: placement.textRect, clip: placement.textClip, backdrops: placement.backdrops, hint: placement.hint
        )
        if !panel.isVisible {
            reveal(panel, fading: ghostView)
        }
        lastShown = (text, snapshot, multiline, hint)
        return true
    }

    public func hide() {
        lastShown = nil
        guard let ghostPanel, ghostPanel.isVisible else { return }
        ghostView.layer?.removeAnimation(forKey: Self.fadeKey)
        ghostPanel.orderOut(nil)
    }

    /// Underlines each word it can place; fades them out after `fadeAfter`. The number of words underlined.
    @discardableResult
    public func showMarks(_ targets: [MarkTarget], style: MarkStyle, for snapshot: FieldSnapshot, fadeAfter: Duration? = nil) -> Int {
        let caret = snapshot.caretRect
        guard Self.isPlaceable(caret), GhostLayout.drawsAtCaret(snapshot), let primaryHeight = ScreenGeometry.primaryHeight else {
            hideMarks()
            return 0
        }
        let font = fonts.font(for: snapshot.style, caretHeight: caret.height).font
        let rects = targets.compactMap {
            MarkLayout.rect(for: $0, caret: caret, field: snapshot.fieldFrame, direction: snapshot.direction, font: font)
        }
        guard let frame = MarkLayout.frame(for: rects) else {
            hideMarks()
            return 0
        }
        marksFade?.cancel()
        let panel = Self.usable(marksPanel) ?? makePanel(marksView, store: \.marksPanel)
        panel.setFrame(frame.flippedVertically(primaryScreenHeight: primaryHeight), display: false)
        marksView.frame = panel.contentView?.bounds ?? .zero
        marksView.layer?.removeAllAnimations()
        marksView.layer?.opacity = 1
        marksView.update(rects.map { ($0.offsetBy(dx: -frame.minX, dy: -frame.minY), style) })
        if !panel.isVisible {
            reveal(panel, fading: marksView, duration: Self.chromeFadeInDuration)
        }
        if let fadeAfter {
            marksFade = Task { [weak self] in
                do {
                    try await Task.sleep(for: fadeAfter - .milliseconds(Int(Self.marksFadeOutDuration * 1000)))
                } catch {
                    return
                }
                self?.fadeOutMarks()
            }
        }
        return rects.count
    }

    public func hideMarks() {
        marksFade?.cancel()
        marksFade = nil
        guard let marksPanel, marksPanel.isVisible else { return }
        marksView.layer?.removeAllAnimations()
        marksPanel.orderOut(nil)
    }

    private func fadeOutMarks() {
        guard let layer = marksView.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            hideMarks()
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = Self.marksFadeOutDuration
        layer.opacity = 0
        layer.add(fade, forKey: Self.fadeKey)
        marksFade = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int(Self.marksFadeOutDuration * 1000)))
            } catch {
                return
            }
            self?.hideMarks()
        }
    }

    /// The fixed text in a card below the caret's line, from where the line starts.
    @discardableResult
    public func showFixPreview(_ preview: FixPreview, keys: [String], for snapshot: FieldSnapshot) -> Bool {
        let font = fonts.font(for: snapshot.style, caretHeight: snapshot.caretRect.height).font
        let line = PreviewLayout.line(snapshot, lineWidth: GhostLayout.textWidth(PreviewLayout.lineText(snapshot.textBefore), font: font))
        guard Self.isPlaceable(line), let primaryHeight = ScreenGeometry.primaryHeight,
              let screen = ScreenGeometry.screenFrame(containing: CGPoint(x: line.minX, y: line.midY), visible: true)
        else {
            hideFixPreview()
            return false
        }
        previewView.configure(preview, keys: keys, font: font, direction: snapshot.direction)
        let frame = ChromeLayout.below(previewView.preferredSize, anchor: line, screen: screen, direction: snapshot.direction)
        let panel = Self.usable(previewPanel) ?? makePanel(previewView, store: \.previewPanel, shadow: true)
        panel.setFrame(frame.flippedVertically(primaryScreenHeight: primaryHeight), display: true)
        previewView.frame = panel.contentView?.bounds ?? .zero
        panel.invalidateShadow()
        if !panel.isVisible {
            reveal(panel, fading: previewView, duration: Self.chromeFadeInDuration)
        }
        return true
    }

    public func hideFixPreview() {
        guard let previewPanel, previewPanel.isVisible else { return }
        previewView.layer?.removeAnimation(forKey: Self.fadeKey)
        previewPanel.orderOut(nil)
    }

    @discardableResult
    public func showBadge(_ badge: Badge, near anchor: CGRect, direction: WritingDirection) -> Bool {
        guard Self.isPlaceable(anchor), let primaryHeight = ScreenGeometry.primaryHeight,
              let screen = ScreenGeometry.screenFrame(containing: CGPoint(x: anchor.minX, y: anchor.midY), visible: true)
        else {
            hideBadge()
            return false
        }
        badgeView.configure(badge)
        let frame = ChromeLayout.below(badgeView.preferredSize, anchor: anchor, screen: screen, direction: direction)
        let panel = Self.usable(badgePanel) ?? makePanel(badgeView, store: \.badgePanel, shadow: true)
        panel.setFrame(frame.flippedVertically(primaryScreenHeight: primaryHeight), display: true)
        badgeView.frame = panel.contentView?.bounds ?? .zero
        panel.invalidateShadow()
        if !panel.isVisible {
            reveal(panel, fading: badgeView, duration: Self.chromeFadeInDuration)
        }
        return true
    }

    public func hideBadge() {
        guard let badgePanel, badgePanel.isVisible else { return }
        badgeView.layer?.removeAnimation(forKey: Self.fadeKey)
        badgePanel.orderOut(nil)
    }

    /// A row of emoji under the typed `:query`, its cells starting below the colon.
    @discardableResult
    public func showEmojiStrip(
        _ choices: [EmojiChoice], selected: Int, query: String, key: String, for snapshot: FieldSnapshot,
        onSelect: @escaping @MainActor (Int) -> Void
    ) -> Bool {
        let anchor = PopupAnchor.rect(for: snapshot)
        guard !choices.isEmpty, Self.isPlaceable(anchor), let primaryHeight = ScreenGeometry.primaryHeight,
              let screen = ScreenGeometry.screenFrame(containing: CGPoint(x: anchor.minX, y: anchor.midY), visible: true)
        else {
            hideEmojiStrip()
            return false
        }
        emojiView.configure(choices, selected: selected, query: query, key: key, direction: snapshot.direction, onSelect: onSelect)
        let line = GhostLayout.drawsAtCaret(snapshot)
            ? EmojiLayout.queryLine(
                caret: anchor,
                queryWidth: GhostLayout.textWidth(":" + query, font: fonts.font(for: snapshot.style, caretHeight: anchor.height).font),
                direction: snapshot.direction
            )
            : anchor
        let frame = ChromeLayout.below(emojiView.preferredSize, anchor: line, screen: screen, direction: snapshot.direction)
        let panel = Self.usable(emojiPanel) ?? makePanel(emojiView, store: \.emojiPanel, acceptsMouse: true, shadow: true)
        panel.setFrame(frame.flippedVertically(primaryScreenHeight: primaryHeight), display: true)
        emojiView.frame = panel.contentView?.bounds ?? .zero
        panel.invalidateShadow()
        if !panel.isVisible {
            reveal(panel, fading: emojiView, duration: Self.chromeFadeInDuration)
        }
        return true
    }

    public func hideEmojiStrip() {
        guard let emojiPanel, emojiPanel.isVisible else { return }
        emojiView.layer?.removeAnimation(forKey: Self.fadeKey)
        emojiPanel.orderOut(nil)
    }

    /// AppKit can keep a panel as visible after the window server has ordered it out, and then never orders it in
    /// again: such a panel is closed so that the caller makes a new one.
    private static func usable(_ panel: OverlayPanel?) -> OverlayPanel? {
        guard let panel else { return nil }
        guard panel.isVisible, !isOnScreen(panel) else { return panel }
        log.error("Replacing an overlay panel that the window server does not show")
        panel.close()
        return nil
    }

    static func isOnScreen(_ window: NSWindow) -> Bool {
        // The window server reads the IDs as the array's raw values: an array of numbers matches no window.
        var id = UnsafeRawPointer(bitPattern: UInt(window.windowNumber))
        guard let ids = CFArrayCreate(nil, &id, 1, nil),
              let info = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]]
        else { return false }
        return info.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// Capture reports a zero rect when it found no caret; drawn as is, it lands at the screen's corner.
    private static func isPlaceable(_ caret: CGRect) -> Bool {
        caret.height > 0 && caret.minX.isFinite && caret.minY.isFinite && caret.origin != .zero
    }

    private func singleLineText(
        _ text: String,
        snapshot: FieldSnapshot,
        screen: CGRect,
        font: GhostFont,
        attributes: [NSAttributedString.Key: Any],
        hint: String?
    ) -> (NSAttributedString, GhostPlacement)? {
        guard var placement = GhostLayout.singleLine(
            caret: snapshot.caretRect,
            field: snapshot.fieldFrame,
            screen: screen,
            direction: snapshot.direction,
            font: font
        ) else { return nil }
        var attributes = attributes
        attributes[.paragraphStyle] = GhostLayout.singleLineParagraph(snapshot.direction)
        let range = placement.frame.minX...placement.frame.maxX
        guard let rest = GhostLayout.restOfLine(
            snapshot,
            range: range,
            font: font.font,
            suggestionWidth: GhostLayout.textWidth(text, font: font.font)
        ) else {
            let shown = GhostLayout.fitting(
                text, caret: snapshot.caretRect, placement: placement, direction: snapshot.direction, font: font.font
            )
            guard shown.contains(where: { !$0.isWhitespace }) else { return nil }
            if let hint, let color = attributes[.foregroundColor] as? NSColor,
               let origin = GhostLayout.hintOrigin(
                   key: hint, textWidth: GhostLayout.textWidth(shown, font: font.font), caret: snapshot.caretRect,
                   placement: placement, lineHeight: font.lineHeight, direction: snapshot.direction
               ) {
                placement.hint = GhostHint(key: hint, origin: origin, color: color)
            }
            return (NSAttributedString(string: shown, attributes: attributes), placement)
        }
        let string = NSMutableAttributedString(string: text, attributes: attributes)
        let (backdrop, hostColor) = pushAside(snapshot, restWidth: rest.hiddenWidth, placement: placement, font: font)
        attributes[.foregroundColor] = hostColor
        string.append(NSAttributedString(string: rest.pushed, attributes: attributes))
        placement.backdrops.append(backdrop)
        return (string, placement)
    }

    private func pushAside(
        _ snapshot: FieldSnapshot,
        restWidth: CGFloat,
        placement: GhostPlacement,
        font: GhostFont
    ) -> (GhostBackdrop, hostColor: NSColor) {
        let background = background(for: snapshot)
        let rect = GhostLayout.backdropRect(
            caret: snapshot.caretRect,
            frame: placement.frame,
            restWidth: restWidth,
            clip: placement.textClip,
            direction: snapshot.direction,
            font: font
        )
        return (GhostBackdrop(rect: rect, color: background), Self.hostTextColor(snapshot.style, background: background))
    }

    private func background(for snapshot: FieldSnapshot) -> NSColor {
        snapshot.style.backgroundColor.map(Self.nsColor)
            ?? Self.unsampledBackground(for: snapshot.style, appBackground: Self.fallbackBackground)
    }

    /// This app's appearance can differ from the field's, such as a light page under a dark system appearance:
    /// the field's text colour then tells which side its background is on.
    static func unsampledBackground(for style: FieldStyle, appBackground: NSColor) -> NSColor {
        guard let text = style.textColor, text.alpha > 0 else { return appBackground }
        let textIsLight = prefersBlack(nsColor(text))
        guard textIsLight == prefersBlack(appBackground) else { return appBackground }
        let white: CGFloat = textIsLight ? 0.12 : 1
        return NSColor(srgbRed: white, green: white, blue: white, alpha: 1)
    }

    /// Native text views draw on the text background colour; used until a screen sample arrives.
    private static var fallbackBackground: NSColor {
        NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .textBackgroundColor
    }

    private static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }

    static func hostTextColor(_ style: FieldStyle, background: NSColor) -> NSColor {
        if let color = style.textColor, color.alpha > 0 {
            let ink = nsColor(color)
            let a = luminance(ink) + 0.05
            let b = luminance(background) + 0.05
            if max(a, b) / min(a, b) >= 4.5 { return ink }
        }
        return NSColor(white: prefersBlack(background) ? 0 : 1, alpha: 1)
    }

    private static func prefersBlack(_ background: NSColor) -> Bool {
        let light = luminance(background) + 0.05
        return light / 0.05 > 1.05 / light
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return luminance(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }

    private static func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Test the colour the user sees after blending. Keep the requested opacity whenever it gives 3:1 contrast.
    private static func readableOpacity(_ opacity: CGFloat, ink: NSColor, background: NSColor) -> CGFloat {
        guard let rgb = ink.usingColorSpace(.sRGB) else { return opacity }
        let base = luminance(background) + 0.05
        func readable(_ alpha: CGFloat) -> Bool {
            let blended = luminance(
                background.redComponent * (1 - alpha) + rgb.redComponent * alpha,
                background.greenComponent * (1 - alpha) + rgb.greenComponent * alpha,
                background.blueComponent * (1 - alpha) + rgb.blueComponent * alpha
            ) + 0.05
            return max(base, blended) >= 3 * min(base, blended)
        }
        if readable(opacity) { return opacity }
        var low = opacity
        var high: CGFloat = 1
        while high - low > 1 / 255 {
            let mid = (low + high) / 2
            if readable(mid) { high = mid } else { low = mid }
        }
        return high
    }

    private func multilineText(
        _ text: String,
        snapshot: FieldSnapshot,
        screen: CGRect,
        font: GhostFont,
        attributes: [NSAttributedString.Key: Any],
        hint: String?
    ) -> (NSAttributedString, GhostPlacement)? {
        let caret = snapshot.caretRect
        guard let range = GhostLayout.horizontalRange(
            caret: caret,
            field: snapshot.fieldFrame,
            screen: screen,
            direction: snapshot.direction
        ) else { return nil }
        let inset = GhostLayout.lineStartInset(snapshot, range: range, font: font.font)
        let paragraph = GhostLayout.multilineParagraph(
            caret: caret,
            range: range,
            inset: inset,
            direction: snapshot.direction,
            font: font
        )
        let width = range.upperBound - range.lowerBound
        let firstLineRoom = width - paragraph.firstLineHeadIndent + paragraph.tailIndent
        let ghost = GhostLayout.wrappingFirstWord(text, font: font.font, room: firstLineRoom)
        let rest = GhostLayout.restOfLine(snapshot, range: range, font: font.font, suggestionWidth: 0)
        let reflows = rest != nil && GhostLayout.wrapsLines(snapshot)
        let pushed = reflows ? GhostLayout.paragraphTail(snapshot, width: width, font: font.font) : rest?.pushed ?? ""
        let string = NSMutableAttributedString(
            attributedString: GhostLayout.multilineString(ghost + pushed, attributes: attributes, paragraph: paragraph)
        )
        let height = string.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        ).height
        guard var placement = GhostLayout.multiline(caret: caret, range: range, screen: screen, font: font, textHeight: height)
        else { return nil }
        if let rest {
            let (backdrop, hostColor) = pushAside(snapshot, restWidth: rest.hiddenWidth, placement: placement, font: font)
            let pushedLength = (pushed as NSString).length
            string.addAttribute(
                .foregroundColor,
                value: hostColor,
                range: NSRange(location: string.length - pushedLength, length: pushedLength)
            )
            placement.backdrops.append(backdrop)
            if reflows, let cover = GhostLayout.reflowCover(
                string, ghostLength: (ghost as NSString).length, placement: placement, field: snapshot.fieldFrame, inset: inset
            ) {
                placement.textClip.size.height = cover.clipBottom - placement.textClip.minY
                placement.backdrops.append(GhostBackdrop(rect: cover.rect, color: backdrop.color))
            }
        } else if let hint, !ghost.contains(where: \.isNewline), let color = attributes[.foregroundColor] as? NSColor {
            let textWidth = GhostLayout.textWidth(ghost, font: font.font)
            if textWidth + GhostLayout.hintGap + Keycap.width(hint) <= firstLineRoom,
               let origin = GhostLayout.hintOrigin(
                   key: hint, textWidth: textWidth, caret: caret, placement: placement, lineHeight: font.lineHeight,
                   direction: snapshot.direction
               ) {
                placement.hint = GhostHint(key: hint, origin: origin, color: color)
            }
        }
        if snapshot.wrapsLines, snapshot.fieldFrame.height >= 1,
           let below = GhostLayout.belowFieldRect(string, placement: placement, field: snapshot.fieldFrame) {
            placement.backdrops.insert(GhostBackdrop(rect: below, color: background(for: snapshot)), at: 0)
        }
        return (string, placement)
    }

    /// Drawn over whatever lies next to the field, so on the system's text colours rather than the field's.
    private func besideFieldText(
        _ text: String,
        snapshot: FieldSnapshot,
        font: GhostFont
    ) -> (NSAttributedString, GhostPlacement)? {
        let field = snapshot.fieldFrame
        let text = String(text.drop(while: \.isWhitespace))
        guard !text.isEmpty,
              let screen = ScreenGeometry.screenFrame(containing: CGPoint(x: field.midX, y: field.midY), visible: true)
        else { return nil }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.baseWritingDirection = snapshot.direction == .leftToRight ? .leftToRight : .rightToLeft
        paragraph.alignment = snapshot.direction == .leftToRight ? .left : .right
        let string = NSAttributedString(string: text, attributes: [
            .font: font.font,
            .foregroundColor: NSColor.textColor.withAlphaComponent(appearance.opacity),
            .paragraphStyle: paragraph,
        ])
        let maxWidth = min(field.width, screen.width) - 2 * GhostLayout.besideFieldPadding.width
        guard maxWidth >= 1 else { return nil }
        let size = string.boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        ).size
        guard let placement = GhostLayout.besideField(
            textSize: CGSize(width: min(size.width.rounded(.up), maxWidth), height: size.height.rounded(.up)),
            lineHeight: font.lineHeight,
            field: field,
            screen: screen,
            direction: snapshot.direction,
            background: .textBackgroundColor
        ) else { return nil }
        return (string, placement)
    }

    static func ghostColor(_ style: FieldStyle, appearance: OverlayAppearance) -> NSColor {
        let opacity = appearance.opacity
        if let background = style.backgroundColor.map(nsColor) {
            let ink = hostTextColor(appearance.useFieldColor ? style : FieldStyle(), background: background)
            return ink.withAlphaComponent(readableOpacity(opacity, ink: ink, background: background))
        }
        let color = appearance.useFieldColor ? style.textColor.flatMap { $0.alpha > 0 ? $0 : nil } : nil
        guard let color else {
            // With neither colour available, transparency pulls grey towards an unknown background.
            return NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        }
        if color.red != color.green || color.green != color.blue {
            return nsColor(color).withAlphaComponent(color.alpha * opacity)
        }
        // Neutral text can reflect the system theme instead of the field.
        // Half-grey needs twice the opacity to give the same change on both black and white.
        let gray = color.red > 0.5 ? max(0.5, opacity) : min(0.5, 1 - opacity)
        return NSColor(srgbRed: gray, green: gray, blue: gray, alpha: min(1, opacity * 2))
    }

    private func reveal(_ panel: NSPanel, fading view: NSView, duration: CFTimeInterval = GhostOverlay.fadeInDuration) {
        panel.orderFrontRegardless()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        layer.add(fade, forKey: Self.fadeKey)
    }

    private func makeGhostPanel() -> OverlayPanel {
        let panel = OverlayPanel(acceptsMouse: false)
        panel.contentView = ghostView
        ghostPanel = panel
        return panel
    }

    private func makePanel(
        _ view: NSView, store: ReferenceWritableKeyPath<GhostOverlay, OverlayPanel?>, acceptsMouse: Bool = false, shadow: Bool = false
    ) -> OverlayPanel {
        let panel = OverlayPanel(acceptsMouse: acceptsMouse, shadow: shadow)
        panel.contentView = view
        self[keyPath: store] = panel
        return panel
    }
}

@MainActor
enum EmojiLayout {
    /// The caret's line from where `:query` starts, so the strip's first cell sits under the colon.
    static func queryLine(caret: CGRect, queryWidth: CGFloat, direction: WritingDirection) -> CGRect {
        switch direction {
        case .leftToRight:
            CGRect(x: caret.minX - queryWidth - EmojiStripView.inset, y: caret.minY, width: queryWidth, height: caret.height)
        case .rightToLeft:
            CGRect(x: caret.maxX, y: caret.minY, width: queryWidth + EmojiStripView.inset, height: caret.height)
        }
    }
}

enum PreviewLayout {
    static func lineText(_ textBefore: String) -> String {
        String(textBefore.reversed().prefix { !$0.isNewline }.reversed())
    }

    /// The caret's line from its start, as far as the field reaches; the field itself when the caret is a guess.
    static func line(_ snapshot: FieldSnapshot, lineWidth: CGFloat) -> CGRect {
        let caret = snapshot.caretRect
        let field = snapshot.fieldFrame
        guard GhostLayout.drawsAtCaret(snapshot) else { return field }
        let known = field.width > 0 && field.height > 0
        switch snapshot.direction {
        case .leftToRight:
            let start = known ? max(field.minX, caret.minX - lineWidth) : caret.minX
            return CGRect(x: start, y: caret.minY, width: caret.maxX - start, height: caret.height)
        case .rightToLeft:
            let end = known ? min(field.maxX, caret.maxX + lineWidth) : caret.maxX
            return CGRect(x: caret.minX, y: caret.minY, width: end - caret.minX, height: caret.height)
        }
    }
}
