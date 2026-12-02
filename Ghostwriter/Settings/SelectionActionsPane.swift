import Actions
import Input
import KeyboardShortcuts
import SwiftUI

struct SelectionActionsPane: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        SettingsPaneView(pane: .selectionActions) {
            Section {
                AvailabilityRow()
                SettingRow(SelectionActionsSetting.offer, isOn: $preferences.selectionActionsEnabled)
                SettingRow(SelectionActionsSetting.shortcut) {
                    KeyboardShortcuts.Recorder(for: .selectionActions)
                }
                .disabled(!preferences.selectionActionsEnabled)
                SettingRow(SelectionActionsSetting.toolbarOnSelect, isOn: $preferences.showsSelectionActionsOnSelect)
                .disabled(!preferences.selectionActionsEnabled)
            }

            Section {
                SettingRow(SelectionActionsSetting.proofread, isOn: $preferences.proofreadEnabled)
                SettingRow(SelectionActionsSetting.proofreadOnTap, isOn: $preferences.proofreadsOnTap)
                    .disabled(!preferences.proofreadEnabled)
                SettingRow(
                    SelectionActionsSetting.proofreadTapKey,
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
                SettingRow(SelectionActionsSetting.proofreadShortcut) {
                    KeyboardShortcuts.Recorder(for: .proofread)
                }
                .disabled(!preferences.proofreadEnabled)
            } header: {
                Text("Proofread")
            }

            Section {
                ForEach(WritingAction.allCases) { action in
                    Toggle(isOn: $preferences[isEnabled: action]) {
                        Label(action.title, systemImage: action.symbol)
                    }
                    .settingsSearchTarget(SelectionActionsSetting.action(action))
                }
                SettingRow(SelectionActionsSetting.translateInto) {
                    Picker("Translate into", selection: $preferences.translateTargetLanguage) {
                        ForEach(WritingAction.translationLanguages, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            } header: {
                Text("Actions in the panel")
            } footer: {
                Text("Number keys pick an action, Return replaces your selection, \u{2318}C copies the result. A single word or short phrase also offers synonyms.")
            }
            .disabled(!preferences.selectionActionsEnabled)
        }
    }
}

extension Preferences {
    subscript(isEnabled action: WritingAction) -> Bool {
        get { enabledActions.contains(action) }
        set {
            if newValue {
                enabledActions.insert(action)
            } else {
                enabledActions.remove(action)
            }
        }
    }
}

private struct AvailabilityRow: View {
    var body: some View {
        if WritingAssistant.isAvailable {
            Label("Apple Intelligence is ready", systemImage: "apple.intelligence")
                .foregroundStyle(.secondary)
        } else {
            Label(
                WritingAssistant.unavailableReason ?? "Apple Intelligence is unavailable, so selection actions are hidden.",
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
        }
    }
}

enum SelectionActionsSetting: SettingKey, Hashable {
    case offer, shortcut, toolbarOnSelect
    case proofread, proofreadOnTap, proofreadTapKey, proofreadShortcut
    case action(WritingAction)
    case translateInto

    nonisolated static var allCases: [Self] {
        [.offer, .shortcut, .toolbarOnSelect, .proofread, .proofreadOnTap, .proofreadTapKey, .proofreadShortcut] + WritingAction.allCases.map(Self.action) + [.translateInto]
    }

    var text: SettingText {
        switch self {
        case .offer: SettingText("Offer actions for selected text", subtitle: "Select text in any app and press the shortcut to rephrase, fix, shorten or translate it with Apple Intelligence, on this Mac.", keywords: ["apple intelligence", "rewrite", "rephrase"])
        case .shortcut: SettingText("Shortcut", keywords: ["hotkey"])
        case .toolbarOnSelect: SettingText("Show the toolbar when you select text", subtitle: "The toolbar appears once you stop selecting. Typing, clicking elsewhere or Esc hides it.", keywords: ["popup", "selection"])
        case .proofread: SettingText("Proofread", subtitle: "Fixes spelling, grammar and punctuation in the text around the cursor, or in the selection. Only words with mistakes change. Do it again or press Esc right after to undo.", keywords: ["typo", "spelling", "grammar", "autocorrect", "correct"])
        case .proofreadOnTap: SettingText("Proofread when you tap a key on its own", keywords: ["modifier", "command", "tap"])
        case .proofreadTapKey: SettingText("Key to tap", keywords: ["modifier", "command", "option", "fn"])
        case .proofreadShortcut: SettingText("Proofread shortcut", keywords: ["hotkey"])
        case .action(let action): SettingText(action.title)
        case .translateInto: SettingText("Translate into", keywords: ["language", "translation"])
        }
    }
}
