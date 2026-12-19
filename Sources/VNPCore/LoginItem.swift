import Foundation

/// How macOS opens the app at login. `SMAppService` in the app, something made up in the tests.
@MainActor
public protocol LoginService {
    var isOn: Bool { get }
    /// The user turned the app off in System Settings, and only they can turn it on again.
    var isBlocked: Bool { get }
    func register() throws
    func unregister() throws
}

/// Auto-launch is on after the first start. From then on macOS keeps the choice, wherever it was
/// made: in VNP or in System Settings.
@MainActor
public struct LoginItem {
    private let service: any LoginService
    private let defaults: UserDefaults
    private let key = "autoLaunchSet"

    public init(service: any LoginService, defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
    }

    public var isOn: Bool { service.isOn }

    /// Turns auto-launch on once, unless it was already turned off in VNP 0.4 or System Settings.
    /// False when only System Settings can turn it on.
    public func start() throws -> Bool {
        guard !defaults.bool(forKey: key) else { return true }
        let wasTurnedOff = defaults.object(forKey: "autoLaunch") as? Bool == false
        let isDone = try wasTurnedOff || set(true)
        defaults.set(true, forKey: key)
        return isDone
    }

    /// False when only System Settings can turn it on.
    public func set(_ isOn: Bool) throws -> Bool {
        if isOn, !service.isOn {
            if service.isBlocked { return false }
            try service.register()
            // macOS may take note of it and still wait for the user.
            return !service.isBlocked
        } else if !isOn, service.isOn {
            try service.unregister()
        }
        return true
    }
}
