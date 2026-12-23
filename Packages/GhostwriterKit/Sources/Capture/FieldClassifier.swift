import ApplicationServices
import Foundation
import GWCore

enum FieldClassifier {
    struct Input {
        var bundleID: String
        var role: String
        var label: String?
        var domIdentifier: String?
        var url: URL?
        var isWeb: Bool
        var isTerminal: Bool
        var isCodeEditor: Bool
        var isAgentComposer: Bool
        var isCommitMessage: Bool
    }

    static func kind(_ input: Input) -> FieldKind {
        let id = input.bundleID
        let host = input.url?.host().map(DomainPattern.normalize)
        func hostIn(_ patterns: [String]) -> Bool {
            host.map { DomainPattern.matchesAny(patterns, host: $0) } ?? false
        }

        if input.isTerminal { return .terminal }
        if input.isAgentComposer { return .aiPrompt }
        if input.isCommitMessage { return .commitMessage }
        if input.isCodeEditor { return .code }
        if looksLikeSearch(input) { return .search }
        if AppCatalog.aiApps.contains(id) || hostIn(AppCatalog.aiHosts) || input.url.map(AppCatalog.isAIPage) == true {
            return .aiPrompt
        }
        if AppCatalog.mailApps.contains(id) || hostIn(AppCatalog.mailHosts) { return .email }
        if AppCatalog.chatApps.contains(id) || hostIn(AppCatalog.chatHosts) { return .chat }
        if AppCatalog.documentApps.contains(id) || hostIn(AppCatalog.documentHosts) { return .document }
        if input.isWeb, input.role == kAXTextFieldRole || input.role == kAXComboBoxRole { return .form }
        return .unknown
    }

    private static func looksLikeSearch(_ input: Input) -> Bool {
        guard input.role == kAXTextFieldRole || input.role == kAXComboBoxRole else { return false }
        let hints = [input.label, input.domIdentifier].compactMap { $0?.lowercased() }
        return hints.contains { $0.contains("search") }
    }

    static func direction(before: String, after: String) -> WritingDirection {
        let paragraphStart = before.lastIndex(where: \.isNewline).map { before.index(after: $0) } ?? before.startIndex
        let paragraphTail = after.prefix { !$0.isNewline }
        let paragraph = Array(before[paragraphStart...].unicodeScalars) + Array(paragraphTail.unicodeScalars)
        if let first = paragraph.lazy.compactMap(strongDirection).first { return first }
        return before.unicodeScalars.reversed().lazy.compactMap(strongDirection).first ?? .leftToRight
    }

    static func direction(of character: Character) -> WritingDirection? {
        character.unicodeScalars.lazy.compactMap(strongDirection).first
    }

    private static func strongDirection(_ scalar: Unicode.Scalar) -> WritingDirection? {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return isRightToLeftScript(scalar.value) ? .rightToLeft : .leftToRight
        default:
            return nil
        }
    }

    private static func isRightToLeftScript(_ value: UInt32) -> Bool {
        switch value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }
}

enum SecretFieldHints {
    private static let passwordWords = [
        "password", "passcode", "passwort", "mot de passe", "contraseña", "senha", "wachtwoord", "пароль",
        "كلمة المرور", "كلمة السر", "パスワード", "密码", "密碼", "비밀번호",
    ]
    private static let credentialAutofillTypes: Set<String> = ["credentials", "strong password"]

    static func mentionsPassword(_ label: String) -> Bool {
        passwordWords.contains {
            label.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
        }
    }

    static func isCredentialAutofill(_ autofillType: String?) -> Bool {
        autofillType.map(credentialAutofillTypes.contains) ?? false
    }

    static func isPaymentAutofill(_ autofillType: String?) -> Bool {
        autofillType == "credit card"
    }

    private static let paymentOrOneTimeCodePhrases: Set<String> = Set([
        "card number", "card num", "card no", "cc number", "cc num", "credit card", "debit card", "cc csc",
        "cvv", "cvv2", "cvc", "cvc2", "csc", "security code", "card verification", "cc exp", "card expiry",
        "card exp", "expiry date", "expiration date", "exp date", "mm yy", "mm yyyy",
        "one time code", "one time passcode", "one time password", "otp", "verification code",
        "authentication code", "2fa code",
        "رقم البطاقة", "بطاقة الائتمان", "رمز الأمان", "تاريخ الانتهاء", "رمز التحقق", "رمز لمرة واحدة",
        "numéro de carte", "carte bancaire", "carte de crédit", "cryptogramme", "date d expiration", "mm aa",
        "code de vérification", "code à usage unique",
        "kartennummer", "kreditkarte", "prüfnummer", "sicherheitscode", "ablaufdatum", "gültig bis", "mm jj",
        "bestätigungscode", "einmalcode",
        "número de tarjeta", "tarjeta de crédito", "código de seguridad", "fecha de vencimiento",
        "fecha de caducidad", "código de verificación",
    ].map { words($0).joined() })
    private static let longestPhraseWords = 4
    private static let cardNumberDigits = 13...19

    static func namesPaymentOrOneTimeCode(_ name: String) -> Bool {
        let words = words(name)
        if !words.isEmpty, words.allSatisfy({ $0.allSatisfy(\.isNumber) }),
           cardNumberDigits.contains(words.reduce(0) { $0 + $1.count }) {
            return true
        }
        for start in words.indices {
            var run = ""
            for word in words[start..<min(start + longestPhraseWords, words.count)] {
                run += word
                if paymentOrOneTimeCodePhrases.contains(run) { return true }
            }
        }
        return false
    }

    private static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousIsLowercase = false
        for character in text {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current) }
                current = ""
                previousIsLowercase = false
                continue
            }
            if previousIsLowercase, character.isUppercase {
                words.append(current)
                current = ""
            }
            current.append(character)
            previousIsLowercase = character.isLowercase
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
    }
}

/// Browsers show web pages over these schemes; anything else there is browser or extension UI, such as a
/// password manager popup. Other apps load their own UI over custom schemes, so only extension pages are refused.
/// A `blob:` URL names the origin of the page that made it, and is judged as that page; an opaque origin (`null`)
/// is a page's sandboxed frame, whose enclosing pages are judged on their own.
enum PageScheme {
    private static let webPageSchemes: Set<String> = ["http", "https", "file", "about"]

    static func isReadable(_ url: URL, inBrowser: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return true }
        if scheme == "blob" {
            let origin = url.absoluteString.dropFirst("blob:".count)
            if origin.hasPrefix("null/") { return true }
            return URL(string: String(origin)).map { isReadable($0, inBrowser: inBrowser) } ?? false
        }
        return inBrowser ? webPageSchemes.contains(scheme) : !scheme.hasSuffix("extension")
    }
}

enum TextNormalizer {
    static func normalizeLineBreaks(_ text: String) -> String {
        guard text.contains(where: { $0 == "\r\n" || $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) else {
            return text
        }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "\r\n", "\r", "\u{2028}", "\u{2029}": result.append("\n")
            default: result.append(character)
            }
        }
        return result
    }
}
