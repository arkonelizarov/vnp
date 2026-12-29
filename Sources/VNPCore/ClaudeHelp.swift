import Foundation

/// The window's hint that Claude has to be connected. Access alone does nothing: Claude does not know of VNP until the
/// person connects it.
public struct ClaudeHelp {
    /// Installed copies keep this address, so it must go on working.
    public static let page = URL(string: "https://superdone.co/vnp#claude")!
    private static let key = "claudeHelpOpened"
    private let settings: UserDefaults
    private var isOpened: Bool

    public init(settings: UserDefaults = .standard) {
        self.settings = settings
        isOpened = settings.bool(forKey: Self.key)
    }

    /// Each time the window opens, also after a restart, until the person has opened the help.
    public func isOffered(hasAccess: Bool) -> Bool { hasAccess && !isOpened }

    public mutating func open() { set(true) }

    /// Whoever turns access on again is told again.
    public mutating func accessChanged() { set(false) }

    private mutating func set(_ isOpened: Bool) {
        self.isOpened = isOpened
        settings.set(isOpened, forKey: Self.key)
    }
}
