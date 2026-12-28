import CoreGraphics
import GWCore

public struct OverlayAppearance: Sendable, Hashable {
    public var opacity: Double = 0.45
    /// Ghost text size relative to the field's text.
    public var textScale: Double = 1
    public var useFieldColor: Bool = true

    public init() {}
}

/// A short notice near the caret: an icon, a few words and at most one key.
public struct Badge: Sendable, Hashable {
    public enum Icon: Sendable, Hashable {
        case check, alert, undo, busy
    }

    public var icon: Icon?
    public var text: String
    public var hint: KeyHint?

    public init(_ text: String = "", icon: Icon? = nil, hint: KeyHint? = nil) {
        self.icon = icon
        self.text = text
        self.hint = hint
    }

    public static let busy = Badge(icon: .busy)
}

/// A key and what it does, as in "undo esc".
public struct KeyHint: Sendable, Hashable {
    public var action: String?
    public var key: String

    public init(_ key: String, action: String? = nil) {
        self.key = key
        self.action = action
    }
}

/// A word to underline. `rect` is the field's own answer for the word's bounds, if it gave one; `untilCaret` runs
/// from the word's start to the caret when the word ends before it, so the word can be placed on the caret's line
/// when the field gives no bounds.
public struct MarkTarget: Sendable, Hashable {
    public var word: String
    public var rect: CGRect?
    public var untilCaret: String?

    public init(word: String, rect: CGRect?, untilCaret: String?) {
        self.word = word
        self.rect = rect
        self.untilCaret = untilCaret
    }
}

public enum MarkStyle: Sendable, Hashable {
    /// A fix offered and not applied: a wavy red line.
    case offered
    /// Text Ghostwriter changed: a solid green line, with a tint over the word when `filled`.
    case changed(filled: Bool)
}

/// Text with fixed words picked out, shown before the fixes are applied.
public struct FixPreview: Sendable, Hashable {
    public struct Segment: Sendable, Hashable {
        public var text: String
        public var isFix: Bool

        public init(_ text: String, isFix: Bool) {
            self.text = text
            self.isFix = isFix
        }
    }

    public var segments: [Segment]

    public init(_ segments: [Segment]) {
        self.segments = segments
    }
}

public struct EmojiChoice: Sendable, Hashable {
    public var emoji: String
    public var name: String

    public init(emoji: String, name: String) {
        self.emoji = emoji
        self.name = name
    }
}
