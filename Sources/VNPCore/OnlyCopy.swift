import Foundation

/// macOS opens one copy of an app per place: VNP in Downloads and VNP in Applications can run side by side.
public enum OnlyCopy {
    /// The running copies that `own` should end: those opened before it. The one opened last is the one the user
    /// wants, and two that start together never end each other.
    public static func outdated(_ copies: [pid_t], own: pid_t, started: (pid_t) -> Date? = started) -> [pid_t] {
        guard let mine = started(own) else { return [] }
        return copies.filter { copy in
            // Without a start it has ended by itself.
            guard copy != own, let start = started(copy) else { return false }
            return (start, copy) < (mine, own)
        }
    }

    /// Asked of the system and not of `NSRunningApplication`, which does not know it yet while an app is starting.
    public static func started(_ process: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }
}
