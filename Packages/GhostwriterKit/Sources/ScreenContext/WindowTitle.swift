import Foundation

public enum WindowTitle {
    private static let marks = CharacterSet(charactersIn: "●•*").union(.whitespaces)

    /// False when the titles name different pages, chats or documents. An edit marker or an unread count in front
    /// does not make another page, and a missing title tells nothing.
    public static func maySharePage(_ first: String?, _ second: String?) -> Bool {
        guard let first, let second, first != second else { return true }
        return page(first) == page(second)
    }

    private static func page(_ title: String) -> String {
        title.trimmingCharacters(in: marks)
            .replacing(/^\(\d+\+?\)/, with: "")
            .replacing(/[—–-]\s*Edited$/, with: "")
            .trimmingCharacters(in: marks)
    }
}
