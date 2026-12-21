import Foundation
import GWCore

/// Drawn text changes only through the user's input: a newer candidate that extends it takes its place, so a
/// phrase grows without changing under the user's eyes. Newer candidates that disagree stay as alternates.
public enum ShownSuggestion {
    public static func merge(shown: [String], drawn: Bool, update: [String]) -> [String] {
        guard drawn, let current = shown.first else { return update }
        let key = normalized(current)
        let extending = update.first { normalized($0).hasPrefix(key) }
        return ([extending ?? current] + update + shown).uniqued()
    }

    public struct Advance: Equatable, Sendable {
        /// What the last typed character becomes in the candidate, while the input method may still change it.
        public var composing: Character?
        public var rest: String
    }

    /// The part of `candidate` left after `typed`. A last typed character in Hangul matches the candidate's
    /// character there as long as the keys typed so far still lead to it. An inline suggestion releases
    /// Tab when only punctuation remains, unless accepting would still change the composing syllable.
    public static func advance(_ candidate: String, by typed: String, isDraft: Bool = false) -> Advance? {
        let key = normalized(candidate)
        guard let last = typed.last, key.count > typed.count else { return nil }
        let composing: Character?
        if Hangul.isComposable(last) {
            let settled = typed.dropLast()
            guard key.hasPrefix(settled), Hangul.canCompose(last, into: key.dropFirst(settled.count)) else { return nil }
            composing = candidate[candidate.index(candidate.startIndex, offsetBy: settled.count)]
        } else {
            guard key.hasPrefix(typed) else { return nil }
            composing = nil
        }
        let rest = candidate.dropFirst(typed.count)
        if !isDraft, composing == nil || composing == last, rest.allSatisfy({ $0.isPunctuation || $0.isWhitespace }) {
            return nil
        }
        return Advance(composing: composing, rest: String(rest))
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
