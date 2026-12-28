import Foundation
import GWCore
import Inference
import Proofing

struct ActiveSuggestion: Equatable {
    enum Kind: Equatable {
        case completion
        case draft
        case typos([TypoFix])
    }

    var fieldID: FieldID
    var anchor: String
    var candidates: [Phrase]
    var kind: Kind
    var isDrawn = false
    /// The rest of a phrase whose start was drawn: it counts as the same suggestion.
    var isRest = false
    /// What the field's last character becomes in the candidates: an input method may still be composing it.
    var composing: Character?

    /// The text that shows.
    var text: String { candidates.first?.shown ?? "" }

    /// What an accept of `chunk` puts in the field. The composing character's target takes its place when the
    /// field shows it differently.
    func insertion(of chunk: String) -> (text: String, replacing: Int) {
        guard let composing, composing != anchor.last else { return (chunk, 0) }
        return (String(composing) + chunk, 1)
    }

    func advanced(to textBefore: String) -> ActiveSuggestion? {
        if case .typos = kind {
            return textBefore == anchor ? self : nil
        }
        guard textBefore != anchor else { return self }
        let start = composingTarget.map { _ in String(anchor.dropLast()) } ?? anchor
        let full = composingTarget.map { target in candidates.map { $0.preceded(by: target) } } ?? candidates
        guard let typed = Self.typed(from: start, to: textBefore) else { return nil }
        guard !typed.isEmpty else {
            return ActiveSuggestion(fieldID: fieldID, anchor: textBefore, candidates: full, kind: kind, isDrawn: isDrawn, isRest: isRest)
        }
        let advances = full.compactMap { ShownSuggestion.advance($0, by: typed, isDraft: kind == .draft) }
        guard let first = advances.first else { return nil }
        let isDrawn = isDrawn && typed.count < (full.first?.shown.count ?? 0)
        return ActiveSuggestion(
            fieldID: fieldID,
            anchor: textBefore,
            candidates: advances.filter { $0.composing == first.composing }.map(\.rest),
            kind: kind,
            isDrawn: isDrawn,
            isRest: isRest || (self.isDrawn && !isDrawn),
            composing: first.composing
        )
    }

    /// A suggestion asked for text that ends in a syllable can follow the input method changing that syllable.
    private var composingTarget: Character? {
        if let composing { return composing }
        guard let last = anchor.last, Hangul.isComposable(last) else { return nil }
        return last
    }

    /// Normalization maps each character to one character, so when the raw text extends the anchor only the
    /// appended part needs it.
    private static func typed(from anchor: String, to textBefore: String) -> String? {
        if textBefore.hasPrefix(anchor) {
            return ShownSuggestion.normalized(String(textBefore.dropFirst(anchor.count)))
        }
        return TextContinuation.appended(
            from: ShownSuggestion.normalized(anchor), to: ShownSuggestion.normalized(textBefore)
        ).map(String.init)
    }

    func merged(with newer: ActiveSuggestion) -> ActiveSuggestion {
        guard newer.anchor == anchor, newer.kind == kind else { return newer }
        guard newer.composingTarget == composingTarget else { return isDrawn ? self : newer }
        let candidates = ShownSuggestion.merge(shown: self.candidates, drawn: isDrawn, update: newer.candidates)
        let continues = candidates.first?.text.hasPrefix(self.candidates.first?.text ?? "") ?? false
        return ActiveSuggestion(
            fieldID: fieldID, anchor: anchor, candidates: candidates, kind: kind, isDrawn: isDrawn, isRest: isRest && continues,
            composing: composing
        )
    }
}

enum TextContinuation {
    /// Long fields are read through a window that drops leading text as the caret moves (3300 UTF-16 units).
    private static let windowedLength = 3_000
    private static let tailLength = 256
    private static let maxAppended = 256
    private static let stemLength = 16

    static func appended(from old: String, to new: String) -> Substring? {
        if new.hasPrefix(old) { return new.dropFirst(old.count) }
        guard old.utf16.count >= windowedLength, new.utf16.count >= windowedLength else { return nil }
        let tail = old.suffix(tailLength)
        guard let range = new.range(of: tail, options: .backwards),
              new.distance(from: range.upperBound, to: new.endIndex) <= maxAppended else { return nil }
        return new[range.upperBound...]
    }

    /// The spaces that end `typed`, when `visible` ends with the characters typed just before them.
    static func trailingSpaces(typed: String, visible: String) -> String {
        let spaces = typed.reversed().prefix { $0 == " " }
        let stem = typed.dropLast(spaces.count).suffix(stemLength)
        guard !spaces.isEmpty, !stem.isEmpty, visible.hasSuffix(stem) else { return "" }
        return String(spaces)
    }
}
