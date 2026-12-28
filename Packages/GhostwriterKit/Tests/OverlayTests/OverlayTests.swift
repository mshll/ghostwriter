import AppKit
import GWCore
import Testing
@testable import Overlay

@MainActor @Suite struct GhostOverlayPlacementTests {
    private func snapshot(caret: CGRect, field: CGRect) -> FieldSnapshot {
        FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: "Hello",
            textAfter: "",
            caretRect: caret,
            fieldFrame: field
        )
    }

    @Test func zeroCaretIsNotShown() {
        let overlay = GhostOverlay()
        #expect(!overlay.show(" world", for: snapshot(caret: .zero, field: CGRect(x: 100, y: 100, width: 400, height: 40))))
        #expect(!overlay.isVisible)
    }

    @Test func caretOutsideTheFieldIsNotShown() {
        let overlay = GhostOverlay()
        let field = CGRect(x: 100, y: 100, width: 400, height: 40)
        #expect(!overlay.show(" world", for: snapshot(caret: CGRect(x: 100, y: 600, width: 1, height: 18), field: field)))
        #expect(!overlay.isVisible)
    }

    @Test func emojiStripNeedsChoicesAndACaret() {
        let overlay = GhostOverlay()
        let field = CGRect(x: 100, y: 100, width: 400, height: 40)
        let placed = snapshot(caret: CGRect(x: 100, y: 100, width: 1, height: 18), field: field)
        #expect(!overlay.showEmojiStrip([], selected: 0, query: "fi", key: "tab", for: placed) { _ in })
        let choice = EmojiChoice(emoji: "🔥", name: "fire")
        #expect(!overlay.showEmojiStrip([choice], selected: 0, query: "fi", key: "tab", for: snapshot(caret: .zero, field: field)) { _ in })
        #expect(!overlay.isEmojiStripVisible)
    }

    @Test func keycapFollowsAGhostThatFitsOnTheCaretLine() {
        let field = CGRect(x: 100, y: 100, width: 400, height: 200)
        let caret = CGRect(x: 160, y: 104, width: 1, height: 16)
        let overlay = GhostOverlay()
        defer { overlay.hide() }
        #expect(overlay.show(" world", for: snapshot(caret: caret, field: field), multiline: true, hint: "tab"))
        #expect(overlay.ghostView.hint?.key == "tab")
        #expect(overlay.show(" world", for: snapshot(caret: caret, field: field), multiline: false, hint: "tab"))
        #expect(overlay.ghostView.hint?.key == "tab")
        let long = String(repeating: " and then some more words", count: 8)
        #expect(overlay.show(long, for: snapshot(caret: caret, field: field), multiline: true, hint: "tab"))
        #expect(overlay.ghostView.hint == nil)
    }

    @Test func multilineGhostMidLineCoversTheRestOfTheCaretLine() throws {
        let field = CGRect(x: 100, y: 100, width: 300, height: 200)
        let caret = CGRect(x: 380, y: 140, width: 1, height: 16)
        var midLine = snapshot(caret: caret, field: field)
        midLine.textAfter = "."
        let draft = " and I will send the full report with the numbers to the whole team on Friday morning."
        let overlay = GhostOverlay()
        #expect(overlay.show(draft, for: midLine, multiline: true))
        defer { overlay.hide() }
        let view = overlay.ghostView
        #expect(view.bounds.height > caret.height * 3)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let panelTop = try #require(NSScreen.screens.first).frame.height - (try #require(view.window).frame.maxY)
        let caretLine = Int((caret.minY - panelTop) * scale)..<Int((caret.maxY - panelTop) * scale)
        func covered(from x: CGFloat) -> Bool {
            let columns = Int((x - field.minX) * scale)..<Int((x + 6 - field.minX) * scale)
            return caretLine.contains { y in
                columns.allSatisfy { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.99 }
            }
        }
        #expect(covered(from: caret.maxX + 1))
        #expect(!covered(from: caret.minX - 20))
    }

    @Test func midLineGhostThatWrapsCoversTheLinesItReflows() throws {
        let field = CGRect(x: 100, y: 100, width: 300, height: 200)
        let caret = CGRect(x: 360, y: 104, width: 1, height: 16)
        var midLine = snapshot(caret: caret, field: field)
        midLine.wrapsLines = true
        midLine.textAfter = " the recording is being made with the stock tool on this Mac.\nNext paragraph"
        let overlay = GhostOverlay()
        #expect(overlay.show(" you can be sure that this is a screen", for: midLine))
        defer { overlay.hide() }
        let view = overlay.ghostView
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let panelTop = try #require(view.window).frame.maxY
        let primaryHeight = try #require(NSScreen.screens.first).frame.height
        func opaque(x: CGFloat, y: CGFloat) -> Bool {
            let px = Int((x - field.minX) * scale)
            let py = Int((y - (primaryHeight - panelTop)) * scale)
            guard (0..<rep.pixelsWide).contains(px), (0..<rep.pixelsHigh).contains(py) else { return false }
            return (rep.colorAt(x: px, y: py)?.alphaComponent ?? 0) > 0.99
        }
        let secondLine = caret.maxY + caret.height / 2
        #expect(opaque(x: field.maxX - 12, y: secondLine))
        #expect(opaque(x: field.minX + 12, y: secondLine))
        #expect(!opaque(x: field.maxX - 12, y: caret.maxY + caret.height * 6))
    }

    @Test func pushedTextWithoutAFieldColorIsFullStrength() {
        let dark = GhostOverlay.hostTextColor(FieldStyle(), background: NSColor(white: 0.12, alpha: 1))
        let light = GhostOverlay.hostTextColor(FieldStyle(), background: NSColor(white: 0.95, alpha: 1))
        #expect(dark.whiteComponent == 1 && dark.alphaComponent == 1)
        #expect(light.whiteComponent == 0 && light.alphaComponent == 1)
    }

    @Test func darkFieldRejectsBlackTextReportedByTheApp() throws {
        let style = FieldStyle(textColor: RGBAColor(red: 0, green: 0, blue: 0))
        let dark = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1)
        let ink = try #require(GhostOverlay.hostTextColor(style, background: dark).usingColorSpace(.sRGB))
        #expect(ink.redComponent > 0.9)
    }

    @Test func unsampledCoverContrastsWithTheFieldTextColor() {
        let darkApp = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1)
        let lightApp = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let darkText = FieldStyle(textColor: RGBAColor(red: 0.1, green: 0.1, blue: 0.1))
        let lightText = FieldStyle(textColor: RGBAColor(red: 0.9, green: 0.9, blue: 0.9))
        #expect(GhostOverlay.unsampledBackground(for: darkText, appBackground: darkApp).redComponent > 0.9)
        #expect(GhostOverlay.unsampledBackground(for: lightText, appBackground: lightApp).redComponent < 0.2)
        #expect(GhostOverlay.unsampledBackground(for: darkText, appBackground: lightApp) == lightApp)
        #expect(GhostOverlay.unsampledBackground(for: lightText, appBackground: darkApp) == darkApp)
        #expect(GhostOverlay.unsampledBackground(for: FieldStyle(), appBackground: darkApp) == darkApp)
    }

    @Test(arguments: [0.3, 0.7])
    func opacityAppliesWithAndWithoutAFieldColor(opacity: Double) {
        var appearance = OverlayAppearance()
        appearance.opacity = opacity
        let red = FieldStyle(textColor: RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.8))
        #expect(abs(GhostOverlay.ghostColor(red, appearance: appearance).alphaComponent - 0.8 * opacity) < 0.001)
        let field = FieldStyle(backgroundColor: RGBAColor(red: 0, green: 0, blue: 0))
        let alpha = GhostOverlay.ghostColor(field, appearance: appearance).alphaComponent
        #expect(abs(alpha - max(opacity, 90.0 / 255)) < 1.0 / 255)
    }

    @Test(arguments: [false, true])
    func suggestionAndHintContrastWithTheField(dark: Bool) throws {
        let level = dark ? 0.15 : 0.95
        let background = RGBAColor(red: level, green: level, blue: level)
        var line = snapshot(caret: CGRect(x: 160, y: 104, width: 1, height: 16), field: CGRect(x: 100, y: 100, width: 400, height: 80))
        let overlay = GhostOverlay()
        defer { overlay.hide() }
        for text in [nil, background, RGBAColor(red: 1 - level, green: 1 - level, blue: 1 - level, alpha: 0.1)] {
            line.style = FieldStyle(textColor: text, backgroundColor: background)
            for multiline in [false, true] {
                #expect(overlay.show(" world", for: line, multiline: multiline, hint: "tab"))
                let ink = try #require(overlay.ghostView.hint?.color.usingColorSpace(.sRGB))
                #expect(dark ? ink.redComponent > 0.8 : ink.redComponent < 0.2)
                #expect(abs(ink.alphaComponent - overlay.appearance.opacity) < 0.001)
            }
        }
    }

    @Test func darkComposerKeepsLowOpacitySuggestionsReadable() throws {
        var appearance = OverlayAppearance()
        appearance.opacity = 0.26
        let gray = 54.0 / 255
        let field = FieldStyle(backgroundColor: RGBAColor(red: gray, green: gray, blue: gray))
        let ink = try #require(GhostOverlay.ghostColor(field, appearance: appearance).usingColorSpace(.sRGB))
        let rendered = gray + (ink.redComponent - gray) * ink.alphaComponent
        // The first 8-bit grey with 3:1 contrast on the ChatGPT composer.
        #expect((rendered * 255).rounded() == 127)
        let unsampled = GhostOverlay.ghostColor(FieldStyle(), appearance: appearance)
        #expect(unsampled.redComponent == 0.5 && unsampled.alphaComponent == 1)
    }

    @Test func unknownThemeStaysVisibleOnBlackAndWhite() {
        let appearance = OverlayAppearance()
        for color in [RGBAColor(red: 0, green: 0, blue: 0), RGBAColor(red: 1, green: 1, blue: 1)] {
            let ink = GhostOverlay.ghostColor(FieldStyle(textColor: color), appearance: appearance)
            #expect(abs(ink.redComponent * ink.alphaComponent - appearance.opacity) < 0.001)
            #expect(abs((1 - ink.redComponent) * ink.alphaComponent - appearance.opacity) < 0.001)
        }
    }
}

@Suite struct BackgroundSamplerTests {
    @Test func dominantColorIgnoresMinorityTextPixels() throws {
        var pixels: [UInt8] = []
        for index in 0..<100 {
            pixels += index < 70 ? [30, 30, 30, 255] : [235, 235, 235, 255]
        }
        let color = try #require(BackgroundSampler.dominantColor(rgba: pixels))
        #expect(abs(color.red - 30.0 / 255) < 0.001 && abs(color.blue - 30.0 / 255) < 0.001)
    }

    @Test func dominantColorOfNothingIsNil() {
        #expect(BackgroundSampler.dominantColor(rgba: [UInt8]()) == nil)
    }

    @Test func opaqueLettersOnGlassAreNotTheBackground() {
        let pixels: [UInt8] = [20, 20, 20, 180, 20, 20, 20, 180, 255, 255, 255, 255]
        #expect(BackgroundSampler.dominantColor(rgba: pixels) == nil)
    }

    @Test @MainActor func restOfLineOnlyMidLine() {
        var snapshot = FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: "The meeting is",
            textAfter: "",
            caretRect: CGRect(x: 110, y: 45, width: 1, height: 14),
            fieldFrame: CGRect(x: 100, y: 40, width: 300, height: 24)
        )
        let rest = { GhostLayout.restOfLine(snapshot, range: 100...400, font: .systemFont(ofSize: 12), suggestionWidth: 30)?.pushed }
        snapshot.textAfter = " Tuesday at noon.\nNext line"
        #expect(rest() == " Tuesday at noon.")
        snapshot.textAfter = "\nNext line"
        #expect(rest() == nil)
        snapshot.textAfter = "   "
        #expect(rest() == nil)
        snapshot.direction = .rightToLeft
        snapshot.textAfter = " يوم الثلاثاء\nسطر"
        #expect(rest() == " يوم الثلاثاء")
    }

    private let smallFont = GhostFont(font: .systemFont(ofSize: 10), baselineOffset: 9, lineHeight: 12)

    @Test func backdropCoversTheRestOfTheLineOnly() {
        let caret = CGRect(x: 110, y: 52, width: 1, height: 14)
        let frame = CGRect(x: 100, y: 40, width: 300, height: 40)
        let clip = CGRect(x: 0, y: 0, width: 296, height: 40)
        let backdrop = { (restWidth: CGFloat) in
            GhostLayout.backdropRect(
                caret: caret, frame: frame, restWidth: restWidth, clip: clip, direction: .leftToRight, font: self.smallFont
            )
        }
        #expect(backdrop(100).minX == 11 && backdrop(100).width == 110)
        #expect(backdrop(1000).minX == 11 && backdrop(1000).width == 285)
    }

    @Test func rightToLeftBackdropCoversTheRestLeftOfTheCaret() {
        let caret = CGRect(x: 300, y: 52, width: 1, height: 14)
        let frame = CGRect(x: 100, y: 40, width: 300, height: 40)
        let clip = CGRect(x: 4, y: 0, width: 296, height: 40)
        let backdrop = { (restWidth: CGFloat) in
            GhostLayout.backdropRect(
                caret: caret, frame: frame, restWidth: restWidth, clip: clip, direction: .rightToLeft, font: self.smallFont
            )
        }
        #expect(backdrop(100).minX == 89 && backdrop(100).width == 110)
        #expect(backdrop(1000).minX == 4 && backdrop(1000).width == 195)
    }

    @Test func backdropCoversDescendersBelowTheCaret() {
        let font = GhostFont(font: .systemFont(ofSize: 20), baselineOffset: 19, lineHeight: 24)
        let caret = CGRect(x: 110, y: 52, width: 1, height: 18)
        let frame = CGRect(x: 100, y: 30, width: 300, height: 60)
        let clip = CGRect(x: 0, y: 0, width: 296, height: 60)
        let rect = GhostLayout.backdropRect(caret: caret, frame: frame, restWidth: 50, clip: clip, direction: .leftToRight, font: font)
        let baseline = GhostLayout.baseline(caret: caret, font: font) - frame.minY
        #expect(rect.minY <= caret.minY - frame.minY && rect.minY <= baseline - font.font.ascender)
        #expect(rect.maxY >= caret.maxY - frame.minY && rect.maxY >= baseline - font.font.descender)
        #expect(rect.maxY > caret.maxY - frame.minY)
    }
}

@MainActor @Suite struct GhostLayoutTests {
    private let font = GhostFont(font: .systemFont(ofSize: 13), baselineOffset: 12, lineHeight: 16)
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let field = CGRect(x: 100, y: 40, width: 300, height: 30)
    private let tallField = CGRect(x: 100, y: 40, width: 300, height: 200)

    @Test func webCharacterBoundsExcludeParagraphLeading() {
        // WebKit range height and baseline measured with a zero-height inline block at 16px.
        for (family, height, baseline) in [("Arial", 17.875, 14.48438), ("Helvetica", 18.0, 14.3125)] {
            var style = FieldStyle(fontName: family, fontSize: 16)
            style.lineLayout = .web
            let font = FontCache().font(for: style, caretHeight: height)
            let caret = CGRect(x: 150, y: 60, width: 1, height: height)
            #expect(abs(GhostLayout.baseline(caret: caret, font: font) - caret.minY - baseline) < 0.05)
        }
    }

    @Test func chatGPTTextMarkerMatchesAcceptedText() {
        var style = FieldStyle(fontSize: 14)
        style.lineLayout = .web
        let font = FontCache().font(for: style, caretHeight: 16)
        let caret = CGRect(x: 867, y: 499, width: 1, height: 16)
        #expect(GhostLayout.baseline(caret: caret, font: font) == 512)
    }

    @Test(arguments: [false, true])
    func suggestionFollowsTheTextKitBaseline(extraSpaceBelow: Bool) throws {
        var style = FieldStyle(fontSize: 16)
        style.lineLayout = .textKit(spacingBelow: extraSpaceBelow ? 4 : 0)
        let font = FontCache().font(for: style, caretHeight: 22)
        let paragraph = NSMutableParagraphStyle()
        if extraSpaceBelow {
            paragraph.lineSpacing = 4
        } else {
            paragraph.minimumLineHeight = font.lineHeight + 4
        }
        let storage = NSTextStorage(string: "Hello world\nNext", attributes: [.font: font.font, .paragraphStyle: paragraph])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: tallField.size)
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let caret = CGRect(x: 160, y: 60, width: 1, height: line.height)
        let expected = caret.minY + layout.location(forGlyphAt: 0).y
        let single = try #require(GhostLayout.singleLine(
            caret: caret, field: tallField, screen: screen, direction: .leftToRight, font: font
        ))
        let wrapped = try #require(GhostLayout.multiline(
            caret: caret, range: 100...400, screen: screen, font: font, textHeight: 60
        ))
        for placement in [single, wrapped] {
            #expect(placement.frame.minY + placement.textRect.minY + font.baselineOffset == expected)
        }
    }

    @Test func ghostSizeFollowsTheFieldAndTheChosenScale() {
        let reported = FieldStyle(fontSize: 16)
        #expect(FontCache.size(for: reported, caretHeight: 30, cellWidth: 7.5) == 16)
        #expect(FontCache.size(for: reported, caretHeight: 30, scale: 1.25) == 20)
        #expect(FontCache.size(for: FieldStyle(), caretHeight: 30, cellWidth: 7.5) == 12)
        #expect(FontCache.size(for: FieldStyle(), caretHeight: 20) == 15.5)
    }

    @Test func ghostTallerThanItsRowIsNotCut() throws {
        let row = CGRect(x: 100, y: 40, width: 300, height: 15)
        let caret = CGRect(x: 150, y: 40, width: 1, height: 15)
        let host = FontCache().font(for: FieldStyle(), caretHeight: 15, cellWidth: 7.5)
        let tall = FontCache().font(for: FieldStyle(), caretHeight: 15, cellWidth: 7.5, scale: 1.4)
        let placed = try #require(GhostLayout.singleLine(
            caret: caret, field: row, screen: screen, direction: .leftToRight, font: tall, hostFont: host
        ))
        #expect(tall.lineHeight > row.height)
        #expect(placed.textClip.minY <= placed.textRect.minY && placed.textClip.maxY >= placed.textRect.minY + tall.lineHeight)
    }

    @Test func unscaledGhostStaysInsideATightField() throws {
        let tight = CGRect(x: 100, y: 40, width: 300, height: 12)
        let caret = CGRect(x: 150, y: 40, width: 1, height: 12)
        let placed = try #require(GhostLayout.singleLine(
            caret: caret, field: tight, screen: screen, direction: .leftToRight, font: font, hostFont: font
        ))
        #expect(font.lineHeight > tight.height && placed.textClip.height == tight.height)
    }

    @Test func fieldWeightAndSlantApply() {
        let style = FieldStyle(fontSize: 16, isBold: true, isItalic: true)
        let georgia = FontCache().font(for: FieldStyle(fontName: "Georgia", fontSize: 16, isBold: true), caretHeight: 18).font
        let system = FontCache().font(for: style, caretHeight: 18).font
        #expect(georgia.familyName == "Georgia" && NSFontManager.shared.traits(of: georgia).contains(.boldFontMask))
        #expect(NSFontManager.shared.traits(of: system).contains([.boldFontMask, .italicFontMask]))
    }

    @Test func endOfLineTextStopsShortOfTheFieldEdge() throws {
        let caret = CGRect(x: 380, y: 47, width: 1, height: 16)
        let ltr = try #require(GhostLayout.singleLine(caret: caret, field: field, screen: screen, direction: .leftToRight, font: font))
        #expect(ltr.frame.minX == 100 && ltr.frame.width == 300)
        #expect(ltr.textClip.minX == 0 && ltr.textClip.maxX == 296)
        let rtl = try #require(GhostLayout.singleLine(caret: caret, field: field, screen: screen, direction: .rightToLeft, font: font))
        #expect(rtl.textClip.minX == 4 && rtl.textClip.maxX == 300)
    }

    @Test func drawingStaysInsideTheField() throws {
        let tight = CGRect(x: 100, y: 47, width: 300, height: 16)
        let caret = CGRect(x: 150, y: 47, width: 1, height: 16)
        let placement = try #require(GhostLayout.singleLine(caret: caret, field: tight, screen: screen, direction: .leftToRight, font: font))
        #expect(placement.textClip.minY == tight.minY - placement.frame.minY)
        #expect(placement.textClip.maxY == tight.maxY - placement.frame.minY)
        let big = GhostFont(font: .systemFont(ofSize: 20), baselineOffset: 19, lineHeight: 24)
        let backdrop = GhostLayout.backdropRect(
            caret: caret, frame: placement.frame, restWidth: 50, clip: placement.textClip, direction: .leftToRight, font: big
        )
        #expect(backdrop.minY == placement.textClip.minY + 1 && backdrop.maxY == placement.textClip.maxY - 1)
    }

    private func snapshot(
        before: String,
        lineTail: String,
        field: CGRect,
        direction: WritingDirection = .leftToRight
    ) -> FieldSnapshot {
        let width = GhostLayout.textWidth(lineTail, font: font.font)
        let caretX = direction == .leftToRight ? field.minX + 5 + width : field.maxX - 5 - width
        return FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: before,
            textAfter: "",
            caretRect: CGRect(x: caretX, y: field.minY + 40, width: 1, height: 16),
            fieldFrame: field,
            direction: direction
        )
    }

    private func inset(_ snapshot: FieldSnapshot) -> CGFloat {
        GhostLayout.lineStartInset(snapshot, range: snapshot.fieldFrame.minX...snapshot.fieldFrame.maxX, font: font.font)
    }

    @Test func insetFromAnUnwrappedLine() {
        let line = snapshot(before: "First paragraph.\nHello there", lineTail: "Hello there", field: tallField)
        #expect(abs(inset(line) - 5) < 0.01)
        let empty = snapshot(before: "First paragraph.\n", lineTail: "", field: tallField)
        #expect(abs(inset(empty) - 5) < 0.01)
    }

    @Test func insetFromASoftWrappedLine() {
        let paragraph = "The meeting moved to Tuesday because the venue was booked for the whole week, so "
        let tail = "please update your calendars and "
        #expect(GhostLayout.textWidth(paragraph + tail, font: font.font) > tallField.width)
        #expect(abs(inset(snapshot(before: paragraph + tail, lineTail: tail, field: tallField)) - 5) < 0.01)
        let arabic = "انتقل الاجتماع إلى يوم الثلاثاء لأن القاعة كانت محجوزة طوال الأسبوع كله، لذلك "
        let arabicTail = "يرجى تحديث التقويم الخاص بكم "
        #expect(GhostLayout.textWidth(arabic + arabicTail, font: font.font) > tallField.width)
        let rtl = snapshot(before: arabic + arabicTail, lineTail: arabicTail, field: tallField, direction: .rightToLeft)
        #expect(abs(inset(rtl) - 5) < 0.01)
    }

    @Test func insetFromAFullLineEndingInAHangingSpace() {
        let text = "Please update your calendars and"
        var line = snapshot(before: "Hello.\n" + text + " ", lineTail: text, field: tallField)
        let textEnd = line.caretRect.minX
        line.caretRect.origin.x += 0.9
        line.visibleTextEnd = textEnd
        #expect(abs(inset(line) - 5) < 0.01)
    }

    @Test(arguments: [WritingDirection.leftToRight, .rightToLeft])
    func softWrappedRestIsCutAtTheLineEnd(direction: WritingDirection) throws {
        let (before, onLine, after) = direction == .leftToRight
            ? ("Hello", " world, this sentence ", "keeps going past the end of the line\nNext")
            : ("مرحبا", " بالعالم، هذه الجملة ", "تستمر إلى ما بعد نهاية السطر\nالتالي")
        let room = GhostLayout.textWidth(onLine.dropLast(), font: font.font) + 2
        let width = 5 + GhostLayout.textWidth(before, font: font.font) + room + 5
        var line = snapshot(before: before, lineTail: before, field: CGRect(x: 100, y: 40, width: width, height: 200), direction: direction)
        line.textAfter = onLine + after
        let range = line.fieldFrame.minX...line.fieldFrame.maxX
        let rest = try #require(GhostLayout.restOfLine(line, range: range, font: font.font, suggestionWidth: 0))
        #expect(rest.pushed == onLine)
        #expect(abs(rest.hiddenWidth - room) < 0.01)
        let lastWord = String(onLine.split(separator: " ").last ?? "")
        let pushed = try #require(GhostLayout.restOfLine(line, range: range, font: font.font, suggestionWidth: 20))
        #expect(onLine.hasPrefix(pushed.pushed) && !pushed.pushed.contains(lastWord))
        #expect(abs(pushed.hiddenWidth - room) < 0.01)
        // A single-line field scrolls instead of wrapping: the whole rest is pushed aside.
        line.fieldFrame.size.height = 30
        let wholeRest = String(line.textAfter.prefix { !$0.isNewline })
        #expect(GhostLayout.restOfLine(line, range: range, font: font.font, suggestionWidth: 20)?.pushed == wholeRest)
    }

    @Test func midLineSuggestionPastTheLineEndWraps() {
        let suggestion = ", October 18 at noon"
        let room = GhostLayout.textWidth(suggestion, font: font.font) - 10
        let width = 5 + GhostLayout.textWidth("Friday", font: font.font) + room + 5
        var line = snapshot(before: "Friday", lineTail: "Friday", field: CGRect(x: 100, y: 40, width: width, height: 200))
        line.textAfter = "."
        #expect(GhostLayout.runsPastLineEnd(suggestion, snapshot: line, screen: screen, font: font.font))
        #expect(!GhostLayout.runsPastLineEnd(", October", snapshot: line, screen: screen, font: font.font))
        var lineEnd = line
        lineEnd.textAfter = "\nThanks"
        #expect(GhostLayout.runsPastLineEnd(suggestion, snapshot: lineEnd, screen: screen, font: font.font))
        var singleLineField = line
        singleLineField.fieldFrame.size.height = 30
        singleLineField.caretRect.origin.y = singleLineField.fieldFrame.minY + 7
        #expect(!GhostLayout.runsPastLineEnd(suggestion, snapshot: singleLineField, screen: screen, font: font.font))
    }

    private func oneLineTextArea(before: String, wraps: Bool = true) -> FieldSnapshot {
        let field = CGRect(x: 100, y: 40, width: 300, height: 30)
        var snapshot = snapshot(before: before, lineTail: before, field: field)
        snapshot.caretRect.origin.y = field.minY + 7
        snapshot.wrapsLines = wraps
        return snapshot
    }

    @Test func suggestionPastTheEndOfAOneLineTextAreaWraps() {
        let line = oneLineTextArea(before: "The plan is")
        let long = " to ship the redesign next week and gather feedback"
        #expect(GhostLayout.runsPastLineEnd(long, snapshot: line, screen: screen, font: font.font))
        #expect(!GhostLayout.runsPastLineEnd(" to ship", snapshot: line, screen: screen, font: font.font))
        #expect(!GhostLayout.runsPastLineEnd(long, snapshot: oneLineTextArea(before: "The plan is", wraps: false), screen: screen, font: font.font))
    }

    @Test func suggestionPastTheEndOfATwoLineFieldWraps() {
        var line = oneLineTextArea(before: "The plan is", wraps: false)
        line.fieldFrame.size.height = 36
        line.caretRect.origin.y = line.fieldFrame.minY + 18
        #expect(GhostLayout.runsPastLineEnd(" to ship the redesign next week and gather feedback", snapshot: line, screen: screen, font: font.font))
    }

    @Test func wrappedLinesBelowTheFieldGetABackdrop() throws {
        let line = oneLineTextArea(before: "The plan is")
        let range = line.fieldFrame.minX...line.fieldFrame.maxX
        let paragraph = GhostLayout.multilineParagraph(caret: line.caretRect, range: range, inset: 5, direction: .leftToRight, font: font)
        let string = { (text: String) in
            GhostLayout.multilineString(text, attributes: [.font: font.font], paragraph: paragraph)
        }
        let placement = try #require(GhostLayout.multiline(caret: line.caretRect, range: range, screen: screen, font: font, textHeight: 40))
        let fieldBottom = line.fieldFrame.maxY - placement.frame.minY
        let below = try #require(GhostLayout.belowFieldRect(
            string(" to ship the redesign next week and gather feedback"), placement: placement, field: line.fieldFrame
        ))
        #expect(below.minY == fieldBottom)
        #expect(below.maxY >= placement.textRect.minY + 2 * font.lineHeight)
        #expect(below.minX >= 0 && below.maxX <= placement.frame.width)
        #expect(GhostLayout.belowFieldRect(string(" to ship"), placement: placement, field: line.fieldFrame) == nil)
    }

    @Test(arguments: [WritingDirection.leftToRight, .rightToLeft])
    func singleLineFieldShowsOnlyWholeWordsThatFit(direction: WritingDirection) throws {
        let caretX: CGFloat = direction == .leftToRight ? 300 : 200
        let caret = CGRect(x: caretX, y: 47, width: 1, height: 16)
        let placement = try #require(GhostLayout.singleLine(caret: caret, field: field, screen: screen, direction: direction, font: font))
        let words = " ship it next week"
        let shown = GhostLayout.fitting(words, caret: caret, placement: placement, direction: direction, font: font.font)
        #expect(words.hasPrefix(shown) && !shown.isEmpty && shown.count < words.count)
        #expect(GhostLayout.textWidth(shown, font: font.font) <= 96)
        #expect(shown.last == " " || words.dropFirst(shown.count).first == " ")
        #expect(GhostLayout.fitting(" ok", caret: caret, placement: placement, direction: direction, font: font.font) == " ok")
    }

    @Test func caretAtASoftWrapPushesNothingAside() {
        let width = 5 + GhostLayout.textWidth("Hello", font: font.font) + 5
        var line = snapshot(before: "Hello", lineTail: "Hello", field: CGRect(x: 100, y: 40, width: width, height: 200))
        line.textAfter = " world"
        let range = line.fieldFrame.minX...line.fieldFrame.maxX
        #expect(GhostLayout.restOfLine(line, range: range, font: font.font, suggestionWidth: 0) == nil)
    }

    @Test(arguments: [WritingDirection.leftToRight, .rightToLeft])
    func multilineGhostStartsAtTheCaret(direction: WritingDirection) throws {
        let range: ClosedRange<CGFloat> = 100...500
        let caret = CGRect(x: direction == .leftToRight ? 200 : 400, y: 60, width: 1, height: 16)
        let style = GhostLayout.multilineParagraph(caret: caret, range: range, inset: 5, direction: direction, font: font)
        let string = NSAttributedString(
            string: direction == .leftToRight ? "next week" : "يوم الجمعة",
            attributes: [.font: font.font, .foregroundColor: NSColor.black, .paragraphStyle: style]
        )
        let placement = try #require(GhostLayout.multiline(caret: caret, range: range, screen: screen, font: font, textHeight: 20))
        let view = GhostTextView(frame: CGRect(origin: .zero, size: placement.frame.size))
        view.update(text: string, in: placement.textRect, clip: placement.textClip, backdrops: [], hint: nil)
        let ink = try #require(inkExtent(view))
        if direction == .leftToRight {
            #expect(abs(ink.lowerBound - 100) < 2)
        } else {
            #expect(abs(ink.upperBound - 300) < 2)
        }
    }

    @Test func laterParagraphsOfAMultilineGhostStartAtTheTextMargin() {
        let caret = CGRect(x: 400, y: 60, width: 1, height: 16)
        let style = GhostLayout.multilineParagraph(caret: caret, range: 100...500, inset: 5, direction: .leftToRight, font: font)
        let text = "\u{2028}next week.\nThanks"
        let string = GhostLayout.multilineString(text, attributes: [.font: font.font], paragraph: style)
        func indent(at offset: Int) -> CGFloat? {
            (string.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent
        }
        #expect(indent(at: 0) == 300)
        #expect(indent(at: (text as NSString).range(of: "next").location) == 300)
        #expect(indent(at: (text as NSString).range(of: "Thanks").location) == 5)
    }

    @Test func firstWordThatDoesNotFitStartsOnTheNextLine() {
        #expect(GhostLayout.wrappingFirstWord(" Thursday morning", font: font.font, room: 10) == "\u{2028}Thursday morning")
        #expect(GhostLayout.wrappingFirstWord("بعد غد.", font: font.font, room: 5) == "\u{2028}بعد غد.")
        #expect(GhostLayout.wrappingFirstWord(" Thursday morning", font: font.font, room: 200) == " Thursday morning")
        let thursday = GhostLayout.textWidth(" Thursday", font: font.font)
        #expect(GhostLayout.wrappingFirstWord(" Thursday morning", font: font.font, room: thursday + 1) == " Thursday morning")
    }

    private func inkExtent(_ view: NSView) -> ClosedRange<CGFloat>? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let inked = (0..<rep.pixelsWide).filter { x in
            (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.2 }
        }
        guard let first = inked.first, let last = inked.last else { return nil }
        return CGFloat(first) / scale...CGFloat(last + 1) / scale
    }

    @Test func singleLineFieldThatScrolledHasNoInset() {
        let text = "The meeting moved to Tuesday because the venue was booked for the whole week"
        let scrolled = snapshot(before: text, lineTail: "the whole week", field: field)
        #expect(inset(scrolled) == 0)
    }

    /// One line of a paragraph with an inline chip that the field reads as longer text than it draws.
    private func lineWithChip(_ direction: WritingDirection) -> (read: String, drawn: String) {
        let (before, after) = direction == .leftToRight
            ? ("go. use ", " . also use the half tone charts we have. and build on it if there's a specific chart no")
            : ("استخدم ", " . واستخدم أيضا الرسوم البيانية التي لدينا وابن عليها إذا كان هناك رسم محدد غير")
        return (before + "skill:build_ui_from_the_library" + after, before + "build-ui" + after)
    }

    @Test(arguments: [WritingDirection.leftToRight, .rightToLeft])
    func lineDrawnNarrowerThanItsTextIsNotTakenForASoftWrap(direction: WritingDirection) {
        let line = lineWithChip(direction)
        let drawnWidth = GhostLayout.textWidth(line.drawn, font: font.font)
        #expect(GhostLayout.textWidth(line.read, font: font.font) > drawnWidth + 50)
        let field = CGRect(x: 100, y: 40, width: 5 + drawnWidth + 10, height: 200)
        #expect(inset(snapshot(before: line.read, lineTail: line.drawn, field: field, direction: direction)) == 0)
    }

    @Test(arguments: [WritingDirection.leftToRight, .rightToLeft])
    func wrappedGhostLinesStartAtTheFieldTextEdge(direction: WritingDirection) throws {
        let caretHeight: CGFloat = 16
        let font = FontCache().font(for: FieldStyle(), caretHeight: caretHeight)
        let line = lineWithChip(direction)
        let drawnWidth = GhostLayout.textWidth(line.drawn, font: font.font)
        let field = CGRect(x: 100, y: 100, width: (drawnWidth + 10).rounded(.up), height: 200)
        let caretX = direction == .leftToRight ? field.minX + drawnWidth : field.maxX - drawnWidth
        let caret = CGRect(x: caretX, y: field.minY + 4, width: 1, height: caretHeight)
        let snapshot = FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: line.read,
            textAfter: "",
            caretRect: caret,
            fieldFrame: field,
            direction: direction
        )
        let sentence = direction == .leftToRight
            ? " and then we will add it to the list at the start of the week so that we can share it with the rest of the team on the call."
            : " ثم سنضيفه إلى القائمة في بداية الأسبوع حتى نتمكن من مشاركته مع بقية الفريق في الاجتماع القادم."
        let suggestion = String(repeating: sentence, count: 4)
        let overlay = GhostOverlay()
        #expect(overlay.show(suggestion, for: snapshot, multiline: true))
        defer { overlay.hide() }

        let view = overlay.ghostView
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let lineTop = GhostLayout.baseline(caret: caret, font: font) - font.baselineOffset
        let textTop = lineTop - (lineTop - (font.lineHeight / 2).rounded(.up)).rounded(.down)
        let pitch = max(caretHeight, font.lineHeight)
        var continuationLines: [ClosedRange<CGFloat>] = []
        for index in 1... {
            let rows = Int((textTop + CGFloat(index) * pitch) * scale)..<Int((textTop + CGFloat(index + 1) * pitch) * scale)
            guard rows.upperBound <= rep.pixelsHigh else { break }
            let inked = (0..<rep.pixelsWide).filter { x in rows.contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.2 } }
            guard let first = inked.first, let last = inked.last else { break }
            continuationLines.append(field.minX + CGFloat(first) / scale...field.minX + CGFloat(last + 1) / scale)
        }
        #expect(continuationLines.count >= 3)
        for ink in continuationLines {
            if direction == .leftToRight {
                #expect(abs(ink.lowerBound - field.minX) < 2)
            } else {
                #expect(abs(ink.upperBound - field.maxX) < 2)
            }
        }
    }
}

@MainActor @Suite struct OverlayWindowServerTests {
    @Test func panelIsOnScreenOnlyWhileOrderedIn() async throws {
        let panel = OverlayPanel(acceptsMouse: false)
        panel.setFrame(CGRect(x: 100, y: 100, width: 40, height: 20), display: false)
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(100))
        #expect(GhostOverlay.isOnScreen(panel))
        panel.orderOut(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!GhostOverlay.isOnScreen(panel))
    }
}

@MainActor @Suite struct EstimatedCaretTests {
    private let field = CGRect(x: 100, y: 300, width: 400, height: 120)
    private let screen = CGRect(x: 0, y: 25, width: 1440, height: 850)

    private func snapshot(before: String, after: String = "") -> FieldSnapshot {
        FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: before,
            textAfter: after,
            caretRect: CGRect(x: field.minX + 4, y: field.minY + 4, width: 1, height: 16),
            fieldFrame: field,
            caretIsEstimated: true
        )
    }

    @Test func exactCaretDrawsAtTheCaret() {
        var exact = snapshot(before: "Hello there ")
        exact.caretIsEstimated = false
        #expect(GhostLayout.drawsAtCaret(exact))
    }

    @Test func estimatedCaretInAnEmptyFieldDrawsAtTheCaret() {
        #expect(GhostLayout.drawsAtCaret(snapshot(before: "")))
    }

    @Test func estimatedCaretWithTextInTheFieldDoesNotDrawAtTheCaret() {
        #expect(!GhostLayout.drawsAtCaret(snapshot(before: "Hello there ")))
        #expect(!GhostLayout.drawsAtCaret(snapshot(before: "", after: "later text")))
        var selected = snapshot(before: "")
        selected.selectedText = "all of it"
        #expect(!GhostLayout.drawsAtCaret(selected))
    }

    @Test func besideFieldSitsBelowTheFieldAtItsStart() throws {
        let placement = try #require(GhostLayout.besideField(
            textSize: CGSize(width: 120, height: 16), lineHeight: 16, field: field, screen: screen,
            direction: .leftToRight, background: .white
        ))
        #expect(placement.frame.minX == field.minX)
        #expect(placement.frame.minY > field.maxY)
        #expect(!placement.frame.intersects(field))
        #expect(placement.frame.width < field.width)
        #expect(placement.backdrops.map(\.rect) == [CGRect(origin: .zero, size: placement.frame.size)])
    }

    @Test func besideFieldRightToLeftSitsAtTheFieldsRightEdge() throws {
        let placement = try #require(GhostLayout.besideField(
            textSize: CGSize(width: 120, height: 16), lineHeight: 16, field: field, screen: screen,
            direction: .rightToLeft, background: .white
        ))
        #expect(placement.frame.maxX == field.maxX)
    }

    @Test func besideFieldGoesAboveWhenTheScreenEndsBelowTheField() throws {
        let low = CGRect(x: 100, y: 760, width: 400, height: 110)
        let placement = try #require(GhostLayout.besideField(
            textSize: CGSize(width: 120, height: 16), lineHeight: 16, field: low, screen: screen,
            direction: .leftToRight, background: .white
        ))
        #expect(placement.frame.maxY < low.minY)
    }

    @Test func besideFieldIsNeverWiderThanTheField() throws {
        let placement = try #require(GhostLayout.besideField(
            textSize: CGSize(width: 2_000, height: 16), lineHeight: 16, field: field, screen: screen,
            direction: .leftToRight, background: .white
        ))
        #expect(placement.frame.width == field.width)
    }

    @Test func besideFieldClipsTallTextToTheRoomOnScreen() throws {
        let placement = try #require(GhostLayout.besideField(
            textSize: CGSize(width: 380, height: 2_000), lineHeight: 16, field: field, screen: screen,
            direction: .leftToRight, background: .white
        ))
        #expect(placement.frame.maxY <= screen.maxY)
        #expect(!placement.frame.intersects(field))
    }

    @Test func besideFieldNeedsRoomForOneLine() {
        let filling = screen.insetBy(dx: 0, dy: 8)
        #expect(GhostLayout.besideField(
            textSize: CGSize(width: 120, height: 16), lineHeight: 16, field: filling, screen: screen,
            direction: .leftToRight, background: .white
        ) == nil)
    }

    @Test func overlayDrawsOutsideTheFieldAtAnEstimatedCaret() throws {
        let overlay = GhostOverlay()
        #expect(overlay.show(" world", for: snapshot(before: "Hello there")))
        defer { overlay.hide() }
        let panel = try #require(overlay.ghostView.window)
        let primaryHeight = try #require(NSScreen.screens.first?.frame.height)
        #expect(!panel.frame.flippedVertically(primaryScreenHeight: primaryHeight).intersects(field))
    }

    @Test func marksAreNotDrawnAtAnEstimatedCaret() {
        let overlay = GhostOverlay()
        let target = MarkTarget(word: "teh", rect: nil, untilCaret: "teh ")
        #expect(overlay.showMarks([target], style: .offered, for: snapshot(before: "Hello teh ")) == 0)
    }

    @Test func fixPreviewAtAnEstimatedCaretSitsBelowTheField() throws {
        let overlay = GhostOverlay()
        let preview = FixPreview([.init("Hello ", isFix: false), .init("the", isFix: true)])
        #expect(overlay.showFixPreview(preview, keys: ["tab", "esc"], for: snapshot(before: "Hello teh ")))
        defer { overlay.hideFixPreview() }
        #expect(PreviewLayout.line(snapshot(before: "Hello teh "), lineWidth: 50) == field)
    }

    @Test func popupAnchorIsTheCaretWhereGhostTextDrawsAtTheCaret() {
        var exact = snapshot(before: "Hello there ")
        exact.caretIsEstimated = false
        #expect(PopupAnchor.rect(for: exact) == exact.caretRect)
        let empty = snapshot(before: "")
        #expect(PopupAnchor.rect(for: empty) == empty.caretRect)
    }

    @Test func popupAnchorIsTheFieldAtAnEstimatedCaretWithText() {
        #expect(PopupAnchor.rect(for: snapshot(before: "Hello there ")) == field)
        var selected = snapshot(before: "")
        selected.selectedText = "all of it"
        #expect(PopupAnchor.rect(for: selected) == field)
    }

    @Test func popupsAtAnEstimatedCaretStayOffTheField() {
        let anchor = PopupAnchor.rect(for: snapshot(before: "Hello there "))
        let size = CGSize(width: 120, height: 22)
        #expect(!ChromeLayout.below(size, anchor: anchor, screen: screen, direction: .leftToRight).intersects(field))
        let low = CGRect(x: 100, y: 760, width: 400, height: 110)
        #expect(!ChromeLayout.below(size, anchor: low, screen: screen, direction: .leftToRight).intersects(low))
    }
}
