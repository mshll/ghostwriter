/// The text a proofread corrects, and where the caret sits in it, in grapheme clusters.
public struct CorrectionScope: Sendable, Hashable {
    public var text: String
    public var caret: Int
    public var isSelection: Bool
    /// For a selection that starts after other words of its sentence, those words as written, up to
    /// `sentenceStartLimit` characters; empty otherwise. Proofreading reads them before the selection.
    public var sentenceStart = ""

    public static let sentenceStartLimit = 200

    /// The selection when there is one; otherwise the field's text around the caret, in whole paragraphs, up to
    /// `limit` characters, earlier paragraphs first. Paragraphs cut by the edge of what the field shows are left
    /// out. Nil when the paragraph at the caret alone is longer than `limit`.
    public static func resolve(
        textBefore: String, textAfter: String, selectedText: String, limit: Int, cutBefore: Bool = false, cutAfter: Bool = false
    ) -> CorrectionScope? {
        if !selectedText.isEmpty {
            guard selectedText.count <= limit else { return nil }
            return CorrectionScope(
                text: selectedText, caret: selectedText.count, isSelection: true, sentenceStart: sentenceStart(before: textBefore)
            )
        }
        var before = paragraphs(textBefore)
        var after = paragraphs(textAfter)
        if cutBefore, before.count > 1 { before.removeFirst() }
        if cutAfter, after.count > 1 { after.removeLast() }
        guard let caretBefore = before.popLast(), let caretAfter = after.first else { return nil }
        after.removeFirst()
        var head = caretBefore
        var tail = caretAfter
        guard head.count + tail.count <= limit else { return nil }
        while true {
            let total = head.count + tail.count
            if let previous = before.last, total + previous.count + 1 <= limit {
                head = previous + "\n" + head
                before.removeLast()
            } else if let next = after.first, total + next.count + 1 <= limit {
                tail += "\n" + next
                after.removeFirst()
            } else {
                break
            }
        }
        return CorrectionScope(text: head + tail, caret: head.count, isSelection: false)
    }

    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", "؟", "。", "！", "？"]

    /// The text after the last sentence end on the last line, cut at a word to `sentenceStartLimit` characters.
    static func sentenceStart(before text: String) -> String {
        let line = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        var start = line.lastIndex(where: sentenceEnds.contains).map(line.index(after:)) ?? line.startIndex
        if line.distance(from: start, to: line.endIndex) > sentenceStartLimit {
            let cut = line.index(line.endIndex, offsetBy: -sentenceStartLimit)
            start = line[cut...].firstIndex(where: \.isWhitespace) ?? cut
        }
        let words = line[start...].drop(while: \.isWhitespace)
        return words.contains(where: { $0.isLetter || $0.isNumber }) ? String(words) : ""
    }

    private static func paragraphs(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}
