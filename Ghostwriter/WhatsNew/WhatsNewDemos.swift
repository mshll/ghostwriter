import Input
import Overlay
import SwiftUI

/// Proofreads the sample sentence when the user taps their key, and takes it back on the next tap.
struct ProofreadDemo: View {
    @Environment(Preferences.self) private var preferences
    @State private var fixed = false
    @State private var keyDown = false
    @State private var taps = ModifierTapMonitor()

    var body: some View {
        let tapKey = preferences.proofreadTap
        let shown = fixed || tapKey == nil
        let mark: MarkStyle? = shown ? .changed(filled: true) : nil
        VStack(spacing: 22) {
            DemoPaper {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("I'll send ")
                        DemoWord(text: shown ? "their" : "there", mark: mark)
                        Text(" notes ")
                        DemoWord(text: shown ? "tomorrow" : "tomorow", mark: mark)
                        Text(" once ")
                        DemoWord(text: shown ? "it's" : "its", mark: mark)
                        Text(" done.")
                    }
                    ChromeSample.badge(Badge("3 fixed", icon: .check, hint: KeyHint((tapKey?.displayName ?? "esc").lowercased(), action: "undo")))
                        .opacity(shown ? 1 : 0)
                }
            }
            TapKeyMenu(isDown: keyDown)
        }
        .onAppear { taps.onTap = tapped }
        .onChange(of: tapKey, initial: true) { taps.key = tapKey }
        .onDisappear { taps.key = nil }
    }

    private func tapped() {
        withAnimation(.snappy(duration: 0.25)) {
            fixed.toggle()
            keyDown = true
        }
        withAnimation(.snappy(duration: 0.2).delay(0.15)) { keyDown = false }
    }
}

/// The key that proofreads, as a key on the keyboard that opens a menu of the others. Choosing a key turns
/// proofreading on.
struct TapKeyMenu: View {
    let isDown: Bool

    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        VStack(spacing: 8) {
            Menu {
                Picker("Key", selection: $preferences.proofreadTap) {
                    Text("Off").tag(TapKey?.none)
                    ForEach(TapKey.allCases) { Text($0.displayName).tag(TapKey?.some($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                DemoKey(name: preferences.proofreadTap?.displayName ?? "Off", isDown: isDown, opensMenu: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Proofread key")
            Text("Set \u{201C}Press \u{1F310} key to\u{201D} to \u{201C}Do Nothing\u{201D} in Keyboard settings.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .opacity(preferences.proofreadTap == .function ? 1 : 0)
        }
    }
}

private extension Preferences {
    var proofreadTap: TapKey? {
        get { proofreadEnabled && proofreadsOnTap ? proofreadTapKey : nil }
        set {
            proofreadsOnTap = newValue != nil
            guard let newValue else { return }
            proofreadTapKey = newValue
            proofreadEnabled = true
        }
    }
}

/// A misspelled word is offered a fix, Tab takes it, Esc takes it back.
struct FixesDemo: View {
    nonisolated enum Phase: DemoPhase {
        case typed, offered, tabDown, fixed, escDown

        static let still = Phase.offered

        var hold: Duration {
            switch self {
            case .typed: .milliseconds(700)
            case .offered, .fixed: .milliseconds(1800)
            case .tabDown, .escDown: .milliseconds(250)
            }
        }

        var key: String? {
            switch self {
            case .typed: nil
            case .offered, .tabDown: "tab"
            case .fixed, .escDown: "esc"
            }
        }
    }

    var body: some View {
        DemoLoop { (phase: Phase) in
            let isFixed = phase == .tabDown || phase == .fixed
            VStack(spacing: 22) {
                DemoPaper {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("See you at ")
                            DemoWord(
                                text: isFixed ? "the" : "teh",
                                mark: isFixed ? .changed(filled: false) : phase == .offered ? .offered : nil
                            )
                            Text(" office.")
                        }
                        ZStack(alignment: .topLeading) {
                            ChromeSample.fixPreview(
                                FixPreview([.init("See you at ", isFix: false), .init("the", isFix: true), .init(" office.", isFix: false)]),
                                keys: ["tab", "esc"], fontSize: 15
                            )
                            .opacity(phase == .offered ? 1 : 0)
                            ChromeSample.badge(Badge("Undo", icon: .undo, hint: KeyHint("esc")))
                                .opacity(isFixed ? 1 : 0)
                        }
                    }
                }
                DemoKey(name: phase.key ?? "", isDown: phase == .tabDown || phase == .escDown)
                    .opacity(phase.key == nil ? 0 : 1)
            }
        }
    }
}

/// A colon and a name bring up a row of emoji; an arrow key moves along it and Tab inserts.
struct EmojiDemo: View {
    nonisolated enum Phase: DemoPhase {
        case colon, f, fi, rightDown, chosen, tabDown, inserted

        static let still = Phase.chosen

        var hold: Duration {
            switch self {
            case .colon, .f: .milliseconds(350)
            case .fi, .chosen: .milliseconds(1100)
            case .rightDown, .tabDown: .milliseconds(250)
            case .inserted: .milliseconds(1600)
            }
        }

        var query: String? {
            switch self {
            case .colon: ""
            case .f: "f"
            case .fi, .rightDown, .chosen: "fi"
            case .tabDown, .inserted: nil
            }
        }

        var key: String? {
            switch self {
            case .colon, .f, .inserted: nil
            case .fi, .rightDown: "→"
            case .chosen, .tabDown: "tab"
            }
        }
    }

    private static let choices = [
        EmojiChoice(emoji: "🔥", name: "fire"),
        EmojiChoice(emoji: "🎆", name: "fireworks"),
        EmojiChoice(emoji: "🚒", name: "fire engine"),
        EmojiChoice(emoji: "🧨", name: "firecracker"),
        EmojiChoice(emoji: "🧯", name: "fire extinguisher"),
        EmojiChoice(emoji: "🎇", name: "sparkler"),
    ]

    var body: some View {
        DemoLoop { (phase: Phase) in
            let showsStrip = phase.query == "fi"
            VStack(spacing: 22) {
                DemoPaper {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 1) {
                            Text(phase.query.map { "Launch day :\($0)" } ?? "Launch day 🎆")
                            Rectangle().fill(.tint).frame(width: 2, height: 18)
                        }
                        ChromeSample.emojiStrip(Self.choices, selected: phase == .fi ? 0 : 1, query: "fi", key: "tab")
                            .opacity(showsStrip ? 1 : 0)
                    }
                }
                DemoKey(name: phase.key ?? "", isDown: phase == .rightDown || phase == .tabDown)
                    .opacity(phase.key == nil ? 0 : 1)
            }
        }
    }
}

/// Reports taps of `key` while this app is active.
final class ModifierTapMonitor {
    var key: TapKey? {
        didSet {
            recognizer = ModifierTapRecognizer(key: key)
            key == nil ? stop() : start()
        }
    }
    var onTap: () -> Void = {}

    private var recognizer = ModifierTapRecognizer(key: nil)
    private var monitor: Any?

    private func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let change = ModifierChange(keyCode: event.keyCode, flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))
            if recognizer.handle(change) { onTap() }
        case .keyDown:
            recognizer.interrupt(keyCode: event.keyCode)
        default:
            recognizer.interrupt()
        }
    }
}
