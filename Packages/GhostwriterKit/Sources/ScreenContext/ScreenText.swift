import CoreGraphics
import Foundation
import GWCore

/// A piece of visible text and its frame in global screen coordinates (top-left origin).
struct TextChunk: Sendable, Hashable {
    var text: String
    var frame: CGRect
}

enum ScreenText {
    static let belowCaretPenalty: CGFloat = 2

    static func render(_ chunks: [TextChunk], for snapshot: FieldSnapshot, maxCharacters: Int) -> String? {
        let fieldText = snapshot.textBefore + snapshot.selectedText + snapshot.textAfter
        var picker = ChunkPicker(titles: [snapshot.windowTitle, snapshot.app.name], fieldText: fieldText, limit: maxCharacters)
        let anchor = caretAnchor(snapshot)
        let ranked = chunks
            .filter { !isFieldFrame($0.frame, snapshot.fieldFrame) }
            .map { (chunk: $0, score: score($0.frame, caret: anchor, field: snapshot.fieldFrame)) }
            .sorted { $0.score < $1.score }

        var picked: [TextChunk] = []
        for (chunk, _) in ranked {
            guard let text = picker.pick(chunk.text, keepEnd: isAbove(chunk, anchor)) else { continue }
            picked.append(TextChunk(text: text, frame: chunk.frame))
        }
        return picked.isEmpty ? nil : readingOrder(picked, caret: anchor).map(\.text).joined(separator: "\n")
    }

    /// Text below the caret first, then the text above it, each top to bottom, so the text nearest above
    /// the caret ends the section, next to the typed text that follows it in the prompt.
    static func readingOrder(_ chunks: [TextChunk], caret: CGRect) -> [TextChunk] {
        topToBottom(chunks.filter { !isAbove($0, caret) }) + topToBottom(chunks.filter { isAbove($0, caret) })
    }

    private static func isAbove(_ chunk: TextChunk, _ caret: CGRect) -> Bool {
        chunk.frame.midY <= caret.midY
    }

    private static func topToBottom(_ chunks: [TextChunk]) -> [TextChunk] {
        var rows: [[TextChunk]] = []
        for chunk in chunks.sorted(by: { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }) {
            if let first = rows.last?.first, chunk.frame.midY < first.frame.maxY {
                rows[rows.count - 1].append(chunk)
            } else {
                rows.append([chunk])
            }
        }
        return rows.flatMap { row in
            guard row.count > 1 else { return row }
            let leftToRight = row.sorted { $0.frame.minX < $1.frame.minX }
            return isRightToLeft(row) ? leftToRight.reversed() : leftToRight
        }
    }

    private static func isRightToLeft(_ row: [TextChunk]) -> Bool {
        var letters = 0, rightToLeft = 0
        for scalar in row.lazy.flatMap(\.text.unicodeScalars) {
            if scalar.isASCII {
                if (scalar.value | 0x20) &- 0x61 < 26 { letters += 1 }
            } else if scalar.properties.isAlphabetic {
                letters += 1
                if scalar.isRightToLeftScript { rightToLeft += 1 }
            }
        }
        return rightToLeft * 2 > letters
    }

    static func score(_ frame: CGRect, caret: CGRect, field: CGRect) -> CGFloat {
        let vertical: CGFloat
        if frame.maxY <= caret.minY {
            vertical = caret.minY - frame.maxY
        } else if frame.minY >= caret.maxY {
            vertical = (frame.minY - caret.maxY) * belowCaretPenalty
        } else {
            vertical = 0
        }
        let column = field.isEmpty ? caret : field
        let horizontal = max(0, column.minX - frame.maxX, frame.minX - column.maxX)
        return vertical + horizontal
    }

    static func caretAnchor(_ snapshot: FieldSnapshot) -> CGRect {
        if snapshot.caretRect.height > 0 { return snapshot.caretRect }
        let field = snapshot.fieldFrame
        return CGRect(x: field.minX, y: field.minY, width: max(field.width, 1), height: 1)
    }

    static func isFieldFrame(_ frame: CGRect, _ field: CGRect) -> Bool {
        guard !field.isEmpty else { return false }
        let tolerance: CGFloat = 2
        return abs(frame.minX - field.minX) <= tolerance && abs(frame.minY - field.minY) <= tolerance
            && abs(frame.width - field.width) <= tolerance && abs(frame.height - field.height) <= tolerance
    }

    /// The readable lines of `text`. Past `limit` characters only its start, or its end with `keepEnd`, comes back:
    /// one character more than `limit`, so the caller sees that there was more.
    static func cleaned(_ text: String, limit: Int = .max - 1, keepEnd: Bool = false) -> String? {
        var rest = text[...]
        var lines: [Substring] = []
        var room = limit + 1
        while room > 0, let line = nextLine(&rest, fromEnd: keepEnd) {
            guard let readable = readable(line) else { continue }
            if !lines.isEmpty { room -= 1 }
            let kept = keepEnd ? readable.suffix(room) : readable.prefix(room)
            lines.append(kept)
            room -= kept.count
        }
        guard !lines.isEmpty else { return nil }
        return (keepEnd ? lines.reversed() : lines).joined(separator: "\n")
    }

    private static func nextLine(_ rest: inout Substring, fromEnd: Bool) -> Substring? {
        while !rest.isEmpty {
            let scalars = rest.unicodeScalars
            let line: Substring
            if let lineBreak = fromEnd ? scalars.lastIndex(where: \.isLineBreak) : scalars.firstIndex(where: \.isLineBreak) {
                let before = rest[..<lineBreak], after = rest[scalars.index(after: lineBreak)...]
                (line, rest) = fromEnd ? (after, before) : (before, after)
            } else {
                (line, rest) = (rest, "")
            }
            if !line.isEmpty { return line }
        }
        return nil
    }

    private static func readable(_ line: Substring) -> Substring? {
        let whole = trimming(line, .whitespaces)
        guard hasThreeLetters(whole) else { return nil }
        let trimmed = stripTrailingClock(whole)
        guard hasThreeLetters(trimmed) else { return nil }
        let start = trimmed.prefix(15)
        guard start.count + 2 * start.count(where: \.isUnsegmentedScript) < 15 else { return trimmed }
        return trimmed.split(whereSeparator: \.isWhitespace).count >= 2 ? trimmed : nil
    }

    private static func hasThreeLetters(_ text: Substring) -> Bool {
        text.unicodeScalars.lazy.filter(CharacterSet.letters.contains).prefix(3).count == 3
    }

    private static func trimming(_ text: Substring, _ set: CharacterSet) -> Substring {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !set.contains($0) }), let last = scalars.lastIndex(where: { !set.contains($0) })
        else { return "" }
        return Substring(scalars[first...last])
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated(unsafe) private static let trailingClock =
        /(?:^|[·•|–—]|\s-)\s*(?:[01]?\d|2[0-3])[:.][0-5]\d(?:\s?[AaPp]\.?[Mm]\.?)?\s*$/
    private static let longestClock = "23:59 a.m.".count

    private static func stripTrailingClock(_ line: Substring) -> Substring {
        guard let last = line.lastIndex(where: { !$0.isWhitespace }), line[last].isNumber || "Mm.".contains(line[last]) else { return line }
        let clock = line[...last].suffix(longestClock)
        let gap = line[..<clock.startIndex].lastIndex { !$0.isWhitespace } ?? line.startIndex
        let tail = line[line[...gap].suffix(3).startIndex...]
        guard let match = tail.firstMatch(of: trailingClock) else { return line }
        return trimming(line[..<match.range.lowerBound], CharacterSet(charactersIn: ",·•|-–—").union(.whitespaces))
    }

    static func fit(_ text: String, into limit: Int, keepEnd: Bool) -> String {
        guard text.count > limit else { return text }
        guard limit > 0 else { return "" }
        if keepEnd {
            let tail = text.suffix(limit)
            guard let space = tail.firstIndex(where: \.isWhitespace) else { return String(tail) }
            return String(tail[space...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let head = text.prefix(limit)
        guard let space = head.lastIndex(where: \.isWhitespace) else { return String(head) }
        return String(head[..<space]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func join(_ left: String, _ right: String, newLine: Bool) -> String {
        if left.isEmpty { return right }
        if newLine { return left + "\n" + right }
        let leftEnds = left.last.map { $0.isWhitespace } ?? true
        let rightStarts = right.first.map { $0.isWhitespace || ",.;:!?)]}%".contains($0) } ?? true
        return left + (leftEnds || rightStarts ? "" : " ") + right
    }
}

/// Takes chunks in order of worth until `limit` characters are kept, without repeats, titles and unreadable text.
/// A long chunk is read only as far as its kept end and the first characters that tell it from the others.
struct ChunkPicker {
    private struct LongText {
        var unread: String?
        var keys: Set<String> = []
    }

    private let titles: [String]
    private let fieldKey: String
    private let headLength: Int
    private var shortKeys: Set<String> = []
    private var longTexts: [String: LongText] = [:]
    private var remaining: Int

    init(titles: [String?], fieldText: String = "", limit: Int) {
        self.titles = titles.compactMap { $0.map(ScreenText.normalized) }.filter { !$0.isEmpty }
        headLength = max(256, (self.titles.map(\.count).max() ?? 0) + 6)
        remaining = limit
        fieldKey = ScreenText.normalized(fieldText)
    }

    mutating func pick(_ text: String, keepEnd: Bool) -> String? {
        guard remaining > 0, let start = start(of: text, keyBeyond: headLength), !repeatsField(text, start.key) else { return nil }
        if start.key.count > headLength {
            guard insertLong(text, head: String(start.key.prefix(headLength))) else { return nil }
        } else {
            guard !titles.contains(where: { start.key.contains($0) && start.key.count <= $0.count + 6 }),
                  shortKeys.insert(start.key).inserted
            else { return nil }
        }
        let cleaned = start.isWhole ? start.text : ScreenText.cleaned(text, limit: remaining, keepEnd: keepEnd) ?? ""
        let fitted = ScreenText.fit(cleaned, into: remaining, keepEnd: keepEnd)
        remaining = fitted.isEmpty ? 0 : remaining - fitted.count - 1
        return fitted.isEmpty ? nil : fitted
    }

    /// The first lines of `text` and their key: all of it, or enough for a key longer than `length`.
    private func start(of text: String, keyBeyond length: Int) -> (text: String, key: String, isWhole: Bool)? {
        var limit = length * 2
        while let start = ScreenText.cleaned(text, limit: limit) {
            let key = ScreenText.normalized(start)
            let isWhole = start.count <= limit
            if isWhole || key.count > length { return (start, key, isWhole) }
            limit *= 4
        }
        return nil
    }

    private func repeatsField(_ text: String, _ startKey: String) -> Bool {
        guard startKey.count > headLength else { return startKey == fieldKey }
        guard startKey.prefix(headLength) == fieldKey.prefix(headLength) else { return false }
        return start(of: text, keyBeyond: fieldKey.count)?.key == fieldKey
    }

    private mutating func insertLong(_ text: String, head: String) -> Bool {
        guard var known = longTexts[head] else {
            longTexts[head] = LongText(unread: text)
            return true
        }
        if known.unread == text { return false }
        if let unread = known.unread { known.keys.insert(key(of: unread)) }
        known.unread = nil
        let isNew = known.keys.insert(key(of: text)).inserted
        longTexts[head] = known
        return isNew
    }

    private func key(of text: String) -> String {
        ScreenText.cleaned(text).map(ScreenText.normalized) ?? ""
    }
}

private extension Unicode.Scalar {
    var isLineBreak: Bool {
        switch value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    var isRightToLeftScript: Bool {
        switch value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }
}

private extension Character {
    var isUnsegmentedScript: Bool {
        guard let value = unicodeScalars.first?.value else { return false }
        switch value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF,
             0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }
}
