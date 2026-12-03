import SwiftUI

/// The window shown once after an update. A release with features to show bumps `release` and lists them in `Page`,
/// each with a demo in `WhatsNewDemos.swift`; its smaller changes go in `changes`. A release with only small changes
/// leaves `release` alone, so the window does not show.
enum WhatsNew {
    static let release = "1.4"

    static let changes = [
        TourChange(symbol: "text.cursor", text: "Selection actions show their names"),
        TourChange(symbol: "checkmark.seal", text: "Proofreading changes correct words less often"),
        TourChange(symbol: "globe", text: "Proofreading fixes Arabic spelling and grammar"),
        TourChange(symbol: "cpu", text: "Proofreading works without Apple Intelligence in English, French, German and Spanish"),
        TourChange(symbol: "keyboard", text: "Suggestions show while typing with Korean, Vietnamese, Japanese and Chinese input methods"),
    ]

    fileprivate enum Page: Int, CaseIterable {
        case proofread, fixes, emoji, changes
    }
}

struct WhatsNewView: View {
    let close: () -> Void

    var body: some View {
        TourView(pageCount: WhatsNew.Page.allCases.count, close: close) { index in
            switch WhatsNew.Page(rawValue: index) ?? .changes {
            case .proofread:
                TourFeaturePage(title: "Proofread with a tap", detail: "Tap the key to fix the text before the caret. Tap again to undo.") {
                    ProofreadDemo()
                }
            case .fixes:
                TourFeaturePage(title: "Fixes on the words", detail: "Misspelled words get a red underline. Tab fixes them all, Esc undoes.") {
                    FixesDemo()
                }
            case .emoji:
                TourFeaturePage(title: "Emoji in a row", detail: "Type : and a name. Arrow keys choose, Tab inserts.") {
                    EmojiDemo()
                }
            case .changes:
                TourChangesPage(title: "Also new", changes: WhatsNew.changes)
            }
        }
    }
}
