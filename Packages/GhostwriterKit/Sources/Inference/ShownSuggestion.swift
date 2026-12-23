import Foundation
import GWCore

/// Suggested text, of which only the start may show.
public struct Phrase: Sendable, Hashable {
    public var text: String
    /// Character offsets, in order, where a word starts that is too unlikely to show before the words ahead of it
    /// are accepted or typed.
    public private(set) var unsureStarts: [Int]

    public init(_ text: String, unsureStarts: [Int] = []) {
        self.text = text
        self.unsureStarts = unsureStarts.filter { $0 > 0 }
    }

    /// The first word always shows, with any punctuation before it.
    public var shown: String {
        let parts = unsureStarts.lazy.map { text.prefix($0) }
        return String(parts.first { $0.contains { $0.isLetter || $0.isNumber } } ?? text[...])
    }

    public func preceded(by character: Character) -> Phrase {
        Phrase(String(character) + text, unsureStarts: unsureStarts.map { $0 + 1 })
    }

    func dropping(_ count: Int) -> Phrase {
        Phrase(String(text.dropFirst(count)), unsureStarts: unsureStarts.map { $0 - count })
    }
}

extension Phrase: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(value) }
}

/// Drawn text changes only through the user's input: a newer candidate that extends it takes its place, so a
/// phrase grows without changing under the user's eyes. Newer candidates that disagree stay as alternates.
public enum ShownSuggestion {
    public static func merge(shown: [Phrase], drawn: Bool, update: [Phrase]) -> [Phrase] {
        guard drawn, let current = shown.first else { return update }
        let key = normalized(current.shown)
        let extending = update.first { normalized($0.shown).hasPrefix(key) }
        return ([extending ?? current] + update + shown).uniqued()
    }

    public struct Advance: Equatable, Sendable {
        /// What the last typed character becomes in the candidate, while the input method may still change it.
        public var composing: Character?
        public var rest: Phrase
    }

    /// The part of `candidate` left after `typed`. A last typed character in Hangul matches the candidate's
    /// character there as long as the keys typed so far still lead to it. An inline suggestion releases
    /// Tab when only punctuation remains, unless accepting would still change the composing syllable.
    public static func advance(_ candidate: Phrase, by typed: String, isDraft: Bool = false) -> Advance? {
        let key = normalized(candidate.text)
        guard let last = typed.last, key.count > typed.count else { return nil }
        let composing: Character?
        if Hangul.isComposable(last) {
            let settled = typed.dropLast()
            guard key.hasPrefix(settled), Hangul.canCompose(last, into: key.dropFirst(settled.count)) else { return nil }
            composing = candidate.text.dropFirst(settled.count).first
        } else {
            guard key.hasPrefix(typed) else { return nil }
            composing = nil
        }
        let rest = candidate.dropping(typed.count)
        if !isDraft, composing == nil || composing == last, rest.text.allSatisfy({ $0.isPunctuation || $0.isWhitespace }) {
            return nil
        }
        return Advance(composing: composing, rest: rest)
    }

    public static func normalized(_ text: String) -> String {
        String(text.map { character -> Character in
            switch character {
            case "\u{2018}", "\u{2019}": "'"
            case "\u{201C}", "\u{201D}": "\""
            case "\u{00A0}": " "
            default: character
            }
        })
    }
}

extension Array where Element: Hashable {
    fileprivate func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
