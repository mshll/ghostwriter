import Foundation
import GWCore

/// The page, chat or document a window shows, as far as its title and address tell.
public struct WindowPage: Sendable {
    var title: String?
    var url: URL?

    init(title: String? = nil, url: URL? = nil) {
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title?.isEmpty == false ? title : nil
        self.url = url
    }

    public init(_ snapshot: FieldSnapshot) {
        self.init(title: snapshot.windowTitle, url: snapshot.url)
    }

    /// A title or address that only one side has counts as another page: reading a window again costs less than
    /// showing the text of one chat in another.
    public func isSame(as other: WindowPage) -> Bool {
        url == other.url && hasSameTitle(as: other)
    }

    /// True when a title or address that both sides have differs.
    func contradicts(_ other: WindowPage) -> Bool {
        (title != nil && other.title != nil && !hasSameTitle(as: other)) || (url != nil && other.url != nil && url != other.url)
    }

    private func hasSameTitle(as other: WindowPage) -> Bool {
        title == other.title || title.map(Self.withoutMarkers) == other.title.map(Self.withoutMarkers)
    }

    private static func withoutMarkers(_ title: String) -> String {
        title.replacing(/^(?:[●•]\s+|\*)/, with: "")
            .replacing(/^\(\d+\+?\)\s+/, with: "")
            .replacing(/\s+[—–]\s+Edited$/, with: "")
    }
}
