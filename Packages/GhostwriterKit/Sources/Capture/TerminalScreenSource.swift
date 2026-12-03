import ApplicationServices
import CoreGraphics
import Foundation
import GWCore

enum TerminalCapability: Equatable {
    /// Screen text and character bounds.
    case bounds
    /// Screen text, no bounds.
    case grid
    case none

    static func of(role: String, parameterizedAttributes: Set<String>) -> TerminalCapability {
        guard role == kAXTextAreaRole, parameterizedAttributes.contains(kAXStringForRangeParameterizedAttribute) else {
            return .none
        }
        return parameterizedAttributes.contains(kAXBoundsForRangeParameterizedAttribute) ? .bounds : .grid
    }
}

struct TerminalPrompt {
    var textBefore: String
    var textAfter: String
    var caret: CGRect
    var fieldFrame: CGRect
    var transcript: String?
    var cellWidth: CGFloat?
    var textPath: ReadDiagnostics.TextPath
    var caretSource: ReadDiagnostics.CaretSource
    /// Set when the text can lag behind the screen.
    var rereadAfter: Duration?
}

enum TerminalRead {
    case prompt(TerminalPrompt)
    case ineligible(IneligibleReason)
}

protocol TerminalScreenSource: Sendable {
    func read(_ element: AXElement, app: AppTarget) throws(AXFailure) -> TerminalRead
}

enum TerminalSourceChoice {
    case notTerminal
    case unsupported
    case source(any TerminalScreenSource)

    var isReadable: Bool? {
        switch self {
        case .notTerminal: nil
        case .unsupported: false
        case .source: true
        }
    }
}

enum TerminalScreenSources {
    private static let xtermInputClass = "xterm-helper-textarea"

    /// Whether a listed terminal showed a screen that can be read; nil for any other app. A focused element
    /// that is no text input counts as not readable.
    static func readability(_ choice: TerminalSourceChoice?, in app: AppTarget) -> Bool? {
        guard AppCatalog.terminals.contains(app.identity.bundleID) else { return nil }
        return choice?.isReadable ?? false
    }

    static func choose(
        app: AppTarget, element: AXElement, role: String, domClasses: [String]
    ) throws(AXFailure) -> TerminalSourceChoice {
        if domClasses.contains(xtermInputClass) {
            return OrcaTerminalSource.hosts(app) ? .source(OrcaTerminalSource()) : .unsupported
        }
        guard AppCatalog.terminals.contains(app.identity.bundleID) else { return .notTerminal }
        switch TerminalCapability.of(role: role, parameterizedAttributes: try element.parameterizedAttributeNames()) {
        case .bounds: return .source(AXBoundsTerminalSource())
        case .grid:
            let scrollBar = try GridTerminalSource.scrollBar(in: element.element(kAXParentAttribute))
            return scrollBar == nil ? .unsupported : .source(GridTerminalSource())
        case .none: return .unsupported
        }
    }
}

/// Reads the end of the terminal's text, where an agent draws its input box. The caret rect comes from the
/// character the caret follows: a collapsed range has no bounds in a terminal.
struct AXBoundsTerminalSource: TerminalScreenSource {
    static let tail = 12_000

    func read(_ element: AXElement, app: AppTarget) throws(AXFailure) -> TerminalRead {
        let attributes = try element.values([
            kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute, kAXPositionAttribute, kAXSizeAttribute,
        ])
        guard let count = AXDecode.int(attributes[kAXNumberOfCharactersAttribute]), count > 0 else {
            return .ineligible(.terminalShell)
        }
        var start = max(0, count - Self.tail)
        guard var screen = try TextExtractor.string(element, CFRange(location: start, length: count - start)) else {
            return .ineligible(.unreadable)
        }
        if start > 0 {
            let newline = screen.range(of: "\n")
            guard newline.location != NSNotFound else { return .ineligible(.terminalShell) }
            screen = screen.substring(from: newline.location + 1) as NSString
            start += newline.location + 1
        }
        let cursor = AXDecode.range(attributes[kAXSelectedTextRangeAttribute]).map { $0.location - start }
        guard let prompt = TerminalAgentPrompt.find(in: screen as String, cursor: cursor) else {
            return .ineligible(.terminalShell)
        }
        let anchorRange = NSRange(location: start + prompt.anchor.location, length: prompt.anchor.length)
        guard let anchor = try cellBounds(element, anchorRange) else { return .ineligible(.unreadable) }
        let caret = CGRect(x: anchor.maxX, y: anchor.minY, width: 1, height: anchor.height)
        let draftStart = try prompt.draftStart.flatMap { offset throws(AXFailure) in
            let cell = screen.rangeOfComposedCharacterSequence(at: offset)
            return try cellBounds(element, NSRange(location: start + cell.location, length: cell.length))
        } ?? caret
        let right = max(FieldReader.frame(attributes)?.maxX ?? caret.maxX, caret.maxX)
        let fieldFrame = CGRect(
            x: draftStart.minX, y: draftStart.minY, width: right - draftStart.minX, height: caret.maxY - draftStart.minY
        )
        let cellWidth = try cellBounds(element, NSRange(location: start + prompt.leadCell, length: 1))?.width

        return .prompt(TerminalPrompt(
            textBefore: prompt.textBefore,
            textAfter: prompt.textAfter,
            caret: caret,
            fieldFrame: fieldFrame,
            transcript: prompt.transcript,
            cellWidth: cellWidth,
            textPath: .stringForRange,
            caretSource: .previousCharacter
        ))
    }

    private func cellBounds(_ element: AXElement, _ range: NSRange) throws(AXFailure) -> CGRect? {
        guard let parameter = AXDecode.rangeValue(CFRange(location: range.location, length: range.length)),
              let rect = AXDecode.rect(try element.parameterized(kAXBoundsForRangeParameterizedAttribute, parameter)),
              rect.minX.isFinite, rect.minY.isFinite, rect.height > 0, rect.width > 0, rect.origin != .zero
        else { return nil }
        return rect
    }
}

/// Orca draws its terminal on a canvas, so the text comes from Orca itself. xterm.js keeps its hidden input at the
/// terminal cursor, one cell in size, which gives the caret and the cell size.
struct OrcaTerminalSource: TerminalScreenSource {
    static func hosts(_ app: AppTarget) -> Bool {
        app.identity.bundleID == AppCatalog.orca
    }

    func read(_ element: AXElement, app: AppTarget) throws(AXFailure) -> TerminalRead {
        guard let cell = FieldReader.frame(try element.values([kAXPositionAttribute, kAXSizeAttribute])) else {
            return .ineligible(.unreadable)
        }
        guard let terminal = OrcaRuntime.activeTerminal(pid: app.identity.pid, field: element.cfHash) else {
            return .ineligible(.terminalShell)
        }
        let screenFrame = try element.element(kAXParentAttribute)?.element(kAXParentAttribute)
            .flatMap { screen throws(AXFailure) in FieldReader.frame(try screen.values([kAXPositionAttribute, kAXSizeAttribute])) }
        let caret = CGRect(x: cell.minX, y: cell.minY, width: 1, height: cell.height)
        let left = (screenFrame?.minX).map { $0 + 2 * cell.width } ?? caret.minX
        let right = max(screenFrame?.maxX ?? caret.maxX, caret.maxX)
        let screen = terminal.screen.joined(separator: "\n")
        let prompt = TerminalAgentPrompt.find(in: screen, cursor: nil)
        guard terminal.draft != nil || prompt != nil else { return .ineligible(.terminalShell) }
        let draft = terminal.draft ?? ""

        return .prompt(TerminalPrompt(
            textBefore: draft,
            textAfter: "",
            caret: caret,
            fieldFrame: CGRect(x: min(left, caret.minX), y: caret.minY, width: right - min(left, caret.minX), height: caret.height),
            transcript: prompt?.transcript ?? screen,
            textPath: .none,
            caretSource: .none
        ))
    }
}

/// For terminals that give their screen text but no character bounds. The caret cell comes from the pty's window
/// size laid over the pane's frame, which holds only when the text is exactly the visible screen: a screen with
/// scrollback is refused, since its text does not tell how far it is scrolled. Only a pane in a scroll area with a
/// vertical scroll bar can show that it has none.
struct GridTerminalSource: TerminalScreenSource {
    static let maxScreenLength = 100_000
    /// The text comes from a cache the terminal refreshes every 500 ms.
    static let textLag: Duration = .milliseconds(550)

    func read(_ element: AXElement, app: AppTarget) throws(AXFailure) -> TerminalRead {
        let attributes = try element.values([kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute])
        guard let frame = FieldReader.frame(attributes) else { return .ineligible(.unreadable) }
        guard try !mayHaveScrollback(AXDecode.element(attributes[kAXParentAttribute])) else {
            return .ineligible(.terminalShell)
        }
        // The whole value, not a range: the character count is in graphemes while ranges are UTF-16.
        guard let screen = try element.string(kAXValueAttribute), !screen.isEmpty,
              (screen as NSString).length <= Self.maxScreenLength,
              let prompt = TerminalAgentPrompt.find(in: screen, cursor: nil)
        else { return .ineligible(.terminalShell) }
        guard let scale = TerminalGrid.displayScale(containing: frame),
              let grid = TerminalGrid.fit(frame: frame, sizes: PtyWindowSizes.of(pid: app.identity.pid), displayScale: scale)
        else { return .ineligible(.unreadable) }
        guard Self.screenFits(screen, rows: grid.rows, columns: grid.columns) else { return .ineligible(.terminalShell) }

        let text = screen as NSString
        let ends = [prompt.anchor.upperBound] + (prompt.draftStart.map { [$0] } ?? [])
        guard !ends.contains(where: { TerminalGrid.hasUncertainWidth(TerminalGrid.rowText(through: $0, in: text)) }) else {
            return .ineligible(.unreadable)
        }
        let position = TerminalGrid.position(after: prompt.anchor, in: text)
        guard let caret = grid.caretRect(row: position.row, column: position.column) else {
            return .ineligible(.unreadable)
        }
        let draftStart = prompt.draftStart.flatMap { offset in
            let start = TerminalGrid.position(after: NSRange(location: offset, length: 0), in: text)
            return grid.cellRect(row: start.row, column: start.column)
        } ?? caret
        let right = max(frame.maxX, caret.maxX)

        return .prompt(TerminalPrompt(
            textBefore: prompt.textBefore,
            textAfter: prompt.textAfter,
            caret: caret,
            fieldFrame: CGRect(
                x: draftStart.minX, y: draftStart.minY, width: right - draftStart.minX, height: caret.maxY - draftStart.minY
            ),
            transcript: prompt.transcript,
            cellWidth: grid.cell.width,
            textPath: .value,
            caretSource: .grid,
            rereadAfter: Self.textLag
        ))
    }

    static func scrollBar(in parent: AXElement?) throws(AXFailure) -> AXElement? {
        guard let parent else { return nil }
        let attributes = try parent.values([kAXRoleAttribute, kAXVerticalScrollBarAttribute])
        guard AXDecode.string(attributes[kAXRoleAttribute]) == kAXScrollAreaRole else { return nil }
        return AXDecode.element(attributes[kAXVerticalScrollBarAttribute])
    }

    /// The scroll bar shows a value indicator exactly when there is scrollback.
    private func mayHaveScrollback(_ parent: AXElement?) throws(AXFailure) -> Bool {
        guard let scrollBar = try Self.scrollBar(in: parent) else { return true }
        guard let children = try scrollBar.value(kAXChildrenAttribute) as? [AnyObject] else { return true }
        for child in children {
            guard let role = try AXDecode.element(child)?.string(kAXRoleAttribute), role != kAXValueIndicatorRole else {
                return true
            }
        }
        return false
    }

    /// Whether each line of the text is one screen row: no more lines than rows, none wrapped past the last column.
    /// A trailing newline ends the last line rather than starting another.
    static func screenFits(_ screen: String, rows: Int, columns: Int) -> Bool {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        if screen.hasSuffix("\n") { lines.removeLast() }
        return lines.count <= rows && lines.allSatisfy { TerminalAgentPrompt.columns(String($0)) <= columns }
    }
}
