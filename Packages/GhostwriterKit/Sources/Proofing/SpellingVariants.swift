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
    public static func proposedEdits(
        in text: String, textAfterLimit: Int = EditVerifier.defaultTextAfter, score: EditVerifier.Score
    ) async throws -> [ScoredEdit] {
        let characters = Array(text)
        var edits: [ScoredEdit] = []
        for (start, end) in words(in: characters) {
            let candidates = variants(of: String(characters[start..<end]))
            guard !candidates.isEmpty else { continue }
            if let best = try await EditVerifier.best(
                of: candidates, replacing: start..<end, in: characters, textAfterLimit: textAfterLimit, score: score
            ) {
                edits.append(best)
            }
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
