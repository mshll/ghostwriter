import ApplicationServices
import CoreGraphics
import Foundation
import GWCore

struct AppTarget: Sendable, Equatable {
    var identity: AppIdentity
    var bundleURL: URL?
}

enum ReadResult: Sendable {
    case field(FieldSnapshot)
    case ineligible(IneligibleReason)
    case timedOut

    var reason: IneligibleReason? {
        switch self {
        case .field: nil
        case .ineligible(let reason): reason
        case .timedOut: .unreadable
        }
    }
}

final class FieldContext {
    let element: AXElement
    let rule: AppRule
    let role: String
    let verdict: IneligibleReason?
    var label: String?
    var windowTitle: String?
    var url: URL?
    var language: String?
    var kind: FieldKind = .unknown
    var terminalSource: (any TerminalScreenSource)?
    var terminalReadable: Bool?
    var canvas: CanvasDocument?
    var isWeb = false
    var lineLayout: (height: CGFloat, style: FieldStyle, layout: FieldStyle.LineLayout)?
    var style: (caret: Int, value: FieldStyle)?
    var zoom: (height: CGFloat, style: FieldStyle, scale: Double)?
    var matchedFont: (size: Double, family: String?)?
    let calibration = CaretCalibration()

    init(element: AXElement, rule: AppRule, role: String, verdict: IneligibleReason?) {
        self.element = element
        self.rule = rule
        self.role = role
        self.verdict = verdict
    }
}

struct FieldReader {
    static let beforeWindow = 3_300
    static let afterWindow = 1_000
    static let wholeValueLimit = 8_000
    static let selectionLimit = 20_000
    static let maxLength = 999_999
    static let maxCaretWidth: CGFloat = 100
    static let terminalFont = ".AppleSystemUIFontMonospaced-Regular"

    let app: AppTarget
    let rule: AppRule
    let readsTerminalAgentPrompts: Bool

    private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    private static let mailAddressFields: Set<String> = [
        "Mail.toField", "Mail.ccField", "Mail.bccField", "Mail.replyToField",
    ]
    private static let agentComposerClasses: Set<String> = [
        "aislash-editor-input", "ui-prompt-input-editor__input", "composer-editor",
    ]
    private static let agentPanelTokens = ["workbench.panel.chat", "windsurf.cascadePanel", "interactive-session"]
    private static let agentPanelDescriptions: Set<String> = ["Codex", "Claude Code"]
    private static let sourceControlToken = "workbench.view.scm"

    // MARK: Context

    func context(for element: AXElement) throws(AXFailure) -> FieldContext {
        let attributes = try element.values([
            kAXRoleAttribute, kAXSubroleAttribute, kAXPlaceholderValueAttribute, kAXTitleAttribute,
            kAXDescriptionAttribute, AXName.userInputLabels, kAXTitleUIElementAttribute, AXName.domIdentifier,
            AXName.domClassList, kAXIdentifierAttribute, kAXWindowAttribute, AXName.language,
            kAXEditableAncestorAttribute, kAXParentAttribute, AXName.valueAutofillType,
        ])
        let role = AXDecode.string(attributes[kAXRoleAttribute]) ?? ""
        let subrole = AXDecode.string(attributes[kAXSubroleAttribute])
        let domIdentifier = AXDecode.string(attributes[AXName.domIdentifier])
        let domClasses = AXDecode.strings(attributes[AXName.domClassList])
        var terminalReadable: Bool?
        func rejected(_ reason: IneligibleReason) -> FieldContext {
            let context = FieldContext(element: element, rule: rule, role: role, verdict: reason)
            context.terminalReadable = terminalReadable
            return context
        }

        if role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole { return rejected(.secureField) }
        if ([domIdentifier].compactMap { $0 } + domClasses).contains(where: { $0.lowercased().contains("pass") }) {
            return rejected(.secureField)
        }
        let autofillType = AXDecode.string(attributes[AXName.valueAutofillType])
        if SecretFieldHints.isCredentialAutofill(autofillType) || SecretFieldHints.isPaymentAutofill(autofillType) {
            return rejected(.secureField)
        }
        let identifiers = [domIdentifier, AXDecode.string(attributes[kAXIdentifierAttribute])].compactMap { $0 } + domClasses
        if identifiers.contains(where: SecretFieldHints.namesPaymentOrOneTimeCode) { return rejected(.secureField) }
        let editsWholeDocument = try isEditableDocument(element, role: role)
        let isEditableWeb = attributes[kAXEditableAncestorAttribute] != nil || editsWholeDocument
        guard Self.textRoles.contains(role) || isEditableWeb else {
            terminalReadable = TerminalScreenSources.readability(nil, in: app)
            return rejected(.notTextInput)
        }
        let label = try label(attributes)
        let labels = [kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            .compactMap { AXDecode.string(attributes[$0]) }
            + AXDecode.strings(attributes[AXName.userInputLabels]) + [label].compactMap { $0 }
        if labels.contains(where: { SecretFieldHints.mentionsPassword($0) || SecretFieldHints.namesPaymentOrOneTimeCode($0) }) {
            return rejected(.secureField)
        }
        if subrole == kAXSearchFieldSubrole { return rejected(.searchField) }

        let ancestry = try Ancestry(walkingUpFrom: AXDecode.element(attributes[kAXParentAttribute]))
        let webArea = role == AXName.webAreaRole ? element : ancestry.outermostWebArea
        let bundleID = app.identity.bundleID

        if AppCatalog.browsers.contains(bundleID), webArea == nil { return rejected(.addressBar) }
        var canvas: CanvasDocument?
        if CanvasDocument.isMirror(frameURLs: ancestry.webAreaURLs) {
            guard role == kAXTextAreaRole, let webArea else { return rejected(.notTextInput) }
            canvas = CanvasDocument(in: webArea)
        }
        let identifier = AXDecode.string(attributes[kAXIdentifierAttribute]) ?? ""
        if Self.mailAddressFields.contains(identifier) || ancestry.inSaveOrOpenPanel { return rejected(.excludedField) }

        var terminalSource: (any TerminalScreenSource)?
        let terminalChoice = try TerminalScreenSources.choose(app: app, element: element, role: role, domClasses: domClasses)
        terminalReadable = TerminalScreenSources.readability(terminalChoice, in: app)
        switch terminalChoice {
        case .notTerminal: break
        case .unsupported: return rejected(.terminalShell)
        case .source(let source):
            guard readsTerminalAgentPrompts else { return rejected(.terminalShell) }
            terminalSource = source
        }

        var isAgentComposer = false
        var isCommitMessage = false
        var isCodeEditor = AppCatalog.isCodeEditor(bundleID)
        if terminalSource != nil {
            isCodeEditor = false
        } else if AppCatalog.vsCodeForks.contains(bundleID) {
            isAgentComposer = !Self.agentComposerClasses.isDisjoint(with: domClasses)
                || ancestry.domTokens.contains { token in Self.agentPanelTokens.contains { token.contains($0) } }
                || !Self.agentPanelDescriptions.isDisjoint(with: ancestry.descriptions)
            isCommitMessage = ancestry.domTokens.contains { $0.contains(Self.sourceControlToken) }
            isCodeEditor = !isAgentComposer && !isCommitMessage
        }
        if isCodeEditor, rule.codeEditorCompletions != true { return rejected(.codeEditor) }

        let context = FieldContext(element: element, rule: rule, role: role, verdict: nil)
        context.terminalSource = terminalSource
        context.canvas = canvas
        context.terminalReadable = terminalReadable
        context.label = label
        context.language = AXDecode.nonEmptyString(attributes[AXName.language])
        let window = AXDecode.element(attributes[kAXWindowAttribute]) ?? ancestry.window
        if let window {
            let windowAttributes = try window.values([kAXTitleAttribute, kAXDocumentAttribute])
            context.windowTitle = AXDecode.nonEmptyString(windowAttributes[kAXTitleAttribute])
            context.url = AXDecode.url(windowAttributes[kAXDocumentAttribute])
        }
        if let webArea {
            context.isWeb = true
            let webAttributes = try webArea.values([kAXURLAttribute, AXName.language])
            context.url = AXDecode.url(webAttributes[kAXURLAttribute]) ?? context.url
            context.language = context.language ?? AXDecode.nonEmptyString(webAttributes[AXName.language])
        }
        let isBrowser = AppCatalog.browsers.contains(bundleID)
        let pageURLs = [context.url].compactMap { $0 } + ancestry.webAreaURLs
        if pageURLs.contains(where: { !PageScheme.isReadable($0, inBrowser: isBrowser) }) { return rejected(.excludedSite) }
        context.kind = FieldClassifier.kind(.init(
            bundleID: bundleID,
            role: role,
            label: context.label,
            domIdentifier: domIdentifier,
            url: webArea == nil ? nil : context.url,
            isWeb: webArea != nil,
            isTerminal: terminalSource != nil,
            isCodeEditor: isCodeEditor,
            isAgentComposer: isAgentComposer,
            isCommitMessage: isCommitMessage
        ))
        return context
    }

    /// A focused web area is the field when the whole document is editable, as in a Mail compose body. WebKit leaves
    /// `AXEditableAncestor` off the web area itself and marks it editable by making its value settable.
    private func isEditableDocument(_ element: AXElement, role: String) throws(AXFailure) -> Bool {
        role == AXName.webAreaRole ? try element.isSettable(kAXValueAttribute) : false
    }

    private func label(_ attributes: [String: CFTypeRef]) throws(AXFailure) -> String? {
        let direct = [kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
            .lazy.compactMap { AXDecode.nonEmptyString(attributes[$0]) }.first
        if let direct { return direct }
        if let inputLabel = AXDecode.strings(attributes[AXName.userInputLabels]).first(where: { !$0.isEmpty }) {
            return inputLabel
        }
        guard let titleElement = AXDecode.element(attributes[kAXTitleUIElementAttribute]) else { return nil }
        let titleAttributes = try titleElement.values([kAXValueAttribute, kAXTitleAttribute])
        return AXDecode.nonEmptyString(titleAttributes[kAXValueAttribute])
            ?? AXDecode.nonEmptyString(titleAttributes[kAXTitleAttribute])
    }

    // MARK: Read

    func read(_ context: FieldContext, diagnostics: inout ReadDiagnostics) throws(AXFailure) -> ReadResult {
        if let source = context.terminalSource {
            return try readTerminal(context, source: source, diagnostics: &diagnostics)
        }
        let element = context.element
        let attributes = try element.values([
            kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute, kAXPositionAttribute, kAXSizeAttribute,
            AXName.markedRange,
        ])
        var frame = Self.frame(attributes)
        let count = AXDecode.int(attributes[kAXNumberOfCharactersAttribute])

        var text: ExtractedText?
        if let selection = AXDecode.range(attributes[kAXSelectedTextRangeAttribute]) {
            text = try TextExtractor.range(
                element, selection: selection, count: count, indexedByMarkers: context.canvas != nil
            )
        }
        if text == nil {
            text = try TextExtractor.markers(element)
        }
        guard let text else { return .ineligible(.unreadable) }
        if context.canvas != nil, CanvasDocument.isPlaceholder(text.before + text.after) {
            return .ineligible(.notTextInput)
        }
        var drawnCaret: CGRect?
        if let canvas = context.canvas {
            guard let located = try canvas.locate() else { return .ineligible(.unreadable) }
            drawnCaret = located.caret
            frame = located.page
        }
        diagnostics.textPath = text.path

        if let frame, Self.isTooSmall(frame, length: text.totalLength, kind: context.kind, bundleID: app.identity.bundleID) {
            return .ineligible(.tooSmall)
        }

        let direction = FieldClassifier.direction(before: text.before, after: text.after)
        var style = try style(context, text: text)
        let caret: CaretLocator.Caret
        let visibleTextEnd: CGFloat?
        if let drawnCaret {
            caret = CaretLocator.Caret(rect: drawnCaret, source: .drawnCaret)
            visibleTextEnd = nil
        } else {
            caret = try CaretLocator.caret(
                element, text: text, frame: frame, style: style, direction: direction, calibration: context.calibration
            )
            visibleTextEnd = try CaretLocator.visibleTextEnd(
                element, text: text, caret: caret.rect, frame: frame, direction: direction
            )
        }
        diagnostics.caretSource = caret.source
        if style.fontName == nil, context.canvas == nil, let size = style.fontSize {
            style.fontName = try matchedFont(context, text: text, size: size, style: style)
        }
        if context.canvas == nil, caret.source != .estimate {
            let height = caret.rect.height
            let scale = zoom(context, text: text, caret: caret.rect, style: style)
            if let size = style.fontSize { style.fontSize = size * scale }
            style.lineLayout = lineLayout(context, text: text, style: style, height: height)
            if case .textKit(let spacing) = style.lineLayout {
                style.lineLayout = .textKit(spacingBelow: spacing * scale)
            }
        }

        var snapshot = FieldSnapshot(
            id: FieldID(pid: app.identity.pid, elementHash: element.cfHash),
            app: app.identity,
            textBefore: text.before,
            textAfter: text.after,
            selectedText: text.selected,
            caretRect: caret.rect,
            fieldFrame: frame ?? .zero,
            style: style,
            kind: context.kind,
            direction: direction,
            label: context.label,
            windowTitle: context.windowTitle,
            url: context.url,
            language: context.language,
            caretIsEstimated: caret.source == .estimate,
            visibleTextEnd: visibleTextEnd,
            composingLength: AXDecode.range(attributes[AXName.markedRange]).map(\.length)
        )
        snapshot.textBeforeIsCut = text.beforeIsCut
        snapshot.textAfterIsCut = text.afterIsCut
        snapshot.selectionIsOmitted = text.selectionIsOmitted
        snapshot.wrapsLines = context.role != kAXTextFieldRole && context.role != kAXComboBoxRole
        return .field(snapshot)
    }

    private func readTerminal(
        _ context: FieldContext, source: any TerminalScreenSource, diagnostics: inout ReadDiagnostics
    ) throws(AXFailure) -> ReadResult {
        let element = context.element
        let prompt: TerminalPrompt
        switch try source.read(element, app: app) {
        case .ineligible(let reason): return .ineligible(reason)
        case .prompt(let found): prompt = found
        }
        diagnostics.textPath = prompt.textPath
        diagnostics.caretSource = prompt.caretSource
        var snapshot = FieldSnapshot(
            id: FieldID(pid: app.identity.pid, elementHash: element.cfHash),
            app: app.identity,
            textBefore: prompt.textBefore,
            textAfter: prompt.textAfter,
            caretRect: prompt.caret,
            fieldFrame: prompt.fieldFrame,
            style: FieldStyle(fontName: Self.terminalFont),
            kind: .terminal,
            direction: FieldClassifier.direction(before: prompt.textBefore, after: prompt.textAfter),
            windowTitle: context.windowTitle,
            transcript: prompt.transcript,
            cellWidth: prompt.cellWidth
        )
        snapshot.caretLagsText = prompt.caretLagsText
        return .field(snapshot)
    }

    private func style(_ context: FieldContext, text: ExtractedText) throws(AXFailure) -> FieldStyle {
        guard case .range(let selection) = text.location else { return try CaretLocator.style(context.element, text: text) }
        let caret = selection.location + selection.length
        if let cached = Self.reusableStyle(context.style, at: caret) { return cached }
        let style = try CaretLocator.style(context.element, text: text)
        context.style = (caret, style)
        return style
    }

    /// A style read up to 3 characters before the caret still holds; further on it is read again, so a font change
    /// at the caret shows within a few typed characters. An empty style (read in an empty field, with no character
    /// before the caret) is read again as soon as the caret moves, or it would stick for the whole session.
    static func reusableStyle(_ cached: (caret: Int, value: FieldStyle)?, at caret: Int) -> FieldStyle? {
        guard let cached, (0...3).contains(caret - cached.caret), cached.value.fontName != nil || caret == cached.caret
        else { return nil }
        return cached.value
    }

    private func zoom(_ context: FieldContext, text: ExtractedText, caret: CGRect, style: FieldStyle) -> Double {
        guard !context.isWeb, let name = style.fontName, !name.hasPrefix("."), let size = style.fontSize, size > 0
        else { return 1 }
        if let cached = context.zoom, cached.height == caret.height, cached.style == style { return cached.scale }
        guard let scale = try? CaretLocator.zoom(context.element, text: text, caret: caret, name: name, size: size)
        else { return 1 }
        context.zoom = (caret.height, style, scale)
        return scale
    }

    /// Only ask for rich text again when the field's font or line height changes.
    private func lineLayout(
        _ context: FieldContext, text: ExtractedText, style: FieldStyle, height: CGFloat
    ) -> FieldStyle.LineLayout {
        guard let size = style.fontSize else { return .centered }
        if context.isWeb { return .web }
        guard height > size, style.fontName != nil else { return .centered }
        if let cached = context.lineLayout, cached.height == height, cached.style == style { return cached.layout }
        let layout = (try? CaretLocator.lineLayout(context.element, text: text)) ?? .centered
        context.lineLayout = (height, style, layout)
        return layout
    }

    /// Chromium reports the font size but not the font. Measured once per focus, and again when the size changes;
    /// a caret line too short to measure is tried again on a later read.
    private func matchedFont(
        _ context: FieldContext, text: ExtractedText, size: Double, style: FieldStyle
    ) throws(AXFailure) -> String? {
        if let matched = context.matchedFont, matched.size == size { return matched.family }
        guard case .range(let selection) = text.location,
              let layout = try characterPositions(context.element, endingAt: selection.location, before: text.before)
        else { return nil }
        let family = FontMatcher.family(
            sample: layout.sample, positions: layout.positions, size: size, bold: style.isBold, italic: style.isItalic
        )
        context.matchedFont = (size, family)
        return family
    }

    private func characterPositions(
        _ element: AXElement, endingAt end: Int, before text: String
    ) throws(AXFailure) -> (sample: String, positions: [CGFloat])? {
        let line = text.lastIndex(where: \.isNewline).map { text[text.index(after: $0)...] } ?? text[...]
        let tail = line.suffix(32)
        guard tail.count >= FontMatcher.minSample,
              !tail.contains(where: { FieldClassifier.direction(of: $0) == .rightToLeft }) else { return nil }
        var rects: [CGRect] = []
        var location = end
        for character in tail.reversed() {
            location -= character.utf16.count
            guard location >= 0,
                  let parameter = AXDecode.rangeValue(CFRange(location: location, length: character.utf16.count)),
                  let rect = AXDecode.rect(try element.parameterized(kAXBoundsForRangeParameterizedAttribute, parameter))
            else { return nil }
            if let caretLine = rects.last, abs(rect.midY - caretLine.midY) > caretLine.height / 2 { break }
            rects.insert(rect, at: 0)
        }
        guard rects.count >= FontMatcher.minSample, let first = rects.first, let last = rects.last else { return nil }
        return (String(tail.suffix(rects.count)), rects.map { $0.minX - first.minX } + [last.maxX - first.minX])
    }

    /// Prompt and commit message inputs in a code editor start one line tall and grow as the user writes.
    static func isTooSmall(_ frame: CGRect, length: Int, kind: FieldKind, bundleID: String) -> Bool {
        guard length < 30, ![.aiPrompt, .commitMessage].contains(kind), !AppCatalog.ignoresSizeThresholds.contains(bundleID) else { return false }
        return (frame.height < 32 && frame.width < 300) || frame.width * frame.height < 6_400
    }

    static func frame(_ attributes: [String: CFTypeRef]) -> CGRect? {
        guard let origin = AXDecode.point(attributes[kAXPositionAttribute]),
              let size = AXDecode.size(attributes[kAXSizeAttribute]),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

private struct Ancestry {
    private static let maxDepth = 40

    var outermostWebArea: AXElement?
    /// Frames included, so an extension frame inside a web page is seen.
    var webAreaURLs: [URL] = []
    var window: AXElement?
    var inSaveOrOpenPanel = false
    var domTokens: [String] = []
    var descriptions: Set<String> = []

    init(walkingUpFrom start: AXElement?) throws(AXFailure) {
        var current = start
        var depth = 0
        while let element = current, depth < Self.maxDepth {
            depth += 1
            let attributes = try element.values([
                kAXRoleAttribute, kAXParentAttribute, kAXIdentifierAttribute, AXName.domIdentifier,
                AXName.domClassList, kAXDescriptionAttribute, kAXURLAttribute,
            ])
            let role = AXDecode.string(attributes[kAXRoleAttribute])
            if role == AXName.webAreaRole {
                outermostWebArea = element
                if let url = AXDecode.url(attributes[kAXURLAttribute]) { webAreaURLs.append(url) }
            }
            let identifier = AXDecode.string(attributes[kAXIdentifierAttribute])
            if identifier == "save-panel" || identifier == "open-panel" { inSaveOrOpenPanel = true }
            if let domIdentifier = AXDecode.string(attributes[AXName.domIdentifier]) { domTokens.append(domIdentifier) }
            domTokens += AXDecode.strings(attributes[AXName.domClassList])
            if let description = AXDecode.nonEmptyString(attributes[kAXDescriptionAttribute]) {
                descriptions.insert(description)
            }
            if role == kAXWindowRole {
                window = element
                return
            }
            if role == kAXApplicationRole { return }
            current = AXDecode.element(attributes[kAXParentAttribute])
        }
    }
}
