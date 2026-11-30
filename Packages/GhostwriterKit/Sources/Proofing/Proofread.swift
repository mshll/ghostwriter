import Foundation

/// A proofread of the text that ends at the caret. Applying it deletes `deleteCount` characters backward and
/// types `insertion`; applying `reverted` afterwards restores the original.
public struct Proofread: Sendable, Hashable {
    public let original: String
    public let corrected: String

    public init(original: String, corrected: String) {
        self.original = original
        self.corrected = corrected
    }

    /// Keeps the whitespace around `original`, which the model trims.
    public init(original: String, modelOutput: String) {
        let core = modelOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = original.prefix(while: \.isWhitespace)
        let trailing = String(original.reversed().prefix(while: \.isWhitespace).reversed())
        self.init(original: original, corrected: leading + core + trailing)
    }

    public var reverted: Proofread { Proofread(original: corrected, corrected: original) }

    /// `reverted` deletes backward from the caret, so it applies only while the correction ends the text there.
    public func canRevert(textBefore: String, selectedText: String) -> Bool {
        selectedText.isEmpty && textBefore.hasSuffix(corrected)
    }

    public var isUnchanged: Bool { original == corrected }

    /// Counted in grapheme clusters: one Backspace press each.
    public var deleteCount: Int { original.count - keptCount }

    public var insertion: String { String(corrected.dropFirst(keptCount)) }

    /// `insertion` from the start of its first word, and the characters before the caret it replaces.
    public var replacement: (deleteCount: Int, text: String) {
        let kept = corrected.prefix(keptCount)
        let head = kept.reversed().prefix { !$0.isWhitespace }.count
        return (deleteCount + head, String(corrected.dropFirst(keptCount - head)))
    }

    private var keptCount: Int { zip(original, corrected).prefix { $0 == $1 }.count }

    /// A proofread that changes much of the text has rewritten or answered it instead of correcting it.
    public var rewritesTooMuch: Bool {
        let edits = Array(corrected).difference(from: Array(original)).count
        return Double(edits) > max(8, 0.3 * Double(original.count + corrected.count))
    }
}
