import GWCore
import SwiftUI

struct SuggestionsPane: View {
    @Environment(Preferences.self) private var preferences
    @Environment(AppState.self) private var appState
    @State private var practiceText = ""

    var body: some View {
        @Bindable var preferences = preferences
        SettingsPaneView(pane: .suggestions) {
            Section {
                SettingRow(SuggestionsSetting.showSuggestions, isOn: $preferences.completionsEnabled)
                SettingRow(SuggestionsSetting.length) {
                    Picker("Suggestion length", selection: $preferences.completionLength) {
                        ForEach(CompletionLength.allCases) { length in
                            Text("\(length.title) (\(length.wordLimit))").tag(length)
                        }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                SettingRow(SuggestionsSetting.insideText, isOn: $preferences.midLineEnabled)
                SettingRow(SuggestionsSetting.drafts, isOn: $preferences.draftEnabled)
            }

            Section {
                SettingRow(SuggestionsSetting.punctuation, isOn: $preferences.includeTrailingPunctuation)
                SettingRow(SuggestionsSetting.space, isOn: $preferences.includeTrailingSpace)
                SettingRow(SuggestionsSetting.escape) {
                    Picker("When you press Escape", selection: $preferences.escapeBehavior) {
                        ForEach(EscapeBehavior.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            } header: {
                Text("Accepting")
            } footer: {
                Text("The keys that accept a suggestion are set in Shortcuts.")
            }

            Section {
                SettingRow(SuggestionsSetting.emoji, isOn: $preferences.emojiEnabled)
            } header: {
                Text("Emoji")
            }

            Section {
                SettingRow(SuggestionsSetting.opacity) {
                    Slider(value: $preferences.overlayOpacity, in: 0.2...0.8) {
                        Text("Suggestion opacity")
                    }
                    .frame(width: 200)
                }
                SettingRow(SuggestionsSetting.textSize) {
                    HStack {
                        Text(preferences.overlayTextScale.formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Slider(value: $preferences.overlayTextScale, in: Preferences.textScaleRange, step: 0.05) {
                            Text("Suggestion text size")
                        }
                        .frame(width: 200)
                    }
                }
                SuggestionPreview(opacity: preferences.overlayOpacity, textScale: preferences.overlayTextScale)
                SettingRow(SuggestionsSetting.keyHint, isOn: $preferences.showsAcceptKeyHint)
            } header: {
                Text("Appearance")
            }

            BatterySection()

            Section {
                PracticeField(text: $practiceText, placeholder: "Type the start of a sentence and pause\u{2026}")
                    .frame(height: 90)
                    .settingsSearchTarget(SuggestionsSetting.tryIt)
                if let blocker {
                    Label(blocker, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Try it here")
            } footer: {
                Text("Changes above apply here at once. What you type here is not saved or counted in Statistics.")
            }
        }
    }

    private var blocker: String? {
        if !appState.accessibilityGranted { return "Suggestions appear here once Accessibility access is allowed in General." }
        switch appState.modelStatus {
        case .ready: return nil
        case .downloading: return "Suggestions start when the model finishes downloading."
        case .loading: return "The model is loading."
        case .unloadedWhileOff: return "Suggestions are off everywhere."
        case .notInstalled: return "Download a model in Model to get suggestions."
        case .failed: return "The model failed to load. See Model."
        }
    }
}

private struct SuggestionPreview: View {
    let opacity: Double
    let textScale: Double

    var body: some View {
        Text("Thanks for the update, I\u{2019}ll \(Text("send the revised draft tomorrow.").font(.system(size: NSFont.systemFontSize * textScale)).foregroundStyle(.primary.opacity(opacity)))")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.background, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .accessibilityLabel("Preview of a suggestion at the chosen opacity and size")
    }
}

private struct BatterySection: View {
    @Environment(Preferences.self) private var preferences
    @State private var onBattery = PowerMonitor.isOnBattery

    var body: some View {
        @Bindable var preferences = preferences
        Section {
            SettingRow(SuggestionsSetting.onDemand, isOn: $preferences.batteryOnDemandOnly)
            SettingRow(SuggestionsSetting.shorterOnBattery, isOn: $preferences.batteryShorterCompletions)
            SettingRow(SuggestionsSetting.smallerModel, isOn: $preferences.batterySmallerModel)
        } header: {
            Text("On battery power")
        } footer: {
            Text(onBattery
                 ? "This Mac is on battery now, so these settings are active."
                 : "This Mac is plugged in. These settings apply when it runs on battery.")
        }
        .onAppear { onBattery = PowerMonitor.isOnBattery }
    }
}

extension CompletionLength {
    var wordLimit: String { "Up to \(maxWords) words" }
}

enum SuggestionsSetting: SettingKey {
    case showSuggestions, length, insideText, drafts, punctuation, space, escape
    case emoji, opacity, textSize, keyHint, onDemand, shorterOnBattery, smallerModel, tryIt

    var text: SettingText {
        switch self {
        case .showSuggestions: SettingText("Show suggestions", keywords: ["enable", "disable", "completions", "autocomplete"])
        case .length: SettingText("Suggestion length", subtitle: "Shorter suggestions are right more often. Medium suits most writing.", keywords: ["words", "short", "long", "completions"])
        case .insideText: SettingText("Complete inside existing text", subtitle: "Also suggest when there is text after the cursor on the same line.", keywords: ["mid-line", "middle", "cursor"])
        case .drafts: SettingText("Longer drafts on demand", subtitle: "A shortcut writes a sentence or a paragraph from where you are. Set it in Shortcuts.", keywords: ["paragraph", "sentence", "draft"])
        case .punctuation: SettingText("Take punctuation with the next word", subtitle: "Accepting one word also takes a comma or period attached to it.", keywords: ["accept", "comma", "period"])
        case .space: SettingText("Take the space after the next word", keywords: ["accept"])
        case .escape: SettingText("When you press Escape", keywords: ["esc", "dismiss", "pause", "hide"])
        case .emoji: SettingText("Suggest emoji", subtitle: "Type a colon and a word, for example :smile, to pick an emoji.", keywords: ["colon", "smile"])
        case .textSize: SettingText("Suggestion text size", subtitle: "100% matches the text you type.", keywords: ["font", "bigger", "smaller", "scale", "appearance"])
        case .opacity: SettingText("Suggestion opacity", keywords: ["transparency", "ghost", "grey", "gray", "appearance"])
        case .keyHint: SettingText("Show the accept key after a suggestion", keywords: ["tab", "hint", "keycap", "hide"])
        case .onDemand: SettingText("Only suggest when asked", subtitle: "Suggestions appear only when you press the Suggest Now shortcut.", keywords: ["battery", "power", "on demand"])
        case .shorterOnBattery: SettingText("Shorter suggestions on battery", subtitle: "Short suggestions finish sooner and use less power.", keywords: ["battery", "power"])
        case .smallerModel: SettingText("Use a smaller model", subtitle: "Switches to the smallest downloaded model. Faster and lighter, with somewhat weaker suggestions.", keywords: ["battery", "power"])
        case .tryIt: SettingText("Try it here")
        }
    }
}
