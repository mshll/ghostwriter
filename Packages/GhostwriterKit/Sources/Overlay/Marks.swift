import AppKit
import GWCore

enum MarkLayout {
    /// Where to underline `target`: the field's bounds when they look like the word, else a place measured back from
    /// the caret when the word ends on the caret's line. Nil when neither holds.
    static func rect(
        for target: MarkTarget, caret: CGRect, field: CGRect, direction: WritingDirection, font: NSFont
    ) -> CGRect? {
        let width = GhostLayout.textWidth(target.word, font: font)
        if let rect = target.rect, isPlausible(rect, wordWidth: width, caret: caret, field: field) { return rect }
        guard let untilCaret = target.untilCaret, !untilCaret.contains(where: \.isNewline) else { return nil }
        let toCaret = GhostLayout.textWidth(untilCaret, font: font)
        let rect = switch direction {
        case .leftToRight: CGRect(x: caret.minX - toCaret, y: caret.minY, width: width, height: caret.height)
        case .rightToLeft: CGRect(x: caret.minX + toCaret - width, y: caret.minY, width: width, height: caret.height)
        }
        return rect.minX >= field.minX - 2 && rect.maxX <= field.maxX + 2 ? rect : nil
    }

    /// Some fields answer with an empty rect, the whole line, or a rect from another coordinate space.
    static func isPlausible(_ rect: CGRect, wordWidth: CGFloat, caret: CGRect, field: CGRect) -> Bool {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width > 0, rect.height > 0, rect.origin != .zero else { return false }
        let lineHeight = max(caret.height, 1)
        return rect.height <= lineHeight * 2.5
            && rect.width <= wordWidth * 1.6 + 8
            && rect.width >= wordWidth * 0.4
            && field.insetBy(dx: -lineHeight, dy: -lineHeight).contains(rect)
    }

    static let margin: CGFloat = 4

    /// The panel spans every mark with room for the lines below the words.
    static func frame(for rects: [CGRect]) -> CGRect? {
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -margin, dy: -margin)
    }
}

final class MarksView: ChromeView {
    private var marks: [(rect: CGRect, style: MarkStyle)] = []
    private static let wavePeriod: CGFloat = 6
    private static let waveAmplitude: CGFloat = 1.2

    func update(_ marks: [(rect: CGRect, style: MarkStyle)]) {
        self.marks = marks
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for (rect, style) in marks {
            let baseline = rect.maxY - 1.5
            switch style {
            case .offered:
                let path = NSBezierPath()
                path.lineWidth = 1.2
                var x = rect.minX
                path.move(to: CGPoint(x: x, y: baseline))
                var up = true
                while x < rect.maxX {
                    let next = min(x + Self.wavePeriod / 2, rect.maxX)
                    let control = CGPoint(x: (x + next) / 2, y: baseline + (up ? -Self.waveAmplitude : Self.waveAmplitude) * 2)
                    path.curve(to: CGPoint(x: next, y: baseline), controlPoint1: control, controlPoint2: control)
                    up.toggle()
                    x = next
                }
                Chrome.offered.setStroke()
                path.stroke()
            case .changed(let filled):
                if filled {
                    Chrome.changedFill.setFill()
                    NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 1), xRadius: 3, yRadius: 3).fill()
                }
                Chrome.changed.setFill()
                NSBezierPath(roundedRect: CGRect(x: rect.minX, y: baseline - 1, width: rect.width, height: 2), xRadius: 1, yRadius: 1)
                    .fill()
            }
        }
    }
}
