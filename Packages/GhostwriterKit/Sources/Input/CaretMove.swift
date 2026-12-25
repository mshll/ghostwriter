public enum CaretMove: Sendable, Hashable {
    case click
    case navigationKey
    case shortcut

    static let pause: Duration = .milliseconds(150)
    static let repeatMargin: Duration = .milliseconds(50)
    static let longestPause: Duration = .seconds(1)

    public init?(_ key: KeyEvent.Kind) {
        switch key {
        case .navigation: self = .navigationKey
        case .shortcut: self = .shortcut
        case .character, .deleteBackward, .deleteForward, .returnKey, .tab, .escape, .other: return nil
        }
    }

    public func settleDelay(keyRepeatDelay: Duration) -> Duration {
        switch self {
        case .click, .shortcut: Self.pause
        case .navigationKey: min(max(Self.pause, keyRepeatDelay + Self.repeatMargin), Self.longestPause)
        }
    }
}
