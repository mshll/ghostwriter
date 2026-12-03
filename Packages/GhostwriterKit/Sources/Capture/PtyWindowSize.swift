import Darwin
import GWCore
import os

/// Window sizes of the ttys an app's terminal panes run on: each pane's shell is a child or grandchild of the app,
/// with the pane's tty as its controlling terminal.
enum PtyWindowSizes {
    private static let log = Logger.gw("capture.pty")
    private static let maxChildren = 512
    /// `NODEV` in sys/param.h, a cast macro Swift does not import.
    private static let noDevice = dev_t(-1)

    static func of(pid: pid_t) -> [PtyWindowSize] {
        var devices: [dev_t] = []
        for child in children(of: pid) {
            for process in [child] + children(of: child) {
                if let device = controllingTerminal(of: process), !devices.contains(device) { devices.append(device) }
            }
        }
        return devices.compactMap(windowSize)
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: maxChildren)
        let count = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard count >= 0 else {
            log.debug("Listing the children of \(pid) failed: \(errno)")
            return []
        }
        return buffer.prefix(min(Int(count), maxChildren)).filter { $0 > 0 }
    }

    private static func controllingTerminal(of pid: pid_t) -> dev_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            let error = errno
            if error != EPERM { log.debug("Reading the process info of \(pid) failed: \(error)") }
            return nil
        }
        let device = dev_t(bitPattern: info.e_tdev)
        return device == noDevice ? nil : device
    }

    private static func windowSize(_ device: dev_t) -> PtyWindowSize? {
        var name = [CChar](repeating: 0, count: Int(PATH_MAX))
        let tty = name.withUnsafeMutableBufferPointer { buffer in
            devname_r(device, S_IFCHR, buffer.baseAddress, Int32(buffer.count)).map { String(cString: $0) }
        }
        guard let tty else { return nil }
        let descriptor = open("/dev/\(tty)", O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard descriptor >= 0 else {
            log.debug("Opening \(tty, privacy: .public) failed: \(errno)")
            return nil
        }
        defer { close(descriptor) }
        var size = winsize()
        guard ioctl(descriptor, TIOCGWINSZ, &size) == 0 else {
            log.debug("Reading the window size of \(tty, privacy: .public) failed: \(errno)")
            return nil
        }
        return PtyWindowSize(
            rows: Int(size.ws_row), columns: Int(size.ws_col),
            pixelWidth: Int(size.ws_xpixel), pixelHeight: Int(size.ws_ypixel)
        )
    }
}
