import ApplicationServices
import os

private let log = Logger.gw("capture.selection")

/// The selection of the focused text field of an app, in UTF-16 units, read and set through Accessibility.
public enum FocusedSelection {
    public static func range(in pid: pid_t) -> Range<Int>? {
        guard let field = focusedField(in: pid) else { return nil }
        return range(of: field)
    }

    /// Selects `range` and waits for the app to report exactly that range. Chromium-based apps apply the change a few
    /// milliseconds after accepting it, so reading it back at once would see the old selection.
    public static func select(_ range: Range<Int>, in pid: pid_t, timeout: Duration = .milliseconds(300)) async -> Bool {
        guard let field = focusedField(in: pid),
              let value = AXDecode.rangeValue(CFRange(location: range.lowerBound, length: range.count)) else { return false }
        let error = field.set(kAXSelectedTextRangeAttribute, value)
        guard error == .success else {
            log.debug("Setting the selection failed: \(error.rawValue)")
            return false
        }
        return await wait(timeout: timeout) { self.range(of: field) == range }
    }

    /// Waits until the app reports an empty selection at `offset`; false when it has not within `timeout`.
    public static func waitForCaret(at offset: Int, in pid: pid_t, timeout: Duration = .seconds(1)) async -> Bool {
        await wait(timeout: timeout) { range(in: pid) == offset..<offset }
    }

    /// Waits until the selected text is `text`, or the app does not say what it is; false when it says something
    /// else at `timeout`. An empty answer is something else: Chromium-based apps report an empty selection until a
    /// new one lands.
    public static func waitForSelectedText(_ text: String, in pid: pid_t, timeout: Duration = .milliseconds(300)) async -> Bool {
        await wait(timeout: timeout) {
            guard let selected = selectedText(in: pid) else { return true }
            return selected == text
        }
    }

    private static func wait(timeout: Duration, until isDone: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            if isDone() { return true }
            guard ContinuousClock.now < deadline else { return false }
            do {
                try await Task.sleep(for: .milliseconds(5))
            } catch {
                return isDone()
            }
        }
    }

    /// The field's text in `range`; nil when the app does not say.
    public static func text(in range: Range<Int>, of pid: pid_t) -> String? {
        guard let field = focusedField(in: pid),
              let parameter = AXDecode.rangeValue(CFRange(location: range.lowerBound, length: range.count)) else { return nil }
        do {
            return AXDecode.string(try field.parameterized(kAXStringForRangeParameterizedAttribute, parameter))
        } catch {
            log.debug("Reading the text in a range failed: \(error.code.rawValue)")
            return nil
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
