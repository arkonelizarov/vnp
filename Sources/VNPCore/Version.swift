import Foundation

/// A release number such as "0.4.0" or a tag such as "v0.4.0": always three numbers.
public struct Version: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        // Written back it must be the same, so "01", "+1" and a missing or fourth number are no version.
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }), parts.map(String.init).joined(separator: ".") == trimmed else { return nil }
        self.parts = parts
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: Version, b: Version) -> Bool {
        a.parts.lexicographicallyPrecedes(b.parts)
    }
}

/// What an app on disk says about itself. Read from the file every time: `Bundle` remembers its
/// first answer for a path, even after the app there was replaced.
public struct AppInfo {
    public let identifier: String
    public let version: Version

    public init?(app: URL) {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String,
              let version = Version(info["CFBundleShortVersionString"] as? String ?? "") else { return nil }
        self.identifier = identifier
        self.version = version
    }

    /// Whether the app at `app` is the promised one: a good signature alone could also belong to an old release.
    public static func isExpected(_ app: URL, identifier: String, version: Version) -> Bool {
        guard let info = AppInfo(app: app) else { return false }
        return info.identifier == identifier && info.version == version
    }
}
