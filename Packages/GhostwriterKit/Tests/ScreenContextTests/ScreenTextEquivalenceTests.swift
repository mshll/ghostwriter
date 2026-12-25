import CoreGraphics
import Foundation
import GWCore
import Testing
@testable import ScreenContext

/// Reads every chunk in full, the plain way: what `ScreenText` and `RecentWindowText` must give whatever they skip.
private enum FullRead {
    static func screen(_ chunks: [TextChunk], for snapshot: FieldSnapshot, limit: Int) -> String? {
        let anchor = ScreenText.caretAnchor(snapshot)
        let titles = [snapshot.windowTitle, snapshot.app.name]
        let field = normalized(snapshot.textBefore + snapshot.selectedText + snapshot.textAfter)
        let ranked = chunks
            .map { (chunk: $0, score: ScreenText.score($0.frame, caret: anchor, field: snapshot.fieldFrame)) }
            .sorted { $0.score < $1.score }.map(\.chunk)
        let picked = pick(ranked, titles: titles, seen: [field], limit: limit) { $0.frame.midY <= anchor.midY }
        return picked.isEmpty ? nil : ScreenText.readingOrder(picked, caret: anchor).map(\.text).joined(separator: "\n")
    }

    static func recent(_ chunks: [TextChunk], title: String?, appName: String, limit: Int) -> String? {
        let anchor = CGRect(x: chunks.map(\.frame.minX).min() ?? 0, y: (chunks.map(\.frame.minY).min() ?? 0) - 1, width: 1, height: 1)
        let picked = pick(ScreenText.readingOrder(chunks, caret: anchor), titles: [title, appName], seen: [], limit: limit) { _ in false }
        return picked.isEmpty ? nil : picked.map(\.text).joined(separator: "\n")
    }

    private static func pick(
        _ chunks: [TextChunk], titles: [String?], seen: Set<String>, limit: Int, keepEnd: (TextChunk) -> Bool
    ) -> [TextChunk] {
        let titles = titles.compactMap { $0.map(normalized) }.filter { !$0.isEmpty }
        var seen = seen, picked: [TextChunk] = [], remaining = limit
        for chunk in chunks where remaining > 0 {
            guard let text = cleaned(chunk.text) else { continue }
            let key = normalized(text)
            if titles.contains(where: { key.contains($0) && key.count <= $0.count + 6 }) { continue }
            guard seen.insert(key).inserted else { continue }
            let fitted = ScreenText.fit(text, into: remaining, keepEnd: keepEnd(chunk))
            guard !fitted.isEmpty else { break }
            picked.append(TextChunk(text: fitted, frame: chunk.frame))
            remaining -= fitted.count + 1
        }
        return picked
    }

    static func cleaned(_ text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let trimmed = stripTrailingClock(line.trimmingCharacters(in: .whitespaces))
            guard trimmed.unicodeScalars.filter(CharacterSet.letters.contains).count >= 3 else { return nil }
            let length = trimmed.count + 2 * trimmed.filter { "\u{E00}"..."\u{EFF}" ~= $0 || "\u{3040}"..."\u{30FF}" ~= $0 || "\u{4E00}"..."\u{9FFF}" ~= $0 }.count
            guard trimmed.split(whereSeparator: \.isWhitespace).count >= 2 || length >= 15 else { return nil }
            return trimmed
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func stripTrailingClock(_ line: String) -> String {
        let clock = /(?:^|[·•|–—]|\s-)\s*(?:[01]?\d|2[0-3])[:.][0-5]\d(?:\s?[AaPp]\.?[Mm]\.?)?\s*$/
        let stripped = line.replacing(clock, with: "")
        guard stripped != line else { return line }
        return stripped.trimmingCharacters(in: CharacterSet(charactersIn: ",·•|-–—").union(.whitespaces))
    }
}

private struct TextGenerator {
    static let words = [
        "the", "Meeting", "notes", "for", "Friday", "مرحبا", "الاجتماع", "שלום", "明日の会議は", "预算", "สวัสดีครับ", "👩‍👩‍👧", "🇰🇼🇸🇦", "e\u{301}te\u{301}",
        "été", "İstanbul", "ΣΟΦΟΣ", "\u{301}mark", "\u{600}", "supercalifragilisticexpialidocious", "10:30", "-", "·", "٣:٤٥", "v1.25", "क्षत्रिय",
    ]
    static let spaces = [" ", " ", " ", " ", "  ", "\t", "\u{A0}", "\u{3000}", "\u{200B}", "\u{2003}  ", String(repeating: " ", count: 40)]
    static let breaks = ["\n", "\n", "\r\n", "\r", "\n\n\n", "\u{2028}", "\u{2029}", "\u{85}", "\u{0B}", "\u{0C}", "\n \n"]
    static let clocks = [" · 10:30", " - 9.05 pm", "| 23:59 a.m. ", "—   7:15", "\t-\t12:00 PM", "·  -  8:00", "·12:45 ·", "110:30", " · 1:10:30", " – 10:3०", " -            8:00", "·             8:00 pm"]
    static let rejected = ["", " ", "12:45", "Settings", "OK", "- 10:30", "12 34 56", "---", "ファイル", "·", "\u{301}", "\u{600} "]

    var random: SplitMix

    mutating func line(_ words: Int) -> String {
        if words == 0 { return Self.rejected.randomElement(using: &random)! }
        var line = ""
        for _ in 0..<words { line += Self.words.randomElement(using: &random)! + Self.spaces.randomElement(using: &random)! }
        if Int.random(in: 0..<4, using: &random) == 0 { line += Self.clocks.randomElement(using: &random)! }
        return line
    }

    mutating func text() -> String {
        let shape = Int.random(in: 0..<6, using: &random)
        let lines = [1, 2, 6, 60, 1, 30][shape], longest = [6, 10, 12, 8, 500, 12][shape]
        return (0..<lines).map { _ in
            let isRejected = Int.random(in: 0..<10, using: &random) < (shape == 5 ? 8 : 2)
            return line(isRejected ? 0 : .random(in: 1...longest, using: &random)) + Self.breaks.randomElement(using: &random)!
        }.joined()
    }

    mutating func chunks() -> [TextChunk] {
        var chunks: [TextChunk] = []
        for index in 0..<Int.random(in: 1...8, using: &random) {
            var text = text()
            if let earlier = chunks.randomElement(using: &random)?.text, Int.random(in: 0..<3, using: &random) == 0 {
                text = [
                    earlier, earlier.uppercased(), earlier.replacingOccurrences(of: " ", with: "  "), earlier + "\n12:45\n",
                    earlier + " more words", earlier.decomposedStringWithCanonicalMapping, "one more line\n" + earlier,
                ].randomElement(using: &random)!
            }
            let row = Int.random(in: 0..<12, using: &random)
            chunks.append(TextChunk(text: text, frame: CGRect(x: index % 3 * 300, y: row * 100, width: 280, height: 90)))
        }
        return chunks
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

@Suite struct ScreenTextEquivalenceTests {
    private func snapshot(_ field: String, title: String?) -> FieldSnapshot {
        FieldSnapshot(
            id: FieldID(pid: 1, elementHash: 1), app: AppIdentity(bundleID: "test", name: "Chat", pid: 1),
            textBefore: field, textAfter: "", caretRect: CGRect(x: 120, y: 610, width: 1, height: 18),
            fieldFrame: CGRect(x: 40, y: 600, width: 700, height: 60), windowTitle: title
        )
    }

    private func expectSame(_ chunks: [TextChunk], field: String = "", title: String? = nil, limit: Int, _ label: String) {
        let snapshot = snapshot(field, title: title)
        #expect(scalars(ScreenText.render(chunks, for: snapshot, maxCharacters: limit)) == scalars(FullRead.screen(chunks, for: snapshot, limit: limit)), "screen \(label)")
        #expect(
            scalars(RecentWindowText.render(chunks, title: title, appName: "Chat", maxCharacters: limit))
                == scalars(FullRead.recent(chunks, title: title, appName: "Chat", limit: limit)), "recent \(label)"
        )
    }

    private func scalars(_ text: String?) -> [Unicode.Scalar]? { text.map { Array($0.unicodeScalars) } }

    @Test(arguments: 0..<8) func randomWindowsReadTheSame(seed: Int) {
        var generator = TextGenerator(random: SplitMix(state: UInt64(seed)))
        for round in 0..<40 {
            let chunks = generator.chunks()
            let source = chunks.randomElement(using: &generator.random)!.text
            let title = Bool.random(using: &generator.random) ? String(source.prefix(.random(in: 1...400, using: &generator.random))) : nil
            let field = Bool.random(using: &generator.random) ? source : "Sure, I will"
            let limit = [0, 1, 7, 40, 300, 2400].randomElement(using: &generator.random)!
            expectSame(chunks, field: field, title: title, limit: limit, "seed \(seed) round \(round)")
            for chunk in chunks { #expect(scalars(ScreenText.cleaned(chunk.text)) == scalars(FullRead.cleaned(chunk.text))) }
        }
    }

    @Test func longChunksReadTheSame() {
        let sentence = "The quick notes from yesterday were shared with everyone. "
        let prose = String(repeating: sentence, count: 45)
        let lines = String(repeating: sentence + "\n", count: 45)
        let texts = [
            prose, lines, prose + " · 10:30", String(repeating: "x", count: 2600), String(repeating: "7", count: 2600) + "abc",
            String(repeating: "مرحبا بكم في الاجتماع ", count: 150), String(repeating: "👩‍👩‍👧 ok ", count: 500),
            "Shared\n" + String(repeating: "12:45\n\r\n", count: 300) + "Last readable line", "Start" + String(repeating: " ", count: 2600) + "end",
        ]
        for text in texts {
            for y in [0, 900] {
                let frame = CGRect(x: 40, y: y, width: 500, height: 80)
                for other in [text, text + " and one more word", text.uppercased(), "Before it all. " + text] {
                    let chunks = [TextChunk(text: text, frame: frame), TextChunk(text: other, frame: frame.offsetBy(dx: 0, dy: 90))]
                    expectSame(chunks, field: text, limit: 30, "\(text.prefix(20)) \(y)")
                    expectSame(chunks, limit: 2400, "\(text.prefix(20)) \(y)")
                }
            }
        }
    }
}
