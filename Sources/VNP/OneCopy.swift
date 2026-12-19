import AppKit
import VNPCore

/// Makes sure that only one copy of the app runs. The rule is in `Copy`.
@MainActor
enum OneCopy {
    /// Called before the settings are read, because the other copy may still save something while it quits.
    static func keep(_ identifiers: [String]) {
        // From here on other copies see this one. Of two that start together, at least the second one to get here sees the other.
        _ = NSApplication.shared
        guard let own = Copy(pid: getpid()) else { return }
        let apps = identifiers.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
        guard let others = own.toQuit(among: apps.compactMap { Copy(pid: $0.processIdentifier) }) else { exit(0) }
        func app(_ copy: Copy) -> NSRunningApplication? { apps.first { $0.processIdentifier == copy.pid } }
        if !Copy.quit(others, ask: { app($0)?.terminate() }, force: { app($0)?.forceTerminate() }) {
            NSLog("Another copy does not quit.")
        }
    }
}
