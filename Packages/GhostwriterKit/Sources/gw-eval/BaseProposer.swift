import Foundation
import Inference
import Proofing

enum BaseProposerMode: String { case none, quick, full }

/// Proposes corrections with the suggestion model itself: a plain-text prompt of worked examples, then the text
/// line by line, each decoded greedily with the line as its draft.
struct BaseProposer {
    var engine: CompletionEngine
    var promptName: String
    var lookahead: Int

    struct Output: Codable {
        var output: String
        var milliseconds: Double
        var tokens: Int
        var decodes: Int
    }

    static let header = "Proofreading examples. Each text is copied with its spelling and grammar mistakes fixed. Everything else stays exactly as written.\n\n"

    /// (written, fixed) pairs; the fixed text equals the written one where nothing is wrong.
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

    static let languages = ["en", "fr", "de", "es", "ar"]

    /// `mixed`: every language's examples, the same prompt for any text. `lang`: only the text's language.
    static func prefix(_ name: String, language: String) throws -> String {
        let pairs: [(String, String)]
        switch name {
        case "mixed":
            // Round-robin over languages so no language sits only at the start.
            pairs = (0..<3).flatMap { index in languages.compactMap { examples[$0]?[index] } }
        case "lang":
            pairs = examples[language] ?? examples["en"] ?? []
        default:
            throw UsageError("unknown base prompt \(name)")
        }
        return header + pairs.map { "Text: \($0.0)\nFixed: \($0.1)\n\n" }.joined()
    }

    func correct(_ text: String, language: String) async throws -> Output {
        let prefix = try Self.prefix(promptName, language: language)
        let start = ContinuousClock.now
        var lines: [String] = []
        var tokens = 0
        var decodes = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let core = line.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty else {
                lines.append(line)
                continue
            }
            let result = try await engine.rewrite(
                prompt: prefix + "Text: \(core)\nFixed:", draft: " " + core, maxTokens: core.count + 32, lookahead: lookahead
            )
            tokens += result.tokens
            decodes += result.decodes
            lines.append(Proofread(original: line, modelOutput: result.text).corrected)
        }
        return Output(output: lines.joined(separator: "\n"), milliseconds: milliseconds(since: start), tokens: tokens, decodes: decodes)
    }

    /// Outputs per row id, read from and saved to `cache` when given.
    func propose(_ rows: [ProofreadRow], cache cacheURL: URL?) async throws -> [String: Output] {
        var cache: [String: Output] = [:]
        if let cacheURL, FileManager.default.fileExists(atPath: cacheURL.path) {
            cache = try JSONDecoder().decode([String: Output].self, from: Data(contentsOf: cacheURL))
        }
        var outputs: [String: Output] = [:]
        for (index, row) in rows.enumerated() {
            guard let text = row.text else { continue }
            let key = "\(promptName)|\(row.id)|\(text.hashValueStable)"
            if let cached = cache[key] {
                outputs[row.id] = cached
                continue
            }
            let output = try await correct(text, language: row.lang)
            outputs[row.id] = output
            cache[key] = output
            if (index + 1) % 50 == 0 {
                print("base proposed \(index + 1)/\(rows.count) rows")
                if let cacheURL { try JSONEncoder().encode(cache).write(to: cacheURL) }
            }
        }
        if let cacheURL { try JSONEncoder().encode(cache).write(to: cacheURL) }
        return outputs
    }

    /// The base model alone by scope size, median of 3, as `measureCorrectorLatency` builds scopes.
    func measureLatency(_ rows: [ProofreadRow]) async throws {
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        _ = try await correct("Warm up the model with a short sentence.", language: "en")
        print("\nbase model alone\nlang  chars  ms  tokens  decodes")
        for language in ["en", "fr", "ar"] {
            let texts = rows.filter { $0.lang == language && $0.kind != "clean" }.compactMap(\.text)
            for size in [300, 600, 1_000, 2_000] {
                var scope = ""
                for text in texts where scope.count + text.count + 2 <= size {
                    scope += (scope.isEmpty ? "" : "\n\n") + text
                }
                var times: [Double] = []
                var last: Output?
                for _ in 0..<3 {
                    let output = try await correct(scope, language: language)
                    times.append(output.milliseconds)
                    last = output
                }
                print([language + "  ", String(scope.count).leftPadded(5), format(median(times), 0).leftPadded(6),
                       String(last?.tokens ?? 0).leftPadded(7), String(last?.decodes ?? 0).leftPadded(8)].joined(separator: " "))
            }
        }
    }
}

extension String {
    var hashValueStable: String {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
