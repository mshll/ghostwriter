import Foundation
import NaturalLanguage

/// Corrects text with the suggestion model: a plain-text prompt of worked examples in the text's language, then
/// the text a few sentences at a time, which the model writes out again with its mistakes fixed.
public struct ExampleProofreader: Sendable, Equatable {
    /// The model's greedy continuation of `prompt` to the end of its line, given that it mostly copies `draft`.
    public typealias Rewrite = @Sendable (_ prompt: String, _ draft: String, _ maxTokens: Int) async throws -> String

    public let language: String

    /// Nil for a language without examples: examples in another language make the model translate.
    public init?(language: String?) {
        guard let code = language.map(Self.baseCode), Self.examples[code] != nil else { return nil }
        self.language = code
    }

    /// Whether the examples cover a language code such as "fr" or "fr-CA".
    public static func covers(_ language: String) -> Bool {
        examples[baseCode(language)] != nil
    }

    private static func baseCode(_ language: String) -> String {
        String(language.prefix { $0 != "-" && $0 != "_" })
    }

    /// `sentenceStart`: the words of the sentence before `text` when `text` starts mid-sentence, as written. The
    /// model reads them and continues after them, so it does not treat `text` as a new sentence; they stay as written.
    public func correct(_ text: String, sentenceStart: String = "", rewrite: Rewrite) async throws -> String {
        let prefix = Self.prefix(language: language)
        var lead = sentenceStart
        var lines: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            var corrected = ""
            for chunk in Self.chunks(of: line).map(String.init) {
                let core = chunk.trimmingCharacters(in: .whitespaces)
                guard core.contains(where: \.isLetter) else {
                    corrected += chunk
                    continue
                }
                let written = Self.leadTrimmed(lead)
                let gap = written.isEmpty || lead.last?.isWhitespace == true || chunk.first?.isWhitespace == true ? " " : ""
                let output = try await rewrite(
                    prefix + "Text: \(written)\(written.isEmpty ? "" : gap)\(core)\nFixed:\(written.isEmpty ? "" : " " + written)",
                    gap + core, core.count + 32
                )
                lead = ""
                corrected += Self.keepsCorrecting(core, output: output) ? Proofread(original: chunk, modelOutput: output).corrected : chunk
            }
            lines.append(corrected)
            lead = ""
        }
        return lines.joined(separator: "\n")
    }

    /// The sentence start without the whitespace at either end.
    private static func leadTrimmed(_ lead: String) -> String {
        lead.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Past about 700 characters on one line the model stopped copying it (`gw-eval --proofread --base`).
    static let chunkLimit = 400

    /// The line's sentences in runs of up to `chunkLimit` characters, or one longer sentence; together they are the line.
    static func chunks(of line: String) -> [Substring] {
        guard line.count > chunkLimit else { return [line[...]] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = line
        var chunks: [Substring] = []
        var start = line.startIndex
        var end = start
        tokenizer.enumerateTokens(in: line.startIndex..<line.endIndex) { range, _ in
            if end > start, line.distance(from: start, to: range.upperBound) > chunkLimit {
                chunks.append(line[start..<end])
                start = end
            }
            end = max(end, range.upperBound)
            return true
        }
        chunks.append(line[start...])
        return chunks
    }

    /// An empty output, or one that changes more than a fifth of the line, has cut, translated or rewritten it.
    static func keepsCorrecting(_ line: String, output: String) -> Bool {
        let corrected = output.trimmingCharacters(in: .whitespaces)
        guard !corrected.isEmpty else { return false }
        return Array(corrected).difference(from: Array(line)).count <= max(8, line.count / 5)
    }

    static let header = "Proofreading examples. Each text is copied with its spelling and grammar mistakes fixed. Everything else stays exactly as written.\n\n"

    static func prefix(language: String) -> String {
        header + (examples[language] ?? []).map { "Text: \($0.0)\nFixed: \($0.1)\n\n" }.joined()
    }

    /// (written, fixed) pairs; the last one in each language is already correct and stays as written.
    static let examples: [String: [(String, String)]] = [
        "en": [
            ("Teh meeting was moved to thursday becuase half the team is travelling.",
             "The meeting was moved to Thursday because half the team is travelling."),
            ("i think their going to love it, but its to early to tell.",
             "I think they're going to love it, but it's too early to tell."),
            ("Could you send me the slides before lunch? I want to check the numbers once more.",
             "Could you send me the slides before lunch? I want to check the numbers once more."),
        ],
        "fr": [
            ("Je vous envoie le documant demain matin, désolé pour le retart.",
             "Je vous envoie le document demain matin, désolé pour le retard."),
            ("nous avons visiter le musée hier et les enfant ont adoré.",
             "Nous avons visité le musée hier et les enfants ont adoré."),
            ("Merci pour votre réponse rapide, je reviens vers vous la semaine prochaine.",
             "Merci pour votre réponse rapide, je reviens vers vous la semaine prochaine."),
        ],
        "de": [
            ("Ich habe die Datei gestren abgeschickt und warte auf eine Antwrot.",
             "Ich habe die Datei gestern abgeschickt und warte auf eine Antwort."),
            ("wir treffen uns am montag im büro, der termin ist um zehn uhr.",
             "Wir treffen uns am Montag im Büro, der Termin ist um zehn Uhr."),
            ("Vielen Dank für die schnelle Hilfe, das Problem ist jetzt gelöst.",
             "Vielen Dank für die schnelle Hilfe, das Problem ist jetzt gelöst."),
        ],
        "es": [
            ("Mañana te mando el informe, todavia estoy revisando los numeros.",
             "Mañana te mando el informe, todavía estoy revisando los números."),
            ("ayer fuimos al cine y la pelicula fue muy divertida.",
             "Ayer fuimos al cine y la película fue muy divertida."),
            ("¿Puedes confirmar la hora de la reunión? Necesito avisar al resto del equipo.",
             "¿Puedes confirmar la hora de la reunión? Necesito avisar al resto del equipo."),
        ],
        "ar": [
            ("ذهبنا الى السوق صباحا واشترينا بعض الخضار والفاكهه.",
             "ذهبنا إلى السوق صباحا واشترينا بعض الخضار والفاكهة."),
            ("ارسلت لك الملف امس، ارجو ان تراجعه قبل الاجتماع.",
             "أرسلت لك الملف أمس، أرجو أن تراجعه قبل الاجتماع."),
            ("شكراً جزيلاً على وقتك، سنتواصل معك قريباً.",
             "شكراً جزيلاً على وقتك، سنتواصل معك قريباً."),
        ],
    ]
}
