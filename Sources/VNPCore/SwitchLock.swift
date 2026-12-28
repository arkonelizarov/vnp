import Darwin
import Foundation

/// Held while Claude turns servers on or off, so that two such requests do not mix and no update replaces the app halfway.
/// It is a lock on the app's own program file: nothing has to be created, and macOS lets go of it when the process ends.
public final class SwitchLock: Sendable {
    private let file: Int32
    private let close: @Sendable (Int32) -> Void

    /// Nil if someone else holds it. If the file cannot be opened, the app is gone from its place: then there is no update to
    /// keep away, and turning the VPN off must still work.
    public convenience init?(_ program: URL) { self.init(program, close: { _ = Darwin.close($0) }) }

    init?(_ program: URL, close: @escaping @Sendable (Int32) -> Void) {
        self.close = close
        file = open(program.path, O_RDONLY | O_CLOEXEC)
        // `deinit` closes the file here too. A second time could hit a file that another thread has just opened.
        if file >= 0, flock(file, LOCK_EX | LOCK_NB) != 0 { return nil }
    }

    deinit { if file >= 0 { close(file) } }

    /// macOS does not tell when a lock becomes free, so this asks again and again.
    public static func wait(for program: URL, within limit: Duration) async -> SwitchLock? {
        let end = ContinuousClock.now + limit
        while true {
            if let lock = SwitchLock(program) { return lock }
            guard .now < end, (try? await Task.sleep(for: .milliseconds(100))) != nil else { return nil }
        }
    }
}
