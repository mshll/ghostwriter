import AppKit
import ApplicationServices
import GWCore
import os

/// The app whose window takes the keys. A panel of a background app, such as a launcher, takes keyboard focus
/// without making its app the frontmost one; any other app with keyboard focus is the frontmost app.
enum FocusTarget {
    struct Focused: Equatable {
        var pid: pid_t
        var isBackgroundApp: Bool
    }

    private static let log = Logger.gw("capture")
    private static let systemWide = AXElement(AXUIElementCreateSystemWide())

    static func choose(frontmost: pid_t?, focused: Focused?, ownPID: pid_t) -> pid_t? {
        guard let focused, focused.isBackgroundApp, focused.pid != frontmost, focused.pid != ownPID else { return frontmost }
        return focused.pid
    }

    @MainActor
    static func current(ownPID: pid_t) -> NSRunningApplication? {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let focusedApp = focusedApplication()
        let focused = focusedApp.map { Focused(pid: $0.processIdentifier, isBackgroundApp: $0.activationPolicy != .regular) }
        let pid = choose(frontmost: frontmost?.processIdentifier, focused: focused, ownPID: ownPID)
        return pid == focusedApp?.processIdentifier ? focusedApp : frontmost
    }

    /// Nil when no app has a key window, which the system reports as no value.
    private static func focusedApplication() -> NSRunningApplication? {
        do {
            guard let pid = try systemWide.element(kAXFocusedApplicationAttribute)?.pid else { return nil }
            return NSRunningApplication(processIdentifier: pid)
        } catch {
            log.debug("Reading the app with keyboard focus failed: \(error.code.rawValue)")
            return nil
        }
    }
}
