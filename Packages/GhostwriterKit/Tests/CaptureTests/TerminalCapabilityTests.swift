import ApplicationServices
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

    @Test func textAreaWithoutBoundsReadsTheGrid() {
        let capability = TerminalCapability.of(
            role: kAXTextAreaRole, parameterizedAttributes: [Self.stringForRange, "AXLineForIndex"]
        )
        #expect(capability == .grid)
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
