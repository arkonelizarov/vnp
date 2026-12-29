import Foundation
import os
@preconcurrency import NetworkExtension
import Testing
@testable import VNPCore
@testable import WireGuardConfig

let key = Data(repeating: 7, count: 32).base64EncodedString()

func conf(interface: String = "", peer: String = "", endpoint: String = "vpn.example.com:51820") -> String {
    """
    [Interface]
    PrivateKey = \(key)
    Address = 10.0.0.2/32, fd00::2/128
    DNS = 1.1.1.1
    \(interface)

    [Peer]
    PublicKey = \(key) # comment
    AllowedIPs = 0.0.0.0/0, ::/0
    Endpoint = \(endpoint)
    \(peer)
    """
}

@Suite struct ConfigTests {
    @Test func parsesAndRoundTrips() throws {
        let config = try TunnelConfig(parsing: conf().replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(config.rendered.contains("Address = 10.0.0.2/32, fd00::2/128"))
        #expect(config.endpoint == "vpn.example.com:51820")
        #expect(try TunnelConfig(parsing: config.rendered) == config)
        #expect(!config.rendered.contains("\r"))
    }

    @Test(arguments: ["PostUp", "postup", "  PREUP ", "PostDown\t", "PreDown"])
    func scriptsNeverSurvive(_ hook: String) throws {
        for text in [conf(interface: "\(hook)=touch /tmp/pwned"), conf(peer: "\(hook) = touch /tmp/pwned")] {
            let config = try TunnelConfig(parsing: text)
            #expect(config.hadScripts)
            #expect(!config.rendered.contains("pwned"))
        }
    }

    @Test func rejectsSmuggledScripts() {
        #expect(throws: ConfigError.binary) { try TunnelConfig(parsing: conf(interface: "Post\0Up = id")) }
        #expect(throws: ConfigError.self) { try TunnelConfig(parsing: conf(interface: "DNS = 1.1.1.1\u{2028}PostUp = id")) }
        #expect(throws: ConfigError.self) { try TunnelConfig(parsing: conf(interface: "MTU = $(id)")) }
    }

    @Test func explainsProblems() {
        #expect(throws: ConfigError.amnezia) { try TunnelConfig(parsing: conf(interface: "Jc = 4")) }
        #expect(throws: ConfigError.missing("PrivateKey")) { try TunnelConfig(parsing: "[Interface]\nAddress = 10.0.0.2") }
        #expect(throws: ConfigError.self) { try TunnelConfig(parsing: conf(endpoint: "vpn.example.com")) }
    }

    @Test func rejectsAddressesWithAnInterface() {
        #expect(throws: ConfigError.self) { try TunnelConfig(parsing: conf(peer: "AllowedIPs = fe80::1%en0/64")) }
        #expect(throws: ConfigError.self) { try TunnelConfig(parsing: conf(interface: "Address = fe80::1%lo0")) }
    }

    @Test func acceptsOnlySensibleSizes() throws {
        func peer(_ number: Int) -> String {
            let key = Data([UInt8(number / 256), UInt8(number % 256)] + [UInt8](repeating: 9, count: 30)).base64EncodedString()
            return "\n[Peer]\nPublicKey = \(key)\nEndpoint = 203.0.113.1:1\n"
        }
        let full = conf() + (1..<TunnelConfig.maxPeers).map(peer).joined()
        #expect(try TunnelConfig(parsing: full).endpoints.count == TunnelConfig.maxPeers)
        #expect(throws: ConfigError.tooLarge) { try TunnelConfig(parsing: full + peer(0)) }
        #expect(throws: ConfigError.tooLarge) { try TunnelConfig(parsing: conf() + String(repeating: "#", count: TunnelConfig.maxSize)) }
        // Small enough as it is, but not with the commas that it is saved with.
        let routes = "AllowedIPs =" + String(repeating: " 1.1.1.1", count: TunnelConfig.maxSize / 9)
        #expect(throws: ConfigError.tooLarge) { try TunnelConfig(parsing: conf(peer: routes)) }
    }

    @Test func readsOnlySensibleFiles() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".conf")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(conf().utf8).write(to: file)
        #expect(try TunnelConfig.text(of: file) == conf())
        try Data(count: TunnelConfig.maxSize + 1).write(to: file)
        #expect(throws: ConfigError.tooLarge) { try TunnelConfig.text(of: file) }
        try Data([0xFF, 0xFE]).write(to: file)
        #expect(throws: ConfigError.binary) { try TunnelConfig.text(of: file) }
        #expect(throws: ConfigError.binary) { try TunnelConfig.text(of: FileManager.default.temporaryDirectory) }
    }

    @Test func cutsALongEndpointInTheMiddle() {
        #expect(TunnelConfig.short("vpn.example.com:51820") == "vpn.example.com:51820")
        let short = TunnelConfig.short("vpn.example.com." + String(repeating: "a", count: 200) + ".example.net:51820")
        #expect(short.count == 60)
        #expect(short.hasPrefix("vpn.example.com.aaa…"))
        #expect(short.hasSuffix("a.example.net:51820"))
    }

    @Test func acceptsIPv6Endpoint() throws {
        #expect(try TunnelConfig(parsing: conf(endpoint: "[2001:db8::1]:51820")).endpoint == "[2001:db8::1]:51820")
    }
}

/// What WireGuard really gets, and not only what VNP writes.
@Suite struct WireGuardKitTests {
    /// Accepted before 0.5.5 and refused by WireGuard at every connection.
    @Test func refusesWhatIsThereTwice() {
        #expect(throws: ConfigError.repeated("Endpoint", line: 11)) { try TunnelConfig(parsing: conf(peer: "endpoint = 203.0.113.1:1")) }
        #expect(throws: ConfigError.repeated("PrivateKey", line: 5)) { try TunnelConfig(parsing: conf(interface: "PrivateKey = \(key)")) }
        let server = "\n[Peer]\nPublicKey = \(key)\nEndpoint = 203.0.113.1:1"
        #expect(throws: ConfigError.repeated("PublicKey", line: 13)) { try TunnelConfig(parsing: conf() + server) }
    }

    @Test func refusesKeysAndAddressesThatWireGuardCannotRead() {
        // The same 32 bytes, with bits after them that mean nothing.
        let stray = String(key.dropLast(2)) + "d="
        #expect(Data(base64Encoded: stray) == Data(base64Encoded: key))
        #expect(throws: ConfigError.badValue("PresharedKey", line: 11)) { try TunnelConfig(parsing: conf(peer: "PresharedKey = \(stray)")) }
        #expect(throws: ConfigError.badValue("Endpoint", line: 10)) { try TunnelConfig(parsing: conf(endpoint: "[fe80::1%en0]:51820")) }
    }

    @Test func understandsThatNoKeepaliveIsWanted() throws {
        let config = try TunnelConfig(parsing: conf(peer: "PersistentKeepalive = off"))
        #expect(config.rendered.contains("PersistentKeepalive = off"))
        #expect(try TunnelConfiguration(fromWgQuickConfig: config.renderedForWireGuardKit).peers.map(\.persistentKeepAlive) == [nil])
        let other = try TunnelConfig(parsing: conf(peer: "PersistentKeepalive = 25"))
        #expect(try TunnelConfiguration(fromWgQuickConfig: other.renderedForWireGuardKit).peers.map(\.persistentKeepAlive) == [25])
    }

    @Test(arguments: ["1.1.1.1 8.8.8.8 home.example", "1.1.1.1,8.8.8.8,home.example", "1.1.1.1\t8.8.8.8 ,, home.example", "1.1.1.1 8.8.8.8\nDNS = home.example"])
    func understandsListsHoweverTheyAreWritten(_ dns: String) throws {
        let text = """
        [Interface]
        PrivateKey = \(key)
        Address = 10.0.0.2/32 fd00::2/128
        DNS = \(dns)

        [Peer]
        PublicKey = \(key)
        AllowedIPs = 0.0.0.0/0 ::/0
        Endpoint = vpn.example.com:51820
        """
        let result = try TunnelConfiguration(fromWgQuickConfig: TunnelConfig(parsing: text).renderedForWireGuardKit)
        #expect(result.interface.dns.map(\.stringRepresentation) == ["1.1.1.1", "8.8.8.8"])
        #expect(result.interface.dnsSearch == ["home.example"])
        #expect(result.interface.addresses.map(\.stringRepresentation) == ["10.0.0.2/32", "fd00::2/128"])
        #expect(result.peers.map { $0.allowedIPs.map(\.stringRepresentation) } == [["0.0.0.0/0", "::/0"]])
    }
}

@Suite struct RouteTests {
    private func routesAll(_ routes: String...) throws -> Bool {
        let lines = routes.map { "AllowedIPs = \($0)" }.joined(separator: "\n")
        return try TunnelConfig(parsing: conf().replacingOccurrences(of: "AllowedIPs = 0.0.0.0/0, ::/0", with: lines)).routesAllTraffic
    }

    @Test func findsServersThatCarryEverything() throws {
        #expect(try routesAll("0.0.0.0/0, ::/0"))
        #expect(try routesAll("0.0.0.0/0"))
        #expect(try routesAll("10.0.0.0/8", "1.2.3.4/0"))
        #expect(try routesAll("0.0.0.0/1, 128.0.0.0/1"))
        #expect(try routesAll("0.0.0.0/1", "128.0.0.0/1"))
        #expect(try routesAll("0.0.0.0/2, 64.0.0.0/2, 128.0.0.0/2, 192.0.0.0/2"))
        #expect(try routesAll(Self.withoutHomeNetworks))
    }

    /// A common way to write "everything but home networks".
    private static let withoutHomeNetworks = """
        0.0.0.0/5, 8.0.0.0/7, 11.0.0.0/8, 12.0.0.0/6, 16.0.0.0/4, 32.0.0.0/3, 64.0.0.0/2, 128.0.0.0/3, 160.0.0.0/5, 168.0.0.0/6, \
        172.0.0.0/12, 172.32.0.0/11, 172.64.0.0/10, 172.128.0.0/9, 173.0.0.0/8, 174.0.0.0/7, 176.0.0.0/4, 192.0.0.0/9, \
        192.128.0.0/11, 192.160.0.0/13, 192.169.0.0/16, 192.170.0.0/15, 192.172.0.0/14, 192.176.0.0/12, 192.192.0.0/10, \
        193.0.0.0/8, 194.0.0.0/7, 196.0.0.0/6, 200.0.0.0/5, 208.0.0.0/4
        """

    @Test func allowsAGapOnlyForTheServerItself() throws {
        // Everything but 8.8.8.8.
        let routes = (1...32).map { bits in
            let size = 1 << (32 - bits), start = (0x0808_0808 ^ size) / size * size
            return "\(start >> 24).\((start >> 16) & 255).\((start >> 8) & 255).\(start & 255)/\(bits)"
        }.joined(separator: ", ")
        func config(_ endpoint: String) throws -> TunnelConfig {
            try TunnelConfig(parsing: conf(endpoint: endpoint).replacingOccurrences(of: "0.0.0.0/0, ::/0", with: routes))
        }
        #expect(try config("8.8.8.8:51820").routesAllTraffic)
        #expect(try !config("8.8.4.4:51820").routesAllTraffic)
    }

    @Test func leavesOtherServersAlone() throws {
        #expect(try !routesAll("10.0.0.0/8, 192.168.1.5"))
        #expect(try !routesAll("::/0"))
        #expect(try !routesAll("0.0.0.0/1"))
        #expect(try !routesAll(Self.withoutHomeNetworks.replacingOccurrences(of: "173.0.0.0/8, ", with: "")))
        #expect(try !routesAll("128.0.0.0/1, ::/1"))
        #expect(try !routesAll("0.0.0.0"))
        #expect(try !routesAll(""))
    }
}

@Suite struct SystemTunnelTests {
    @Test func sumsPeersAndFindsLatestHandshake() {
        let stats = TunnelStatistics(runtime: "private_key=00\nrx_bytes=5\ntx_bytes=1\nlast_handshake_time_sec=100\npublic_key=aa\nrx_bytes=7\ntx_bytes=2\nlast_handshake_time_sec=0\n")
        #expect(stats.received == 12)
        #expect(stats.sent == 3)
        #expect(stats.lastHandshake == Date(timeIntervalSince1970: 100))
    }

    @Test func dropsKeysWireGuardKitRejects() throws {
        let text = try TunnelConfig(parsing: conf(interface: "Table = off\nFwMark = off\nMTU = 1380")).renderedForWireGuardKit
        #expect(!text.contains("Table") && !text.contains("FwMark"))
        #expect(text.contains("MTU = 1380") && text.contains("DNS = 1.1.1.1"))
    }
}

@Suite struct ServerAddressTests {
    @Test func putsKnownAddressesInPlaceOfNames() throws {
        let config = try TunnelConfig(parsing: conf())
        #expect(config.hosts == ["vpn.example.com"])
        #expect(config.reaching(["vpn.example.com": "192.0.2.7"]).endpoint == "192.0.2.7:51820")
        #expect(config.reaching(["vpn.example.com": "2001:db8::7"]).endpoint == "[2001:db8::7]:51820")
        #expect(config.reaching(["vpn.example.com": "evil\nPostUp = x"]) == config)
        #expect(config.reaching([:]) == config)
        for address in ["192.0.2.7:51820", "[2001:db8::7]:51820"] {
            #expect(try TunnelConfig(parsing: conf(endpoint: address)).hosts.isEmpty)
        }
    }

    @Test func findsOnlyWhatExists() async {
        let found = await ServerLookup.find(["localhost", "nowhere.invalid"], within: 10)
        #expect(found == ["localhost": "127.0.0.1"])
    }

    @Test func neverWaitsLongerThanAsked() async {
        let start = ContinuousClock.now
        _ = await ServerLookup.find(["nowhere.invalid"], within: 0)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

@Suite struct InterfaceTests {
    private let old = InterfaceClaims.Interface(descriptor: 5, name: "utun4"), new = InterfaceClaims.Interface(descriptor: 9, name: "utun9")

    @Test func takesTheNewInterfaceWhileTheOldOneIsStillOpen() {
        let claims = InterfaceClaims()
        #expect(claims.claim(from: [old]) == old)
        #expect(claims.claim(from: [old, new]) == new)
        #expect(claims.claim(from: [old, new]) == nil)
        claims.release(old)
        let third = InterfaceClaims.Interface(descriptor: 3, name: "utun5")
        #expect(claims.claim(from: [third, old, new]) == third)
    }

    @Test func isNotFooledByTheEnginesOwnCopy() {
        let claims = InterfaceClaims(), copy = InterfaceClaims.Interface(descriptor: 7, name: "utun4")
        #expect(claims.claim(from: [old]) == old)
        #expect(claims.claim(from: [old, copy, new]) == new)
        #expect(claims.claim(from: [old, copy, new]) == nil)
    }

    @Test func recognizesAReusedInterface() {
        let claims = InterfaceClaims()
        #expect(claims.claim(from: [old]) == old)
        claims.release(old)
        #expect(claims.claim(from: [old]) == old)
        #expect(claims.claim(from: []) == nil)
        #expect(claims.claim(from: [old]) == old)
    }
}

@Suite struct ConfigStoreTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "vnp-" + UUID().uuidString)

    @Test func savesReplacesAndRemoves() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigStore(folder: folder)
        let id = UUID().uuidString
        try store.save(conf(), id: id)
        try store.save(conf(interface: "MTU = 1380"), id: id)
        #expect(try store.load(id: id).rendered.contains("MTU = 1380"))
        let file = folder.appending(path: id + ".conf").path
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        try store.remove(id: id)
        try store.remove(id: id)
        #expect(throws: TunnelError.self) { try store.load(id: id) }
    }

    @Test func remembersAddressesOfItsOwnServersOnly() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigStore(folder: folder), id = UUID().uuidString
        try store.save(conf(), id: id)
        #expect(try !store.remember(["vpn.example.com": "not an address", "other.example.com": "192.0.2.1"], id: id))
        #expect(try store.addresses(id: id).isEmpty)
        #expect(try store.remember(["vpn.example.com": "192.0.2.7"], id: id))
        #expect(try store.remember([:], id: id))
        #expect(try store.remember(["vpn.example.com": "192.0.2.8"], id: id))
        #expect(try store.addresses(id: id) == ["vpn.example.com": "192.0.2.8"])
        #expect(throws: TunnelError.self) { try store.remember([:], id: "../x") }
        try store.remove(id: id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func putsConfigsOfEarlierVersionsRight() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        try conf(interface: "DNS = 8.8.8.8 9.9.9.9").write(to: folder.appending(path: id + ".conf"), atomically: true, encoding: .utf8)
        #expect(try ConfigStore(folder: folder).load(id: id).renderedForWireGuardKit.contains("DNS = 8.8.8.8, 9.9.9.9\n"))
    }

    @Test func rejectsPathsAndBadConfigs() {
        let store = ConfigStore(folder: folder)
        #expect(throws: TunnelError.self) { try store.save(conf(), id: "../x") }
        #expect(throws: (any Error).self) { try store.save("not a config", id: UUID().uuidString) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

final class FakeConnection: NEVPNConnection, @unchecked Sendable {
    nonisolated(unsafe) var now = NEVPNStatus.disconnected
    override var status: NEVPNStatus { now }
    override func startVPNTunnel() throws { now = .connected }
    override func stopVPNTunnel() { now = .disconnected }
}

/// Never reaches macOS: it only notes what would have been done to the profile.
final class FakeManager: NETunnelProviderManager, @unchecked Sendable {
    /// Set to have a connection that starts and stops at once.
    nonisolated(unsafe) var line: FakeConnection?
    override var connection: NEVPNConnection { line ?? super.connection }
    nonisolated(unsafe) var isRemoved = false
    nonisolated(unsafe) var saves = 0
    nonisolated(unsafe) var refusal: (any Error)?
    nonisolated(unsafe) var onSave: () -> Void = {}
    /// It is saved but cannot be read back.
    nonisolated(unsafe) var isUnreadable = false
    nonisolated(unsafe) var cannotBeRemoved = false
    override func saveToPreferences(completionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {
        if let refusal { return completionHandler?(refusal) ?? () }
        saves += 1
        onSave()
        completionHandler?(nil)
    }
    override func loadFromPreferences(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(isUnreadable ? NSError(domain: NEVPNErrorDomain, code: 1) : nil)
    }
    override func removeFromPreferences(completionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {
        isRemoved = !cannotBeRemoved
        completionHandler?(cannotBeRemoved ? NSError(domain: NEVPNErrorDomain, code: 1) : nil)
    }
}

struct FakeClient: ConfigKeeping {
    let isWorking: Bool
    var isFull = false
    var names: [String] = []
    /// Whether an address is known from before.
    var isKnown = false
    var deleted: OSAllocatedUnfairLock<[String]> = .init(initialState: [])
    /// No test asks a real name server.
    func find(_ hosts: [String], within seconds: Double) async -> [String: String] { await meanwhile(); return [:] }
    var meanwhile: @MainActor @Sendable () -> Void = {}
    func save(_ config: TunnelConfig, id: String) async throws { if !isWorking { throw TunnelError("The extension is not running.") } }
    func hosts(id: String) async throws -> [String] { names }
    func remember(_ addresses: [String: String], id: String) async throws -> Bool { isKnown || addresses.count == names.count }
    func remove(id: String) async throws {
        if !isWorking { throw TunnelError("The extension is not running.") }
        deleted.withLock { $0.append(id) }
    }
    func routesAllTraffic(id: String) async throws -> Bool {
        if !isWorking { throw TunnelError("The extension is not running.") }
        return isFull
    }
}

@MainActor @Suite struct ProfileTests {
    private func tunnel(_ manager: FakeManager, keep: Bool = false) -> SystemTunnel {
        if keep, manager.protocolConfiguration != nil { return SystemTunnel(manager) }
        let settings = NETunnelProviderProtocol()
        settings.providerConfiguration = ["id": UUID().uuidString]
        manager.protocolConfiguration = settings
        return SystemTunnel(manager)
    }

    private func add(_ endpoint: String, to manager: FakeManager, autoConnect: Bool = true, client: FakeClient, leftovers: Leftovers? = nil) async throws -> Bool {
        try await SystemTunnel.add(TunnelConfig(parsing: conf(endpoint: endpoint)), name: "Home", autoConnect: autoConnect,
                                   extensionID: "com.example.vnp.network", client: client,
                                   leftovers: leftovers ?? Leftovers(defaults: FakeDefaults()), manager: manager)
    }

    @Test func takesTheProfileBackWhenItCannotBeRead() async {
        let manager = FakeManager(), client = FakeClient(isWorking: true)
        manager.isUnreadable = true
        await #expect(throws: (any Error).self) { try await add("192.0.2.1:51820", to: manager, client: client) }
        #expect(manager.isRemoved && client.deleted.withLock { $0.count } == 1)
    }

    @Test func keepsTheConfigOfAProfileThatStays() async {
        let manager = FakeManager(), client = FakeClient(isWorking: true), leftovers = Leftovers(defaults: FakeDefaults())
        manager.isUnreadable = true
        manager.cannotBeRemoved = true
        await #expect(throws: (any Error).self) { try await add("192.0.2.1:51820", to: manager, client: client, leftovers: leftovers) }
        #expect(client.deleted.withLock { $0.isEmpty } && leftovers.all.isEmpty)
    }

    @Test func notesAConfigBeforeItsProfileExists() async throws {
        let defaults = FakeDefaults(), manager = FakeManager()
        nonisolated(unsafe) var noted: [String] = []
        manager.onSave = { noted = defaults.object(forKey: "leftovers") as? [String] ?? [] }
        _ = try await add("192.0.2.1:51820", to: manager, client: FakeClient(isWorking: true), leftovers: Leftovers(defaults: defaults))
        // Had VNP been ended there, the next start would delete the key.
        #expect(noted.count == 1 && noted.first == SystemTunnel(manager).configID)
        #expect(Leftovers(defaults: defaults).all.isEmpty)
    }

    @Test func movesAnOldConfigOrLeavesItAsItWas() async throws {
        func old() -> FakeManager {
            let manager = FakeManager(), settings = NETunnelProviderProtocol()
            settings.providerConfiguration = ["autoConnect": true]
            settings.passwordReference = Data([1])
            manager.protocolConfiguration = settings
            return manager
        }
        func migrate(_ manager: FakeManager, _ client: FakeClient, _ leftovers: Leftovers) async throws {
            try await SystemTunnel(manager).migrate(extensionID: "com.example.vnp.network", client: client, leftovers: leftovers) { _ in conf() }
        }
        let client = FakeClient(isWorking: true), leftovers = Leftovers(defaults: FakeDefaults())
        let moved = old()
        try await migrate(moved, client, leftovers)
        #expect(SystemTunnel(moved).configID != nil && moved.isOnDemandEnabled && client.deleted.withLock { $0.isEmpty })
        let refused = old()
        refused.refusal = TunnelError("No.")
        await #expect(throws: (any Error).self) { try await migrate(refused, client, leftovers) }
        // The next try starts from the beginning, and no second copy of the key stays behind.
        #expect(SystemTunnel(refused).configID == nil && SystemTunnel(refused).isAutoConnect && client.deleted.withLock { $0.count } == 1)
        let unread = old()
        unread.isUnreadable = true
        await #expect(throws: (any Error).self) { try await migrate(unread, client, leftovers) }
        #expect(SystemTunnel(unread).configID != nil && client.deleted.withLock { $0.count } == 1 && leftovers.all.isEmpty)
    }

    @Test func leavesAnotherVPNAppAlone() async throws {
        let other = FakeManager(), home = FakeManager(), client = FakeClient(isWorking: true)
        _ = try await add("192.0.2.1:51820", to: other, autoConnect: false, client: client)
        _ = try await add("192.0.2.1:51820", to: home, client: client)
        let tunnels = [SystemTunnel(other), SystemTunnel(home)]
        #expect(SystemTunnel.missing(in: tunnels) === tunnels[1])
        // macOS does this when another VPN app takes over.
        home.isEnabled = false
        #expect(SystemTunnel.missing(in: tunnels) == nil)
        #expect(SystemTunnel.missing(in: []) == nil)
    }

    @Test func deletesLeftoverKeysLater() async {
        let defaults = FakeDefaults(), leftovers = Leftovers(defaults: defaults), working = FakeClient(isWorking: true)
        await #expect(throws: (any Error).self) { try await add("192.0.2.1:51820", to: FakeManager(), client: FakeClient(isWorking: false), leftovers: leftovers) }
        #expect(leftovers.all.count == 1)
        leftovers.note("in use")
        let lost = leftovers.all[0]
        // Noted since VNP was opened: a server may just be using it.
        await leftovers.clean(inUse: [], client: working)
        #expect(leftovers.all.count == 2 && working.deleted.withLock { $0.isEmpty })
        let next = Leftovers(defaults: defaults)
        next.note("being added")
        await next.clean(inUse: ["in use"], client: FakeClient(isWorking: false))
        #expect(next.all == [lost, "being added"])
        await next.clean(inUse: ["in use"], client: working)
        #expect(next.all == ["being added"] && working.deleted.withLock { $0 } == [lost])
    }

    @Test func noticesWhenAnotherAppTookOver() async throws {
        let manager = FakeManager(), tunnel = tunnel(manager)
        manager.isEnabled = true
        try await tunnel.setAutoConnect(true)
        #expect(tunnel.isKeptOn)
        manager.isEnabled = false
        #expect(!tunnel.isKeptOn && tunnel.isAutoConnect)
        manager.isEnabled = true
        manager.isOnDemandEnabled = false
        #expect(!tunnel.isKeptOn)
    }

    @Test func addsTheFirstServerSwitchedOffWhenItCannotBeFound() async throws {
        let offline = FakeClient(isWorking: true, isFull: true, names: ["nowhere.invalid"]), manager = FakeManager()
        #expect(try await !add("nowhere.invalid:51820", to: manager, client: offline))
        #expect(manager.saves == 1 && !manager.isOnDemandEnabled && !SystemTunnel(manager).isAutoConnect)
        #expect(manager.protocolConfiguration?.includeAllNetworks == true)
        // Nothing to say about one that was to be off anyway.
        #expect(try await add("nowhere.invalid:51820", to: FakeManager(), autoConnect: false, client: offline))
        // An address needs no lookup, and neither does a name known from before.
        for client in [FakeClient(isWorking: true, isFull: true), FakeClient(isWorking: true, isFull: true, names: offline.names, isKnown: true)] {
            let manager = FakeManager()
            #expect(try await add("192.0.2.1:51820", to: manager, client: client))
            #expect(manager.isOnDemandEnabled && SystemTunnel(manager).isAutoConnect)
        }
    }

    @Test func leavesNoKeyBehindWhenTheUserRefusesTheProfile() async {
        let manager = FakeManager(), client = FakeClient(isWorking: true)
        manager.refusal = NSError(domain: NEVPNErrorDomain, code: NEVPNError.Code.configurationReadWriteFailed.rawValue)
        await #expect(throws: (any Error).self) { try await add("192.0.2.1:51820", to: manager, client: client) }
        #expect(client.deleted.withLock { $0.count } == 1)
    }

    @Test func keepsTheServerWhenItsConfigCannotBeDeleted() async {
        let manager = FakeManager()
        await #expect(throws: TunnelError.self) { try await tunnel(manager).remove(client: FakeClient(isWorking: false)) }
        #expect(!manager.isRemoved)
    }

    @Test func closesTheBypassOnceAndOnlyWhereItIsNeeded() async throws {
        let full = FakeManager(), partial = FakeManager()
        full.isOnDemandEnabled = true
        for expected in [SystemTunnel.Protection.later, .asItShouldBe] {
            #expect(await tunnel(full, keep: true).protect(client: FakeClient(isWorking: true, isFull: true)) == expected)
            #expect(await tunnel(partial, keep: true).protect(client: FakeClient(isWorking: true)) == .asItShouldBe)
        }
        #expect(full.protocolConfiguration?.includeAllNetworks == true)
        #expect(full.protocolConfiguration?.excludeLocalNetworks == true)
        #expect(full.saves == 1 && full.isOnDemandEnabled)
        #expect(partial.protocolConfiguration?.includeAllNetworks == false)
        #expect(partial.saves == 0)
    }

    @Test func changesNothingWhenTheExtensionDoesNotAnswer() async {
        let manager = FakeManager()
        #expect(await tunnel(manager).protect(client: FakeClient(isWorking: false)) == .failed)
        #expect(manager.saves == 0)
        // Protected earlier, so there is nothing to warn about.
        _ = await tunnel(manager, keep: true).protect(client: FakeClient(isWorking: true, isFull: true))
        #expect(await tunnel(manager, keep: true).protect(client: FakeClient(isWorking: false)) == .asItShouldBe)
        #expect(manager.saves == 1)
    }

    @Test func looksUpOnlyProtectedServersBeforeConnecting() async throws {
        let lost = FakeClient(isWorking: true, isFull: true, names: ["nowhere.invalid"])
        var known = lost
        known.isKnown = true
        let manager = FakeManager()
        try await tunnel(manager).prepare(client: FakeClient(isWorking: true, names: lost.names))
        #expect(await tunnel(manager, keep: true).protect(client: lost) == .failed)
        #expect(manager.saves == 0 && manager.protocolConfiguration?.includeAllNetworks == false)
        // Found only later, when the user connects: protected from then on.
        try await tunnel(manager, keep: true).prepare(client: known)
        #expect(manager.saves == 1 && manager.protocolConfiguration?.includeAllNetworks == true)
        try await tunnel(manager, keep: true).prepare(client: known)
        #expect(manager.saves == 1)
        await #expect(throws: TunnelError.serverNotFound) { try await tunnel(manager, keep: true).prepare(client: lost) }
    }

    @Test func turnsTheOthersOffOnlyWhenTheNewServerCanBeFound() async throws {
        let old = FakeManager(), new = FakeManager(), idle = FakeManager()
        let others = [tunnel(old), tunnel(idle)], lost = FakeClient(isWorking: true, isFull: true, names: ["nowhere.invalid"])
        old.isOnDemandEnabled = true
        _ = tunnel(new)
        new.protocolConfiguration?.includeAllNetworks = true
        await #expect(throws: TunnelError.serverNotFound) { try await tunnel(new, keep: true).connect(insteadOf: others, client: lost) }
        #expect(old.isOnDemandEnabled && old.saves == 0 && new.saves == 0)
        // Starting a profile macOS does not know fails, but by then the old server must be off.
        try? await tunnel(new, keep: true).connect(insteadOf: others, client: FakeClient(isWorking: true))
        #expect(!old.isOnDemandEnabled && old.saves == 1 && idle.saves == 0 && new.isOnDemandEnabled)
    }

    @Test func connectsAsSetWhenTheExtensionDoesNotAnswer() async throws {
        let manager = FakeManager()
        try await tunnel(manager).prepare(client: FakeClient(isWorking: false))
        #expect(manager.saves == 0)
    }

    @Test func leavesEverythingAsItWasWhenTheUserChangesTheirMind() async throws {
        let old = FakeManager(), new = FakeManager()
        let others = [tunnel(old)], chosen = tunnel(new)
        old.isOnDemandEnabled = true
        let client = FakeClient(isWorking: true, isFull: true, names: ["nowhere.invalid"], isKnown: true)
        let switching = Task { try await chosen.connect(insteadOf: others, client: client) }
        switching.cancel()
        await #expect(throws: CancellationError.self) { try await switching.value }
        #expect(old.isOnDemandEnabled && old.saves == 0 && new.saves == 0 && !new.isOnDemandEnabled)
    }

    @Test func forgetsTheOldKeyOnlyOnceItIsDeleted() async throws {
        let manager = FakeManager(), tunnel = tunnel(manager), old = Data([1])
        manager.protocolConfiguration?.passwordReference = old
        await #expect(throws: TunnelError.self) { try await tunnel.finishMigration { _ in throw TunnelError("The keychain is locked.") } }
        #expect(manager.protocolConfiguration?.passwordReference == old && manager.saves == 0)
        var deleted: [Data] = []
        try await tunnel.finishMigration { deleted.append($0) }
        try await tunnel.finishMigration { deleted.append($0) }
        #expect(deleted == [old] && manager.protocolConfiguration?.passwordReference == nil && manager.saves == 1)
    }

    @Test func removesTheServerAfterItsConfig() async throws {
        let manager = FakeManager()
        try await tunnel(manager).remove(client: FakeClient(isWorking: true))
        #expect(manager.isRemoved)
    }
}

/// Not `waitUntilExit`: in an `async` test it sometimes never returned, although the process had ended.
func end(of process: Process) throws {
    let end = ContinuousClock.now + .seconds(60)
    while process.isRunning {
        guard ContinuousClock.now < end else {
            process.terminate()
            throw TunnelError("\(process.executableURL?.lastPathComponent ?? "It") did not end.")
        }
        usleep(5000)
    }
}

@MainActor private final class FakeLogin: LoginService {
    var isOn = false, isBlocked = false, isFailing = false, registrations = 0, removals = 0
    /// macOS notes the app but waits for the user.
    var isWaiting = false
    func register() throws {
        registrations += 1
        if isFailing { throw TunnelError("macOS refused.") }
        if isWaiting { isBlocked = true } else { isOn = true }
    }
    func unregister() {
        removals += 1
        isOn = false
    }
}

/// Remembers only as long as it lives. Real settings would leave a file in Preferences after every test.
private final class FakeDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}

@MainActor @Suite struct LoginItemTests {
    private let service = FakeLogin()
    private let defaults = FakeDefaults()

    /// Each call is one more start of the app.
    private func start() throws -> LoginItem {
        let item = LoginItem(service: service, defaults: defaults)
        _ = try item.start()
        return item
    }

    @Test func saysWhenOnlySystemSettingsCanTurnItOn() throws {
        let item = LoginItem(service: service, defaults: defaults)
        service.isBlocked = true
        #expect(try !item.start() && service.registrations == 0)
        // Said once. After that it is the user's choice.
        #expect(try item.start())
    }

    private var image: LoginItem { LoginItem(service: service, isTemporary: true, defaults: defaults) }

    @Test func waitsForAPlaceToStay() throws {
        #expect(try image.start() && !service.isOn && service.registrations == 0)
        // Moved to Applications, this is its first start.
        #expect(try start().isOn && service.registrations == 1)
    }

    @Test func makesANewEntryAfterTheDiskImage() throws {
        #expect(try image.set(true) && service.isOn && service.registrations == 1)
        // The entry leads to the image, so it goes before the new one is made.
        #expect(try start().isOn && service.registrations == 2 && service.removals == 1)
        #expect(try start().isOn && service.registrations == 2)
    }

    @Test func turnedOnFromTheImageCountsMoreThanAnOlderNo() throws {
        defaults.set(false, forKey: "autoLaunch")
        #expect(try !start().isOn)
        #expect(try image.set(true))
        #expect(try start().isOn && service.registrations == 2 && service.removals == 1)
    }

    @Test func staysOffWhenTurnedOffFromTheImage() throws {
        #expect(try image.set(false))
        #expect(try !start().isOn && service.registrations == 0)
    }

    @Test func replacesAnEntryThatIsThereAlready() throws {
        #expect(try start().set(true))
        #expect(service.isOn && service.registrations == 2 && service.removals == 1)
    }

    @Test func saysWhenMacOSWaitsForTheUser() throws {
        service.isWaiting = true
        #expect(try !LoginItem(service: service, defaults: defaults).start() && service.registrations == 1)
    }

    @Test func isOnAfterTheFirstStart() throws {
        #expect(try start().isOn)
        #expect(try start().isOn && service.registrations == 1)
    }

    @Test func staysOffOnceTurnedOff() throws {
        #expect(try start().set(false))
        #expect(try !start().isOn)
        #expect(try start().set(true) && service.isOn)
    }

    @Test func respectsSystemSettings() throws {
        _ = try start()
        service.isOn = false
        service.isBlocked = true
        #expect(try !start().set(true))
        #expect(!service.isOn && service.registrations == 1)
    }

    @Test func keepsWhatWasTurnedOffBeforeTheUpdate() throws {
        defaults.set(false, forKey: "autoLaunch")
        #expect(try !start().isOn && service.registrations == 0)
    }

    /// Neither on nor blocked: macOS lost the entry, or does not know the app.
    @Test func staysOffWhenMacOSNoLongerKnows() throws {
        _ = try start()
        service.isOn = false
        #expect(try !start().isOn && service.registrations == 1)
    }

    @Test func triesAgainAfterAFailure() throws {
        service.isFailing = true
        #expect(throws: TunnelError.self) { try start() }
        service.isFailing = false
        #expect(try start().isOn)
    }
}

@Suite struct MotionBudgetTests {
    @Test func movesSoftlyOnlyAFewTimesAMinute() {
        var budget = MotionBudget()
        // Ten changes a second for two minutes.
        let moves = (0..<1200).filter { budget.mayMove(at: Double($0) / 10) }
        #expect(moves == Array(0..<12) + Array(600..<612))
    }

    @Test func showsTheNewestStateWithinASecond() {
        var budget = MotionBudget()
        #expect(budget.waitToJump(at: 100) == 0)
        #expect(budget.waitToJump(at: 100.25) == 0.75)
        #expect(budget.waitToJump(at: 101) == 0)
        #expect(budget.waitToJump(at: 101.5) == 0.5)
    }
}

@Suite struct VersionTests {
    @Test func comparesReleases() throws {
        #expect(try #require(Version("v0.3.0")) < #require(Version("0.4.0")))
        #expect(try #require(Version("0.10.0")) > #require(Version("0.9.9")))
        #expect(Version("1.0.0") == Version("v1.0.0") && Version("1.0.0")?.description == "1.0.0")
        for text in ["1", "1.0", "1.0.0.0", "01.0.0", "1.+0.0", "1.0.0 ", "vv1.0.0", "1.0.0-beta"] { #expect(Version(text) == nil, "\(text)") }
        #expect(Version("") == nil && Version("v1.x") == nil && Version("1.-2") == nil && Version("1..2") == nil)
    }

    @Test func unpacksOnlyWithinItsLimits() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "Some.app"), zip = folder.appending(path: "Some.zip")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: source.appending(path: "big"))
        let pack = Process()
        pack.executableURL = URL(filePath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", source.path, zip.path]
        try pack.run()
        try end(of: pack)
        // The archive itself is tiny: only its contents are large.
        #expect(try #require(zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) < 100_000)
        try await Unpack.zip(zip, to: folder.appending(path: "good"), maxSize: 3_000_000)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "good/Some.app/big").path))
        await #expect(throws: Unpack.Failure.tooLarge) { try await Unpack.zip(zip, to: folder.appending(path: "large"), maxSize: 2_999_999) }
        try Data("no zip".utf8).write(to: zip)
        await #expect(throws: Unpack.Failure.damaged) { try await Unpack.zip(zip, to: folder.appending(path: "bad"), maxSize: 3_000_000) }
        // Nobody ever writes to this pipe, so reading it never ends by itself.
        let pipe = folder.appending(path: "Never.zip")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        await #expect(throws: Unpack.Failure.tooSlow) {
            try await Unpack.zip(pipe, to: folder.appending(path: "slow"), maxSize: 3_000_000, timeout: .milliseconds(200))
        }
    }

    @Test func stopsReadingAnAnswerThatIsTooLong() async throws {
        func answer(_ count: Int) -> AsyncStream<UInt8> {
            AsyncStream { stream in
                for _ in 0..<count { stream.yield(7) }
                stream.finish()
            }
        }
        #expect(try await Data(answer(10), limit: 10).count == 10)
        await #expect(throws: TunnelError.self) { try await Data(answer(11), limit: 10) }
    }

    @Test @MainActor func triesAgainOnlyWhileItIsNeeded() async {
        let pauses = [Duration](repeating: .milliseconds(1), count: 4)
        var tries = 0
        var isStillNeeded = await Retry.run(pauses: pauses, moment: .zero, isNeeded: { tries < 2 }, action: { tries += 1 })
        #expect(tries == 2 && !isStillNeeded)
        // It seemed fine at first: an old status, for example.
        var looks = 0
        tries = 0
        isStillNeeded = await Retry.run(pauses: pauses, moment: .zero, isNeeded: { looks += 1; return looks == 3 }, action: { tries += 1 })
        #expect(tries == 1 && looks == 6 && !isStillNeeded)
        tries = 0
        isStillNeeded = await Retry.run(pauses: pauses, moment: .zero, isNeeded: { true }, action: { tries += 1 })
        #expect(tries == 5 && isStillNeeded)
    }

    /// `open` is replaced by a script that counts its calls and starts "VNP" only at the given one.
    private func reopen(startsAt call: Int) throws -> (status: Int32, calls: [String]) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "vnp reopen " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let open = folder.appending(path: "open"), calls = folder.appending(path: "calls"), running = folder.appending(path: "running")
        try """
        #!/bin/sh
        echo "$*" >> '\(calls.path)'
        [ "$(wc -l < '\(calls.path)')" -ge \(call) ] && touch '\(running.path)'
        exit 0
        """.write(to: open, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: open.path)
        let ended = Process()
        ended.executableURL = URL(filePath: "/usr/bin/true")
        try ended.run()
        try end(of: ended)
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", Reopen.script(open: "'\(open.path)'", isRunning: "test -e '\(running.path)'", wait: 2),
                           "/Apps/My VNP.app", String(ended.processIdentifier), "--quietly"]
        try shell.run()
        try end(of: shell)
        return (shell.terminationStatus, try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").map(String.init))
    }

    /// The process that Claude talks to has the same name, and is not the app.
    @Test(arguments: [
        (["VNP /Applications/VNP.app/Contents/MacOS/VNP --quietly"], true), (["VNP /Applications/VNP.app/Contents/MacOS/VNP"], true),
        (["VNP /Applications/VNP.app/Contents/MacOS/VNP --mcp"], false), ([], false), (["zsh vim VNP", "VNPHelper /VNP"], false),
        (["VNP /Applications/VNP.app/Contents/MacOS/VNP --mcp", "VNP /Applications/VNP.app/Contents/MacOS/VNP --quietly"], true),
    ])
    func tellsTheAppFromItsProcessForClaude(lines: [String], isThere: Bool) throws {
        let shell = Process(), list = lines.map { "echo '\($0)'" }.joined(separator: "; ")
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", Reopen.isRunning(list: "{ :; \(list.isEmpty ? ":" : list); }")]
        try shell.run()
        try end(of: shell)
        #expect((shell.terminationStatus == 0) == isThere)
    }

    @Test func opensTheNewCopyAgainIfNothingStarted() throws {
        let call = "-g /Apps/My VNP.app --args --quietly"
        #expect(try reopen(startsAt: 1) == (0, [call]))
        #expect(try reopen(startsAt: 3) == (0, [call, call, call]))
        // It does not go on for ever.
        #expect(try reopen(startsAt: 99) == (1, [String](repeating: call, count: 10)))
    }

    @Test func updatesOnlyWhileNobodyUsesTheWindow() {
        #expect(Idle.mayRestart(isWindowOpen: false, untouched: 0, isAsking: false))
        #expect(!Idle.mayRestart(isWindowOpen: true, untouched: 299, isAsking: false))
        #expect(Idle.mayRestart(isWindowOpen: true, untouched: 300, isAsking: false))
        #expect(!Idle.mayRestart(isWindowOpen: false, untouched: 9999, isAsking: true))
    }

    @Test func noticesAnAppReplacedAtTheSamePath() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "vnp-" + UUID().uuidString + ".app")
        defer { try? FileManager.default.removeItem(at: app) }
        #expect(AppInfo(app: app) == nil)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        for version in ["0.5.0", "0.4.0"] {
            let info = ["CFBundleIdentifier": "com.example.vnp", "CFBundleShortVersionString": version, "CFBundleVersion": "31"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appending(path: "Contents/Info.plist"))
            #expect(AppInfo(app: app)?.version == Version(version))
            #expect(AppInfo(app: app)?.identifier == "com.example.vnp")
        }
    }
}
