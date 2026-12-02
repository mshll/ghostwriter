/// A run of text placed by its distance from the caret, in UTF-16 units as Accessibility counts them. A negative
/// offset starts before the caret.
public struct TextSpan: Sendable, Hashable {
    public var offset: Int
    public var length: Int

    public init(offset: Int, length: Int) {
        self.offset = offset
        self.length = length
    }
}
