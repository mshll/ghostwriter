import AppKit
import GWCore
import Testing
@testable import Overlay

@MainActor @Suite struct MarkLayoutTests {
    private let caret = CGRect(x: 300, y: 100, width: 1, height: 18)
    private let field = CGRect(x: 100, y: 90, width: 400, height: 120)
    private let font = NSFont.systemFont(ofSize: 14)

    private func width(_ text: String) -> CGFloat { GhostLayout.textWidth(text, font: font) }

    @Test func usesTheFieldsRectWhenItFitsTheWord() {
        let rect = CGRect(x: 150, y: 80 + 20, width: width("teh"), height: 18)
        let target = MarkTarget(word: "teh", rect: rect, untilCaret: nil)
        #expect(MarkLayout.rect(for: target, caret: caret, field: field, direction: .leftToRight, font: font) == rect)
    }

    @Test(arguments: [
        CGRect.zero,
        CGRect(x: 0, y: 0, width: 20, height: 18),
        CGRect(x: 120, y: 100, width: 360, height: 18),
        CGRect(x: 150, y: 100, width: 20, height: 90),
        CGRect(x: 900, y: 100, width: 20, height: 18),
    ])
    func rejectsRectsThatAreNotTheWord(rect: CGRect) {
        #expect(!MarkLayout.isPlausible(rect, wordWidth: 20, caret: caret, field: field))
    }

    @Test func measuresBackFromTheCaretOnItsLine() throws {
        let target = MarkTarget(word: "teh", rect: nil, untilCaret: "teh ")
        let rect = try #require(MarkLayout.rect(for: target, caret: caret, field: field, direction: .leftToRight, font: font))
        #expect(abs(rect.minX - (caret.minX - width("teh "))) < 0.01)
        #expect(abs(rect.width - width("teh")) < 0.01)
        #expect(rect.minY == caret.minY)
    }

    @Test func measuresForwardFromTheCaretInRightToLeftText() throws {
        let target = MarkTarget(word: "مرحبا", rect: nil, untilCaret: "مرحبا ")
        let rect = try #require(MarkLayout.rect(for: target, caret: caret, field: field, direction: .rightToLeft, font: font))
        #expect(abs(rect.maxX - (caret.minX + width("مرحبا "))) < 0.01)
    }

    @Test func skipsWordsOnEarlierLinesWithoutARect() {
        let target = MarkTarget(word: "teh", rect: nil, untilCaret: "teh\nnext ")
        #expect(MarkLayout.rect(for: target, caret: caret, field: field, direction: .leftToRight, font: font) == nil)
        let gone = MarkTarget(word: "teh", rect: nil, untilCaret: nil)
        #expect(MarkLayout.rect(for: gone, caret: caret, field: field, direction: .leftToRight, font: font) == nil)
    }

    @Test func skipsAWordMeasuredOutsideTheField() {
        let long = String(repeating: "word ", count: 60)
        let target = MarkTarget(word: "word", rect: nil, untilCaret: long)
        #expect(MarkLayout.rect(for: target, caret: caret, field: field, direction: .leftToRight, font: font) == nil)
    }

    @Test func frameSpansEveryMarkWithAMargin() {
        let rects = [CGRect(x: 10, y: 10, width: 20, height: 18), CGRect(x: 100, y: 40, width: 30, height: 18)]
        #expect(MarkLayout.frame(for: rects) == CGRect(x: 6, y: 6, width: 128, height: 56))
        #expect(MarkLayout.frame(for: []) == nil)
    }
}

@Suite struct ChromeLayoutTests {
    private let screen = CGRect(x: 0, y: 25, width: 1000, height: 775)
    private let size = CGSize(width: 120, height: 22)

    @Test func opensBelowTheLineFromItsStart() {
        let anchor = CGRect(x: 200, y: 100, width: 300, height: 18)
        #expect(ChromeLayout.below(size, anchor: anchor, screen: screen, direction: .leftToRight)
            == CGRect(x: 200, y: 122, width: 120, height: 22))
    }

    @Test func rightToLeftEndsAtTheLinesTrailingEdge() {
        let anchor = CGRect(x: 200, y: 100, width: 300, height: 18)
        #expect(ChromeLayout.below(size, anchor: anchor, screen: screen, direction: .rightToLeft)
            == CGRect(x: 380, y: 122, width: 120, height: 22))
    }

    @Test func aPanelTallerThanTheScreenStartsAtItsTop() {
        let anchor = CGRect(x: 200, y: 100, width: 300, height: 18)
        let tall = CGSize(width: 120, height: 900)
        #expect(ChromeLayout.below(tall, anchor: anchor, screen: screen, direction: .leftToRight).minY == screen.minY)
    }

    @Test func flipsAboveTheLineAtTheScreensEnd() {
        let anchor = CGRect(x: 950, y: 780, width: 20, height: 18)
        #expect(ChromeLayout.below(size, anchor: anchor, screen: screen, direction: .leftToRight)
            == CGRect(x: 880, y: 754, width: 120, height: 22))
    }
}

@MainActor @Suite struct ChromeViewLayoutTests {
    @Test func previewDropsWordsFromTheStartUntilItFits() {
        let words = (1...200).map { "word\($0)" }.joined(separator: " ")
        let preview = FixPreview([.init(words + " ", isFix: false), .init("the", isFix: true), .init(" end", isFix: false)])
        let font = NSFont.systemFont(ofSize: 13)
        let text = FixPreviewView.fitted(preview, font: font, direction: .leftToRight, width: 300).string
        #expect(text.hasPrefix("… "))
        #expect(text.hasSuffix("the end"))
        #expect(!text.contains("word1 "))
    }

    @Test func previewKeepsTheLastFixWhenTheTextAfterItIsLong() {
        let tail = (1...200).map { "word\($0)" }.joined(separator: " ")
        let preview = FixPreview([.init("I saw ", isFix: false), .init("the", isFix: true), .init(" " + tail, isFix: false)])
        let text = FixPreviewView.fitted(preview, font: .systemFont(ofSize: 13), direction: .leftToRight, width: 300)
        #expect(text.string.contains("the"))
        #expect(text.string.hasSuffix(" …"))
        let height = text.boundingRect(with: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height
        #expect(height < 4 * 18)
    }

    @Test func shortPreviewIsKeptWhole() {
        let preview = FixPreview([.init(" I saw ", isFix: false), .init("the", isFix: true), .init(" cat ", isFix: false)])
        let text = FixPreviewView.fitted(preview, font: .systemFont(ofSize: 13), direction: .leftToRight, width: 300).string
        #expect(text == "I saw the cat")
    }

    @Test func emojiStripLinesUpUnderTheColon() {
        let caret = CGRect(x: 300, y: 100, width: 1, height: 18)
        let line = EmojiLayout.queryLine(caret: caret, queryWidth: 30, direction: .leftToRight)
        #expect(line == CGRect(x: 300 - 30 - EmojiStripView.inset, y: 100, width: 30, height: 18))
        let rtl = EmojiLayout.queryLine(caret: caret, queryWidth: 30, direction: .rightToLeft)
        #expect(rtl.minX == caret.maxX)
    }

    @Test func emojiStripKeepsItsWidthAcrossSelections() {
        let wide = EmojiStripView.size(names: ["fire", "fire_engine"], key: "tab")
        let narrow = EmojiStripView.size(names: ["fire"], key: "tab")
        #expect(wide.width > narrow.width)
        #expect(wide.height == narrow.height)
    }

    @Test func previewLineStartsWhereTheCaretsLineStarts() {
        #expect(PreviewLayout.lineText("First.\nHello teh") == "Hello teh")
        #expect(PreviewLayout.lineText("Hello") == "Hello")
    }
}
