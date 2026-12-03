import ApplicationServices
import GWCore
import Testing
@testable import Capture

@Suite struct TerminalCapabilityTests {
    private static let stringForRange = kAXStringForRangeParameterizedAttribute
    private static let boundsForRange = kAXBoundsForRangeParameterizedAttribute

    @Test func textAreaWithStringAndBoundsReadsBounds() {
        let capability = TerminalCapability.of(
            role: kAXTextAreaRole, parameterizedAttributes: [Self.stringForRange, Self.boundsForRange, "AXLineForIndex"]
        )
        #expect(capability == .bounds)
    }

    @Test func textAreaWithoutBoundsIsUnsupported() {
        let capability = TerminalCapability.of(
            role: kAXTextAreaRole, parameterizedAttributes: [Self.stringForRange, "AXLineForIndex"]
        )
        #expect(capability == .none)
    }

    @Test func anotherRoleIsUnsupported() {
        let capability = TerminalCapability.of(
            role: kAXTextFieldRole, parameterizedAttributes: [Self.stringForRange, Self.boundsForRange]
        )
        #expect(capability == .none)
    }

    @Test func noStringForRangeIsUnsupported() {
        #expect(TerminalCapability.of(role: kAXTextAreaRole, parameterizedAttributes: [Self.boundsForRange]) == .none)
        #expect(TerminalCapability.of(role: kAXTextAreaRole, parameterizedAttributes: []) == .none)
    }
}

@Suite struct WebContentPreparationTests {
    private static func app(_ bundleID: String) -> AppTarget {
        AppTarget(identity: AppIdentity(bundleID: bundleID, name: "Test", pid: 1))
    }

    @Test(arguments: ["co.zeit.hyper", "org.tabby", "com.mitchellh.ghostty", "com.apple.Terminal"])
    func terminalsAreNotPrepared(_ bundleID: String) {
        #expect(!CaptureWorker.preparesWebContent(Self.app(bundleID), rule: AppRule(bundleID: bundleID)))
    }

    @Test(arguments: [AppCatalog.orca, "com.tinyspeck.slackmacgap"])
    func otherAppsArePrepared(_ bundleID: String) {
        #expect(CaptureWorker.preparesWebContent(Self.app(bundleID), rule: AppRule(bundleID: bundleID)))
    }

    @Test func excludedAppsAreNotPrepared() {
        let rule = AppRule(bundleID: "com.tinyspeck.slackmacgap", completionsEnabled: false)
        #expect(!CaptureWorker.preparesWebContent(Self.app("com.tinyspeck.slackmacgap"), rule: rule))
    }
}
