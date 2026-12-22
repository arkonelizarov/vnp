import Foundation

/// Where the app lies on the disk.
public enum Place {
    /// Opened straight from the disk image it was downloaded in, or from the read-only place where macOS first runs a fresh
    /// download. Not asked through the rights to the folder: Applications is closed too for someone who is no administrator.
    public static func isTemporary(_ app: URL) -> Bool {
        (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
    }

    public static let moveFirst = "Move VNP to Applications."
}
