import GWCore
import Testing
@testable import Capture

@Suite struct PrivateWindowTests {
    @Test func chromiumIncognitoTitlesInAnyLanguage() {
        #expect(PrivateWindow.isPrivate(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "New Tab - Google Chrome (Incognito)"))
        #expect(PrivateWindow.isPrivate(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "Neuer Tab - Google Chrome (anonym)"))
        #expect(PrivateWindow.isPrivate(bundleID: "net.imput.helium", appName: "Helium", title: "Docs - Helium (Incognito)"))
    }

    @Test func chromiumNormalWindowsAndPageTitlesThatLookPrivate() {
        #expect(!PrivateWindow.isPrivate(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "New Tab - Google Chrome"))
        #expect(!PrivateWindow.isPrivate(
            bundleID: "com.google.Chrome", appName: "Google Chrome", title: "x - Google Chrome (Incognito) - Google Chrome"
        ))
        #expect(!PrivateWindow.isPrivate(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "Notes (draft) - Google Chrome"))
        #expect(!PrivateWindow.isPrivate(bundleID: "com.google.Chrome", appName: "Google Chrome", title: "Inbox - Google Chrome - Work"))
        #expect(!PrivateWindow.isPrivate(bundleID: "com.google.Chrome", appName: "Google Chrome", title: nil))
    }

    @Test func safariPrivateBrowsingTitles() {
        #expect(PrivateWindow.isPrivate(bundleID: "com.apple.Safari", appName: "Safari", title: "Start Page, Private Browsing"))
        #expect(PrivateWindow.isPrivate(bundleID: "com.apple.Safari", appName: "Safari", title: "Private Browsing"))
        #expect(!PrivateWindow.isPrivate(bundleID: "com.apple.Safari", appName: "Safari", title: "Start Page"))
        #expect(!PrivateWindow.isPrivate(bundleID: "com.apple.Safari", appName: "Safari", title: "Use Private Browsing in Safari"))
    }

    @Test func privateWindowsAreNeverLearnedFrom() {
        let learns = AppRule(bundleID: "com.apple.Safari", completionsEnabled: true, recordWriting: true)
        let on = PrivateWindow.rule(learns, suggests: true)
        #expect(on.recordWriting == false)
        #expect(on.completionsEnabled == true)
        let off = PrivateWindow.rule(learns, suggests: false)
        #expect(off.recordWriting == false)
        #expect(off.completionsEnabled == false)
        #expect(PrivateWindow.rule(AppRule(bundleID: "com.apple.Safari"), suggests: true).completionsEnabled == nil)
    }

    @Test func onlyBrowsersHavePrivateWindows() {
        #expect(!PrivateWindow.isPrivate(bundleID: "com.apple.TextEdit", appName: "TextEdit", title: "Notes, Private Browsing"))
        #expect(!PrivateWindow.isPrivate(bundleID: "com.apple.Notes", appName: "Notes", title: "List - Notes (Draft)"))
    }
}
