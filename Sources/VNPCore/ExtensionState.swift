import Foundation

/// How far macOS is with starting VNP's network extension.
public enum ExtensionState: Equatable, Sendable {
    case starting, needsApproval, ready, failed(String)

    /// Right after launch macOS needs a moment. Waits for it, but not for ever, and says why the extension is not ready.
    @MainActor
    public static func waitUntilReady(limit: Duration = .seconds(20), _ state: () -> ExtensionState) async throws {
        let end = ContinuousClock.now + limit
        while state() == .starting, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        switch state() {
        case .ready: return
        case .needsApproval: throw TunnelError("Allow VNP in System Settings first.")
        case .failed(let reason): throw TunnelError(reason)
        case .starting: throw TunnelError("VNP is still starting. Try again in a minute.")
        }
    }
}
