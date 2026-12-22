public enum CompletionLength: Int, Sendable, Codable, CaseIterable, Identifiable {
    case short = 2
    case medium = 4
    case long = 7
    case veryLong = 10
    case ultraLong = 15

    public var id: Int { rawValue }
    public var maxWords: Int { rawValue }

    /// The least likely word a suggestion goes on to: longer lengths take more risk.
    public var unsureChance: Double {
        switch self {
        case .short, .medium: 0.3
        case .long: 0.2
        case .veryLong: 0.1
        case .ultraLong: 0.05
        }
    }

    public var title: String {
        switch self {
        case .short: "Short"
        case .medium: "Medium"
        case .long: "Long"
        case .veryLong: "Very long"
        case .ultraLong: "Ultra long"
        }
    }
}
