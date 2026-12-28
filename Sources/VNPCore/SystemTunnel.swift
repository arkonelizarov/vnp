import Foundation
@preconcurrency import NetworkExtension

/// One VNP server as a VPN profile of macOS. The first save asks the user to allow VPN settings;
/// no administrator password is involved.
@MainActor
public final class SystemTunnel {
    public let manager: NETunnelProviderManager
    public var name: String { manager.localizedDescription ?? "" }
    public var status: NEVPNStatus { manager.connection.status }
    public var endpoint: String { manager.protocolConfiguration?.serverAddress ?? "" }
    public var isAutoConnect: Bool { settings?.providerConfiguration?["autoConnect"] as? Bool ?? false }
    /// Whether macOS really does that. It stops when another VPN app takes over or the user says so in System Settings.
    public var isKeptOn: Bool { isAutoConnect && manager.isEnabled && manager.isOnDemandEnabled }
    public var configID: String? { settings?.providerConfiguration?["id"] as? String }
    private var settings: NETunnelProviderProtocol? { manager.protocolConfiguration as? NETunnelProviderProtocol }

    init(_ manager: NETunnelProviderManager) { self.manager = manager }

    public static func loadAll() async throws -> [SystemTunnel] {
        try await NETunnelProviderManager.loadAllFromPreferences().map(SystemTunnel.init)
    }

    /// Returns false when the server was to be on but could not be found, such as without internet: it is then added
    /// switched off. Switched on, macOS would block the lookup that could still find it.
    public static func add(_ config: TunnelConfig, name: String, autoConnect: Bool, extensionID: String, client: some ConfigKeeping,
                           leftovers: Leftovers = Leftovers(), manager: NETunnelProviderManager = NETunnelProviderManager()) async throws -> Bool {
        try await store(config, client: client, leftovers: leftovers) { id in
            try await add(config, id: id, name: name, autoConnect: autoConnect, extensionID: extensionID, client: client, manager: manager)
        }
    }

    /// There is a profile that needs its config, although something went wrong.
    private struct Kept: Error { let reason: any Error }

    /// Gives the extension a config and makes a profile for it. Without the profile the config goes again: it holds a key.
    /// It is noted before, so that this also works after VNP was ended halfway.
    private static func store<Result>(_ config: TunnelConfig, client: some ConfigKeeping, leftovers: Leftovers,
                                      makeProfile: (String) async throws -> Result) async throws -> Result {
        let id = UUID().uuidString
        leftovers.note(id)
        do {
            try await client.save(config, id: id)
            let result = try await makeProfile(id)
            leftovers.forget(id)
            return result
        } catch let error as Kept {
            leftovers.forget(id)
            throw error.reason
        } catch {
            do {
                try await client.remove(id: id)
                leftovers.forget(id)
            } catch { Problem.note(error, while: "The config is deleted at the next start.") }
            throw error
        }
    }

    private static func add(_ config: TunnelConfig, id: String, name: String, autoConnect: Bool, extensionID: String,
                            client: some ConfigKeeping, manager: NETunnelProviderManager) async throws -> Bool {
        let settings = NETunnelProviderProtocol()
        settings.providerBundleIdentifier = extensionID
        settings.serverAddress = config.endpoint ?? name
        settings.closeBypass(config.routesAllTraffic)
        // It may connect as soon as it is saved, so the address must be known by then.
        let isFound = config.routesAllTraffic ? try await client.lookUp(id: id) : true
        settings.providerConfiguration = ["autoConnect": autoConnect && isFound, "id": id]
        manager.protocolConfiguration = settings
        manager.localizedDescription = name
        manager.isEnabled = true
        manager.setOnDemand(autoConnect && isFound)
        try await manager.saveToPreferences()
        do { try await manager.loadFromPreferences() } catch {
            // Without its config the profile would only block the internet, so they go or stay together.
            do { try await manager.removeFromPreferences() } catch { throw Kept(reason: error) }
            throw error
        }
        return isFound || !autoConnect
    }

    /// Protects a server that carries all traffic, and looks it up while that is still possible:
    /// before another server is turned off for it, and before macOS closes everything but the VPN.
    public func prepare(client: some ConfigKeeping) async throws {
        // Out of reach, such as before a restart that finishes an update: it connects as it was set.
        guard let id = configID, let isFull = try? await client.routesAllTraffic(id: id) else { return }
        if isFull { guard try await client.lookUp(id: id) else { throw TunnelError.serverNotFound } }
        guard let settings, settings.includeAllNetworks != isFull else { return }
        settings.closeBypass(isFull)
        try await save(onDemand: manager.isOnDemandEnabled)
    }

    /// A server that is on stays on: macOS reconnects it after drops, sleep and restarts.
    public func connect() async throws {
        try await setAutoConnect(true)
        do { try manager.connection.startVPNTunnel() } catch {
            // It is switched on by now, and macOS goes on trying.
            Problem.note(error, while: "The connection did not start.")
            throw TunnelError.shouldBeOn
        }
    }

    /// A server that is off stays off until the user turns it on again.
    public func disconnect() async throws {
        try await setAutoConnect(false)
        manager.connection.stopVPNTunnel()
    }

    /// Turns this server on in place of the others. macOS would keep a server that carries only
    /// some addresses on next to the new one, so each is turned off first. Cancelling leaves
    /// the new server off, and during the lookup also the others as they were. `turnedOff` hears of each that was on.
    public func connect(insteadOf others: [SystemTunnel], client: some ConfigKeeping, turnedOff: (String) -> Void = { _ in }) async throws {
        try await prepare(client: client)
        try Task.checkCancellation()
        for other in others where other.isInUse {
            try await other.disconnect()
            turnedOff(other.name)
        }
        let end = ContinuousClock.now + .seconds(10)
        while !others.allSatisfy(\.isOff), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        try await connect()
    }

    /// The server that should be on, while none is.
    public static func missing(in tunnels: [SystemTunnel]) -> SystemTunnel? {
        tunnels.allSatisfy(\.isOff) ? tunnels.first(where: \.isKeptOn) : nil
    }

    public var isOff: Bool { [.disconnected, .invalid].contains(status) }
    /// On, or macOS would turn it on.
    var isInUse: Bool { isAutoConnect || manager.isOnDemandEnabled || !isOff }

    /// Why the last connection ended, if macOS knows.
    public func lastError() async -> String? {
        do { try await manager.connection.fetchLastDisconnectError() } catch { return Problem.disconnect(error) }
        return nil
    }

    public func setAutoConnect(_ isOn: Bool) async throws {
        settings?.providerConfiguration?["autoConnect"] = isOn
        manager.isEnabled = manager.isEnabled || isOn
        try await save(onDemand: isOn)
    }

    /// The keys go first: if that fails, the server stays in the list and can be deleted again.
    public func remove(client: some ConfigKeeping) async throws {
        if let id = configID { try await client.remove(id: id) }
        if let reference = settings?.passwordReference { try TunnelKeychain.delete(reference: reference) }
        try await manager.removeFromPreferences()
    }

    /// What `protect` found or did. `.later` means the protection works from the next connection on.
    public enum Protection: Sendable { case asItShouldBe, later, failed }

    /// Servers added before VNP 0.5 get the protection too, once their address is known.
    public func protect(client: some ConfigKeeping) async -> Protection {
        let isClosed = settings?.includeAllNetworks ?? false
        guard let id = configID else { return .asItShouldBe }
        // Nothing to worry about if the extension does not answer but the protection is already on.
        guard let isFull = try? await client.routesAllTraffic(id: id) else { return isClosed ? .asItShouldBe : .failed }
        guard isFull != isClosed else { return .asItShouldBe }
        do { try await prepare(client: client) } catch { return .failed }
        guard settings?.includeAllNetworks == isFull else { return .failed }
        return isFull ? .later : .asItShouldBe
    }

    /// VNP 0.2 kept the config in the user's keychain, which the system extension cannot read.
    public func migrate(extensionID: String, client: some ConfigKeeping) async throws {
        try await migrate(extensionID: extensionID, client: client, leftovers: Leftovers(), load: TunnelKeychain.load)
    }

    func migrate(extensionID: String, client: some ConfigKeeping, leftovers: Leftovers, load: (Data) throws -> String) async throws {
        guard configID == nil, let settings, let reference = settings.passwordReference else { return }
        let old = settings.providerConfiguration
        try await Self.store(TunnelConfig(parsing: load(reference)), client: client, leftovers: leftovers) { id in
            settings.providerBundleIdentifier = extensionID
            settings.providerConfiguration = ["autoConnect": isAutoConnect, "id": id]
            manager.setOnDemand(isAutoConnect)
            do { try await manager.saveToPreferences() } catch {
                settings.providerConfiguration = old
                throw error
            }
            do { try await manager.loadFromPreferences() } catch { throw Kept(reason: error) }
        }
    }

    /// Deletes the old keychain copy once the new extension has connected with its own. The key goes
    /// first: as long as the profile still points to it, a failure can be put right the next time.
    public func finishMigration() async throws { try await finishMigration(delete: TunnelKeychain.delete) }

    func finishMigration(delete: (Data) throws -> Void) async throws {
        guard configID != nil, let settings, let reference = settings.passwordReference else { return }
        try delete(reference)
        settings.passwordReference = nil
        do { try await save(onDemand: manager.isOnDemandEnabled) } catch {
            settings.passwordReference = reference
            throw error
        }
    }

    public func statistics() async -> TunnelStatistics? {
        guard status == .connected, let session = manager.connection as? NETunnelProviderSession else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            do { try session.sendProviderMessage(Data([0])) { continuation.resume(returning: $0) } }
            catch { continuation.resume(returning: nil) }
        }
        return data.flatMap { try? JSONDecoder().decode(TunnelStatistics.self, from: $0) }
    }

    private func save(onDemand: Bool) async throws {
        manager.setOnDemand(onDemand)
        try await manager.saveToPreferences()
        // A profile must be loaded again before it can be started.
        try await manager.loadFromPreferences()
    }
}

private extension ConfigKeeping {
    /// Says whether the server can be reached without another lookup, with a new or an earlier address.
    func lookUp(id: String) async throws -> Bool {
        let hosts = try await hosts(id: id)
        guard !hosts.isEmpty else { return true }
        let isKnown = try await remember([:], id: id)
        let found = await find(hosts, within: isKnown ? 2 : 5)
        try Task.checkCancellation()
        return try await remember(found, id: id)
    }
}

private extension NETunnelProviderManager {
    /// Whether macOS connects it by itself, again and again.
    func setOnDemand(_ isOn: Bool) {
        onDemandRules = [NEOnDemandRuleConnect()]
        isOnDemandEnabled = isOn
    }
}

private extension NETunnelProviderProtocol {
    /// For a server that carries all traffic, macOS lets nothing around the VPN while it is on: not
    /// when it drops, and not when a network or an app asks for another way out. Printers and other
    /// devices on the local network stay reachable.
    func closeBypass(_ isClosed: Bool) {
        includeAllNetworks = isClosed
        excludeLocalNetworks = isClosed
    }
}
