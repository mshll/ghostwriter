import Foundation
import GWCore

/// Browsers mark a private window in its title only. Safari and Firefox add words to it; Chromium browsers end it
/// with their name and a word in brackets after the page's title, which a page cannot add.
public enum PrivateWindow {
    private static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    private static let firefox: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "app.zen-browser.zen",
        "org.mozilla.com.zen.browser",
    ]
    private static let mark = "Private Browsing"

    public static func isPrivate(bundleID: String, appName: String, title: String?) -> Bool {
        guard let title, AppCatalog.browsers.contains(bundleID) else { return false }
        if safari.contains(bundleID) { return title == mark || title.hasSuffix(", " + mark) }
        if firefox.contains(bundleID) { return title.hasSuffix(mark) }
        guard title.hasSuffix(")"), let name = title.range(of: " - \(appName) (", options: .backwards) else { return false }
        let word = title[name.upperBound..<title.index(before: title.endIndex)]
        return !word.isEmpty && !word.contains { $0 == "(" || $0 == ")" }
    }

    /// Applied after every app and site rule: a private window is never learned from, and suggests only if allowed.
    public static func rule(_ rule: AppRule, suggests: Bool) -> AppRule {
        rule.merged(with: AppRule(bundleID: rule.bundleID, completionsEnabled: suggests ? nil : false, recordWriting: false))
    }
}
