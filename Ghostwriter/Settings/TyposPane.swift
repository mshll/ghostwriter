import Input
import KeyboardShortcuts
import SwiftUI

struct TyposPane: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        SettingsPaneView(pane: .typos) {
            Section {
                SettingRow(TyposSetting.typoFixes, isOn: $preferences.typoFixesEnabled)
                SettingRow(TyposSetting.autoFix, isOn: $preferences.autoFixTypos)
                    .disabled(!preferences.typoFixesEnabled)
                SettingRow(TyposSetting.sentenceCheck, isOn: $preferences.sentenceTypoCheck)
                    .disabled(!preferences.typoFixesEnabled)
                SettingRow(TyposSetting.holdBack, isOn: $preferences.suppressOnTypo)
                SettingRow(TyposSetting.ignoredWords) {
                    IgnoredWordsButton(words: $preferences.ignoredTypoWords)
                }
            } footer: {
                Text("Typos are checked on this Mac with the system dictionary and the suggestion model. Words you often write are never flagged.")
            }

            Section {
                SettingRow(TyposSetting.proofread, isOn: $preferences.proofreadEnabled)
                SettingRow(TyposSetting.proofreadOnTap, isOn: $preferences.proofreadsOnTap)
                    .disabled(!preferences.proofreadEnabled)
                SettingRow(
                    TyposSetting.proofreadTapKey,
                    subtitle: preferences.proofreadTapKey == .function
                        ? "Set \u{201C}Press \u{1F310} key to\u{201D} to \u{201C}Do Nothing\u{201D} in Keyboard settings." : nil
                ) {
                    Picker("Key", selection: $preferences.proofreadTapKey) {
                        ForEach(TapKey.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .disabled(!preferences.proofreadEnabled || !preferences.proofreadsOnTap)
                SettingRow(TyposSetting.proofreadShortcut) {
                    KeyboardShortcuts.Recorder(for: .proofread)
                }
                .disabled(!preferences.proofreadEnabled)
            } header: {
                Text("Proofread")
            }
        }
    }
}

private struct IgnoredWordsButton: View {
    @Binding var words: [String]
    @State private var isShowing = false

    var body: some View {
        Button(words.isEmpty ? "None" : "\(words.count) \(words.count == 1 ? "word" : "words")\u{2026}") {
            isShowing = true
        }
        .disabled(words.isEmpty)
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            List {
                ForEach(words, id: \.self) { word in
                    HStack {
                        Text(word)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle.fill") {
                            words.removeAll { $0 == word }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 240, height: min(CGFloat(words.count) * 28 + 20, 320))
        }
    }
}

enum TyposSetting: SettingKey {
    case typoFixes, autoFix, sentenceCheck, holdBack, ignoredWords
    case proofread, proofreadOnTap, proofreadTapKey, proofreadShortcut

    var text: SettingText {
        switch self {
        case .typoFixes: SettingText("Suggest fixes for typos", subtitle: "Underlines a misspelled word and shows the fix below the line. Tab applies it; Esc stops flagging that word.", keywords: ["spelling", "correction", "autocorrect"])
        case .autoFix: SettingText("Fix obvious typos as you type", subtitle: "Only when the dictionary and the model agree. Press Esc right after to undo and keep your word.", keywords: ["spelling", "autocorrect", "automatic"])
        case .sentenceCheck: SettingText("Check each sentence when it ends", subtitle: "Offers fixes for typos you typed past.", keywords: ["spelling", "sentence", "period"])
        case .holdBack: SettingText("Hold back suggestions after a likely typo", keywords: ["spelling"])
        case .ignoredWords: SettingText("Words not flagged", subtitle: "Words you kept with Esc or by undoing a fix.", keywords: ["ignore", "dictionary", "spelling", "learn"])
        case .proofread: SettingText("Proofread", subtitle: "Fixes spelling, grammar and punctuation in the text around the cursor, or in the selection. Only words with mistakes change. Do it again or press Esc right after to undo.", keywords: ["typo", "spelling", "grammar", "autocorrect", "correct"])
        case .proofreadOnTap: SettingText("Proofread when you tap a key on its own", keywords: ["modifier", "command", "tap"])
        case .proofreadTapKey: SettingText("Key to tap", keywords: ["modifier", "command", "option", "fn"])
        case .proofreadShortcut: SettingText("Proofread shortcut", keywords: ["hotkey"])
        }
    }
}
