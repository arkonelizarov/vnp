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
    /// Counts every release: each one adds 1 (`CFBundleVersion`).
    public let build: Int

    public init?(app: URL) {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String,
              let version = Version(info["CFBundleShortVersionString"] as? String ?? ""),
              let build = Self.build(info["CFBundleVersion"] as? String ?? "") else { return nil }
        self.identifier = identifier
        self.version = version
        self.build = build
    }

    /// As people see it, the way Apple writes it: "1.0.2 (12)".
    public var label: String { Self.label(version: version.description, build: build) }

    public static func label(version: String, build: Int) -> String { "\(version) (\(build))" }

    /// A build number is a whole number above 0, written plainly: "012" or "1.2" is none.
    public static func build(_ text: String) -> Int? {
        guard let number = Int(text), number > 0, String(number) == text else { return nil }
        return number
    }

    /// Whether the app at `app` is the promised one and newer than `build`: a good signature alone could
    /// also belong to an old release, and an old build must not pass for a new one.
    public static func isExpected(_ app: URL, identifier: String, version: Version, after build: Int) -> Bool {
        guard let info = AppInfo(app: app) else { return false }
        return info.identifier == identifier && info.version == version && info.build > build
    }
}
