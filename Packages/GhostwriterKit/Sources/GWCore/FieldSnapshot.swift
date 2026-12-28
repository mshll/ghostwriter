import CoreGraphics
import Foundation

public struct FieldID: Sendable, Hashable {
    public var pid: pid_t
    public var elementHash: UInt

    public init(pid: pid_t, elementHash: UInt) {
        self.pid = pid
        self.elementHash = elementHash
    }
}

public enum FieldKind: String, Sendable, Codable, CaseIterable {
    case email, chat, document, search, terminal, code, form, aiPrompt, commitMessage, unknown
}

public enum WritingDirection: Sendable, Hashable {
    case leftToRight, rightToLeft
}

public struct RGBAColor: Sendable, Hashable, Codable {
    public var red, green, blue, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public struct FieldStyle: Sendable, Hashable {
    public enum LineLayout: Sendable, Hashable {
        case centered
        case web
        case textKit(spacingBelow: Double)
    }

    public var fontName: String?
    public var fontSize: Double?
    public var textColor: RGBAColor?
    public var backgroundColor: RGBAColor?
    public var lineLayout: LineLayout = .centered
    /// Set when the app reports the weight or slant apart from the font name.
    public var isBold: Bool
    public var isItalic: Bool

    public init(
        fontName: String? = nil,
        fontSize: Double? = nil,
        textColor: RGBAColor? = nil,
        backgroundColor: RGBAColor? = nil,
        isBold: Bool = false,
        isItalic: Bool = false
    ) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        self.isBold = isBold
        self.isItalic = isItalic
    }
}

/// Geometry uses global screen coordinates with a top-left origin (the AX convention).
public struct FieldSnapshot: Sendable, Hashable {
    public var id: FieldID
    public var app: AppIdentity
    public var textBefore: String
    public var textAfter: String
    public var selectedText: String
    public var caretRect: CGRect
    /// The app reported no caret bounds: `caretRect` is a guess at the field's first line.
    public var caretIsEstimated: Bool
    public var fieldFrame: CGRect
    /// Where the text before the caret ends, when spaces sit between it and the caret on its line. At the end of a full
    /// line TextKit draws those spaces narrower than they are.
    public var visibleTextEnd: CGFloat?
    public var style: FieldStyle
    public var kind: FieldKind
    public var direction: WritingDirection
    public var label: String?
    public var windowTitle: String?
    public var url: URL?
    public var language: String?
    /// Text the app shows above the field, read along with it: a terminal coding agent's output above its input box.
    public var transcript: String?
    /// How much text, in UTF-16 units, an input method is still composing; nil when the app does not say.
    public var composingLength: Int?
    /// The width of one column of a terminal's character grid.
    public var cellWidth: CGFloat?
    /// A terminal reports its cursor apart from its text, so a read can show new text with the old caret.
    public var caretLagsText = false
    /// The field holds more text before or after what was read: the read text starts or ends inside a paragraph.
    public var textBeforeIsCut = false
    public var textAfterIsCut = false
    /// The selection is too long to read, and `selectedText` is empty.
    public var selectionIsOmitted = false
    /// The field breaks long lines onto the next one, as a text area does, rather than scrolling sideways. A growing
    /// composer can still be one line tall.
    public var wrapsLines = false

    public init(
        id: FieldID,
        app: AppIdentity,
        textBefore: String,
        textAfter: String,
        selectedText: String = "",
        caretRect: CGRect,
        fieldFrame: CGRect,
        style: FieldStyle = FieldStyle(),
        kind: FieldKind = .unknown,
        direction: WritingDirection = .leftToRight,
        label: String? = nil,
        windowTitle: String? = nil,
        url: URL? = nil,
        language: String? = nil,
        transcript: String? = nil,
        caretIsEstimated: Bool = false,
        visibleTextEnd: CGFloat? = nil,
        composingLength: Int? = nil,
        cellWidth: CGFloat? = nil
    ) {
        self.id = id
        self.app = app
        self.textBefore = textBefore
        self.textAfter = textAfter
        self.selectedText = selectedText
        self.caretRect = caretRect
        self.fieldFrame = fieldFrame
        self.style = style
        self.kind = kind
        self.direction = direction
        self.label = label
        self.windowTitle = windowTitle
        self.url = url
        self.language = language
        self.transcript = transcript
        self.caretIsEstimated = caretIsEstimated
        self.visibleTextEnd = visibleTextEnd
        self.composingLength = composingLength
        self.cellWidth = cellWidth
    }

    /// Whether an edit planned for `other` still fits: the same field with the same text, caret and selection.
    public func hasSameText(as other: FieldSnapshot) -> Bool {
        id == other.id && textBefore == other.textBefore && selectedText == other.selectedText && textAfter == other.textAfter
    }

    /// False when the field holds text that was not read, so an empty snapshot does not mean an empty field.
    public var showsWholeText: Bool { !textBeforeIsCut && !textAfterIsCut && !selectionIsOmitted }

    public var isMidLine: Bool {
        guard let next = textAfter.first else { return false }
        return !next.isNewline
    }

    public var isSingleWord: Bool {
        !textBefore.unicodeScalars.contains { $0.properties.isWhitespace || Self.isWrittenWithoutSpaces($0) }
    }

    private static func isWrittenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF, 0x20000...0x3134F: true
        default: false
        }
    }
}
