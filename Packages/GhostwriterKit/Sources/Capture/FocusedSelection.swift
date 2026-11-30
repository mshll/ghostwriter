import ApplicationServices
import os

private let log = Logger.gw("capture.selection")

/// The selection of the focused text field of an app, in UTF-16 units, read and set through Accessibility.
public enum FocusedSelection {
    public static func range(in pid: pid_t) -> Range<Int>? {
        guard let field = focusedField(in: pid) else { return nil }
        return range(of: field)
    }

    /// Selects `range` and reads the selection back: true only when the app now reports exactly that range.
    public static func select(_ range: Range<Int>, in pid: pid_t) -> Bool {
        guard let field = focusedField(in: pid),
              let value = AXDecode.rangeValue(CFRange(location: range.lowerBound, length: range.count)) else { return false }
        let error = field.set(kAXSelectedTextRangeAttribute, value)
        guard error == .success else {
            log.debug("Setting the selection failed: \(error.rawValue)")
            return false
        }
        return self.range(of: field) == range
    }

    /// Waits until the app reports an empty selection at `offset`; false when it has not within `timeout`.
    public static func waitForCaret(at offset: Int, in pid: pid_t, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            if range(in: pid) == offset..<offset { return true }
            guard ContinuousClock.now < deadline else { return false }
            do {
                try await Task.sleep(for: .milliseconds(5))
            } catch {
                return range(in: pid) == offset..<offset
            }
        }
    }

    /// Nil when the app does not say.
    public static func selectedText(in pid: pid_t) -> String? {
        guard let field = focusedField(in: pid) else { return nil }
        do {
            return try field.string(kAXSelectedTextAttribute)
        } catch {
            log.debug("Reading the selected text failed: \(error.code.rawValue)")
            return nil
        }
    }

    private static func focusedField(in pid: pid_t) -> AXElement? {
        do {
            return try AXElement.application(pid).element(kAXFocusedUIElementAttribute)
        } catch {
            log.debug("Reading the focused element failed: \(error.code.rawValue)")
            return nil
        }
    }

    private static func range(of field: AXElement) -> Range<Int>? {
        do {
            guard let range = AXDecode.range(try field.value(kAXSelectedTextRangeAttribute)) else { return nil }
            return range.location..<(range.location + range.length)
        } catch {
            log.debug("Reading the selection failed: \(error.code.rawValue)")
            return nil
        }
    }
}
