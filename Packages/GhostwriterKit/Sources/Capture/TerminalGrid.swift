import CoreGraphics
import Foundation

struct PtyWindowSize: Equatable, Sendable {
    var rows: Int
    var columns: Int
    var pixelWidth: Int
    var pixelHeight: Int
}

/// The character cells of a terminal pane on screen, from the pane's frame and its pty window size.
struct TerminalGrid: Equatable {
    /// Top-left of cell (0, 0) in screen points.
    var origin: CGPoint
    var cell: CGSize
    var rows: Int
    var columns: Int

    private static let frameTolerance: CGFloat = 0.5
    private static let paddingAllowance: CGFloat = 48

    /// A pty reports its pixel size without the pane's padding, so the cells sit centred in the frame. Sizes of other
    /// panes of the same app are told apart by how well they fit the frame. A terminal reports either points or
    /// pixels, so a size is tried at those two scales only.
    static func fit(frame: CGRect, sizes: [PtyWindowSize], displayScale: CGFloat) -> TerminalGrid? {
        let scales = displayScale == 1 ? [1] : [1, displayScale]
        return sizes.compactMap { fit(frame: frame, size: $0, scales: scales) }.min { $0.slack < $1.slack }?.grid
    }

    /// The backing scale of the display holding the frame's centre. AX frames and display bounds share the top-left
    /// origin.
    static func displayScale(containing frame: CGRect) -> CGFloat? {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: frame.midX, y: frame.midY), 1, &display, &count) == .success,
              count > 0, let mode = CGDisplayCopyDisplayMode(display), mode.width > 0, mode.pixelWidth > 0
        else { return nil }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    func cellRect(row: Int, column: Int) -> CGRect? {
        guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
        return CGRect(
            x: origin.x + CGFloat(column) * cell.width, y: origin.y + CGFloat(row) * cell.height,
            width: cell.width, height: cell.height
        )
    }

    /// A 1-point caret at the left edge of the cell; `column` may be `columns`, after the last cell.
    func caretRect(row: Int, column: Int) -> CGRect? {
        guard (0..<rows).contains(row), (0...columns).contains(column) else { return nil }
        return CGRect(
            x: origin.x + CGFloat(column) * cell.width, y: origin.y + CGFloat(row) * cell.height,
            width: 1, height: cell.height
        )
    }

    /// The cell just after `anchor`, a UTF-16 range of the screen text.
    static func position(after anchor: NSRange, in screen: NSString) -> (row: Int, column: Int) {
        let row = screen.substring(to: anchor.location).utf16.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return (row, TerminalAgentPrompt.columns(rowText(through: anchor.upperBound, in: screen)))
    }

    /// The text of the row holding `end`, from the row's start up to `end`.
    static func rowText(through end: Int, in screen: NSString) -> String {
        let lastNewline = screen.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: end))
        let start = lastNewline.location == NSNotFound ? 0 : lastNewline.location + 1
        return screen.substring(with: NSRange(location: start, length: end - start))
    }

    /// Characters whose cell width terminals do not agree on, so a column counted across them may be off.
    static func hasUncertainWidth(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let properties = scalar.properties
            switch properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .format: return true
            default: break
            }
            return properties.isEmojiPresentation || (properties.isEmoji && scalar.value >= 0x1F000)
                || properties.isVariationSelector || scalar.value == 0x200D
        }
    }

    private static func fit(
        frame: CGRect, size: PtyWindowSize, scales: [CGFloat]
    ) -> (grid: TerminalGrid, slack: CGFloat)? {
        guard size.rows > 0, size.columns > 0, size.pixelWidth > 0, size.pixelHeight > 0,
              let scale = scales.first(where: { scale in
                  CGFloat(size.pixelWidth) / scale <= frame.width + frameTolerance
                      && CGFloat(size.pixelHeight) / scale <= frame.height + frameTolerance
              }),
              let cellWidth = cellLength(pixels: size.pixelWidth, count: size.columns),
              let cellHeight = cellLength(pixels: size.pixelHeight, count: size.rows)
        else { return nil }
        let cell = CGSize(width: CGFloat(cellWidth) / scale, height: CGFloat(cellHeight) / scale)
        let slack = CGSize(
            width: frame.width - CGFloat(size.pixelWidth) / scale, height: frame.height - CGFloat(size.pixelHeight) / scale
        )
        guard slack.width < cell.width + paddingAllowance, slack.height < cell.height + paddingAllowance else { return nil }
        let origin = CGPoint(x: frame.minX + slack.width / 2, y: frame.minY + slack.height / 2)
        return (TerminalGrid(origin: origin, cell: cell, rows: size.rows, columns: size.columns), slack.width + slack.height)
    }

    /// The one cell length c with count × c <= pixels < (count + 1) × c; nil when none or several fit.
    private static func cellLength(pixels: Int, count: Int) -> Int? {
        let longest = pixels / count
        return longest - pixels / (count + 1) == 1 ? longest : nil
    }
}
