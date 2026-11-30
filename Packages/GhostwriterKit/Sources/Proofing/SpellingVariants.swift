/// Spellings that differ from a word only where writers commonly drop or swap a letter form, and that a spell
/// checker accepts either way: in Arabic, hamza on a leading alif and the final taa marbuta and alif maqsura.
/// A leading alif followed by lam is the article, except in short words such as إلى.
public enum SpellingVariants {
    static let leadingAlif: Character = "ا"
    static let hamzaAlifs: [Character] = ["أ", "إ"]
    static let finalSwaps: [Character: Character] = ["ه": "ة", "ي": "ى", "ة": "ه", "ى": "ي"]

    public static func variants(of word: String) -> [String] {
        let letters = Array(word)
        guard letters.count >= 2, letters.allSatisfy(isArabicLetter) else { return [] }
        var result: [String] = []
        if letters[0] == leadingAlif, letters[1] != "ل" || letters.count <= 3 {
            result += hamzaAlifs.map { String([$0] + letters.dropFirst()) }
        }
        if letters.count >= 3, let last = letters.last, let swap = finalSwaps[last] {
            result.append(String(letters.dropLast() + [swap]))
        }
        return result
    }

    /// For each word with variants, the variant the model finds most likely in its place.
    public static func proposedEdits(in text: String, score: EditVerifier.Score) async throws -> [TextEdit] {
        let characters = Array(text)
        var edits: [TextEdit] = []
        for (start, end) in words(in: characters) {
            let word = String(characters[start..<end])
            let candidates = variants(of: word)
            guard !candidates.isEmpty else { continue }
            let before = String(characters[..<start])
            let after = EditVerifier.textAfter(characters, from: end, upTo: characters.count)
            var best: (word: String, logprob: Double)?
            for candidate in candidates {
                let logprob = try await score(before, candidate + after)
                if logprob > best?.logprob ?? -.infinity { best = (candidate, logprob) }
            }
            if let best { edits.append(TextEdit(range: start..<end, original: word, replacement: best.word)) }
        }
        return edits
    }

    static func isArabicLetter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x0621...0x064A).contains($0.value) }
    }

    private static func words(in characters: [Character]) -> [(Int, Int)] {
        var result: [(Int, Int)] = []
        var start: Int?
        for index in 0...characters.count {
            let inWord = index < characters.count && isArabicLetter(characters[index])
            if inWord, start == nil { start = index }
            if !inWord, let wordStart = start {
                result.append((wordStart, index))
                start = nil
            }
        }
        return result
    }
}
