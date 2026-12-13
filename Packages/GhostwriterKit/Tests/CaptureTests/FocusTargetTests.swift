import Foundation
import GWCore
import Testing
@testable import Capture

@Suite struct FocusTargetTests {
    private let browser: pid_t = 100
    private let own: pid_t = 50

    @Test func backgroundAppPanelTakesTheKeys() {
        let launcher = FocusTarget.Focused(pid: 200, isBackgroundApp: true)
        #expect(FocusTarget.choose(frontmost: browser, focused: launcher, ownPID: own) == 200)
    }

    @Test func frontmostAppWinsOverAnotherRegularApp() {
        let other = FocusTarget.Focused(pid: 300, isBackgroundApp: false)
        #expect(FocusTarget.choose(frontmost: browser, focused: other, ownPID: own) == browser)
    }

    @Test func frontmostAppWithoutAKnownFocusOrWithOwnPanel() {
        #expect(FocusTarget.choose(frontmost: browser, focused: nil, ownPID: own) == browser)
        let ownPanel = FocusTarget.Focused(pid: own, isBackgroundApp: true)
        #expect(FocusTarget.choose(frontmost: browser, focused: ownPanel, ownPID: own) == browser)
        let launcher = FocusTarget.Focused(pid: 200, isBackgroundApp: true)
        #expect(FocusTarget.choose(frontmost: nil, focused: launcher, ownPID: own) == 200)
    }

    @Test func launchersKeepTabAndAreNotLearnedFrom() throws {
        for bundleID in ["com.runningwithcrayons.Alfred", "at.obdev.LaunchBar"] {
            let rule = try #require(BuiltInAppRules.rule(for: bundleID))
            #expect(rule.completionsEnabled == nil)
            #expect(rule.tabAcceptEnabled == false)
            #expect(rule.recordWriting == false)
        }
    }
}
