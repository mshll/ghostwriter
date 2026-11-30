import Foundation

/// A Korean input method builds each syllable key by key and may still change the last one: 드 becomes 들 with a
/// final consonant, which moves on to start the next syllable when a vowel follows (드리).
public enum Hangul {
    private static let syllables: ClosedRange<UInt32> = 0xAC00...0xD7A3
    private static let jamo: ClosedRange<UInt32> = 0x3131...0x318E

    private static let initials = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    private static let vowels = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    private static let finals = Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ")

    private static let compounds: [Character: String] = [
        "ㅘ": "ㅗㅏ", "ㅙ": "ㅗㅐ", "ㅚ": "ㅗㅣ", "ㅝ": "ㅜㅓ", "ㅞ": "ㅜㅔ", "ㅟ": "ㅜㅣ", "ㅢ": "ㅡㅣ",
        "ㄳ": "ㄱㅅ", "ㄵ": "ㄴㅈ", "ㄶ": "ㄴㅎ", "ㄺ": "ㄹㄱ", "ㄻ": "ㄹㅁ", "ㄼ": "ㄹㅂ", "ㄽ": "ㄹㅅ",
        "ㄾ": "ㄹㅌ", "ㄿ": "ㄹㅍ", "ㅀ": "ㄹㅎ", "ㅄ": "ㅂㅅ",
    ]

    /// A syllable or a lone letter: what the input method may still be composing.
    public static func isComposable(_ character: Character) -> Bool {
        guard let value = scalar(of: character) else { return false }
        return syllables.contains(value) || jamo.contains(value)
    }

    /// A lone letter, shown while it does not make a syllable yet.
    public static func isJamo(_ character: Character) -> Bool {
        scalar(of: character).map(jamo.contains) ?? false
    }

    /// The letters typed for `character` on a two-set keyboard, in order; nil for anything that is not Hangul.
    public static func keys(of character: Character) -> [Character]? {
        guard let value = scalar(of: character) else { return nil }
        if jamo.contains(value) { return split(character) }
        guard syllables.contains(value) else { return nil }
        let index = Int(value - syllables.lowerBound)
        let final = index % 28
        var keys = [initials[index / 588]] + split(vowels[index % 588 / 28])
        if final > 0 { keys += split(finals[final - 1]) }
        return keys
    }

    /// Whether `composing`, the last character the input method shows, can still turn into the start of `text`.
    public static func canCompose(_ composing: Character, into text: Substring) -> Bool {
        guard let typed = keys(of: composing) else { return false }
        var expected: [Character] = []
        for character in text {
            guard expected.count < typed.count else { break }
            guard let next = keys(of: character) else { return false }
            expected += next
        }
        return expected.starts(with: typed)
    }

    private static func split(_ letter: Character) -> [Character] {
        compounds[letter].map(Array.init) ?? [letter]
    }

    private static func scalar(of character: Character) -> UInt32? {
        let scalars = character.unicodeScalars
        guard scalars.count == 1 else { return nil }
        return scalars.first?.value
    }
}
