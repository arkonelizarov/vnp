import Foundation
import NetworkExtension

/// The servers and the two things Claude may do with them. The profiles of macOS in the app, something made up in the tests.
@MainActor
public protocol Switchboard {
    /// As macOS knows them right now.
    func servers() async throws -> [Server]
    /// Turns this one on in place of the others.
    func turnOn(_ name: String) async throws
    func turnOffAll() async throws
}

/// Asks macOS anew each time: the window or System Settings may have changed something meanwhile.
@MainActor
public struct SystemSwitchboard: Switchboard {
    private let client: any ConfigKeeping
    private let load: () async throws -> [SystemTunnel]

    public init(client: some ConfigKeeping) { self.init(client: client, load: SystemTunnel.loadAll) }

    init(client: some ConfigKeeping, load: @escaping () async throws -> [SystemTunnel]) {
        self.client = client
        self.load = load
    }

    public func servers() async throws -> [Server] {
        try await load().map { Server(name: $0.name, endpoint: $0.endpoint, status: $0.status, isKeptOn: $0.isKeptOn) }
    }

    public func turnOn(_ name: String) async throws {
        var turnedOff: [String] = []
        do { try await again { try await turnOnOnce(name) { turnedOff.append($0) } } } catch {
            // It is switched on, and macOS goes on trying.
            if error as? TunnelError == .shouldBeOn { throw error }
            // Better the server from before than none at all. But only what this has turned off: the person may have
            // turned something off meanwhile too.
            if let before = turnedOff.first, let tunnels = try? await load(), !tunnels.contains(where: \.isInUse),
               let old = tunnels.first(where: { $0.name == before }) {
                do { try await old.connect() } catch { Problem.note(error, while: "The server from before did not come back.") }
            }
            throw error
        }
    }

    private func turnOnOnce(_ name: String, turnedOff: (String) -> Void) async throws {
        let tunnels = try await load()
        guard let tunnel = tunnels.first(where: { $0.name == name }) else { throw TunnelError("This server is gone.") }
        let others = tunnels.filter { $0 !== tunnel }
        // Nothing to do, and doing it again could only disturb the connection.
        if tunnel.status == .connected, tunnel.isKeptOn, !others.contains(where: \.isInUse) { return }
        try await tunnel.connect(insteadOf: others, client: client, turnedOff: turnedOff)
    }

    public func turnOffAll() async throws {
        try await again {
            var failure: (any Error)?
            // One that fails does not keep the others on.
            for tunnel in try await load() where tunnel.isInUse {
                do { try await tunnel.disconnect() } catch { failure = error }
            }
            if let failure { throw failure }
        }
    }

    /// If somebody else changed a profile in the same moment, macOS refuses the older copy. Once more with a new one.
    private func again(_ action: () async throws -> Void) async throws {
        do { try await action() } catch let error as NSError where error.domain == NEVPNErrorDomain && error.code == NEVPNError.Code.configurationStale.rawValue {
            try await action()
        }
    }
}
