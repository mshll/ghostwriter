import AppKit
import CoreGraphics
import GWCore
import Testing
@testable import Capture

@Suite struct FieldStyleTests {
    @Test func onlyOpaqueBackgroundsDescribeTheField() throws {
        let key = NSAttributedString.Key("AXBackgroundColor")
        let style = CaretLocator.style([key: CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)])
        let color = try #require(style.backgroundColor)
        #expect(abs(color.green - 0.2) < 0.001)
        #expect(style.textColor == nil)
        #expect(CaretLocator.style([key: CGColor(gray: 0, alpha: 0)]).backgroundColor == nil)
        #expect(CaretLocator.style([key: CGColor(gray: 0, alpha: 0.5)]).backgroundColor == nil)
    }

    @MainActor @Test func nativeParagraphMetricsSurviveAccessibility() throws {
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        let paragraph = NSMutableParagraphStyle()
        let range = NSRange(location: 0, length: 1)
        func read() throws -> FieldStyle.LineLayout {
            view.textStorage?.setAttributedString(NSAttributedString(string: "Hello", attributes: [.paragraphStyle: paragraph.copy()]))
            let data = try #require(view.accessibilityRTF(for: range))
            return CaretLocator.lineLayout(rtf: data)
        }
        #expect(try read() == .centered)
        paragraph.minimumLineHeight = 22
        #expect(try read() == .textKit(spacingBelow: 0))
        paragraph.lineSpacing = 4
        #expect(try read() == .textKit(spacingBelow: 4))
    }

    @Test func styleIsReadAgainAfterAFewTypedCharacters() {
        let menlo = FieldStyle(fontName: "Menlo-Regular", fontSize: 12)
        let cached = (caret: 10, value: menlo)
        for caret in 10...13 {
            #expect(FieldReader.reusableStyle(cached, at: caret) == menlo)
        }
        #expect(FieldReader.reusableStyle(cached, at: 14) == nil)
        #expect(FieldReader.reusableStyle(cached, at: 9) == nil)
    }

    @Test func emptyStyleIsKeptOnlyWhileTheCaretStays() {
        let cached = (caret: 0, value: FieldStyle())
        #expect(FieldReader.reusableStyle(cached, at: 0) == FieldStyle())
        #expect(FieldReader.reusableStyle(cached, at: 1) == nil)
    }
}

// Font lookups from many test threads at once stall in the test runner.
@Suite(.serialized) struct FontMatcherTests {
    @Test func closeAndClearWinnerIsChosen() {
        #expect(FontMatcher.choose([("Georgia", 0.4), (FontMatcher.systemFamily, 1.2), ("Helvetica", 1.0)]) == "Georgia")
    }

    @Test func systemFontOrNoClearWinnerKeepsTheSystemFont() {
        #expect(FontMatcher.choose([(FontMatcher.systemFamily, 0.4), ("Georgia", 1.2)]) == nil)
        #expect(FontMatcher.choose([("Georgia", 0.5), (FontMatcher.systemFamily, 0.7)]) == nil)
        #expect(FontMatcher.choose([("Georgia", 1.1), (FontMatcher.systemFamily, 2.5)]) == nil)
        #expect(FontMatcher.choose([]) == nil)
    }

    @Test func lookAlikesNeedNoLead() {
        let chosen = FontMatcher.choose([("Helvetica", 0.45), ("Arial", 0.46), (FontMatcher.systemFamily, 1.3)])
        #expect(chosen == "Helvetica")
        #expect(FontMatcher.choose([("Menlo", 0.4), ("Courier New", 0.6), ("Georgia", 9)]) == "Menlo")
    }

    private func reported(_ sample: String, family: String, size: CGFloat, origin: CGFloat = 55.37) throws -> [CGFloat] {
        let font = try #require(FontMatcher.font(family, size: size, bold: false, italic: false))
        return FontMatcher.offsets(sample, font: font).map { ($0 + origin).rounded() - origin.rounded() }
    }

    @Test(arguments: ["Georgia", "Menlo", "Times"], [55.0, 55.37, 55.5, 55.8])
    func findsTheFontFromReportedPositions(family: String, origin: CGFloat) throws {
        let sample = " for the update, I will send the"
        let positions = try reported(sample, family: family, size: 16, origin: origin)
        #expect(FontMatcher.family(sample: sample, positions: positions, size: 16, bold: false, italic: false) == family)
    }

    @Test func systemFontLayoutMatchesNothing() throws {
        let sample = "Thanks for the update, I will send the"
        let positions = try reported(sample, family: FontMatcher.systemFamily, size: 16)
        #expect(FontMatcher.family(sample: sample, positions: positions, size: 16, bold: false, italic: false) == nil)
    }

    @Test func shortSampleIsSkipped() throws {
        let positions = try reported("Thanks", family: "Georgia", size: 16)
        #expect(FontMatcher.family(sample: "Thanks", positions: positions, size: 16, bold: false, italic: false) == nil)
    }
}

@MainActor
@Suite struct NativeZoomTests {
    @Test(arguments: [0.75, 1, 1.25, 1.5, 2])
    func measuresScreenWidthIndependentlyOfLineSpacing(scale: Double) throws {
        let frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: frame)
        window.contentView = scroll
        let view = NSTextView(frame: frame)
        scroll.documentView = view
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 32
        let font = try #require(NSFont(name: "Helvetica", size: 16))
        view.textStorage?.setAttributedString(NSAttributedString(
            string: "Zoom measurement", attributes: [.font: font, .paragraphStyle: paragraph]
        ))
        scroll.magnification = scale
        window.layoutIfNeeded()
        let range = NSRange(location: 0, length: view.string.utf16.count)
        let run = try #require(view.accessibilityAttributedString(for: range))
        let box = view.accessibilityFrame(for: range)
        let caret = view.accessibilityFrame(for: NSRange(location: range.length - 1, length: 1))
        let zoom = CaretLocator.zoom(run: run, box: box, caret: caret, name: font.fontName, size: font.pointSize)
        #expect(zoom == scale)
    }

    @Test func rejectsMixedFontsAndWrappedRanges() {
        let key = NSAttributedString.Key(AXName.fontText)
        let run = NSMutableAttributedString(
            string: "Mixed fonts", attributes: [key: [AXName.fontName: "Helvetica", AXName.fontSize: 16]]
        )
        let caret = CGRect(x: 120, y: 0, width: 1, height: 32)
        var box = CGRect(x: 0, y: 0, width: 120, height: 64)
        func measure() -> Double? {
            CaretLocator.zoom(run: run, box: box, caret: caret, name: "Helvetica", size: 16)
        }
        #expect(measure() == nil)
        box.size.height = caret.height
        #expect(measure() != nil)
        run.addAttribute(key, value: [AXName.fontName: "Times", AXName.fontSize: 16], range: NSRange(location: 0, length: 5))
        #expect(measure() == nil)
    }
}
