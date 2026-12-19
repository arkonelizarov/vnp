import Foundation

/// What the app may ask of the system extension. The extension runs as root and cannot read the
/// user's keychain, so it keeps the configs itself.
@objc public protocol ConfigServiceProtocol {
    /// Only an answer, so that the app knows who it is talking to before it says anything else.
    func hello(reply: @escaping @Sendable () -> Void)
    func save(_ config: String, id: String, reply: @escaping @Sendable (String?) -> Void)
    func remove(id: String, reply: @escaping @Sendable (String?) -> Void)
    /// Says only yes or no: the config itself never leaves the extension.
    func routesAllTraffic(id: String, reply: @escaping @Sendable (Bool, String?) -> Void)
    /// The server's names, if it has any. Its address is already in the VPN profile.
    func hosts(id: String, reply: @escaping @Sendable ([String], String?) -> Void)
    /// Keeps the addresses found for those names. Says whether every name has one now.
    func remember(_ addresses: [String: String], id: String, reply: @escaping @Sendable (Bool, String?) -> Void)
}

/// Config files in the extension's own container, readable by root only.
public struct ConfigStore: Sendable {
    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    public static func standard() throws -> ConfigStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return ConfigStore(folder: support.appending(path: "Configs"))
    }

    public func save(_ text: String, id: String) throws {
        let file = try file(id)
        // Never trust the caller: only a config that passes the strict parser is stored.
        try write(Data(TunnelConfig(parsing: text).rendered.utf8), to: file)
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = folder.appending(path: UUID().uuidString + ".tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw TunnelError("Could not save the config.")
        }
        guard rename(temporary.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw TunnelError("Could not save the config.")
        }
    }

    public func load(id: String) throws -> TunnelConfig {
        guard let text = try? String(contentsOf: file(id), encoding: .utf8) else {
            throw TunnelError("The config is missing. Delete this server and add it again.")
        }
        return try TunnelConfig(parsing: text)
    }

    public func remove(id: String) throws {
        for file in try [file(id), file(id, "addresses")] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Where the server's names led the last time they could be looked up.
    public func addresses(id: String) throws -> [String: String] {
        guard let data = try? Data(contentsOf: file(id, "addresses")) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// Only real addresses for names in this config are kept. Says whether every name has one now.
    @discardableResult
    public func remember(_ new: [String: String], id: String) throws -> Bool {
        let hosts = try load(id: id).hosts, old = try addresses(id: id)
        let all = old.merging(new.filter { TunnelConfig.isIP($0.value) }) { $1 }.filter { hosts.contains($0.key) }
        if all != old { try write(JSONEncoder().encode(all), to: file(id, "addresses")) }
        return all.count == hosts.count
    }

    private func file(_ id: String, _ kind: String = "conf") throws -> URL {
        guard let uuid = UUID(uuidString: id) else { throw TunnelError("Invalid config ID.") }
        return folder.appending(path: uuid.uuidString + "." + kind)
    }
}

public protocol ConfigKeeping: Sendable {
    func save(_ config: TunnelConfig, id: String) async throws
    func remove(id: String) async throws
    func routesAllTraffic(id: String) async throws -> Bool
    func hosts(id: String) async throws -> [String]
    func remember(_ addresses: [String: String], id: String) async throws -> Bool
    /// Looks names up, for no longer than asked.
    func find(_ hosts: [String], within seconds: Double) async -> [String: String]
}

extension ConfigKeeping {
    public func find(_ hosts: [String], within seconds: Double) async -> [String: String] { await ServerLookup.find(hosts, within: seconds) }
}

/// The app's side of the connection to the system extension.
public struct ConfigClient: ConfigKeeping {
    private let connect: @Sendable () -> NSXPCConnection
    private let requirement: String
    /// How long one answer may take. The extension answers at once; it may only have to be started first.
    private let limit: Duration

    public init(service: String, extensionID: String, team: String) {
        self.init(requirement: Self.requirement(identifier: extensionID, team: team)) { NSXPCConnection(machServiceName: service) }
    }

    init(requirement: String, limit: Duration = .seconds(10), connect: @escaping @Sendable () -> NSXPCConnection) {
        self.requirement = requirement
        self.limit = limit
        self.connect = connect
    }

    /// Only code signed by the same team with this exact identifier may be on the other end.
    public static func requirement(identifier: String, team: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    public func save(_ config: TunnelConfig, id: String) async throws {
        let text = config.rendered
        try await call { service, reply in service.save(text, id: id) { reply((), $0) } }
    }

    public func remove(id: String) async throws {
        try await call { service, reply in service.remove(id: id) { reply((), $0) } }
    }

    public func routesAllTraffic(id: String) async throws -> Bool {
        try await call { $0.routesAllTraffic(id: id, reply: $1) }
    }

    public func hosts(id: String) async throws -> [String] {
        try await call { $0.hosts(id: id, reply: $1) }
    }

    public func remember(_ addresses: [String: String], id: String) async throws -> Bool {
        try await call { $0.remember(addresses, id: id, reply: $1) }
    }

    private func call<Answer: Sendable>(
        _ body: (ConfigServiceProtocol, @escaping @Sendable (Answer, String?) -> Void) -> Void
    ) async throws -> Answer {
        let connection = connect()
        connection.remoteObjectInterface = NSXPCInterface(with: ConfigServiceProtocol.self)
        connection.setCodeSigningRequirement(requirement)
        // XPC would quietly connect again, perhaps to somebody else who has not answered yet.
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.resume()
        defer { connection.invalidate() }
        // macOS checks the other side by what it answers, not by what it is sent. So a config with
        // its key is sent only once a first answer has passed that check.
        try await ask(connection) { service, reply in service.hello { reply((), nil) } }
        return try await ask(connection, body)
    }

    private func ask<Answer: Sendable>(
        _ connection: NSXPCConnection, _ body: (ConfigServiceProtocol, @escaping @Sendable (Answer, String?) -> Void) -> Void
    ) async throws -> Answer {
        // Closing the connection makes XPC call the error handler, so the wait ends when the time is up or the user wants something else.
        let line = Line(connection: connection)
        let timer = Task { [limit] in
            try await Task.sleep(for: limit)
            line.close()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            // XPC calls exactly one of the two handlers.
            try await withCheckedThrowingContinuation { continuation in
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                    continuation.resume(throwing: TunnelError("VNP's extension did not answer. Try again."))
                }
                guard let service = proxy as? ConfigServiceProtocol else { return continuation.resume(throwing: TunnelError("Internal error.")) }
                body(service) { answer, failure in
                    if let failure { continuation.resume(throwing: TunnelError(failure)) } else { continuation.resume(returning: answer) }
                }
            }
        } onCancel: { line.close() }
    }

    /// Safe to share between threads: XPC lets any of them close a connection, and nothing else is done here.
    private struct Line: @unchecked Sendable {
        let connection: NSXPCConnection
        func close() { connection.invalidate() }
    }
}
