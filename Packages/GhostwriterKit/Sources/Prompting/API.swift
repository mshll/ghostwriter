import Foundation
import GWCore

public enum PromptMode: Sendable, Hashable { case inline, draft }

/// What an inline prompt keeps from the one before it in the same field, so the decoded prompt stays valid while the
/// user types: where the text before the caret starts, and the lines above it that can change.
public struct PromptPins: Sendable, Hashable {
    enum Start: Sendable, Hashable {
        case whole
        /// The first characters of the cut text.
        case anchor(String)
    }

    var start: Start
    var lines: [String]
    /// The date line has appeared. It then stays when no time word is near the caret any more.
    var hasDate: Bool
    /// When `lines` stopped matching the text or the time.
    var linesOutdatedSince: Date?

    /// True when prompts built with either start alike.
    public func pinsSamePrompt(as other: PromptPins) -> Bool {
        start == other.start && lines == other.lines
    }
}

public struct PromptContext: Sendable, Hashable {
    /// Text from the window the user was in before this one.
    public struct RecentWindow: Sendable, Hashable {
        public var appName: String
        public var title: String?
        public var host: String?
        public var text: String
        /// Set by `PromptBuilder.fitted`, so building each prompt skips counting the text again.
        public var tokens: Int?

        public init(appName: String, title: String? = nil, host: String? = nil, text: String) {
            self.appName = appName
            self.title = title
            self.host = host
            self.text = text
        }
    }

    public var instructions: String?
    public var userName: String?
    public var appName: String
    public var windowTitle: String?
    public var domain: String?
    public var fieldKind: FieldKind
    public var fieldLabel: String?
    public var now: Date
    public var examples: [String]
    public var clipboard: String?
    public var screenText: String?
    public var recentWindow: RecentWindow?
    public var textBefore: String
    public var textAfter: String
    public var mode: PromptMode
    /// `BuiltPrompt.pins` of the previous inline prompt in this field.
    public var pins: PromptPins?
    /// Cuts the text and writes the changing lines anew, for a prompt that is decoded before it is needed.
    public var renewsPins: Bool

    public init(
        instructions: String? = nil, userName: String? = nil, appName: String, windowTitle: String? = nil,
        domain: String? = nil, fieldKind: FieldKind = .unknown, fieldLabel: String? = nil, now: Date = .now,
        examples: [String] = [], clipboard: String? = nil, screenText: String? = nil,
        recentWindow: RecentWindow? = nil, textBefore: String, textAfter: String = "", mode: PromptMode = .inline,
        pins: PromptPins? = nil, renewsPins: Bool = false
    ) {
        self.instructions = instructions
        self.userName = userName
        self.appName = appName
        self.windowTitle = windowTitle
        self.domain = domain
        self.fieldKind = fieldKind
        self.fieldLabel = fieldLabel
        self.now = now
        self.examples = examples
        self.clipboard = clipboard
        self.screenText = screenText
        self.recentWindow = recentWindow
        self.textBefore = textBefore
        self.textAfter = textAfter
        self.mode = mode
        self.pins = pins
        self.renewsPins = renewsPins
    }
}

/// Token caps per section. `before` and `after` are reserved out of `total` first, so the
/// context sections keep the same size while the user types; `instructions` sits outside `total`.
/// Inline text before the caret that overflows `before` is cut to `before` tokens and then grows by up to
/// `beforeSlack` tokens before it is cut again, so the decoded prompt stays valid while the user types. The old
/// start stays for up to `beforeGrace` more tokens, and outdated lines for up to `linesGrace` seconds, while the
/// engine decodes a prompt with renewed pins.
public struct PromptBudgets: Sendable, Hashable {
    public var screen = 600
    public var clipboard = 300
    public var recentWindow = 350
    public var examples = 400
    public var before = 350
    public var beforeSlack = 96
    public var beforeGrace = 64
    public var linesGrace: TimeInterval = 10
    public var after = 200
    public var instructions = 1000
    public var step = 32
    public var total = 1700

    public init() {}
}

public struct BuiltPrompt: Sendable, Hashable {
    public var text: String
    public var partialWord: String
    public var localSuffix: String?
    public var language: String?
    /// For the next inline prompt's `PromptContext.pins`. Nil when the prompt is a draft.
    public var pins: PromptPins?
    /// The prompt keeps a start or lines that a renewed prompt would change.
    public var isOutdated = false

    public static let stopStrings: [String] = (
        PromptText.labels + [PromptText.preamble, PromptText.recentWindowLabelStart]
    ).map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
    } + [PromptText.separatorStop, PromptText.preambleTail] + EnvironmentLines.stopStarts
}
