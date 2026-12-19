import Foundation
import NetworkExtension
import os

/// What to tell the user when something fails. VNP's own errors say what to do. Those of macOS do not:
/// they go to the log, and the user gets a sentence that fits what VNP was doing.
public enum Problem {
    private static let log = Logger(subsystem: "VNP", category: "app")

    public static func text(for error: any Error, otherwise text: String) -> String {
        if error is TunnelError || error is ConfigError { return error.localizedDescription }
        note(error, while: text)
        return text
    }

    /// Why a server could not be saved. Mostly because the user did not allow VPN profiles; macOS asks again the next time.
    public static func adding(_ error: any Error) -> String {
        let details = error as NSError
        let isRefused = details.domain == NEVPNErrorDomain && details.code == NEVPNError.Code.configurationReadWriteFailed.rawValue
        return text(for: error, otherwise: isRefused ? "Not added. Try again and click Allow when macOS asks." : "macOS did not add the server. Try again.")
    }

    /// Why a connection ended. What VNP's own extension says arrives here as an error of its own domain.
    public static func disconnect(_ error: any Error) -> String {
        let details = error as NSError
        guard details.domain.hasPrefix("NE") else { return error.localizedDescription }
        let isOffline = details.domain == NEVPNConnectionErrorDomain && details.code == NEVPNConnectionError.noNetworkAvailable.rawValue
        return text(for: error, otherwise: isOffline ? "No internet connection" : "Could not connect")
    }

    /// The description may name a server or a file, so it stays private.
    public static func note(_ error: any Error, while what: String) {
        let details = error as NSError
        log.error("\(what, privacy: .public) \(details.domain, privacy: .public) \(details.code) \(details.localizedDescription, privacy: .private)")
    }
}
